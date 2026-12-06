import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';

/// Un message de la conversation ("user" ou "assistant").
class ChatMessage {
  final String role;
  String content;

  ChatMessage({required this.role, required this.content});

  Map<String, String> toJson() => {'role': role, 'content': content};
}

class AIChatPage extends StatefulWidget {
  const AIChatPage({super.key});

  @override
  State<AIChatPage> createState() => _AIChatPageState();
}

class _AIChatPageState extends State<AIChatPage> {
  // Émulateur Android : 10.0.2.2 ; Windows / Web : 127.0.0.1
  // (pour un téléphone réel, remplace par l'IP de ton PC, ex. http://192.168.1.20:8000)
  static String get _baseUrl =>
      (!kIsWeb && defaultTargetPlatform == TargetPlatform.android)
          ? 'http://10.0.2.2:8000'
          : 'http://127.0.0.1:8000';

  // Nombre maximum de messages renvoyés à Ollama (évite un contexte trop gros)
  static const int _maxHistory = 20;

  final TextEditingController _controller = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();

  final List<ChatMessage> _messages = [];
  bool _isStreaming = false;
  bool _stoppedByUser = false;
  http.Client? _client;

  // Choix du modèle
  List<String> _models = ['llama3.2'];
  String _selectedModel = 'llama3.2';

  // Historique Supabase
  String? _conversationId;
  List<Map<String, dynamic>> _conversations = [];

  SupabaseClient get _db => Supabase.instance.client;
  bool get _canPersist => _db.auth.currentUser != null;

  @override
  void initState() {
    super.initState();
    _loadModels();
    _loadConversations();
  }

