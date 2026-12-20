import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'grounding.dart';
import 'native_bridge.dart';
import 'safety.dart';
import 'learning.dart';
import 'metrics.dart';

// REPO DOCTOR
// The Playground agents cannot see GitHub, so they can never really fix a failed run: they can only talk about it.
// This page does the part that needs real access, and only ever reports what GitHub itself said:
//   1. It reads the newest FAILED run, finds the failed job and step and downloads the real log.
//   2. It picks the real error line (the last ##[error]) and checks a built-in playbook of known failures.
//   3. It asks the AI for a fix, but the AI only sees that log and the real files, and it must quote one log line as
//      EVIDENCE. If the quoted line is not in the log, the plan is thrown away (this is the anti-hallucination gate).
//   4. You approve, it commits, starts a new run, and waits. It says FIXED only when GitHub reports success.
//   5. After 3 fixes in a row that did not work it stops guessing.
// It uses the same GitHub token as Upgrade Vision (fine-grained: Contents + Actions read/write, and Workflows if the
// fix touches a workflow file).

class _Gh {
  final String token, repo;
  _Gh(this.token, this.repo);

  Map<String, String> get _h => {
        'Authorization': 'Bearer $token',
        'Accept': 'application/vnd.github+json',
        'X-GitHub-Api-Version': '2022-11-28',
        'User-Agent': 'vision-repo-doctor',
        'Content-Type': 'application/json',
      };

  Future<dynamic> call(String method, String path, {Object? body}) async {
    final req = http.Request(method, Uri.parse('https://api.github.com/repos/$repo$path'));
    req.headers.addAll(_h);
    if (body != null) req.body = jsonEncode(body);
    final res = await http.Response.fromStream(await req.send().timeout(const Duration(seconds: 40)));
    dynamic j;
    try {
      j = jsonDecode(utf8.decode(res.bodyBytes));
    } catch (_) {}
    if (res.statusCode >= 400) {
      var m = 'GitHub error ${res.statusCode}';
      if (j is Map && j['message'] != null) m = '$m: ${j['message']}';
      if (res.statusCode == 401) m = 'GitHub rejected the token (401). Make a new token and save it here.';
      if (res.statusCode == 404) m = '$m (check the repo name, and that the token can reach this repo)';
      throw m;
    }
    return j;
  }

  Future<String> file(String path, String ref) async {
    final j = await call('GET', '/contents/$path?ref=${Uri.encodeQueryComponent(ref)}');
    final c = (j['content'] ?? '').toString().replaceAll('\n', '');
    return utf8.decode(base64Decode(c), allowMalformed: true);
  }

  // The log endpoint answers with a redirect to a signed address: follow it by hand, without the token.
  Future<String> jobLog(int jobId) async {
    final req = http.Request('GET', Uri.parse('https://api.github.com/repos/$repo/actions/jobs/$jobId/logs'));
    req.headers.addAll(_h);
    req.followRedirects = false;
    final res = await http.Response.fromStream(await req.send().timeout(const Duration(seconds: 40)));
    if (res.statusCode >= 300 && res.statusCode < 400) {
      final loc = res.headers['location'];
      if (loc == null || loc.isEmpty) throw 'GitHub sent no log address.';
      final r2 = await http.get(Uri.parse(loc)).timeout(const Duration(seconds: 90));
      if (r2.statusCode >= 400) throw 'Could not download the log (${r2.statusCode}).';
      return utf8.decode(r2.bodyBytes, allowMalformed: true);
    }
    if (res.statusCode >= 400) throw 'Could not read the log (${res.statusCode}). The token needs Actions: read.';
    return utf8.decode(res.bodyBytes, allowMalformed: true);
  }

  Future<Map<String, String>> commit(String branch, Map<String, String> files, String message) async {
    final ref = await call('GET', '/git/ref/heads/$branch');
    final head = ref['object']['sha'].toString();
    final hc = await call('GET', '/git/commits/$head');
    final baseTree = hc['tree']['sha'].toString();
    final tree = <Map<String, dynamic>>[];
    for (final e in files.entries) {
      final b = await call('POST', '/git/blobs', body: {'content': e.value, 'encoding': 'utf-8'});
      tree.add({'path': e.key, 'mode': '100644', 'type': 'blob', 'sha': b['sha']});
    }
    final t = await call('POST', '/git/trees', body: {'base_tree': baseTree, 'tree': tree});
    final c = await call('POST', '/git/commits', body: {
      'message': message,
      'tree': t['sha'],
      'parents': [head]
    });
    await call('PATCH', '/git/refs/heads/$branch', body: {'sha': c['sha']});
    return {'new': c['sha'].toString(), 'oldTree': baseTree};
  }

  Future<void> restore(String branch, String tree) async {
    final ref = await call('GET', '/git/ref/heads/$branch');
    final head = ref['object']['sha'].toString();
    final c = await call('POST', '/git/commits', body: {
      'message': 'doctor: undo the last fix',
      'tree': tree,
      'parents': [head]
    });
    await call('PATCH', '/git/refs/heads/$branch', body: {'sha': c['sha']});
  }
}

class _Known {
  final RegExp rx;
  final String title, fix;
  _Known(this.rx, this.title, this.fix);
}

