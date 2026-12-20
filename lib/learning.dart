import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

// LEARNED NOTES: things the AI found on the internet. They are DRAFTS until you confirm them on the Evolution screen:
// a web page can be wrong or can contain instructions meant to trick an AI, so nothing from the web is trusted by itself.
// Every note keeps its source link and the date, because facts about models and APIs go out of date.
// Only confirmed notes are shown to the AI (in self-updates and in Repo Doctor).

class Note {
  final String id, text, source, date;
  String status; // draft or confirmed
  Note(this.id, this.text, this.source, this.date, this.status);
  Map<String, dynamic> toJson() => {'id': id, 'text': text, 'source': source, 'date': date, 'status': status};
}

String cleanNote(String s) {
  var t = s.replaceAll(RegExp(r'[\u0000-\u001F\u007F]'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
  if (t.length > 400) t = '${t.substring(0, 400)}...';
  return t;
}

bool validSource(String s) {
  final u = Uri.tryParse(s.trim());
  return u != null && (u.scheme == 'https' || u.scheme == 'http') && u.host.contains('.');
}

class Notes {
  static const _key = 'learn_v1';

  static Future<List<Note>> all() async {
    try {
      final p = await SharedPreferences.getInstance();
      final s = p.getString(_key);
      if (s == null) return [];
      return (jsonDecode(s) as List).map((e) => Note('${e['id']}', '${e['text']}', '${e['source']}', '${e['date']}', '${e['status']}')).toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> _save(List<Note> l) async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(_key, jsonEncode(l.map((e) => e.toJson()).toList()));
    } catch (_) {}
  }

  // What the chat tool learn_save calls. Returns a sentence for the AI.
  static Future<String> saveDraft(String text, String source) async {
    final t = cleanNote(text);
    if (t.length < 10) return 'error: the note is too short to be useful';
    if (!validSource(source)) return 'error: a note needs a source link (https://...) so it can be checked';
    final l = await all();
    if (l.any((n) => n.text == t)) return 'that note is already saved';
    final d = DateTime.now().toIso8601String().substring(0, 10);
    l.add(Note('n${DateTime.now().millisecondsSinceEpoch}', t, source.trim(), d, 'draft'));
    while (l.length > 60) {
      l.removeAt(0);
    }
    await _save(l);
    return 'saved as a DRAFT. It is not used until the user confirms it on the Evolution screen.';
  }

  static Future<void> setStatus(String id, String status) async {
    final l = await all();
    for (final n in l) {
      if (n.id == id) n.status = status;
    }
    await _save(l);
  }

  static Future<void> delete(String id) async {
    final l = await all();
    l.removeWhere((n) => n.id == id);
    await _save(l);
  }

  static Future<String> promptBlock() async {
    final l = (await all()).where((n) => n.status == 'confirmed').toList();
    if (l.isEmpty) return '';
    final b = StringBuffer('NOTES THE OWNER CONFIRMED (learned from the web; check the date, things change):\n');
    for (final n in l.reversed.take(8)) {
      b.writeln('- ${n.text} (source ${n.source}, ${n.date})');
    }
    return b.toString();
  }
}
