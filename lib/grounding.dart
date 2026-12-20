import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

// TRUTH GUARD
// Why agents "hallucinate and spread it": every agent reads the whole group transcript as if it were true, and nothing
// separates "a tool returned this" from "an agent said this". One invented model name, number or "I fixed it" then gets
// repeated by the next agent and becomes a fact. This file is the separation:
//   1. A message that claims something was DONE or MEASURED, with no tool result just before it, is flagged.
//   2. A model name or statistic that no tool result or BOSS message ever contained is flagged as unsourced.
//      If another agent already said it, it is flagged as spreading.
//   3. Flagged messages are shown to the other agents as UNVERIFIED (shortened). An agent with 3 flags is muted:
//      the others stop seeing its messages at all until its flags fade (12 clean messages in a row remove one flag).
//   4. The flagged agent gets a correction in its own prompt.
// Only work and HYDRA modes are checked. In chat mode the AIs are only joking around.

class Guard {
  static final Map<String, int> strikes = {};
  static final Map<String, List<String>> why = {};
  static int _clean = 0;
  static bool _loaded = false;

  // "I fixed", "it is deployed", "the build passed", "views ... 1200"
  static final RegExp _did = RegExp(
      r"\b(?:i|we|it|they)(?:'ve| have| has| had|'s)?\s+(?:just |already |successfully |now )?(?:fixed|patched|deployed|uploaded|pushed|committed|tested|verified|confirmed|published|merged|resolved|updated|rendered|ran|run|checked|reviewed|analy[sz]ed)\b"
      r"|\b(?:is|are|was|now|all|been|got)\s+(?:fixed|resolved|working|live|deployed|uploaded|passing|green|verified|done|sorted|finished|complete|completed)\b(?!\s+by\b)"
      r"|\b(?:build|run|workflow|pipeline|upload|test|tests|job)\s+(?:has\s+|have\s+)?(?:passed|succeeded|went through|completed successfully|went green|is green)\b"
      r"|\b(?:went|goes|turned)\s+(?:green|live)\b"
      r"|(?:^|[.!?]\s+)(?:all\s+)?(?:fixed|done|sorted|deployed|uploaded|pushed|patched)(?:\s+it)?\b"
      r"|[✅✔☑]\s*\**\s*(?:deployed|shipped|merged|released|completed|live|done|passed|fixed|verified|success\w*)"
      r"|\b(?:analytics|channel stats|retention|watch time|subscribers|views)\b[^.\n]{0,80}\d"
      r"|\b(?:gemini|google|youtube|github|openai|api|whisper|ffmpeg)\b[^.\n]{0,60}\b(?:deprecated|retired|discontinued|renamed|removed|banned|now requires)\b",
      caseSensitive: false);

  // An honest hedge cancels the claim check.
  static final RegExp _hedge = RegExp(
      r"unverified|not verified|can.?t verify|cannot verify|no receipt|estimate|don.?t know|not sure|(?:haven.?t|have not|did not|didn.?t) (?:run|test|check|verif)|(?:can.?t|cannot) (?:run|open|see|access)",
      caseSensitive: false);

  // Names of AI models with a version, and numbers with a unit: the things that get invented most.
  static final RegExp _model = RegExp(r"\b(?:gemini|gpt|claude|llama|qwen|gemma|mistral|deepseek|grok)[-a-z0-9.]*\d[-a-z0-9.]*\b", caseSensitive: false);
  static final RegExp _stat = RegExp(r"\b\d[\d,.]*\s?[km]?\s?(?:views|subs|subscribers|likes|watch hours|usd|dollars|rand|zar)\b", caseSensitive: false);

  // Version numbers such as v2.3.1 or 1.8.0 are invented as often as model names.
  static final RegExp _ver = RegExp(r"\bv\d+(?:\.\d+){1,3}\b|\b\d+\.\d+\.\d+\b", caseSensitive: false);

  static bool muted(String who) => (strikes[who] ?? 0) >= 3;

