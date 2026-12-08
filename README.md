# fluttersmartapp

Smart Application Flutter avec deux chatbots IA, **Flutter → FastAPI → Ollama**, et authentification **Supabase**.

Un seul écran de chat, **Chat** (Drawer), qui sert à deux usages :

- **Chat libre** (Gemma) : historique Supabase, bulles, streaming, choix du modèle.
- **Chat sur un PDF** (RAG) : le bouton **Importer un PDF**, en haut de l'écran, envoie la brochure au backend ; dès qu'elle est prête, les réponses s'appuient sur elle (texte, tableaux/schémas, images/infographies) et affichent leurs **sources**. L'interrupteur « Répondre à partir du PDF » permet de revenir au chat libre.

## Lancer le projet (dans cet ordre)

1. **Ollama** — installer les modèles une seule fois :
   ```bash
   ollama pull gemma3              # réponses ET lecture des images (Gemma 3 : 4b et plus lisent les images, pas la 1b)
   ollama pull embeddinggemma      # embeddings (recherche dans la brochure) ; nomic-embed-text marche aussi
   ```
   Le backend utilise le modèle Gemma 3 **réellement installé** (ex. `gemma3:12b`) même si tu n'as pas la version « latest ».
   Autre Gemma, ou vision séparée du chat (PowerShell, avant de lancer le backend) :
   ```powershell
   $env:CHAT_MODEL   = "gemma3:12b"   # modèle des réponses
   $env:VISION_MODEL = "gemma3:12b"   # modèle qui décrit les images (doit être multimodal)
   ```
   Un modèle sans vision (gemma2, gemma3:1b) fonctionne pour le texte, mais les infographies ne seront pas analysées (un avertissement s'affiche dans l'application).
2. **Supabase** : tables créées par `supabase/chat_history.sql` (déjà appliqué sur le projet).
3. **FastAPI** :
   ```bash
   cd ollama_backend
   py -m pip install -r requirements.txt
   py -m uvicorn main:app --reload --host 0.0.0.0 --port 8000
   ```
   Swagger : http://127.0.0.1:8000/docs
4. **Flutter** : `flutter pub get`, puis choisir l'appareil :
   - `flutter run -d windows` : **recommandé pour la démonstration** (réponse en streaming mot par mot, pas de souci de CORS) ;
   - `flutter run -d chrome` : fonctionne aussi (CORS déjà autorisé par le backend) ; la réponse peut arriver d'un bloc au lieu de mot par mot ;
   - émulateur Android : le backend est joint via `10.0.2.2:8000` (voir `lib/api_config.dart`).
   Si `flutter pub get` refuse la version de `file_picker`, lance `flutter pub add file_picker` ; seul `lib/pdf_picker.dart` utilise ce package.

## Chatbot EMSI : démonstration

1. Drawer → **Chat** → **Importer un PDF** → choisir `Brochure-EMSI.pdf`.
2. La barre de progression suit l'indexation (40 pages ; la partie « vision » est la plus lente).
3. Poser les trois questions de test (boutons de suggestion) et toucher une **source** pour voir la page du PDF :

| Test | Question | Réponse attendue | Où dans la brochure |
|---|---|---|---|
| Texte | En quelle année l'EMSI a-t-elle été créée et dans quelle ville ? | Avril 1986, Casablanca | p. 4 (frise) |
| Schéma | Combien de filières principales, lesquelles ? | 6 : IIR, IAII, GI, GESI, GC, GF | p. 9 |
| Infographie | Combien de campus, centres de carrières, élèves ingénieurs ? | 19, 6, plus de 16 000 | p. 4 |

## Choix techniques (à savoir expliquer)

