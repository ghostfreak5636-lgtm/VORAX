import 'dart:convert';

import 'package:http/http.dart' as http;

import 'audit.dart';
import 'context_builder.dart';
import 'vision_ui.dart';

// ONE WAY TO ASK AN AGENT.
// Missions, the sandbox repair round and scheduled jobs all go through here, so every agent
// sees the same picture of the owner, and every call lands in the audit log with its duration.
// Before this existed each screen built its own request and none of them carried the memories.

class AgentRunner {
  static const int memoryChars = 800;

  static Future<String> ask(
    String agent,
    String message, {
    String action = 'agent_ask',
    bool withMemory = true,
    Duration timeout = const Duration(minutes: 4),
  }) async {
    final ep = await agentEndpoint();
    if (ep == null) throw 'The background engine is not available.';
    final started = DateTime.now();
    final audit = AuditLog();
    await audit.load();
    try {
      var text = message;
      if (withMemory) {
        final known = await ContextBuilder.block(maxChars: memoryChars, legacy: false);
        if (known.isNotEmpty) text = '$message$known';
      }
      final res = await http
          .post(
            Uri.parse('${ep.base}/agents/${agent.toLowerCase()}/chat/completions'),
            headers: {'Content-Type': 'application/json', 'Authorization': 'Bearer ${ep.key}'},
            body: jsonEncode({
              'messages': [
                {'role': 'user', 'content': text}
              ]
            }),
          )
          .timeout(timeout);
      if (res.statusCode != 200) throw 'the agent answered ${res.statusCode}';
      final j = jsonDecode(utf8.decode(res.bodyBytes));
      final reply = (j['choices'][0]['message']['content'] ?? '').toString();
      if (reply.trim().isEmpty) throw 'the agent answered with nothing';
      await audit.record(
        kind: AuditKind.agent,
        actor: agent,
        action: action,
        params: {'chars': reply.length, 'memory': withMemory},
        durationMs: DateTime.now().difference(started).inMilliseconds,
      );
      return reply;
    } catch (e) {
      await audit.record(
        kind: AuditKind.agent,
        actor: agent,
        action: action,
        result: 'error',
        error: '$e',
        durationMs: DateTime.now().difference(started).inMilliseconds,
      );
      rethrow;
    }
  }
}
