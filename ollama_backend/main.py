import asyncio
import json
from typing import List, Optional

import httpx
from fastapi import BackgroundTasks, FastAPI, File, Form, HTTPException, UploadFile
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import FileResponse, StreamingResponse
from pydantic import BaseModel

import rag
from index_documents import resolve_model
from settings import CHAT_MODEL, MAX_PDF_MB, OLLAMA_BASE_URL

app = FastAPI()
rag.load_existing()   # recharge les brochures déjà indexées

# CORS : nécessaire uniquement si tu lances Flutter Web (navigateur).
# Pour le TP, on autorise tout ; en production, limite à ton domaine.
app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_methods=["*"],
    allow_headers=["*"],
)

# Modèle utilisé par défaut si Flutter n'en précise pas
DEFAULT_MODEL = CHAT_MODEL

# Adresses locales du serveur Ollama
OLLAMA_CHAT_URL = f"{OLLAMA_BASE_URL}/api/chat"
OLLAMA_TAGS_URL = f"{OLLAMA_BASE_URL}/api/tags"

ALLOWED_ROLES = {"user", "assistant", "system"}


# Un message de la conversation (historique)
class Message(BaseModel):
    role: str
    content: str


# Structure de la requête reçue depuis Flutter.
# - "messages" : historique complet (amélioration 1)
# - "question" : ancien format, conservé pour rester compatible
# - "model"    : modèle choisi dans Flutter (amélioration 4)
class ChatRequest(BaseModel):
    question: Optional[str] = None
    messages: Optional[List[Message]] = None
    model: Optional[str] = None


def build_messages(request: ChatRequest) -> list:
    """Construit la liste de messages envoyée à Ollama."""
    if request.messages:
        messages = [
            {"role": m.role, "content": m.content}
            for m in request.messages
            if m.role in ALLOWED_ROLES
        ]
    elif request.question and request.question.strip():
        messages = [{"role": "user", "content": request.question}]
    else:
        messages = []

    if not messages or not messages[-1]["content"].strip():
        raise HTTPException(
            status_code=400,
            detail="La question ne doit pas être vide",
        )
    return messages


def ndjson(obj: dict) -> str:
    """Une ligne JSON = un événement envoyé à Flutter."""
    return json.dumps(obj, ensure_ascii=False) + "\n"


# Endpoint pour vérifier que FastAPI fonctionne
@app.get("/")
def home():
    return {"message": "FastAPI fonctionne !"}


# Amélioration 4 : liste des modèles installés dans Ollama
@app.get("/models")
async def list_models():
    try:
        async with httpx.AsyncClient(timeout=10.0) as client:
            response = await client.get(OLLAMA_TAGS_URL)
            response.raise_for_status()
            data = response.json()
    except httpx.HTTPError as e:
        raise HTTPException(status_code=502, detail=f"Erreur Ollama : {str(e)}")

    # On écarte les modèles d'embeddings : ils ne savent pas "chatter"
    names = [
        m["name"]
        for m in data.get("models", [])
        if "embed" not in m["name"].lower()
    ]
    return {"models": names, "default": await asyncio.to_thread(resolve_model, DEFAULT_MODEL)}


# Endpoint du chatbot (réponse complète, avec historique)
@app.post("/chat")
async def chat(request: ChatRequest):
    payload = {
        "model": await asyncio.to_thread(resolve_model, request.model or DEFAULT_MODEL),
        "messages": build_messages(request),
        "stream": False,
    }

    try:
        async with httpx.AsyncClient(timeout=120.0) as client:
            response = await client.post(OLLAMA_CHAT_URL, json=payload)
            response.raise_for_status()
            data = response.json()
            answer = data["message"]["content"]
            return {"answer": answer}

    except httpx.HTTPError as e:
        raise HTTPException(status_code=502, detail=f"Erreur Ollama : {str(e)}")

    except (KeyError, ValueError):
        raise HTTPException(status_code=502, detail="Réponse Ollama invalide")


