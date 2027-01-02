// ONE BUTTON THAT ANSWERS "WHAT IS ACTUALLY BROKEN".
// The owner can only send photos of dialogs. This runs the same checks the app depends on and
// prints one report he can copy in a single tap.
import 'helper_client.dart';
import 'helper_sessions.dart';

// A check either passed, failed, or is a note: something this helper cannot do, which is a fact
// about its age rather than a fault to chase. Notes keep the report honest in both directions.
enum CheckKind { pass, fail, note }

class CheckResult {
  final String name;
  final bool ok;
  final String detail;
  final CheckKind kind;
  const CheckResult(this.name, this.ok, this.detail) : kind = ok ? CheckKind.pass : CheckKind.fail;
  const CheckResult.note(this.name, this.detail)
      : ok = true,
        kind = CheckKind.note;

  String get label => switch (kind) {
        CheckKind.pass => 'PASS',
        CheckKind.fail => 'FAIL',
        CheckKind.note => 'NOTE',
      };

  @override
  String toString() => '$label  $name  ${detail.isEmpty ? '' : '— $detail'}';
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
      if (caps.has('reveal_written_files')) {
        out.add(const CheckResult('can open the folder (reveal)', true, 'yes'));
      } else {
        out.add(const CheckResult.note('can open the folder (reveal)',
            'this helper is older than the app, so Vision opens the written file instead of the folder'));
      }
    } on HelperException catch (e) {
      out.add(CheckResult('capabilities', false, e.message));
    }

    // Leased, never kept: a diagnostics run used to leave a session open on the laptop until the
    // helper's eight seats were gone and every later check failed with 429.
    String? session;
    try {
      final freed = await HelperSessions.tidy(client);
      session = (await HelperSessions.acquire(client, 'vision-diagnostics')).id;
      out.add(CheckResult('can start a session', true,
          freed > 0 ? '${session ?? ''} (closed $freed session(s) nothing was using)' : (session ?? '')));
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

    // The owner's complaint: "I press allow and nothing happens". Test that tap, not just the routes.
    if (session != null && session.isNotEmpty) {
      try {
        out.add(await _approval(client, session));
      } on HelperException catch (e) {
        out.add(CheckResult('can approve from the phone', false, e.message));
      }
    }
    try {
      final r = await client.resources();
      out.add(CheckResult('reports the laptop resources', true,
          'work folder: ${r['work_folder'] ?? r['folder'] ?? 'not reported'}'));
    } on HelperException catch (e) {
      out.add(e.message.contains('404')
          ? const CheckResult.note('reports the laptop resources', 'this helper is older than the app and has no resources report')
          : CheckResult('reports the laptop resources', false, e.message));
    }
    if (session != null) await HelperSessions.release(client, session);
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

  // Request a read, approve it from the phone, and wait for the answer. If any leg of that is
  // missing the owner's tap lands nowhere, so this is the check that predicts a stuck mission.
  static Future<CheckResult> _approval(HelperClient client, String session) async {
    final id = await client.request(session, {'type': 'list_files', 'path': '.'});
    try {
      await client.approve(session, id);
    } on HelperException catch (e) {
      return CheckResult('can approve from the phone', false,
          'the helper refused the approval (${e.message}). Approve on the laptop page instead, or replace windows_helper.py');
    }
    final r = await client.waitForResult(session, id,
        limit: const Duration(seconds: 20), interval: const Duration(milliseconds: 300));
    if (r.status == 'done') return const CheckResult('can approve from the phone', true, 'yes');
    return CheckResult('can approve from the phone', false, 'the action was approved but the result was ${r.status}');
  }

  static String _short(Object? hash) {
    final h = (hash ?? '').toString();
    return h.length > 12 ? h.substring(0, 12) : (h.isEmpty ? 'no hash' : h);
  }

  // Plain text, no decoration: it has to survive being pasted into a chat.
  static String report(List<CheckResult> checks, {String helper = '', String engine = ''}) {
    final pass = checks.where((c) => c.kind == CheckKind.pass).length;
    final fail = checks.where((c) => c.kind == CheckKind.fail).length;
    final note = checks.where((c) => c.kind == CheckKind.note).length;
    final b = StringBuffer()
      ..writeln('VISION DIAGNOSTICS')
      ..writeln('helper: ${helper.isEmpty ? 'not given' : helper}')
      ..writeln('engine: ${engine.isEmpty ? 'not checked' : engine}')
      ..writeln('result: $pass passed, $fail failed${note == 0 ? '' : ', $note note(s)'}')
      ..writeln();
    for (final c in checks) {
      b.writeln(c.toString());
    }
    final bad = checks.where((c) => c.kind == CheckKind.fail).toList();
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
