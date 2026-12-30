import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'safety.dart' show redact;

// AUDIT: one log for everything Vision does that touches the world - web, code, repos,
// learning, connections, scheduled jobs, notes, the phone, the laptop, agents and missions.
// Redaction happens here, once, so no screen has to remember to do it.

enum AuditKind {
  webSearch,
  webRead,
  codeRun,
  repoOp,
  learning,
  connection,
  scheduled,
  note,
  phone,
  desktop,
  agent,
  memory,
  mission,
  other,
}

AuditKind auditKindFrom(String s) {
  for (final k in AuditKind.values) {
    if (k.name == s) return k;
  }
  return AuditKind.other;
}

class AuditEntry {
  final String id;
  final int at;
  final AuditKind kind;
  final String actor; // who did it: 'owner', 'vision', 'jarvis', 'scheduler'
  final String action;
  final String params; // sanitized JSON
  final String approval; // not_required | approved | denied | pending
  final String result; // ok | error | refused | cancelled
  final int durationMs;
  final String error;

  const AuditEntry({
    required this.id,
    required this.at,
    required this.kind,
    required this.actor,
    required this.action,
    this.params = '{}',
    this.approval = 'not_required',
    this.result = 'ok',
    this.durationMs = 0,
    this.error = '',
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'at': at,
        'kind': kind.name,
        'actor': actor,
        'action': action,
        'params': params,
        'approval': approval,
        'result': result,
        'durationMs': durationMs,
        'error': error,
      };

  static AuditEntry fromJson(Map<String, dynamic> j) => AuditEntry(
        id: (j['id'] ?? '').toString(),
        at: (j['at'] as num?)?.toInt() ?? 0,
        kind: auditKindFrom((j['kind'] ?? '').toString()),
        actor: (j['actor'] ?? '').toString(),
        action: (j['action'] ?? '').toString(),
        params: (j['params'] ?? '{}').toString(),
        approval: (j['approval'] ?? 'not_required').toString(),
        result: (j['result'] ?? 'ok').toString(),
        durationMs: (j['durationMs'] as num?)?.toInt() ?? 0,
        error: (j['error'] ?? '').toString(),
      );

  String get when {
    final d = DateTime.fromMillisecondsSinceEpoch(at);
    String two(int x) => x.toString().padLeft(2, '0');
    return '${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}:${two(d.second)}';
  }

  String get line => '$when · ${kind.name} · $actor · $action · ${approval == 'not_required' ? 'no approval needed' : approval} · '
      '$result · ${durationMs}ms${error.isEmpty ? '' : ' · $error'}${params == '{}' ? '' : ' · $params'}';
}

// The one place that decides what may be written down.
class AuditRedactor {
  static const int maxValueChars = 400;
  static const int maxDepth = 4;

  static const Set<String> _secretKeys = {
    'token', 'key', 'apikey', 'api_key', 'password', 'pass', 'secret', 'authorization',
    'cookie', 'auth', 'bearer', 'credential', 'credentials', 'pin', 'private_key',
  };

  static bool looksSecret(String key) {
    final k = key.toLowerCase();
    for (final s in _secretKeys) {
      if (k == s || k.endsWith('_$s') || k.startsWith('${s}_') || k.contains('token') || k.contains('password')) return true;
    }
    return false;
  }

  // Strings are redacted with the shared redact() and cut to a readable length.
  static String value(Object? v) {
    if (v == null) return '';
    var s = v is String ? v : jsonEncode(v is Map || v is List ? _map(v) : v);
    s = redact(s);
    if (s.length > maxValueChars) s = '${s.substring(0, maxValueChars)}… (${s.length} chars)';
    return s;
  }

  static Map<String, dynamic> _map(Object? v) {
    if (v is Map) {
      final out = <String, dynamic>{};
      v.forEach((k, val) => out['$k'] = looksSecret('$k') ? '[hidden]' : (val is Map || val is List ? _map(val) : val));
      return out;
    }
    if (v is List) return {'items': [for (final e in v) e is Map || e is List ? _map(e) : e]};
    return {'value': v};
  }

