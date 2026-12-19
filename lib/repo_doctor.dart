import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'grounding.dart';
import 'native_bridge.dart';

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
  _Known(RegExp(r"No module named '?([\w.\-]+)'?", caseSensitive: false), 'A Python package is missing: {1}', 'Add {1} to requirements.txt (or to the pip install step of the workflow).'),
  _Known(RegExp(r'RESOURCE_EXHAUSTED|quota exceeded|rate limit|HTTP 429', caseSensitive: false), 'A service ran out of quota or is rate limiting',
      'Back off and retry later, switch to the next model or provider, and treat a quota error as a skip, not as a crash.'),
  _Known(RegExp(r'Resource not accessible by integration|HTTP 403|Permission denied', caseSensitive: false), 'A permission is missing', 'Check the workflow permissions: block, the repo secrets, and the token scopes.'),
  _Known(RegExp(r'exceeded the maximum execution time|operation was canceled|The job was canceled', caseSensitive: false), 'The job ran out of time or was cancelled',
      'Raise timeout-minutes (hosted runners allow up to 360), or split the work into smaller jobs.'),
  _Known(RegExp(r'Invalid workflow file|workflow is not valid|yaml syntax', caseSensitive: false), 'The workflow file itself is invalid', 'Fix the YAML (indentation, quoting, a missing key).'),
  _Known(RegExp(r'Unknown encoder|Invalid data found when processing input|No such filter|ffmpeg.*Error', caseSensitive: false), 'ffmpeg rejected something', 'Check the codec, filter name and input file that ffmpeg complained about.'),
];

class _DEdit {
  final String file, old, neu;
  _DEdit(this.file, this.old, this.neu);
}

class RepoDoctorPage extends StatefulWidget {
  const RepoDoctorPage({super.key});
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
  String _clean(String raw) {
    final ts = RegExp(r'^\d{4}-\d\d-\d\dT[\d:.]+Z ');
    final ansi = RegExp(r'\x1B\[[0-9;]*[A-Za-z]');
    return raw.split('\n').map((l) => l.replaceFirst(ts, '').replaceAll(ansi, '').trimRight()).join('\n');
  }