// Failures seen before, with the fix that does not go out of date.
final List<_Known> _playbook = [
  _Known(RegExp(r'models/[\w.\-]+ is (?:not found|no longer available)|no longer available to new users', caseSensitive: false), 'A Gemini model was retired or is not open to this key',
      'Never hard-code model names. Ask Google for the live model list, try the models one by one, and skip any that answer 404, 403 or 429. A skipped model is a warning, never a failure.'),
  _Known(RegExp(r'exit code 143|Received SIGTERM|\bTerminated\b', caseSensitive: false), 'The step was killed from outside (exit code 143)',
      'GitHub ends a step with 143 when the job is cancelled, runs out of time, or the runner is short of memory. Work in smaller pieces, free memory between pieces, lower the resolution or number of cuts, set timeout-minutes on the job, and make the script save progress so a retry continues where it stopped.'),
  _Known(RegExp(r'exit code 137|\bKilled\b|MemoryError|out of memory|Cannot allocate memory', caseSensitive: false), 'The runner ran out of memory (exit code 137)',
      'Process less at once: smaller chunks, lower resolution, delete big temporary files and lists as soon as they are used.'),
  _Known(RegExp(r'No space left on device', caseSensitive: false), 'The runner ran out of disk space', 'Delete temporary files as you go, render at a lower resolution, and do not keep every intermediate clip.'),
  _Known(RegExp(r"No module named '?([\w.\-]+)'?", caseSensitive: false), 'A Python package is missing: {1}', 'Add the package to requirements.txt (or to the pip install step of the workflow). The import name {1} is not always the pip name, for example yaml = PyYAML, PIL = Pillow, cv2 = opencv-python, bs4 = beautifulsoup4, slugify = python-slugify: use the exact pip name.'),
  _Known(RegExp(r'RESOURCE_EXHAUSTED|quota exceeded|rate limit|HTTP 429', caseSensitive: false), 'A service ran out of quota or is rate limiting',
      'Back off and retry later, switch to the next model or provider, and treat a quota error as a skip, not as a crash.'),
  _Known(RegExp(r'Resource not accessible by integration|HTTP 403|Permission denied', caseSensitive: false), 'A permission is missing', 'Check the workflow permissions: block, the repo secrets, and the token scopes.'),
  _Known(RegExp(r'exceeded the maximum execution time|operation was canceled|The job was canceled', caseSensitive: false), 'The job ran out of time or was cancelled',
      'Raise timeout-minutes (hosted runners allow up to 360), or split the work into smaller jobs.'),
  _Known(RegExp(r'Invalid workflow file|workflow is not valid|yaml syntax', caseSensitive: false), 'The workflow file itself is invalid', 'Fix the YAML (indentation, quoting, a missing key).'),
  _Known(RegExp(r'Unknown encoder|Invalid data found when processing input|No such filter|ffmpeg.*Error', caseSensitive: false), 'ffmpeg rejected something', 'Check the codec, filter name and input file that ffmpeg complained about.'),
];

String docClean(String raw) {
  final ts = RegExp(r'^\d{4}-\d\d-\d\dT[\d:.]+Z ');
  final ansi = RegExp(r'\x1B\[[0-9;]*[A-Za-z]');
  return raw.split('\n').map((l) => l.replaceFirst(ts, '').replaceAll(ansi, '').trimRight()).join('\n');
}

List<String> docHits(String text) {
  final out = <String>[];
  for (final k in _playbook) {
    final m = k.rx.firstMatch(text);
    if (m == null) continue;
    final g = m.groupCount >= 1 ? (m.group(1) ?? '') : '';
    out.add('${k.title.replaceAll('{1}', g)}: ${k.fix.replaceAll('{1}', g)}');
  }
  return out;
}

class DocLog {
  final String excerpt, errLine;
  final List<String> near, earlier;
  DocLog(this.excerpt, this.errLine, this.near, this.earlier);
}

// Splits a raw job log into: the real error line, the excerpt before it, the known failures at the very end of the
// log (the cause) and the ones further up (earlier warnings).
DocLog docAnalyse(String raw) {
  final lines = docClean(raw).split('\n');
  var errIdx = -1;
  for (var i = lines.length - 1; i >= 0; i--) {
    if (lines[i].contains('##[error]')) {
      errIdx = i;
      break;
    }
  }
  final endI = errIdx >= 0 ? errIdx + 1 : lines.length;
  final startI = endI > 70 ? endI - 70 : 0;
  var excerpt = lines.sublist(startI, endI).join('\n');
  if (excerpt.length > 7000) excerpt = excerpt.substring(excerpt.length - 7000);
  final errLine = errIdx >= 0 ? lines[errIdx].replaceFirst('##[error]', '').trim() : '(no error line found, showing the end of the log)';
  final tailStart = endI > 8 ? endI - 8 : 0;
  final near = docHits(lines.sublist(tailStart, endI).join('\n'));
  final rest = [...lines.sublist(0, tailStart), ...lines.sublist(endI)].join('\n');
  final earlier = docHits(rest).where((h) => !near.contains(h)).toList();
  return DocLog(excerpt, errLine, near, earlier);
}

// The anti-hallucination gate: the AI's quoted proof must really be in the log.
bool docEvidenceOk(String log, String evidence) {
  String n(String x) => x.replaceAll(RegExp(r'\s+'), ' ').trim().toLowerCase();
  final e = n(evidence);
  return e.length >= 6 && n(log).contains(e);
}

class _DEdit {
  final String file, old, neu;
  _DEdit(this.file, this.old, this.neu);
}

