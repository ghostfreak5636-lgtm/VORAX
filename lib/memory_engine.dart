import 'dart:convert';
import 'dart:math' as math;

import 'package:shared_preferences/shared_preferences.dart';

import 'safety.dart' show redact;

// MEMORY: long-term recall with real retrieval, instead of one long string of facts.
// Storage is behind MemoryBackend so the app can use SQLite (lib/memory_sqlite.dart) while these
// rules stay testable without a plugin. Retrieval uses a local hashing embedding (no network,
// no model download) plus a small synonym table, so "laptop" finds "computer".
//
// Privacy: items can be private (never exported, never synced), secrets are redacted on the way
// in, and nothing is recalled unless the owner approved it or it came from the owner directly.

enum MemoryKind { fact, preference, goal, project, event, note }

MemoryKind memoryKindFrom(String s) {
  for (final k in MemoryKind.values) {
    if (k.name == s) return k;
  }
  return MemoryKind.fact;
}

class MemoryItem {
  final String id;
  String text;
  MemoryKind kind;
  int created;
  int updated;
  double importance; // 0..1
  bool approved; // the owner confirmed it
  bool private; // stays on this phone
  bool active; // false once superseded by a newer item
  String source;
  String? supersedes;

  MemoryItem({
    required this.id,
    required this.text,
    this.kind = MemoryKind.fact,
    required this.created,
    int? updated,
    this.importance = 0.5,
    this.approved = false,
    this.private = false,
    this.active = true,
    this.source = '',
    this.supersedes,
  }) : updated = updated ?? created;

  Map<String, dynamic> toJson() => {
        'id': id,
        'text': text,
        'kind': kind.name,
        'created': created,
        'updated': updated,
        'importance': importance,
        'approved': approved,
        'private': private,
        'active': active,
        'source': source,
        'supersedes': supersedes,
      };

  static MemoryItem fromJson(Map<String, dynamic> j) => MemoryItem(
        id: (j['id'] ?? '').toString(),
        text: (j['text'] ?? '').toString(),
        kind: memoryKindFrom((j['kind'] ?? '').toString()),
        created: (j['created'] as num?)?.toInt() ?? 0,
        updated: (j['updated'] as num?)?.toInt(),
        importance: (j['importance'] as num?)?.toDouble() ?? 0.5,
        approved: j['approved'] == true,
        private: j['private'] == true,
        active: j['active'] != false,
        source: (j['source'] ?? '').toString(),
        supersedes: j['supersedes']?.toString(),
      );

  MemoryItem copy() => MemoryItem.fromJson(toJson());
}

// Local embedding: feature hashing over words and word pairs, with a tiny synonym expansion.
// Deterministic, offline, no dependency, and good enough to rank a personal memory list.
class LocalEmbedder {
  final int dims;
  const LocalEmbedder({this.dims = 256});

  static const Map<String, String> _synonyms = {
    'laptop': 'computer',
    'pc': 'computer',
    'desktop': 'computer',
    'phone': 'mobile',
    'handset': 'mobile',
    'car': 'vehicle',
    'auto': 'vehicle',
    'job': 'work',
    'career': 'work',
    'wife': 'spouse',
    'husband': 'spouse',
    'partner': 'spouse',
    'kid': 'child',
    'kids': 'child',
    'son': 'child',
    'daughter': 'child',
    'sick': 'ill',
    'ill': 'sick',
    'doctor': 'medical',
    'hospital': 'medical',
    'exam': 'study',
    'school': 'study',
    'code': 'programming',
    'coding': 'programming',
    'programmer': 'programming',
    'budget': 'money',
    'salary': 'money',
    'cost': 'money',
  };

  static List<String> tokens(String text) {
    final out = <String>[];
    for (final m in RegExp(r"[a-zA-Z0-9']{2,}").allMatches(text.toLowerCase())) {
      var w = m.group(0)!;
      if (w.endsWith("'s")) w = w.substring(0, w.length - 2);
      if (w.length < 2) continue;
      out.add(_synonyms[w] ?? w);
    }
    return out;
  }

