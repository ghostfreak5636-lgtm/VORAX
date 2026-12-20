import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'native_bridge.dart';
import 'safety.dart';
import 'lessons.dart';
import 'learning.dart';
import 'metrics.dart';

// UPGRADE: the owner says what Vision should learn. The AI reads the code from GitHub, writes small edits,
// the owner reviews them, they are committed to the repo, GitHub builds the app (the Auto-fix workflow repairs
// Dart errors by itself) and this page shows when the new APK is ready. Nothing is uninstalled: the new APK
// installs over the old one.

class _Edit {
  final String file, old, neu;
  final bool create;
  _Edit(this.file, this.old, this.neu, this.create);
}

class _Applied {
  final List<_Edit> ok = [];
  final List<String> bad = [];
  final Map<String, String> out = {};
}

class _GH {
  final String token, repo;
  _GH(this.token, this.repo);

  Future<dynamic> call(String method, String path, {Object? body}) async {
    final req = http.Request(method, Uri.parse('https://api.github.com/repos/$repo$path'));
    req.headers.addAll({
      'Authorization': 'Bearer $token',
      'Accept': 'application/vnd.github+json',
      'X-GitHub-Api-Version': '2022-11-28',
      'User-Agent': 'vision-app',
      'Content-Type': 'application/json',
    });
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
    return utf8.decode(base64Decode(c));
  }

  // One commit with all the changed files. Returns the new commit and the tree before it (for Undo).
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
}

class UpgradePage extends StatefulWidget {
  const UpgradePage({super.key});
  @override
  State<UpgradePage> createState() => _UpgradePageState();
}

class _UpgradePageState extends State<UpgradePage> {
  final tokenC = TextEditingController();
  final repoC = TextEditingController();
  final branchC = TextEditingController(text: 'main');
  final askC = TextEditingController();
  final logs = <String>[];
  bool busy = false, watching = false, showKey = false;
  List<_Edit> edits = [];
  Map<String, String> proposal = {};
  String plan = '', buildStatus = '', downloadUrl = '', releaseUrl = '', undoTree = '';
  String review = '', ciLine = '', healthLine = '';
  List<Lesson> lessons = [];

