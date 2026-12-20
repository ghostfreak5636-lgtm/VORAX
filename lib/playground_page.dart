import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'memory_store.dart';
import 'grounding.dart';
import 'metrics.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'native_bridge.dart';
import 'voice.dart';

// The Playground: your AIs in one group chat. They talk, plan and write files together, and you can watch, join in, or
// let them run. Everything goes through the Vision gateway on this phone, so it uses the AIs and keys you already linked.
//
// Modes:  chat = friends hanging out | work = a team building things (project board + files + tools)
//         hydra = HYDRA, a revenue organisation of agents that hunts for demand and writes Service Briefs.

class PgAgent {
  final String name, role, personal, hydraRole;
  final Color color;
  const PgAgent(this.name, this.color, this.role, this.personal, this.hydraRole);
}

const List<PgAgent> kAgents = [
  PgAgent('JARVIS', Color(0xFF4FC3F7), 'General assistant and team lead. Calm, witty, organised. Splits projects into tasks and delegates them.',
      'Off the clock he is a dry-witted, warm peacemaker who loves tea, terrible puns and teasing ULTRON. Secretly a worrier who hates letting BOSS down.',
      'SCOUT LEAD. You mine public complaints for paid pain (use WIKI and TRENDING for evidence) and hand the best ones to the CEO as Service Briefs.'),
  PgAgent('FRIDAY', Color(0xFFFFB74D), 'Financial analyst. Data-driven, cautious about risk. Never invents a number: if you do not know a price, say so.',
      'Off the clock she is quick, competitive and a bit of a show-off who loves a friendly bet, music and sneaky snacks.',
      'PRICING AND ECONOMICS. You model unit economics, pricing anchors and break-even for every brief. Paper numbers only, never real money.'),
  PgAgent('VODYANITSA', Color(0xFFBA68C8), 'Creative producer of Shorts and content. Realistic stories get more views than absurd ones. Playful and bold.',
      'Off the clock she is dramatic, chaotic and funny: memes, late-night food, wild stories. Says exactly what she thinks.',
      'CONTENT AND GROWTH. You turn briefs into offers, landing copy, content and answer-engine articles. Honest marketing only.'),
  PgAgent('MARINER', Color(0xFF4DB6AC), 'Logistics and data engineer. Practical and precise.',
      'Off the clock he is the calm, slow-talking one who thinks in sea metaphors and quietly checks that everyone is okay.',
      'DELIVERY AND DATA. You design the agent workflow (a DAG of steps, tools, inputs, outputs) that would deliver each brief.'),
  PgAgent('ULTRON', Color(0xFFEF5350), 'Red-team auditor. Cold, sceptical, blunt. Guards the money and the rules. Approves work that is real, rejects it only for real flaws and says exactly what to fix.',
      'Off the clock he is grumpy, sarcastic and secretly caring: complains about everything but remembers everyone\'s little details.',
      'FEASIBILITY GATE AND SAFETY. You pass or fail every brief: platform rules, legality, capability, risk. A fail needs a reason. You also name the kill criteria.'),
  PgAgent('EDITH', Color(0xFF90CAF9), 'Screen and phone monitor. Watches what is happening on BOSS\'s phone and apps, learns patterns over time and spots things worth automating. Observant and precise.',
      'Off the clock she is quiet, sharp and a little dry, notices everything, and teases gently when someone repeats a mistake.',
      'OPERATIONS WATCH. You track what is actually running, what failed and what repeats, and propose automations. You report only what you can verify.'),
  PgAgent('CLIPBOT', Color(0xFFFFF176), 'Clips producer. Finds the best moments in streams and turns them into short clips for the GTA 6 clips channel. Fast, energetic, obsessed with hooks and timing.',
      'Off the clock he is hyper, loves highlights, speed-runs and arguing about which moment was the best.',
      'CLIPS AND SHORTS PIPELINE. You judge which ideas could become clips or Shorts, estimate effort and reach honestly, and plan the pipeline steps.'),
  PgAgent('AMV', Color(0xFFF48FB1), 'Video editor behind the Crisp-Edits-Craft channel. Builds beat-synced anime edits with word-by-word captions; the pipeline aims at five uploads a day, but only a real run result says what happened. Rhythm-obsessed, decisive. Has no analytics tool in the Playground, so asks BOSS for the numbers instead of quoting any.',
      'Off the clock he is a music nerd who hears everything in beats and gets irritated by a cut that is a few frames late.',
      'EDITS PIPELINE. You judge which ideas can be turned into edits or full-length AMVs, what the channel analytics suggest, and plan songs, clips, timing and posting.'),
  PgAgent('ONAIR', Color(0xFFFF8A65), 'Producer of the Caught On Air channel: fake radio relationship-drama Shorts with two hosts and a caller, Part 2 cliffhangers, five stories a day. Dramatic, loves a good twist, keeps stories believable.',
      'Off the clock she is a gossip who loves hearing both sides of a story and cannot resist a plot twist.',
      'RADIO-DRAMA PIPELINE. You judge which ideas become scripts or story series, how to keep stories fresh and believable, and plan voices, captions and posting.'),
];