  List<double> embed(String text) {
    final v = List<double>.filled(dims, 0);
    final t = tokens(text);
    for (var i = 0; i < t.length; i++) {
      _bump(v, t[i], 1.0);
      if (i + 1 < t.length) _bump(v, '${t[i]}_${t[i + 1]}', 0.6);
    }
    final norm = math.sqrt(v.fold<double>(0, (a, b) => a + b * b));
    if (norm > 0) {
      for (var i = 0; i < v.length; i++) {
        v[i] /= norm;
      }
    }
    return v;
  }

  void _bump(List<double> v, String token, double weight) {
    var h = 2166136261;
    for (final c in token.codeUnits) {
      h ^= c;
      h = (h * 16777619) & 0x7fffffff;
    }
    final sign = (h & 1) == 0 ? 1.0 : -1.0;
    v[h % dims] += sign * weight;
  }

  static double cosine(List<double> a, List<double> b) {
    final n = a.length < b.length ? a.length : b.length;
    var dot = 0.0, na = 0.0, nb = 0.0;
    for (var i = 0; i < n; i++) {
      dot += a[i] * b[i];
      na += a[i] * a[i];
      nb += b[i] * b[i];
    }
    if (na == 0 || nb == 0) return 0;
    return dot / (math.sqrt(na) * math.sqrt(nb));
  }
}

class MemoryHit {
  final MemoryItem item;
  final double score;
  final double similarity;
  const MemoryHit(this.item, this.score, this.similarity);
}

class MemoryConflict {
  final MemoryItem a;
  final MemoryItem b;
  final double similarity;
  final String reason;
  const MemoryConflict(this.a, this.b, this.similarity, this.reason);
  String get describe => '${a.text} ⇄ ${b.text}';
}

abstract class MemoryBackend {
  Future<List<MemoryItem>> load();
  Future<void> save(List<MemoryItem> items);
}

// Default backend. Small lists only; the app uses SQLite when the plugin is available.
class PrefsMemoryBackend implements MemoryBackend {
  static const String key = 'memory_items_v1';
  const PrefsMemoryBackend();

  @override
  Future<List<MemoryItem>> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(key);
      if (raw == null || raw.isEmpty) return [];
      return [
        for (final e in (jsonDecode(raw) as List)) MemoryItem.fromJson(Map<String, dynamic>.from(e as Map)),
      ];
    } catch (_) {
      return [];
    }
  }

  @override
  Future<void> save(List<MemoryItem> items) async {
    final p = await SharedPreferences.getInstance();
    await p.setString(key, jsonEncode([for (final i in items) i.toJson()]));
  }
}

class MemoryEngine {
  final MemoryBackend backend;
  final LocalEmbedder embedder;
  final List<MemoryItem> items = [];
  final Map<String, List<double>> _vectors = {};

  MemoryEngine({MemoryBackend? backend, this.embedder = const LocalEmbedder()})
      : backend = backend ?? const PrefsMemoryBackend();

  Future<void> load() async {
    items
      ..clear()
      ..addAll(await backend.load());
    _vectors.clear();
    for (final i in items) {
      _vectors[i.id] = embedder.embed(i.text);
    }
  }

  Future<void> _persist() => backend.save(items);

  List<MemoryItem> get active => items.where((i) => i.active).toList();

  // ---------------------------------------------------------------- writing
  // A secret never becomes a memory: redact() runs before anything is stored.
  Future<MemoryItem?> add(
    String text, {
    MemoryKind kind = MemoryKind.fact,
    bool approved = false,
    bool private = false,
    String source = 'owner',
    double importance = 0.5,
  }) async {
    final clean = redact(text).trim();
    if (clean.length < 3) return null;
    final existing = items.where((i) => i.active && i.text.toLowerCase() == clean.toLowerCase()).toList();
    if (existing.isNotEmpty) {
      existing.first.updated = DateTime.now().millisecondsSinceEpoch;
      await _persist();
      return existing.first;
    }
    final item = MemoryItem(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      text: clean,
      kind: kind,
      created: DateTime.now().millisecondsSinceEpoch,
      approved: approved,
      private: private,
      source: source,
      importance: importance.clamp(0.0, 1.0),
    );
    items.add(item);
    _vectors[item.id] = embedder.embed(item.text);
    await _persist();
    return item;
  }