# Amélioration 3 : génération progressive (streaming)
# Chaque ligne envoyée est un objet JSON :
#   {"token": "..."}   un morceau de réponse
#   {"error": "..."}   une erreur
#   {"done": true}     fin de la réponse
@app.post("/chat/stream")
async def chat_stream(request: ChatRequest):
    payload = {
        "model": await asyncio.to_thread(resolve_model, request.model or DEFAULT_MODEL),
        "messages": build_messages(request),
        "stream": True,
    }

    async def generate():
        try:
            timeout = httpx.Timeout(120.0, connect=10.0)
            async with httpx.AsyncClient(timeout=timeout) as client:
                async with client.stream(
                    "POST", OLLAMA_CHAT_URL, json=payload
                ) as response:
                    if response.status_code != 200:
                        body = await response.aread()
                        detail = body.decode("utf-8", errors="ignore")
                        yield ndjson(
                            {"error": f"Ollama ({response.status_code}) : {detail}"}
                        )
                        return

                    async for raw_line in response.aiter_lines():
                        if not raw_line:
                            continue
                        data = json.loads(raw_line)

                        if "error" in data:
                            yield ndjson({"error": data["error"]})
                            return

                        token = data.get("message", {}).get("content", "")
                        if token:
                            yield ndjson({"token": token})

                        if data.get("done"):
                            break

            yield ndjson({"done": True})

        except httpx.HTTPError as e:
            yield ndjson({"error": f"Erreur Ollama : {str(e)}"})
        except ValueError:
            yield ndjson({"error": "Réponse Ollama invalide"})

    return StreamingResponse(generate(), media_type="application/x-ndjson")


# =============================================================================
# Chatbot EMSI : charger une brochure PDF puis l'interroger (RAG)
# =============================================================================
class RagRequest(BaseModel):
    doc_id: str
    question: str
    model: Optional[str] = None
    history: List[Message] = []


# Charger la brochure : la réponse est immédiate (202), l'indexation continue en arrière-plan
@app.post("/documents", status_code=202)
async def upload_document(
    background: BackgroundTasks,
    file: UploadFile = File(...),
    vision: str = Form("auto"),          # auto | all | off
):
    if not (file.filename or "").lower().endswith(".pdf"):
        raise HTTPException(status_code=400, detail="Le fichier doit être un PDF")
    data = await file.read()
    if not data.startswith(b"%PDF"):
        raise HTTPException(status_code=400, detail="Fichier PDF invalide")
    if len(data) > MAX_PDF_MB * 1024 * 1024:
        raise HTTPException(status_code=413, detail=f"PDF trop lourd (max {MAX_PDF_MB} Mo)")
    if vision not in ("auto", "all", "off"):
        vision = "auto"

    doc_id = rag.create_document(file.filename, data, vision)
    background.add_task(rag.run_indexing, doc_id)
    return rag.get_document(doc_id)


@app.get("/documents")
def list_documents():
    return {"documents": rag.list_documents()}


# État d'avancement (Flutter l'interroge toutes les 2 secondes)
@app.get("/documents/{doc_id}")
def get_document(doc_id: str):
    doc = rag.get_document(doc_id)
    if doc is None:
        raise HTTPException(status_code=404, detail="Document introuvable")
    return doc


@app.delete("/documents/{doc_id}")
def delete_document(doc_id: str):
    if not rag.delete_document(doc_id):
        raise HTTPException(status_code=404, detail="Document introuvable")
    return {"deleted": doc_id}


# Image d'une page du PDF : sert à afficher la source dans Flutter
@app.get("/documents/{doc_id}/pages/{page}")
def get_page_image(doc_id: str, page: int):
    path = rag.page_image(doc_id, page)
    if path is None:
        raise HTTPException(status_code=404, detail="Page introuvable")
    return FileResponse(path, media_type="image/jpeg")


# Poser une question sur la brochure : sources d'abord, puis réponse en streaming
@app.post("/rag/stream")
async def rag_chat_stream(request: RagRequest):
    if not request.question.strip():
        raise HTTPException(status_code=400, detail="La question ne doit pas être vide")
    history = [{"role": m.role, "content": m.content} for m in request.history]
    return StreamingResponse(
        rag.rag_stream(request.doc_id, request.question, request.model, history),
        media_type="application/x-ndjson",
    )
