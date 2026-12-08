"""RAG (Retrieval-Augmented Generation) : retrouver les bons extraits puis laisser le LLM répondre.

Étapes d'une question :
  1. la question est transformée en vecteur (embedding)
  2. on cherche les extraits les plus proches (similarité cosinus) dans l'index du PDF
  3. on donne ces extraits au LLM avec la consigne de répondre uniquement avec eux
  4. on renvoie à Flutter d'abord les SOURCES (page + type), puis la réponse mot par mot
"""
import asyncio
import json
import shutil
import threading
import time
import uuid
from pathlib import Path
from typing import Optional

import httpx

from index_documents import index_pdf, ollama_embed, resolve_model, short_error
from settings import CHAT_MODEL, DATA_DIR, EMBED_MODEL, MIN_SCORE, OLLAMA_BASE_URL, TOP_K
from vector_store import VectorStore

DOCS: dict = {}          # id -> informations affichées dans Flutter
STORES: dict = {}        # id -> VectorStore en mémoire
_lock = threading.Lock()

SYSTEM_PROMPT = (
    "Tu es l'assistant de l'EMSI (École Marocaine des Sciences de l'Ingénieur). "
    "Réponds uniquement à partir des EXTRAITS de la brochure fournis par l'utilisateur. "
    "Les extraits de type « image » sont des descriptions d'infographies et de schémas ; "
    "ceux de type « tableau » contiennent des données structurées. "
    "Cite toujours la page source entre parenthèses, par exemple (p. 4). "
    "Si les extraits ne permettent pas de répondre (question sans rapport avec la brochure, ou "
    "information absente), commence ta réponse par " + "[HORS_BROCHURE]" + " suivi d'une courte "
    "phrase disant que tu ne trouves pas l'information dans la brochure, sans citer de page. "
    "Dans tous les autres cas, n'écris jamais ce marqueur. "
    "Réponds en français, de façon claire et concise."
)

# Marqueur écrit par le modèle quand les extraits ne répondent pas à la question : le serveur le
# retire et n'envoie alors AUCUNE source (une source doit avoir réellement servi à répondre).
OFF_TOPIC_MARKER = "[HORS_BROCHURE]"
NOT_FOUND_TEXT = "Je ne trouve pas d'information à ce sujet dans le document."


def marker_state(buffer: str):
    """Début de la réponse : "off" (le marqueur est là), "on" (réponse normale) ou None (trop tôt)."""
    start = buffer.lstrip()
    if start.startswith(OFF_TOPIC_MARKER):
        return "off"
    if OFF_TOPIC_MARKER.startswith(start):      # début possible du marqueur : on attend la suite
        return None
    return "on"


def ndjson(obj: dict) -> str:
    return json.dumps(obj, ensure_ascii=False) + "\n"


# ----------------------------------------------------------------------------- registre
def _doc_dir(doc_id: str) -> Path:
    return DATA_DIR / doc_id


def _save_meta(doc_id: str) -> None:
    meta = DOCS[doc_id]
    (_doc_dir(doc_id) / "meta.json").write_text(
        json.dumps(meta, ensure_ascii=False), encoding="utf-8")


def _update(doc_id: str, **fields) -> None:
    with _lock:
        DOCS[doc_id].update(fields)
        _save_meta(doc_id)


def load_existing() -> None:
    """Au démarrage du serveur : recharge les brochures déjà indexées."""
    if not DATA_DIR.exists():
        return
    for meta_file in DATA_DIR.glob("*/meta.json"):
        try:
            meta = json.loads(meta_file.read_text(encoding="utf-8"))
            doc_id = meta["id"]
            if meta["status"] == "ready":
                STORES[doc_id] = VectorStore.load(meta_file.parent)
            elif meta["status"] in ("processing", "embedding"):
                meta["status"] = "error"
                meta["error"] = "Indexation interrompue (serveur redémarré). Recharge le PDF."
            DOCS[doc_id] = meta
        except Exception:
            continue          # dossier corrompu : on l'ignore


def create_document(filename: str, data: bytes, vision_mode: str) -> str:
    doc_id = uuid.uuid4().hex[:12]
    folder = _doc_dir(doc_id)
    folder.mkdir(parents=True, exist_ok=True)
    (folder / "document.pdf").write_bytes(data)
    with _lock:
        DOCS[doc_id] = {
            "id": doc_id, "name": filename, "status": "processing",
            "pages_total": 0, "pages_done": 0, "chunks": 0, "counts": {},
            "vision": vision_mode, "embed_model": None, "warnings": [], "error": None,
            "created_at": time.time(),
        }
        _save_meta(doc_id)
    return doc_id


def run_indexing(doc_id: str) -> None:
    """Exécutée en arrière-plan : Flutter suit l'avancement avec GET /documents/{id}."""
    folder = _doc_dir(doc_id)
    try:
        result = index_pdf(
            folder / "document.pdf", folder, DOCS[doc_id]["vision"],
            lambda **fields: _update(doc_id, **fields))
        STORES[doc_id] = result["store"]
        _update(doc_id, status="ready", chunks=result["chunks"],
                counts=result["counts"], warnings=result["warnings"])
    except httpx.HTTPError as error:
        _update(doc_id, status="error",
                error=f"Ollama a refusé le calcul des embeddings : {short_error(error)}. "
                      f"Vérifie qu'un modèle d'embeddings est installé "
                      f"(`ollama pull embeddinggemma` ou `ollama pull {EMBED_MODEL}`).")
    except Exception as error:
        _update(doc_id, status="error", error=str(error))


