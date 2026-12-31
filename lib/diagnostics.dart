// ONE BUTTON THAT ANSWERS "WHAT IS ACTUALLY BROKEN".
// The owner can only send photos of dialogs. This runs the same checks the app depends on and
// prints one report he can copy in a single tap.
import 'helper_client.dart';

class CheckResult {
  final String name;
  final bool ok;
  final String detail;
  const CheckResult(this.name, this.ok, this.detail);

  @override
  String toString() => '${ok ? 'PASS' : 'FAIL'}  $name  ${detail.isEmpty ? '' : '— $detail'}';
}

class Diagnostics {
  // A real write, read back with the helper's own size and hash: the check that would have caught
  // "completed 2" over a laptop that never moved.
  static Future<List<CheckResult>> helperChecks(HelperClient client) async {
    final out = <CheckResult>[];
    try {
      final pong = await client.ping();
      out.add(CheckResult('helper answers /ping', true, pong));
    } on HelperException catch (e) {
      out.add(CheckResult('helper answers /ping', false, e.message));
      return out;
    }

    HelperCapabilities? caps;
    try {
      caps = await client.capabilitiesOrLegacy();
      out.add(CheckResult('capabilities', true, 'protocol ${caps.protocol}, features: ${caps.features.length}'));
      out.add(CheckResult(
        'can open the folder (reveal)',
        caps.has('reveal_written_files'),
        caps.has('reveal_written_files')
            ? 'yes'
            : 'no — this helper is older than the app; re-download it from the Laptop tab',
      ));
    } on HelperException catch (e) {
      out.add(CheckResult('capabilities', false, e.message));
    }

    String? session;
    try {
      session = (await client.createSession('vision-diagnostics')).id;
      out.add(CheckResult('can start a session', true, session));
    } on HelperException catch (e) {
      out.add(CheckResult('can start a session', false, e.message));
    }

    if (session != null && session.isNotEmpty) {
      const body = 'vision diagnostics\n';
      try {
        final id = await client.request(session, {
          'type': 'write_file',
          'path': 'diagnostics/probe.md',
          'content': body,
        });
        await client.approve(session, id);
        final r = await client.waitForResult(session, id,
            limit: const Duration(seconds: 20), interval: const Duration(milliseconds: 300));
        final res = r.result ?? const {};
        final size = res['size'];
        final exists = res['exists'] == true;
        var proved = r.status == 'done' && exists && size is int && size > 0;
        var detail = r.status != 'done'
            ? 'status ${r.status}: ${res['error'] ?? 'no reason given'}'
            : '${res['saved'] ?? '?'} ($size bytes, sha256 ${_short(res['sha256'])})';
        if (r.status == 'done' && !proved) {
          // The helper did not prove it. Vision can: read the file back and compare.
          final back = await _readBack(client, session, 'diagnostics/probe.md', body);
          proved = back == true;
          detail = back == true
              ? '${res['saved'] ?? '?'} — proved by Vision reading it back (this helper is older and '
                  'reports no size or hash)'
              : 'the helper said it saved the file, but reading it back did not match what was sent';
        }
        out.add(CheckResult('writes a file and proves it is on disk', proved, detail));
      } on HelperException catch (e) {
        out.add(CheckResult('writes a file and proves it is on disk', false, e.message));
      }
    }

    try {
      final r = await client.resources();
      out.add(CheckResult('reports the laptop resources', true,
          'work folder: ${r['work_folder'] ?? r['folder'] ?? 'not reported'}'));
    } on HelperException catch (e) {
      out.add(CheckResult('reports the laptop resources', false,
          e.message.contains('404') ? 'this helper is older than the app and has no resources report' : e.message));
    }
    return out;
  }

  // The same proof the app uses before it trusts a write: read it back and compare.
  static Future<bool?> _readBack(HelperClient client, String session, String path, String body) async {
    try {
      final id = await client.request(session, {'type': 'read_file', 'path': path});
      await client.approve(session, id);
      final r = await client.waitForResult(session, id,
          limit: const Duration(seconds: 20), interval: const Duration(milliseconds: 300));
      final got = r.result?['content'];
      return got is String && got == body;
    } on HelperException {
      return false;
    }
  }

  static String _short(Object? hash) {
    final h = (hash ?? '').toString();
    return h.length > 12 ? h.substring(0, 12) : (h.isEmpty ? 'no hash' : h);
  }

  // Plain text, no decoration: it has to survive being pasted into a chat.
  static String report(List<CheckResult> checks, {String helper = '', String engine = ''}) {
    final ok = checks.where((c) => c.ok).length;
    final b = StringBuffer()
      ..writeln('VISION DIAGNOSTICS')
      ..writeln('helper: ${helper.isEmpty ? 'not given' : helper}')
      ..writeln('engine: ${engine.isEmpty ? 'not checked' : engine}')
      ..writeln('result: $ok of ${checks.length} passed')
      ..writeln();
    for (final c in checks) {
      b.writeln(c.toString());
    }
    final bad = checks.where((c) => !c.ok).toList();
    if (bad.isNotEmpty) {
      b
        ..writeln()
        ..writeln('WHAT IS WRONG');
      for (final c in bad) {
        b.writeln('- ${c.name}: ${c.detail}');
      }
    }
    return b.toString();
  }
}