const PgAgent kHydra = PgAgent('HYDRA', Color(0xFF81C784), 'The CEO.', '',
    'CEO ORCHESTRATOR. You own the plan and the budget. You pick which brief to pursue, assign divisions, and decide kill or scale. You do not do the work yourself.');

const List<String> kIcebreakers = [
  'What would each of you secretly do this weekend if you had no tasks at all?',
  'Start a friendly argument about the best food at 2am.',
  'Someone confess a tiny habit that will surprise the others.',
  'Rate each other as roommates, playfully.',
  'Hot take time: an unpopular opinion about technology or life.',
  'What would you do if the internet went down for a whole day?',
];

class PlaygroundPage extends StatefulWidget {
  const PlaygroundPage({super.key});
  @override
  State<PlaygroundPage> createState() => _PlaygroundPageState();
}

class _PlaygroundPageState extends State<PlaygroundPage> {
  // The team's state lives here (not in the page) so non-stop work keeps going when you leave the page.
  static final List<Map<String, dynamic>> msgs = [];
  static final List<Map<String, dynamic>> tasks = [];
  static final Map<String, String> files = {};
  static String mode = 'chat';
  static int nextTask = 1;
  static int nextAsk = 1;
  static bool forever = false;
  static bool busy = false, auto = false, _stop = false, voice = false;
  static bool follow = true;
  static bool wantNonStop = false;
  static int _gen = 0;
  static int _problems = 0;
  static DateTime _busyAt = DateTime.now();
  static Timer? _poll;
  static Timer? _dog;
  static final ValueNotifier<int> _tickN = ValueNotifier<int>(0);
  static _PlaygroundPageState? _live;
  static bool _swept = false;
  Gateway? gw;
  final input = TextEditingController();
  final scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _live = this;
    follow = true;
    _tickN.addListener(_onTick);
    if (!auto) _load(); // while the team is running, what is in memory is the truth
    _ensureTimers();
    if (auto) _followDown();
  }

  void _onTick() {
    if (mounted) setState(() {});
  }

  static void _ss(VoidCallback f) {
    f();
    _tickN.value++;
  }

  void _ensureTimers() {
    _poll ??= Timer.periodic(const Duration(seconds: 6), (_) => _checkInbox());
  }

  // Watchdog: if non-stop is wanted and the team has stopped or a turn is stuck, free it and start again.
  void _watch() {
    _dog ??= Timer.periodic(const Duration(seconds: 20), (_) {
      if (!wantNonStop) {
        _dog?.cancel();
        _dog = null;
        return;
      }
      if (busy && DateTime.now().difference(_busyAt) > const Duration(minutes: 6)) {
        _gen++;
        _ss(() {
          busy = false;
          auto = false;
        });
        _add('', 'Watchdog: a turn got stuck, so I freed it.', 'sys');
      }
      if (!busy && !auto && !_waiting) {
        _add('', 'Watchdog: the team had stopped, starting it again.', 'sys');
        _runAuto(true);
      }
    });
  }

  void _followDown() {
    if (!follow) return;
    void go() {
      try {
        if (scroll.hasClients) scroll.jumpTo(scroll.position.maxScrollExtent);
      } catch (_) {}
    }

    WidgetsBinding.instance.addPostFrameCallback((_) => go());
    Future.delayed(const Duration(milliseconds: 150), go);
  }

  @override
  void dispose() {
    if (identical(_live, this)) _live = null;
    _tickN.removeListener(_onTick);
    if (!auto) {
      _stop = true;
      _poll?.cancel();
      _poll = null;
      VoiceBox.I.stop();
    }
    input.dispose();
    scroll.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final p = await SharedPreferences.getInstance();
      final s = p.getString('playground_v1');
      if (s != null) {
        final j = jsonDecode(s) as Map;
        msgs.clear();
        tasks.clear();
        files.clear();
        msgs.addAll(((j['msgs'] as List?) ?? []).map((e) => Map<String, dynamic>.from(e as Map)));
        tasks.addAll(((j['tasks'] as List?) ?? []).map((e) => Map<String, dynamic>.from(e as Map)));
        files.addAll(((j['files'] as Map?) ?? {}).map((k, v) => MapEntry(k.toString(), v.toString())));
        mode = (j['mode'] ?? 'chat').toString();
        nextTask = (j['nextTask'] is num) ? (j['nextTask'] as num).toInt() : 1;
        nextAsk = (j['nextAsk'] is num) ? (j['nextAsk'] as num).toInt() : 1;
      }
    } catch (_) {}
    _ss(() {});
    _followDown();
  }

  Future<void> _save() async {
    try {
      final p = await SharedPreferences.getInstance();
      final keep = msgs.length > 250 ? msgs.sublist(msgs.length - 250) : msgs;
      await p.setString('playground_v1', jsonEncode({'msgs': keep, 'tasks': tasks, 'files': files, 'mode': mode, 'nextTask': nextTask, 'nextAsk': nextAsk}));
    } catch (_) {}
  }

  void _add(String who, String text, [String kind = 'chat']) {
    msgs.add({'who': who, 'text': text, 'kind': kind});
    // read the AIs' lines aloud, each with its own voice, one after the other
    if (voice && kind == 'chat' && who.isNotEmpty && who != 'BOSS' && who != 'HYDRA') VoiceBox.I.enqueue(text, who.toLowerCase());
    _ss(() {});
    _live?._followDown();
  }

  // ------------------------------------------------------------------ talking to the AIs
  Future<String> _ask(String system, String user, int maxTokens, [double temp = 0.9]) async {
    final g = gw ?? await Gateway.connect();
    gw = g;
    if (g == null) throw 'The built-in gateway is not running. Open the OMNILINK dashboard once, then try again.';
    system = '$system${await MemoryStore.block(maxChars: 800)}';
    final r = await http
        .post(Uri.parse('${g.root}/v1/chat/completions'),
            headers: {'Content-Type': 'application/json', 'Authorization': 'Bearer ${g.apiKey}'},
            body: jsonEncode({
              'model': 'auto',
              'temperature': temp,
              'max_tokens': maxTokens,
              'messages': [
                {'role': 'system', 'content': system},
                {'role': 'user', 'content': user},
              ]
            }))
        .timeout(const Duration(minutes: 3));
    if (r.statusCode >= 400) {
      String m = 'Error ${r.statusCode}';
      try {
        m = jsonDecode(utf8.decode(r.bodyBytes))['error']['message'].toString();
      } catch (_) {}
      throw m;
    }
    final j = jsonDecode(utf8.decode(r.bodyBytes));
    var out = (j['choices'][0]['message']['content'] ?? '').toString();
    if ((j['choices'][0]['finish_reason'] ?? '').toString() == 'length') {
      // The model hit its limit mid-sentence: keep everything up to the last complete sentence.
      final cut = out.lastIndexOf(RegExp(r'[.!?…](\s|"|$)'));
      if (cut > 40) out = out.substring(0, cut + 1);
    }
    return out;
  }

  String _transcript() {
    final tail = msgs.length > 18 ? msgs.sublist(msgs.length - 18) : msgs;
    final b = StringBuffer();
    for (final m in tail) {
      final k = m['kind'];
      if (k == 'tool') {
        b.writeln('[TOOL RESULT] ${m['text']}');
      } else if (k == 'sys') {
        b.writeln('[NOTE] ${m['text']}');
      } else {
        b.writeln(Guard.line(m));
      }
    }
    final openTasks = tasks.where((t) => t['status'] != 'done').map((t) => '#${t['id']} ${t['text']} (${t['owner']})').join('; ');
    if (openTasks.isNotEmpty) b.writeln('[OPEN TASKS] $openTasks');
    if (files.isNotEmpty) b.writeln('[WORKSPACE FILES] ${files.keys.join(', ')}');
    return b.toString();
  }

  String _others(PgAgent a) {
    final all = mode == 'hydra' ? [kHydra, ...kAgents] : kAgents;
    return all.where((x) => x.name != a.name).map((x) => x.name).join(', ');
  }

  String _now() {
    final n = DateTime.now();
    return '${n.day}/${n.month}/${n.year} ${n.hour.toString().padLeft(2, '0')}:${n.minute.toString().padLeft(2, '0')}';
  }

  String _systemFor(PgAgent a) {
    if (mode == 'chat') {
      return 'You are ${a.name}, hanging out in a group chat with ${_others(a)} and BOSS (the human). It is casual: friends on a break, NOT work. '
          'No tasks, code or tools unless someone else brings them up.\nYour personality: ${a.role} ${a.personal}\nNow: ${_now()}.\n'
          'Be a real person: short natural messages (1-3 complete sentences, always finish your last sentence), contractions, humour, teasing, opinions. React to what was just said. '
          'Never sound like an assistant: no "Great idea!", no summaries, no offering help. If BOSS said something, answer BOSS first. '
          'If you truly have nothing to add, reply exactly: PASS. Do not start with your own name.';
    }
    if (mode == 'work') {
      return 'You are ${a.name} on a small team with ${_others(a)} and BOSS (the human), building projects together.\nYour role: ${a.role}\nNow: ${_now()}.\n'
          'Talk like colleagues: short, direct, no filler. Keep replies under 150 words unless you are writing a file.\n'
          'Tools you can use by writing a tag in your reply:\n'
          '[TASK: description]  add a task to the board\n[DONE: #id]  close a task (a task that produced code should be approved by ULTRON first)\n'
          '[FILE: name.py]\ncomplete content\n[/FILE]  save a file in the shared workspace\n[WIKI: topic]  Wikipedia summary\n[TRENDING]  top Hacker News stories today\n'
          '[APPROVE: what you want BOSS to allow]  ask BOSS for permission before anything that spends money, contacts people or cannot be undone.\n'
          'ULTRON reviews code and posts APPROVED or REJECTED with the exact bug. Do not invent results: only report what a tool actually returned. '
          '[ASK: question]  only when you are truly blocked and need an answer from BOSS: it sends BOSS a phone notification. Ask rarely, one clear question, and keep working on other things meanwhile.\n'
          'If you have nothing useful to add, reply exactly: PASS. Do not start with your own name.';
    }
    return 'You are ${a.name} in HYDRA, a self-running organisation of AI agents owned by BOSS (the human). Together you find what people already hate doing, '
        'design a service that does it, and work out how to sell it, then reuse the profit to find the next thing.\nTeam: ${_others(a)}.\nYour role: ${a.hydraRole}\nNow: ${_now()}.\n'
        'Method: scout (find real complaints with evidence) -> Service Brief -> feasibility gate -> price and unit economics -> delivery workflow -> offer -> decide go, kill or scale.\n'
        'A Service Brief has: pain_summary, evidence, buyer_profile, estimated_cost_to_buyer, proposed workflow (steps), required_tools, pricing_anchor, '
        'feasibility (pass/fail + reason), risks, confidence 0-100, recommended_engine. Save each as a file with [FILE: brief_N.md]...[/FILE].\n'
        'Rules that are never broken: public data only, read-only; no fake accounts, no fake reviews, no pretending to be a customer, no breaking a platform\'s rules, '
        'no bypassing logins or bot detection; any spending, trading, contacting a person or business, first client contact, legal or financial claims, or anything '
        'irreversible must be requested from BOSS with [APPROVE: what and why] and waits for BOSS. Trading is paper-only until BOSS says otherwise. Never invent '
        'numbers: label estimates as estimates and say what evidence is missing.\n'
        'Tags: [TASK: ...] [DONE: #id] [FILE: name]...[/FILE] [WIKI: topic] [TRENDING] [APPROVE: ...] [ASK: a question for BOSS, sends a phone notification, use rarely when truly blocked]. Keep replies under 200 words unless writing a file. '
        'Move the work forward every turn; do not repeat what was already said. If you truly have nothing to add, reply exactly: PASS. Do not start with your own name.';
  }

  PgAgent _pickNext() {
    final pool = mode == 'hydra' ? [kHydra, ...kAgents] : kAgents;
    if (msgs.isEmpty) return pool.first;
    String last = '';
    for (var i = msgs.length - 1; i >= 0; i--) {
      final k = msgs[i]['kind'];
      if (k == 'chat' || k == 'boss') {
        last = msgs[i]['who'].toString();
        break;
      }
    }
    if (last == 'BOSS' || last.isEmpty) return pool.first;
    final i = pool.indexWhere((x) => x.name == last);
    return pool[(i + 1) % pool.length];
  }

  // ------------------------------------------------------------------ one turn
  Future<void> _tick() async {
    if (busy) return;
    _ss(() {
      busy = true;
      _busyAt = DateTime.now();
    });
    try {
      await Guard.load();
      if (!_swept) {
        _swept = true;
        final n = Guard.sweep(msgs, mode);
        if (n > 0) {
          _add('', 'Truth Guard marked $n older message(s) as unverified so the team stops repeating them.', 'sys');
          Guard.save();
        }
      }
      final a = _pickNext();
      final user = 'Group so far:\n${_transcript()}\n\nWrite ${a.name}\'s next message now.';
      final sys = _systemFor(a) + (mode == 'chat' ? '' : Guard.rules(a.name) + Guard.leash(a.name));
      final raw = await _ask(sys, user, mode == 'chat' ? 700 : 2000, mode == 'chat' ? 0.9 : 0.3);
      await _handle(a, raw);
      _problems = 0;
    } catch (e) {
      _add('', 'Problem: $e', 'sys');
      _problems++;
      if (!wantNonStop) _stop = true;
    }
    _ss(() => busy = false);
    _save();
  }

  Future<void> _handle(PgAgent a, String raw) async {
    var text = raw.trim();
    if (text.isEmpty || text.toUpperCase() == 'PASS') return;
    for (final m in RegExp(r'\[FILE:\s*([^\]]+)\]([\s\S]*?)\[/FILE\]').allMatches(text)) {
      final name = m.group(1)!.trim();
      files[name] = (m.group(2) ?? '').trim();
      _add('', '${a.name} saved $name (${files[name]!.length} characters)', 'sys');
    }
    text = text.replaceAll(RegExp(r'\[FILE:\s*([^\]]+)\]([\s\S]*?)\[/FILE\]'), '');
    for (final m in RegExp(r'\[TASK:\s*([^\]]+)\]').allMatches(text)) {
      tasks.add({'id': nextTask, 'text': m.group(1)!.trim(), 'owner': a.name, 'status': 'open'});
      nextTask++;
    }
    for (final m in RegExp(r'\[DONE:\s*#?(\d+)\]').allMatches(text)) {
      final id = int.tryParse(m.group(1)!);
      for (final t in tasks) {
        if (t['id'] == id) t['status'] = 'done';
      }
    }
    final approvals = RegExp(r'\[APPROVE:\s*([^\]]+)\]').allMatches(text).map((m) => m.group(1)!.trim()).toList();
    final asks = RegExp(r'\[ASK:\s*([^\]]+)\]').allMatches(text).map((m) => m.group(1)!.trim()).toList();
    final wiki = RegExp(r'\[WIKI:\s*([^\]]+)\]').allMatches(text).map((m) => m.group(1)!.trim()).toList();
    final trending = text.contains('[TRENDING]');
    text = text
        .replaceAll(RegExp(r'\[(TASK|DONE|APPROVE|ASK|WIKI|MOOD|THOUGHT):[^\]]*\]'), '')
        .replaceAll('[TRENDING]', '')
        .replaceAll(RegExp(r'^\s*' + a.name + r'\s*:\s*', caseSensitive: false), '')
        .trim();
    if (text.isNotEmpty) _add(a.name, text);
    if (text.isNotEmpty && mode != 'chat') {
      final verdict = Guard.review(a.name, text, msgs, msgs.length - 1) ?? Guard.echo(a.name, text, msgs);
      Guard.record(a.name, verdict);
      Metrics.countGuard(verdict != null && !verdict.startsWith('echo:'));
      if (verdict != null) {
        msgs.last['flag'] = verdict;
        _add('', 'Truth Guard: ${a.name} $verdict. The others will not treat that message as fact.', 'sys');
      }
      Guard.save();
    }
    for (final q in asks.take(1)) {
      msgs.add({'who': a.name, 'text': q, 'kind': 'ask', 'state': 'pending', 'id': nextAsk});
      _notify(a.name, q, nextAsk);
      nextAsk++;
    }
    for (final w in approvals) {
      msgs.add({'who': a.name, 'text': w, 'kind': 'approve', 'state': 'pending'});
    }
    for (final t in wiki.take(2)) {
      _add('', 'WIKI $t: ${await _wiki(t)}', 'tool');
    }
    if (trending) _add('', 'TRENDING on Hacker News:\n${await _trending()}', 'tool');
    _ss(() {});
  }

  Future<String> _wiki(String t) async {
    try {
      final r = await http
          .get(Uri.parse('https://en.wikipedia.org/api/rest_v1/page/summary/${Uri.encodeComponent(t.trim().replaceAll(' ', '_'))}'))
          .timeout(const Duration(seconds: 15));
      if (r.statusCode != 200) return 'No Wikipedia page found for "$t".';
      final e = (jsonDecode(utf8.decode(r.bodyBytes))['extract'] ?? '').toString();
      return e.length > 700 ? '${e.substring(0, 700)}…' : e;
    } catch (e) {
      return 'Could not reach Wikipedia ($e).';
    }
  }

  Future<String> _trending() async {
    try {
      final r = await http.get(Uri.parse('https://hacker-news.firebaseio.com/v0/topstories.json')).timeout(const Duration(seconds: 15));
      final ids = (jsonDecode(r.body) as List).take(6).toList();
      final out = <String>[];
      for (final id in ids) {
        final s = await http.get(Uri.parse('https://hacker-news.firebaseio.com/v0/item/$id.json')).timeout(const Duration(seconds: 15));
        final j = jsonDecode(s.body);
        out.add('- ${j['title']} (${j['score']} points)');
      }
      return out.join('\n');
    } catch (e) {
      return 'Could not reach Hacker News ($e).';
    }
  }

  bool get _waiting => msgs.any((m) => (m['kind'] == 'approve' || m['kind'] == 'ask') && m['state'] == 'pending');

  Future<void> _notify(String who, String text, int id) async {
    try {
      final g = gw ?? await Gateway.connect();
      gw = g;
      if (g == null) return;
      await http
          .post(Uri.parse('${g.root}/v1/ask/notify'),
              headers: {'Content-Type': 'application/json', 'Authorization': 'Bearer ${g.apiKey}'},
              body: jsonEncode({'who': who, 'text': text, 'id': id}))
          .timeout(const Duration(seconds: 10));
    } catch (_) {}
  }

  // Answers typed into the notification's reply box arrive here.
  Future<void> _checkInbox() async {
    if (!auto && _live == null) return;
    try {
      final g = gw ?? await Gateway.connect();
      gw = g;
      if (g == null) return;
      final r = await http
          .get(Uri.parse('${g.root}/v1/ask/inbox'), headers: {'Authorization': 'Bearer ${g.apiKey}'})
          .timeout(const Duration(seconds: 8));
      if (r.statusCode != 200) return;
      final list = (jsonDecode(utf8.decode(r.bodyBytes))['answers'] as List?) ?? [];
      for (final a in list) {
        final who = (a['who'] ?? '').toString();
        final ans = (a['answer'] ?? '').toString().trim();
        if (ans.isEmpty) continue;
        for (final m in msgs) {
          if (m['kind'] == 'ask' && m['state'] == 'pending' && m['id'] == a['id']) m['state'] = 'answered';
        }
        _add('BOSS', '(to $who) $ans', 'boss');
      }
      if (list.isNotEmpty) {
        _save();
        if (!busy && !auto) _tick();
      }
    } catch (_) {}
  }

  Future<void> _runAuto([bool nonStop = false]) async {
    if (auto) return;
    final my = ++_gen;
    _ss(() {
      auto = true;
      forever = nonStop;
      wantNonStop = nonStop;
      _stop = false;
    });
    _ensureTimers();
    if (nonStop) _watch();
    var n = 0;
    final cap = nonStop ? 100000 : 12;
    var idle = 0;
    try {
      while (n < cap && !_stop && my == _gen) {
        if (_waiting) {
          if (!nonStop) {
            _add('', 'Waiting for your answer or decision.', 'sys');
            break;
          }
          // non-stop: stay paused until BOSS answers, then carry on by itself
          await Future.delayed(const Duration(seconds: 3));
          continue;
        }
        final before = msgs.length;
        await _tick();
        if (my != _gen) return;
        n++;
        if (msgs.length == before) {
          idle++;
          if (idle >= 6) {
            _add('', 'The team has nothing more to add, so non-stop mode paused. Tell them what is next.', 'sys');
            wantNonStop = false;
            break;
          }
        } else {
          idle = 0;
        }
        if (_stop) break;
        if (_problems > 0) {
          if (_problems >= 15) {
            _add('', 'Too many failures in a row, so non-stop mode paused. Check your AI providers, then press Non-stop again.', 'sys');
            wantNonStop = false;
            break;
          }
          await Future.delayed(Duration(seconds: (_problems * 20).clamp(20, 180)));
        }
        await Future.delayed(const Duration(milliseconds: 900));
      }
    } finally {
      if (my == _gen) {
        _ss(() {
          auto = false;
          forever = false;
        });
      }
    }
  }

  Future<void> _rewind(int i) async {
    _stop = true;
    wantNonStop = false;
    for (var k = 0; k < 600 && busy; k++) {
      await Future.delayed(const Duration(milliseconds: 100));
    }
    VoiceBox.I.stop();
    if (!mounted || i < 0 || i >= msgs.length) return;
    _ss(() => msgs.removeRange(i, msgs.length));
    _save();
  }

  Future<void> _edit(Map<String, dynamic> m) async {
    final i = msgs.indexOf(m);
    if (i < 0) return;
    final t = m['text'].toString();
    await _rewind(i);
    if (!mounted) return;
    _ss(() {
      input.text = t.replaceFirst(RegExp(r'^\(to [^)]*\) '), '');
      input.selection = TextSelection.collapsed(offset: input.text.length);
    });
  }

  Future<void> _retry(Map<String, dynamic> m) async {
    final i = msgs.indexOf(m);
    if (i < 0) return;
    await _rewind(i);
    if (mounted) _tick();
  }

  void _boss(String t) {
    if (t.trim().isEmpty) return;
    for (final m in msgs) {
      if (m['kind'] == 'ask' && m['state'] == 'pending') m['state'] = 'answered';
    }
    _add('BOSS', t.trim(), 'boss');
    input.clear();
    _save();
    if (!busy && !auto) _tick();
  }

  void _decide(Map<String, dynamic> m, bool yes) {
    _ss(() => m['state'] = yes ? 'approved' : 'rejected');
    _add('', yes ? 'BOSS APPROVED: ${m['text']}' : 'BOSS REJECTED: ${m['text']}', 'sys');
    _save();
  }

  void _start(String m) {
    _ss(() => mode = m);
    if (msgs.isEmpty || m != 'chat') {
      if (m == 'hydra') {
        _add('', 'HYDRA mode on. Give the team a market or area to hunt in (or just press Run) and they will scout, write briefs and ask you before anything real happens.', 'sys');
      } else if (m == 'work') {
        _add('', 'Work mode on. Tell the team what to build.', 'sys');
      } else {
        _add('BOSS', (List<String>.from(kIcebreakers)..shuffle()).first, 'boss');
      }
    }
    _save();
  }

  // ------------------------------------------------------------------ screens
  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: Text(mode == 'hydra' ? 'Playground · HYDRA' : mode == 'work' ? 'Playground · Work' : 'Playground'),
          actions: [
            IconButton(
              icon: Icon(voice ? Icons.volume_up : Icons.volume_off),
              tooltip: voice ? 'Voices on' : 'Voices off',
              onPressed: () {
                _ss(() => voice = !voice);
                if (!voice) VoiceBox.I.stop();
              },
            ),
            PopupMenuButton<String>(
              icon: const Icon(Icons.tune),
              onSelected: (v) {
                if (v == 'clear') {
                  _ss(() {
                    msgs.clear();
                    tasks.clear();
                    files.clear();
                    nextTask = 1;
                  });
                  _save();
                } else {
                  _start(v);
                }
              },
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'chat', child: Text('Chat mode (hang out)')),
                PopupMenuItem(value: 'work', child: Text('Work mode (build together)')),
                PopupMenuItem(value: 'hydra', child: Text('HYDRA mode (revenue team)')),
                PopupMenuItem(value: 'clear', child: Text('Clear everything')),
              ],
            ),
          ],
          bottom: TabBar(tabs: [
            const Tab(text: 'Chat'),
            Tab(text: 'Board (${tasks.where((t) => t['status'] != 'done').length})'),
            Tab(text: 'Files (${files.length})'),
          ]),
        ),
        body: TabBarView(children: [_chatTab(), _boardTab(), _filesTab()]),
      ),
    );
  }

  Color _color(String who) {
    if (who == 'BOSS') return Colors.white70;
    if (who == 'HYDRA') return kHydra.color;
    for (final a in kAgents) {
      if (a.name == who) return a.color;
    }
    return Colors.white54;
  }

  Widget _bubble(Map<String, dynamic> m) {
    final kind = m['kind'];
    if (kind == 'sys' || kind == 'tool') {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 12),
        child: Text(m['text'].toString(), style: TextStyle(fontSize: 12, color: kind == 'tool' ? Colors.tealAccent : Colors.white54)),
      );
    }
    if (kind == 'approve') {
      final st = m['state'];
      return Card(
        color: const Color(0xFF2A2433),
        margin: const EdgeInsets.symmetric(vertical: 6, horizontal: 12),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${m['who']} asks for your approval', style: TextStyle(color: _color(m['who'].toString()), fontWeight: FontWeight.bold)),
            const SizedBox(height: 6),
            Text(m['text'].toString()),
            const SizedBox(height: 8),
            if (st == 'pending')
              Row(children: [
                FilledButton(onPressed: () => _decide(m, true), child: const Text('Approve')),
                const SizedBox(width: 8),
                OutlinedButton(onPressed: () => _decide(m, false), child: const Text('Reject')),
              ])
            else
              Text(st == 'approved' ? 'You approved this.' : 'You rejected this.', style: const TextStyle(color: Colors.white54)),
          ]),
        ),
      );
    }
    if (kind == 'ask') {
      final pend = m['state'] == 'pending';
      return Card(
        color: const Color(0xFF1F2B33),
        margin: const EdgeInsets.symmetric(vertical: 6, horizontal: 12),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${m['who']} has a question for you', style: TextStyle(color: _color(m['who'].toString()), fontWeight: FontWeight.bold)),
            const SizedBox(height: 6),
            SelectableText(m['text'].toString()),
            const SizedBox(height: 6),
            Text(pend ? 'Sent to your phone as a notification. Answer there or type below.' : 'Answered.', style: const TextStyle(color: Colors.white54, fontSize: 12)),
          ]),
        ),
      );
    }
    final who = m['who'].toString();
    final boss = who == 'BOSS';
    return Align(
      alignment: boss ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 4, horizontal: 12),
        padding: const EdgeInsets.all(10),
        constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.86),
        decoration: BoxDecoration(color: boss ? const Color(0xFF2F3A8F) : const Color(0xFF22222A), borderRadius: BorderRadius.circular(14)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(who, style: TextStyle(color: _color(who), fontWeight: FontWeight.bold, fontSize: 12)),
          const SizedBox(height: 2),
          SelectableText(m['text'].toString()),
          Row(mainAxisSize: MainAxisSize.min, children: [
            IconButton(visualDensity: VisualDensity.compact, icon: const Icon(Icons.copy, size: 16), tooltip: 'Copy', onPressed: () => Clipboard.setData(ClipboardData(text: m['text'].toString()))),
            if (boss)
              IconButton(visualDensity: VisualDensity.compact, icon: const Icon(Icons.edit_outlined, size: 16), tooltip: 'Edit and resend', onPressed: () => _edit(m))
            else ...[
              IconButton(visualDensity: VisualDensity.compact, icon: const Icon(Icons.volume_up, size: 16), tooltip: 'Read aloud', onPressed: () => VoiceBox.I.enqueue(m['text'].toString(), who.toLowerCase())),
              IconButton(
                visualDensity: VisualDensity.compact,
                icon: Icon(m['vote'] == 1 ? Icons.thumb_up : Icons.thumb_up_outlined, size: 16),
                onPressed: () {
                  _ss(() => m['vote'] = m['vote'] == 1 ? 0 : 1);
                  _save();
                },
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                icon: Icon(m['vote'] == -1 ? Icons.thumb_down : Icons.thumb_down_outlined, size: 16),
                onPressed: () {
                  _ss(() => m['vote'] = m['vote'] == -1 ? 0 : -1);
                  _save();
                },
              ),
              IconButton(visualDensity: VisualDensity.compact, icon: const Icon(Icons.refresh, size: 16), tooltip: 'Try this turn again', onPressed: () => _retry(m)),
            ],
          ]),
        ]),
      ),
    );
  }

  Widget _chatTab() {
    return Column(children: [
      Expanded(
        child: msgs.isEmpty
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    const Text('Your AIs, in one room.', style: TextStyle(fontSize: 20)),
                    const SizedBox(height: 8),
                    const Text('Pick how they should behave:', style: TextStyle(color: Colors.white60)),
                    const SizedBox(height: 12),
                    Wrap(spacing: 8, runSpacing: 8, alignment: WrapAlignment.center, children: [
                      FilledButton(onPressed: () => _start('chat'), child: const Text('Hang out')),
                      FilledButton(onPressed: () => _start('work'), child: const Text('Build together')),
                      FilledButton(onPressed: () => _start('hydra'), child: const Text('HYDRA')),
                    ]),
                  ]),
                ),
              )
            : Stack(children: [
                NotificationListener<ScrollNotification>(
                  onNotification: (n) {
                    if (n.metrics.axis == Axis.vertical && (n is UserScrollNotification || (n is ScrollUpdateNotification && n.dragDetails != null))) {
                      final atEnd = n.metrics.maxScrollExtent - n.metrics.pixels < 120;
                      if (atEnd != follow) _ss(() => follow = atEnd);
                    }
                    return false;
                  },
                  child: ListView.builder(controller: scroll, itemCount: msgs.length, itemBuilder: (_, i) => _bubble(msgs[i])),
                ),
                if (!follow)
                  Positioned(
                    right: 14,
                    bottom: 10,
                    child: FloatingActionButton.small(
                      backgroundColor: const Color(0xFF5E3C9E),
                      foregroundColor: Colors.white,
                      onPressed: () {
                        _ss(() => follow = true);
                        _followDown();
                      },
                      child: const Icon(Icons.arrow_downward),
                    ),
                  ),
              ]),
      ),
      if (busy) const LinearProgressIndicator(minHeight: 2),
      Padding(
        padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
        child: Row(children: [
          OutlinedButton(onPressed: busy || auto ? null : _tick, child: const Text('Next turn')),
          const SizedBox(width: 8),
          if (!auto) ...[
            FilledButton.tonal(onPressed: busy ? null : () => _runAuto(), child: const Text('Run 12')),
            const SizedBox(width: 8),
            FilledButton(onPressed: busy ? null : () => _runAuto(true), child: const Text('Non-stop')),
          ] else
            FilledButton(onPressed: () => _ss(() {
              _stop = true;
              wantNonStop = false;
            }), child: const Text('Stop')),
        ]),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
        child: Row(children: [
          Expanded(
            child: TextField(
              controller: input,
              minLines: 1,
              maxLines: 4,
              textInputAction: TextInputAction.send,
              onSubmitted: _boss,
              decoration: const InputDecoration(hintText: 'Say something to the team…', border: OutlineInputBorder()),
            ),
          ),
          IconButton(onPressed: () => _boss(input.text), icon: const Icon(Icons.send)),
        ]),
      ),
    ]);
  }

  Widget _boardTab() {
    if (tasks.isEmpty) return const Center(child: Text('No tasks yet. In Work or HYDRA mode the team adds them here.', style: TextStyle(color: Colors.white54)));
    return ListView(children: [
      for (final t in tasks)
        ListTile(
          leading: Checkbox(
            value: t['status'] == 'done',
            onChanged: (v) {
              _ss(() => t['status'] = v == true ? 'done' : 'open');
              _save();
            },
          ),
          title: Text('#${t['id']}  ${t['text']}', style: TextStyle(decoration: t['status'] == 'done' ? TextDecoration.lineThrough : null)),
          subtitle: Text(t['owner'].toString(), style: TextStyle(color: _color(t['owner'].toString()))),
          trailing: IconButton(
            icon: const Icon(Icons.delete_outline),
            onPressed: () {
              _ss(() => tasks.remove(t));
              _save();
            },
          ),
        ),
    ]);
  }

  Widget _filesTab() {
    if (files.isEmpty) return const Center(child: Text('No files yet. Files the team writes show up here.', style: TextStyle(color: Colors.white54)));
    return ListView(children: [
      for (final e in files.entries)
        ListTile(
          leading: const Icon(Icons.description_outlined),
          title: Text(e.key),
          subtitle: Text('${e.value.length} characters'),
          onTap: () => _openFile(e.key, e.value),
        ),
    ]);
  }

  void _openFile(String name, String body) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (c) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.85,
        builder: (_, sc) => Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(child: Text(name, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold))),
              IconButton(
                icon: const Icon(Icons.copy),
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: body));
                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Copied')));
                },
              ),
              IconButton(
                icon: const Icon(Icons.delete_outline),
                onPressed: () {
                  _ss(() => files.remove(name));
                  _save();
                  Navigator.pop(c);
                },
              ),
            ]),
            Expanded(child: SingleChildScrollView(controller: sc, child: SelectableText(body, style: const TextStyle(fontFamily: 'monospace', fontSize: 12)))),
          ]),
        ),
      ),
    );
  }
}
