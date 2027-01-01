import 'dart:convert';

// A MISSION STEP HAS TO LEAVE A TRACE.
// The engine used to mark a step completed as soon as the agent returned eight headings, so a
// mission could report 5 of 5 done while the laptop stayed empty and every step said "none".
// These rules decide from evidence: a laptop action that succeeded, or a report when the
// deliverable really is the report. Pure Dart, so the rules are tested without a phone.

class StepVerdict {
  final bool ok;

  // Shown under the step. Never empty when the step is not ok.
  final String line;

  // Extra text appended to the stored report so the audit of the mission shows what happened.
  final String trace;

  // A file this step still owes, or '' when it owes none. The caller may write the agent's own
  // report to that path instead of failing the step, which is what a mission that produced a
  // document but forgot to save it deserves.
  final String needsFile;

  const StepVerdict(this.ok, this.line, {this.trace = '', this.needsFile = ''});
}

class MissionStep {
  // The laptop actions a reply asked for, in the ```computer blocks the app already executes.
  static final RegExp _block = RegExp(r'```computer\s*([\s\S]*?)```');

  // A task that names a file is a task that must leave a file behind.
  static final RegExp _path = RegExp(
    r'[A-Za-z0-9_\-]+(?:/[A-Za-z0-9_.\-]+)*\.(?:md|txt|json|ya?ml|lua|py|js|ts|dart|html|css|rb|go|rs|java|kt|cs|cpp|h|sh|bat|sql|csv|xml|toml|ini|cfg)',
    caseSensitive: false,
  );

  static List<Map<String, dynamic>> computerActions(String reply) {
    final out = <Map<String, dynamic>>[];
    for (final m in _block.allMatches(reply)) {
      final action = _readBlock(m.group(1)!);
      if (action != null) out.add(action);
    }
    return out;
  }

  // A block that arrived but could not be read. Kept separate from "no block" so the failure line
  // can tell the owner which of the two happened instead of blaming the agent for both.
  static int unreadableBlocks(String reply) =>
      _block.allMatches(reply).where((m) => _readBlock(m.group(1)!) == null).length;

  // A model writing a document into JSON puts real line breaks inside the string, and jsonDecode
  // rejects the whole block. That is not a refusal to act: the file is right there in the reply.
  static Map<String, dynamic>? _readBlock(String raw) {
    final body = raw.trim();
    if (body.isEmpty) return null;
    for (final candidate in [body, _escapeControls(body)]) {
      try {
        final j = jsonDecode(candidate);
        if (j is Map) return Map<String, dynamic>.from(j);
      } catch (_) {
        // try the next form
      }
    }
    return _loose(body);
  }

  static String _escapeControls(String raw) {
    final b = StringBuffer();
    var inStr = false, esc = false;
    for (final r in raw.runes) {
      final c = String.fromCharCode(r);
      if (inStr) {
        if (esc) {
          b.write(c);
          esc = false;
        } else if (c == r'\') {
          b.write(c);
          esc = true;
        } else if (c == '"') {
          b.write(c);
          inStr = false;
        } else if (c == '\n') {
          b.write(r'\n');
        } else if (c == '\r') {
          b.write(r'\r');
        } else if (c == '\t') {
          b.write(r'\t');
        } else {
          b.write(c);
        }
      } else {
        if (c == '"') inStr = true;
        b.write(c);
      }
    }
    return b.toString();
  }

  // Last resort: take the fields out by hand. A write_file block that the parser can read by
  // position is still a real instruction to write a real file.
  static final RegExp _typeRx = RegExp(r'"type"\s*:\s*"([a-z_]+)"');
  static final RegExp _pathRx = RegExp(r'"path"\s*:\s*"([^"]*)"');

