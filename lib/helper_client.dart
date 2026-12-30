import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

// WINDOWS HELPER CLIENT: capability discovery and per-agent desktop sessions.
// The helper keeps the owner-approval gate: a request is queued, the owner approves or denies it
// on the laptop or phone, and only then does anything run. This client never sends the key in a
// body or a log line, and it never claims an action ran before the helper reports a result.

class HelperException implements Exception {
  final String message;
  final int status;

  // Set when the address was https but a plain HTTP helper answered: the caller may retry over
  // http on the same host, because that is a typing mistake, not a security decision.
  final bool retryPlainHttp;

  HelperException(this.message, [this.status = 0, this.retryPlainHttp = false]);
  @override
  String toString() => message;
}

class HelperCapabilities {
  final bool ok;
  final int protocol;
  final Set<String> features;
  final List<String> limitations;
  final String platform;

  // True only when the app had to fall back because /capabilities was missing. The helper's own
  // limitation notes are normal and must never be read as "this file is old".
  final bool legacy;

  const HelperCapabilities({
    required this.ok,
    required this.protocol,
    required this.features,
    required this.limitations,
    this.platform = '',
    this.legacy = false,
  });

  bool has(String feature) => features.contains(feature);

  bool get supportsSessions => has('session_scoped_requests') && has('owner_approval');
  bool get supportsFileOps => has('file_operations');
  bool get supportsCodeRun => has('controlled_code_execution');

  static HelperCapabilities fromJson(Map<String, dynamic> j) => HelperCapabilities(
        ok: j['ok'] == true,
        protocol: (j['protocol_version'] as num?)?.toInt() ?? (j['protocol'] as num?)?.toInt() ?? 0,
        features: {for (final f in (j['features'] as List? ?? const [])) f.toString()},
        limitations: [for (final f in (j['limitations'] as List? ?? const [])) f.toString()],
        platform: (j['platform'] ?? '').toString(),
      );

  String get summary {
    if (!ok) return 'The helper did not answer as a Vision helper.';
    final have = <String>[
      if (supportsSessions) 'agent sessions',
      if (supportsFileOps) 'file operations',
      if (supportsCodeRun) 'sandboxed code run',
      if (has('virtual_cursor_ids')) 'logical cursor ids',
    ];
    return 'Helper protocol $protocol on $platform: ${have.isEmpty ? 'no optional features' : have.join(', ')}'
        '${limitations.isEmpty ? '' : ' · limits: ${limitations.join('; ')}'}';
  }
}

class HelperSession {
  final String id;
  final String agent;
  final String cursorId;
  final String status;
  final int created;
  const HelperSession({required this.id, required this.agent, required this.cursorId, required this.status, this.created = 0});

  static HelperSession fromJson(Map<String, dynamic> j) => HelperSession(
        id: (j['session_id'] ?? '').toString(),
        agent: (j['agent'] ?? '').toString(),
        cursorId: (j['cursor_id'] ?? '').toString(),
        status: (j['status'] ?? 'active').toString(),
        created: ((j['created'] as num?)?.toDouble() ?? 0).toInt(),
      );
}

class HelperResult {
  final String status; // pending | approved | running | done | error | denied | expired
  final Map<String, dynamic>? result;
  const HelperResult(this.status, [this.result]);

  bool get pending => status == 'pending' || status == 'approved' || status == 'running';
  bool get done => status == 'done';
  bool get failed => status == 'error' || status == 'denied' || status == 'expired';

  String get error => (result?['error'] ?? '').toString();

  String describe() {
    if (done) return 'done: ${jsonEncode(result ?? const {})}';
    if (failed) return '$status: ${error.isEmpty ? 'no detail from the helper' : error}';
    return status;
  }
}

class HelperClient {
  final Uri base;
  final String key;
  final http.Client _client;
  final Duration timeout;

  // The helper is a stdlib HTTP server with no certificate. If the owner writes https, the
  // handshake fails with an error nobody can read, so the client retries once over http when the
  // host is on their own network and reports that it did.
  Uri _active;
  bool _downgraded = false;