  List<String> _hits(String text) {
    final out = <String>[];
    for (final k in _playbook) {
      final m = k.rx.firstMatch(text);
      if (m == null) continue;
      final g = m.groupCount >= 1 ? (m.group(1) ?? '') : '';
      out.add('${k.title.replaceAll('{1}', g)}: ${k.fix.replaceAll('{1}', g)}');
    }
    return out;
  }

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
      _log('Asking GitHub for the latest runs...');
      final runs = await g.call('GET', '/actions/runs?per_page=30&branch=${Uri.encodeQueryComponent(_branch)}');
      final list = ((runs['workflow_runs'] ?? []) as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
      Map<String, dynamic>? run;
      for (final r in list) {
        if (r['conclusion'] == 'failure') {
          run = r;
          break;
        }
      }
      if (run == null) {
        _log('GitHub shows no failed run among the last ${list.length} runs on $_branch. Nothing to fix.');
        return;
      }
      failedRunId = (run['id'] as num).toInt();
      workflowId = (run['workflow_id'] as num).toInt();
      workflowPath = (run['path'] ?? '').toString();
      var newer = '';
      for (final r in list) {
        if (r['workflow_id'] == run['workflow_id'] && (r['id'] as num) > (run['id'] as num) && r['conclusion'] == 'success') {
          newer = '#${r['run_number']}';
          break;
        }
      }
      if (newer.isNotEmpty) _log('Note: a newer run of this same workflow succeeded ($newer), so this failure may already be fixed.');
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
      _log('Downloading the log of job "${job['name']}"...');
      final raw = await g.jobLog((job['id'] as num).toInt());
      final lines = _clean(raw).split('\n');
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
      logText = excerpt;
      final errLine = errIdx >= 0 ? lines[errIdx].replaceFirst('##[error]', '').trim() : '(no error line found, showing the end of the log)';
      // Only the last lines count as the cause; matches further up the log are warnings from earlier steps.
      final tailStart = endI > 8 ? endI - 8 : 0;
      final near = _hits(lines.sublist(tailStart, endI).join('\n'));
      final rest = [...lines.sublist(0, tailStart), ...lines.sublist(endI)].join('\n');
      final earlier = _hits(rest).where((h) => !near.contains(h)).toList();
      final b = StringBuffer();
      b.writeln('Run: ${run['name']} #${run['run_number']} (${run['created_at']})');
      b.writeln('Failed job: ${job['name']}   Failed step: $step');
      b.writeln('Real error line: $errLine');
      if (near.isNotEmpty) b.writeln('\nKnown failure that matches the end of the log:\n- ${near.join('\n- ')}');
      if (earlier.isNotEmpty) b.writeln('\nSeen earlier in the same log (warnings, probably NOT the cause):\n- ${earlier.join('\n- ')}');
      b.writeln('\nLog just before the failure:\n$excerpt');
      diag = b.toString();
      _log('Diagnosis ready. Everything above comes straight from GitHub.');
    } catch (e) {
      _log('Could not diagnose: $e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  // ---------------------------------------------------------------- the AI
  Future<String> _ask(String system, String user, int maxTokens) async {
    final g = await Gateway.connect();
    if (g == null) throw 'The built-in gateway is not running.';
    Object? last;
    for (var i = 0; i < 2; i++) {
      try {
        final r = await http
            .post(Uri.parse('${g.root}/v1/chat/completions'),
                headers: {'Content-Type': 'application/json', 'Authorization': 'Bearer ${g.apiKey}'},
                body: jsonEncode({
                  'model': 'auto',
                  'temperature': 0.1,
                  'max_tokens': maxTokens,
                  'messages': [
                    {'role': 'system', 'content': system},
                    {'role': 'user', 'content': user},
                  ]
                }))
            .timeout(const Duration(minutes: 6));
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
        last = 'The AI sent an empty answer.';
      } catch (e) {
        last = e;
      }
      await Future.delayed(const Duration(seconds: 4));
    }
    throw last ?? 'The AI did not answer.';
  }

  bool _okPath(String p) {
    if (!RegExp(r'^[A-Za-z0-9_./\-]+\.(?:py|ya?ml|txt|json|md|sh|toml|cfg)$').hasMatch(p)) return false;
    final low = p.toLowerCase();
    for (final bad in ['secret', '.env', 'signing', 'key.properties', '.jks', '__pycache__', '..']) {
      if (low.contains(bad)) return false;
    }
    return true;
  }

  List<int> _bal(String s) => [
        s.split('{').length - s.split('}').length,
        s.split('(').length - s.split(')').length,
        s.split('[').length - s.split(']').length,
      ];

  String _norm(String s) => s.replaceAll(RegExp(r'\s+'), ' ').trim().toLowerCase();

  // Lines of a file around the places the traceback mentions, or the start of a big file.
  String _view(String path, String src, List<int> refs) {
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
      final g = _gh;
      _log('Reading the repository files...');
      final tr = await g.call('GET', '/git/trees/${Uri.encodeQueryComponent(_branch)}?recursive=1');
      tree = {
        for (final t in ((tr['tree'] ?? []) as List))
          if (t['type'] == 'blob' && _okPath((t['path'] ?? '').toString())) (t['path'] ?? '').toString()
      };
      final src = <String, String>{};
      Future<void> fetch(String p) async {
        if (src.containsKey(p) || !tree.contains(p) || src.length >= 8) return;
        try {
          final s = await g.file(p, _branch);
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
      final hints = _hits(logText);
      final fileList = tree.toList()..sort();

      String reply = '';
      for (var round = 0; round < 2; round++) {
        final ctx = StringBuffer();
        src.forEach((p, s) => ctx.writeln(_view(p, s, refs[p.split('/').last] ?? <int>[])));
        final hintText = hints.isEmpty ? '' : 'Known failure patterns that match (hints, not proof):\n- ${hints.join("\n- ")}\n\n';
        final listText = fileList.take(120).join('\n');
        final user = 'FAILED STEP LOG (real, from GitHub):\n$logText\n\n' + hintText + 'FILES IN THE REPO (you may only change these):\n$listText\n\n' + 'FILES YOU CAN SEE:\n' + ctx.toString();
        _log(round == 0 ? 'Asking the AI for a grounded fix...' : 'Asking again with the extra files...');
        reply = await _ask(_rules, user.length > 36000 ? user.substring(0, 36000) : user, 6000);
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
        _log('The AI says the log is not enough to know the cause: ${unk.group(1)}. Nothing was changed.');
        return;
      }
      final cm = RegExp(r'^CAUSE:\s*(.+)$', multiLine: true).firstMatch(reply);
      var ev = (RegExp(r'^EVIDENCE:\s*(.+)$', multiLine: true).firstMatch(reply)?.group(1) ?? '').trim();
      ev = ev.replaceAll(RegExp(r'^[`"\x27]+|[`"\x27]+$'), '').trim();
      if (cm == null || ev.length < 6) {
        _log('The AI did not give a cause with a quoted log line, so the plan was thrown away.');
        return;
      }
      if (!_norm(logText).contains(_norm(ev))) {
        _log('The AI quoted a log line that is NOT in the real log, so the plan was thrown away (this is how invented fixes are stopped). Try again.');
        return;
      }
      cause = cm.group(1)!.trim();
      evidence = ev;

      final text = reply.split('\n').where((l) => !l.trim().startsWith('```')).join('\n');
      final editRx = RegExp(r'^=== EDIT (\S+)[ \t]*\n--- OLD[ \t]*\n([\s\S]*?)\n--- NEW[ \t]*\n([\s\S]*?)\n=== END', multiLine: true);
      final out = <String, String>{};
      final applied = <_DEdit>[];
      final bad = <String>[];
      for (final m in editRx.allMatches(text)) {
        final f = m.group(1)!;
        final old = m.group(2)!;
        final neu = m.group(3)!;
        if (!_okPath(f) || !src.containsKey(f)) {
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
          final a = _bal(src[f]!), b = _bal(out[f]!);
          if (a[0] != b[0] || a[1] != b[1] || a[2] != b[2]) {
            bad.add('brackets no longer balance in $f, so that file was left unchanged');
            out.remove(f);
            applied.removeWhere((e) => e.file == f);
          }
        }
      }
      for (final b in bad) {
        _log('Skipped: $b');
      }
      if (applied.isEmpty) {
        _log('No usable edit came out of it. Nothing was changed.');
        return;
      }
      setState(() {
        proposal = out;
        edits = applied;
      });
      _log('Plan ready: ${applied.length} change(s) in ${out.length} file(s). Review them, then tap Commit and re-run.');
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
            if (mounted) setState(() => watchLine = 'FIXED, confirmed by GitHub: run #${r['run_number']} succeeded.');
          } else {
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
