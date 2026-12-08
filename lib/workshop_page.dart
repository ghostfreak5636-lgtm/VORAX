import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'memory_store.dart';
import 'native_bridge.dart';

// WORKSHOP: Vision makes real things you can open, change, save and share.
// Everything is one self-contained web page, so it works offline and opens anywhere.

class WKind {
  final String id, label, hint, spec;
  final IconData icon;
  const WKind(this.id, this.label, this.icon, this.hint, this.spec);
}

const List<WKind> kKinds = [
  WKind('doc', 'Document', Icons.description, 'A report, letter, CV, essay or guide',
      'a polished printable document: A4-style page, clear headings, tidy typography, tables where useful, and print CSS so Print then Save as PDF looks perfect'),
  WKind('slides', 'Slide deck', Icons.slideshow, 'A presentation on any topic',
      'a slide deck: every slide is a full-screen section with big readable text, swipe, tap and arrow-key navigation done in JavaScript, a slide counter, simple transitions, and a clear visual style'),
  WKind('sheet', 'Spreadsheet', Icons.grid_on, 'A budget, tracker or list with formulas',
      'a spreadsheet: an editable grid (A, B, C columns and numbered rows) where cells accept numbers, text and formulas like =A1+B1, =SUM(A1:A5), =AVERAGE(B1:B9), recalculating live in JavaScript, with add-row and add-column buttons and the data kept in localStorage'),
  WKind('site', 'Website or tool', Icons.language, 'A website, calculator or small app',
      'a responsive website or small working web app with real interactive JavaScript, good mobile layout, and a modern clean design'),
  WKind('dash', 'Dashboard', Icons.dashboard, 'Charts and numbers from data you give',
      'a dashboard: KPI tiles plus charts (bars, lines, donuts) drawn with inline SVG or canvas from the exact data in the request, with hover or tap details. Use ONLY the numbers the user gave; never invent data'),
  WKind('diagram', 'Diagram', Icons.account_tree, 'Flowchart, mind map or plan',
      'a clear diagram, flowchart or mind map drawn in inline SVG with readable labels, arrows and colour grouping, scaled to fit a phone screen and zoomable'),
  WKind('anim', 'Short animation', Icons.movie_creation, 'A 10 to 20 second animated piece',
      'a short looping animated motion piece (10 to 20 seconds) built with CSS, SVG and JavaScript, with a Replay button and smooth easing'),
];

const String _rules = 'Reply with ONE complete HTML file and nothing else: start with <!doctype html>, no explanation, no markdown fences. '
    'Everything inline (CSS and JavaScript in the file), no external links, fonts, images or libraries, so it works offline. '
    'Include <meta name="viewport" content="width=device-width, initial-scale=1">. Make it look professional and work on a small phone screen. '
    'Never imitate a real company, bank or person, never fake receipts, reviews or records, and never collect passwords or payment details.';

// Jobs keep running when you leave the screen. The app only needs to stay alive.
class _Jobs {
  static final Set<String> building = {};
  static final Map<String, String> results = {};
  static final Map<String, String> errors = {};
  static final Map<String, String> progress = {};
  static final ValueNotifier<int> tick = ValueNotifier<int>(0);
}

class WorkshopPage extends StatefulWidget {
  const WorkshopPage({super.key});
  @override
  State<WorkshopPage> createState() => _WorkshopPageState();
}

class _WorkshopPageState extends State<WorkshopPage> {
  List<Map<String, dynamic>> items = [];

