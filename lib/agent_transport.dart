import 'dart:convert';

import 'package:http/http.dart' as http;

// The wire between Vision and its team of AIs. Pure Dart on purpose: no Flutter, no plugins, so
// the engine tests can run it against a real server without a phone.
//
// OMNILINK serves every agent on one OpenAI-compatible route, with the agent's name in the model
// field. /agents/<name>/chat/completions does not exist there; asking for it is what produced
// 'the agent answered 404' in the audit log.
class AgentTransport {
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