- **PyMuPDF** lit le PDF page par page : texte, rendu de la page en image JPEG, détection des tableaux.
- **Découpage** en extraits d'environ 900 caractères avec chevauchement ; chaque extrait garde sa **page** et son **type** (`texte`, `tableau`, `image`) → c'est ce qui permet d'afficher les sources.
- **Embeddings** `embeddinggemma` (Ollama, détecté automatiquement ; `nomic-embed-text` marche aussi) : chaque extrait devient un vecteur.
- **Base vectorielle maison (numpy)** dans `vector_store.py` : vecteurs normalisés, donc la **similarité cosinus** (cours, pages 10 à 19) se calcule par un simple produit matrice × vecteur. Choisie plutôt que ChromaDB : aucune dépendance native à compiler sous Windows, et le principe reste visible dans le code.
- **Images et infographies** : un simple pypdf + embeddings ne les « voit » pas. Sur la page 4 par exemple, le texte extrait contient « 19 » et « CAMPUS AU MAROC » mais **séparés** : le lien entre chiffre et libellé est perdu. On fait donc décrire la page par un **modèle multimodal** (Gemma 3, `VISION_MODEL`), et cette description est indexée comme un extrait de type `image`.
- **Analyse visuelle ciblée** (`needs_vision`) : lente (un appel par page), elle n'est lancée que sur les pages « fragmentées » (beaucoup de lignes très courtes) ou quasi vides avec images : 11 pages sur 40 pour cette brochure. Interrupteur dans l'application, ou `vision=all` / `off` côté API.
- **RAG** : la question est vectorisée, les 6 extraits les plus proches sont donnés au LLM avec la consigne de **répondre uniquement avec eux et de citer les pages** ; Flutter reçoit d'abord les sources, puis la réponse mot par mot (NDJSON).
- **Indexation en arrière-plan** : `POST /documents` répond tout de suite (202) ; Flutter interroge `GET /documents/{id}` toutes les 2 secondes pour la progression. L'index est sauvegardé dans `ollama_backend/data/` et rechargé au redémarrage.

## Comprendre les « sources »

Une source est un **extrait du PDF qui a réellement servi à construire la réponse**. Chaque pastille (« p. 4 · image ») indique la page et la façon dont l'extrait a été produit :

- **texte** : lu directement dans le texte du PDF ;
- **tableau** : tableau détecté dans la page, mis en lignes « colonne | colonne » ;
- **image** : description écrite par le modèle de vision (Gemma) à partir de l'image de la page (infographies, schémas).

Comment elles sont trouvées : la question est transformée en vecteur ; le backend compare ce vecteur à celui de chaque extrait (similarité cosinus) et garde les 6 plus proches ; ces extraits sont donnés au modèle, qui doit répondre uniquement avec eux. Si le modèle estime qu'ils ne répondent pas à la question (hors sujet, information absente), il l'indique et **aucune source n'est affichée**. Variable `RAG_MIN_SCORE` (0 à 1) : en dessous de ce score de proximité, la question est jugée sans rapport avec le document sans même interroger le modèle (0 = désactivé).

## Endpoints FastAPI

| Méthode | Route | Rôle |
|---|---|---|
| GET | `/` | Vérifier que le serveur fonctionne |
| GET | `/models` | Modèles de chat installés dans Ollama |
| POST | `/chat` | Réponse complète (`messages`, `model`) |
| POST | `/chat/stream` | Réponse en streaming |
| POST | `/documents` | Charger un PDF (multipart `file`, `vision` = auto / all / off) |
| GET | `/documents`, `/documents/{id}` | Liste / état d'avancement |
| GET | `/documents/{id}/pages/{n}` | Image de la page n (affichage des sources) |
| DELETE | `/documents/{id}` | Supprimer une brochure |
| POST | `/rag/stream` | Question sur la brochure : sources puis réponse |

Variables d'environnement : `CHAT_MODEL`, `EMBED_MODEL`, `VISION_MODEL`, `VISION_MAX_PAGES` (20), `RAG_TOP_K` (6), `RAG_MIN_SCORE` (0), `OLLAMA_BASE_URL`.
Adresse du backend dans Flutter (`lib/api_config.dart`) : `10.0.2.2:8000` (émulateur Android), `127.0.0.1:8000` (Web / Windows).