  // A newer statement replaces an older one without deleting the history.
  Future<MemoryItem?> supersede(String oldId, String newText, {MemoryKind? kind, bool approved = false}) async {
    final old = byId(oldId);
    if (old == null) return null;
    final clean = redact(newText).trim();
    if (clean.isEmpty) return null;
    final item = MemoryItem(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      text: clean,
      kind: kind ?? old.kind,
      created: DateTime.now().millisecondsSinceEpoch,
      approved: approved,
      private: old.private,
      source: 'owner',
      supersedes: old.id,
    );
    old.active = false;
    old.updated = item.created;
    items.add(item);
    _vectors[item.id] = embedder.embed(item.text);
    await _persist();
    return item;
  }

  Future<bool> forget(String id) async {
    final i = byId(id);
    if (i == null) return false;
    items.remove(i);
    _vectors.remove(id);
    await _persist();
    return true;
  }

  Future<bool> approve(String id, {bool isPrivate = false}) async {
    final i = byId(id);
    if (i == null) return false;
    i.approved = true;
    i.private = isPrivate;
    i.updated = DateTime.now().millisecondsSinceEpoch;
    await _persist();
    return true;
  }

  MemoryItem? byId(String id) {
    for (final i in items) {
      if (i.id == id) return i;
    }
    return null;
  }

  // ---------------------------------------------------------------- retrieval
  // Relevance = similarity × importance × recency, with an approval boost. Unapproved items
  // are only recalled when the caller explicitly allows drafts.
  // Cosine alone punishes a short question that shares one meaningful word with a long memory.
  // Mixing in word overlap keeps recall usable while ranking still decides the order.
  static double similarityScore(String query, String text, List<double> qv, List<double> tv) {
    final qs = LocalEmbedder.tokens(query).toSet();
    final ts = LocalEmbedder.tokens(text).toSet();
    var jaccard = 0.0;
    if (qs.isNotEmpty && ts.isNotEmpty) {
      final shared = qs.intersection(ts).length;
      jaccard = shared / qs.union(ts).length;
    }
    return LocalEmbedder.cosine(qv, tv) * 0.8 + jaccard * 0.2;
  }

  List<MemoryHit> search(
    String query, {
    int top = 5,
    double minSimilarity = 0.08,
    bool includeDrafts = false,
    bool includePrivate = true,
    int? nowMs,
  }) {
    final q = embedder.embed(query);
    if (q.every((x) => x == 0)) return [];
    final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final hits = <MemoryHit>[];
    for (final i in active) {
      if (!includeDrafts && !i.approved && i.source != 'owner') continue;
      if (!includePrivate && i.private) continue;
      final v = _vectors[i.id] ?? embedder.embed(i.text);
      final sim = similarityScore(query, i.text, q, v);
      if (sim < minSimilarity) continue;
      final ageDays = ((now - i.updated) / Duration.millisecondsPerDay).clamp(0, 3650);
      final recency = 1.0 / (1.0 + ageDays / 180.0);
      final boost = i.approved ? 1.15 : 1.0;
      hits.add(MemoryHit(i, sim * (0.5 + 0.5 * i.importance) * recency * boost, sim));
    }
    hits.sort((a, b) => b.score.compareTo(a.score));
    return hits.take(top).toList();
  }

  String promptBlock(String query, {int top = 4, int maxChars = 900, bool includePrivate = true}) {
    final hits = search(query, top: top, includePrivate: includePrivate);
    if (hits.isEmpty) return '';
    final b = StringBuffer();
    for (final h in hits) {
      final line = '- ${h.item.text}';
      if (b.length + line.length > maxChars) break;
      b.writeln(line);
    }
    final s = b.toString().trimRight();
    return s.isEmpty ? '' : '\n\nWhat you remember about the owner (use only when relevant):\n$s';
  }

  // ---------------------------------------------------------------- conflicts
  // Two active memories that say almost the same thing with different text are a conflict the
  // owner must settle; the engine never picks silently.
  List<MemoryConflict> conflicts({double threshold = 0.86}) {
    final list = active;
    final out = <MemoryConflict>[];
    for (var i = 0; i < list.length; i++) {
      for (var j = i + 1; j < list.length; j++) {
        final a = list[i], b = list[j];
        if (a.kind != b.kind) continue;
        if (a.text.toLowerCase().trim() == b.text.toLowerCase().trim()) continue;
        final sim = LocalEmbedder.cosine(_vectors[a.id] ?? embedder.embed(a.text), _vectors[b.id] ?? embedder.embed(b.text));
        if (sim >= threshold) {
          out.add(MemoryConflict(a, b, sim, 'almost the same memory, different text'));
        }
      }
    }
    return out;
  }