  void _t() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _jobsListen();
    _load();
  }

  void _jobsListen() => _Jobs.tick.addListener(_t);

  @override
  void dispose() {
    _Jobs.tick.removeListener(_t);
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final p = await SharedPreferences.getInstance();
      final s = p.getString('workshop_v1');
      if (s != null) items = (jsonDecode(s) as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    } catch (_) {}
    if (mounted) setState(() {});
  }

  Future<void> _store() async {
    try {
      final p = await SharedPreferences.getInstance();
      while (items.length > 15) {
        items.removeLast();
      }
      await p.setString('workshop_v1', jsonEncode(items));
    } catch (_) {}
  }

  void _open(Map<String, dynamic> it, {String? first}) async {
    await Navigator.push(
        context,
        MaterialPageRoute(
            builder: (_) => _EditorPage(
                item: it,
                firstPrompt: first,
                onSave: (m) {
                  final i = items.indexWhere((x) => x['id'] == m['id']);
                  if (i >= 0) {
                    items[i] = m;
                  } else {
                    items.insert(0, m);
                  }
                  _store();
                },
                onDelete: (id) {
                  items.removeWhere((x) => x['id'] == id);
                  _store();
                })));
    if (mounted) setState(() {});
  }

  void _new() {
    var kind = kKinds.first;
    final tc = TextEditingController();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => Padding(
          padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.of(c).viewInsets.bottom),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('What do you want to make?', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            const SizedBox(height: 10),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final k in kKinds)
                ChoiceChip(
                  avatar: Icon(k.icon, size: 18),
                  label: Text(k.label),
                  selected: kind.id == k.id,
                  onSelected: (_) => set(() => kind = k),
                ),
            ]),
            const SizedBox(height: 10),
            TextField(
              controller: tc,
              minLines: 3,
              maxLines: 6,
              decoration: InputDecoration(hintText: kind.hint, border: const OutlineInputBorder(), helperText: 'Say what it is for. For a dashboard or spreadsheet, paste your numbers.'),
            ),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                icon: const Icon(Icons.auto_awesome),
                label: const Text('Make it'),
                onPressed: () {
                  final t = tc.text.trim();
                  if (t.isEmpty) return;
                  Navigator.pop(c);
                  final it = <String, dynamic>{
                    'id': DateTime.now().millisecondsSinceEpoch.toString(),
                    'kind': kind.id,
                    'title': t.length > 40 ? '${t.substring(0, 40)}…' : t,
                    'html': '',
                    'ts': DateTime.now().millisecondsSinceEpoch,
                  };
                  _open(it, first: t);
                },
              ),
            ),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Workshop')),
      floatingActionButton: FloatingActionButton.extended(onPressed: _new, icon: const Icon(Icons.add), label: const Text('Make something')),
      body: items.isEmpty
          ? const Center(
              child: Padding(
                padding: EdgeInsets.all(28),
                child: Text('Make documents, slide decks, spreadsheets, websites, dashboards, diagrams and short animations.\n\nThey open right here, you can ask for changes, and you can save them to your phone.',
                    textAlign: TextAlign.center, style: TextStyle(fontSize: 15, color: Colors.white70)),
              ),
            )
          : ListView(padding: const EdgeInsets.fromLTRB(12, 12, 12, 90), children: [
              for (final it in items)
                Card(
                  child: ListTile(
                    leading: Icon(kKinds.firstWhere((k) => k.id == it['kind'], orElse: () => kKinds.first).icon),
                    title: Text((it['title'] ?? '').toString(), maxLines: 2, overflow: TextOverflow.ellipsis),
                    subtitle: Text(_Jobs.building.contains(it['id']) ? (_Jobs.progress[it['id']] ?? 'Building in the background…') : kKinds.firstWhere((k) => k.id == it['kind'], orElse: () => kKinds.first).label),
                    trailing: _Jobs.building.contains(it['id']) ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)) : null,
                    onTap: () => _open(it),
                  ),
                ),
            ]),
    );
  }
}

class _EditorPage extends StatefulWidget {
  final Map<String, dynamic> item;
  final String? firstPrompt;
  final void Function(Map<String, dynamic>) onSave;
  final void Function(String) onDelete;
  const _EditorPage({required this.item, required this.onSave, required this.onDelete, this.firstPrompt});
  @override
  State<_EditorPage> createState() => _EditorPageState();
}

class _EditorPageState extends State<_EditorPage> {
  late Map<String, dynamic> it;
  final WebViewController web = WebViewController()..setJavaScriptMode(JavaScriptMode.unrestricted);
  final tc = TextEditingController();
  bool busy = false;
  String tab = 'preview';
  String? note;
  String brain = 'auto';
  List<String> choices = ['auto'];

  WKind get kind => kKinds.firstWhere((k) => k.id == it['kind'], orElse: () => kKinds.first);
  String get html => (it['html'] ?? '').toString();

  @override
  void initState() {
    super.initState();
    it = Map<String, dynamic>.from(widget.item);
    if (html.isNotEmpty) web.loadHtmlString(html);
    busy = _Jobs.building.contains(it['id']);
    _Jobs.tick.addListener(_onTick);
    _models().then((_) {
      if (widget.firstPrompt != null && mounted) _go(widget.firstPrompt!, first: true);
    });
  }

  @override
  void dispose() {
    _Jobs.tick.removeListener(_onTick);
    super.dispose();
  }

