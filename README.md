# fluttersmartapp

Smart Application Flutter avec chatbot IA : **Flutter → FastAPI → Ollama (llama3.2)**, historique sauvegardé dans **Supabase**.

## Fonctionnalités du chatbot

- Conversation avec historique (les messages précédents sont renvoyés à Ollama)
- Interface à bulles (utilisateur à droite, IA à gauche)
- Réponse en streaming (affichage mot par mot) avec bouton Arrêter
- Choix du modèle parmi ceux installés dans Ollama
- Historique des conversations enregistré dans Supabase (tiroir « Historique »)

## Lancer le projet (dans cet ordre)

1. **Ollama** : `ollama pull llama3.2` puis vérifier avec `ollama run llama3.2`
2. **Supabase** : tables créées via `supabase/chat_history.sql` (déjà appliqué sur le projet)
3. **FastAPI** :
   ```bash
   cd ollama_backend
   py -m pip install -r requirements.txt
   py -m uvicorn main:app --reload --host 0.0.0.0 --port 8000
   ```
   Swagger : http://127.0.0.1:8000/docs
4. **Flutter** : `flutter pub get` puis `flutter run`, et ouvrir **Chat** depuis le Drawer.

## Endpoints FastAPI

| Méthode | Route          | Rôle                                         |
|---------|----------------|----------------------------------------------|
| GET     | `/`            | Vérifier que le serveur fonctionne           |
| GET     | `/models`      | Lister les modèles Ollama installés          |
| POST    | `/chat`        | Réponse complète (`messages`, `model`)       |
| POST    | `/chat/stream` | Réponse en streaming (une ligne JSON/token)  |

Adresse du backend dans Flutter : `10.0.2.2:8000` (émulateur Android), `127.0.0.1:8000` (Web / Windows).
