import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'memory_store.dart';
import 'native_bridge.dart';

// CODE LAB: Vision writes a program, RUNS it, reads the errors and fixes it until it works.
// JavaScript runs offline. Python runs through Pyodide (needs internet the first time).

class CodeLabPage extends StatefulWidget {
  const CodeLabPage({super.key});
  @override
  State<CodeLabPage> createState() => _CodeLabPageState();
}

class _CodeLabPageState extends State<CodeLabPage> {
  String lang = 'js';
  final task = TextEditingController();
  final code = TextEditingController();
  final List<String> steps = [];
  String output = '';
  String status = '';
  bool busy = false;
  String brain = 'auto';
  List<String> choices = ['auto'];
  final StringBuffer _buf = StringBuffer();
  Completer<Map<String, dynamic>>? _c;
  late final WebViewController web;

  @override
  void initState() {
    super.initState();
    web = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..addJavaScriptChannel('Out', onMessageReceived: (m) {
        try {
          final j = Map<String, dynamic>.from(jsonDecode(m.message) as Map);
          if (j['t'] == 'log') {
            if (_buf.length < 20000) _buf.writeln(j['m']);
          } else if (j['t'] == 'done' || j['t'] == 'error') {
            if (!(_c?.isCompleted ?? true)) _c!.complete(j);
          }
        } catch (_) {}
      });
    _models();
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

  String _jsPage(String src) {
    final enc = jsonEncode(src).replaceAll('</', '<\\/');
    return '''<html><body><script>
function P(o){Out.postMessage(JSON.stringify(o))}
['log','info','warn','error'].forEach(function(k){console[k]=function(){var a=[].slice.call(arguments).map(function(x){try{return typeof x==='string'?x:JSON.stringify(x)}catch(e){return String(x)}}).join(' ');P({t:'log',m:(k==='log'||k==='info'?'':k.toUpperCase()+': ')+a})}});
window.onerror=function(m,s,l){P({t:'error',m:String(m)+(l?' (line '+l+')':'')})};
window.onunhandledrejection=function(e){P({t:'error',m:String(e.reason)})};
(async function(){try{var AF=Object.getPrototypeOf(async function(){}).constructor;await new AF($enc)();P({t:'done'})}catch(e){P({t:'error',m:String(e&&e.stack?e.stack.split('\\n').slice(0,3).join(' '):e)})}})();
</script></body></html>''';
  }

  String _pyPage(String src) {
    final enc = jsonEncode(src).replaceAll('</', '<\\/');
    return '''<html><body><script src="https://cdn.jsdelivr.net/pyodide/v0.26.4/full/pyodide.js"></script><script>
function P(o){Out.postMessage(JSON.stringify(o))}
(async function(){try{var py=await loadPyodide();py.setStdout({batched:function(s){P({t:'log',m:s})}});py.setStderr({batched:function(s){P({t:'log',m:'ERR: '+s})}});
var src=$enc;try{await py.loadPackagesFromImports(src)}catch(e){}
await py.runPythonAsync(src);P({t:'done'})}catch(e){P({t:'error',m:String(e&&e.message?e.message:e).split('\\n').slice(-4).join(' ')})}})();
</script></body></html>''';
  }

  // Runs the program in a sandboxed page. Returns the printed output and an error (empty when it worked).
  Future<(String, String)> _run(String src) async {
    _buf.clear();
    _c = Completer<Map<String, dynamic>>();
    await web.loadHtmlString(lang == 'js' ? _jsPage(src) : _pyPage(src));
    final limit = lang == 'js' ? 15 : 150;
    final r = await _c!.future.timeout(Duration(seconds: limit), onTimeout: () => {'t': 'error', 'm': 'Timed out after $limit seconds (an endless loop, or Python could not load: it needs internet the first time).'});
    await web.loadHtmlString('<html></html>');
    var err = r['t'] == 'error' ? (r['m'] ?? 'Unknown error').toString() : '';
    if (err.contains('loadPyodide')) err = 'Python could not start. It needs an internet connection the first time.';
    var out = _buf.toString().trim();
    if (out.length > 4000) out = '${out.substring(0, 4000)}…';
    return (out, err);
  }

  Future<String> _ask(String system, String user) async {
    final g = await Gateway.connect();
    if (g == null) throw 'The built-in gateway is not running.';
    final mem = await MemoryStore.block(maxChars: 400);
    Object? last;
    for (var i = 0; i < 3; i++) {
      try {
        final r = await http
            .post(Uri.parse('${g.root}/v1/chat/completions'),
                headers: {'Content-Type': 'application/json', 'Authorization': 'Bearer ${g.apiKey}'},
                body: jsonEncode({
                  'model': brain,
                  'temperature': 0.3,
                  'max_tokens': 5000,
                  'messages': [
                    {'role': 'system', 'content': '$system$mem'},
                    {'role': 'user', 'content': user},
                  ]
                }))
            .timeout(const Duration(minutes: 10));
        if (r.statusCode >= 400) throw 'Error ${r.statusCode}';
        final j = jsonDecode(utf8.decode(r.bodyBytes));
        return (j['choices'][0]['message']['content'] ?? '').toString();
      } catch (e) {
        last = e;
        await Future.delayed(Duration(seconds: 3 + i * 6));
      }
    }
    throw last ?? 'Unknown error';
  }

  String _code(String raw) {
    var t = raw.trim();
    final f = RegExp(r'```(?:\w+)?\s*([\s\S]*?)```').firstMatch(t);
    if (f != null) t = f.group(1)!.trim();
    return t;
  }

  String get _langName => lang == 'js' ? 'JavaScript' : 'Python';

  Future<void> _build() async {
    final t = task.text.trim();
    if (t.isEmpty || busy) return;
    setState(() {
      busy = true;
      steps.clear();
      output = '';
      status = '';
    });
    final sys = 'You write a complete $_langName program that does the task. It runs in a sandbox: no user input, no files, ${lang == 'js' ? 'no DOM needed' : 'no input()'}. '
        'It must PRINT its results (${lang == 'js' ? 'console.log' : 'print'}). Keep it focused and correct. Reply with ONLY the code, no explanation.';
    try {
      steps.add('Writing the first version…');
      setState(() {});
      var src = _code(await _ask(sys, 'TASK: $t'));
      for (var attempt = 1; attempt <= 4; attempt++) {
        code.text = src;
        steps.add('Running (try $attempt)…');
        setState(() {});
        final r = await _run(src);
        output = r.$1;
        var problem = r.$2;
        if (problem.isEmpty && r.$1.isEmpty) problem = 'The program ran but printed nothing. It must print its result.';
        if (problem.isEmpty) {
          steps.add('Worked on try $attempt.');
          status = attempt == 1 ? 'Passed first time.' : 'Fixed and passed on try $attempt.';
          break;
        }
        steps.add('Problem: ${problem.length > 160 ? problem.substring(0, 160) : problem}');
        if (attempt == 4) {
          status = 'Still failing after 4 tries. See the last error above; you can edit the code and press Run.';
          output = '${output.isEmpty ? '' : '$output\n\n'}ERROR: $problem';
          break;
        }
        steps.add('Fixing it…');
        setState(() {});
        src = _code(await _ask(sys, 'TASK: $t\n\nCODE:\n$src\n\nPROBLEM when it ran:\n$problem\n\nOUTPUT SO FAR:\n${r.$1}\n\nReturn the COMPLETE fixed program only.'));
      }
    } catch (e) {
      status = 'Problem: $e';
    }
    if (mounted) setState(() => busy = false);
  }

  Future<void> _runMine() async {
    if (busy || code.text.trim().isEmpty) return;
    setState(() {
      busy = true;
      output = '';
      status = 'Running…';
    });
    try {
      final r = await _run(code.text);
      output = r.$2.isEmpty ? r.$1 : '${r.$1.isEmpty ? '' : '${r.$1}\n\n'}ERROR: ${r.$2}';
      status = r.$2.isEmpty ? 'Finished.' : 'It failed. Press "Fix with AI" to let Vision repair it.';
    } catch (e) {
      status = 'Problem: $e';
    }
    if (mounted) setState(() => busy = false);
  }

  Future<void> _fixMine() async {
    if (busy || code.text.trim().isEmpty) return;
    setState(() {
      busy = true;
      status = 'Fixing…';
    });
    try {
      final sys = 'You fix $_langName programs. Reply with ONLY the complete fixed code, no explanation.';
      final src = _code(await _ask(sys, 'CODE:\n${code.text}\n\nWHAT WENT WRONG:\n$output\n${task.text.trim().isEmpty ? '' : '\nINTENDED TASK: ${task.text.trim()}'}'));
      code.text = src;
      final r = await _run(src);
      output = r.$2.isEmpty ? r.$1 : '${r.$1.isEmpty ? '' : '${r.$1}\n\n'}ERROR: ${r.$2}';
      status = r.$2.isEmpty ? 'Fixed and ran.' : 'Still failing. Try again or describe the problem in the task box.';
    } catch (e) {
      status = 'Problem: $e';
    }
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Code Lab'),
        actions: [
          PopupMenuButton<String>(
            tooltip: 'Which AI writes the code',
            icon: const Icon(Icons.memory),
            onSelected: _pick,
            itemBuilder: (_) => [for (final c in choices) CheckedPopupMenuItem(value: c, checked: brain == c, child: Text(c == 'auto' ? 'Auto (smart routing)' : c))],
          ),
        ],
      ),
      body: Stack(children: [
        ListView(padding: const EdgeInsets.all(12), children: [
          SegmentedButton<String>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: 'js', label: Text('JavaScript (offline)')),
              ButtonSegment(value: 'py', label: Text('Python (online)')),
            ],
            selected: {lang},
            onSelectionChanged: busy ? null : (v) => setState(() => lang = v.first),
          ),
          const SizedBox(height: 10),
          TextField(controller: task, minLines: 2, maxLines: 5, decoration: const InputDecoration(hintText: 'What should the program do? e.g. "list the first 30 prime numbers and their sum"', border: OutlineInputBorder())),
          const SizedBox(height: 8),
          FilledButton.icon(onPressed: busy ? null : _build, icon: const Icon(Icons.auto_fix_high), label: const Text('Write, test and fix')),
          if (busy) const Padding(padding: EdgeInsets.only(top: 8), child: LinearProgressIndicator()),
          for (final s in steps) Padding(padding: const EdgeInsets.only(top: 3), child: Text('• $s', style: const TextStyle(fontSize: 12, color: Colors.white60))),
          if (status.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Text(status, style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.lightGreenAccent))),
          const SizedBox(height: 10),
          const Text('Code (you can edit it)', style: TextStyle(color: Colors.white70)),
          const SizedBox(height: 4),
          TextField(controller: code, minLines: 8, maxLines: 22, style: const TextStyle(fontFamily: 'monospace', fontSize: 12), decoration: const InputDecoration(border: OutlineInputBorder())),
          const SizedBox(height: 6),
          Row(children: [
            Expanded(child: OutlinedButton.icon(onPressed: busy ? null : _runMine, icon: const Icon(Icons.play_arrow), label: const Text('Run'))),
            const SizedBox(width: 8),
            Expanded(child: OutlinedButton.icon(onPressed: busy ? null : _fixMine, icon: const Icon(Icons.build), label: const Text('Fix with AI'))),
            IconButton(
                tooltip: 'Copy code',
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: code.text));
                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Copied.')));
                },
                icon: const Icon(Icons.copy)),
          ]),
          const SizedBox(height: 10),
          const Text('Output', style: TextStyle(color: Colors.white70)),
          Container(
            width: double.infinity,
            margin: const EdgeInsets.only(top: 4),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(color: const Color(0xFF101216), borderRadius: BorderRadius.circular(8), border: Border.all(color: Colors.white12)),
            child: SelectableText(output.isEmpty ? '(nothing yet)' : output, style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
          ),
          const SizedBox(height: 40),
        ]),
        // the page that runs the code lives here, hidden behind everything
        Positioned(left: 0, top: 0, width: 1, height: 1, child: WebViewWidget(controller: web)),
      ]),
    );
  }
}