  void _onTick() {
    if (!mounted) return;
    final id = (it['id'] ?? '').toString();
    final r = _Jobs.results[id];
    if (r != null && r != html) {
      it['html'] = r;
      web.loadHtmlString(r);
    }
    final e = _Jobs.errors[id];
    setState(() {
      busy = _Jobs.building.contains(id);
      if (e != null) note = e;
    });
  }

  Future<void> _models() async {
    final c = <String>['auto'];
    try {
      final p = await SharedPreferences.getInstance();
      brain = p.getString('workshop_brain') ?? 'auto';
      final g = await NativeBridge.invoke('geminiKey');
      if (g is String && g.contains('|') && !g.startsWith('error')) {
        final m = g.substring(g.indexOf('|') + 1);
        if (m.isNotEmpty) c.add(m);
      }
      final gw = await Gateway.connect();
      if (gw != null) {
        final d = await gw.get('/admin/local');
        for (final m in ((d['models'] as List?) ?? const [])) {
          if (m is Map && m['installed'] == true && m['id'] != null) c.add('local/${m['id']}');
        }
      }
    } catch (_) {}
    if (!c.contains(brain)) c.add(brain);
    if (mounted) setState(() => choices = c);
  }

  Future<void> _pick(String b) async {
    setState(() => brain = b);
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString('workshop_brain', b);
    } catch (_) {}
  }

  String _clean(String raw) {
    var t = raw.trim();
    final f = RegExp(r'```(?:html)?\s*([\s\S]*?)```').firstMatch(t);
    if (f != null) t = f.group(1)!.trim();
    final i = t.toLowerCase().indexOf('<!doctype');
    final j = t.toLowerCase().indexOf('<html');
    final s = i >= 0 ? i : j;
    if (s > 0) t = t.substring(s);
    return t;
  }

  Future<String> _ask(String system, String user, {int maxTokens = 9000, double temp = 0.6}) async {
    final g = await Gateway.connect();
    if (g == null) throw 'The built-in gateway is not running.';
    system = '$system${await MemoryStore.block(maxChars: 600)}';
    final r = await http
        .post(Uri.parse('${g.root}/v1/chat/completions'),
            headers: {'Content-Type': 'application/json', 'Authorization': 'Bearer ${g.apiKey}'},
            body: jsonEncode({
              'model': brain,
              'temperature': temp,
              'max_tokens': maxTokens,
              'messages': [
                {'role': 'system', 'content': system},
                {'role': 'user', 'content': user},
              ]
            }))
        .timeout(const Duration(minutes: 25));
    if (r.statusCode >= 400) {
      String m = 'Error ${r.statusCode}';
      try {
        m = jsonDecode(utf8.decode(r.bodyBytes))['error']['message'].toString();
      } catch (_) {}
      throw m;
    }
    final j = jsonDecode(utf8.decode(r.bodyBytes));
    final c = j['choices'][0];
    note = (c['finish_reason'] ?? '').toString() == 'length' ? 'The model ran out of room, so the end may be cut. Ask it to "finish and shorten it".' : null;
    return (c['message']['content'] ?? '').toString();
  }

  // Every call is retried a few times, so one slow or busy moment does not ruin a big build.
  Future<String> _askR(String system, String user, {int maxTokens = 3000, double temp = 0.6}) async {
    Object? last;
    for (var i = 0; i < 4; i++) {
      try {
        return await _ask(system, user, maxTokens: maxTokens, temp: temp);
      } catch (e) {
        last = e;
        final m = e.toString().toLowerCase();
        if (m.contains('401') || m.contains('invalid api key') || m.contains('gateway is not running')) break;
        await Future.delayed(Duration(seconds: 3 + i * 6));
      }
    }
    throw last ?? 'Unknown error';
  }

  void _prog(String s) {
    _Jobs.progress[(it['id'] ?? '').toString()] = s;
    _Jobs.tick.value++;
  }

  String _strip(String t) {
    var x = t.trim();
    final f = RegExp(r'```(?:html|css|json|js)?\s*([\s\S]*?)```').firstMatch(x);
    if (f != null) x = f.group(1)!.trim();
    return x;
  }

  // Big things are built in pieces: a plan, a style, then one section at a time. Finished pieces are kept, so "Try again" carries on where it stopped.
  Future<String> _staged(String prompt) async {
    final k = kind;
    Map<String, dynamic> plan = it['plan'] is Map ? Map<String, dynamic>.from(it['plan'] as Map) : {};
    if (plan['parts'] is! List || (plan['parts'] as List).isEmpty) {
      _prog('Planning…');
      final raw = await _askR(
          'You are a planner for ${k.spec}. Reply with ONLY JSON, no other words: {"title":"short title","style":"colours as hex codes, mood, fonts (system fonts only)","parts":[{"title":"short","brief":"what this part contains, 1 to 2 sentences"}]}. '
              'Use ${k.id == 'slides' ? '8 to 12 slides' : '5 to 8 parts'}. Make them rich and specific to the request, not generic.',
          prompt,
          maxTokens: 1800,
          temp: 0.4);
      final t = _strip(raw);
      final a = t.indexOf('{'), b = t.lastIndexOf('}');
      try {
        plan = Map<String, dynamic>.from(jsonDecode(t.substring(a, b + 1)) as Map);
      } catch (_) {
        plan = {
          'title': prompt.length > 40 ? prompt.substring(0, 40) : prompt,
          'style': 'dark blue and white, clean sans-serif',
          'parts': [
            {'title': 'Introduction', 'brief': 'Introduce the topic.'},
            {'title': 'The big picture', 'brief': 'Explain the main idea clearly.'},
            {'title': 'Examples', 'brief': 'Real examples.'},
            {'title': 'What comes next', 'brief': 'Where this is going and a closing call to action.'},
          ]
        };
      }
      if (plan['parts'] is! List || (plan['parts'] as List).isEmpty) throw 'The plan came back empty. Try again.';
      it['plan'] = plan;
      it['done'] = <String, dynamic>{};
      it.remove('css');
      widget.onSave(it);
    }
    final parts = (plan['parts'] as List).map((e) => e is Map ? Map<String, dynamic>.from(e) : {'title': e.toString(), 'brief': ''}).toList();
    final outline = [for (var i = 0; i < parts.length; i++) '${i + 1}. ${parts[i]['title']}: ${parts[i]['brief']}'].join('\n');
    var css = (it['css'] ?? '').toString();
    if (css.isEmpty) {
      _prog('Designing the look…');
      css = _strip(await _askR(
          'You write ONLY CSS (no tags, no explanation) for ${k.spec}. Style: ${plan['style']}. Mobile-first, system fonts, good spacing and contrast. '
              'Provide classes: body, nav.topnav, .part (each section), h1,h2,h3, p, .card, .grid (responsive), .btn, .badge, .hero, table, footer. Keep it under 120 lines.',
          'Request: $prompt\nOutline:\n$outline',
          maxTokens: 2500,
          temp: 0.5));
      css = css.replaceAll(RegExp(r'</?style[^>]*>', caseSensitive: false), '');
      it['css'] = css;
      widget.onSave(it);
    }
    final done = it['done'] is Map ? Map<String, dynamic>.from(it['done'] as Map) : <String, dynamic>{};
    for (var i = 0; i < parts.length; i++) {
      final key = '$i';
      if ((done[key] ?? '').toString().isNotEmpty) continue;
      _prog('Part ${i + 1} of ${parts.length}: ${parts[i]['title']}');
      final tag = k.id == 'slides' ? '<section class="slide">' : '<section class="part" id="p$i">';
      final raw = await _askR(
          'You write ONE piece of a ${k.label.toLowerCase()} as an HTML fragment: exactly one $tag ... </section>. No <html>, <head> or <body> tags, no explanation. '
              'Use the shared CSS classes. Real, specific, well-written content, not filler. You may include small inline <script> for interactivity or charts. No external resources.${k.id == 'dash' ? ' Use only numbers from the request.' : ''}',
          'WHOLE PROJECT REQUEST: $prompt\n\nOUTLINE:\n$outline\n\nSHARED CSS (summary):\n${css.length > 1500 ? css.substring(0, 1500) : css}\n\nWrite part ${i + 1}: "${parts[i]['title']}" - ${parts[i]['brief']}',
          maxTokens: 3500,
          temp: 0.7);
      var frag = _strip(raw).replaceAll(RegExp(r'</?(?:html|head|body)[^>]*>|<!doctype[^>]*>', caseSensitive: false), '').trim();
      if (!frag.contains('<')) throw 'Part ${i + 1} came back empty.';
      if (!frag.toLowerCase().contains('</section>')) frag = '$frag</section>';
      done[key] = frag;
      it['done'] = done;
      widget.onSave(it);
    }
    _prog('Putting it together…');
    final title = (plan['title'] ?? 'Vision').toString().replaceAll('<', '');
    final body = StringBuffer();
    String extraCss = '';
    String tail = '';
    if (k.id == 'slides') {
      body.writeln('<div class="deck">');
      for (var i = 0; i < parts.length; i++) {
        body.writeln(done['$i']);
      }
      body.writeln('</div><div id="ctr" style="position:fixed;right:14px;bottom:10px;font:13px sans-serif;opacity:.7"></div>');
      extraCss = 'html,body{margin:0;height:100%;overflow:hidden}.deck{display:flex;overflow-x:auto;scroll-snap-type:x mandatory;height:100vh;width:100vw}'
          '.slide{min-width:100vw;width:100vw;height:100vh;scroll-snap-align:start;box-sizing:border-box;padding:6vw 7vw;overflow:auto;display:flex;flex-direction:column;justify-content:center}';
      tail = '<script>var d=document.querySelector(".deck"),c=document.getElementById("ctr");function u(){c.textContent=(Math.round(d.scrollLeft/innerWidth)+1)+" / "+d.children.length}d.addEventListener("scroll",u);u();'
          'document.addEventListener("keydown",function(e){if(e.key=="ArrowRight")d.scrollBy({left:innerWidth,behavior:"smooth"});if(e.key=="ArrowLeft")d.scrollBy({left:-innerWidth,behavior:"smooth"})});</script>';
    } else {
      if (k.id == 'site') {
        body.writeln('<nav class="topnav">');
        for (var i = 0; i < parts.length; i++) {
          body.writeln('<a href="#p$i">${(parts[i]['title'] ?? '').toString().replaceAll('<', '')}</a> ');
        }
        body.writeln('</nav>');
      }
      body.writeln(k.id == 'doc' ? '<main class="doc">' : '<main>');
      for (var i = 0; i < parts.length; i++) {
        body.writeln(done['$i']);
      }
      body.writeln('</main>');
      extraCss = 'html{scroll-behavior:smooth}img,svg,canvas,table{max-width:100%}' +
          (k.id == 'doc' ? '.doc{max-width:820px;margin:0 auto;padding:24px}@media print{nav{display:none}body{background:#fff;color:#000}}' : '') +
          (k.id == 'site' ? '.topnav{position:sticky;top:0;z-index:5;display:flex;gap:14px;overflow-x:auto;padding:10px 14px;background:rgba(10,12,20,.9)}.topnav a{white-space:nowrap;color:inherit;text-decoration:none}' : '');
    }
    return '<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>$title</title><style>$css\n$extraCss</style></head><body>\n$body\n$tail</body></html>';
  }

  Future<void> _go(String ask, {bool first = false}) async {
    final id = (it['id'] ?? '').toString();
    if (busy || _Jobs.building.contains(id)) return;
    setState(() {
      busy = true;
      note = null;
    });
    _Jobs.building.add(id);
    _Jobs.errors.remove(id);
    _Jobs.progress[id] = 'Starting…';
    final base = (it['prompt'] ?? '').toString();
    final fresh = html.isEmpty;
    final prompt = fresh ? (first || base.isEmpty ? ask : (ask.trim().length < 30 ? base : '$base\n$ask')) : ask;
    if (fresh) it['prompt'] = prompt;
    if (first) widget.onSave(it); // shows up in the list straight away as "Building"
    _Jobs.tick.value++;
    try {
      String out;
      final staged = const ['site', 'doc', 'slides', 'dash'].contains(kind.id);
      if (fresh && staged) {
        out = await _staged(prompt);
      } else {
        _prog(fresh ? 'Building…' : 'Making your change…');
        final sys = 'You are the Workshop of an AI app. You build ${kind.spec}. $_rules';
        final user = fresh ? 'Make this:\n$prompt' : 'CURRENT FILE:\n${html.length > 70000 ? html.substring(0, 70000) : html}\n\nCHANGE REQUEST: $ask\n\nReturn the COMPLETE updated file.';
        out = _clean(await _askR(sys, user, maxTokens: 9000));
        if (out.length < 80 || !out.toLowerCase().contains('<')) throw 'The model did not return a page. Press Try again or pick a different model (chip icon, top right).';
        if (!out.toLowerCase().contains('</html>')) out = '$out\n</body></html>';
      }
      it['html'] = out;
      it.remove('plan');
      it.remove('done');
      it.remove('css');
      it['ts'] = DateTime.now().millisecondsSinceEpoch;
      widget.onSave(it);
      _Jobs.results[id] = out;
      if (mounted) {
        await web.loadHtmlString(out);
        tc.clear();
        tab = 'preview';
      }
    } catch (e) {
      final m = e is TimeoutException ? 'This model took too long. Press Try again (finished parts are kept) or pick a faster model with the chip icon.' : e.toString();
      _Jobs.errors[id] = m;
      note = m;
    }
    _Jobs.building.remove(id);
    _Jobs.progress.remove(id);
    _Jobs.tick.value++;
    if (mounted) setState(() => busy = false);
  }

  String get _fileName {
    final base = (it['title'] ?? 'vision').toString().toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-').replaceAll(RegExp(r'^-+|-+$'), '');
    return '${base.isEmpty ? 'vision' : (base.length > 30 ? base.substring(0, 30) : base)}.html';
  }

  Future<void> _saveFile() async {
    if (html.isEmpty) return;
    try {
      final r = await FilePicker.saveFile(fileName: _fileName, bytes: Uint8List.fromList(utf8.encode(html)), mimeType: 'text/html');
      _snack(r == null ? 'Not saved.' : 'Saved. Open it in Chrome, then menu > Print > Save as PDF if you want a PDF.');
    } catch (e) {
      _snack('Could not save: $e');
    }
  }

  void _snack(String s) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s)));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text((it['title'] ?? '').toString(), style: const TextStyle(fontSize: 15), maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          PopupMenuButton<String>(
            tooltip: 'Which AI builds it',
            icon: const Icon(Icons.memory),
            onSelected: _pick,
            itemBuilder: (_) => [
              for (final c in choices) CheckedPopupMenuItem(value: c, checked: brain == c, child: Text(c == 'auto' ? 'Auto (smart routing)' : c)),
            ],
          ),
          IconButton(tooltip: 'Save to phone', icon: const Icon(Icons.save_alt), onPressed: busy ? null : _saveFile),
          IconButton(
              tooltip: 'Copy the code',
              icon: const Icon(Icons.copy),
              onPressed: html.isEmpty
                  ? null
                  : () {
                      Clipboard.setData(ClipboardData(text: html));
                      _snack('Copied.');
                    }),
          IconButton(
              tooltip: 'Delete',
              icon: const Icon(Icons.delete_outline),
              onPressed: () {
                widget.onDelete((it['id'] ?? '').toString());
                Navigator.pop(context);
              }),
        ],
      ),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 6, 8, 2),
          child: SegmentedButton<String>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: 'preview', label: Text('Preview'), icon: Icon(Icons.visibility)),
              ButtonSegment(value: 'code', label: Text('Code'), icon: Icon(Icons.code)),
            ],
            selected: {tab},
            onSelectionChanged: (v) => setState(() => tab = v.first),
          ),
        ),
        if (note != null)
          Container(
            width: double.infinity,
            color: const Color(0xFF3A2A12),
            padding: const EdgeInsets.all(8),
            child: Row(children: [
              Expanded(child: Text(note!, style: const TextStyle(fontSize: 13))),
              if (!busy && html.isEmpty && (it['prompt'] ?? '').toString().isNotEmpty) TextButton(onPressed: () => _go((it['prompt'] ?? '').toString()), child: const Text('Try again')),
            ]),
          ),
        Expanded(
          child: html.isEmpty
              ? Center(child: Text(busy ? '${_Jobs.progress[(it['id'] ?? '').toString()] ?? 'Building it…'}\n\nYou can leave this screen. It keeps building and shows up in your Workshop list when done.' : 'Nothing here yet.', textAlign: TextAlign.center, style: const TextStyle(color: Colors.white70, fontSize: 16)))
              : tab == 'preview'
                  ? WebViewWidget(controller: web)
                  : SingleChildScrollView(padding: const EdgeInsets.all(10), child: SelectableText(html, style: const TextStyle(fontFamily: 'monospace', fontSize: 11))),
        ),
        if (busy) const LinearProgressIndicator(minHeight: 2),
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
          child: Row(children: [
            Expanded(
              child: TextField(
                controller: tc,
                minLines: 1,
                maxLines: 3,
                decoration: const InputDecoration(hintText: 'Ask for a change…', border: OutlineInputBorder()),
              ),
            ),
            IconButton(
                icon: const Icon(Icons.send),
                onPressed: busy
                    ? null
                    : () {
                        final t = tc.text.trim();
                        if (t.isNotEmpty) _go(t);
                      }),
          ]),
        ),
      ]),
    );
  }
}
