import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'learning.dart';
import 'lessons.dart';
import 'metrics.dart';

// EVOLUTION: is Vision getting better, what did Auto-fix learn from real build errors, and what did the AI find online.
//   Health   : Self-Test results over time, how often the Truth Guard flags replies, Repo Doctor and self-update outcomes.
//   Lessons  : written by the Auto-fix workflow with evidence (the error, the wrong lines, the fix). Read from GitHub.
//   Notes    : things the AI learned online. They stay DRAFTS until you confirm them; only confirmed notes reach the AI.

class EvolutionPage extends StatefulWidget {
  const EvolutionPage({super.key});
  @override
  State<EvolutionPage> createState() => _EvolutionPageState();
}

class _EvolutionPageState extends State<EvolutionPage> {
  String summary = '', health = '', lessonsMsg = '';
  List<Lesson> lessons = [];
  List<Note> notes = [];
  bool loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<List<Lesson>> _readLessons() async {
    final p = await SharedPreferences.getInstance();
    final token = (p.getString('upg_token') ?? '').trim();
    final repo = (p.getString('upg_repo') ?? '').trim();
    final branch = p.getString('upg_branch') ?? 'main';
    final cached = parseLessons(p.getString('lessons_cache') ?? '');
    if (token.isEmpty || !repo.contains('/')) {
      lessonsMsg = 'Connect GitHub in Upgrade Vision to read the lessons Auto-fix writes.';
      return cached;
    }
    try {
      final r = await http.get(Uri.parse('https://api.github.com/repos/$repo/contents/lessons.json?ref=${Uri.encodeQueryComponent(branch)}'), headers: {
        'Authorization': 'Bearer $token',
        'Accept': 'application/vnd.github+json',
        'X-GitHub-Api-Version': '2022-11-28',
        'User-Agent': 'vision-app',
      }).timeout(const Duration(seconds: 30));
      if (r.statusCode == 404) {
        lessonsMsg = 'No lessons yet. Auto-fix writes one every time it repairs a build.';
        return [];
      }
      if (r.statusCode >= 400) throw 'GitHub answered ${r.statusCode}';
      final j = jsonDecode(utf8.decode(r.bodyBytes));
      final txt = utf8.decode(base64Decode((j['content'] ?? '').toString().replaceAll('\n', '')));
      await p.setString('lessons_cache', txt);
      lessonsMsg = '';
      return parseLessons(txt);
    } catch (e) {
      lessonsMsg = 'Could not read the lessons ($e). Showing the saved copy.';
      return cached;
    }
  }

  Future<void> _load() async {
    final s = await Metrics.summary();
    final h = await Metrics.healthWarning();
    final n = await Notes.all();
    final l = await _readLessons();
    if (!mounted) return;
    setState(() {
      summary = s;
      health = h ?? '';
      notes = n;
      lessons = l;
      loading = false;
    });
  }

  Widget _card(String title, List<Widget> kids) {
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
          const SizedBox(height: 8),
          ...kids,
        ]),
      ),
    );
  }

  Widget _noteTile(Note n) {
    final draft = n.status != 'confirmed';
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(draft ? 'DRAFT' : 'CONFIRMED', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: draft ? Colors.orange : Colors.green)),
          const SizedBox(height: 4),
          Text(n.text),
          const SizedBox(height: 4),
          SelectableText('${n.source}  (${n.date})', style: const TextStyle(fontSize: 11, color: Colors.grey)),
          const SizedBox(height: 4),
          Wrap(spacing: 8, children: [
            if (draft)
              FilledButton(
                  onPressed: () async {
                    await Notes.setStatus(n.id, 'confirmed');
                    _load();
                  },
                  child: const Text('Confirm')),
            OutlinedButton(
                onPressed: () async {
                  await Notes.delete(n.id);
                  _load();
                },
                child: const Text('Delete')),
          ]),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Evolution'), actions: [IconButton(icon: const Icon(Icons.refresh), onPressed: _load)]),
      body: loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(12),
              children: [
                _card('Health', [
                  if (health.isNotEmpty) Text(health, style: const TextStyle(color: Colors.red, fontWeight: FontWeight.bold)),
                  if (health.isNotEmpty) const SizedBox(height: 6),
                  SelectableText(summary),
                  const SizedBox(height: 6),
                  const Text('Run Self-Test (menu) after every update. If a number gets worse, the update screen warns you before you approve the next one.', style: TextStyle(fontSize: 12, color: Colors.grey)),
                ]),
                _card('Lessons from real build errors (${lessons.length})', [
                  if (lessonsMsg.isNotEmpty) Text(lessonsMsg, style: const TextStyle(fontSize: 12, color: Colors.grey)),
                  if (lessons.isEmpty && lessonsMsg.isEmpty) const Text('None yet.'),
                  for (final l in lessons.reversed)
                    ExpansionTile(
                      tilePadding: EdgeInsets.zero,
                      title: Text(l.rule, style: const TextStyle(fontSize: 13)),
                      subtitle: Text('${l.date}  ${l.file}  ${l.pattern.isEmpty ? 'note only' : 'has a proven check'}', style: const TextStyle(fontSize: 11)),
                      children: [
                        SelectableText('Error: ${l.error}\n${l.removed.isEmpty ? '' : '\nWrong:\n${l.removed.join('\n')}'}${l.added.isEmpty ? '' : '\n\nFixed:\n${l.added.join('\n')}'}', style: const TextStyle(fontFamily: 'monospace', fontSize: 11.5)),
                      ],
                    ),
                ]),
                _card('Learned notes (${notes.length})', [
                  const Text('Things the AI found online. A draft is never used until you confirm it. Check the source link first: web pages can be wrong.', style: TextStyle(fontSize: 12, color: Colors.grey)),
                  const SizedBox(height: 6),
                  if (notes.isEmpty) const Text('None yet. The chat saves a draft when it learns something and gives a source.'),
                  for (final n in notes.reversed) _noteTile(n),
                ]),
                _card('Keeping the GitHub token safe', const [
                  Text('Make a fine-grained token for THIS repo only. Contents: read and write. Actions: read and write (Repo Doctor starts runs). Workflows: read and write only if you want fixes to workflow files. Set an expiry date. The token is stored on this phone, removed from every text before it goes to an AI, and never leaves the GitHub calls.', style: TextStyle(fontSize: 12.5)),
                ]),
              ],
            ),
    );
  }
}