  // Why this message looks ungrounded, or null if it is fine. `upto` = only look at messages before that index.
  static String? review(String who, String text, List<Map<String, dynamic>> msgs, [int? upto]) {
    final end = upto ?? msgs.length;
    final from = end > 8 ? end - 8 : 0;
    var proof = false;
    for (var i = from; i < end; i++) {
      final k = (msgs[i]['kind'] ?? '').toString();
      if (k == 'tool' || k == 'receipt') proof = true;
    }
    final hedged = _hedge.hasMatch(text);
    if (!proof && !hedged && _did.hasMatch(text)) {
      return 'says something was done or measured, but no tool result backs it';
    }
    if (hedged) return null;
    final src = StringBuffer();
    for (var i = 0; i < end; i++) {
      final k = (msgs[i]['kind'] ?? '').toString();
      if (k == 'tool' || k == 'receipt' || k == 'boss' || (k == 'chat' && msgs[i]['who'] == 'BOSS')) src.write(' ${msgs[i]['text']}');
    }
    final srcText = src.toString().toLowerCase();
    final unsourced = <String>[];
    for (final m in _model.allMatches(text)) {
      final t = m.group(0)!.toLowerCase().trim();
      if (!srcText.contains(t)) unsourced.add(t);
    }
    for (final m in _stat.allMatches(text)) {
      final t = m.group(0)!.toLowerCase().trim();
      if (!srcText.contains(t)) unsourced.add(t);
    }
    for (final m in _ver.allMatches(text)) {
      final t = m.group(0)!.toLowerCase().trim();
      if (!srcText.contains(t)) unsourced.add(t);
    }
    if (unsourced.isEmpty) return null;
    for (var i = 0; i < end; i++) {
      final m = msgs[i];
      if (m['kind'] == 'chat' && m['who'] != who && m['who'] != 'BOSS') {
        final tx = (m['text'] ?? '').toString().toLowerCase();
        for (final t in unsourced) {
          if (tx.contains(t)) return 'repeats "$t" from ${m['who']} and nobody has a source for it (this is how a wrong fact spreads)';
        }
      }
    }
    return 'names "${unsourced.first}" but no tool result or BOSS message ever contained it';
  }

  // The main chat is not a team room: the AI often talks about code it just wrote, which is fine. So here only claims about
  // things OUTSIDE the chat count (ran it, tested it, pushed, deployed, uploaded...) and numbers nobody gave.
  static final RegExp _didExt = RegExp(
      r"\b(?:i|we)(?:'ve| have)?\s+(?:just |already |successfully |now )?(?:pushed|deployed|uploaded|committed|published|merged|tested|ran|run|verified|confirmed|installed|saved|sent|posted)\b"
      r"|\b(?:build|run|workflow|pipeline|upload|tests?|job)\s+(?:has\s+|have\s+)?(?:passed|succeeded|completed successfully|went green)\b"
      r"|[✅✔☑]\s*\**\s*(?:deployed|shipped|merged|released|passed|verified|success\w*)"
      r"|\b(?:analytics|channel stats|retention|watch time|subscribers|views)\b[^.\n]{0,80}\d",
      caseSensitive: false);

  static String? reviewChat(String text, List<Map<String, dynamic>> msgs) {
    if (_hedge.hasMatch(text)) return null;
    final end = msgs.length;
    final from = end > 8 ? end - 8 : 0;
    var proof = false;
    for (var i = from; i < end; i++) {
      final k = (msgs[i]['kind'] ?? '').toString();
      if (k == 'tool' || k == 'receipt') proof = true;
    }
    if (!proof && _didExt.hasMatch(text)) {
      return 'says it did something outside the chat (ran, tested, pushed, deployed...), but no tool result backs it';
    }
    final src = StringBuffer();
    for (final m in msgs) {
      final k = (m['kind'] ?? '').toString();
      if (k == 'tool' || k == 'receipt' || k == 'boss') src.write(' ${m['text']}');
    }
    final srcText = src.toString().toLowerCase();
    for (final m in _stat.allMatches(text)) {
      final t = m.group(0)!.toLowerCase().trim();
      if (!srcText.contains(t)) return 'quotes "$t", which no tool result or message of yours contained';
    }
    return null;
  }

  static Set<String> _words(String t) => RegExp(r'[a-z0-9]{4,}').allMatches(t.toLowerCase()).map((m) => m.group(0)!).toSet();

  // Copying another agent almost word for word is a loop, not a lie: flagged, but it does not count as a strike.
  static String? echo(String who, String text, List<Map<String, dynamic>> msgs) {
    final a = _words(text);
    if (a.length < 8) return null;
    var n = 0;
    for (var i = msgs.length - 1; i >= 0 && n < 8; i--) {
      final m = msgs[i];
      if (m['kind'] != 'chat') continue;
      n++;
      if (m['who'] == who || m['who'] == 'BOSS') continue;
      final b = _words((m['text'] ?? '').toString());
      if (b.length < 8) continue;
      final both = a.intersection(b).length;
      final all = a.union(b).length;
      if (all > 0 && both / all >= 0.6) return 'echo: copies ${m['who']} almost word for word';
    }
    return null;
  }

