"""Indexation d'un PDF : texte + tableaux + description des images -> vecteurs.

Pour chaque page du PDF on crée des "extraits" (chunks) de trois types :
  - texte    : texte extrait avec PyMuPDF, découpé en morceaux d'environ 900 caractères
  - tableau  : tableaux détectés par PyMuPDF, convertis en lignes "colonne | colonne"
  - image    : description de la page rendue en image, produite par un modèle multimodal
               (gemma3, llava...). C'est ce qui permet de répondre sur les
               infographies et les schémas, qu'un simple pypdf + embeddings ne verrait pas.
Chaque extrait garde son numéro de page : c'est ce qui permet d'afficher les sources.
"""
import base64
import re
import time
from pathlib import Path

import httpx
import pymupdf

from settings import EMBED_MODEL, OLLAMA_BASE_URL, VISION_MAX_PAGES, VISION_MODEL
from vector_store import VectorStore

VISION_PROMPT = (
    "Tu analyses une page d'une brochure de l'école EMSI. Décris précisément, en français, "
    "tout ce qui est visible : titres, tous les textes lus dans les images, chiffres clés "
    "(nombres, pourcentages), tableaux, et pour chaque schéma la liste de ses éléments et "
    "leurs relations. Pour une infographie, recopie chaque chiffre avec son libellé. "
    "Compte les éléments quand c'est utile. N'invente rien : si tu ne lis pas quelque chose, "
    "ne le mentionne pas."
)


# ----------------------------------------------------------------------------- Ollama
def short_error(error) -> str:
    """Message d'erreur httpx sans le lien d'aide inutile."""
    return str(error).split("\nFor more information")[0]


_tags_cache = {"time": 0.0, "names": []}


def installed_models() -> list:
    """Noms des modèles installés dans Ollama (mis en cache 20 s)."""
    if time.time() - _tags_cache["time"] < 20 and _tags_cache["names"]:
        return _tags_cache["names"]
    try:
        response = httpx.get(f"{OLLAMA_BASE_URL}/api/tags", timeout=10.0)
        response.raise_for_status()
        names = [m["name"] for m in response.json().get("models", [])]
    except Exception:
        return []                                     # Ollama éteint : on ne devine rien
    _tags_cache.update(time=time.time(), names=names)
    return names


def resolve_model(preferred: str) -> str:
    """Retourne le modèle réellement installé qui correspond au nom demandé.
    Exemple : "gemma3" demandé mais seul "gemma3:12b" est installé -> "gemma3:12b"
    (sinon Ollama répondrait « model not found »)."""
    names = [n for n in installed_models() if "embed" not in n.lower()]
    if not names or preferred in names or f"{preferred}:latest" in names:
        return preferred
    family = preferred.split(":")[0]
    for name in names:                                # même famille, autre taille
        if name.split(":")[0] == family:
            return name
    for name in names:                                # famille proche (gemma3 -> gemma3n)
        if name.startswith(family):
            return name
    return preferred


def vision_support(model: str):
    """True / False si Ollama sait dire que le modèle lit les images, None si on ne sait pas
    (anciennes versions d'Ollama qui n'indiquent pas les capacités)."""
    try:
        response = httpx.post(f"{OLLAMA_BASE_URL}/api/show",
                              json={"model": model, "name": model}, timeout=15.0)
        if response.status_code == 200:
            capabilities = response.json().get("capabilities")
            if isinstance(capabilities, list):
                return "vision" in capabilities
    except Exception:
        pass
    return None



def resolve_embed_model() -> str:
    """Modèle d'embeddings à utiliser : celui demandé (EMBED_MODEL) s'il est installé,
    sinon le premier modèle d'embeddings installé (ex. embeddinggemma)."""
    names = installed_models()
    if not names or EMBED_MODEL in names or f"{EMBED_MODEL}:latest" in names:
        return EMBED_MODEL
    for name in names:
        if "embed" in name.lower():
            return name
    return EMBED_MODEL


