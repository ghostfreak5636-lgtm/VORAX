import 'package:shared_preferences/shared_preferences.dart';

import 'memory_engine.dart';
import 'personalization.dart';

// WHAT VISION KNOWS: one block, built the same way for every prompt.
// Sources: the old memory notes, the approved long-term memories, and the owner profile.
// Private memories are deliberately left out: a private fact stays on the phone, and a
// prompt may be routed to a cloud model, so it must not travel in one.

class ContextBuilder {
  static const int defaultMaxChars = 1800;

  static Future<String> _legacyNotes() async {
    try {
      final p = await SharedPreferences.getInstance();
      if (!(p.getBool('memoryOn') ?? true)) return '';
      return (p.getString('memoryNotes') ?? '').trim();
    } catch (_) {
      return '';
    }
  }

  static Future<String> block({int maxChars = defaultMaxChars, bool legacy = true}) async {
    final parts = <String>[];
    final legacyText = await _legacyNotes();
    if (legacy && legacyText.isNotEmpty) parts.add(legacyText);
    final known = legacyText.toLowerCase();

    final facts = <String>[];
    final seen = <String>{};
    try {
      final mem = MemoryEngine();
      await mem.load();
      for (final m in mem.active) {
        if (!m.approved || m.private) continue;
        final text = m.text.trim();
        if (text.isEmpty) continue;
        final low = text.toLowerCase();
        if (seen.contains(low) || known.contains(low)) continue; // already in the old notes
        seen.add(low);
        facts.add('- $text');
        if (facts.length >= 40) break;
      }
    } catch (_) {}
    if (facts.isNotEmpty) parts.add(facts.join('\n'));

    try {
      final p = await Personalizer.load();
      final prof = p.profile;
      final lines = <String>[];
      if (prof.name.trim().isNotEmpty) lines.add('Name: ${prof.name.trim()}');
      if (prof.goals.isNotEmpty) lines.add('Goals: ${prof.goals.take(6).join('; ')}');
      final projects = prof.activeProjects.take(5).map((x) => x.name).toList();
      if (projects.isNotEmpty) lines.add('Active projects: ${projects.join(', ')}');
      if (lines.isNotEmpty) parts.add(lines.join('\n'));
    } catch (_) {}

    if (parts.isEmpty) return '';
    var body = parts.join('\n');
    if (body.length > maxChars) body = body.substring(0, maxChars).trimRight();
    return '\n\n--- What you already know about this user (from memory and their profile; use it naturally, only when relevant, never recite it) ---\n$body\n--- end ---';
  }

  // "remember that I use a Samsung" → "I use a Samsung". Only an explicit instruction counts,
  // so a passing mention is never silently turned into a permanent memory.
  static const List<String> _triggers = [
    'remember that ',
    'remember: ',
    'remember, ',
    'remember ',
    'please remember that ',
    'please remember ',
    'note that ',
    'keep in mind that ',
    'keep in mind ',
    "don't forget that ",
    'do not forget that ',
    'save this: ',
  ];

  static String? rememberRequest(String userText) {
    final text = userText.trim();
    if (text.isEmpty) return null;
    final low = text.toLowerCase();
    for (final trigger in _triggers) {
      if (!low.startsWith(trigger)) continue;
      var fact = text.substring(trigger.length).trim();
      // "remember that ..." also matches the shorter "remember " trigger, so a bare
      // "that"/"this"/"it" must be dropped before deciding the instruction is empty.
      fact = fact.replaceFirst(RegExp(r'^(that|this|it|me)\b\s*', caseSensitive: false), '').trim();
      if (fact.endsWith('?') || fact.endsWith('!')) fact = fact.substring(0, fact.length - 1).trim();
      if (fact.length < 3 || fact.length > 400) return null;
      return fact;
    }
    return null;
  }
}