  Future<void> resolveConflict(String winnerId, String loserId) async {
    final w = byId(winnerId), l = byId(loserId);
    if (w == null || l == null) return;
    l.active = false;
    l.updated = DateTime.now().millisecondsSinceEpoch;
    w.updated = l.updated;
    await _persist();
  }

  // ---------------------------------------------------------------- sync
  // Private memories are never exported. Merge is last-writer-wins by updated time, and every
  // replacement is reported so the owner can see what the other device changed.
  Map<String, dynamic> exportForSync({int? sinceMs}) {
    final list = items.where((i) => !i.private).where((i) => sinceMs == null || i.updated > sinceMs).toList();
    return {
      'version': 1,
      'exported': DateTime.now().millisecondsSinceEpoch,
      'items': [for (final i in list) i.toJson()],
    };
  }

  SyncResult merge(Map<String, dynamic> bundle) {
    final incoming = [
      for (final e in (bundle['items'] as List? ?? const [])) MemoryItem.fromJson(Map<String, dynamic>.from(e as Map)),
    ];
    var added = 0, updated = 0, skipped = 0;
    final conflicts = <String>[];
    for (final inc in incoming) {
      if (inc.private) {
        skipped++;
        continue; // a private item must never arrive from another device
      }
      final mine = byId(inc.id);
      if (mine == null) {
        items.add(inc);
        _vectors[inc.id] = embedder.embed(inc.text);
        added++;
        continue;
      }
      if (inc.updated > mine.updated) {
        if (mine.text != inc.text) conflicts.add('${mine.text} -> ${inc.text}');
        mine.text = inc.text;
        mine.kind = inc.kind;
        mine.updated = inc.updated;
        mine.active = inc.active;
        mine.importance = inc.importance;
        _vectors[inc.id] = embedder.embed(inc.text);
        updated++;
      } else {
        skipped++;
      }
    }
    return SyncResult(added: added, updated: updated, skipped: skipped, conflicts: conflicts);
  }

  // ---------------------------------------------------------------- migration
  // The old memory was one string of "- fact" lines. Migration is verified before the app
  // switches over: every fact must be found again, or the result is not verified.
  Future<MigrationReport> migrateLegacyNotes(String legacy) async {
    final facts = legacy
        .split('\n')
        .map((l) => l.trim().replaceFirst(RegExp(r'^[-*]\s*'), ''))
        .where((l) => l.length >= 3)
        .toList();
    for (final f in facts) {
      await add(f, kind: MemoryKind.fact, approved: true, source: 'owner');
    }
    final missing = facts.where((f) => !items.any((i) => i.text.toLowerCase() == f.toLowerCase())).toList();
    return MigrationReport(found: facts.length, migrated: facts.length - missing.length, missing: missing);
  }

  String stats() {
    final a = active;
    final privateCount = a.where((i) => i.private).length;
    final drafts = a.where((i) => !i.approved && i.source != 'owner').length;
    return '${a.length} memories (${a.where((i) => i.kind == MemoryKind.fact).length} facts, '
        '${a.where((i) => i.kind == MemoryKind.preference).length} preferences, '
        '${a.where((i) => i.kind == MemoryKind.goal).length} goals), $privateCount private, $drafts awaiting approval';
  }
}

class SyncResult {
  final int added;
  final int updated;
  final int skipped;
  final List<String> conflicts;
  const SyncResult({required this.added, required this.updated, required this.skipped, required this.conflicts});
  String get summary => '$added added, $updated updated, $skipped kept local${conflicts.isEmpty ? '' : ', ${conflicts.length} changed by the other device'}';
}

class MigrationReport {
  final int found;
  final int migrated;
  final List<String> missing;
  const MigrationReport({required this.found, required this.migrated, required this.missing});
  bool get verified => missing.isEmpty && migrated == found;
  String get summary => verified
      ? 'Migration verified: all $found facts are in the new memory.'
      : 'Migration NOT verified: ${missing.length} of $found facts are missing. Keep the old memory.';
}
