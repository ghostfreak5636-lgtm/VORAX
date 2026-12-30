import 'dart:convert';

import 'package:http/http.dart' as http;

import 'agent_registry.dart';

// The wire between Vision and its team of AIs. Pure Dart on purpose: no Flutter, no plugins, so
// the engine tests can run it against a real server without a phone.
//
// OMNILINK serves every agent on one OpenAI-compatible route, with the agent's name in the model
// field. /agents/<name>/chat/completions does not exist there; asking for it is what produced
// 'the agent answered 404' in the audit log.
class AgentTransport {
  // The agents the engine is willing to answer for. Used before a mission spends a step on a
  // name the engine does not have.
  static Future<List<String>> agentNames({
    required Uri base,
    required String key,
    Duration timeout = const Duration(seconds: 12),
  }) async {
    final b = base.toString().replaceAll(RegExp(r'/+$'), '');
    final url = Uri.parse(b.endsWith('/v1') ? '$b/models' : '$b/v1/models');
    final res = await http.get(url, headers: {'Authorization': 'Bearer $key'}).timeout(timeout);
    if (res.statusCode != 200) throw 'the engine answered HTTP ${res.statusCode} at ${url.path}';
    return AgentRegistry.agentNames(utf8.decode(res.bodyBytes));
  }

  static Uri chatUrl(Uri base) {
    final b = base.toString().replaceAll(RegExp(r'/+$'), '');
    return Uri.parse(b.endsWith('/v1') ? '$b/chat/completions' : '$b/v1/chat/completions');
  }

  static Future<String> send({
    required Uri base,
    required String key,
    required String agent,
    required String text,
    Duration timeout = const Duration(minutes: 4),
  }) async {
    final url = chatUrl(base);
    final res = await http
        .post(
          url,
          headers: {'Content-Type': 'application/json', 'Authorization': 'Bearer $key'},
          body: jsonEncode({
            'model': agent.toLowerCase(),
            'messages': [
              {'role': 'user', 'content': text}
            ],
          }),
        )
        .timeout(timeout);
    if (res.statusCode != 200) {
      final body = utf8.decode(res.bodyBytes).trim();
      final short = body.length > 200 ? '${body.substring(0, 200)}…' : body;
      throw 'the engine answered HTTP ${res.statusCode} at ${url.path}${short.isEmpty ? '' : ': $short'}';
    }
    final j = jsonDecode(utf8.decode(res.bodyBytes));
    final choices = j is Map ? j['choices'] : null;
    final reply = choices is List && choices.isNotEmpty
        ? (((choices.first as Map)['message'] as Map?)?['content'] ?? '').toString()
        : '';
    if (reply.trim().isEmpty) throw 'the agent answered with nothing';
    return reply;
  }
}