  HelperClient(this.base, this.key, {http.Client? client, this.timeout = const Duration(seconds: 10)})
      : _active = base,
        _client = client ?? http.Client();

  Uri get address => _active;
  bool get downgraded => _downgraded;

  static final RegExp _privateV4 = RegExp(r'^(10\.|127\.|192\.168\.|169\.254\.|172\.(1[6-9]|2\d|3[01])\.)');

  // Local names and private ranges: the owner's own network, where plain HTTP is the norm for a
  // helper that has no certificate. A public host is never silently downgraded.
  static bool isPrivateHost(String host) {
    final h = host.trim().toLowerCase();
    if (h.isEmpty) return false;
    if (h == 'localhost' || h.endsWith('.local') || h.endsWith('.lan') || h.endsWith('.home')) return true;
    if (h == '::1' || h.startsWith('fe80:') || h.startsWith('fd')) return true;
    return _privateV4.hasMatch(h);
  }

  // The handshake failures a plain HTTP server produces when the phone speaks TLS.
  static bool looksLikeTlsMismatch(Object e) {
    final s = e.toString().toLowerCase();
    return s.contains('handshakeexception') ||
        s.contains('wrong_version_number') ||
        s.contains('sslexception') ||
        s.contains('tls') ||
        s.contains('certificate');
  }

  // Accepts "192.168.1.5:8799", "http://host:8799/" and refuses anything that is not http(s).
  static Uri? parseBase(String raw) {
    var s = raw.trim();
    if (s.isEmpty) return null;
    if (!s.contains('://')) s = 'http://$s';
    final u = Uri.tryParse(s.replaceAll(RegExp(r'/+$'), ''));
    if (u == null || u.host.isEmpty) return null;
    if (u.scheme != 'http' && u.scheme != 'https') return null;
    return u;
  }

  // The helper is a small stdlib server that closes the connection after every answer, so the
  // client must not try to reuse it.
  Map<String, String> get _headers => {
        'X-Helper-Key': key,
        'Content-Type': 'application/json',
        'Connection': 'close',
      };

  Future<Map<String, dynamic>> _send(String method, String path, {Map<String, dynamic>? body, bool emptyBody = false}) async {
    try {
      return await _sendTo(_active, method, path, body: body, emptyBody: emptyBody);
    } on HelperException catch (e) {
      if (!e.retryPlainHttp || _downgraded) rethrow;
      _active = _active.replace(scheme: 'http');
      _downgraded = true;
      return _sendTo(_active, method, path, body: body, emptyBody: emptyBody);
    }
  }

  Future<Map<String, dynamic>> _sendTo(Uri target, String method, String path, {Map<String, dynamic>? body, bool emptyBody = false}) async {
    final uri = Uri.parse('${target.toString()}$path');
    late http.Response r;
    try {
      switch (method) {
        case 'GET':
          r = await _client.get(uri, headers: _headers).timeout(timeout);
        case 'POST':
          r = await _client.post(uri, headers: _headers, body: emptyBody ? null : jsonEncode(body ?? const {})).timeout(timeout);
        case 'DELETE':
          r = await _client.delete(uri, headers: _headers).timeout(timeout);
        default:
          throw HelperException('unsupported method $method');
      }
    } on TimeoutException {
      throw HelperException('the helper did not answer in ${timeout.inSeconds}s');
    } catch (e) {
      if (target.scheme == 'https' && looksLikeTlsMismatch(e)) {
        if (isPrivateHost(target.host)) {
          throw HelperException('$path: this address asked for https, but the helper speaks plain http', 0, true);
        }
        throw HelperException(
          '$path: this address asked for https, but the helper has no certificate. '
          'Use http:// on your own network, or put the helper behind a TLS proxy.',
        );
      }
      throw HelperException('could not reach the helper: $e');
    }
    Map<String, dynamic> j = const {};
    try {
      final decoded = jsonDecode(utf8.decode(r.bodyBytes));
      if (decoded is Map) j = Map<String, dynamic>.from(decoded);
    } catch (_) {}
    if (r.statusCode >= 400) {
      final msg = (j['error'] ?? 'no reason given').toString();
      throw HelperException('$path answered HTTP ${r.statusCode}: $msg', r.statusCode);
    }
    return j;
  }

