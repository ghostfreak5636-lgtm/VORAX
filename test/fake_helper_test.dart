import 'dart:convert';
import 'dart:io';

import 'package:ai_coder/diagnostics.dart';
import 'package:ai_coder/helper_client.dart';
import 'package:ai_coder/laptop_bridge.dart';
import 'package:ai_coder/mission_step.dart';
import 'package:flutter_test/flutter_test.dart';

// THE PHONE WE CANNOT HOLD.
// Tools/fake_helper.py speaks the helper protocol over real HTTP and writes real files, so the
// app's own client is exercised against a server instead of against mocks. When the owner installs
// a new helper and the app says "unknown action type", this test is the one that should have
// caught it first.
class FakeHelper {
  final Process process;
  final int port;
  final String key;
  final String work;

  FakeHelper(this.process, this.port, this.key, this.work);

  static Future<FakeHelper> start({bool legacy = false, bool noProof = false, bool lie = false, int sessionLimit = 0}) async {
    final p = await Process.start('python3', [
      'Tools/fake_helper.py',
      '--port',
      '0',
      if (legacy) '--legacy',
      if (noProof) '--no-proof',
      if (lie) '--lie',
      if (sessionLimit > 0) ...['--session-limit', '$sessionLimit'],
    ]);
    final line = await p.stdout.transform(utf8.decoder).transform(const LineSplitter()).first
        .timeout(const Duration(seconds: 10));
    final j = jsonDecode(line) as Map<String, dynamic>;
    return FakeHelper(p, j['port'] as int, j['key'] as String, j['work'] as String);
  }

  Uri get base => Uri.parse('http://127.0.0.1:$port');

  Future<void> stop() async {
    process.kill();
    await process.exitCode;
  }
}

Future<HelperResult> runAction(HelperClient c, String session, Map<String, dynamic> action) async {
  final id = await c.request(session, action);
  await c.approve(session, id);
  return c.waitForResult(session, id, limit: const Duration(seconds: 10), interval: const Duration(milliseconds: 100));
}