  @override
  void dispose() {
    _client?.close();
    _controller.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // 4. Sélection du modèle
  // ---------------------------------------------------------------------------
  Future<void> _loadModels() async {
    try {
      final response = await http
          .get(Uri.parse('$_baseUrl/models'))
          .timeout(const Duration(seconds: 10));
      if (response.statusCode != 200 || !mounted) return;

      final data = jsonDecode(utf8.decode(response.bodyBytes));
      final models = List<String>.from(data['models'] as List);
      if (models.isEmpty) return;

      setState(() {
        _models = models;
        if (!models.contains(_selectedModel)) {
          // "llama3.2" -> "llama3.2:latest"
          _selectedModel = models.firstWhere(
            (m) => m.startsWith(_selectedModel),
            orElse: () => models.first,
          );
        }
      });
    } catch (e) {
      debugPrint('Impossible de charger les modèles : $e');
    }
  }

  // ---------------------------------------------------------------------------
  // 1 + 3. Envoi du message avec historique et réponse en streaming
  // ---------------------------------------------------------------------------
  Future<void> _sendMessage() async {
    final question = _controller.text.trim();
    if (question.isEmpty || _isStreaming) return;

    _controller.clear();
    final userMsg = ChatMessage(role: 'user', content: question);
    final botMsg = ChatMessage(role: 'assistant', content: '');

    // Historique envoyé à Ollama = messages précédents + la nouvelle question
    final history = [..._messages, userMsg];
    final toSend = history.length > _maxHistory
        ? history.sublist(history.length - _maxHistory)
        : history;

    setState(() {
      _messages.add(userMsg);
      _messages.add(botMsg);
      _isStreaming = true;
      _stoppedByUser = false;
    });
    _scrollToBottom();

    final conversationId = await _ensureConversation(question);
    _saveMessage(conversationId, userMsg);

    final client = http.Client();
    _client = client;
    var failed = false;

    try {
      final request = http.Request('POST', Uri.parse('$_baseUrl/chat/stream'))
        ..headers['Content-Type'] = 'application/json'
        ..body = jsonEncode({
          'model': _selectedModel,
          'messages': toSend.map((m) => m.toJson()).toList(),
        });

      final response =
          await client.send(request).timeout(const Duration(seconds: 130));

      if (response.statusCode != 200) {
        throw Exception('Erreur du serveur : ${response.statusCode}');
      }

      // Le serveur envoie une ligne JSON par événement : {"token": "..."}
      final lines = response.stream
          .transform(utf8.decoder)
          .transform(const LineSplitter());

      await for (final line in lines) {
        if (!mounted) break;
        if (line.trim().isEmpty) continue;

        final data = jsonDecode(line) as Map<String, dynamic>;
        if (data['error'] != null) {
          throw Exception(data['error']);
        }

        final token = data['token'] as String?;
        if (token != null) {
          setState(() => botMsg.content += token);
          _scrollToBottom();
        }
      }
    } catch (e) {
      if (!_stoppedByUser) {
        failed = true;
        if (mounted) {
          setState(() {
            final prefix = botMsg.content.isEmpty ? '' : '\n\n';
            botMsg.content += '$prefix⚠️ Erreur : $e';
          });
        }
      }
    } finally {
      client.close();
      if (_client == client) _client = null;
      if (mounted) setState(() => _isStreaming = false);
    }

    // Arrêt avant le premier mot : on retire la bulle vide
    if (botMsg.content.isEmpty && mounted) {
      setState(() => _messages.remove(botMsg));
    }

    // 5. Sauvegarde de la réponse (si elle est complète ou arrêtée par l'utilisateur)
    if (!failed && botMsg.content.isNotEmpty) {
      _saveMessage(conversationId, botMsg);
    }
  }

  void _stopStreaming() {
    _stoppedByUser = true;
    _client?.close();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController
            .jumpTo(_scrollController.position.maxScrollExtent);
      }
    });
  }

  // ---------------------------------------------------------------------------
  // 5. Historique dans Supabase
  // ---------------------------------------------------------------------------
  Future<String?> _ensureConversation(String firstQuestion) async {
    if (_conversationId != null) return _conversationId;
    if (!_canPersist) return null;

    try {
      final title = firstQuestion.length > 40
          ? '${firstQuestion.substring(0, 40)}…'
          : firstQuestion;

      final row = await _db
          .from('chat_conversations')
          .insert({'title': title, 'model': _selectedModel})
          .select()
          .single();

      _conversationId = row['id'] as String;
      _loadConversations();
      return _conversationId;
    } catch (e) {
      debugPrint('Création de la conversation impossible : $e');
      return null;
    }
  }

  Future<void> _saveMessage(String? conversationId, ChatMessage m) async {
    if (conversationId == null) return;
    try {
      await _db.from('chat_messages').insert({
        'conversation_id': conversationId,
        'role': m.role,
        'content': m.content,
      });
    } catch (e) {
      debugPrint('Sauvegarde du message impossible : $e');
    }
  }

  Future<void> _loadConversations() async {
    if (!_canPersist) return;
    try {
      final rows = await _db
          .from('chat_conversations')
          .select()
          .order('created_at', ascending: false)
          .limit(50);
      if (!mounted) return;
      setState(() => _conversations = List<Map<String, dynamic>>.from(rows));
    } catch (e) {
      debugPrint('Chargement des conversations impossible : $e');
    }
  }

  Future<void> _openConversation(String id) async {
    if (_isStreaming) return;
    Navigator.pop(context); // ferme le tiroir d'historique

    try {
      final rows = await _db
          .from('chat_messages')
          .select()
          .eq('conversation_id', id)
          .order('created_at', ascending: true)
          .order('id', ascending: true);
      if (!mounted) return;

      setState(() {
        _conversationId = id;
        _messages
          ..clear()
          ..addAll(rows.map((r) => ChatMessage(
                role: r['role'] as String,
                content: r['content'] as String,
              )));
      });
      _scrollToBottom();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Impossible de charger la conversation : $e')),
      );
    }
  }

  Future<void> _deleteConversation(String id) async {
    try {
      await _db.from('chat_conversations').delete().eq('id', id);
      if (_conversationId == id) _newChat();
      await _loadConversations();
    } catch (e) {
      debugPrint('Suppression impossible : $e');
    }
  }

  void _newChat() {
    if (_isStreaming) _stopStreaming();
    setState(() {
      _messages.clear();
      _conversationId = null;
    });
  }

  // ---------------------------------------------------------------------------
  // 2. Interface : bulles de conversation
  // ---------------------------------------------------------------------------
  Widget _buildBubble(ChatMessage m, bool isLast) {
    final isUser = m.role == 'user';
    final isWaiting = !isUser && m.content.isEmpty && _isStreaming && isLast;

    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width * 0.78,
        ),
        decoration: BoxDecoration(
          color: isUser ? Colors.indigo : Colors.grey.shade200,
          borderRadius: BorderRadius.only(
            topLeft: const Radius.circular(16),
            topRight: const Radius.circular(16),
            bottomLeft: Radius.circular(isUser ? 16 : 4),
            bottomRight: Radius.circular(isUser ? 4 : 16),
          ),
        ),
        child: isWaiting
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : SelectableText(
                m.content,
                style: TextStyle(
                  fontSize: 16,
                  color: isUser ? Colors.white : Colors.black87,
                ),
              ),
      ),
    );
  }

  Widget _buildModelSelector() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Row(
        children: [
          const Icon(Icons.memory, color: Colors.indigo),
          const SizedBox(width: 8),
          Expanded(
            child: DropdownButton<String>(
              isExpanded: true,
              value: _models.contains(_selectedModel) ? _selectedModel : null,
              items: _models
                  .map((m) => DropdownMenuItem(value: m, child: Text(m)))
                  .toList(),
              onChanged: _isStreaming
                  ? null
                  : (value) {
                      if (value != null) {
                        setState(() => _selectedModel = value);
                      }
                    },
            ),
          ),
          IconButton(
            tooltip: 'Actualiser les modèles',
            icon: const Icon(Icons.refresh),
            onPressed: _isStreaming ? null : _loadModels,
          ),
        ],
      ),
    );
  }

  Widget _buildInputBar() {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
        child: Row(
          children: [
            Expanded(
              child: TextField(
                controller: _controller,
                minLines: 1,
                maxLines: 4,
                textInputAction: TextInputAction.send,
                onSubmitted: (_) => _sendMessage(),
                decoration: const InputDecoration(
                  hintText: 'Pose ta question…',
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.all(Radius.circular(24)),
                  ),
                  contentPadding:
                      EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                ),
              ),
            ),
            const SizedBox(width: 8),
            CircleAvatar(
              backgroundColor: Colors.indigo,
              child: IconButton(
                tooltip: _isStreaming ? 'Arrêter' : 'Envoyer',
                icon: Icon(
                  _isStreaming ? Icons.stop : Icons.send,
                  color: Colors.white,
                ),
                onPressed: _isStreaming ? _stopStreaming : _sendMessage,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHistoryDrawer() {
    return Drawer(
      child: SafeArea(
        child: Column(
          children: [
            ListTile(
              title: const Text(
                'Historique',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
              ),
              trailing: IconButton(
                tooltip: 'Nouvelle conversation',
                icon: const Icon(Icons.add_comment),
                onPressed: () {
                  Navigator.pop(context);
                  _newChat();
                },
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: !_canPersist
                  ? const Center(
                      child: Padding(
                        padding: EdgeInsets.all(16),
                        child: Text(
                          'Connecte-toi pour sauvegarder tes conversations.',
                          textAlign: TextAlign.center,
                        ),
                      ),
                    )
                  : _conversations.isEmpty
                      ? const Center(child: Text('Aucune conversation'))
                      : ListView.builder(
                          itemCount: _conversations.length,
                          itemBuilder: (context, index) {
                            final c = _conversations[index];
                            final id = c['id'] as String;
                            return ListTile(
                              leading: const Icon(Icons.chat_bubble_outline),
                              title: Text(
                                c['title'] as String,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Text(
                                (c['model'] ?? '') as String,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              selected: id == _conversationId,
                              onTap: () => _openConversation(id),
                              trailing: IconButton(
                                tooltip: 'Supprimer',
                                icon: const Icon(Icons.delete_outline),
                                onPressed: () => _deleteConversation(id),
                              ),
                            );
                          },
                        ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key: _scaffoldKey,
      appBar: AppBar(
        title: const Text('AI Chat - Ollama'),
        backgroundColor: Colors.indigo,
        foregroundColor: Colors.white,
        actions: [
          IconButton(
            tooltip: 'Nouvelle conversation',
            icon: const Icon(Icons.add_comment),
            onPressed: _newChat,
          ),
          IconButton(
            tooltip: 'Historique',
            icon: const Icon(Icons.history),
            onPressed: () {
              _loadConversations();
              _scaffoldKey.currentState?.openEndDrawer();
            },
          ),
        ],
      ),
      endDrawer: _buildHistoryDrawer(),
      body: Column(
        children: [
          _buildModelSelector(),
          Expanded(
            child: _messages.isEmpty
                ? const Center(
                    child: Text(
                      'Pose ta première question 👋',
                      style: TextStyle(fontSize: 16, color: Colors.grey),
                    ),
                  )
                : ListView.builder(
                    controller: _scrollController,
                    padding: const EdgeInsets.all(16),
                    itemCount: _messages.length,
                    itemBuilder: (context, index) => _buildBubble(
                      _messages[index],
                      index == _messages.length - 1,
                    ),
                  ),
          ),
          _buildInputBar(),
        ],
      ),
    );
  }
}
