import 'dart:convert';

import 'sandbox.dart';

// RUNNING CODE ON THE PHONE, AND FIXING IT WHEN IT BREAKS.
// The hidden WebView (web_tools.dart) does the running and answers with one string. This file
// turns that string back into a RunResult, and turns a worker's answer back into files.
// Pure: no Flutter, no plugins, so the logic tests can check every branch.

class RunnerOutput {
  // web_tools.CodeRunner answers either "Output:\n..." or "...\n\nERROR: ..." or "error: ...".
  static RunResult interpret(String output, {required int durationMs, Duration limit = const Duration(seconds: 150)}) {
    final text = output.trim();
    if (text.isEmpty) {
      return RunResult(outcome: RunOutcome.error, errorKind: RunErrorKind.unknown, durationMs: durationMs, message: 'the runner answered with nothing');
    }
    final low = text.toLowerCase();
    if (low.startsWith('error:')) {
      // The runner refused before anything ran (busy, no code, a page that would not load).
      final msg = text.substring(6).trim();
      return RunResult(outcome: RunOutcome.refused, errorKind: RunErrorKind.unknown, durationMs: durationMs, message: msg);
    }
    final timedOut = low.contains('timed out after') || low.contains('timeout');
    final marker = text.lastIndexOf(RegExp(r'ERROR:', caseSensitive: false));
    final hasError = marker >= 0;
    final stdout = hasError ? text.substring(0, marker).trim() : text;
    final stderr = hasError ? text.substring(marker + 6).trim() : '';
    final cleanOut = stdout.startsWith('Output:') ? stdout.substring(7).trim() : stdout;
    if (hasError) {
      return RunResult(
        outcome: timedOut ? RunOutcome.timeout : RunOutcome.error,
        stdout: cleanOut,
        stderr: stderr,
        errorKind: timedOut ? RunErrorKind.timeout : RunGuard.classify(stderr),
        durationMs: durationMs,
        message: stderr,
      );
    }
    return RunResult(outcome: RunOutcome.ok, stdout: cleanOut, durationMs: durationMs);
  }

  // The runner also says when a program printed nothing. That is a fact about the run, not a
  // failure, and it must not be reported as output.
  static bool printedNothing(RunResult r) => r.ok && r.stdout.toLowerCase().startsWith('the program ran but printed nothing');
}

// THE REPAIR ROUND: what to ask, and how to read the answer.
// The worker must return the whole corrected project as JSON, so a half-answer cannot
// silently delete a file the program needs.
class SandboxFix {
  static const int maxFiles = 12;

  static String prompt(RunRequest r, RunResult failed) {
    final files = r.files.entries.map((e) => '=== ${e.key} ===\n${e.value}').join('\n\n');
    final out = failed.stdout.trim();
    final err = failed.stderr.trim().isEmpty ? failed.message.trim() : failed.stderr.trim();
    return 'A program failed. Fix it and return the whole corrected project.\n\n'
        'ENTRY FILE: ${RunGuard.entryFile(r)}\n'
        'LANGUAGE: ${r.lang == RunLang.python ? 'python' : 'javascript'}\n\n'
        'FILES:\n$files\n\n'
        'WHAT IT PRINTED:\n${out.isEmpty ? '(nothing)' : out}\n\n'
        'THE ERROR (${failed.errorKind.name}):\n${err.isEmpty ? '(none)' : err}\n\n'
        'HINT: ${RunGuard.fixHint(failed.errorKind)}\n\n'
        'Answer with JSON only, no prose, in exactly this shape:\n'
        '{"files": {"main.js": "full corrected source", "helper.js": "full corrected source"}, "note": "one sentence on what you changed"}\n'
        'Rules: keep every file the project needs, keep the same file names unless a rename is the fix, '
        'do not add a build step, do not use the network, and keep it short.';
  }

  // Returns null when the answer cannot be trusted as a whole project.
  static RunRequest? parse(String reply, RunRequest base) {
    final raw = _jsonBlock(reply);
    if (raw == null) return null;
    Map<String, dynamic> obj;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      obj = Map<String, dynamic>.from(decoded);
    } catch (_) {
      return null;
    }
    final filesRaw = obj['files'];
    if (filesRaw is! Map) return null;
    final files = <String, String>{};
    filesRaw.forEach((k, v) {
      if (v is! String) return;
      final name = k.toString().trim();
      if (name.isEmpty || v.trim().isEmpty) return;
      files[name] = v;
      if (files.length > maxFiles) return;
    });
    if (files.isEmpty) return null;
    var entry = base.entry;
    if (files[entry] == null) {
      final sameName = files.keys.where((k) => k.split('/').last == entry.split('/').last).toList();
      if (sameName.isEmpty) return null;
      entry = sameName.first;
    }
    final fixed = RunRequest(lang: base.lang, files: files, entry: entry, library: base.library, limits: base.limits);
    if (RunGuard.validate(fixed) != null) return null;
    return fixed;
  }

  static String note(String reply) {
    final raw = _jsonBlock(reply);
    if (raw == null) return '';
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map && decoded['note'] is String) return (decoded['note'] as String).trim();
    } catch (_) {}
    return '';
  }

  // A model may wrap its JSON in prose or a fence. Take the outermost {...} it produced.
  static String? _jsonBlock(String reply) {
    final text = reply.trim();
    if (text.isEmpty) return null;
    final fenced = RegExp(r'```(?:json)?\s*([\s\S]*?)```').firstMatch(text);
    final body = fenced != null ? fenced.group(1)!.trim() : text;
    final start = body.indexOf('{');
    if (start < 0) return null;
    var depth = 0;
    var inString = false;
    var escaped = false;
    for (var i = start; i < body.length; i++) {
      final c = body[i];
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (c == r'\') {
          escaped = true;
        } else if (c == '"') {
          inString = false;
        }
        continue;
      }
      if (c == '"') {
        inString = true;
      } else if (c == '{') {
        depth++;
      } else if (c == '}') {
        depth--;
        if (depth == 0) return body.substring(start, i + 1);
      }
    }
    return null;
  }
}