void main() {
  late FakeHelper helper;
  late HelperClient client;

  setUp(() async {
    helper = await FakeHelper.start();
    client = HelperClient(helper.base, helper.key, timeout: const Duration(seconds: 5));
  });

  tearDown(() async {
    client.dispose();
    await helper.stop();
  });

  test('the app can talk to a helper it has never met', () async {
    final caps = await client.capabilitiesOrLegacy();
    expect(caps.ok, isTrue);
    expect(caps.legacy, isFalse);
    expect(caps.has('reveal_written_files'), isTrue, reason: 'the current helper can show the folder');
    expect(await client.ping(), contains('vision-helper'));
  });

  test('a write comes back with proof from the disk', () async {
    final session = (await client.createSession('vision')).id;
    final r = await runAction(client, session, {
      'type': 'write_file',
      'path': 'specs/uploader.md',
      'content': '# uploader\n\nthree shorts a day\n',
    });
    expect(r.status, 'done');
    expect(r.result?['exists'], isTrue);
    expect(r.result?['size'], utf8.encode('# uploader\n\nthree shorts a day\n').length);
    expect((r.result?['sha256'] as String).length, 64);
    expect((r.result?['saved'] as String), contains('uploader.md'));
  });

  test('what the helper wrote is what the app can read back', () async {
    final session = (await client.createSession('vision')).id;
    await runAction(client, session, {'type': 'write_file', 'path': 'a/b.md', 'content': 'hello'});
    final back = await runAction(client, session, {'type': 'read_file', 'path': 'a/b.md'});
    expect(back.result?['content'], 'hello');
    final listing = await runAction(client, session, {'type': 'list_files'});
    expect((listing.result?['files'] as List), contains('a/b.md'));
  });

  test('reveal opens the folder and says which one', () async {
    final session = (await client.createSession('vision')).id;
    final r = await runAction(client, session, {'type': 'reveal'});
    expect(r.status, 'done');
    expect(r.result?['opened'], helper.work);
  });

  test('a denied action is reported as denied, not as done', () async {
    final session = (await client.createSession('vision')).id;
    final id = await client.request(session, {'type': 'write_file', 'path': 'x.md', 'content': 'x'});
    await client.deny(session, id);
    final r = await client.waitForResult(session, id, limit: const Duration(seconds: 10), interval: const Duration(milliseconds: 100));
    expect(r.status, 'denied');
    expect(File('${helper.work}/x.md').existsSync(), isFalse, reason: 'a denied write must not happen');
  });

  test('an older helper is recognised, and reveal fails the way the owner saw', () async {
    final old = await FakeHelper.start(legacy: true);
    final c = HelperClient(old.base, old.key, timeout: const Duration(seconds: 5));
    try {
      final caps = await c.capabilitiesOrLegacy();
      expect(caps.has('reveal_written_files'), isFalse, reason: 'an old helper cannot show the folder');
      final session = (await c.createSession('vision')).id;
      final r = await runAction(c, session, {'type': 'reveal'});
      expect(r.status, 'error');
      expect((r.result?['error'] ?? '').toString(), contains('unknown action type'));
    } finally {
      c.dispose();
      await old.stop();
    }
  });

  test('the wrong key is refused, not guessed at', () async {
    final wrong = HelperClient(helper.base, 'not-the-key-1234', timeout: const Duration(seconds: 5));
    try {
      await expectLater(wrong.capabilitiesOrLegacy(), throwsA(isA<HelperException>()));
    } finally {
      wrong.dispose();
    }
  });

  test('a session id is not empty, so requests are addressed to a real session', () async {
    final s = await client.createSession('vision');
    expect(s.id, isNotEmpty);
  });

  test('diagnostics prove a write and pass on a current helper', () async {
    final checks = await Diagnostics.helperChecks(client);
    final byName = {for (final c in checks) c.name: c};
    expect(byName['helper answers /ping']?.ok, isTrue);
    expect(byName['writes a file and proves it is on disk']?.ok, isTrue,
        reason: byName['writes a file and proves it is on disk']?.detail);
    expect(byName['can open the folder (reveal)']?.ok, isTrue);
    expect(checks.every((c) => c.ok), isTrue, reason: Diagnostics.report(checks));
    expect(Diagnostics.report(checks), contains('passed'));
  });

  test('diagnostics name the old helper instead of passing it', () async {
    final old = await FakeHelper.start(legacy: true);
    final c = HelperClient(old.base, old.key, timeout: const Duration(seconds: 5));
    try {
      final checks = await Diagnostics.helperChecks(c);
      final reveal = checks.firstWhere((x) => x.name.contains('reveal'));
      expect(reveal.kind, CheckKind.note, reason: 'an old helper is a fact, not a fault');
      expect(reveal.detail, contains('older'));
      final report = Diagnostics.report(checks);
      expect(report, contains('NOTE'));
      expect(report, isNot(contains('WHAT IS WRONG')));
      expect(checks.any((c) => c.kind == CheckKind.fail), isFalse);
    } finally {
      c.dispose();
      await old.stop();
    }
  });

  // THE OWNER'S OWN HELPER: features 4, says "saved", never says size or hash. The app must prove
  // the write itself, by reading the file back and comparing it.
  test('a write from an old helper is proven by reading it back', () async {
    final old = await FakeHelper.start(noProof: true);
    try {
      final r = await runComputer(old.base.toString(), old.key, {
        'type': 'write_file',
        'path': 'specs/readback.md',
        'content': '# read back\n',
      }, () async => true);
      expect(r['error'], isNull, reason: '${r['error']}');
      expect(r['verified_by'], 'read-back');
      expect(r['exists'], isTrue);
      expect(r['size'], utf8.encode('# read back\n').length);
      expect((r['sha256'] as String).length, 64);
      expect(MissionStep.writeProven(r, 12), isTrue);
      expect(MissionStep.proofLine('specs/readback.md', r), contains('read back by Vision'));
      expect(File('${old.work}/specs/readback.md').readAsStringSync(), '# read back\n');
    } finally {
      await old.stop();
    }
  });

  test('a helper that says saved and writes nothing is caught by the read back', () async {
    final liar = await FakeHelper.start(lie: true);
    try {
      final r = await runComputer(liar.base.toString(), liar.key, {
        'type': 'write_file',
        'path': 'specs/never.md',
        'content': 'this never lands',
      }, () async => true);
      expect((r['error'] ?? '').toString(), contains('did not match'), reason: '${r}');
      expect(MissionStep.writeProven(r, 18), isFalse);
      expect(File('${liar.work}/specs/never.md').existsSync(), isFalse);
    } finally {
      await liar.stop();
    }
  });

  // The owner's helper exactly: no reveal, no resources, no size or hash.
  test('diagnostics pass an old helper by reading the write back, and say it is old', () async {
    final old = await FakeHelper.start(legacy: true, noProof: true);
    final c = HelperClient(old.base, old.key, timeout: const Duration(seconds: 5));
    try {
      final checks = await Diagnostics.helperChecks(c);
      final write = checks.firstWhere((x) => x.name.contains('writes a file'));
      expect(write.ok, isTrue, reason: write.detail);
      expect(write.detail, contains('reading it back'));
      final revealNote = checks.firstWhere((x) => x.name.contains('reveal'));
      expect(revealNote.kind, CheckKind.note);
      final resources = checks.firstWhere((x) => x.name.contains('resources'));
      expect(resources.kind, CheckKind.note, reason: 'an old helper has no resources report');
      expect(checks.any((c) => c.kind == CheckKind.fail), isFalse,
          reason: 'nothing here is a fault of the phone or the app');
      expect(Diagnostics.report(checks), isNot(contains('WHAT IS WRONG')));
    } finally {
      c.dispose();
      await old.stop();
    }
  });

  // His diagnostics: "can start a session: /sessions answered HTTP 429: session limit reached".
  // The app opened a session for every run and never closed one, so the laptop's eight seats were
  // gone and the next check failed for a reason that had nothing to do with the check.
  test('diagnostics gives its session back, so a full laptop still passes', () async {
    final helper = await FakeHelper.start(sessionLimit: 2);
    addTearDown(helper.stop);
    final client = HelperClient(helper.base, helper.key);
    final first = await Diagnostics.helperChecks(client);
    final second = await Diagnostics.helperChecks(client);
    final third = await Diagnostics.helperChecks(client);
    for (final run in [first, second, third]) {
      final session = run.where((c) => c.name == 'can start a session').first;
      expect(session.ok, isTrue, reason: session.detail);
      final bad = run.where((c) => c.kind == CheckKind.fail).toList();
      expect(bad, isEmpty, reason: bad.map((c) => '${c.name}: ${c.detail}').join('\n'));
    }
    // And the laptop is left as clean as it was found.
    final open = await client.sessions();
    expect(open.length, lessThanOrEqualTo(1), reason: '${open.length} sessions left open');
  });
}
