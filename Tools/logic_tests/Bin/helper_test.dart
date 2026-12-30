import 'dart:convert';
import 'dart:io';

import 'harness.dart';
import '../lib/helper_client.dart';

// The real Windows helper runs here as a subprocess, on loopback, from a throwaway copy of the
// tracked source. The Dart client talks to it over real HTTP, so capability discovery, sessions,
// approval, results, expiry and refusal are all exercised end to end.
Future<void> run(Harness h) async {
  // An older helper has no /capabilities. The app must still connect and say what is missing,
  // because the laptop file is not something the owner can see from the phone.
  h.group('Windows helper client: a helper older than the app');
  final legacy = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  legacy.listen((req) async {
    final res = req.response;
    if (req.uri.path == '/ping') {
      res.statusCode = 200;
      res.write(jsonEncode({'ok': true, 'name': 'vision-helper', 'protocol': 1}));
    } else {
      res.statusCode = 404;
      res.write(jsonEncode({'error': 'not found'}));
    }
    await res.close();
  });
  final oldClient = HelperClient(Uri.parse('http://127.0.0.1:${legacy.port}'), 'k' * 24);
  try {
    final caps = await oldClient.capabilitiesOrLegacy();
    h.t('an older helper still connects', caps.ok, caps.summary);
    h.t('it is treated as protocol 1', caps.protocol == 1, '${caps.protocol}');
    h.t('the app knows sessions are unavailable', !caps.supportsSessions);
    h.t('the app marks the helper as old', caps.legacy);
    h.t('its own limitation notes are not mistaken for age', caps.limitations.isEmpty, caps.limitations.join(' '));
  } on HelperException catch (e) {
    h.t('an older helper still connects', false, e.toString());
  }
  oldClient.dispose();
  await legacy.close(force: true);

  final stranger = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  stranger.listen((req) async {
    req.response
      ..statusCode = 404
      ..write(jsonEncode({'error': 'not found'}));
    await req.response.close();
  });
  final notHelper = HelperClient(Uri.parse('http://127.0.0.1:${stranger.port}'), 'k' * 24);
  var said = '';
  try {
    await notHelper.capabilitiesOrLegacy();
  } on HelperException catch (e) {
    said = e.toString();
  }
  h.t('a server that is not the helper is refused', said.isNotEmpty, said);
  h.t('the refusal names the path and the status', said.contains('/capabilities') && said.contains('HTTP 404'), said);
  h.t('the refusal says /ping did not answer either', said.contains('/ping did not answer'), said);
  h.t('the refusal never echoes the key', !said.contains('kkkk'));
  notHelper.dispose();
  await stranger.close(force: true);

  // The owner typed https:// in front of a plain HTTP helper and got an OpenSSL handshake error
  // nobody could act on. The phone must correct that itself, on the owner's own network only.
  h.group('Windows helper client: https typed in front of a plain http helper');
  final plain = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  plain.listen((req) async {
    final res = req.response;
    if (req.uri.path == '/capabilities') {
      res.statusCode = 200;
      res.write(jsonEncode({
        'ok': true,
        'protocol_version': 2,
        'features': ['session_scoped_requests', 'owner_approval'],
        'limitations': <String>[],
        'platform': 'win32',
      }));
    } else {
      res.statusCode = 404;
      res.write(jsonEncode({'error': 'not found'}));
    }
    await res.close();
  });
  final httpsClient = HelperClient(Uri.parse('https://127.0.0.1:${plain.port}'), 'k' * 24);
  try {
    final caps = await httpsClient.capabilities();
    h.t('https in front of a plain helper still connects', caps.ok, caps.summary);
    h.t('the client reports that it used http', httpsClient.downgraded);
    h.t('the corrected address is http', httpsClient.address.scheme == 'http', httpsClient.address.toString());
    h.t('the port is kept', httpsClient.address.port == plain.port);
  } on HelperException catch (e) {
    h.t('https in front of a plain helper still connects', false, e.toString());
  }
  httpsClient.dispose();
  await plain.close(force: true);

  h.group('Windows helper client: which hosts may be corrected');
  h.t('a home address may be', HelperClient.isPrivateHost('192.168.0.33'));
  h.t('a ten-dot address may be', HelperClient.isPrivateHost('10.1.2.3'));
  h.t('172.16 may be', HelperClient.isPrivateHost('172.16.0.9'));
  h.t('172.31 may be', HelperClient.isPrivateHost('172.31.0.9'));
  h.t('172.32 may not', !HelperClient.isPrivateHost('172.32.0.9'));
  h.t('localhost may be', HelperClient.isPrivateHost('localhost'));
  h.t('a .local name may be', HelperClient.isPrivateHost('desk.local'));
  h.t('loopback may be', HelperClient.isPrivateHost('127.0.0.1'));
  h.t('a public address may not', !HelperClient.isPrivateHost('helper.example.com'));
  h.t('an empty host may not', !HelperClient.isPrivateHost(''));
  h.t('a handshake error is recognised', HelperClient.looksLikeTlsMismatch('HandshakeException: WRONG_VERSION_NUMBER'));
  h.t('a refused connection is not a handshake error', !HelperClient.looksLikeTlsMismatch('SocketException: Connection refused'));

  h.group('Windows helper client: sessions, approval, results');

  final helperSource = File('../windows_helper.py');
  if (!helperSource.existsSync()) {
    h.t('helper source is present for the end-to-end test', false, 'not found at ${helperSource.absolute.path}');
    return;
  }
  final dir = Directory.systemTemp.createTempSync('vision_helper_');
  File(helperSource.path).copySync('${dir.path}/windows_helper.py');

  final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = probe.port;
  await probe.close();

  final proc = await Process.start('python3', [
    '${dir.path}/windows_helper.py',
    '--host', '127.0.0.1',
    '--port', '$port',
    '--session-idle-seconds', '120',
  ], workingDirectory: dir.path);
  final logs = StringBuffer();
  proc.stdout.transform(utf8.decoder).listen(logs.write);
  proc.stderr.transform(utf8.decoder).listen(logs.write);

  String? key;
  final keyFile = File('${dir.path}/helper_key.txt');
  for (var i = 0; i < 100 && key == null; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 100));
    if (keyFile.existsSync()) {
      final k = keyFile.readAsStringSync().trim();
      if (k.length >= 24) key = k;
    }
  }
  h.t('the helper starts and writes its key', key != null, key == null ? logs.toString().trim() : '');
  if (key == null) {
    proc.kill();
    dir.deleteSync(recursive: true);
    return;
  }

  final client = HelperClient(Uri.parse('http://127.0.0.1:$port'), key);
  String? sessionId;
  try {
    // ---------------------------------------------------------------- address parsing
    h.t('a bare host:port gets http://', HelperClient.parseBase('192.168.1.5:8799')?.toString() == 'http://192.168.1.5:8799');
    h.t('a trailing slash is trimmed', HelperClient.parseBase('http://host:8799/')?.toString() == 'http://host:8799');
    h.t('a non-http scheme is refused', HelperClient.parseBase('ftp://host') == null);
    h.t('an empty address is refused', HelperClient.parseBase('   ') == null);

    // ---------------------------------------------------------------- discovery
    final caps = await client.capabilities();
    h.t('capabilities are read', caps.ok && caps.protocol == 1, caps.summary);
    h.t('sessions are advertised', caps.supportsSessions);
    h.t('file operations are advertised', caps.supportsFileOps);
    h.t('controlled code execution is advertised', caps.supportsCodeRun);
    h.t('the helper states its real limits', caps.limitations.isNotEmpty, caps.limitations.join(' | '));
    h.t('ping names the helper', (await client.ping()).contains('vision-helper'));

    final res = await client.resources();
    h.t('resource reporting returns real numbers', (res['cpu_count'] as num? ?? 0) >= 1, '$res');
    h.t('resource reporting includes its own limits', (res['limits'] as Map?)?['code_timeout_seconds'] != null);

    // ---------------------------------------------------------------- a session and an approved action
    final session = await client.createSession('jarvis');
    sessionId = session.id;
    h.t('a session is created for an agent', session.id.isNotEmpty && session.agent == 'jarvis', '${session.id}');
    h.t('the session has its own cursor id', session.cursorId.isNotEmpty, session.cursorId);
    final listed = await client.sessions();
    h.t('the session is listed', listed.any((s) => s.id == session.id));
    final one = await client.session(session.id);
    h.t('a single session can be read back', one.agent == 'jarvis' && one.status == 'active');

    final requestId = await client.request(session.id, {'type': 'list_files'});
    h.t('a request is queued, not executed', requestId.isNotEmpty, requestId);
    h.t('the request shows as pending', (await client.result(session.id, requestId)).status == 'pending');
    h.t('the owner sees it in the pending queue', (await client.pending()).any((p) => p['id'] == requestId));

    await client.approve(session.id, requestId);
    final done = await client.waitForResult(session.id, requestId, limit: const Duration(seconds: 15));
    h.t('an approved request really runs', done.done, done.describe());
    h.t('the result carries the helper answer', done.result != null && done.result!.containsKey('files'), done.describe());

    // ---------------------------------------------------------------- denial
    final deniedId = await client.request(session.id, {'type': 'list_files'});
    await client.deny(session.id, deniedId);
    final denied = await client.waitForResult(session.id, deniedId, limit: const Duration(seconds: 5));
    h.t('a denied request does not run', denied.status == 'denied', denied.describe());

    // ---------------------------------------------------------------- controlled code execution
    final codeId = await client.request(session.id, {
      'type': 'run_code',
      'path': 'sandbox/client_test.py',
      'content': "print('ran on the laptop')\nprint(6 * 7)",
    });
    await client.approve(session.id, codeId);
    final code = await client.waitForResult(session.id, codeId, limit: const Duration(seconds: 25));
    h.t('approved code runs and returns real output', code.done && '${code.result?['output']}'.contains('ran on the laptop'), code.describe());
    h.t('the code exit code is reported', code.result?['exit_code'] == 0, code.describe());
    var refused = false;
    try {
      await client.request(session.id, {'type': 'run_code', 'path': 'sandbox/run.bat', 'content': 'del *'});
    } on HelperException catch (e) {
      refused = e.status == 400;
    }
    h.t('a non-python file is refused before it can run', refused);
  } on HelperException catch (e) {
    h.t('unexpected helper error', false, e.toString());
  } finally {
    if (sessionId != null) {
      try {
        await client.closeSession(sessionId);
      } catch (_) {}
      var closedRefused = false;
      try {
        await client.request(sessionId, {'type': 'list_files'});
      } on HelperException catch (e) {
        closedRefused = e.status == 404;
      }
      h.t('a closed session refuses new work', closedRefused);
    }
    final wrongKey = HelperClient(Uri.parse('http://127.0.0.1:$port'), 'wrong-key-000000000000000000000');
    var authError = '';
    try {
      await wrongKey.ping();
    } on HelperException catch (e) {
      authError = e.toString();
    }
    h.t('a wrong key is refused', authError.contains('wrong or missing key'), authError);
    h.t('the refusal never echoes the key', !authError.contains('wrong-key-000000'));

    client.dispose();
    wrongKey.dispose();
    proc.kill();
    await proc.exitCode.timeout(const Duration(seconds: 5), onTimeout: () => -1);
    dir.deleteSync(recursive: true);
  }
}
