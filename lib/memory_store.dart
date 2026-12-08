import 'dart:convert';
import 'package:archive/archive.dart';
import 'package:shared_preferences/shared_preferences.dart';

// ONE memory and ONE file shelf for the whole app (chat, Playground, Workshop, calls).
class MemoryStore {
  static Future<String> notes() async {
    try {
      final p = await SharedPreferences.getInstance();
      if (!(p.getBool('memoryOn') ?? true)) return '';
      return (p.getString('memoryNotes') ?? '').trim();
    } catch (_) {
      return '';
    }
  }

  // A short block to add to any system prompt.
  static Future<String> block({int maxChars = 1200}) async {
    final n = await notes();
    if (n.isEmpty) return '';
    final t = n.length > maxChars ? n.substring(0, maxChars) : n;
    return '\n\nWhat you know about the user (use naturally, only when relevant):\n$t';
  }

  static Future<void> remember(String fact) async {
    final f = fact.trim();
    if (f.isEmpty) return;
    try {
      final p = await SharedPreferences.getInstance();
      var n = (p.getString('memoryNotes') ?? '').trim();
      if (n.toLowerCase().contains(f.toLowerCase())) return;
      n = n.isEmpty ? '- $f' : '$n\n- $f';
      if (n.length > 4000) n = n.substring(n.length - 4000);
      await p.setString('memoryNotes', n);
    } catch (_) {}
  }

  // "remember that I ..." typed by the user is saved straight away, no AI call needed.
  static String? detect(String text) {
    final m = RegExp(r"^\s*(?:please\s+)?(?:remember|don't forget|do not forget|note)\s+(?:that\s+)?(.{4,300})$", caseSensitive: false, dotAll: true).firstMatch(text);
    return m?.group(1)?.trim();
  }

  // ------------------------------------------------------------ file shelf
  static Future<List<Map<String, dynamic>>> files() async {
    try {
      final p = await SharedPreferences.getInstance();
      final s = p.getString('library_v1');
      if (s == null) return [];
      return (jsonDecode(s) as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> saveFiles(List<Map<String, dynamic>> l) async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString('library_v1', jsonEncode(l));
    } catch (_) {}
  }

  static String _xml(String x) => x
      .replaceAll(RegExp(r'</w:p>|</a:p>|<w:br[^>]*>|</row>'), '\n')
      .replaceAll(RegExp(r'</w:tc>|</c>'), ' | ')
      .replaceAll(RegExp(r'<[^>]+>'), '')
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll(RegExp(r'[ \t]+\n'), '\n')
      .replaceAll(RegExp(r'\n{3,}'), '\n\n');

  // Turns a picked file into plain text. Returns null with a reason when it cannot.
  static (String?, String) read(String name, List<int> bytes) {
    final n = name.toLowerCase();
    try {
      if (n.endsWith('.pdf')) return (null, 'PDFs cannot be read yet. Copy the text out of the PDF, or take a screenshot and attach it in the chat.');
      if (n.endsWith('.docx') || n.endsWith('.xlsx') || n.endsWith('.pptx')) {
        final z = ZipDecoder().decodeBytes(bytes);
        final out = StringBuffer();
        final slides = <MapEntry<int, String>>[];
        for (final f in z.files) {
          if (!f.isFile) continue;
          final fn = f.name;
          String c() => utf8.decode(f.content as List<int>, allowMalformed: true);
          if (n.endsWith('.docx') && fn == 'word/document.xml') out.write(_xml(c()));
          if (n.endsWith('.xlsx') && fn == 'xl/sharedStrings.xml') out.write(_xml(c().replaceAll('</si>', '\n')));
          if (n.endsWith('.pptx') && RegExp(r'^ppt/slides/slide\d+\.xml$').hasMatch(fn)) {
            slides.add(MapEntry(int.parse(RegExp(r'\d+').firstMatch(fn.split('/').last)!.group(0)!), _xml(c())));
          }
        }
        slides.sort((a, b) => a.key.compareTo(b.key));
        for (final s in slides) {
          out.writeln('--- Slide ${s.key} ---\n${s.value}');
        }
        final t = out.toString().trim();
        if (t.isEmpty) return (null, 'No readable text found in that file.');
        return (t, n.endsWith('.xlsx') ? 'Read the text cells only (numbers and formulas are not included).' : '');
      }
      final t = utf8.decode(bytes, allowMalformed: true);
      if (t.contains('\u0000')) return (null, 'That looks like a binary file I cannot read.');
      return (t, '');
    } catch (e) {
      return (null, 'Could not open it: $e');
    }
  }

  static List<String> _chunks(String t) {
    final out = <String>[];
    var i = 0;
    while (i < t.length) {
      var e = i + 1400;
      if (e >= t.length) {
        out.add(t.substring(i));
        break;
      }
      final b = t.lastIndexOf('\n', e);
      if (b > i + 600) e = b;
      out.add(t.substring(i, e));
      i = e;
    }
    return out;
  }

  // The best passages from the shelf for a question (simple word matching, works offline).
  static Future<String> context(String question, {int top = 5}) async {
    final fs = await files();
    if (fs.isEmpty) return '';
    final words = RegExp(r'[a-z0-9]{3,}').allMatches(question.toLowerCase()).map((m) => m.group(0)!).toSet();
    if (words.isEmpty) return '';
    final scored = <MapEntry<double, String>>[];
    for (final f in fs) {
      final name = (f['name'] ?? '').toString();
      for (final c in _chunks((f['text'] ?? '').toString())) {
        final lc = c.toLowerCase();
        var s = 0.0;
        for (final w in words) {
          final hits = w.allMatches(lc).length;
          if (hits > 0) s += 1 + (hits > 3 ? 3 : hits - 1) * 0.3;
        }
        if (s > 0) scored.add(MapEntry(s, '[$name]\n$c'));
      }
    }
    scored.sort((a, b) => b.key.compareTo(a.key));
    return scored.take(top).map((e) => e.value).join('\n\n---\n\n');
  }
}