  // Parameters as one JSON string, safe to store and to show. Numbers and booleans keep their
  // type, so a port or a protocol reads as 2 and not as "2".
  static String params(Map<String, dynamic>? raw) {
    if (raw == null || raw.isEmpty) return '{}';
    final out = <String, dynamic>{};
    raw.forEach((k, v) {
      out[k] = looksSecret(k) ? '[hidden]' : _typed(v);
    });
    return jsonEncode(out);
  }

  static dynamic _typed(Object? v) {
    if (v is num || v is bool) return v;
    return value(v);
  }
}

class AuditTiming {
  final DateTime started;
  AuditTiming() : started = DateTime.now();
  int get elapsedMs => DateTime.now().difference(started).inMilliseconds;
}

class AuditLog {
  static const String storeKey = 'audit_log_v1';
  static const int keepEntries = 500;

  final List<AuditEntry> entries;
  AuditLog({List<AuditEntry>? entries}) : entries = entries ?? <AuditEntry>[];

  Future<void> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(storeKey);
      entries.clear();
      if (raw == null || raw.isEmpty) return;
      for (final e in (jsonDecode(raw) as List)) {
        entries.add(AuditEntry.fromJson(Map<String, dynamic>.from(e as Map)));
      }
    } catch (_) {}
  }

  Future<void> _persist() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(storeKey, jsonEncode([for (final e in entries) e.toJson()]));
    } catch (_) {}
  }

  // Every action goes through here. Parameters are redacted before they are stored, so a
  // token pasted into a chat can never end up in the audit log.
  Future<AuditEntry> record({
    required AuditKind kind,
    required String actor,
    required String action,
    Map<String, dynamic>? params,
    String approval = 'not_required',
    String result = 'ok',
    int durationMs = 0,
    String error = '',
  }) async {
    final now = DateTime.now();
    final entry = AuditEntry(
      id: '${now.microsecondsSinceEpoch}',
      at: now.millisecondsSinceEpoch,
      kind: kind,
      actor: actor,
      action: action,
      params: AuditRedactor.params(params),
      approval: approval,
      result: result,
      durationMs: durationMs,
      error: redact(error),
    );
    entries.add(entry);
    while (entries.length > keepEntries) {
      entries.removeAt(0);
    }
    await _persist();
    return entry;
  }

  List<AuditEntry> query({AuditKind? kind, String? result, String? actor, int? sinceMs, int limit = 100}) {
    final out = <AuditEntry>[];
    for (final e in entries.reversed) {
      if (kind != null && e.kind != kind) continue;
      if (result != null && e.result != result) continue;
      if (actor != null && e.actor != actor) continue;
      if (sinceMs != null && e.at < sinceMs) continue;
      out.add(e);
      if (out.length >= limit) break;
    }
    return out;
  }

  String stats() {
    if (entries.isEmpty) return 'No audited actions yet.';
    final byKind = <String, int>{};
    final byResult = <String, int>{};
    for (final e in entries) {
      byKind[e.kind.name] = (byKind[e.kind.name] ?? 0) + 1;
      byResult[e.result] = (byResult[e.result] ?? 0) + 1;
    }
    final kinds = (byKind.entries.toList()..sort((a, b) => b.value.compareTo(a.value)))
        .take(6)
        .map((e) => '${e.key} ${e.value}')
        .join(', ');
    final results = (byResult.entries.toList()..sort((a, b) => b.value.compareTo(a.value)))
        .map((e) => '${e.key} ${e.value}')
        .join(', ');
    return '${entries.length} actions · $kinds · $results';
  }

  String exportText({int limit = 200}) {
    final list = query(limit: limit);
    if (list.isEmpty) return 'The audit log is empty.';
    final b = StringBuffer('Vision audit log (${list.length} newest entries)\n\n');
    for (final e in list) {
      b.writeln(e.line);
    }
    return b.toString().trimRight();
  }

  Future<void> clear() async {
    entries.clear();
    await _persist();
  }
}
