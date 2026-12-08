import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../api_config.dart';
import '../pdf_picker.dart';

/// Un message de la conversation ("user" ou "assistant").
/// Les réponses fondées sur le PDF gardent leurs sources (pages du document).
class ChatMessage {
  final String role;
  String content;
  List<Map<String, dynamic>> sources;
  bool isError;

  ChatMessage({
    required this.role,
    required this.content,
    this.sources = const [],
    this.isError = false,
  });

  Map<String, String> toJson() => {'role': role, 'content': content};
}

class AIChatPage extends StatefulWidget {
  const AIChatPage({super.key});

  @override
  State<AIChatPage> createState() => _AIChatPageState();
}

class _AIChatPageState extends State<AIChatPage> {
  // Nombre maximum de messages renvoyés à Ollama (évite un contexte trop gros)
  static const int _maxHistory = 20;

  // Questions d'exemple du sujet (texte, schéma, infographie)
  static const List<String> _suggestions = [
    "En quelle année l'EMSI a-t-elle été créée et dans quelle ville ?",
    "D'après le schéma des formations, combien de filières principales sont présentées et lesquelles ?",
    "D'après l'infographie EMSI, combien y a-t-il de campus, de centres de carrières et d'élèves ingénieurs en formation ?",
  ];

  final TextEditingController _controller = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();

  final List<ChatMessage> _messages = [];
  bool _isStreaming = false;
  bool _stoppedByUser = false;
  http.Client? _client;

  // Choix du modèle
  List<String> _models = ['gemma3'];
  String _selectedModel = 'gemma3';

  // Historique Supabase
  String? _conversationId;
  List<Map<String, dynamic>> _conversations = [];

  // PDF importé : informations renvoyées par GET /documents/{id}
  Map<String, dynamic>? _doc;
  bool _uploading = false;
  bool _useVision = true; // analyser les images et infographies (plus lent)
  bool _useDocument = true; // répondre à partir du PDF quand il est prêt
  Timer? _pollTimer;

  SupabaseClient get _db => Supabase.instance.client;
  bool get _canPersist => _db.auth.currentUser != null;

  String get _status => (_doc?['status'] ?? '') as String;
  bool get _isReady => _status == 'ready';
  bool get _isIndexing => _status == 'processing' || _status == 'embedding';

  // Le chat s'appuie sur le PDF seulement s'il est prêt et que l'option est active
  bool get _ragActive => _useDocument && _isReady;

