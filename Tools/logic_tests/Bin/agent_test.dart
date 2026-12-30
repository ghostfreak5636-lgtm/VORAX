import 'dart:convert';
import 'dart:io';

import '../lib/agent_transport.dart';
import '../lib/audit.dart';
import 'harness.dart';

// The engine serves agents on ONE route: POST /v1/chat/completions with the agent's name in the
// model field. /agents/<name>/chat/completions does not exist there, and asking for it produced
// 'the agent answered 404' on the owner's phone. This fake engine refuses everything except the
// real route, so a regression fails here instead of on the phone.
Future<void> run(Harness h) async {
  h.group('Agent runner: the engine only answers /v1/chat/completions');
  final seen = <String>[];
  String? lastModel;
  String? lastAuth;
  String? lastText;

  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((req) async {
    final body = await utf8.decoder.bind(req).join();
    seen.add('${req.method} ${req.uri.path}');
    final res = req.response;
    if (req.method == 'POST' && req.uri.path == '/v1/chat/completions') {
      final j = body.isEmpty ? <String, dynamic>{} : Map<String, dynamic>.from(jsonDecode(body) as Map);
      lastModel = (j['model'] ?? '').toString();
      lastAuth = req.headers.value('authorization');
      final msgs = j['messages'];
      lastText = msgs is List && msgs.isNotEmpty ? ((msgs.first as Map)['content'] ?? '').toString() : null;
      res.statusCode = 200;
      res.write(jsonEncode({
        'choices': [
          {
            'message': {'role': 'assistant', 'content': 'the plan is to build the thing'},
          }
        ]
      }));
    } else {
      res.statusCode = 404;
      res.write(jsonEncode({'error': 'not found'}));
    }
    await res.close();
  });
  final base = Uri.parse('http://127.0.0.1:${server.port}');

  final reply = await AgentTransport.send(base: base, key: 'test-key', agent: 'JARVIS', text: 'make a plan');
  h.t('the reply comes back', reply == 'the plan is to build the thing', reply);
  h.t('it used the real route', seen.last == 'POST /v1/chat/completions', seen.join(' | '));
  h.t('the agent name travels as the model', lastModel == 'jarvis', '$lastModel');
  h.t('the key travels in the header', lastAuth == 'Bearer test-key');
  h.t('the message arrives unchanged', lastText == 'make a plan', '$lastText');
  h.t('the old dead route was never tried', !seen.any((s) => s.contains('/agents/')), seen.join(' | '));

  h.t('a base that already ends in /v1 is not doubled',
      AgentTransport.chatUrl(Uri.parse('http://127.0.0.1:8787/v1')).path == '/v1/chat/completions');
  h.t('a bare base gets /v1', AgentTransport.chatUrl(Uri.parse('http://127.0.0.1:8787')).path == '/v1/chat/completions');
  h.t('a trailing slash is trimmed',
      AgentTransport.chatUrl(Uri.parse('http://127.0.0.1:8787/')).toString() == 'http://127.0.0.1:8787/v1/chat/completions');

  var said = '';
  try {
    await AgentTransport.send(base: Uri.parse('http://127.0.0.1:${server.port}/v1/agents'), key: 'k', agent: 'jarvis', text: 'x');
  } catch (e) {
    said = '$e';
  }
  h.t('a wrong path says which path and which status', said.contains('HTTP 404') && said.contains('/v1/agents'), said);

  var emptySaid = '';
  try {
    await AgentTransport.send(base: base, key: 'k', agent: 'jarvis', text: '');
  } catch (e) {
    emptySaid = '$e';
  }
  h.t('an empty request is not reported as a reply', emptySaid.isEmpty || emptySaid.contains('nothing'), emptySaid);
  await server.close(force: true);

  h.group('Audit: numbers stay numbers');
  final params = AuditRedactor.params({'protocol': 2, 'ok': true, 'host': '192.168.0.33', 'chars': 41});
  h.t('an int is not turned into a quoted string', params.contains('"protocol":2'), params);
  h.t('a bool stays a bool', params.contains('"ok":true'), params);
  h.t('a string stays a plain string', params.contains('"host":"192.168.0.33"'), params);
  h.t('nothing is double quoted', !params.contains('\\"2\\"'), params);
  h.t('a key is still hidden', AuditRedactor.params({'apiKey': 'sk-123'}).contains('[hidden]'));
}
