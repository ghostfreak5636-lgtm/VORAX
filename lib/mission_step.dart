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

  const StepVerdict(this.ok, this.line, {this.trace = ''});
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
      final raw = m.group(1)!.trim();
      if (raw.isEmpty) continue;
      try {
        final j = jsonDecode(raw);
        if (j is Map) out.add(Map<String, dynamic>.from(j));
      } catch (_) {
        // A broken block is not an action. The verdict below will say nothing was done.
      }
    }
    return out;
  }

  static String stripBlocks(String reply) => reply.replaceAll(_block, '').trim();

  // The first file the task asks for, or '' when the task is thinking rather than writing.
  static String targetFile(String prompt) {
    final m = _path.firstMatch(prompt);
    return m == null ? '' : m.group(0)!;
  }

  static bool wantsFile(String prompt) => targetFile(prompt).isNotEmpty;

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

  // Files the successful write actions named, so the step can show what now exists.
  static List<String> writtenFiles(List<Map<String, dynamic>> actions, List<Map<String, dynamic>> results) {
    final out = <String>[];
    for (var i = 0; i < actions.length && i < results.length; i++) {
      if ((results[i]['error'] ?? '').toString().isNotEmpty) continue;
      final a = actions[i];
      final type = (a['type'] ?? '').toString();
      if (type == 'write_file' && a['path'] != null) out.add(a['path'].toString());
      if (type == 'write_files' && a['files'] is List) {
        for (final f in a['files'] as List) {
          if (f is Map && f['path'] != null) out.add(f['path'].toString());
        }
      }
    }
    return out;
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

    if (actions.isNotEmpty && ok == 0) {
      final first = results.isEmpty
          ? 'it was never sent'
          : (results.first['error'] ?? 'no reason given').toString();
      return StepVerdict(false, 'the agent asked for ${actions.length} laptop action(s) and none succeeded: $first');
    }

    if (wrote.isNotEmpty) {
      final shown = wrote.take(3).join(', ');
      final more = wrote.length > 3 ? ' and ${wrote.length - 3} more' : '';
      return StepVerdict(true, 'wrote $shown$more on the laptop', trace: '\n\n[laptop] ${laptopTrace(actions, results)}');
    }

    if (actions.isNotEmpty) {
      // Actions ran but nothing was written (a screenshot, a listing): real work, no file.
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

    if (wantsFile(prompt)) {
      return StepVerdict(
        false,
        hasLaptop
            ? 'this step asks for ${targetFile(prompt)} but no file was written'
            : 'this step asks for ${targetFile(prompt)} but no laptop is connected to write it',
      );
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