  @override
  void initState() {
    super.initState();
    _loadModels();
    _loadConversations();
    _loadLatestDocument();
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _client?.close();
    _controller.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _showSnack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  // ---------------------------------------------------------------------------
  // Sélection du modèle
  // ---------------------------------------------------------------------------
  Future<void> _loadModels() async {
    try {
      final response = await http
          .get(Uri.parse('$apiBaseUrl/models'))
          .timeout(const Duration(seconds: 10));
      if (response.statusCode != 200 || !mounted) return;

      final data = jsonDecode(utf8.decode(response.bodyBytes));
      final models = List<String>.from(data['models'] as List);
      if (models.isEmpty) return;

      setState(() {
        _models = models;
        if (!models.contains(_selectedModel)) {
          // "gemma3" -> "gemma3:latest" (le modèle de la même famille installé)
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
  // PDF : reprise du dernier PDF, import, suivi de l'indexation
  // ---------------------------------------------------------------------------
  Future<void> _loadLatestDocument() async {
    try {
      final response = await http
          .get(Uri.parse('$apiBaseUrl/documents'))
          .timeout(const Duration(seconds: 10));
      if (response.statusCode != 200 || !mounted) return;

      final data = jsonDecode(utf8.decode(response.bodyBytes));
      final docs = List<Map<String, dynamic>>.from(data['documents'] as List);
      if (docs.isEmpty) return;

      setState(() => _doc = docs.first); // le plus récent
      if (_isIndexing) _startPolling();
    } catch (e) {
      debugPrint('Impossible de lire les documents : $e');
    }
  }

  Future<void> _pickAndUpload() async {
    if (_uploading || _isIndexing) return;

    final pdf = await pickPdf();
    if (pdf == null) return; // annulé, ou fichier illisible

    setState(() => _uploading = true);
    try {
      final request =
          http.MultipartRequest('POST', Uri.parse('$apiBaseUrl/documents'))
            ..fields['vision'] = _useVision ? 'auto' : 'off'
            ..files.add(http.MultipartFile.fromBytes(
              'file',
              pdf.bytes,
              filename: pdf.name,
            ));

      // Le serveur répond tout de suite (202) puis indexe en arrière-plan
      final streamed = await request.send().timeout(const Duration(minutes: 3));
      final response = await http.Response.fromStream(streamed);
      final body = jsonDecode(utf8.decode(response.bodyBytes));

      if (response.statusCode != 202 && response.statusCode != 200) {
        throw Exception(body['detail'] ?? 'Erreur ${response.statusCode}');
      }

      if (!mounted) return;
      setState(() {
        _doc = Map<String, dynamic>.from(body as Map);
        _useDocument = true;
      });
      _startPolling();
    } catch (e) {
      _showSnack(
          'Import impossible : ${e.toString().replaceFirst('Exception: ', '')}');
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  void _startPolling() {
    _pollTimer?.cancel();
    _pollTimer =
        Timer.periodic(const Duration(seconds: 2), (_) => _pollStatus());
  }

  Future<void> _pollStatus() async {
    final id = _doc?['id'];
    if (id == null) return;
    try {
      final response = await http.get(Uri.parse('$apiBaseUrl/documents/$id'));
      if (response.statusCode != 200 || !mounted) return;

      final data = Map<String, dynamic>.from(
          jsonDecode(utf8.decode(response.bodyBytes)) as Map);
      setState(() => _doc = data);

      if (!_isIndexing) _pollTimer?.cancel(); // ready ou error
    } catch (e) {
      debugPrint('Suivi de l\'indexation impossible : $e');
    }
  }

  // ---------------------------------------------------------------------------
  // Envoi d'un message : avec le PDF (/rag/stream) ou sans (/chat/stream)
  // ---------------------------------------------------------------------------
  Future<void> _sendMessage([String? preset]) async {
    final question = (preset ?? _controller.text).trim();
    if (question.isEmpty || _isStreaming) return;

    final useDocument = _ragActive; // décidé au moment de l'envoi
    _controller.clear();

    final previous = _messages
        .where((m) => !m.isError && m.content.isNotEmpty)
        .toList();
    final userMsg = ChatMessage(role: 'user', content: question);
    final botMsg = ChatMessage(role: 'assistant', content: '');

    List<ChatMessage> lastOf(List<ChatMessage> list, int n) =>
        list.length > n ? list.sublist(list.length - n) : list;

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
      final Map<String, dynamic> body = useDocument
          ? {
              'doc_id': _doc!['id'],
              'question': question,
              'model': _selectedModel,
              'history': lastOf(previous, 6).map((m) => m.toJson()).toList(),
            }
          : {
              'model': _selectedModel,
              'messages': lastOf([...previous, userMsg], _maxHistory)
                  .map((m) => m.toJson())
                  .toList(),
            };
      final path = useDocument ? '/rag/stream' : '/chat/stream';

      final request = http.Request('POST', Uri.parse('$apiBaseUrl$path'))
        ..headers['Content-Type'] = 'application/json'
        ..body = jsonEncode(body);

      final response =
          await client.send(request).timeout(const Duration(seconds: 130));

      if (response.statusCode != 200) {
        throw Exception('Erreur du serveur : ${response.statusCode}');
      }

      // Une ligne JSON par événement : {"sources": [...]}, {"token": "..."}, {"error": "..."}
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
        if (data['sources'] != null) {
          setState(() => botMsg.sources =
              List<Map<String, dynamic>>.from(data['sources'] as List));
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
            botMsg.content +=
                '$prefix⚠️ ${e.toString().replaceFirst('Exception: ', '')}';
            botMsg.isError = true;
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

    // Sauvegarde de la réponse (si elle est complète ou arrêtée par l'utilisateur)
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
        _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
      }
    });
  }

  // ---------------------------------------------------------------------------
  // Historique dans Supabase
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
      _showSnack('Impossible de charger la conversation : $e');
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
  // Affichage d'une source : image de la page du PDF + extrait utilisé
  // ---------------------------------------------------------------------------
  void _showSource(Map<String, dynamic> source) {
    final page = source['page'];
    final imageUrl = '$apiBaseUrl/documents/${_doc!['id']}/pages/$page';

    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Page $page · ${source['type']}'),
        content: SizedBox(
          width: 500,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                InteractiveViewer(
                  child: Image.network(
                    imageUrl,
                    loadingBuilder: (context, child, progress) =>
                        progress == null
                            ? child
                            : const Padding(
                                padding: EdgeInsets.all(24),
                                child: Center(
                                    child: CircularProgressIndicator()),
                              ),
                    errorBuilder: (context, error, stack) =>
                        const Text('Image de la page indisponible.'),
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  'Proximité avec ta question : ${source['score']} (1 = identique)',
                  style: const TextStyle(fontSize: 12, color: Colors.black54),
                ),
                const SizedBox(height: 8),
                const Text(
                  'Extrait utilisé',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 4),
                SelectableText((source['excerpt'] ?? '') as String),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Fermer'),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Interface
  // ---------------------------------------------------------------------------
  Widget _buildDocumentCard() {
    final total = (_doc?['pages_total'] ?? 0) as int;
    final done = (_doc?['pages_done'] ?? 0) as int;
    final warnings = (_doc?['warnings'] as List?) ?? const [];
    final busy = _uploading || _isIndexing;

    Widget status;
    if (_doc == null) {
      status = const Text(
        'Aucun PDF importé : le chat répond sans document.',
        style: TextStyle(fontSize: 13),
      );
    } else if (_status == 'error') {
      status = Text(
        (_doc!['error'] ?? 'Erreur pendant l\'indexation.') as String,
        style: const TextStyle(color: Colors.red, fontSize: 13),
      );
    } else if (_isReady) {
      final counts = (_doc!['counts'] as Map?) ?? const {};
      status = Text(
        '✔ Prêt : $total pages, ${_doc!['chunks']} extraits '
        '(texte ${counts['texte'] ?? 0}, tableaux ${counts['tableau'] ?? 0}, '
        'images ${counts['image'] ?? 0})',
        style: const TextStyle(fontSize: 13),
      );
    } else {
      final isEmbedding = _status == 'embedding';
      status = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            isEmbedding
                ? 'Calcul des vecteurs…'
                : 'Lecture des pages : $done / $total',
            style: const TextStyle(fontSize: 13),
          ),
          const SizedBox(height: 6),
          LinearProgressIndicator(
            value: (!isEmbedding && total > 0) ? done / total : null,
          ),
        ],
      );
    }

    return Card(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  _isReady ? Icons.check_circle : Icons.picture_as_pdf,
                  color: _isReady ? Colors.green : Colors.indigo,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    (_doc?['name'] ?? 'Document PDF') as String,
                    style: const TextStyle(fontWeight: FontWeight.bold),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                FilledButton.icon(
                  onPressed: busy ? null : _pickAndUpload,
                  icon: _uploading
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.upload_file),
                  label: Text(_doc == null ? 'Importer un PDF' : 'Changer'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            status,
            if (warnings.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  '⚠️ ${warnings.length} avertissement(s) : ${warnings.last}',
                  style: const TextStyle(fontSize: 12, color: Colors.orange),
                ),
              ),
            if (_isReady)
              SwitchListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  'Répondre à partir du PDF',
                  style: TextStyle(fontSize: 13),
                ),
                value: _useDocument,
                onChanged: (value) => setState(() => _useDocument = value),
              ),
            SwitchListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: const Text(
                'Analyser les images et infographies à l\'import (plus lent)',
                style: TextStyle(fontSize: 13),
              ),
              value: _useVision,
              onChanged:
                  busy ? null : (value) => setState(() => _useVision = value),
            ),
          ],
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

  Widget _buildEmptyState() {
    return SingleChildScrollView(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            Text(
              _ragActive
                  ? 'Pose une question sur le PDF, par exemple :'
                  : 'Pose ta première question 👋\n'
                      '(ou importe un PDF ci-dessus pour l\'interroger)',
              style: const TextStyle(fontSize: 16, color: Colors.grey),
              textAlign: TextAlign.center,
            ),
            if (_ragActive) const SizedBox(height: 12),
            if (_ragActive)
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: _suggestions
                    .map((q) => ActionChip(
                          label: Text(q, style: const TextStyle(fontSize: 12)),
                          onPressed: () => _sendMessage(q),
                        ))
                    .toList(),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildBubble(ChatMessage m, bool isLast) {
    final isUser = m.role == 'user';
    final isWaiting = !isUser && m.content.isEmpty && _isStreaming && isLast;

    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width * 0.85,
        ),
        decoration: BoxDecoration(
          color: isUser
              ? Colors.indigo
              : (m.isError ? Colors.red.shade50 : Colors.grey.shade200),
          borderRadius: BorderRadius.only(
            topLeft: const Radius.circular(16),
            topRight: const Radius.circular(16),
            bottomLeft: Radius.circular(isUser ? 16 : 4),
            bottomRight: Radius.circular(isUser ? 4 : 16),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (isWaiting)
              const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            else
              SelectableText(
                m.content,
                style: TextStyle(
                  fontSize: 16,
                  color: isUser ? Colors.white : Colors.black87,
                ),
              ),
            if (m.sources.isNotEmpty) ...[
              const SizedBox(height: 8),
              const Text(
                'Sources (touche pour voir la page) :',
                style: TextStyle(fontSize: 12, color: Colors.black54),
              ),
              const SizedBox(height: 4),
              Wrap(
                spacing: 6,
                runSpacing: 0,
                children: m.sources
                    .map((s) => ActionChip(
                          visualDensity: VisualDensity.compact,
                          avatar: Icon(
                            s['type'] == 'image'
                                ? Icons.image
                                : (s['type'] == 'tableau'
                                    ? Icons.table_chart
                                    : Icons.article),
                            size: 16,
                          ),
                          label: Text(
                            'p. ${s['page']} · ${s['type']}',
                            style: const TextStyle(fontSize: 12),
                          ),
                          onPressed: () => _showSource(s),
                        ))
                    .toList(),
              ),
            ],
          ],
        ),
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
                decoration: InputDecoration(
                  hintText: _ragActive
                      ? 'Question sur le PDF…'
                      : 'Pose ta question…',
                  border: const OutlineInputBorder(
                    borderRadius: BorderRadius.all(Radius.circular(24)),
                  ),
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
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
                onPressed: _isStreaming ? _stopStreaming : () => _sendMessage(),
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
          _buildDocumentCard(),
          _buildModelSelector(),
          Expanded(
            child: _messages.isEmpty
                ? _buildEmptyState()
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