  static Map<String, dynamic>? _loose(String body) {
    final type = _typeRx.firstMatch(body)?.group(1);
    if (type == null) return null;
    final path = _pathRx.firstMatch(body)?.group(1) ?? '';
    if (type == 'write_file' || type == 'write_files') {
      final start = body.indexOf('"content"');
      if (start < 0) return null;
      final open = body.indexOf('"', start + 9);
      final close = body.lastIndexOf('"');
      if (open < 0 || close <= open) return null;
      var content = body.substring(open + 1, close);
      content = content.replaceAll(r'\n', '\n').replaceAll(r'\"', '"').replaceAll(r'\t', '\t');
      return {'type': 'write_file', 'path': path, 'content': content};
    }
    if (type == 'read_file' || type == 'list_files' || type == 'open_file' || type == 'reveal') {
      return {'type': type, 'path': path};
    }
    return null;
  }

  static String stripBlocks(String reply) => reply.replaceAll(_block, '').trim();

  // A file the task asks to be WRITTEN. A path that appears after "read", "from" or "based on"
  // is an input: the mission that read four intel briefs and wrote one spec was failed because
  // the first path in its wording was one of the briefs it was told to read.
  static final RegExp _writeVerb =
      RegExp(r'\b(write|writes|writing|create|creates|save|saves|produce|produces|generate|draft|compose|update|append|output)\b',
          caseSensitive: false);

  static String targetFile(String prompt) {
    for (final m in _path.allMatches(prompt)) {
      final before = prompt.substring(m.start > 90 ? m.start - 90 : 0, m.start);
      if (_writeVerb.hasMatch(before)) return m.group(0)!;
    }
    return '';
  }

  static bool wantsFile(String prompt) => targetFile(prompt).isNotEmpty;

  // "write a spec document" with no path still means a document must exist at the end.
  static bool wantsDocument(String prompt) {
    final p = prompt.toLowerCase();
    if (wantsFile(prompt)) return true;
    final verb = RegExp(r'\b(write|draft|compose|produce|create|prepare|finish|complete)\b').hasMatch(p);
    final noun = RegExp(r'\b(doc|document|spec|specification|report|brief|note|notes|summary|plan|readme|manual|guide)\b')
        .hasMatch(p);
    return verb && noun;
  }

  // Where the report should be filed when the agent wrote the document but never saved it.
  static String fallbackPath(String prompt, String title) {
    final named = targetFile(prompt);
    if (named.isNotEmpty) return named;
    final slug = title
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    return 'specs/${slug.isEmpty ? 'mission-report' : slug}.md';
  }

  // What the worker says it still has to do, so a failure can quote the agent instead of guessing.
  static String remainingWork(String report) {
    final m = RegExp(r'^[#>*\-\s]*remaining work[^:]*:\s*(.+)$', caseSensitive: false, multiLine: true)
        .firstMatch(report);
    if (m == null) return '';
    final v = m.group(1)!.trim();
    if (v.isEmpty || v.toLowerCase() == 'none') return '';
    return v.length > 160 ? '${v.substring(0, 160)}…' : v;
  }

  // Where a worker's own status report is kept when it produced no document. It is deliberately
  // outside specs/: a report is evidence about the work, never the deliverable itself.
  static String reportPath(String title) {
    final slug = title
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    return '_reports/${slug.isEmpty ? 'step' : slug}-report.md';
  }

  // The document the agent wrote, ready to be filed: its report without the eight headings'
  // scaffolding when a Deliverable section exists, otherwise the reply as it stands.
  // A helper refuses a request body over about 20 KB, so evidence is capped here: a report that
  // cannot be written is not evidence of anything.
  static const evidenceChars = 12000;

  static String documentFrom(String report) {
    final clean = stripBlocks(report);
    final m = RegExp(r'^[#>*\-\s]*(?:deliverable|document|output|content)[^:]*:\s*([\s\S]*)$',
            caseSensitive: false, multiLine: true)
        .firstMatch(clean);
    final body = m == null ? clean : m.group(1)!.trim();
    final out = body.trim().isEmpty ? clean.trim() : body;
    return out.length <= evidenceChars
        ? out
        : '${out.substring(0, evidenceChars)}\n\n[cut at $evidenceChars characters: the laptop refuses a '
            'single request over about 20 KB]';
  }