  static const String _rules = 'You are changing the source code of Vision, a Flutter app written in Dart. It is built on GitHub Actions and nobody can compile it while you write, so be careful. '
      'Rules: put double quotes around any string that contains an apostrophe; never put const on a widget that has non-const children; add every import you need; '
      'keep each change small and local; never rename or remove something other code uses; never touch API keys, tokens or signing. '
      'Keep the safety rules: public data only, no fake accounts or reviews, paper trading only, owner approval for spending, contact or irreversible actions, '
      'and never build anything that hacks, spies, impersonates or steals credentials.';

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
    askC.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final p = await SharedPreferences.getInstance();
      tokenC.text = p.getString('upg_token') ?? '';
      repoC.text = p.getString('upg_repo') ?? '';
      branchC.text = p.getString('upg_branch') ?? 'main';
      undoTree = p.getString('upg_undo') ?? '';
      if (mounted) setState(() {});
    } catch (_) {}
  }

  Future<void> _savePrefs() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString('upg_token', tokenC.text.trim());
      await p.setString('upg_repo', repoC.text.trim());
      await p.setString('upg_branch', branchC.text.trim().isEmpty ? 'main' : branchC.text.trim());
    } catch (_) {}
  }

  String get _branch => branchC.text.trim().isEmpty ? 'main' : branchC.text.trim();
  _GH get _gh => _GH(tokenC.text.trim(), repoC.text.trim());

  void _log(String s) {
    if (mounted) setState(() => logs.add(s));
  }

  // ---------------------------------------------------------------- AI
  Future<String> _ask(String system, String user, int maxTokens) async {
    final g = await Gateway.connect();
    if (g == null) throw 'The built-in gateway is not running.';
    final r = await http
        .post(Uri.parse('${g.root}/v1/chat/completions'),
            headers: {'Content-Type': 'application/json', 'Authorization': 'Bearer ${g.apiKey}'},
            body: jsonEncode({
              'model': 'auto',
              'temperature': 0.2,
              'max_tokens': maxTokens,
              'messages': [
                {'role': 'system', 'content': redact(system)},
                {'role': 'user', 'content': redact(user)},
              ]
            }))
        .timeout(const Duration(minutes: 15));
    if (r.statusCode >= 400) {
      var m = 'Error ${r.statusCode}';
      try {
        m = jsonDecode(utf8.decode(r.bodyBytes))['error']['message'].toString();
      } catch (_) {}
      throw m;
    }
    final j = jsonDecode(utf8.decode(r.bodyBytes));
    return (j['choices'][0]['message']['content'] ?? '').toString();
  }

  Future<String> _askR(String system, String user, int maxTokens) async {
    Object? last;
    for (var i = 0; i < 3; i++) {
      try {
        final t = await _ask(system, user, maxTokens);
        if (t.trim().isNotEmpty) return t;
        last = 'The AI sent an empty answer.';
      } catch (e) {
        last = e;
        final m = e.toString().toLowerCase();
        if (m.contains('401') || m.contains('gateway is not running')) break;
      }
      await Future.delayed(Duration(seconds: 3 + i * 5));
    }
    throw last ?? 'The AI did not answer.';
  }

  // A short map of a Dart file: line number and the declaration on it.
  String _outline(String src) {
    final lines = src.split('\n');
    final rx = RegExp(r'^(?:abstract class|class|mixin|enum|extension|typedef)\s|^  (?:static\s+)?(?:Future<[^>]*>|Future|void|bool|int|double|String|Widget|List<[^>]*>|Map<[^>]*>|[A-Z]\w*\??)\s+_?[a-zA-Z]\w*\(|^[A-Za-z][\w<>?, ]*\s+[a-z_]\w*\(');
    final b = StringBuffer();
    var n = 0;
    for (var i = 0; i < lines.length && n < 320; i++) {
      if (rx.hasMatch(lines[i])) {
        final l = lines[i].trim();
        b.writeln('${i + 1}: ${l.length > 90 ? l.substring(0, 90) : l}');
        n++;
      }
    }
    return b.toString();
  }

  String _unfence(String t) => t.split('\n').where((l) => !l.trim().startsWith('```')).join('\n');

  _Applied _apply(String reply, Map<String, String> src, Set<String> existing) {
    final a = _Applied();
    final text = _unfence(reply);
    bool okFile(String f) => pathAllowed(f) && tierOf(f).tier != Tier.locked;
    final editRx = RegExp(r'^=== EDIT (\S+)[ \t]*\n--- OLD[ \t]*\n([\s\S]*?)\n--- NEW[ \t]*\n([\s\S]*?)\n=== END', multiLine: true);
    final createRx = RegExp(r'^=== CREATE (\S+)[ \t]*\n([\s\S]*?)\n=== END', multiLine: true);
    for (final m in createRx.allMatches(text)) {
      final f = m.group(1)!;
      if (!okFile(f) || src.containsKey(f) || existing.contains(f) || a.out.containsKey(f)) {
        a.bad.add('cannot create $f');
        continue;
      }
      a.out[f] = '${m.group(2)!}\n';
      a.ok.add(_Edit(f, '', m.group(2)!, true));
    }
    for (final m in editRx.allMatches(text)) {
      final f = m.group(1)!;
      final old = m.group(2)!;
      final neu = m.group(3)!;
      if (!okFile(f) || !src.containsKey(f)) {
        a.bad.add('not allowed or unknown file: $f');
        continue;
      }
      final cur = a.out[f] ?? src[f]!;
      final i = cur.indexOf(old);
      if (old.trim().isEmpty || i < 0 || cur.indexOf(old, i + 1) >= 0) {
        a.bad.add('the OLD text did not match exactly once in $f');
        continue;
      }
      a.out[f] = cur.replaceFirst(old, neu);
      a.ok.add(_Edit(f, old, neu, false));
    }
    return a;
  }

  List<int> _bal(String s) => [
        s.split('{').length - s.split('}').length,
        s.split('(').length - s.split(')').length,
        s.split('[').length - s.split(']').length,
      ];

  // ---------------------------------------------------------------- plan and write
  Future<void> _plan() async {
    final req = askC.text.trim();
    if (req.isEmpty || busy) return;
    if (tokenC.text.trim().isEmpty || !repoC.text.contains('/')) {
      _log('First fill in the GitHub box: the token and the repo as owner/name.');
      return;
    }
    setState(() {
      busy = true;
      logs.clear();
      edits = [];
      proposal = {};
      plan = '';
    });
    try {
      await _savePrefs();
      final g = _gh;
      _log('Reading the code from GitHub...');
      // The whole repository, not only lib/. Locked files (see safety.dart) are never listed or changed.
      final tr = await g.call('GET', '/git/trees/${Uri.encodeQueryComponent(_branch)}?recursive=1');
      final src = <String, String>{};
      final others = <String, int>{};
      for (final t in ((tr['tree'] ?? []) as List)) {
        if (t['type'] != 'blob') continue;
        final path = (t['path'] ?? '').toString();
        final size = (t['size'] is num) ? (t['size'] as num).toInt() : 0;
        if (tierOf(path).tier == Tier.locked) continue;
        if (RegExp(r'^lib/[A-Za-z0-9_]+\.dart$').hasMatch(path)) {
          src[path] = await g.file(path, _branch);
        } else if (size <= 100000) {
          others[path] = size;
        }
      }
      var handoff = '';
      try {
        handoff = await g.file('VISION-HANDOFF.md', _branch);
      } catch (_) {}
      if (handoff.length > 7000) handoff = handoff.substring(0, 7000);
      lessons = [];
      try {
        lessons = parseLessons(await g.file('lessons.json', _branch));
      } catch (_) {}
      final notesBlock = await Notes.promptBlock();
      final sys = '$_rules\n\nProject notes:\n$handoff\n\n${lessonsBlock(lessons, req)}\n$notesBlock';

      final outline = StringBuffer();
      src.forEach((p, s) {
        outline.writeln('## $p (${s.split('\n').length} lines)');
        outline.write(_outline(s));
      });
      if (others.isNotEmpty) {
        outline.writeln('\n## OTHER FILES you may also read or change (path and size in bytes):');
        for (final e in others.entries.take(160)) {
          outline.writeln('${e.key} ${e.value}');
        }
      }
      _log('Choosing which files to change...');
      final r1 = await _askR(
          sys,
          'The owner wants this change:\n$req\n\nFiles and their outlines (line number: declaration):\n$outline\n'
          'Reply ONLY in this format:\nFILES:\n<one per line: a path like lib/main.dart, or a path with a line range like lib/main.dart 1200-1600 for a big file, or a path from the OTHER FILES list, or NEW path/of/new_file for any normal repo path>\nPLAN:\n<2 to 4 plain sentences>\n'
          'Choose at most 4 files and keep every line range under 450 lines. Include every place that has to change.',
          2500);
      final want = <String, List<int>?>{};
      final newFiles = <String>[];
      final lineRx = RegExp(r'^(NEW\s+)?([A-Za-z0-9_./\-]+)(?:\s+(\d+)\s*-\s*(\d+))?\s*$');
      for (final l in r1.split('\n')) {
        final m = lineRx.firstMatch(l.trim().replaceFirst(RegExp(r'^[-*•]\s*'), ''));
        if (m == null) continue;
        final p = m.group(2)!;
        if (m.group(1) != null) {
          if (pathAllowed(p) && tierOf(p).tier != Tier.locked && !src.containsKey(p) && !others.containsKey(p)) newFiles.add(p);
        } else if (want.length < 4 && (src.containsKey(p) || others.containsKey(p))) {
          if (!src.containsKey(p)) {
            try {
              src[p] = await g.file(p, _branch);
            } catch (_) {
              continue;
            }
          }
          want[p] = m.group(3) == null ? null : [int.parse(m.group(3)!), int.parse(m.group(4)!)];
        }
      }
      final pi = r1.indexOf('PLAN:');
      plan = pi >= 0 ? r1.substring(pi + 5).trim() : '';
      if (want.isEmpty && newFiles.isEmpty) throw 'The AI did not name any file to change. Try describing the change more concretely.';
      _log('Files: ${[...want.keys, ...newFiles.map((e) => 'NEW $e')].join(', ')}');

      final ctx = StringBuffer();
      want.forEach((p, range) {
        final lines = src[p]!.split('\n');
        if (range == null && src[p]!.length <= 40000) {
          ctx.writeln('--- $p (whole file) ---\n${src[p]}\n');
        } else {
          var a = range == null ? 1 : range[0];
          var b = range == null ? 400 : range[1];
          if (a < 1) a = 1;
          if (a > lines.length) a = lines.length;
          if (b > lines.length) b = lines.length;
          if (b < a) b = a;
          if (b - a > 450) b = a + 450;
          ctx.writeln('--- $p lines $a-$b ---\n${lines.sublist(a - 1, b).join('\n')}\n');
        }
      });

      final format = 'Write the change as edits in EXACTLY this format and nothing else:\n'
          '=== EDIT lib/file.dart\n--- OLD\n<2 to 12 lines copied EXACTLY from the code above, unique in the file>\n--- NEW\n<the replacement lines, never empty>\n=== END\n'
          'To add a whole new file use:\n=== CREATE lib/new_file.dart\n<the full file>\n=== END\n'
          'Do not use markdown fences. Never edit locked files: ${lockedSummary()}. If a new screen is needed, create a new file and add one small edit that opens it.';
      var feedback = '';
      _Applied? done;
      final repeats = <String>[];
      for (var attempt = 0; attempt < 2; attempt++) {
        _log(attempt == 0 ? 'Writing the change...' : 'Fixing the edits that did not match...');
        final r2 = await _askR(sys, 'Change wanted:\n$req\n\nPlan:\n$plan\n\nCode:\n$ctx\n$format${feedback.isEmpty ? '' : '\n\nYour last answer had problems: $feedback\nCopy the OLD text exactly this time.'}',
            9000);
        final a = _apply(r2, src, others.keys.toSet());
        final viol = lessonViolations(a.ok.map((e) => e.neu).join('\n'), lessons);
        if (a.bad.isEmpty && a.ok.isNotEmpty && viol.isEmpty) {
          done = a;
          break;
        }
        if (a.ok.isNotEmpty && attempt == 1) {
          done = a;
          repeats.addAll(viol);
          if (a.bad.isNotEmpty) _log('Some edits could not be used: ${a.bad.join('; ')}');
          break;
        }
        feedback = [if (a.bad.isNotEmpty) a.bad.join('; '), if (viol.isNotEmpty) 'your edits repeat mistakes Auto-fix already learned from: ${viol.join('; ')}'].join('; ');
        if (feedback.isEmpty) feedback = 'no edit blocks were found';
      }
      if (done == null) throw 'The AI could not write edits that fit the code. Try again, or describe the change in smaller steps.';
      for (final e in done.out.entries) {
        if (src.containsKey(e.key)) {
          final b0 = _bal(src[e.key]!), b1 = _bal(e.value);
          if (b0[0] != b1[0] || b0[1] != b1[1] || b0[2] != b1[2]) _log('Warning: brackets look unbalanced in ${e.key}. Auto-fix may repair it after the build.');
        }
      }
      final fin = done;
      if (repeats.isNotEmpty) _log('Warning: these edits still repeat a past mistake: ${repeats.join('; ')}');
      _log('Checking build and test status, and asking for a second opinion...');
      healthLine = await Metrics.healthWarning() ?? '';
      ciLine = await _ci(g);
      review = '';
      try {
        review = await _review(req, fin.ok);
      } catch (_) {}
      if (mounted) {
        setState(() {
          edits = fin.ok;
          proposal = fin.out;
        });
      }
      _log('Ready: ${fin.ok.length} edit(s) in ${fin.out.length} file(s). Read them below, then tap Commit and build.');
    } catch (e) {
      _log('Stopped: $e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  // Last result of the build and of the logic tests on this branch.
  Future<String> _ci(_GH g) async {
    try {
      final runs = await g.call('GET', '/actions/runs?per_page=30&branch=${Uri.encodeQueryComponent(_branch)}');
      final seen = <String, String>{};
      for (final r in ((runs['workflow_runs'] ?? []) as List)) {
        final n = (r['name'] ?? '').toString();
        if (!seen.containsKey(n)) seen[n] = (r['conclusion'] ?? r['status'] ?? '').toString();
      }
      var logic = 'no run yet';
      seen.forEach((k, v) {
        if (k.startsWith('Logic tests')) logic = v;
      });
      return 'Last build: ${seen['Build APK'] ?? 'no run yet'}. Logic tests: $logic.';
    } catch (_) {
      return 'Could not read the build status.';
    }
  }

  // A second, skeptical pass over the change. It cannot block anything: it only informs your decision.
  Future<String> _review(String req, List<_Edit> eds) async {
    final b = StringBuffer();
    for (final e in eds.take(8)) {
      b.writeln('FILE ${e.file}${e.create ? ' (new file)' : ''}');
      if (!e.create) b.writeln('OLD:\n${e.old}');
      b.writeln('NEW:\n${e.neu}\n');
    }
    var diff = b.toString();
    if (diff.length > 12000) diff = diff.substring(0, 12000);
    final t = await _askR(
        'You are a strict, skeptical code reviewer who did not write this change. Look for: code that will not compile, something removed that other code uses, a weakened safety or verification check, anything touching secrets or keys, and changes that do not match the request. Do not praise.',
        'Request:\n$req\n\nChange:\n$diff\nReply in exactly this form:\nVERDICT: OK or RISKY\n- up to 3 short bullet points with the concrete reason',
        700);
    return t.trim();
  }

  // ---------------------------------------------------------------- commit, watch the build
  Future<void> _commit() async {
    if (proposal.isEmpty || busy) return;
    if (worstTier(proposal.keys) == Tier.locked) {
      _log('A locked file is in this change, so it was refused.');
      return;
    }
    final why = <String>[];
    if (worstTier(proposal.keys) == Tier.warn) why.add('It changes how the app is built or run (${proposal.keys.where((f) => tierOf(f).tier == Tier.warn).join(', ')}).');
    if (healthLine.isNotEmpty) why.add(healthLine);
    if (review.toUpperCase().contains('VERDICT: RISKY')) why.add('The second opinion called it RISKY.');
    if (why.isNotEmpty) {
      final go = await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
                title: const Text('Are you sure?'),
                content: Text(why.join('\n\n')),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
                  TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Commit anyway')),
                ],
              ));
      if (go != true) return;
    }
    setState(() => busy = true);
    try {
      final ask = askC.text.trim();
      final r = await _gh.commit(_branch, proposal, 'upgrade: ${ask.length > 70 ? ask.substring(0, 70) : ask}');
      undoTree = r['oldTree']!;
      Metrics.log('upgrade', {'v': 'committed', 'files': proposal.length});
      try {
        final p = await SharedPreferences.getInstance();
        await p.setString('upg_undo', undoTree);
      } catch (_) {}
      _log('Committed to $_branch. GitHub is building it now.');
      if (mounted) {
        setState(() {
          edits = [];
          proposal = {};
          downloadUrl = '';
          releaseUrl = '';
          buildStatus = 'Waiting for the build to start...';
        });
      }
      _watch();
    } catch (e) {
      _log('Could not commit: $e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _watch() async {
    if (watching) return;
    watching = true;
    final started = DateTime.now();
    String failedHead = '';
    DateTime? failedAt;
    while (mounted && watching && DateTime.now().difference(started).inMinutes < 50) {
      try {
        final g = _gh;
        final ref = await g.call('GET', '/git/ref/heads/$_branch');
        final head = ref['object']['sha'].toString();
        final runs = await g.call('GET', '/actions/runs?head_sha=$head&per_page=10');
        final list = ((runs['workflow_runs'] ?? []) as List).where((r) => r['name'] == 'Build APK').toList();
        var st = 'Waiting for the build to start...';
        if (list.isNotEmpty) {
          final r = list.first;
          if (r['status'] != 'completed') {
            st = 'Building (build ${r['run_number']})... this takes a few minutes.';
          } else if (r['conclusion'] == 'success') {
            Metrics.log('upgrade', {'v': 'build_ok'});
            final rel = await g.call('GET', '/releases/tags/build-${r['run_number']}');
            final assets = (rel['assets'] ?? []) as List;
            if (mounted) {
              setState(() {
                releaseUrl = (rel['html_url'] ?? '').toString();
                downloadUrl = assets.isNotEmpty ? (assets.first['browser_download_url'] ?? '').toString() : '';
                buildStatus = 'Build ${r['run_number']} is ready. Download it and install it over the old app (do not uninstall).';
              });
            }
            break;
          } else {
            if (failedHead != head) {
              failedHead = head;
              failedAt = DateTime.now();
            }
            st = 'Build ${r['run_number']} failed. If Auto-fix is set up it will try a repair and start a new build; this page follows it.';
            if (failedAt != null && DateTime.now().difference(failedAt).inMinutes >= 8) {
              Metrics.log('upgrade', {'v': 'build_failed'});
              if (mounted) setState(() => buildStatus = 'Build failed and no repair arrived. Open the Actions tab on GitHub and send the Dart errors from the run summary to an AI, or use Undo.');
              break;
            }
          }
        }
        if (mounted) setState(() => buildStatus = st);
      } catch (e) {
        if (mounted) setState(() => buildStatus = 'Could not check the build: $e');
      }
      await Future.delayed(const Duration(seconds: 25));
    }
    watching = false;
    if (mounted) setState(() {});
  }

  Future<void> _undo() async {
    if (undoTree.isEmpty || busy) return;
    final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
              title: const Text('Undo the last upgrade?'),
              content: const Text('This puts the code back to how it was before that upgrade (including any automatic repairs) and builds again.'),
              actions: [
                TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
                TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Undo')),
              ],
            ));
    if (ok != true) return;
    setState(() => busy = true);
    try {
      final g = _gh;
      final ref = await g.call('GET', '/git/ref/heads/$_branch');
      final head = ref['object']['sha'].toString();
      final c = await g.call('POST', '/git/commits', body: {
        'message': 'Undo the last upgrade',
        'tree': undoTree,
        'parents': [head]
      });
      await g.call('PATCH', '/git/refs/heads/$_branch', body: {'sha': c['sha']});
      undoTree = '';
      try {
        final p = await SharedPreferences.getInstance();
        await p.remove('upg_undo');
      } catch (_) {}
      _log('Undone. GitHub is building the old code again.');
      if (mounted) setState(() => buildStatus = 'Waiting for the build to start...');
      watching = false;
      _watch();
    } catch (e) {
      _log('Could not undo: $e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  // ---------------------------------------------------------------- screen
  Widget _reviewCard() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Before you approve', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 6),
          Wrap(spacing: 6, runSpacing: 4, children: [
            for (final f in proposal.keys)
              Chip(
                visualDensity: VisualDensity.compact,
                label: Text('${tierOf(f).tier == Tier.warn ? 'WARN' : 'FREE'}  $f', style: const TextStyle(fontSize: 11)),
                backgroundColor: tierOf(f).tier == Tier.warn ? const Color(0x33FF9800) : const Color(0x3300C853),
              ),
          ]),
          const SizedBox(height: 6),
          if (ciLine.isNotEmpty) Text(ciLine, style: const TextStyle(fontSize: 12.5)),
          Text('Checked against ${lessons.length} lesson(s) Auto-fix learned from real build errors.', style: const TextStyle(fontSize: 12.5)),
          if (healthLine.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text(healthLine, style: const TextStyle(fontSize: 12.5, color: Colors.red, fontWeight: FontWeight.bold))),
          if (review.isNotEmpty) ...[
            const SizedBox(height: 6),
            const Text('Second opinion', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5)),
            SelectableText(review, style: const TextStyle(fontSize: 12.5)),
          ],
          const SizedBox(height: 4),
          const Text('You can undo any update with one tap after it is committed.', style: TextStyle(fontSize: 11.5, color: Colors.grey)),
        ]),
      ),
    );
  }

  Widget _mono(String t, Color c) => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(8),
        margin: const EdgeInsets.only(bottom: 6),
        decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(6)),
        child: SelectableText(t.isEmpty ? '(empty)' : t, style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
      );

  @override
  Widget build(BuildContext context) {
    final needSetup = tokenC.text.trim().isEmpty || repoC.text.trim().isEmpty;
    return Scaffold(
      appBar: AppBar(title: const Text('Upgrade Vision')),
      body: ListView(
        padding: const EdgeInsets.all(14),
        children: [
          const Text('Tell Vision what it should learn or change. It writes the code, you check it, GitHub builds the new app, and you install it over this one. Your chats and keys stay.'),
          const SizedBox(height: 10),
          Card(
            child: ExpansionTile(
              initiallyExpanded: needSetup,
              title: const Text('GitHub connection'),
              subtitle: Text(needSetup ? 'Set this up once' : 'Connected to ${repoC.text.trim()}'),
              childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
              children: [
                const Text(
                    'On GitHub: Settings > Developer settings > Personal access tokens > Fine-grained tokens > Generate. Pick ONLY this repo. Permissions: Contents = Read and write, Actions = Read (Read and write if you use Repo Doctor), Workflows = Read and write only if you want it to change workflow files. Set an expiry date. The token is kept on this phone like your API keys and is never sent to any AI.',
                    style: TextStyle(fontSize: 12)),
                const SizedBox(height: 8),
                TextField(
                  controller: tokenC,
                  obscureText: !showKey,
                  decoration: InputDecoration(
                    labelText: 'GitHub token',
                    border: const OutlineInputBorder(),
                    suffixIcon: IconButton(icon: Icon(showKey ? Icons.visibility_off : Icons.visibility), onPressed: () => setState(() => showKey = !showKey)),
                  ),
                ),
                const SizedBox(height: 8),
                TextField(controller: repoC, decoration: const InputDecoration(labelText: 'Repo (owner/name)', border: OutlineInputBorder())),
                const SizedBox(height: 8),
                TextField(controller: branchC, decoration: const InputDecoration(labelText: 'Branch', border: OutlineInputBorder())),
                const SizedBox(height: 8),
                FilledButton(
                    onPressed: () async {
                      await _savePrefs();
                      if (mounted) setState(() {});
                    },
                    child: const Text('Save')),
              ],
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: askC,
            minLines: 3,
            maxLines: 8,
            decoration: const InputDecoration(labelText: 'What should change?', hintText: 'For example: add a dark mode switch to the chat menu', border: OutlineInputBorder()),
          ),
          const SizedBox(height: 8),
          FilledButton.icon(onPressed: busy ? null : _plan, icon: const Icon(Icons.auto_fix_high), label: Text(busy ? 'Working...' : 'Plan and write the change')),
          const SizedBox(height: 8),
          for (final l in logs) Padding(padding: const EdgeInsets.symmetric(vertical: 2), child: SelectableText(l, style: const TextStyle(fontSize: 13))),
          if (plan.isNotEmpty && edits.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text('Plan: $plan', style: const TextStyle(fontStyle: FontStyle.italic)),
          ],
          if (edits.isNotEmpty) ...[
            const SizedBox(height: 8),
            _reviewCard(),
            for (final e in edits)
              Card(
                child: ExpansionTile(
                  title: Text(e.create ? 'New file ${e.file}' : e.file, style: const TextStyle(fontSize: 14)),
                  subtitle: Text(e.neu.split('\n').first, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
                  childrenPadding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
                  children: [
                    if (!e.create) _mono(e.old, const Color(0x22FF5252)),
                    _mono(e.neu, const Color(0x2252FF7A)),
                  ],
                ),
              ),
            Row(children: [
              Expanded(child: FilledButton.icon(onPressed: busy ? null : _commit, icon: const Icon(Icons.rocket_launch), label: const Text('Commit and build'))),
              const SizedBox(width: 8),
              OutlinedButton(
                  onPressed: busy
                      ? null
                      : () => setState(() {
                            edits = [];
                            proposal = {};
                            logs.add('Discarded.');
                          }),
                  child: const Text('Discard')),
            ]),
          ],
          if (buildStatus.isNotEmpty) ...[
            const SizedBox(height: 14),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    if (watching) const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                    if (watching) const SizedBox(width: 10),
                    const Text('Build', style: TextStyle(fontWeight: FontWeight.bold)),
                  ]),
                  const SizedBox(height: 6),
                  Text(buildStatus),
                  if (downloadUrl.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    SelectableText(downloadUrl, style: const TextStyle(fontSize: 12)),
                    const SizedBox(height: 6),
                    Wrap(spacing: 8, children: [
                      FilledButton.icon(
                          onPressed: () {
                            Clipboard.setData(ClipboardData(text: downloadUrl));
                            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Link copied. Paste it in your browser to download.')));
                          },
                          icon: const Icon(Icons.copy),
                          label: const Text('Copy download link')),
                      if (releaseUrl.isNotEmpty)
                        OutlinedButton(
                            onPressed: () {
                              Clipboard.setData(ClipboardData(text: releaseUrl));
                              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Release page link copied.')));
                            },
                            child: const Text('Copy release page')),
                    ]),
                  ],
                ]),
              ),
            ),
          ],
          if (undoTree.isNotEmpty) ...[
            const SizedBox(height: 10),
            OutlinedButton.icon(onPressed: busy ? null : _undo, icon: const Icon(Icons.undo), label: const Text('Undo the last upgrade')),
          ],
          const SizedBox(height: 30),
        ],
      ),
    );
  }
}
