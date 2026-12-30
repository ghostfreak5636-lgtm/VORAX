import 'dart:async';

import 'agent_transport.dart';
import 'audit.dart';
import 'context_builder.dart';
import 'vision_ui.dart';

// ONE WAY TO ASK AN AGENT.
// Missions, the sandbox repair round and scheduled jobs all go through here, so every agent
// sees the same picture of the owner, and every call lands in the audit log with its duration.
// The request itself lives in agent_transport.dart, which is pure Dart and tested.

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
      final reply = await AgentTransport.send(
        base: Uri.parse(ep.base),
        key: ep.key,
        agent: agent,
        text: text,
        timeout: timeout,
      );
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
