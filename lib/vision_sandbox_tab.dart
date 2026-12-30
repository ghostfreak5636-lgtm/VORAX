import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import 'audit.dart';
import 'sandbox.dart';
import 'sandbox_runner.dart';
import 'vision_ui.dart';
import 'web_tools.dart';

// THE SANDBOX: real code, on the phone, with the rules that keep it honest.
// JavaScript and Python both run in the hidden WebView (CodeRunner), so nothing here is a
// pretend execution. A failure can be handed to an agent, which must return the whole
// corrected project; it is re-run, and every attempt stays on screen as evidence.

class SandboxTab extends StatefulWidget {
  const SandboxTab({super.key});
  @override
  State<SandboxTab> createState() => _SandboxTabState();
}

class _SandboxTabState extends State<SandboxTab> with AutomaticKeepAliveClientMixin {
  final nameCtl = TextEditingController(text: 'main.js');
  final codeCtl = TextEditingController(
      text: '// Real JavaScript, run on this phone.\nfunction add(a, b) { return a + b; }\n'
          'console.log("2 + 3 =", add(2, 3));\nconsole.log("PASS add works");\n');
  final extra = <String, String>{};

  RunLang lang = RunLang.js;
  RunRequest? lastRequest;
  RunResult? lastResult;
  String? error;
  bool running = false;
  String note = '';
  final attempts = <FixAttempt>[];

  @override
  bool get wantKeepAlive => true;

  @override
  void dispose() {
    nameCtl.dispose();
    codeCtl.dispose();
    super.dispose();
  }

  RunRequest _request() {
    final files = <String, String>{nameCtl.text.trim(): codeCtl.text};
    extra.forEach((k, v) {
      if (k.trim().isNotEmpty) files[k.trim()] = v;
    });
    return RunRequest(
      lang: lang,
      files: files,
      entry: nameCtl.text.trim(),
      limits: lang == RunLang.python ? RunLimits.python : RunLimits.js,
    );
  }

  Future<RunResult> _execute(RunRequest r) async {
    final started = DateTime.now();
    final harness = r.lang == RunLang.python ? buildPyHarness(r) : buildJsHarness(r);
    final out = await CodeRunner.run(r.lang == RunLang.python ? 'py' : 'js', harness);
    final ms = DateTime.now().difference(started).inMilliseconds;
    final result = RunnerOutput.interpret(out, durationMs: ms, limit: r.limits.timeout);
    final audit = AuditLog();
    await audit.load();
    await audit.record(
      kind: AuditKind.codeRun,
      actor: 'owner',
      action: 'sandbox_run',
      params: {'lang': r.lang.name, 'files': r.files.keys.toList()},
      result: result.ok ? 'ok' : 'error',
      error: result.ok ? '' : result.evidence,
      durationMs: ms,
    );
    return result;
  }

  Future<void> _run() async {
    if (running) return;
    final r = _request();
    final why = RunGuard.validate(r);
    setState(() {
      error = why;
      note = '';
      if (why != null) return;
      running = true;
      attempts.clear();
    });
    if (why != null) return;
    try {
      final result = await _execute(r);
      if (!mounted) return;
      setState(() {
        lastRequest = r;
        lastResult = result;
        attempts.add(FixAttempt(1, result, false));
      });
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    } finally {
      if (mounted) setState(() => running = false);
    }
  }

  Future<void> _fixAndRun() async {
    final r = lastRequest;
    final failed = lastResult;
    if (r == null || failed == null || running || failed.ok) return;
    setState(() {
      running = true;
      error = null;
      note = '';
      attempts.clear();
    });
    var current = r;
    try {
      final out = await FixLoop().run(
        r,
        (req) async {
          current = req;
          final result = await _execute(req);
          if (mounted) {
            setState(() => attempts.add(FixAttempt(attempts.length + 1, result, attempts.isNotEmpty)));
          }
          return result;
        },
        (bad, attempt) async {
          final reply = await _askAgent(SandboxFix.prompt(current, bad));
          if (mounted) setState(() => note = SandboxFix.note(reply));
          return SandboxFix.parse(reply, current);
        },
      );
      if (!mounted) return;
      setState(() {
        lastResult = out.last;
        lastRequest = current;
        if (out.last.ok) {
          // A repaired project replaces the editor, so the owner keeps the working code.
          nameCtl.text = current.entry;
          codeCtl.text = current.files[current.entry] ?? codeCtl.text;
          extra
            ..clear()
            ..addAll({for (final e in current.files.entries) if (e.key != current.entry) e.key: e.value});
        }
      });
    } catch (e) {
      if (mounted) setState(() => error = 'The repair round stopped: $e');
    } finally {
      if (mounted) setState(() => running = false);
    }
  }

