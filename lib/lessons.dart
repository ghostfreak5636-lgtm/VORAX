import 'dart:convert';

// LESSONS: what Auto-fix learned from real build errors, kept in lessons.json in the repo.
// Every lesson has EVIDENCE (the compiler error, the lines that were wrong and the lines that fixed them) and, when
// it could be proven, a PATTERN that matches the wrong code. The pattern is only kept if it matched the broken lines
// and matches nothing in the repaired code, so it is a real check and not a guess. Before a self-update is shown to
// you, its new code is checked against these patterns, and one retry is made if it repeats an old mistake.
// Only the Auto-fix workflow writes lessons.json (it is a locked file for the self-update AI).

class Lesson {
  final String id, date, code, error, file, rule, pattern, status;
  final List<String> removed, added;
  Lesson(this.id, this.date, this.code, this.error, this.file, this.rule, this.pattern, this.status, this.removed, this.added);

  factory Lesson.fromJson(Map m) {
    List<String> l(dynamic v) => v is List ? v.map((e) => e.toString()).toList() : <String>[];
    String s(String k) => (m[k] ?? '').toString();
    return Lesson(s('id'), s('date'), s('code'), s('error'), s('file'), s('rule'), s('pattern'), s('status'), l(m['removed']), l(m['added']));
  }
}

List<Lesson> parseLessons(String json) {
  try {
    final j = jsonDecode(json);
    final list = j is Map ? j['lessons'] : j;
    if (list is! List) return [];
    final out = <Lesson>[];
    for (final e in list) {
      if (e is Map) {
        final l = Lesson.fromJson(e);
        if (l.rule.trim().isNotEmpty) out.add(l);
      }
    }
    return out;
  } catch (_) {
    return [];
  }
}

Set<String> _words(String t) => RegExp(r'[a-z0-9_]{4,}').allMatches(t.toLowerCase()).map((m) => m.group(0)!).toSet();

// The lessons to show the AI for this request: the ones that share words with it first, then the newest.
String lessonsBlock(List<Lesson> all, String request, {int max = 10}) {
  if (all.isEmpty) return '';
  final req = _words(request);
  final scored = <MapEntry<Lesson, int>>[];
  for (var i = 0; i < all.length; i++) {
    final l = all[i];
    final w = _words('${l.rule} ${l.error} ${l.file} ${l.code}');
    scored.add(MapEntry(l, w.intersection(req).length * 1000 + i));
  }
  scored.sort((a, b) => b.value.compareTo(a.value));
  final b = StringBuffer('RULES LEARNED FROM PAST BUILD ERRORS (each one really happened in this repo; do not repeat them):\n');
  for (final e in scored.take(max)) {
    b.writeln('- ${e.key.rule} (${e.key.code} in ${e.key.file}, ${e.key.date})');
  }
  return b.toString();
}

// Lines of NEW code that repeat a known mistake. Patterns come from the repo, so a bad one must never crash the app.
List<String> lessonViolations(String newText, List<Lesson> lessons) {
  final out = <String>[];
  final lines = newText.split('\n');
  for (final l in lessons) {
    if (l.pattern.trim().isEmpty) continue;
    RegExp rx;
    try {
      rx = RegExp(l.pattern);
    } catch (_) {
      continue;
    }
    for (final line in lines) {
      if (rx.hasMatch(line)) {
        out.add('${l.rule} (lesson ${l.id}) in: ${line.trim()}');
        break;
      }
    }
  }
  return out;
}
