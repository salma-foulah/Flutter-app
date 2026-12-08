"""Paramètres du backend. Chaque valeur peut être changée avec une variable d'environnement,
par exemple (PowerShell) :  $env:VISION_MODEL = "llava"
"""
import os
from pathlib import Path

OLLAMA_BASE_URL = os.getenv("OLLAMA_BASE_URL", "http://localhost:11434")

CHAT_MODEL = os.getenv("CHAT_MODEL", "gemma3")               # répond aux questions
EMBED_MODEL = os.getenv("EMBED_MODEL", "nomic-embed-text")   # transforme le texte en vecteurs (si absent, un modèle "embed" installé est choisi, ex. embeddinggemma)
# Décrit les images / infographies. Par défaut : le même modèle que le chat (Gemma 3 en 4b ou plus
# lit les images). Si ton modèle de chat ne les lit pas (gemma3:1b, gemma2...), change-le ici.
VISION_MODEL = os.getenv("VISION_MODEL", CHAT_MODEL)

VISION_MAX_PAGES = int(os.getenv("VISION_MAX_PAGES", "20"))     # plafond du mode auto (la vision est lente)
# Similarité cosinus minimale (0 à 1) pour qu'un extrait compte : en dessous, la question est jugée
# sans rapport avec le document et aucune source n'est affichée. 0 = désactivé (le modèle décide seul).
MIN_SCORE = float(os.getenv("RAG_MIN_SCORE", "0"))
TOP_K = int(os.getenv("RAG_TOP_K", "6"))                     # nombre d'extraits donnés au LLM
DATA_DIR = Path(os.getenv("RAG_DATA_DIR", Path(__file__).parent / "data"))
MAX_PDF_MB = int(os.getenv("MAX_PDF_MB", "100"))
