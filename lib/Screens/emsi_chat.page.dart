import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../api_config.dart';
import '../pdf_picker.dart';

/// Un message de la conversation, avec les sources de la réponse (pages du PDF).
class EmsiMessage {
  final String role; // 'user' ou 'assistant'
  String content;
  List<Map<String, dynamic>> sources;
  bool isError;

  EmsiMessage({
    required this.role,
    required this.content,
    this.sources = const [],
    this.isError = false,
  });
}

class EmsiChatPage extends StatefulWidget {
  const EmsiChatPage({super.key});

  @override
  State<EmsiChatPage> createState() => _EmsiChatPageState();
}

class _EmsiChatPageState extends State<EmsiChatPage> {
  // Questions d'exemple du sujet (une par catégorie : texte, tableau, image)
  static const List<String> _suggestions = [
    "En quelle année l'EMSI a-t-elle été créée et dans quelle ville ?",
    "D'après le schéma des formations, combien de filières principales sont présentées et lesquelles ?",
    "D'après l'infographie EMSI, combien y a-t-il de campus, de centres de carrières et d'élèves ingénieurs en formation ?",
  ];

  final TextEditingController _controller = TextEditingController();
  final ScrollController _scrollController = ScrollController();

  final List<EmsiMessage> _messages = [];

  // Brochure courante : informations renvoyées par GET /documents/{id}
  Map<String, dynamic>? _doc;
  bool _uploading = false;
  bool _useVision = true;
  Timer? _pollTimer;

  bool _isStreaming = false;
  bool _stoppedByUser = false;
  http.Client? _client;

  String get _status => (_doc?['status'] ?? '') as String;
  bool get _isReady => _status == 'ready';
  bool get _isIndexing => _status == 'processing' || _status == 'embedding';

  @override
  void initState() {
    super.initState();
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
  // Brochure : reprise de la dernière brochure, chargement, suivi de l'indexation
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

      setState(() => _doc = docs.first); // la plus récente
      if (_isIndexing) _startPolling();
    } catch (e) {
      debugPrint('Impossible de lire les brochures : $e');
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

      final streamed = await request.send().timeout(const Duration(minutes: 3));
      final response = await http.Response.fromStream(streamed);
      final body = jsonDecode(utf8.decode(response.bodyBytes));

      if (response.statusCode != 202 && response.statusCode != 200) {
        throw Exception(body['detail'] ?? 'Erreur ${response.statusCode}');
      }

      if (!mounted) return;
      setState(() {
        _doc = Map<String, dynamic>.from(body as Map);
        _messages.clear();
      });
      _startPolling();
    } catch (e) {
      _showSnack('Chargement impossible : $e');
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
  // Question : sources d'abord, puis réponse en streaming
  // ---------------------------------------------------------------------------
  Future<void> _send([String? preset]) async {
    final question = (preset ?? _controller.text).trim();
    if (question.isEmpty || _isStreaming) return;

    if (!_isReady) {
      _showSnack("Charge d'abord la brochure EMSI (PDF).");
      return;
    }

    _controller.clear();

    // Historique envoyé au backend (les 6 derniers messages valides)
    final valid = _messages.where((m) => !m.isError && m.content.isNotEmpty);
    final history = valid.toList();
    final recent =
        history.length > 6 ? history.sublist(history.length - 6) : history;

    final userMsg = EmsiMessage(role: 'user', content: question);
    final botMsg = EmsiMessage(role: 'assistant', content: '');
    setState(() {
      _messages.add(userMsg);
      _messages.add(botMsg);
      _isStreaming = true;
      _stoppedByUser = false;
    });
    _scrollToBottom();

    final client = http.Client();
    _client = client;

    try {
      final request = http.Request('POST', Uri.parse('$apiBaseUrl/rag/stream'))
        ..headers['Content-Type'] = 'application/json'
        ..body = jsonEncode({
          'doc_id': _doc!['id'],
          'question': question,
          'history': recent
              .map((m) => {'role': m.role, 'content': m.content})
              .toList(),
        });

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
      if (!_stoppedByUser && mounted) {
        setState(() {
          final prefix = botMsg.content.isEmpty ? '' : '\n\n';
          botMsg.content +=
              '$prefix⚠️ ${e.toString().replaceFirst('Exception: ', '')}';
          botMsg.isError = true;
        });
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

    Widget status;
    if (_doc == null) {
      status = const Text('Aucune brochure chargée.');
    } else if (_status == 'error') {
      status = Text(
        (_doc!['error'] ?? 'Erreur pendant l\'indexation.') as String,
        style: const TextStyle(color: Colors.red),
      );
    } else if (_isReady) {
      final counts = (_doc!['counts'] as Map?) ?? const {};
      status = Text(
        '✔ Prête : $total pages, ${_doc!['chunks']} extraits '
        '(texte ${counts['texte'] ?? 0}, tableaux ${counts['tableau'] ?? 0}, '
        'images ${counts['image'] ?? 0})',
      );
    } else {
      final isEmbedding = _status == 'embedding';
      status = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(isEmbedding
              ? 'Calcul des vecteurs…'
              : 'Lecture des pages : $done / $total'),
          const SizedBox(height: 6),
          LinearProgressIndicator(
            value: (!isEmbedding && total > 0) ? done / total : null,
          ),
        ],
      );
    }

    return Card(
      margin: const EdgeInsets.fromLTRB(12, 12, 12, 4),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.picture_as_pdf, color: Colors.indigo),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    (_doc?['name'] ?? 'Brochure EMSI') as String,
                    style: const TextStyle(fontWeight: FontWeight.bold),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                FilledButton.icon(
                  onPressed: (_uploading || _isIndexing) ? null : _pickAndUpload,
                  icon: _uploading
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.upload_file),
                  label: Text(_doc == null ? 'Charger le PDF' : 'Changer'),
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
            SwitchListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: const Text(
                'Analyser les images et infographies (plus lent)',
                style: TextStyle(fontSize: 13),
              ),
              value: _useVision,
              onChanged: (_uploading || _isIndexing)
                  ? null
                  : (value) => setState(() => _useVision = value),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSuggestions() {
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            _isReady
                ? 'Pose une question sur la brochure, par exemple :'
                : 'Charge la brochure EMSI pour commencer.',
            style: const TextStyle(fontSize: 16, color: Colors.grey),
            textAlign: TextAlign.center,
          ),
          if (_isReady) const SizedBox(height: 12),
          if (_isReady)
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: _suggestions
                  .map((q) => ActionChip(
                        label: Text(q, style: const TextStyle(fontSize: 12)),
                        onPressed: () => _send(q),
                      ))
                  .toList(),
            ),
        ],
      ),
    );
  }

  Widget _buildBubble(EmsiMessage m, bool isLast) {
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
                enabled: _isReady,
                minLines: 1,
                maxLines: 4,
                textInputAction: TextInputAction.send,
                onSubmitted: (_) => _send(),
                decoration: InputDecoration(
                  hintText: _isReady
                      ? 'Question sur la brochure…'
                      : 'Charge la brochure pour poser une question',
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
                onPressed: _isStreaming ? _stopStreaming : () => _send(),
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
      appBar: AppBar(
        title: const Text('Assistant EMSI'),
        backgroundColor: Colors.indigo,
        foregroundColor: Colors.white,
      ),
      body: Column(
        children: [
          _buildDocumentCard(),
          Expanded(
            child: _messages.isEmpty
                ? SingleChildScrollView(child: _buildSuggestions())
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