def embed_prefix(model: str, is_query: bool) -> str:
    """Certains modèles d'embeddings attendent un préfixe différent pour la question et pour
    les extraits : l'utiliser améliore nettement la recherche."""
    name = model.lower()
    if "embeddinggemma" in name:
        return "task: search result | query: " if is_query else "title: none | text: "
    if "nomic" in name:
        return "search_query: " if is_query else "search_document: "
    return ""


def ollama_embed(texts: list, model: str = None, is_query: bool = False) -> list:
    """Transforme des textes en vecteurs (embeddings) avec Ollama."""
    model = model or resolve_embed_model()
    prefix = embed_prefix(model, is_query)
    response = httpx.post(
        f"{OLLAMA_BASE_URL}/api/embed",
        json={"model": model, "input": [prefix + t for t in texts]},
        timeout=180.0,
    )
    response.raise_for_status()
    return response.json()["embeddings"]


def embed_in_batches(texts: list, model: str, batch_size: int = 16) -> list:
    vectors = []
    for start in range(0, len(texts), batch_size):
        vectors.extend(ollama_embed(texts[start:start + batch_size], model))
    return vectors


def describe_image(image_bytes: bytes, model: str) -> str:
    """Demande à un modèle multimodal de décrire une page (texte des images, schémas, chiffres)."""
    payload = {
        "model": model,
        "stream": False,
        "options": {"temperature": 0},
        "messages": [{
            "role": "user",
            "content": VISION_PROMPT,
            "images": [base64.b64encode(image_bytes).decode("ascii")],
        }],
    }
    response = httpx.post(f"{OLLAMA_BASE_URL}/api/chat", json=payload, timeout=900.0)
    response.raise_for_status()
    return response.json()["message"]["content"].strip()


# ----------------------------------------------------------------------------- extraction
def split_text(text: str, size: int = 900, overlap: int = 150) -> list:
    """Découpe un texte en morceaux d'environ `size` caractères, avec un léger chevauchement."""
    lines = [re.sub(r"[ \t]+", " ", line).strip() for line in text.splitlines()]
    lines = [line for line in lines if line]
    chunks, current = [], ""
    for line in lines:
        if len(current) + len(line) + 1 <= size:
            current = f"{current}\n{line}".strip()
            continue
        if current:
            chunks.append(current)
        tail = current[-overlap:] if current else ""
        current = f"{tail}\n{line}".strip()
        while len(current) > size:                   # ligne très longue
            chunks.append(current[:size])
            current = current[size - overlap:]
    if current:
        chunks.append(current)
    return chunks


def extract_tables(page) -> list:
    """Tableaux de la page sous forme de lignes 'cellule | cellule'."""
    tables = []
    try:
        for table in page.find_tables(strategy="lines").tables:
            lines = []
            for row in table.extract():
                cells = [(c or "").replace("\n", " ").strip() for c in row]
                if any(cells):
                    lines.append(" | ".join(cells))
            if len(lines) >= 2:
                tables.append("\n".join(lines))
    except Exception:
        pass                                          # pas de tableau exploitable sur cette page
    return tables


def render_page_image(page, max_side: int = 1600) -> bytes:
    """Page rendue en JPEG : sert à la fois au modèle de vision et à l'affichage dans Flutter
    (un JPEG pèse environ 5 à 10 fois moins qu'un PNG sur une page illustrée)."""
    rect = page.rect
    zoom = min(2.0, max_side / max(rect.width, rect.height))
    pixmap = page.get_pixmap(matrix=pymupdf.Matrix(zoom, zoom), alpha=False)
    return pixmap.tobytes("jpeg", jpg_quality=82)