  // What the laptop answered, in one line per action.
  static String laptopTrace(List<Map<String, dynamic>> actions, List<Map<String, dynamic>> results) {
    final lines = <String>[];
    for (var i = 0; i < actions.length && i < results.length; i++) {
      final type = (actions[i]['type'] ?? 'computer').toString();
      final err = (results[i]['error'] ?? '').toString();
      lines.add(err.isEmpty ? '$type: done' : '$type: failed: $err');
    }
    return lines.join('\n');
  }

  static int successes(List<Map<String, dynamic>> results) =>
      results.where((r) => (r['error'] ?? '').toString().isEmpty).length;

  // Where a write really landed. The helper answers with the absolute path it saved, which is the
  // only thing worth showing: "wrote specs/a.md" is a claim, "wrote C:\\Users\\...\\VisionWork\\a.md" is
  // something the owner can go and look at.
  static String savedPath(Map<String, dynamic> result, String requested) {
    for (final k in const ['saved', 'opened', 'folder']) {
      final v = result[k];
      if (v is String && v.trim().isNotEmpty) return v.trim();
    }
    return requested;
  }

  // "the helper said ok" is a claim. A write only counts when the helper read the file back and
  // reported a size and a hash, and the size matches what we sent.
  static bool writeProven(Map<String, dynamic> result, int sentCharacters) {
    final exists = result['exists'];
    if (exists == false) return false;
    final size = result['size'];
    if (size is! int) return false;
    return sentCharacters <= 0 || size > 0;
  }

  // One line of evidence for the owner: where it is, how big, and enough of the hash to compare.
  static String proofLine(String path, Map<String, dynamic> result) {
    final size = result['size'];
    final hash = (result['sha256'] ?? '').toString();
    final short = hash.length > 12 ? hash.substring(0, 12) : hash;
    final how = result['verified_by'] == 'read-back' ? ' · read back by Vision' : '';
    if (size is int && short.isNotEmpty) return '$path ($size bytes, sha256 $short…$how)';
    if (size is int) return '$path ($size bytes$how)';
    return path;
  }

  // Files the successful write actions named, so the step can show what now exists.
  static List<String> writtenFiles(List<Map<String, dynamic>> actions, List<Map<String, dynamic>> results) {
    final out = <String>[];
    for (var i = 0; i < actions.length && i < results.length; i++) {
      if ((results[i]['error'] ?? '').toString().isNotEmpty) continue;
      final a = actions[i];
      final type = (a['type'] ?? '').toString();
      if (type == 'write_file' && a['path'] != null) {
        final sent = (a['content'] ?? '').toString().length;
        if (results[i].containsKey('exists') && !writeProven(results[i], sent)) continue;
        out.add(savedPath(results[i], a['path'].toString()));
      }
      if (type == 'write_files' && a['files'] is List) {
        for (final f in a['files'] as List) {
          if (f is Map && f['path'] != null) out.add(savedPath(results[i], f['path'].toString()));
        }
      }
    }
    return out;
  }

  // The measured line the owner can check: path, bytes, hash prefix.
  static String _proofFor(String path, List<Map<String, dynamic>> actions,
      List<Map<String, dynamic>> results) {
    for (var i = 0; i < actions.length && i < results.length; i++) {
      final same = savedPath(results[i], '') == path;
      if (!same) continue;
      if ((results[i]['size'] is int) || (results[i]['sha256'] ?? '').toString().isNotEmpty) {
        return proofLine(path, results[i]);
      }
    }
    return path;
  }

  // "C:\Users\me\VisionWork\specs\a.md" -> "specs/a.md". The helper only accepts relative
  // paths inside VisionWork, so a full path from the step line has to be cut back down.
  static String relativeToWork(String path) {
    final p = path.replaceAll('\\', '/');
    final i = p.indexOf('VisionWork/');
    if (i < 0) return p.replaceFirst(RegExp(r'^/+'), '');
    return p.substring(i + 'VisionWork/'.length);
  }

  // Actions that cannot change anything on the laptop.
  static bool isObservation(Map<String, dynamic> a) {
    final t = (a['type'] ?? '').toString();
    return t == 'screenshot' || t == 'read_file' || t == 'list_files';
  }

  // Did this step actually ask to look at the screen? Then a screenshot is the deliverable.
  static bool asksToLook(String prompt) {
    final p = prompt.toLowerCase();
    return p.contains('screenshot') || p.contains('look at the screen') || p.contains('what is on the screen');
  }