// Reasoning models can spend the whole token budget thinking and return an EMPTY answer (seen on the phone). Each retry
// doubles the budget and asks for a direct answer.
Future<String> docAsk(String system, String user, int maxTokens, {int attempts = 3, Duration timeout = const Duration(minutes: 6)}) async {
  final g = await Gateway.connect();
  if (g == null) throw 'The built-in gateway is not running.';
  Object? last;
  for (var i = 0; i < attempts; i++) {
    var tokens = maxTokens * (1 << i);
    if (tokens > 16000) tokens = 16000;
    final sys = i == 0 ? system : '$system\nAnswer directly. Do not reason at length before answering.';
    try {
      final r = await http
          .post(Uri.parse('${g.root}/v1/chat/completions'),
              headers: {'Content-Type': 'application/json', 'Authorization': 'Bearer ${g.apiKey}'},
              body: jsonEncode({
                'model': 'auto',
                'temperature': 0.1,
                'max_tokens': tokens,
                'messages': [
                  {'role': 'system', 'content': redact(sys)},
                  {'role': 'user', 'content': redact(user)},
                ]
              }))
          .timeout(timeout);
      if (r.statusCode >= 400) {
        var m = 'Error ${r.statusCode}';
        try {
          m = jsonDecode(utf8.decode(r.bodyBytes))['error']['message'].toString();
        } catch (_) {}
        throw m;
      }
      final j = jsonDecode(utf8.decode(r.bodyBytes));
      final t = (j['choices'][0]['message']['content'] ?? '').toString();
      if (t.trim().isNotEmpty) return t;
      final fin = (j['choices'][0]['finish_reason'] ?? '').toString();
      last = fin == 'length' ? 'The AI used its whole budget thinking and sent an empty answer.' : 'The AI sent an empty answer.';
    } catch (e) {
      last = e;
    }
    await Future.delayed(const Duration(seconds: 4));
  }
  throw last ?? 'The AI did not answer.';
}

bool docOkPath(String p) {
  if (!RegExp(r'^[A-Za-z0-9_./\-]+\.(?:py|ya?ml|txt|json|md|sh|toml|cfg)$').hasMatch(p)) return false;
  final low = p.toLowerCase();
  for (final bad in ['secret', '.env', 'signing', 'key.properties', '.jks', '__pycache__', '..']) {
    if (low.contains(bad)) return false;
  }
  return true;
}

List<int> docBal(String s) => [
      s.split('{').length - s.split('}').length,
      s.split('(').length - s.split(')').length,
      s.split('[').length - s.split(']').length,
    ];

// Lines of a file around the places the traceback mentions, or the start of a big file.
String docView(String path, String src, List<int> refs) {
  final lines = src.split('\n');
  if (refs.isEmpty) {
    if (src.length <= 22000) return '--- $path (whole file) ---\n$src\n';
    return '--- $path lines 1-350 ---\n${lines.take(350).join('\n')}\n';
  }
  final spans = <List<int>>[];
  final sorted = [...refs]..sort();
  for (final r in sorted) {
    final a = r - 70 < 1 ? 1 : r - 70;
    final b = r + 70 > lines.length ? lines.length : r + 70;
    if (spans.isNotEmpty && a <= spans.last[1] + 5) {
      if (b > spans.last[1]) spans.last[1] = b;
    } else {
      spans.add([a, b]);
    }
  }
  final out = StringBuffer();
  for (final s in spans) {
    out.writeln('--- $path lines ${s[0]}-${s[1]} ---\n${lines.sublist(s[0] - 1, s[1]).join('\n')}\n');
  }
  return out.toString();
}

class _DiagResult {
  final String text, logText, workflowPath;
  final int runId, workflowId;
  _DiagResult(this.text, this.logText, this.workflowPath, this.runId, this.workflowId);
}