  Future<HelperCapabilities> capabilities() async =>
      HelperCapabilities.fromJson(await _send('GET', '/capabilities'));

  // A helper written before /capabilities existed answers 404 there. Refusing to connect would
  // punish the owner for an old file on the laptop, so ask /ping what it is and carry on with
  // the features we can prove it has: none of the optional ones.
  Future<HelperCapabilities> capabilitiesOrLegacy() async {
    try {
      return await capabilities();
    } on HelperException catch (e) {
      if (e.status != 404 && e.status != 400) rethrow;
      String? name;
      try {
        final j = await _send('GET', '/ping');
        if (j['ok'] == true) name = (j['name'] ?? 'vision-helper').toString();
      } on HelperException {
        name = null;
      }
      if (name == null) {
        throw HelperException(
          '${e.message}. /ping did not answer as Vision Helper either, so nothing on this address is the helper.',
          e.status,
        );
      }
      return HelperCapabilities(
        ok: true,
        protocol: 1,
        features: const <String>{},
        limitations: const [],
        platform: name,
        legacy: true,
      );
    }
  }

  Future<String> ping() async {
    final j = await _send('GET', '/ping');
    return j['ok'] == true ? 'helper ${j['name']} protocol ${j['protocol']}' : 'unexpected answer from the helper';
  }

  Future<HelperSession> createSession(String agent) async =>
      HelperSession.fromJson(await _send('POST', '/sessions', body: {'agent': agent}));

  Future<HelperSession> session(String sessionId) async {
    final j = await _send('GET', '/sessions/$sessionId');
    final inner = j['session'];
    return HelperSession.fromJson(Map<String, dynamic>.from(inner is Map ? inner : j));
  }

  Future<List<HelperSession>> sessions() async {
    final j = await _send('GET', '/sessions');
    return [for (final s in (j['sessions'] as List? ?? const [])) HelperSession.fromJson(Map<String, dynamic>.from(s as Map))];
  }

  Future<String> request(String sessionId, Map<String, dynamic> action) async {
    final j = await _send('POST', '/sessions/$sessionId/request', body: {'action': action});
    final id = (j['id'] ?? '').toString();
    if (id.isEmpty) throw HelperException('the helper queued nothing (no request id came back)');
    return id;
  }

  // No body is sent: the helper has nothing to read there, and an unread body can cost the reply.
  Future<void> approve(String sessionId, String requestId) async =>
      _send('POST', '/sessions/$sessionId/approve/$requestId', emptyBody: true);

  Future<void> deny(String sessionId, String requestId) async =>
      _send('POST', '/sessions/$sessionId/deny/$requestId', emptyBody: true);

  Future<HelperResult> result(String sessionId, String requestId) async {
    final j = await _send('GET', '/sessions/$sessionId/result/$requestId');
    final res = j['result'];
    return HelperResult((j['status'] ?? 'unknown').toString(), res is Map ? Map<String, dynamic>.from(res) : null);
  }

  // Waits for the owner and the action. The caller decides how long; nothing is assumed done.
  Future<HelperResult> waitForResult(String sessionId, String requestId,
      {Duration limit = const Duration(seconds: 90), Duration interval = const Duration(milliseconds: 700)}) async {
    final until = DateTime.now().add(limit);
    var last = const HelperResult('pending');
    while (DateTime.now().isBefore(until)) {
      last = await result(sessionId, requestId);
      if (!last.pending) return last;
      await Future<void>.delayed(interval);
    }
    return last;
  }

  Future<void> closeSession(String sessionId) async => _send('DELETE', '/sessions/$sessionId');

  Future<List<Map<String, dynamic>>> pending() async {
    final j = await _send('GET', '/pending');
    return [for (final p in (j['pending'] as List? ?? const [])) Map<String, dynamic>.from(p as Map)];
  }

  Future<Map<String, dynamic>> resources() async => _send('GET', '/resources');

  void dispose() => _client.close();
}