def needs_vision(page, text: str, mode: str) -> bool:
    """Décide si une page doit être décrite par le modèle multimodal (lent : ~1 appel par page).

    'off' : jamais ; 'all' : toutes les pages ; 'auto' (par défaut) : seulement si le texte extrait
    ne suffit probablement pas, c'est-à-dire pour
      - une page presque sans texte mais avec des images (le texte est peut-être dans l'image) ;
      - une page "fragmentée" : beaucoup de lignes très courtes (chiffres, libellés, légendes),
        typique d'une infographie ou d'un schéma. Dans ce cas le texte extrait contient bien
        les mots, mais plus le lien entre eux ("19" n'est plus relié à "CAMPUS AU MAROC").
    Une page de texte courant (lignes longues) n'a pas besoin de vision."""
    if mode == "off":
        return False
    if mode == "all":
        return True

    if len(text.strip()) < 200:
        return len(page.get_images(full=True)) > 0 or len(page.get_drawings()) > 25

    lengths = sorted(len(line.strip()) for line in text.splitlines() if line.strip())
    if len(lengths) >= 5:
        median = lengths[len(lengths) // 2]
        short_ratio = sum(1 for n in lengths if n <= 20) / len(lengths)
        return median <= 20 or short_ratio >= 0.6
    return False


# ----------------------------------------------------------------------------- pipeline
def index_pdf(pdf_path: Path, doc_dir: Path, vision_mode: str, on_progress) -> dict:
    """Lit le PDF, crée les extraits, calcule les vecteurs et sauvegarde l'index.
    `on_progress(**champs)` met à jour l'état affiché dans Flutter."""
    pdf = pymupdf.open(pdf_path)
    total = pdf.page_count
    on_progress(status="processing", pages_total=total, pages_done=0)

    pages_dir = doc_dir / "pages"
    pages_dir.mkdir(exist_ok=True)

    chunks, warnings = [], []
    vision_enabled = vision_mode != "off"
    vision_calls = 0
    vision_model = resolve_model(VISION_MODEL)
    if vision_enabled and vision_support(vision_model) is False:
        vision_enabled = False
        warnings.append(
            f"Le modèle « {vision_model} » ne lit pas les images : les infographies et schémas "
            f"ne sont pas analysés. Utilise un modèle multimodal (ex. gemma3:4b ou plus) via la "
            f"variable VISION_MODEL.")

    for number, page in enumerate(pdf, start=1):
        text = page.get_text("text") or ""
        image = render_page_image(page)
        (pages_dir / f"{number}.jpg").write_bytes(image)   # sert à afficher la source dans Flutter

        for part in split_text(text):
            chunks.append({"page": number, "type": "texte", "text": part})
        for table in extract_tables(page):
            for part in split_text(table, size=1200, overlap=0):
                chunks.append({"page": number, "type": "tableau", "text": part})

        if vision_enabled and needs_vision(page, text, vision_mode):
            if vision_mode == "auto" and vision_calls >= VISION_MAX_PAGES:
                vision_enabled = False
                warnings.append(
                    f"Limite de {VISION_MAX_PAGES} pages analysées atteinte : les pages "
                    f"suivantes sont indexées sans analyse visuelle (variable VISION_MAX_PAGES).")
            else:
                vision_calls += 1
                try:
                    description = describe_image(image, vision_model)
                    for part in split_text(description, size=1000, overlap=100):
                        chunks.append({"page": number, "type": "image", "text": part})
                except Exception as error:
                    warnings.append(
                        f"Page {number} : analyse visuelle impossible ({short_error(error)})")
                    if (isinstance(error, httpx.HTTPStatusError)
                            and error.response.status_code == 404):
                        vision_enabled = False
                        warnings.append(
                            f"Modèle de vision « {vision_model} » introuvable : "
                            f"lance `ollama pull {vision_model}`. Les images ne sont pas analysées.")
        on_progress(pages_done=number, warnings=list(warnings))

    pdf.close()
    if not chunks:
        raise ValueError("Aucun contenu exploitable dans ce PDF")

    for index, chunk in enumerate(chunks):
        chunk["id"] = index

    embed_model = resolve_embed_model()
    on_progress(status="embedding", chunks=len(chunks), embed_model=embed_model)
    store = VectorStore()
    store.add(chunks, embed_in_batches([c["text"] for c in chunks], embed_model))
    store.save(doc_dir)

    counts = {kind: sum(1 for c in chunks if c["type"] == kind)
              for kind in ("texte", "tableau", "image")}
    return {"store": store, "chunks": len(chunks), "counts": counts, "warnings": warnings}