// Reads the newest failed run and its real log. Returns null when there is no failed run (the reason goes to log).
Future<_DiagResult?> _diagnoseRun(_Gh g, String branch, void Function(String) log) async {
  log('Asking GitHub for the latest runs...');
  final runs = await g.call('GET', '/actions/runs?per_page=30&branch=${Uri.encodeQueryComponent(branch)}');
  final list = ((runs['workflow_runs'] ?? []) as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
  Map<String, dynamic>? run;
  for (final r in list) {
    if (r['conclusion'] == 'failure') {
      run = r;
      break;
    }
  }
  if (run == null) {
    log('GitHub shows no failed run among the last ${list.length} runs on $branch. Nothing to fix.');
    return null;
  }
  final failedRunId = (run['id'] as num).toInt();
  final workflowId = (run['workflow_id'] as num).toInt();
  final workflowPath = (run['path'] ?? '').toString();
  var newer = '';
  for (final r in list) {
    if (r['workflow_id'] == run['workflow_id'] && (r['id'] as num) > (run['id'] as num) && r['conclusion'] == 'success') {
      newer = '#${r['run_number']}';
      break;
    }
  }
  if (newer.isNotEmpty) log('Note: a newer run of this same workflow succeeded ($newer), so this failure may already be fixed.');
  final jobs = await g.call('GET', '/actions/runs/$failedRunId/jobs?per_page=30');
  Map<String, dynamic>? job;
  for (final j in ((jobs['jobs'] ?? []) as List)) {
    final m = Map<String, dynamic>.from(j as Map);
    if (m['conclusion'] == 'failure') {
      job = m;
      break;
    }
  }
  if (job == null) throw 'The run failed but GitHub lists no failed job (it may have been cancelled before starting).';
  var step = '(unknown step)';
  for (final s in ((job['steps'] ?? []) as List)) {
    if (s['conclusion'] == 'failure') {
      step = (s['name'] ?? step).toString();
      break;
    }
  }
  log('Downloading the log of job "${job['name']}"...');
  final raw = await g.jobLog((job['id'] as num).toInt());
  final an = docAnalyse(raw);
  final excerpt = an.excerpt;
  final errLine = an.errLine;
  final near = an.near;
  final earlier = an.earlier;
  final b = StringBuffer();
  b.writeln('Run: ${run['name']} #${run['run_number']} (${run['created_at']})');
  b.writeln('Failed job: ${job['name']}   Failed step: $step');
  b.writeln('Real error line: $errLine');
  if (near.isNotEmpty) b.writeln('\nKnown failure that matches the end of the log:\n- ${near.join('\n- ')}');
  if (earlier.isNotEmpty) b.writeln('\nSeen earlier in the same log (warnings, probably NOT the cause):\n- ${earlier.join('\n- ')}');
  b.writeln('\nLog just before the failure:\n$excerpt');
  return _DiagResult(b.toString(), excerpt, workflowPath, failedRunId, workflowId);
}

class _PlanResult {
  final String cause, evidence;
  final Map<String, String> proposal;
  final List<_DEdit> edits;
  _PlanResult(this.cause, this.evidence, this.proposal, this.edits);
}

// Reads the files, asks the AI for a fix that must quote a real log line, and applies the edits in memory. Null = no usable plan.
Future<_PlanResult?> _planFix(_Gh g, String branch, String workflowPath, String logText, void Function(String) log) async {
    log('Reading the repository files...');
    final tr = await g.call('GET', '/git/trees/${Uri.encodeQueryComponent(branch)}?recursive=1');
    final tree = <String>{
      for (final t in ((tr['tree'] ?? []) as List))
        if (t['type'] == 'blob' && docOkPath((t['path'] ?? '').toString())) (t['path'] ?? '').toString()
    };
    final src = <String, String>{};
    Future<void> fetch(String p) async {
      if (src.containsKey(p) || !tree.contains(p) || src.length >= 8) return;
      try {
        final s = await g.file(p, branch);
        if (s.length <= 400000) src[p] = s;
      } catch (_) {}
    }

    if (workflowPath.isNotEmpty) await fetch(workflowPath);
    for (final m in RegExp(r'([A-Za-z0-9_\-]+\.py)\b').allMatches(logText)) {
      final b = m.group(1)!;
      for (final p in tree.toList()) {
        if (p == b || p.endsWith('/$b')) await fetch(p);
      }
    }
    final wf = src[workflowPath] ?? '';
    for (final m in RegExp(r'python3?\s+(?:-u\s+)?([A-Za-z0-9_./\-]+\.py)').allMatches(wf)) {
      await fetch(m.group(1)!);
    }
    if (src.isEmpty) throw 'Could not find any file to look at. Check the repo and branch.';

    final refs = <String, List<int>>{};
    for (final m in RegExp(r'File "([^"]+\.py)", line (\d+)').allMatches(logText)) {
      refs.putIfAbsent(m.group(1)!.split('/').last, () => <int>[]).add(int.parse(m.group(2)!));
    }
    final hints = docHits(logText);
    final fileList = tree.toList()..sort();

    String reply = '';
    for (var round = 0; round < 2; round++) {
      final ctx = StringBuffer();
      src.forEach((p, s) => ctx.writeln(docView(p, s, refs[p.split('/').last] ?? <int>[])));
      final notesBlock = await Notes.promptBlock();
      final hintText = notesBlock + (hints.isEmpty ? '' : 'Known failure patterns that match (hints, not proof):\n- ${hints.join("\n- ")}\n\n');
      final listText = fileList.take(120).join('\n');
      final user = 'FAILED STEP LOG (real, from GitHub):\n$logText\n\n' + hintText + 'FILES IN THE REPO (you may only change these):\n$listText\n\n' + 'FILES YOU CAN SEE:\n' + ctx.toString();
      log(round == 0 ? 'Asking the AI for a grounded fix...' : 'Asking again with the extra files...');
      reply = await docAsk(RepoDoctorPage.planRules, user.length > 36000 ? user.substring(0, 36000) : user, 6000);
      final need = RegExp(r'^NEED:\s*(.+)$', multiLine: true).firstMatch(reply);
      if (need != null && round == 0) {
        for (final p in need.group(1)!.split(RegExp(r'[,\s]+'))) {
          await fetch(p.trim());
        }
        continue;
      }
      break;
    }

    final unk = RegExp(r'^UNKNOWN:\s*(.+)$', multiLine: true).firstMatch(reply);
    if (unk != null) {
      log('The AI says the log is not enough to know the cause: ${unk.group(1)}. Nothing was changed.');
      return null;
    }
    final cm = RegExp(r'^CAUSE:\s*(.+)$', multiLine: true).firstMatch(reply);
    var ev = (RegExp(r'^EVIDENCE:\s*(.+)$', multiLine: true).firstMatch(reply)?.group(1) ?? '').trim();
    ev = ev.replaceAll(RegExp(r'^[`"\x27]+|[`"\x27]+$'), '').trim();
    if (cm == null || ev.length < 6) {
      log('The AI did not give a cause with a quoted log line, so the plan was thrown away.');
      return null;
    }
    if (!docEvidenceOk(logText, ev)) {
      log('The AI quoted a log line that is NOT in the real log, so the plan was thrown away (this is how invented fixes are stopped). Try again.');
      return null;
    }
    final causeText = cm.group(1)!.trim();

    final text = reply.split('\n').where((l) => !l.trim().startsWith('```')).join('\n');
    final editRx = RegExp(r'^=== EDIT (\S+)[ \t]*\n--- OLD[ \t]*\n([\s\S]*?)\n--- NEW[ \t]*\n([\s\S]*?)\n=== END', multiLine: true);
    final out = <String, String>{};
    final applied = <_DEdit>[];
    final bad = <String>[];
    for (final m in editRx.allMatches(text)) {
      final f = m.group(1)!;
      final old = m.group(2)!;
      final neu = m.group(3)!;
      if (!docOkPath(f) || !src.containsKey(f)) {
        bad.add('not allowed or not read: $f');
        continue;
      }
      final cur = out[f] ?? src[f]!;
      final i = cur.indexOf(old);
      if (old.trim().isEmpty || neu.trim().isEmpty || i < 0 || cur.indexOf(old, i + 1) >= 0) {
        bad.add('the OLD text did not match exactly once in $f');
        continue;
      }
      out[f] = cur.replaceFirst(old, neu);
      applied.add(_DEdit(f, old, neu));
    }
    for (final f in out.keys.toList()) {
      if (f.endsWith('.py') || f.endsWith('.json')) {
        final a = docBal(src[f]!), b = docBal(out[f]!);
        if (a[0] != b[0] || a[1] != b[1] || a[2] != b[2]) {
          bad.add('brackets no longer balance in $f, so that file was left unchanged');
          out.remove(f);
          applied.removeWhere((e) => e.file == f);
        }
      }
    }
    for (final b in bad) {
      log('Skipped: $b');
    }
    if (applied.isEmpty) {
      log('No usable edit came out of it. Nothing was changed.');
      return null;
    }
    return _PlanResult(causeText, ev, out, applied);
}

class RepoDoctorPage extends StatefulWidget {
  const RepoDoctorPage({super.key});
  static const String planRules = _RepoDoctorPageState._rules;
  @override
  State<RepoDoctorPage> createState() => _RepoDoctorPageState();
}

class _RepoDoctorPageState extends State<RepoDoctorPage> {
  final tokenC = TextEditingController();
  final repoC = TextEditingController(text: 'ghostfreak5636-lgtm/AMV-EDITOR');
  final branchC = TextEditingController(text: 'main');
  final logs = <String>[];
  bool busy = false, showKey = false, watching = false;
  String diag = '', cause = '', evidence = '', watchLine = '', logText = '', workflowPath = '', undoTree = '';
  int failedRunId = 0, workflowId = 0, tries = 0;
  List<_DEdit> edits = [];
  Map<String, String> proposal = {};
  Set<String> tree = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    watching = false;
    tokenC.dispose();
    repoC.dispose();
    branchC.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final p = await SharedPreferences.getInstance();
      tokenC.text = p.getString('upg_token') ?? '';
      final r = p.getString('doc_repo') ?? '';
      if (r.isNotEmpty) repoC.text = r;
      branchC.text = p.getString('doc_branch') ?? 'main';
      undoTree = p.getString('doc_undo') ?? '';
      tries = p.getInt('doc_tries') ?? 0;
      await Guard.load();
      if (mounted) setState(() {});
    } catch (_) {}
  }

  Future<void> _savePrefs() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString('upg_token', tokenC.text.trim());
      await p.setString('doc_repo', repoC.text.trim());
      await p.setString('doc_branch', _branch);
    } catch (_) {}
  }

  String get _branch => branchC.text.trim().isEmpty ? 'main' : branchC.text.trim();
  _Gh get _gh => _Gh(tokenC.text.trim(), repoC.text.trim());

  void _log(String s) {
    if (mounted) setState(() => logs.add(s));
  }

  bool _ready() {
    if (tokenC.text.trim().isEmpty || !repoC.text.contains('/')) {
      _log('First fill in the GitHub box: the token and the repo as owner/name.');
      return false;
    }
    return true;
  }

  // ---------------------------------------------------------------- reading the log
  List<String> _hits(String text) => docHits(text);

  Future<void> _diagnose() async {
    if (busy || !_ready()) return;
    setState(() {
      busy = true;
      logs.clear();
      diag = '';
      cause = '';
      evidence = '';
      edits = [];
      proposal = {};
    });
    try {
      await _savePrefs();
      final g = _gh;
      final r = await _diagnoseRun(g, _branch, _log);
      if (r == null) return;
      failedRunId = r.runId;
      workflowId = r.workflowId;
      workflowPath = r.workflowPath;
      logText = r.logText;
      diag = r.text;
      _log('Diagnosis ready. Everything above comes straight from GitHub.');
    } catch (e) {
      _log('Could not diagnose: $e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  // ---------------------------------------------------------------- the AI
  static const String _rules = 'You repair a failing GitHub Actions workflow in someone else\'s repository. You can see ONLY what is pasted below: the real end of the failed log and real source files. You cannot run anything.\n'
      'HARD RULES:\n'
      '1. Your reply starts with two lines. Line 1: CAUSE: <one sentence>. Line 2: EVIDENCE: <one line copied EXACTLY from the log excerpt that proves the cause>.\n'
      '2. If the log does not show the cause, reply only: UNKNOWN: <what log or file you would need>. Do not guess. If you must read another file first, reply only: NEED: path1, path2 (paths from the file list).\n'
      '3. Never invent model names, package names, functions, flags or file names. Use only names that appear in the files shown, or that you are certain exist in the standard library.\n'
      '4. Prefer a fix that cannot go out of date: ask the service for its live list instead of hard-coding a name; make steps resumable; add timeouts and small chunks.\n'
      '5. Keep every change small. Do not remove a feature to hide an error. Never touch secrets, keys or signing.\n'
      'After the two lines, one block per change, in exactly this format:\n'
      '=== EDIT path\n--- OLD\nlines copied EXACTLY from the file shown (2 to 12 lines, must occur once in the file)\n--- NEW\nthe corrected lines (never empty)\n=== END';

  Future<void> _plan() async {
    if (busy || diag.isEmpty || !_ready()) return;
    if (tries >= 3) {
      _log('Three fixes in a row did not make the run pass, so Repo Doctor stops guessing. Copy the diagnosis and send it to an AI by hand, or fix the cause yourself.');
      return;
    }
    setState(() {
      busy = true;
      cause = '';
      evidence = '';
      edits = [];
      proposal = {};
    });
    try {
      final r = await _planFix(_gh, _branch, workflowPath, logText, _log);
      if (r != null) {
        setState(() {
          cause = r.cause;
          evidence = r.evidence;
          proposal = r.proposal;
          edits = r.edits;
        });
        _log('Plan ready: ${r.edits.length} change(s) in ${r.proposal.length} file(s). Review them, then tap Commit and re-run.');
      }
    } catch (e) {
      _log('Could not make a plan: $e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  // ---------------------------------------------------------------- commit, re-run, verify
  Future<void> _commit() async {
    if (busy || proposal.isEmpty || !_ready()) return;
    setState(() => busy = true);
    try {
      final g = _gh;
      var msg = 'doctor: $cause';
      if (msg.length > 70) msg = '${msg.substring(0, 70)}...';
      final r = await g.commit(_branch, proposal, msg);
      undoTree = r['oldTree'] ?? '';
      tries++;
      final p = await SharedPreferences.getInstance();
      await p.setString('doc_undo', undoTree);
      await p.setInt('doc_tries', tries);
      _log('Committed to $_branch.');
      setState(() {
        proposal = {};
        edits = [];
      });
      await _rerun(g);
    } catch (e) {
      _log('Could not commit: $e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _rerun(_Gh g) async {
    if (workflowId == 0) return;
    final started = DateTime.now().toUtc();
    try {
      await g.call('POST', '/actions/workflows/$workflowId/dispatches', body: {'ref': _branch});
    } catch (e) {
      final m = e.toString();
      _log(m.contains('422')
          ? 'This workflow has no manual trigger, so it cannot be started from here. Start it from the Actions tab; its next run is the proof.'
          : 'Could not start a new run: $m');
      return;
    }
    _log('Started a new run. Waiting for GitHub to show it...');
    int? id;
    for (var i = 0; i < 12 && id == null; i++) {
      await Future.delayed(const Duration(seconds: 8));
      try {
        final j = await g.call('GET', '/actions/workflows/$workflowId/runs?event=workflow_dispatch&per_page=5&branch=${Uri.encodeQueryComponent(_branch)}');
        for (final r in ((j['workflow_runs'] ?? []) as List)) {
          final t = DateTime.tryParse((r['created_at'] ?? '').toString());
          if (t != null && t.isAfter(started.subtract(const Duration(minutes: 1))) && (r['id'] as num) > failedRunId) {
            id = (r['id'] as num).toInt();
            break;
          }
        }
      } catch (_) {}
    }
    if (id == null) {
      _log('GitHub did not show the new run yet. Open the Actions tab; tap Check re-run later.');
      return;
    }
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString('doc_watch', '${repoC.text.trim()}|$id');
    } catch (_) {}
    await _watch(g, id);
  }

  Future<void> _watch(_Gh g, int id) async {
    watching = true;
    for (var i = 0; i < 140 && watching && mounted; i++) {
      try {
        final r = await g.call('GET', '/actions/runs/$id');
        final status = (r['status'] ?? '').toString();
        final concl = (r['conclusion'] ?? '').toString();
        if (status == 'completed') {
          watching = false;
          if (concl == 'success') {
            tries = 0;
            try {
              final p = await SharedPreferences.getInstance();
              await p.setInt('doc_tries', 0);
            } catch (_) {}
            Metrics.log('doctor', {'v': 'FIXED'});
            if (mounted) setState(() => watchLine = 'FIXED, confirmed by GitHub: run #${r['run_number']} succeeded.');
          } else {
            Metrics.log('doctor', {'v': 'NOT_FIXED'});
            if (mounted) setState(() => watchLine = 'NOT fixed: run #${r['run_number']} ended with "$concl". Tap Diagnose to read the new error.');
          }
          return;
        }
        if (mounted) setState(() => watchLine = 'Run #${r['run_number']} is $status... (checked ${i + 1} times)');
      } catch (e) {
        if (mounted) setState(() => watchLine = 'Could not check the run just now: $e');
      }
      await Future.delayed(const Duration(seconds: 25));
    }
    watching = false;
  }

  Future<void> _checkLast() async {
    if (busy || watching || !_ready()) return;
    try {
      final p = await SharedPreferences.getInstance();
      final w = (p.getString('doc_watch') ?? '').split('|');
      if (w.length != 2 || w[0] != repoC.text.trim()) {
        _log('No re-run is saved for this repo.');
        return;
      }
      await _watch(_gh, int.parse(w[1]));
    } catch (e) {
      _log('Could not check: $e');
    }
  }

  Future<void> _undo() async {
    if (busy || undoTree.isEmpty || !_ready()) return;
    setState(() => busy = true);
    try {
      await _gh.restore(_branch, undoTree);
      undoTree = '';
      final p = await SharedPreferences.getInstance();
      await p.setString('doc_undo', '');
      _log('Undone: a new commit restored the files as they were before the last fix.');
    } catch (e) {
      _log('Could not undo: $e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  // ---------------------------------------------------------------- screen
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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Repo Doctor')),
      body: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          _card('GitHub', [
            TextField(
              controller: tokenC,
              obscureText: !showKey,
              decoration: InputDecoration(
                labelText: 'Token (same one as Upgrade Vision)',
                suffixIcon: IconButton(icon: Icon(showKey ? Icons.visibility_off : Icons.visibility), onPressed: () => setState(() => showKey = !showKey)),
              ),
            ),
            TextField(controller: repoC, decoration: const InputDecoration(labelText: 'Repo (owner/name)')),
            TextField(controller: branchC, decoration: const InputDecoration(labelText: 'Branch')),
            const SizedBox(height: 10),
            Wrap(spacing: 8, runSpacing: 8, children: [
              FilledButton.icon(onPressed: busy ? null : _diagnose, icon: const Icon(Icons.search), label: const Text('Diagnose latest failure')),
              OutlinedButton(onPressed: (busy || watching) ? null : _checkLast, child: const Text('Check re-run')),
              if (undoTree.isNotEmpty) OutlinedButton(onPressed: busy ? null : _undo, child: const Text('Undo last fix')),
            ]),
            if (busy) const Padding(padding: EdgeInsets.only(top: 10), child: LinearProgressIndicator()),
          ]),
          if (logs.isNotEmpty) _card('Progress', [SelectableText(logs.join('\n'))]),
          if (watchLine.isNotEmpty) _card('Result from GitHub', [SelectableText(watchLine, style: const TextStyle(fontWeight: FontWeight.bold))]),
          if (diag.isNotEmpty)
            _card('What GitHub says (real data)', [
              SelectableText(diag, style: const TextStyle(fontFamily: 'monospace', fontSize: 11.5)),
              const SizedBox(height: 8),
              Wrap(spacing: 8, runSpacing: 8, children: [
                FilledButton.icon(onPressed: busy ? null : _plan, icon: const Icon(Icons.build), label: const Text('Ask AI for a grounded fix')),
                OutlinedButton(
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: diag));
                      _log('Diagnosis copied.');
                    },
                    child: const Text('Copy diagnosis')),
              ]),
            ]),
          if (edits.isNotEmpty)
            _card('Proposed fix', [
              Text('Cause: $cause'),
              const SizedBox(height: 4),
              Text('Proof from the log: $evidence', style: const TextStyle(fontStyle: FontStyle.italic)),
              const SizedBox(height: 8),
              for (final e in edits)
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  title: Text(e.file, style: const TextStyle(fontSize: 13)),
                  children: [SelectableText('OLD:\n${e.old}\n\nNEW:\n${e.neu}', style: const TextStyle(fontFamily: 'monospace', fontSize: 11.5))],
                ),
              const SizedBox(height: 8),
              Wrap(spacing: 8, runSpacing: 8, children: [
                FilledButton.icon(onPressed: busy ? null : _commit, icon: const Icon(Icons.rocket_launch), label: const Text('Commit and re-run')),
                OutlinedButton(
                    onPressed: () => setState(() {
                          edits = [];
                          proposal = {};
                        }),
                    child: const Text('Discard')),
              ]),
            ]),
          _card('Agent honesty report (Playground)', [
            Text(Guard.report()),
            const SizedBox(height: 8),
            OutlinedButton(
                onPressed: () async {
                  await Guard.reset();
                  if (mounted) setState(() {});
                },
                child: const Text('Clear flags')),
          ]),
        ],
      ),
    );
  }
}

// HEADLESS ENGINE
// The same steps as the Repo Doctor screen, but each step is one function that returns plain text, so the CHAT can run
// Repo Doctor by itself through tool calls: repo_diagnose, repo_fix, repo_check. Nothing is committed without the user's
// approval: main.dart passes in `approve`, which shows the cause, the proof and the exact change in a dialog.
class DoctorEngine {
  static final DoctorEngine I = DoctorEngine();
  String repo = '', branch = 'main', diag = '', logText = '', workflowPath = '';
  int failedRunId = 0, workflowId = 0, watchRun = 0;

  String _cut(String s, int n) => s.length > n ? '${s.substring(0, n)}...' : s;

  Future<_Gh> _open(Map<String, dynamic> c) async {
    final p = await SharedPreferences.getInstance();
    final token = (p.getString('upg_token') ?? '').trim();
    if (token.isEmpty) {
      throw 'no GitHub token is saved yet. Ask the user to open Menu > Repo Doctor once, paste a GitHub token and tap Diagnose. After that you can do everything from this chat.';
    }
    var r = (c['repo'] ?? '').toString().trim();
    if (r.isEmpty) r = repo.isNotEmpty ? repo : (p.getString('doc_repo') ?? '').trim();
    if (!r.contains('/')) throw 'tell me which repo, written as owner/name';
    final b = (c['branch'] ?? '').toString().trim();
    branch = b.isNotEmpty ? b : (p.getString('doc_branch') ?? 'main');
    if (branch.isEmpty) branch = 'main';
    if (r != repo) {
      diag = '';
      logText = '';
      workflowPath = '';
      failedRunId = 0;
      workflowId = 0;
      watchRun = 0;
    }
    repo = r;
    await p.setString('doc_repo', r);
    return _Gh(token, r);
  }

  void _take(_DiagResult r) {
    failedRunId = r.runId;
    workflowId = r.workflowId;
    workflowPath = r.workflowPath;
    logText = r.logText;
    diag = r.text;
    watchRun = 0;
  }

  Future<String> _diagnose(Map<String, dynamic> c) async {
    final g = await _open(c);
    final notes = <String>[];
    final r = await _diagnoseRun(g, branch, notes.add);
    if (r == null) {
      diag = '';
      return notes.join('\n');
    }
    _take(r);
    final text = notes.isEmpty ? r.text : '${notes.join('\n')}\n\n${r.text}';
    return _cut(text, 7500);
  }

  Future<String> _fix(Map<String, dynamic> c, Future<bool> Function(String) approve) async {
    final g = await _open(c);
    final p = await SharedPreferences.getInstance();
    var tries = p.getInt('doc_tries') ?? 0;
    if (tries >= 3) {
      return 'stopped: three fixes in a row did not make the run pass, so I will not guess a fourth. Tell the user, and show them the diagnosis.';
    }
    final notes = <String>[];
    if (diag.isEmpty) {
      final d = await _diagnoseRun(g, branch, notes.add);
      if (d == null) return notes.join('\n');
      _take(d);
    }
    final plan = await _planFix(g, branch, workflowPath, logText, notes.add);
    if (plan == null) return 'no fix was made. ${notes.join(' ')}';
    final show = StringBuffer('Repo: $repo ($branch)\nCause: ${_cut(plan.cause, 220)}\nProof from the log: ${_cut(plan.evidence, 200)}\n');
    for (final e in plan.edits.take(4)) {
      show.writeln('\n${e.file}\n- ${_cut(e.old, 160)}\n+ ${_cut(e.neu, 160)}');
    }
    show.write('\nCommit this to GitHub and start a new run?');
    if (!await approve(show.toString())) {
      Metrics.log('doctor', {'v': 'DECLINED'});
      return 'the user declined. Nothing was changed.';
    }
    var msg = 'doctor: ${plan.cause}';
    if (msg.length > 70) msg = '${msg.substring(0, 70)}...';
    final r = await g.commit(branch, plan.proposal, msg);
    tries++;
    await p.setString('doc_undo', r['oldTree'] ?? '');
    await p.setInt('doc_tries', tries);
    diag = '';
    final started = await _start(g);
    return 'Committed to $branch: ${plan.cause}\n$started';
  }

  Future<String> _start(_Gh g) async {
    if (workflowId == 0) return 'Could not start a new run (the workflow is unknown).';
    final started = DateTime.now().toUtc();
    try {
      await g.call('POST', '/actions/workflows/$workflowId/dispatches', body: {'ref': branch});
    } catch (e) {
      final m = e.toString();
      return m.contains('422')
          ? 'This workflow has no manual trigger, so I could not start it. The user must start it from the Actions tab; its result is the proof.'
          : 'Could not start a new run: $m';
    }
    watchRun = 0;
    for (var i = 0; i < 6 && watchRun == 0; i++) {
      await Future.delayed(const Duration(seconds: 6));
      try {
        final j = await g.call('GET', '/actions/workflows/$workflowId/runs?event=workflow_dispatch&per_page=5&branch=${Uri.encodeQueryComponent(branch)}');
        for (final r in ((j['workflow_runs'] ?? []) as List)) {
          final t = DateTime.tryParse((r['created_at'] ?? '').toString());
          if (t != null && t.isAfter(started.subtract(const Duration(minutes: 1))) && (r['id'] as num) > failedRunId) {
            watchRun = (r['id'] as num).toInt();
            break;
          }
        }
      } catch (_) {}
    }
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString('doc_watch', '$repo|$watchRun');
    } catch (_) {}
    return watchRun == 0
        ? 'A new run was started but GitHub does not list it yet. Use repo_check in a minute.'
        : 'A new run (id $watchRun) was started. Long jobs take many minutes: use repo_check later, and only say FIXED when it reports success.';
  }

  Future<String> _check(Map<String, dynamic> c) async {
    final g = await _open(c);
    var id = watchRun;
    if (id == 0) {
      if (workflowId == 0) return 'there is no re-run to check yet. Use repo_diagnose and repo_fix first.';
      final j = await g.call('GET', '/actions/workflows/$workflowId/runs?event=workflow_dispatch&per_page=5&branch=${Uri.encodeQueryComponent(branch)}');
      for (final r in ((j['workflow_runs'] ?? []) as List)) {
        if ((r['id'] as num) > failedRunId) {
          id = (r['id'] as num).toInt();
          break;
        }
      }
      watchRun = id;
    }
    if (id == 0) return 'GitHub shows no new run yet.';
    final r = await g.call('GET', '/actions/runs/$id');
    final status = (r['status'] ?? '').toString();
    final concl = (r['conclusion'] ?? '').toString();
    final number = r['run_number'];
    if (status != 'completed') return 'Run #$number is still $status. Check again later.';
    if (concl == 'success') {
      try {
        final p = await SharedPreferences.getInstance();
        await p.setInt('doc_tries', 0);
      } catch (_) {}
      Metrics.log('doctor', {'v': 'FIXED'});
      return 'FIXED, confirmed by GitHub: run #$number succeeded.';
    }
    Metrics.log('doctor', {'v': 'NOT_FIXED'});
    return 'NOT fixed: run #$number ended with "$concl". Use repo_diagnose to read the new error.';
  }

  // One entry point for the chat. Always returns text, never throws.
  Future<String> run(String action, Map<String, dynamic> c, Future<bool> Function(String) approve) async {
    try {
      if (action == 'repo_diagnose') return await _diagnose(c);
      if (action == 'repo_fix') return await _fix(c, approve);
      if (action == 'repo_check') return await _check(c);
      return 'unknown repo action';
    } catch (e) {
      return 'error: $e';
    }
  }
}