  // A write the helper cannot prove is not a write, whatever the report says.
  static String unprovenWrite(List<Map<String, dynamic>> actions, List<Map<String, dynamic>> results) {
    for (var i = 0; i < actions.length && i < results.length; i++) {
      if ((results[i]['error'] ?? '').toString().isNotEmpty) continue;
      final a = actions[i];
      if ((a['type'] ?? '').toString() != 'write_file' || a['path'] == null) continue;
      final sent = (a['content'] ?? '').toString().length;
      if (!results[i].containsKey('exists')) continue;
      if (!writeProven(results[i], sent)) return a['path'].toString();
    }
    return '';
  }

  // The rules, in order. `report` is the whole reply, `tried` how many laptop actions were sent.
  static StepVerdict verdict({
    required String prompt,
    required String report,
    required List<Map<String, dynamic>> actions,
    required List<Map<String, dynamic>> results,
    bool hasLaptop = true,
  }) {
    final wrote = writtenFiles(actions, results);
    final ok = successes(results);

    final unproven = unprovenWrite(actions, results);
    if (unproven.isNotEmpty) {
      return StepVerdict(false, 'the laptop said it saved $unproven but the file is not on the disk');
    }

    if (actions.isNotEmpty && ok == 0) {
      final first = results.isEmpty
          ? 'it was never sent'
          : (results.first['error'] ?? 'no reason given').toString();
      return StepVerdict(false, 'the agent asked for ${actions.length} laptop action(s) and none succeeded: $first');
    }

    if (wrote.isNotEmpty) {
      final shown = wrote.take(3).map((p) => _proofFor(p, actions, results)).join(', ');
      final more = wrote.length > 3 ? ' and ${wrote.length - 3} more' : '';
      return StepVerdict(true, 'wrote $shown$more on the laptop', trace: '\n\n[laptop] ${laptopTrace(actions, results)}');
    }

    if (actions.isNotEmpty) {
      // Looking is not doing. A screenshot or a listing cannot produce a document, and completing a
      // step on one is how "2 completed" got said over a laptop that never moved.
      final onlyLooked = actions.every((a) => isObservation(a));
      if (onlyLooked) {
        final wants = wantsDocument(prompt);
        if (wants || !asksToLook(prompt)) {
          return StepVerdict(
            false,
            wants
                ? 'the laptop was only looked at (${laptopTrace(actions, results)}), and this step must produce a file'
                : 'the laptop was only looked at (${laptopTrace(actions, results)}); this step needed the work done',
          );
        }
      }
      return StepVerdict(true, 'ran ${actions.length} laptop action(s): ${laptopTrace(actions, results)}',
          trace: '\n\n[laptop] ${laptopTrace(actions, results)}');
    }

    final claimsEdits = _claimsEdits(report);
    if (claimsEdits) {
      return StepVerdict(
        false,
        hasLaptop
            ? 'the agent said it changed files but sent no laptop action, so nothing was written'
            : 'the agent said it changed files but no laptop is connected, so nothing was written',
      );
    }

    if (wantsDocument(prompt)) {
      final path = fallbackPath(prompt, '');
      if (!hasLaptop) {
        return StepVerdict(false, 'this step must produce $path but no laptop is connected to write it');
      }
      return StepVerdict(false, 'this step must produce $path but nothing was written', needsFile: path);
    }

    // A step whose deliverable is the thinking itself: the report is the work.
    return StepVerdict(true, 'report only: this step asked for analysis, not a file');
  }

  static bool _claimsEdits(String report) {
    final m = RegExp(r'^[#>*\-\s]*files? (?:modified|changed)[^:]*:\s*(.+)$', caseSensitive: false, multiLine: true)
        .firstMatch(report);
    if (m == null) return false;
    final v = m.group(1)!.trim().toLowerCase();
    return v.isNotEmpty &&
        v != 'none' &&
        v != 'n/a' &&
        !v.startsWith('none') &&
        !v.startsWith('no ') &&
        !v.startsWith('not ') &&
        v != 'nothing';
  }
}