  Future<String> _askAgent(String prompt) async {
    final ep = await agentEndpoint();
    if (ep == null) throw 'The background engine is not available.';
    final started = DateTime.now();
    final audit = AuditLog();
    await audit.load();
    try {
      final res = await http
          .post(
            Uri.parse('${ep.base}/agents/jarvis/chat/completions'),
            headers: {'Content-Type': 'application/json', 'Authorization': 'Bearer ${ep.key}'},
            body: jsonEncode({
              'messages': [
                {'role': 'user', 'content': prompt}
              ]
            }),
          )
          .timeout(const Duration(minutes: 4));
      if (res.statusCode != 200) throw 'the agent answered ${res.statusCode}';
      final j = jsonDecode(utf8.decode(res.bodyBytes));
      final text = (j['choices'][0]['message']['content'] ?? '').toString();
      await audit.record(
        kind: AuditKind.agent,
        actor: 'jarvis',
        action: 'sandbox_repair',
        params: {'chars': text.length},
        durationMs: DateTime.now().difference(started).inMilliseconds,
      );
      return text;
    } catch (e) {
      await audit.record(
        kind: AuditKind.agent,
        actor: 'jarvis',
        action: 'sandbox_repair',
        result: 'error',
        error: '$e',
        durationMs: DateTime.now().difference(started).inMilliseconds,
      );
      rethrow;
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final t = Theme.of(context);
    final res = lastResult;
    return ListView(padding: const EdgeInsets.only(bottom: 24), children: [
      visionSection(context, 'Program', note: 'Runs for real on this phone: JavaScript in the WebView, Python in Pyodide (needs internet the first time).', children: [
        SegmentedButton<RunLang>(
          segments: const [ButtonSegment(value: RunLang.js, label: Text('JavaScript')), ButtonSegment(value: RunLang.python, label: Text('Python'))],
          selected: {lang},
          onSelectionChanged: (s) => setState(() {
            lang = s.first;
            if (!nameCtl.text.contains('.')) nameCtl.text = lang == RunLang.python ? 'main.py' : 'main.js';
          }),
        ),
        TextField(controller: nameCtl, decoration: const InputDecoration(labelText: 'Entry file')),
        const SizedBox(height: 8),
        TextField(controller: codeCtl, minLines: 8, maxLines: 20, style: const TextStyle(fontFamily: 'monospace', fontSize: 13), decoration: const InputDecoration(labelText: 'Code', border: OutlineInputBorder())),
        const SizedBox(height: 8),
        Wrap(spacing: 8, children: [
          FilledButton.icon(onPressed: running ? null : _run, icon: const Icon(Icons.play_arrow), label: Text(running ? 'Running…' : 'Run')),
          if (res != null && !res.ok)
            OutlinedButton.icon(onPressed: running ? null : _fixAndRun, icon: const Icon(Icons.build_outlined), label: const Text('Fix with an agent')),
        ]),
        if (error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(error!, style: TextStyle(color: t.colorScheme.error))),
      ]),
      if (res != null)
        visionSection(context, 'Result', trailing: visionChip(context, res.ok ? 'exit 0' : res.outcome.name, icon: res.ok ? Icons.check_circle : Icons.error_outline, color: res.ok ? t.colorScheme.primary : t.colorScheme.error), children: [
          visionLine(context, 'Evidence', res.evidence),
          if (res.stdout.trim().isNotEmpty) _block(context, 'Printed', res.stdout),
          if (!res.ok && res.stderr.trim().isNotEmpty) _block(context, 'Error (${res.errorKind.name})', res.stderr),
          if (!res.ok) visionLine(context, 'Next step', RunGuard.fixHint(res.errorKind)),
          if (TestReport.parse(res.stdout).any) visionLine(context, 'Tests', TestReport.parse(res.stdout).summary),
        ]),
      if (attempts.length > 1)
        visionSection(context, 'Repair trail', note: 'Every attempt, in order. Nothing is hidden when a fix works.', children: [
          for (final a in attempts)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(a.result.ok ? Icons.check_circle : Icons.cancel, size: 18, color: a.result.ok ? t.colorScheme.primary : t.colorScheme.error),
              title: Text('Attempt ${a.attempt}${a.repaired ? ' (after a repair)' : ''}'),
              subtitle: Text(a.result.evidence, maxLines: 3, overflow: TextOverflow.ellipsis),
            ),
          if (note.isNotEmpty) Text('Agent: $note', style: t.textTheme.bodySmall),
        ]),
      visionSection(context, 'More files', note: 'Optional. A module the entry file can import.', children: [
        for (final e in extra.entries.toList())
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(e.key, style: const TextStyle(fontFamily: 'monospace')),
            subtitle: Text('${e.value.length} chars'),
            trailing: IconButton(
              icon: const Icon(Icons.delete_outline),
              onPressed: () => setState(() => extra.remove(e.key)),
            ),
            onTap: () async {
              final ctl = TextEditingController(text: e.value);
              final name = await showVisionPrompt(context, 'File name', e.key);
              if (name == null) return;
              final body = await showVisionTextInput(context, 'Contents of $name', ctl.text);
              if (body == null) return;
              setState(() {
                extra.remove(e.key);
                extra[name] = body;
              });
            },
          ),
        TextButton.icon(
          onPressed: () async {
            final name = await showVisionPrompt(context, 'New file name', lang == RunLang.python ? 'helper.py' : 'helper.js');
            if (name == null || name.trim().isEmpty) return;
            setState(() => extra[name.trim()] = '');
          },
          icon: const Icon(Icons.add),
          label: const Text('Add a file'),
        ),
      ]),
    ]);
  }

  Widget _block(BuildContext context, String title, String body) {
    final t = Theme.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(title, style: t.textTheme.labelMedium),
      Container(
        width: double.infinity,
        margin: const EdgeInsets.only(top: 4),
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(color: t.colorScheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(6)),
        child: SelectableText(body, style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
      ),
    ]);
  }
}
