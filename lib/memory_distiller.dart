import 'dart:convert';

import 'memory_engine.dart';

// MEMORY THAT DISTILS ITSELF.
// After a conversation, the model is asked for the durable facts in it. Every fact arrives as a
// draft: it is shown in the Memory tab and it is used only after the owner approves it.
// Nothing here talks to a provider; the caller does that, so the parsing can be tested.

class Distilled {
  final String text;
  final MemoryKind kind;
  final double importance;
  const Distilled(this.text, {this.kind = MemoryKind.fact, this.importance = 0.5});
}

class MemoryDistiller {
  static const int maxFacts = 6;
  static const int minChars = 8;
  static const int maxChars = 240;

  // What the model is told. The existing memories are included so it stops repeating them,
  // and the shape is fixed so the answer can be read without guessing.
  static String prompt(Iterable<String> known) {
    final list = known.where((s) => s.trim().isNotEmpty).take(40).map((s) => '- $s').join('\n');
    return 'You read one exchange between the owner and their assistant and list the facts worth '
        'remembering long term: who they are, what they prefer, what they are building, decisions they made, '
        'and recurring context. Ignore small talk, questions, anything the assistant said about itself, and '
        'anything the owner did not actually state.\n\n'
        'Already known (do not repeat):\n${list.isEmpty ? '(nothing yet)' : list}\n\n'
        'Answer with JSON only: {"facts":[{"text":"one short fact in the owner\'s own terms","kind":"fact|preference|project|goal|event|note","importance":0.0}]}\n'
        'At most $maxFacts facts. Each fact one sentence, under $maxChars characters. '
        'If there is nothing durable, answer {"facts":[]}.';
  }

  // One extra provider call per message is real money, so only an exchange that could carry a
  // durable fact is distilled: the owner talking about themselves, at some length.
  static bool worthDistilling(String userText) {
    final t = userText.trim();
    if (t.length < 40) return false;
    if (t.endsWith('?')) return false;
    return RegExp(r"\b(i|i'm|i've|my|mine|we|our)\b", caseSensitive: false).hasMatch(t);
  }

  static String exchange(String userText, String replyText) {
    final reply = replyText.length > 1500 ? replyText.substring(0, 1500) : replyText;
    return 'OWNER: $userText\n\nASSISTANT: $reply';
  }

  // Reads a model answer. Anything that is not a usable fact is dropped, not repaired:
  // a memory that was never said is worse than a missing one.
  static List<Distilled> parse(String reply) {
    final raw = _jsonBlock(reply);
    if (raw == null) return const [];
    dynamic decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return const [];
    }
    if (decoded is! Map) return const [];
    final facts = decoded['facts'];
    if (facts is! List) return const [];
    final out = <Distilled>[];
    final seen = <String>{};
    for (final f in facts) {
      String text;
      String kindName = 'fact';
      double importance = 0.5;
      if (f is String) {
        text = f;
      } else if (f is Map) {
        text = (f['text'] ?? '').toString();
        kindName = (f['kind'] ?? 'fact').toString();
        final imp = f['importance'];
        if (imp is num) importance = imp.toDouble();
      } else {
        continue;
      }
      final clean = _tidy(text);
      if (clean == null) continue;
      final low = clean.toLowerCase();
      if (seen.contains(low)) continue;
      seen.add(low);
      out.add(Distilled(clean, kind: _kind(kindName), importance: importance.clamp(0.0, 1.0)));
      if (out.length >= maxFacts) break;
    }
    return out;
  }

  static MemoryKind _kind(String s) {
    switch (s.trim().toLowerCase()) {
      case 'preference':
        return MemoryKind.preference;
      case 'project':
        return MemoryKind.project;
      case 'decision':
        return MemoryKind.event; // a decision is an event with a date, not a trait
      default:
        return MemoryKind.fact;
    }
  }

  static String? _tidy(String text) {
    var t = text.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (t.startsWith('- ') || t.startsWith('* ')) t = t.substring(2).trim();
    if (t.length < minChars || t.length > maxChars) return null;
    if (t.endsWith('?')) return null; // a question is not a fact
    if (RegExp(r'^(the assistant|i |you )\b', caseSensitive: false).hasMatch(t)) return null; // not about the owner
    return t;
  }

  // Saves the drafts and reports how many are new. A fact already known, active, or waiting for
  // approval is not added twice.
  static Future<int> save(MemoryEngine engine, Iterable<Distilled> facts, {String source = 'distiller'}) async {
    var added = 0;
    for (final f in facts) {
      final low = f.text.toLowerCase();
      final exists = engine.items.any((i) => i.active && i.text.toLowerCase() == low);
      if (exists) continue;
      final item = await engine.add(f.text, kind: f.kind, approved: false, source: source, importance: f.importance);
      if (item != null) added++;
    }
    return added;
  }

  static int waiting(MemoryEngine engine) => engine.items.where((i) => i.active && !i.approved).length;

  static String? _jsonBlock(String reply) {
    final text = reply.trim();
    if (text.isEmpty) return null;
    final fenced = RegExp(r'```(?:json)?\s*([\s\S]*?)```').firstMatch(text);
    final body = fenced != null ? fenced.group(1)!.trim() : text;
    final start = body.indexOf('{');
    if (start < 0) return null;
    var depth = 0;
    var inString = false;
    var escaped = false;
    for (var i = start; i < body.length; i++) {
      final c = body[i];
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (c == r'\') {
          escaped = true;
        } else if (c == '"') {
          inString = false;
        }
        continue;
      }
      if (c == '"') {
        inString = true;
      } else if (c == '{') {
        depth++;
      } else if (c == '}') {
        depth--;
        if (depth == 0) return body.substring(start, i + 1);
      }
    }
    return null;
  }
}