def list_documents() -> list:
    return sorted(DOCS.values(), key=lambda d: d["created_at"], reverse=True)


def get_document(doc_id: str) -> Optional[dict]:
    return DOCS.get(doc_id)


def delete_document(doc_id: str) -> bool:
    with _lock:
        if doc_id not in DOCS:
            return False
        DOCS.pop(doc_id)
        STORES.pop(doc_id, None)
    shutil.rmtree(_doc_dir(doc_id), ignore_errors=True)
    return True


def page_image(doc_id: str, page: int) -> Optional[Path]:
    path = _doc_dir(doc_id) / "pages" / f"{page}.jpg"
    return path if doc_id in DOCS and path.is_file() else None


# ----------------------------------------------------------------------------- question
def build_messages(question: str, hits: list, history: list) -> list:
    passages = "\n\n".join(
        f"[Extrait {i} — page {h['page']} — {h['type']}]\n{h['text']}"
        for i, h in enumerate(hits, start=1))
    messages = [{"role": "system", "content": SYSTEM_PROMPT}]
    messages += [{"role": m["role"], "content": m["content"]}
                 for m in history[-6:] if m.get("role") in ("user", "assistant")]
    messages.append({"role": "user",
                     "content": f"EXTRAITS DE LA BROCHURE :\n{passages}\n\nQUESTION : {question}"})
    return messages


def unique_sources(hits: list) -> list:
    """Une source par couple (page, type), en gardant le meilleur extrait."""
    seen, sources = set(), []
    for h in hits:
        key = (h["page"], h["type"])
        if key in seen:
            continue
        seen.add(key)
        sources.append({"page": h["page"], "type": h["type"],
                        "score": round(h["score"], 3), "excerpt": h["text"][:500]})
    return sources


async def rag_stream(doc_id: str, question: str, model: Optional[str], history: list):
    """Événements envoyés à Flutter (une ligne JSON chacun) :
    {"sources": [...]}  puis  {"token": "..."} (plusieurs)  puis  {"done": true}  ou  {"error": "..."}"""
    meta = DOCS.get(doc_id)
    if meta is None or meta["status"] != "ready":
        yield ndjson({"error": "Brochure introuvable ou pas encore prête."})
        return

    try:
        # même modèle que pour l'indexation, sinon les vecteurs ne sont pas comparables
        query_vector = (await asyncio.to_thread(
            ollama_embed, [question], meta.get("embed_model"), True))[0]
    except Exception as error:
        yield ndjson({"error": f"Calcul de l'embedding impossible ({short_error(error)}). "
                               f"Vérifie que le modèle d'embeddings est installé."})
        return

    # 1) les extraits les plus proches de la question ; 2) on écarte ceux qui sont trop éloignés
    hits = [h for h in STORES[doc_id].search(query_vector, TOP_K) if h["score"] >= MIN_SCORE]
    if not hits:
        yield ndjson({"sources": []})
        yield ndjson({"token": NOT_FOUND_TEXT})
        yield ndjson({"done": True})
        return
    sources = unique_sources(hits)

    chat_model = await asyncio.to_thread(resolve_model, model or CHAT_MODEL)
    payload = {"model": chat_model, "stream": True,
               "options": {"temperature": 0.1},
               "messages": build_messages(question, hits, history)}
    try:
        timeout = httpx.Timeout(180.0, connect=10.0)
        async with httpx.AsyncClient(timeout=timeout) as client:
            async with client.stream("POST", f"{OLLAMA_BASE_URL}/api/chat", json=payload) as response:
                if response.status_code != 200:
                    body = (await response.aread()).decode("utf-8", errors="ignore")
                    yield ndjson({"error": f"Ollama ({response.status_code}) : {body}"})
                    return
                buffer, decided = "", False
                async for raw in response.aiter_lines():
                    if not raw:
                        continue
                    data = json.loads(raw)
                    if "error" in data:
                        yield ndjson({"error": data["error"]})
                        return
                    token = data.get("message", {}).get("content", "")
                    if token and decided:
                        yield ndjson({"token": token})
                    elif token:
                        # on lit le début de la réponse avant d'envoyer les sources :
                        # si le modèle écrit le marqueur, la question est hors sujet
                        buffer += token
                        state = marker_state(buffer)
                        if state == "off":
                            yield ndjson({"sources": []})
                            rest = buffer.lstrip()[len(OFF_TOPIC_MARKER):].lstrip()
                            if rest:
                                yield ndjson({"token": rest})
                            decided = True
                        elif state == "on":
                            yield ndjson({"sources": sources})
                            yield ndjson({"token": buffer})
                            decided = True
                    if data.get("done"):
                        break
                if not decided:                       # réponse très courte, jamais tranchée
                    yield ndjson({"sources": sources})
                    if buffer:
                        yield ndjson({"token": buffer})
        yield ndjson({"done": True})
    except httpx.HTTPError as error:
        yield ndjson({"error": f"Erreur Ollama : {short_error(error)}"})
    except ValueError:
        yield ndjson({"error": "Réponse Ollama invalide"})
