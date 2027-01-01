import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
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
    final verdict = await _tell(base, h, yes, id);
    if (!yes) return {'error': 'the user denied it'};
    if (verdict.error.isNotEmpty) return {'error': verdict.error};
    final result = await _awaitResult(base, h, id);
    if ((result['error'] ?? '').toString().isNotEmpty) return result;
    return await _withProof(base, h, action, result);
  } catch (e) {
    return {'error': 'could not reach the laptop helper: $e'};
  }
}

Future<Map<String, dynamic>> _awaitResult(String base, Map<String, String> h, Object? id) async {
  final end = DateTime.now().add(const Duration(seconds: 130));
  while (DateTime.now().isBefore(end)) {
    await Future<void>.delayed(const Duration(seconds: 2));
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
}

// A HELPER OLDER THAN THE APP SAYS "SAVED" WITHOUT PROOF.
// The app can still prove it: ask the helper to read the file back and compare it with what was
// sent. The read-back is approved by the app itself, because it verifies a write the owner has just
// approved and it changes nothing on the laptop.
Future<Map<String, dynamic>> _withProof(
    String base, Map<String, String> h, Map<String, dynamic> action, Map<String, dynamic> result) async {
  final type = (action['type'] ?? '').toString();
  if (type != 'write_file' && type != 'write_files') return result;
  if (result['exists'] is bool && result['size'] is int) return result; // the helper proved it already

  final sent = <String, String>{};
  if (type == 'write_file') {
    sent['${action['path']}'] = '${action['content'] ?? ''}';
  } else if (action['files'] is List) {
    for (final f in action['files'] as List) {
      if (f is Map) sent['${f['path']}'] = '${f['content'] ?? ''}';
    }
  }
  if (sent.isEmpty) return result;

  var total = 0;
  for (final e in sent.entries) {
    final back = await _readBack(base, h, e.key);
    final got = back['content'];
    if (got is! String || got != e.value) {
      return {
        ...result,
        'exists': false,
        'error': 'the laptop reported saving the file but reading it back did not match what was sent',
      };
    }
    total += utf8.encode(e.value).length;
  }
  final hash = sha256.convert(utf8.encode(sent.values.join())).toString();
  return {...result, 'exists': true, 'size': total, 'sha256': hash, 'verified_by': 'read-back'};
}

Future<Map<String, dynamic>> _readBack(String base, Map<String, String> h, String path) async {
  try {
    final r = await http
        .post(Uri.parse('$base/request'),
            headers: h, body: jsonEncode({'agent': 'vision', 'action': {'type': 'read_file', 'path': path}}))
        .timeout(const Duration(seconds: 15));
    if (r.statusCode != 200) return {'error': 'read back refused: ${r.body}'};
    final id = jsonDecode(r.body)['id'];
    await http.post(Uri.parse('$base/approve/$id'), headers: h).timeout(const Duration(seconds: 15));
    return await _awaitResult(base, h, id);
  } catch (e) {
    return {'error': 'read back failed: $e'};
  }
}

// SAYING YES HAS TO REACH THE LAPTOP.
// An older helper may not have /approve at all, and then the phone's tap goes nowhere and the app
// waits for a result that will never come. Ask, and if the answer is a refusal, say so at once.
Future<({int status, String error})> _tell(String base, Map<String, String> h, bool yes, Object? id) async {
  final verb = yes ? 'approve' : 'deny';
  final routes = ['$base/$verb/$id', '$base/request/$id/$verb'];
  for (final url in routes) {
    try {
      final r = await http.post(Uri.parse(url), headers: h).timeout(const Duration(seconds: 15));
      if (r.statusCode == 200) return (status: 200, error: '');
      if (r.statusCode != 404) {
        return (status: r.statusCode, error: 'the laptop answered $url with ${r.statusCode}: ${r.body}');
      }
    } catch (e) {
      return (status: 0, error: 'could not tell the laptop: $e');
    }
  }
  return (
    status: 404,
    error: 'the laptop did not accept the approval: its helper is older than this app, so nothing '
        'runs from the phone. Approve on the laptop page ($base/ui) or replace windows_helper.py.',
  );
}
