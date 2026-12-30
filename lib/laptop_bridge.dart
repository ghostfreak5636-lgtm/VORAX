import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

// ONE WAY TO ASK THE LAPTOP TO DO SOMETHING.
// The helper queues the action, the owner approves it on the phone, and this waits for the result.
// Shared by the chat screen and the mission runner so both behave the same way.
Future<Map<String, dynamic>> runComputer(String url, String key, Map<String, dynamic> action, Future<bool> Function() ask) async {
  final h = {'Content-Type': 'application/json', 'X-Helper-Key': key};
  final base = url.trim().replaceAll(RegExp(r'/+$'), '');
  try {
    final r = await http.post(Uri.parse('$base/request'), headers: h, body: jsonEncode({'agent': 'vision', 'action': action})).timeout(const Duration(seconds: 15));
    if (r.statusCode != 200) return {'error': 'the laptop helper said ${r.statusCode}: ${r.body}'};
    final id = jsonDecode(r.body)['id'];
    // The owner approves right here in Vision (one tap), so the laptop's web page is not needed.
    final yes = await ask();
    await http.post(Uri.parse('$base/${yes ? 'approve' : 'deny'}/$id'), headers: h).timeout(const Duration(seconds: 15));
    if (!yes) return {'error': 'the user denied it'};
    final end = DateTime.now().add(const Duration(seconds: 130));
    while (DateTime.now().isBefore(end)) {
      await Future.delayed(const Duration(seconds: 2));
      final g = await http.get(Uri.parse('$base/result/$id'), headers: h).timeout(const Duration(seconds: 15));
      if (g.statusCode != 200) continue;
      final j = jsonDecode(g.body);
      final st = (j['status'] ?? '').toString();
      if (st == 'done') return Map<String, dynamic>.from((j['result'] ?? {}) as Map);
      if (st == 'error') return {'error': ((j['result'] ?? {})['error'] ?? 'failed').toString()};
      if (st == 'denied') return {'error': 'the user denied it'};
      if (st == 'expired') return {'error': 'the user did not approve in time'};
    }
    return {'error': 'timed out waiting for approval'};
  } catch (e) {
    return {'error': 'could not reach the laptop helper: $e'};
  }
}