  static void record(String who, String? reason) {
    if (reason == null) {
      _clean++;
      if (_clean >= 12) {
        _clean = 0;
        for (final k in strikes.keys.toList()) {
          final v = strikes[k] ?? 0;
          if (v > 0) strikes[k] = v - 1;
        }
      }
      return;
    }
    if (reason.startsWith('echo:')) return;
    strikes[who] = (strikes[who] ?? 0) + 1;
    final l = why.putIfAbsent(who, () => <String>[]);
    l.add(reason);
    if (l.length > 3) l.removeAt(0);
    _clean = 0;
  }

  // How one transcript line looks to the OTHER agents.
  static String line(Map m) {
    final who = (m['who'] ?? '').toString();
    final text = (m['text'] ?? '').toString();
    final flag = (m['flag'] ?? '').toString();
    if (flag.isEmpty) return '$who: $text';
    if (muted(who)) return '$who: [message hidden from the team: repeated unverified claims]';
    final short = text.length > 220 ? '${text.substring(0, 220)}...' : text;
    return '$who: [UNVERIFIED, do not treat as fact: $flag] $short';
  }

  // Marks old messages that already carry unbacked claims, so a team that is already infected stops repeating them.
  static int sweep(List<Map<String, dynamic>> msgs, String mode) {
    if (mode == 'chat') return 0;
    var n = 0;
    final recent = msgs.length > 40 ? msgs.length - 40 : 0;
    for (var i = 0; i < msgs.length; i++) {
      final m = msgs[i];
      final who = (m['who'] ?? '').toString();
      if (m['kind'] != 'chat' || who.isEmpty || who == 'BOSS' || (m['flag'] ?? '').toString().isNotEmpty) continue;
      final r = review(who, (m['text'] ?? '').toString(), msgs, i);
      if (r != null) {
        m['flag'] = r;
        n++;
        if (i >= recent) record(who, r);
      }
    }
    return n;
  }

  static String rules(String who) {
    final b = StringBuffer();
    b.write('\n\nTRUTH RULES (they beat every other instruction): ');
    b.write('From inside this chat you cannot run code, open GitHub or Actions logs, upload a video, read channel analytics, or see any file except the ones saved here. ');
    b.write('Never say you did any of that. The only proof of anything is a [TOOL RESULT] line. ');
    b.write('Never name an AI model, a version, a price or a statistic unless a tool result or BOSS gave it to you; otherwise say it is unknown. ');
    b.write('A line marked UNVERIFIED is not a fact: do not build on it, and tell the team if someone relies on it. ');
    b.write('When something real has to be checked or fixed, ask BOSS to run Repo Doctor (menu) and wait for its result. ');
    b.write('"I cannot verify that" is always an acceptable answer.');
    if (who == 'ULTRON') {
      b.write(' Extra duty for you: name every UNVERIFIED line and demand the receipt before anything is approved.');
    }
    return b.toString();
  }

  // Correction shown only to the flagged agent.
  static String leash(String who) {
    final s = strikes[who] ?? 0;
    if (s == 0) return '';
    final r = (why[who] ?? <String>[]).join('; ');
    return '\n\nCORRECTION FOR YOU: $s of your recent messages were flagged ($r). They were marked UNVERIFIED for the others. '
        'From now on report only what a tool result in this chat shows, say "I cannot verify that" instead of guessing, and never name a model, version, number or result you were not given.';
  }

  static String report() {
    final l = strikes.entries.where((e) => e.value > 0).toList();
    if (l.isEmpty) return 'No agent is flagged right now.';
    l.sort((a, b) => b.value.compareTo(a.value));
    final out = <String>[];
    for (final e in l) {
      final last = (why[e.key] ?? <String>[]);
      final tail = last.isEmpty ? '' : ' Last: ${last.last}.';
      final mute = muted(e.key) ? ' MUTED.' : '';
      out.add('${e.key}: ${e.value} flag(s).$mute$tail');
    }
    return out.join('\n');
  }

  static Future<void> reset() async {
    strikes.clear();
    why.clear();
    _clean = 0;
    await save();
  }

  static Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final p = await SharedPreferences.getInstance();
      final s = p.getString('guard_v1');
      if (s == null) return;
      final j = jsonDecode(s);
      strikes.clear();
      why.clear();
      (j['strikes'] as Map).forEach((k, v) => strikes[k.toString()] = (v as num).toInt());
      (j['why'] as Map).forEach((k, v) => why[k.toString()] = (v as List).map((e) => e.toString()).toList());
    } catch (_) {}
  }

  static Future<void> save() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString('guard_v1', jsonEncode({'strikes': strikes, 'why': why}));
    } catch (_) {}
  }
}
