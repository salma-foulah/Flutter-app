"""Mini base vectorielle (numpy) : stockage des extraits + recherche par similarité cosinus.

Même principe que dans le cours (LLM, pages 10 à 19) :
    cos(A, B) = (A . B) / (|A| |B|)
Si l'on normalise tous les vecteurs (|A| = 1), le cosinus devient un simple produit scalaire,
donc une seule multiplication matrice x vecteur donne la similarité avec TOUS les extraits.
"""
import json
from pathlib import Path

import numpy as np


class VectorStore:
    def __init__(self):
        self.chunks: list = []                       # [{"id", "page", "type", "text"}, ...]
        self.matrix = np.zeros((0, 0), dtype=np.float32)

    @staticmethod
    def _normalize(m: np.ndarray) -> np.ndarray:
        norms = np.linalg.norm(m, axis=1, keepdims=True)
        norms[norms == 0] = 1.0
        return m / norms

    def add(self, chunks: list, embeddings: list) -> None:
        vectors = self._normalize(np.asarray(embeddings, dtype=np.float32))
        self.chunks.extend(chunks)
        self.matrix = vectors if self.matrix.size == 0 else np.vstack([self.matrix, vectors])

    def search(self, query_embedding: list, k: int = 6) -> list:
        if not self.chunks:
            return []
        q = self._normalize(np.asarray([query_embedding], dtype=np.float32))[0]
        scores = self.matrix @ q                     # similarité cosinus avec chaque extrait
        best = np.argsort(-scores)[:k]
        return [{**self.chunks[i], "score": float(scores[i])} for i in best]

    def save(self, folder: Path) -> None:
        (folder / "chunks.json").write_text(
            json.dumps(self.chunks, ensure_ascii=False), encoding="utf-8")
        np.save(folder / "embeddings.npy", self.matrix)

    @classmethod
    def load(cls, folder: Path) -> "VectorStore":
        store = cls()
        store.chunks = json.loads((folder / "chunks.json").read_text(encoding="utf-8"))
        store.matrix = np.load(folder / "embeddings.npy")
        return store
