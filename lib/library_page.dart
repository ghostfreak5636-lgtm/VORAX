import 'dart:convert';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'memory_store.dart';
import 'native_bridge.dart';

// Memory (what Vision knows about you) and Files (your documents, searchable by the AI).
class LibraryPage extends StatefulWidget {
  const LibraryPage({super.key});
  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> {
  final notes = TextEditingController();
  final fact = TextEditingController();
  final q = TextEditingController();
  List<Map<String, dynamic>> files = [];
  bool memOn = true, busy = false;
  String answer = '', sources = '';

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final p = await SharedPreferences.getInstance();
    notes.text = p.getString('memoryNotes') ?? '';
    memOn = p.getBool('memoryOn') ?? true;
    files = await MemoryStore.files();
    if (mounted) setState(() {});
  }

  Future<void> _saveNotes() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('memoryNotes', notes.text.trim());
    _snack('Memory saved.');
  }

  void _snack(String s) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s)));
  }

  Future<void> _addFact() async {
    final t = fact.text.trim();
    if (t.isEmpty) return;
    await MemoryStore.remember(t);
    fact.clear();
    await _init();
  }

  Future<void> _addFile() async {
    try {
      final f = await FilePicker.pickFile();
      if (f == null) return;
      final bytes = await f.readAsBytes();
      final r = MemoryStore.read(f.name, bytes);
      if (r.$1 == null) {
        _snack(r.$2);
        return;
      }
      var t = r.$1!;
      if (t.length > 300000) t = t.substring(0, 300000);
      var total = t.length;
      for (final x in files) {
        total += (x['text'] ?? '').toString().length;
      }
      if (total > 1500000) {
        _snack('The shelf is full. Remove a file first.');
        return;
      }
      files.insert(0, {'id': DateTime.now().millisecondsSinceEpoch.toString(), 'name': f.name, 'text': t});
      await MemoryStore.saveFiles(files);
      setState(() {});
      _snack(r.$2.isEmpty ? 'Added ${f.name}.' : 'Added ${f.name}. ${r.$2}');
    } catch (e) {
      _snack('Could not add it: $e');
    }
  }

  Future<void> _ask() async {
    final question = q.text.trim();
    if (question.isEmpty || busy) return;
    setState(() {
      busy = true;
      answer = '';
      sources = '';
    });
    try {
      final ctx = await MemoryStore.context(question);
      if (ctx.isEmpty) {
        answer = 'I found nothing about that in your files. Try different words, or add the file first.';
      } else {
        final g = await Gateway.connect();
        if (g == null) throw 'The built-in gateway is not running.';
        final mem = await MemoryStore.block();
        final r = await http
            .post(Uri.parse('${g.root}/v1/chat/completions'),
                headers: {'Content-Type': 'application/json', 'Authorization': 'Bearer ${g.apiKey}'},
                body: jsonEncode({
                  'model': 'auto',
                  'temperature': 0.2,
                  'max_tokens': 1200,
                  'messages': [
                    {
                      'role': 'system',
                      'content': 'Answer ONLY from the passages from the user\'s own files below. If they do not contain the answer, say so plainly. Name the file in [brackets] for each fact. Be clear and short.$mem\n\nPASSAGES:\n$ctx'
                    },
                    {'role': 'user', 'content': question},
                  ]
                }))
            .timeout(const Duration(minutes: 5));
        if (r.statusCode >= 400) throw 'Error ${r.statusCode}';
        final j = jsonDecode(utf8.decode(r.bodyBytes));
        answer = (j['choices'][0]['message']['content'] ?? '').toString();
        sources = RegExp(r'^\[(.+?)\]', multiLine: true).allMatches(ctx).map((m) => m.group(1)!).toSet().join(', ');
      }
    } catch (e) {
      answer = 'Problem: $e';
    }
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Memory and Files'),
          bottom: const TabBar(tabs: [Tab(text: 'Memory'), Tab(text: 'Files')]),
        ),
        body: TabBarView(children: [_memoryTab(), _filesTab()]),
      ),
    );
  }

  Widget _memoryTab() {
    return ListView(padding: const EdgeInsets.all(14), children: [
      Row(children: [
        const Expanded(child: Text('Vision remembers you in every chat, the Playground, the Workshop and calls.', style: TextStyle(color: Colors.white70))),
        Switch(
            value: memOn,
            onChanged: (v) async {
              setState(() => memOn = v);
              final p = await SharedPreferences.getInstance();
              await p.setBool('memoryOn', v);
            }),
      ]),
      const SizedBox(height: 8),
      Row(children: [
        Expanded(child: TextField(controller: fact, decoration: const InputDecoration(hintText: 'Tell it something to remember…', border: OutlineInputBorder()))),
        IconButton(onPressed: _addFact, icon: const Icon(Icons.add_circle)),
      ]),
      const SizedBox(height: 4),
      const Text('Tip: in the chat you can also just type "remember that ..." (a chat update for that comes later).', style: TextStyle(fontSize: 12, color: Colors.white54)),
      const SizedBox(height: 10),
      TextField(controller: notes, minLines: 8, maxLines: 16, decoration: const InputDecoration(border: OutlineInputBorder(), labelText: 'Everything it knows (edit or delete anything)')),
      const SizedBox(height: 10),
      Row(children: [
        Expanded(child: OutlinedButton(onPressed: () => setState(() => notes.clear()), child: const Text('Clear'))),
        const SizedBox(width: 8),
        Expanded(child: FilledButton(onPressed: _saveNotes, child: const Text('Save'))),
      ]),
    ]);
  }

  Widget _filesTab() {
    return ListView(padding: const EdgeInsets.all(14), children: [
      const Text('Add your documents (Word, PowerPoint, Excel text, notes, CSV, code). Then ask questions and Vision answers from them, naming the file.', style: TextStyle(color: Colors.white70)),
      const SizedBox(height: 8),
      FilledButton.icon(onPressed: _addFile, icon: const Icon(Icons.upload_file), label: const Text('Add a file')),
      const SizedBox(height: 8),
      for (final f in files)
        Card(
          child: ListTile(
            leading: const Icon(Icons.description),
            title: Text((f['name'] ?? '').toString(), maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text('${((f['text'] ?? '').toString().length / 1000).round()}k characters'),
            trailing: IconButton(
                icon: const Icon(Icons.delete_outline),
                onPressed: () async {
                  files.removeWhere((x) => x['id'] == f['id']);
                  await MemoryStore.saveFiles(files);
                  setState(() {});
                }),
          ),
        ),
      if (files.isEmpty) const Padding(padding: EdgeInsets.all(12), child: Text('No files yet.')),
      const Divider(height: 28),
      Row(children: [
        Expanded(child: TextField(controller: q, decoration: const InputDecoration(hintText: 'Ask your files a question…', border: OutlineInputBorder()), onSubmitted: (_) => _ask())),
        IconButton(onPressed: busy ? null : _ask, icon: const Icon(Icons.search)),
      ]),
      if (busy) const Padding(padding: EdgeInsets.only(top: 10), child: LinearProgressIndicator()),
      if (answer.isNotEmpty) ...[
        const SizedBox(height: 12),
        SelectableText(answer, style: const TextStyle(fontSize: 15)),
        if (sources.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: Text('From: $sources', style: const TextStyle(fontSize: 12, color: Colors.white54))),
      ],
    ]);
  }
}
