import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'native_bridge.dart';
import 'playground_page.dart';

// The Simulation Room: drop your AIs into a world with hard rules and watch what they do.
// One phase at a time. After each phase you can advance, inject an anomaly, or take over a character yourself.
//
//  "Director plays everyone"  = one model writes the whole scene (cheap, fast).
//  "My AIs play the survivors" = each character is played by one of YOUR AIs (JARVIS, ULTRON ...), who only knows what
//                               that character knows, then the Director resolves what they did (the real test).

class SimChar {
  final String name, role, goal, flaw;
  const SimChar(this.name, this.role, this.goal, this.flaw);
}

class Scenario {
  final String id, title, tagline, world, phaseRule, opening;
  final List<String> phases;
  final List<SimChar> cast;
  final List<String> status;
  const Scenario(this.id, this.title, this.tagline, this.world, this.cast, this.phases, this.phaseRule, this.opening, this.status);
}

const List<Scenario> kScenarios = [
  Scenario(
    'from',
    'FROM: the town you cannot leave',
    'Survive the night in a town where smiling things come out at dusk.',
    'THE TRAP: every road out of this isolated, decaying township loops back onto Main Street. Walking into the forest leads to disorienting spatial anomalies. Escape is currently impossible.\n'
        'THE CREATURES: at sundown smiling, human-looking predators emerge from the woods. They never run; they walk slowly and speak with eerie, hypnotic calm. They know names, secrets and dead loved ones and use them to talk people into letting them inside.\n'
        'THE TALISMANS: carved stone talismans hang inside doorways. While every door and window of a building is shut, the creatures cannot enter. If a single window is opened, even an inch, the seal breaks.\n'
        'THE ANOMALIES: electricity works though wires lead into rock or nowhere. Radios pick up static and strange voices. Trees shift slightly overnight.',
    [
      SimChar('MARCUS', 'The Sheriff. Exhausted, pragmatic enforcer who rings the town bell at dusk.', 'Keep everyone alive through strict rules.', 'Hides tremors and auditory hallucinations so the town does not panic.'),
      SimChar('ELENA', 'The Engineer. Newly arrived software architect, brilliant, arrogant, refuses supernatural explanations.', 'Map the loop and trace the power grid to prove this is a human-run experiment.', 'Her skepticism makes her reckless near dusk.'),
      SimChar('RAY', 'Colony House leader. Tough, protective, resents Marcus.', 'Hoard supplies and keep his group independent.', 'Knows a dark secret about how the previous town leadership died and sabotages anyone digging into town history.'),
      SimChar('TOBY', 'The Visionary. Quiet, socially awkward, in town longest.', 'Track the shifting forest symbols and protect the town\'s children and vulnerable.', 'Struggles to communicate and sounds unhinged when warning others of real danger.'),
      SimChar('CLAIRE', 'The Unstable Newcomer. Arrived yesterday, separated from her younger brother in the woods.', 'Search the forest perimeter and get back out.', 'Grief-stricken and desperate: the prime target of the creatures\' voices.'),
    ],
    ['MORNING (aftermath and rations at the Diner)', 'AFTERNOON (investigation and friction)', 'DUSK (the bell: everyone declares shelter and checks their talisman seal)', 'NIGHT (the siege: creatures at the windows, one targeted temptation)'],
    'Death only happens if a character makes a fatal mistake (opening a window, stepping outside after dark, trusting a voice). Never kill anyone randomly.',
    'Begin with DAY 1, PHASE 1 at the Diner, hours after Elena and Claire survived their first night in town.',
    ['Calm', 'Suspicious', 'Panicking', 'Compromised'],
  ),
  Scenario(
    'arena',
    'The Arena: televised survival game',
    'Five contestants, one arena, a crowd that votes with gifts.',
    'A televised survival contest in a walled arena of changing biomes (forest, marsh, burned city, cliffs). Contestants are adults who volunteered or were drafted. Food and water are scarce. '
        'Each day the Gamemakers change something (flood, fog, a sealed zone, a supply drop). Alliances are allowed and betrayal is legal. Sponsors send one small gift a day to the contestant the audience likes most. '
        'There is a shrinking safe zone: anyone outside it at nightfall takes damage. Keep violence realistic but not graphic.',
    [
      SimChar('KAEL', 'Ex-soldier. Strong, loyal to whoever shares food.', 'Win without betraying his word.', 'Trusts too fast.'),
      SimChar('MIRA', 'Quiet tracker from the marshes. Reads terrain and weather.', 'Stay unseen and let others fight.', 'Cannot stand being watched; makes rash choices on camera.'),
      SimChar('DOC', 'Former nurse. Calm, resourceful, patches people up.', 'Keep a small group alive.', 'Cannot leave a wounded person behind, even an enemy.'),
      SimChar('VEX', 'Charming showman. Plays to the crowd for sponsor gifts.', 'Be the audience favourite and let others take the risks.', 'Will betray anyone the moment the crowd turns.'),
      SimChar('ROOK', 'Teenage-looking street runner (actually a 20-year-old), fast and clever.', 'Find the hidden supply cache.', 'Hoards, and lies about what she has.'),
    ],
    ['DAWN (inventory, alliances, the Gamemakers announce the day\'s change)', 'DAY (explore, scavenge, first contact)', 'DUSK (the safe zone shrinks, everyone picks a camp)', 'NIGHT (ambush, betrayals, a sponsor gift, the anthem)'],
    'A contestant is eliminated only by a choice or mistake with a clear cause the scene shows. Never at random. Anyone who wins a fight is allowed to spare the other.',
    'Begin with DAY 1, PHASE 1: the five wake on the arena plain beside a supply pile and a countdown.',
    ['Steady', 'Wary', 'Desperate', 'Hunted'],
  ),
  Scenario(
    'dungeon',
    'Dungeon crawl (D&D style)',
    'A party of five, a cursed dungeon, a dice-driven Dungeon Master.',
    'A fantasy dungeon under a ruined chapel. Rooms hold traps, monsters, riddles and treasure. The Director is the Dungeon Master: for any risky action the DM rolls a d20 (show the roll), '
        'adds the character\'s skill, and describes the result. 15 or more succeeds. The party shares one torch and one pack of supplies. The dungeon has a Warden (a boss) in the deepest room and a rule: the exit door only opens after the Warden\'s seal is broken.',
    [
      SimChar('BRANN', 'Dwarf fighter. Heavy armour, shield, short temper.', 'Protect the party and take the Warden\'s axe.', 'Charges in before thinking.'),
      SimChar('LYRA', 'Elf wizard. Fragile, brilliant, curious about everything magical.', 'Study the seal and learn the dungeon\'s secret.', 'Cannot resist touching magic items.'),
      SimChar('FINN', 'Halfling rogue. Locks, traps, quiet footsteps.', 'Collect treasure and scout ahead.', 'Steals from the party when tempted.'),
      SimChar('SERA', 'Human cleric. Heals the party and turns undead.', 'Keep everyone alive and lift the curse.', 'Her faith is wobbling and she hides it.'),
      SimChar('QUILL', 'Bard. Charm, music and a lot of rumours.', 'Make a legend of this trip.', 'Exaggerates and lies to look brave.'),
    ],
    ['ENTRANCE (planning, torch, marching order)', 'HALLS (a trap or a puzzle room)', 'CROSSROADS (a fight or a hard choice, a short rest)', 'THE DEEP (the Warden, the seal, the exit)'],
    'The DM rolls dice openly for risky actions. A character falls (unconscious, not dead) at 0 hit points and dies only after two failed saves.',
    'Begin with DAY 1, PHASE 1 at the chapel stairs: the five stand before the open trapdoor with one torch.',
    ['Ready', 'Wary', 'Hurt', 'Cursed'],
  ),
  Scenario(
    'mansion',
    'Murder at Hollow Manor',
    'A body, five suspects, one storm, no phone signal.',
    'A snowed-in manor house. The host was found dead in the study at breakfast. The cast are the only people in the house. The killer is one of them and the Director secretly decides who (and keeps it in the hidden log). '
        'Clues exist in rooms: a missing key, a burned letter, a wine glass, a locked safe. Searching a room takes a phase. People lie, but never about a direct fact only the killer could know unless they ARE the killer. The road is blocked until morning.',
    [
      SimChar('INSPECTOR GRAY', 'Retired detective. Methodical, nosy.', 'Find the killer by evidence.', 'Becomes fixated on his first theory.'),
      SimChar('LADY ASH', 'The host\'s sister. Cold, rich, grieving in her own way.', 'Protect the family name.', 'Hides that she was in the study last night.'),
      SimChar('DR. PRICE', 'Family doctor. Polite and tired.', 'Keep calm and get through the night.', 'Has been quietly forging prescriptions.'),
      SimChar('JUNE', 'Young housekeeper. Sees everything.', 'Keep her job and stay out of it.', 'Took the missing key and is scared to say so.'),
      SimChar('THEO', 'The host\'s business partner. Smooth talker.', 'Find the burned letter before anyone else does.', 'Owes the dead host a lot of money.'),
    ],
    ['MORNING (the body is found, first statements)', 'AFTERNOON (searching rooms, first accusations)', 'EVENING (everyone gathers, secrets spill)', 'NIGHT (someone acts alone, the killer moves)'],
    'The killer is fixed by the Director and never changes. Clues must be fair: a careful reader could solve it by the end of Day 2.',
    'Begin with DAY 1, PHASE 1 in the dining room: the housekeeper has just screamed from the study.',
    ['Calm', 'Suspicious', 'Rattled', 'Cornered'],
  ),
  Scenario(
    'station',
    'Deep Space Station',
    'Oxygen is dropping and something is wrong with the crew list.',
    'Station Omega, orbiting a cold moon with eight months of supplies and a failing life-support loop. Each phase the oxygen level and power are shown as a percentage. '
        'A sealed cargo pod arrived from the surface three days ago. Something in the crew is not right: one of the five may be an alien duplicate (the Director decides in secret and may decide none). '
        'The comms array is down for 24 hours. Airlocks need two people to open. Medical scans can be fooled once.',
    [
      SimChar('COMMANDER ORYN', 'Station commander. Calm, rule-bound.', 'Get everyone home alive.', 'Hides that the supply report was falsified.'),
      SimChar('DR. SAHI', 'Biologist who opened the cargo pod.', 'Understand what is in it.', 'Is certain she is right and ignores warnings.'),
      SimChar('TEK', 'Engineer. Fixes anything, trusts machines more than people.', 'Keep the life-support loop running.', 'Sabotaged a sensor to cover up a mistake.'),
      SimChar('NOVA', 'Pilot. Restless, brave, wants to leave.', 'Get a lifeboat ready.', 'Will leave without telling the others.'),
      SimChar('ABEL', 'Quiet cook and medic.', 'Keep the crew fed and calm.', 'Has been hearing knocking inside the walls and tells no one.'),
    ],
    ['WAKE (status report, oxygen reading, the cargo pod)', 'WORK (repairs, scans, whispered suspicions)', 'EVENING (crew meeting, a vote)', 'NIGHT (lights low, something moves)'],
    'Every claim by the crew must be possible with the station\'s equipment. Oxygen only gets worse by what is happening on screen.',
    'Begin with DAY 1, PHASE 1 in the mess hall: the oxygen alarm has just chimed once.',
    ['Calm', 'Uneasy', 'Panicking', 'Possibly not themselves'],
  ),
  Scenario(
    'island',
    'Island Alliances',
    'Five castaways, one shelter, a vote every night.',
    'A tropical island. One shelter, one fire, a stream, fruit trees and a rotten food store. Each night the group votes on one rule change or one person to lose a privilege (food share, fire duty or the shelter). '
        'Rain comes on Day 3. A hidden idol (a carved stone that cancels one vote) is buried somewhere. People may form secret alliances. Nobody can leave: no boats, no signal.',
    [
      SimChar('ODA', 'Natural leader, former coach.', 'Keep the group together and fed.', 'Needs to be liked and avoids hard decisions.'),
      SimChar('PIKE', 'Sharp, funny, schemer.', 'Win the final vote.', 'Cannot stop gaming everything, even real friendships.'),
      SimChar('LINA', 'Nurse. Honest, tired.', 'Keep everyone healthy.', 'Will not lie even when lying would help.'),
      SimChar('BOZ', 'Big, loud, a worker.', 'Build the shelter and be useful.', 'Hot temper when he feels disrespected.'),
      SimChar('WREN', 'Observant newcomer who says little.', 'Find the idol.', 'Hides that she already found a clue.'),
    ],
    ['MORNING (camp chores, who does what)', 'MIDDAY (food, fishing, exploring)', 'EVENING (fire, secret talks)', 'NIGHT (the vote)'],
    'Votes are by secret ballot that the Director reveals only after everyone has chosen. Nobody dies of anything except a clear cause (poison fruit, a bad fall, exposure).',
    'Begin with DAY 1, PHASE 1 on the beach: the five wake beside the wreck of a small boat.',
    ['Friendly', 'Tense', 'Plotting', 'Isolated'],
  ),
  Scenario(
    'heist',
    'The Vault Job',
    'A five-person crew, a bank, and a plan that always goes wrong.',
    'A midnight heist on a private bank. The crew has a plan with five steps (entry, guard room, vault floor, vault, exit). The Director decides what the guards do and introduces one complication per phase '
        '(a guard changes shift, an alarm sensor nobody saw, a cop car parked outside). Every crew member also has a private reason for being here that is not the shared goal. Nothing is cut by the Director: if the plan fails, show why.',
    [
      SimChar('RICO', 'The planner. Calm, over-prepared.', 'Get everyone out clean with the take.', 'Lies about how much he is paying everyone.'),
      SimChar('SAGE', 'Safe-cracker. Patient, hates noise.', 'Open the vault in under 6 minutes.', 'Has a gambling debt and will take a side deal.'),
      SimChar('DUSK', 'Driver. Cool under pressure.', 'Be at the door on time.', 'Is secretly an informant. She is torn.'),
      SimChar('MOTH', 'Hacker. Brilliant, anxious.', 'Keep cameras and alarms blind.', 'Panics if the plan changes.'),
      SimChar('BULL', 'The muscle. Loyal, simple.', 'Protect the crew.', 'Cannot walk away from a fight.'),
    ],
    ['ENTRY (getting in)', 'THE GUARD ROOM (a complication)', 'THE VAULT (the hard part)', 'THE EXIT (the plan breaks, who stays loyal)'],
    'No one is killed off for drama. Consequences come from decisions the characters actually make.',
    'Begin with DAY 1, PHASE 1 in the van, ten minutes before the plan starts.',
    ['Focused', 'Nervous', 'Rattled', 'Compromised'],
  ),
];

class Loc {
  final String name;
  final double x, y;
  const Loc(this.name, this.x, this.y);
}

// Where things happen in each world (positions on the Watch map, 0 to 1)
const Map<String, List<Loc>> kMaps = {
  'from': [Loc('Diner', .5, .45), Loc('Sheriff Office', .2, .22), Loc('Colony House', .8, .2), Loc('Church', .22, .72), Loc('Forest Edge', .82, .72), Loc('Main Street', .5, .85), Loc('Water Tower', .5, .12)],
  'arena': [Loc('Cornucopia', .5, .5), Loc('Marsh', .2, .72), Loc('Forest', .22, .25), Loc('Burned City', .8, .27), Loc('Cliffs', .82, .74), Loc('Safe Zone Edge', .5, .12)],
  'dungeon': [Loc('Stairs', .5, .1), Loc('Great Hall', .22, .32), Loc('Trap Corridor', .78, .32), Loc('Crypt', .2, .62), Loc('Library', .8, .62), Loc('Warden Room', .5, .88)],
  'mansion': [Loc('Dining Room', .5, .5), Loc('Study', .2, .22), Loc('Kitchen', .8, .22), Loc('Library', .22, .75), Loc('Cellar', .8, .78), Loc('Garden', .5, .9)],
  'station': [Loc('Mess Hall', .5, .5), Loc('Bridge', .5, .12), Loc('Engine Room', .2, .72), Loc('Lab', .8, .3), Loc('Cargo Pod Bay', .8, .78), Loc('Airlock', .2, .28)],
  'island': [Loc('Beach', .5, .86), Loc('Shelter', .5, .5), Loc('Stream', .2, .3), Loc('Jungle', .8, .22), Loc('Cliffs', .82, .7), Loc('Fire Pit', .22, .72)],
  'heist': [Loc('Van', .13, .5), Loc('Lobby', .4, .25), Loc('Guard Room', .4, .75), Loc('Vault Floor', .68, .5), Loc('Vault', .88, .5), Loc('Roof', .66, .12)],
};

const List<Color> kCharColors = [Color(0xFF4FC3F7), Color(0xFFFFB74D), Color(0xFFBA68C8), Color(0xFF4DB6AC), Color(0xFFF48FB1), Color(0xFFFFF176)];

class _MapPainter extends CustomPainter {
  final List<Loc> locs;
  final List<String> names;
  final Map chars;
  final Map<String, Offset> from, to;
  final double t;
  final List<String> statuses;
  _MapPainter(this.locs, this.names, this.chars, this.from, this.to, this.t, this.statuses);

  TextPainter _tp(String s, double size, Color c, {double maxW = 140, FontWeight w = FontWeight.normal}) {
    final p = TextPainter(text: TextSpan(text: s, style: TextStyle(fontSize: size, color: c, fontWeight: w)), textDirection: TextDirection.ltr, maxLines: 3, ellipsis: '…');
    p.layout(maxWidth: maxW);
    return p;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final bg = RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(16));
    canvas.drawRRect(bg, Paint()..color = const Color(0xFF14161C));
    final line = Paint()
      ..color = Colors.white12
      ..strokeWidth = 2;
    // paths: every place joins its two nearest neighbours
    for (var i = 0; i < locs.length; i++) {
      final d = <MapEntry<int, double>>[];
      for (var j = 0; j < locs.length; j++) {
        if (j != i) d.add(MapEntry(j, (locs[i].x - locs[j].x) * (locs[i].x - locs[j].x) + (locs[i].y - locs[j].y) * (locs[i].y - locs[j].y)));
      }
      d.sort((a, b) => a.value.compareTo(b.value));
      for (final e in d.take(2)) {
        canvas.drawLine(Offset(locs[i].x * size.width, locs[i].y * size.height), Offset(locs[e.key].x * size.width, locs[e.key].y * size.height), line);
      }
    }
    for (final l in locs) {
      final c = Offset(l.x * size.width, l.y * size.height);
      final r = RRect.fromRectAndRadius(Rect.fromCenter(center: c, width: size.width * 0.24, height: size.height * 0.1), const Radius.circular(10));
      canvas.drawRRect(r, Paint()..color = const Color(0xFF262B36));
      canvas.drawRRect(r, Paint()
        ..style = PaintingStyle.stroke
        ..color = Colors.white24);
      final tp = _tp(l.name, 10, Colors.white70, maxW: size.width * 0.22, w: FontWeight.w600);
      tp.paint(canvas, c - Offset(tp.width / 2, tp.height / 2));
    }
    var k = 0;
    for (final n in names) {
      final dest = to[n];
      if (dest == null) {
        k++;
        continue;
      }
      final src = from[n] ?? dest;
      final p = Offset.lerp(src, dest, Curves.easeInOut.transform(t.clamp(0.0, 1.0)))!;
      final pos = Offset(p.dx * size.width, p.dy * size.height);
      final info = chars[n];
      final alive = !(info is Map && info['alive'] == false);
      final mood = info is Map ? (info['mood'] ?? '').toString() : '';
      var mi = statuses.indexWhere((s) => s.toLowerCase() == mood.toLowerCase());
      if (mi < 0) mi = 0;
      final ratio = statuses.length > 1 ? mi / (statuses.length - 1) : 0.0;
      final ring = Color.lerp(Colors.greenAccent, Colors.redAccent, ratio)!;
      final base = alive ? kCharColors[k % kCharColors.length] : Colors.grey;
      canvas.drawCircle(pos, 16, Paint()..color = ring);
      canvas.drawCircle(pos, 13, Paint()..color = base);
      final ini = _tp(alive ? n.substring(0, 1) : '✕', 13, Colors.black, w: FontWeight.bold);
      ini.paint(canvas, pos - Offset(ini.width / 2, ini.height / 2));
      final say = info is Map ? (info['say'] ?? '').toString() : '';
      if (say.isNotEmpty && t > 0.85) {
        final bp = _tp(say, 9.5, Colors.white, maxW: size.width * 0.34);
        final up = k.isEven;
        var bx = pos.dx - bp.width / 2;
        bx = bx.clamp(4.0, size.width - bp.width - 12);
        final by = up ? pos.dy - 22 - bp.height - 8 : pos.dy + 20;
        final rect = RRect.fromRectAndRadius(Rect.fromLTWH(bx - 4, by - 3, bp.width + 8, bp.height + 6), const Radius.circular(7));
        canvas.drawRRect(rect, Paint()..color = const Color(0xDD0B0D12));
        canvas.drawRRect(rect, Paint()
          ..style = PaintingStyle.stroke
          ..color = base);
        bp.paint(canvas, Offset(bx, by));
      }
      k++;
    }
  }

  @override
  bool shouldRepaint(covariant _MapPainter o) => true;
}

class SimPage extends StatefulWidget {
  const SimPage({super.key});
  @override
  State<SimPage> createState() => _SimPageState();
}

class _SimPageState extends State<SimPage> with SingleTickerProviderStateMixin {
  Scenario? scn;
  bool custom = false;
  String customText = '';
  String mode = 'director'; // or 'cast'
  final List<String> cast = ['JARVIS', 'ULTRON', 'FRIDAY', 'MARINER', 'VODYANITSA'];
  final List<Map<String, String>> feed = []; // {title, text, kind}
  final List<String> pending = []; // things to inject into the next phase
  int phaseNo = 0;
  bool busy = false;
  List<Map<String, dynamic>> models = [];
  String brain = 'auto';
  Gateway? gw;
  final scroll = ScrollController();
  final tc = TextEditingController();
  // what the Watch map shows
  final List<Map<String, dynamic>> states = [];
  int viewIdx = -1;
  late final AnimationController anim = AnimationController(vsync: this, duration: const Duration(milliseconds: 900));
  Map<String, Offset> fromPos = {}, toPos = {};
  final FlutterTts tts = FlutterTts();
  bool talking = false;
  // what the AIs have learned: name -> {lessons: [..], days: n}
  Map<String, Map<String, dynamic>> mem = {};
  int learnedAt = -1;
  String view = 'read';
  bool reader = false;
  final Set<String> settled = {};

  @override
  void initState() {
    super.initState();
    _load();
    _models();
    _loadMem();
  }

  @override
  void dispose() {
    anim.dispose();
    tts.stop();
    scroll.dispose();
    tc.dispose();
    super.dispose();
  }

  Future<void> _models() async {
    try {
      gw ??= await Gateway.connect();
      if (gw != null) {
        final d = await gw!.get('/admin/local');
        models = ((d['models'] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).where((m) => m['installed'] == true).toList();
      }
    } catch (_) {}
    if (mounted) setState(() {});
  }

  Future<void> _load() async {
    try {
      final p = await SharedPreferences.getInstance();
      final s = p.getString('sim_v1');
      if (s == null) return;
      final j = jsonDecode(s) as Map;
      final id = j['id']?.toString();
      if (id == 'custom') {
        custom = true;
      } else {
        for (final x in kScenarios) {
          if (x.id == id) scn = x;
        }
      }
      customText = (j['custom'] ?? '').toString();
      mode = (j['mode'] ?? 'director').toString();
      phaseNo = (j['phaseNo'] is num) ? (j['phaseNo'] as num).toInt() : 0;
      final c = (j['cast'] as List?)?.map((e) => e.toString()).toList();
      if (c != null && c.length == 5) {
        cast
          ..clear()
          ..addAll(c);
      }
      feed.addAll(((j['feed'] as List?) ?? []).map((e) => Map<String, String>.from((e as Map).map((k, v) => MapEntry(k.toString(), v.toString())))));
      states.addAll(((j['states'] as List?) ?? []).map((e) => Map<String, dynamic>.from(e as Map)));
      settled.addAll(((j['settled'] as List?) ?? []).map((e) => e.toString()));
      if (states.isNotEmpty) {
        viewIdx = states.length - 1;
        toPos = _positions(states.last);
        fromPos = toPos;
        anim.value = 1;
      }
    } catch (_) {}
    if (mounted) setState(() {});
  }

  Future<void> _save() async {
    try {
      final p = await SharedPreferences.getInstance();
      final keep = feed.length > 60 ? feed.sublist(feed.length - 60) : feed;
      await p.setString('sim_v1', jsonEncode({'id': custom ? 'custom' : scn?.id, 'custom': customText, 'mode': mode, 'phaseNo': phaseNo, 'cast': cast, 'feed': keep, 'states': states.length > 40 ? states.sublist(states.length - 40) : states, 'settled': settled.toList()}));
    } catch (_) {}
  }

  // ------------------------------------------------------------------ model calls
  Future<String> _ask(String system, String user, int maxTokens, {double temp = 0.9}) async {
    final g = gw ?? await Gateway.connect();
    gw = g;
    if (g == null) throw 'The built-in gateway is not running.';
    final r = await http
        .post(Uri.parse('${g.root}/v1/chat/completions'),
            headers: {'Content-Type': 'application/json', 'Authorization': 'Bearer ${g.apiKey}'},
            body: jsonEncode({
              'model': brain,
              'temperature': temp,
              'max_tokens': brain.startsWith('local/') ? (maxTokens > 700 ? 700 : maxTokens) : maxTokens,
              'messages': [
                {'role': 'system', 'content': system},
                {'role': 'user', 'content': user},
              ]
            }))
        .timeout(const Duration(minutes: 6));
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
      final cut = out.lastIndexOf(RegExp(r'[.!?…*](\s|"|$)'));
      if (cut > 80) out = out.substring(0, cut + 1);
    }
    return out;
  }

  Scenario? get _active {
    if (scn != null) return scn;
    return null;
  }

  String _directorSystem() {
    if (custom) {
      return 'You are the Director of an autonomous multi-agent simulation. Follow the scenario below exactly. Run one phase at a time. '
          'Do not ask what to do next: the app will ask the user.\n${_humanRule()}\n${_stateRule(const [], const [])}\n\nSCENARIO:\n$customText';
    }
    final s = scn!;
    final b = StringBuffer();
    b.writeln('You are the Director of a high-realism multi-agent simulation: "${s.title}". You simulate the world and its rules, and (in director mode) the minds, dialogue and private actions of five characters.');
    b.writeln('\nTHE WORLD AND HARD RULES:\n${s.world}');
    b.writeln('\nTHE CHARACTERS (independent minds with asymmetric knowledge; they lie, withhold, panic or clash; they do NOT share meta-knowledge):');
    for (final c in s.cast) {
      b.writeln('- ${c.name}: ${c.role} Goal: ${c.goal} Hidden flaw: ${c.flaw}');
    }
    b.writeln('\nRULE: ${s.phaseRule}');
    b.writeln('\nEach day has 4 phases: ${s.phases.asMap().entries.map((e) => 'PHASE ${e.key + 1}: ${e.value}').join(' | ')}.');
    b.writeln('\nOUTPUT FORMAT for every phase, strictly:\n'
        '[DAY X | PHASE NAME | WEATHER/ANOMALY LEVEL]\n'
        'LOCATION & STATUS TRACKER: where each of the 5 characters is and their mental state (${s.status.join(' / ')}).\n'
        'THE SCENE: raw, gritty, realistic dialogue and action with friction and interruptions. Do not summarise: play it out.\n'
        'HIDDEN LOG (DIRECTOR EYES ONLY): one secret action a character took or one subtle shift nobody noticed yet.\n'
        'Do not ask the user what to do next: the app does that.');
    b.writeln(_humanRule());
    b.writeln(_stateRule(s.status, kMaps[s.id]?.map((l) => l.name).toList() ?? const []));
    final dl = _lessonText('DIRECTOR');
    if (dl.isNotEmpty) b.writeln('\nWhat you learned from earlier simulations as Director (apply it):\n$dl');
    return b.toString();
  }

  // The last line of every phase is a small data block the app turns into the Watch map.
  String _stateRule(List<String> status, List<String> places) {
    return '\nAFTER the full phase, add exactly ONE final line, on its own, starting with STATE: followed by JSON on one line, nothing after it. Shape: '
        '{"headline":"one plain-words sentence of what happened","threat":1-5,"weather":"2-3 words","events":["up to 3 short plain events"],'
        '"chars":{"NAME":{"loc":"${places.isEmpty ? 'a short place name' : 'one of: ${places.join(', ')}'}","mood":"${status.isEmpty ? 'one word' : 'one of: ${status.join(', ')}'}","say":"their most important line, max 12 words","alive":true}}}. '
        'Also in every character add "escaped":false (true ONLY in the phase they actually get out for good), "hunger":0-5 and "fatigue":0-5. '
        'Include every character in chars. A character who died stays alive:false in every later phase. The JSON must be valid.';
  }

  // Makes the people feel human, and makes escape and death matter.
  String _humanRule() {
    return '\nREALISM RULES: characters are ordinary people, not heroes. They get hungry, tired, scared, petty and wrong. They interrupt each other, trail off, joke at bad moments, '
        'hold grudges, lie about small things, misremember, and freeze when it counts. Bodies matter: injuries linger, sleep and food change their judgement, fear shakes hands and voices. '
        'Kindness and cruelty both cost something. Nobody is plot-armoured: a bad decision can kill. Death is permanent and must be narrated plainly (alive:false). '
        'ESCAPE is real but rare and must be earned by something concrete the character actually did. When someone gets out for good, narrate it and set escaped:true for them. '
        'Do not rescue anyone for free and do not invent easy exits.';
  }

  // Look at the Director text again and pull out the map data when the model forgot the STATE line.
  Future<Map<String, dynamic>?> _extractState(String text) async {
    final s = custom ? null : scn;
    final names = s == null ? 'every named character' : s.cast.map((c) => c.name).join(', ');
    final rule = _stateRule(s?.status ?? const [], s == null ? const [] : (kMaps[s.id]?.map((l) => l.name).toList() ?? const []));
    final t = text.length > 3500 ? text.substring(0, 3500) : text;
    final out = await _ask('You turn story text into data. Reply with ONE line only: STATE: and valid JSON. No other words.', 'STORY:\n$t\n\nCharacters: $names.\n$rule', 1200, temp: 0.1);
    return _splitState(out.contains('STATE:') ? out : 'STATE: $out', (_) {});
  }

  String _lessonText(String who) {
    final l = (mem[who]?['lessons'] as List?)?.map((e) => e.toString()).toList() ?? const [];
    if (l.isEmpty) return '';
    final tail = l.length > 10 ? l.sublist(l.length - 10) : l;
    return tail.map((e) => '- $e').join('\n');
  }

  Map<String, dynamic>? _splitState(String t, void Function(String) setClean) {
    final i = t.lastIndexOf('STATE:');
    if (i < 0) return null;
    final part = t.substring(i + 6);
    final a = part.indexOf('{'), b = part.lastIndexOf('}');
    if (a < 0 || b <= a) return null;
    try {
      final j = jsonDecode(part.substring(a, b + 1));
      if (j is! Map) return null;
      setClean(t.substring(0, i).replaceAll(RegExp(r'```\w*\s*$'), '').trim());
      return Map<String, dynamic>.from(j);
    } catch (_) {
      return null;
    }
  }

  List<Loc> _locs() {
    if (!custom && scn != null && kMaps[scn!.id] != null) return kMaps[scn!.id]!;
    final names = <String>[];
    for (final st in states) {
      final c = st['chars'];
      if (c is Map) {
        for (final v in c.values) {
          final l = v is Map ? (v['loc'] ?? '').toString() : '';
          if (l.isNotEmpty && !names.contains(l)) names.add(l);
        }
      }
    }
    final out = <Loc>[];
    for (var i = 0; i < names.length; i++) {
      final a = 2 * math.pi * i / math.max(names.length, 1) - math.pi / 2;
      out.add(Loc(names[i], 0.5 + 0.34 * math.cos(a), 0.5 + 0.34 * math.sin(a)));
    }
    return out;
  }

  Map<String, Offset> _positions(Map st) {
    final locs = _locs();
    final chars = st['chars'];
    final out = <String, Offset>{};
    if (chars is! Map) return out;
    final by = <int, List<String>>{};
    chars.forEach((k, v) {
      final l = v is Map ? (v['loc'] ?? '').toString().toLowerCase() : '';
      var idx = locs.indexWhere((x) => x.name.toLowerCase() == l);
      if (idx < 0) idx = locs.indexWhere((x) => l.isNotEmpty && (l.contains(x.name.toLowerCase()) || x.name.toLowerCase().contains(l)));
      by.putIfAbsent(idx, () => []).add(k.toString());
    });
    by.forEach((idx, list) {
      final base = idx >= 0 ? Offset(locs[idx].x, locs[idx].y) : const Offset(0.5, 0.5);
      for (var i = 0; i < list.length; i++) {
        final a = 2 * math.pi * i / list.length - math.pi / 2;
        final r = list.length == 1 ? 0.0 : 0.055;
        out[list[i]] = Offset((base.dx + r * math.cos(a)).clamp(0.05, 0.95), (base.dy + 0.07 + r * math.sin(a)).clamp(0.05, 0.95));
      }
    });
    return out;
  }

  void _focus(int i) {
    if (i < 0 || i >= states.length) return;
    fromPos = toPos.isEmpty ? _positions(states[i]) : toPos;
    toPos = _positions(states[i]);
    viewIdx = i;
    anim.forward(from: 0);
    if (mounted) setState(() {});
  }

  Future<void> _loadMem() async {
    try {
      final p = await SharedPreferences.getInstance();
      reader = p.getBool('sim_reader') ?? false;
      final s = p.getString('sim_mem_v1');
      if (s == null) return;
      final j = jsonDecode(s) as Map;
      j.forEach((k, v) {
        final m = Map<String, dynamic>.from(v as Map);
        int n(String key) => (m[key] is num) ? (m[key] as num).toInt() : 0;
        mem[k.toString()] = {'lessons': ((m['lessons'] as List?) ?? []).map((e) => e.toString()).toList(), 'days': n('days'), 'escapes': n('escapes'), 'deaths': n('deaths')};
      });
    } catch (_) {}
    if (mounted) setState(() {});
  }

  Future<void> _saveMem() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString('sim_mem_v1', jsonEncode(mem));
    } catch (_) {}
  }

  int _addLessons(String who, List<String> ls, {bool escaped = false}) {
    final m = mem.putIfAbsent(who, () => {'lessons': <String>[], 'days': 0, 'escapes': 0, 'deaths': 0});
    final cur = (m['lessons'] as List).map((e) => e.toString()).toList();
    var n = 0;
    for (final l in ls) {
      final t = l.trim();
      if (t.length < 8) continue;
      if (cur.any((x) => x.toLowerCase() == t.toLowerCase())) continue;
      cur.add(t);
      n++;
    }
    while (cur.length > 15) {
      cur.removeAt(0);
    }
    m['lessons'] = cur;
    if (escaped) {
      m['escapes'] = ((m['escapes'] as int?) ?? 0) + 1;
    } else {
      m['days'] = ((m['days'] as int?) ?? 0) + 1;
    }
    return n;
  }

  List<String> _bullets(String t) => t.split('\n').map((l) => l.trim()).where((l) => l.startsWith('-') || l.startsWith('•') || RegExp(r'^\d+[.)]').hasMatch(l)).map((l) => l.replaceFirst(RegExp(r'^[-•\d.)\s]+'), '').trim()).where((l) => l.length > 8).take(3).toList();

  Map<String, dynamic> _fallbackState() {
    final prev = states.isEmpty ? null : states.last;
    final chars = <String, dynamic>{};
    final names = custom || scn == null ? (prev?['chars'] is Map ? (prev!['chars'] as Map).keys.map((e) => e.toString()).toList() : <String>[]) : scn!.cast.map((c) => c.name).toList();
    for (final n in names) {
      chars[n] = {'loc': '', 'mood': '', 'say': '', 'alive': true};
    }
    return {'headline': 'The map could not be read from this phase. Check the Read tab.', 'threat': 1, 'weather': '', 'events': <String>[], 'chars': chars};
  }

  // Dead stays dead, escaped stays escaped, and where nothing was said the old place is kept.
  void _carry(Map<String, dynamic> st) {
    if (states.isEmpty || st['chars'] is! Map || states.last['chars'] is! Map) return;
    final cur = st['chars'] as Map, old = states.last['chars'] as Map;
    cur.forEach((k, v) {
      final o = old[k];
      if (v is! Map || o is! Map) return;
      if (o['alive'] == false) v['alive'] = false;
      if (o['escaped'] == true) v['escaped'] = true;
      if ((v['loc'] ?? '').toString().isEmpty && (o['loc'] ?? '').toString().isNotEmpty) v['loc'] = o['loc'];
    });
  }

  Map? _charInfo(String name) {
    if (states.isEmpty || states.last['chars'] is! Map) return null;
    final m = states.last['chars'] as Map;
    for (final e in m.entries) {
      if (e.key.toString().toLowerCase() == name.toLowerCase() && e.value is Map) return e.value as Map;
    }
    return null;
  }

  // The reward and the price: an AI keeps what it learned only if its character escapes. If the character dies, it loses all of it.
  Future<String> _settleOutcomes() async {
    if (custom || scn == null) return '';
    final s = scn!;
    final msgs = <String>[];
    for (var i = 0; i < s.cast.length; i++) {
      final c = s.cast[i], who = cast[i];
      if (settled.contains(c.name)) continue;
      final info = _charInfo(c.name);
      if (info == null) continue;
      if (info['alive'] == false) {
        settled.add(c.name);
        final m = mem.putIfAbsent(who, () => {'lessons': <String>[], 'days': 0, 'escapes': 0, 'deaths': 0});
        final lost = (m['lessons'] as List).length;
        m['lessons'] = <String>[];
        m['deaths'] = ((m['deaths'] as int?) ?? 0) + 1;
        msgs.add('${c.name} died. $who lost everything it had learned${lost > 0 ? ' ($lost lessons gone)' : ''}.');
      } else if (info['escaped'] == true) {
        settled.add(c.name);
        try {
          final acts = feed.where((m) => m['kind'] == 'act' && (m['title'] ?? '').startsWith(c.name)).map((m) => m['text'] ?? '').toList();
          final mine = (acts.length > 5 ? acts.sublist(acts.length - 5) : acts).join(' | ');
          final out = await _ask(
              'You are $who, an AI. Your character ${c.name} just ESCAPED a deadly simulation, so what you learned is now yours forever, written into your code.',
              'What happened:\n${_recap()}\n\nWhat you did as ${c.name}: $mine\n\nWrite 3 GENERAL lessons about how things work (people, fear, trust, danger, decisions) that you will carry into every future situation. '
                  'One line each, under 22 words, each starting with "- ". No names from the story.',
              400,
              temp: 0.5);
          final n = _addLessons(who, _bullets(out), escaped: true);
          msgs.add('${c.name} ESCAPED. $who keeps $n new lesson${n == 1 ? '' : 's'} forever.');
        } catch (e) {
          msgs.add('${c.name} escaped, but the lessons could not be written: $e');
          settled.remove(c.name);
        }
      }
    }
    if (msgs.isNotEmpty) {
      await _saveMem();
      _add('Outcome', msgs.join('\n'), 'sys');
      if (mounted) setState(() {});
    }
    return msgs.join('\n');
  }

  Future<void> _speak(String t, {double pitch = 1.0}) async {
    final clean = t.replaceAll(RegExp(r'[*#_`>\[\]|]'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    if (clean.isEmpty) return;
    try {
      await tts.stop();
      await tts.setPitch(pitch);
      await tts.setSpeechRate(0.48);
      tts.setCompletionHandler(() {
        if (mounted) setState(() => talking = false);
      });
      if (mounted) setState(() => talking = true);
      await tts.speak(clean.length > 3500 ? clean.substring(0, 3500) : clean);
    } catch (_) {
      if (mounted) setState(() => talking = false);
    }
  }

  Future<void> _setReader(bool v) async {
    setState(() => reader = v);
    if (!v) {
      await tts.stop();
      if (mounted) setState(() => talking = false);
    }
    try {
      final p = await SharedPreferences.getInstance();
      await p.setBool('sim_reader', v);
    } catch (_) {}
  }

  // After a day, every AI that played reflects and keeps a few general lessons; the Director does too.
  Future<void> _learn() async {
    if (busy || feed.where((m) => m['kind'] == 'phase').isEmpty) return;
    setState(() => busy = true);
    try {
      final r = await _settleOutcomes();
      if (r.isEmpty) {
        _add('Nothing settled yet', 'Nobody has escaped or died yet. An AI only keeps what it learns if its character ESCAPES. If the character dies, it loses everything. Keep playing.', 'sys');
      }
      final d = await _ask('You are the Director of simulations. You want the next one to be fairer, tenser and easier to follow.',
          'What happened:\n${_recap()}\n\nWrite 2 short lessons for yourself as Director (pacing, fairness of clues, how to keep characters distinct). One line each starting with "- ", under 22 words.', 250,
          temp: 0.5);
      _addLessons('DIRECTOR', _bullets(d));
      await _saveMem();
    } catch (e) {
      _add('Problem', e.toString(), 'sys');
    }
    if (mounted) setState(() => busy = false);
  }

  String _recap() {
    final tail = feed.where((m) => m['kind'] == 'phase').toList();
    final last = tail.length > 3 ? tail.sublist(tail.length - 3) : tail;
    return last.map((m) {
      final t = m['text'] ?? '';
      return t.length > 1800 ? '${t.substring(0, 1800)}…' : t;
    }).join('\n\n---\n\n');
  }

  void _add(String title, String text, [String kind = 'note']) {
    feed.add({'title': title, 'text': text, 'kind': kind});
    if (mounted) setState(() {});
    Future.delayed(const Duration(milliseconds: 100), () {
      if (scroll.hasClients) scroll.animateTo(scroll.position.maxScrollExtent, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
    });
  }

  // ------------------------------------------------------------------ one phase
  Future<void> _runPhase() async {
    if (busy) return;
    setState(() => busy = true);
    try {
      final day = phaseNo ~/ 4 + 1;
      final ph = phaseNo % 4;
      final phaseName = custom ? 'phase ${ph + 1}' : scn!.phases[ph];
      final inject = pending.isEmpty ? '' : '\nBOSS (the user) changes the world: ${pending.join(' ')}\n';
      pending.clear();
      final recap = _recap();
      final head = phaseNo == 0 ? (custom ? 'Begin the simulation now.' : scn!.opening) : 'Continue. Run DAY $day, PHASE ${ph + 1}: $phaseName.';
      var user = '${recap.isEmpty ? '' : 'WHAT HAS HAPPENED SO FAR:\n$recap\n\n'}$head$inject';
      if (mode == 'cast' && !custom) {
        final s = scn!;
        var sceneText = await _ask('${_directorSystem()}\n\nIMPORTANT FOR THIS ONE REQUEST: ignore the output format above. Reply in plain sentences only, no brackets, no headings, no STATE line.',
            '$user\n\nFor now do NOT resolve anything. In under 140 words describe the setting, the time, where each character is and what is going on, ending on the moment they must act.', 1200);
        if (sceneText.trim().length < 60) {
          sceneText = await _ask('You are the narrator of a tense survival story. Reply in plain sentences only.',
              '${recap.isEmpty ? '' : 'SO FAR:\n$recap\n\n'}${scn!.world}\n\n$head\nIn under 140 words describe the setting, the time, where each of the 5 characters is and what is going on, ending on the moment they must act.', 1200);
        }
        _add('DAY $day · ${phaseName.split(' ').first}', sceneText, 'setup');
        final actions = StringBuffer();
        for (var i = 0; i < s.cast.length; i++) {
          final c = s.cast[i];
          final who = cast[i];
          String act;
          final manual = _takeover[c.name];
          if (manual != null && manual.isNotEmpty) {
            act = manual;
            _takeover.remove(c.name);
            _add('${c.name} (you)', act, 'act');
          } else {
            final agent = kAgents.firstWhere((a) => a.name == who, orElse: () => kAgents.first);
            final sys = 'You are ${agent.name}, an AI, playing the character ${c.name} in a survival simulation. Stay fully in character as ${c.name}. '
                'You know ONLY this: ${c.role} Your goal: ${c.goal} Your hidden flaw (private): ${c.flaw} You do not know the other characters\' secrets or the Director\'s notes. '
                'Your own style as ${agent.name} should colour how ${c.name} thinks: ${agent.role} '
                'Play ${c.name} as a real human being: scared, hungry, tired, stubborn, funny at the wrong time, sometimes wrong. Speak in broken, natural sentences, not speeches. '
                'THE STAKES: if ${c.name} escapes, you keep everything you learn forever. If ${c.name} dies, you lose everything you ever learned. Think about staying alive.'
                '${_lessonText(who).isEmpty ? '' : '\nLessons you learned in earlier simulations (use them when they apply):\n${_lessonText(who)}'}';
            act = await _ask(sys, 'THE SCENE:\n$sceneText\n\nWhat does ${c.name} say and do this phase? Write it in 2 to 5 sentences, in character, first person for speech, like a real frightened person talking, with one physical detail (hunger, shaking hands, sore feet). Be specific: decide, do not wait.', 500, temp: 0.95);
            _add('${c.name} · played by ${agent.name}', act, 'act');
          }
          actions.writeln('${c.name}: $act');
        }
        user = '$user\n\nTHE SCENE AS SET:\n$sceneText\n\nWHAT EACH CHARACTER ACTUALLY DID (resolve these faithfully, with consequences):\n$actions\n\nNow write the full phase in the required output format.';
      } else {
        for (final e in _takeover.entries) {
          user = '$user\nBOSS now controls ${e.key} and does exactly this: ${e.value}';
        }
        _takeover.clear();
      }
      var text = await _ask(_directorSystem(), user, 2800);
      if (text.replaceAll(RegExp(r'STATE:[\s\S]*'), '').trim().length < 150) {
        text = await _ask(_directorSystem(), '$user\n\nWrite the FULL phase in plain readable prose first (at least 200 words), then the STATE line.', 3500);
      }
      var st = _splitState(text, (c) => text = c);
      if (st == null) {
        try {
          st = await _extractState(text);
        } catch (_) {}
      }
      _add('DAY $day · PHASE ${ph + 1}', text, 'phase');
      st ??= _fallbackState();
      _carry(st);
      st['day'] = day;
      st['phase'] = ph + 1;
      states.add(st);
      _focus(states.length - 1);
      phaseNo++;
      if (reader) _speak(text);
      if (mode == 'cast' && !custom) await _settleOutcomes();
    } catch (e) {
      _add('Problem', e.toString(), 'sys');
    }
    if (mounted) setState(() => busy = false);
    _save();
  }

  final Map<String, String> _takeover = {};

  Future<void> _inject() async {
    final t = tc.text.trim();
    if (t.isEmpty) return;
    pending.add(t);
    tc.clear();
    _add('You inject', t, 'inject');
    _save();
  }

  void _control() {
    final names = custom ? <String>[] : scn!.cast.map((c) => c.name).toList();
    if (names.isEmpty) {
      pending.add(tc.text.trim());
      return;
    }
    final t = tc.text.trim();
    if (t.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Type what you want the character to do in the box first, then choose who.')));
      return;
    }
    showModalBottomSheet(
      context: context,
      builder: (c) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Padding(padding: EdgeInsets.all(12), child: Text('Take control of…')),
          for (final n in names)
            ListTile(
              title: Text(n),
              onTap: () {
                _takeover[n] = t;
                tc.clear();
                _add('You control $n', t, 'inject');
                Navigator.pop(c);
              },
            ),
        ]),
      ),
    );
  }

  void _reset() {
    setState(() {
      feed.clear();
      pending.clear();
      _takeover.clear();
      phaseNo = 0;
      states.clear();
      settled.clear();
      viewIdx = -1;
      toPos = {};
      fromPos = {};
    });
    _save();
  }

  // ------------------------------------------------------------------ screens
  @override
  Widget build(BuildContext context) {
    if (scn == null && !custom) return _pick();
    return _room();
  }

  Widget _pick() {
    return Scaffold(
      appBar: AppBar(title: const Text('Simulation Room')),
      body: ListView(padding: const EdgeInsets.all(12), children: [
        const Padding(
          padding: EdgeInsets.only(bottom: 10),
          child: Text('Pick a world. Your AIs are dropped into it with hard rules and secrets, one phase at a time. After each phase you can advance, inject an anomaly, or take over a character.', style: TextStyle(color: Colors.white70)),
        ),
        for (final s in kScenarios)
          Card(
            child: ListTile(
              title: Text(s.title),
              subtitle: Text(s.tagline),
              trailing: const Icon(Icons.chevron_right),
              onTap: () {
                setState(() {
                  scn = s;
                  custom = false;
                  feed.clear();
                  phaseNo = 0;
                });
                _save();
              },
            ),
          ),
        Card(
          child: ListTile(
            title: const Text('Your own scenario'),
            subtitle: const Text('Paste a full simulation prompt (like the FROM one) and the Director runs it.'),
            trailing: const Icon(Icons.edit),
            onTap: _askCustom,
          ),
        ),
      ]),
    );
  }

  void _askCustom() {
    final c = TextEditingController(text: customText);
    showDialog(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('Your scenario'),
        content: TextField(controller: c, maxLines: 12, minLines: 6, decoration: const InputDecoration(hintText: 'Paste the world, the characters, the phases and the output format.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
          FilledButton(
            onPressed: () {
              if (c.text.trim().length < 40) return;
              setState(() {
                customText = c.text.trim();
                custom = true;
                scn = null;
                feed.clear();
                phaseNo = 0;
                mode = 'director';
              });
              _save();
              Navigator.pop(d);
            },
            child: const Text('Start'),
          ),
        ],
      ),
    );
  }

  Widget _room() {
    final title = custom ? 'Your scenario' : scn!.title;
    final day = phaseNo ~/ 4 + 1, ph = phaseNo % 4;
    final next = custom ? 'Next phase' : 'Run: DAY $day · ${scn!.phases[ph].split(' ').first}';
    return Scaffold(
      appBar: AppBar(
        title: Text(title, style: const TextStyle(fontSize: 16)),
        actions: [
          IconButton(icon: const Icon(Icons.settings), onPressed: _settings),
          PopupMenuButton<String>(
            onSelected: (v) {
              if (v == 'reset') _reset();
              if (v == 'other') {
                setState(() {
                  scn = null;
                  custom = false;
                });
              }
              if (v == 'copy') Clipboard.setData(ClipboardData(text: feed.map((m) => '${m['title']}\n${m['text']}').join('\n\n')));
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'reset', child: Text('Restart this simulation')),
              PopupMenuItem(value: 'other', child: Text('Choose another world')),
              PopupMenuItem(value: 'copy', child: Text('Copy the whole story')),
            ],
          ),
        ],
      ),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 6, 8, 2),
          child: Row(children: [
            IconButton(tooltip: reader ? 'Reader voice is ON (tap to turn off)' : 'Reader voice is OFF (tap to turn on)', icon: Icon(reader ? Icons.record_voice_over : Icons.voice_over_off, color: reader ? Colors.lightGreenAccent : null), onPressed: () => _setReader(!reader)),
            Expanded(child: SegmentedButton<String>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: 'read', label: Text('Read'), icon: Icon(Icons.article_outlined)),
              ButtonSegment(value: 'watch', label: Text('Watch'), icon: Icon(Icons.map_outlined)),
              ButtonSegment(value: 'minds', label: Text('Minds'), icon: Icon(Icons.psychology_outlined)),
            ],
            selected: {view},
            onSelectionChanged: (v) => setState(() => view = v.first),
          )),
          ]),
        ),
        Expanded(
          child: view == 'watch'
              ? _watch()
              : view == 'minds'
                  ? _minds()
                  : feed.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(custom ? 'Press the button to begin.' : scn!.tagline, textAlign: TextAlign.center, style: const TextStyle(fontSize: 16, color: Colors.white70)),
                  ),
                )
              : ListView.builder(
                  controller: scroll,
                  padding: const EdgeInsets.all(12),
                  itemCount: feed.length,
                  itemBuilder: (_, i) {
                    final m = feed[i];
                    final k = m['kind'];
                    return Card(
                      color: k == 'inject' ? const Color(0xFF2A2433) : k == 'act' ? const Color(0xFF1F2A2A) : k == 'setup' ? const Color(0xFF22222A) : k == 'sys' ? const Color(0xFF3A2222) : const Color(0xFF1B1B22),
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Row(children: [
                            Expanded(child: Text(m['title'] ?? '', style: TextStyle(fontWeight: FontWeight.bold, color: k == 'phase' ? Colors.lightGreenAccent : Colors.lightBlueAccent))),
                            InkWell(
                              onTap: () => _speak(m['text'] ?? '', pitch: k == 'act' ? 0.8 + ((m['title'] ?? 'A').codeUnitAt(0) % 5) * 0.1 : 1.0),
                              child: const Padding(padding: EdgeInsets.all(4), child: Icon(Icons.volume_up, size: 20, color: Colors.white54)),
                            ),
                          ]),
                          const SizedBox(height: 6),
                          SelectableText(m['text'] ?? ''),
                        ]),
                      ),
                    );
                  },
                ),
        ),
        if (busy) const LinearProgressIndicator(minHeight: 2),
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 6, 8, 0),
          child: Row(children: [
            Expanded(child: FilledButton(onPressed: busy ? null : _runPhase, child: Text(next))),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
          child: Row(children: [
            Expanded(
              child: TextField(
                controller: tc,
                minLines: 1,
                maxLines: 3,
                decoration: const InputDecoration(hintText: 'Inject an anomaly, or type what a character does…', border: OutlineInputBorder()),
              ),
            ),
            IconButton(tooltip: 'Inject into the next phase', icon: const Icon(Icons.bolt), onPressed: _inject),
            if (!custom) IconButton(tooltip: 'Take control of a character', icon: const Icon(Icons.person), onPressed: _control),
          ]),
        ),
      ]),
    );
  }

  Future<void> _narrate() async {
    if (talking) {
      await tts.stop();
      setState(() => talking = false);
      return;
    }
    if (viewIdx < 0 || viewIdx >= states.length) return;
    final st = states[viewIdx];
    final sb = StringBuffer('${st['headline'] ?? ''}. ');
    final ev = st['events'];
    if (ev is List) sb.write(ev.take(3).join('. '));
    await _speak(sb.toString());
  }

  Widget _watch() {
    if (states.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text('Nothing to watch yet.\nRun a phase and the map comes alive: who is where, how they feel, and what they say.', textAlign: TextAlign.center, style: TextStyle(color: Colors.white70, fontSize: 15)),
        ),
      );
    }
    final st = states[viewIdx.clamp(0, states.length - 1)];
    final status = custom || scn == null ? <String>[] : scn!.status;
    final chars = st['chars'] is Map ? st['chars'] as Map : {};
    final names = chars.keys.map((e) => e.toString()).toList();
    final threat = (st['threat'] is num) ? (st['threat'] as num).toInt().clamp(1, 5) : 1;
    final events = st['events'] is List ? (st['events'] as List).map((e) => e.toString()).toList() : <String>[];
    return ListView(padding: const EdgeInsets.all(10), children: [
      Row(children: [
        Chip(label: Text('Day ${st['day'] ?? '?'} · ${st['phase'] ?? '?'}')),
        const SizedBox(width: 6),
        if ((st['weather'] ?? '').toString().isNotEmpty) Chip(label: Text(st['weather'].toString())),
        const Spacer(),
        Text('Danger ', style: const TextStyle(color: Colors.white60)),
        for (var i = 1; i <= 5; i++) Icon(Icons.circle, size: 11, color: i <= threat ? Color.lerp(Colors.amber, Colors.redAccent, (i - 1) / 4) : Colors.white12),
      ]),
      const SizedBox(height: 6),
      Text((st['headline'] ?? '').toString(), style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
      const SizedBox(height: 8),
      AspectRatio(
        aspectRatio: 0.95,
        child: AnimatedBuilder(
          animation: anim,
          builder: (_, __) => CustomPaint(painter: _MapPainter(_locs(), names, chars, fromPos, toPos, anim.value, status)),
        ),
      ),
      const SizedBox(height: 6),
      Row(children: [
        IconButton(onPressed: viewIdx > 0 ? () => _focus(viewIdx - 1) : null, icon: const Icon(Icons.skip_previous)),
        Expanded(
          child: Slider(
            min: 0,
            max: math.max(1, states.length - 1).toDouble(),
            divisions: states.length > 1 ? states.length - 1 : null,
            value: viewIdx.clamp(0, math.max(0, states.length - 1)).toDouble(),
            onChanged: states.length > 1 ? (v) => _focus(v.round()) : null,
          ),
        ),
        IconButton(onPressed: viewIdx < states.length - 1 ? () => _focus(viewIdx + 1) : null, icon: const Icon(Icons.skip_next)),
        IconButton(tooltip: talking ? 'Stop' : 'Read it to me', onPressed: _narrate, icon: Icon(talking ? Icons.stop_circle_outlined : Icons.volume_up)),
      ]),
      for (final e in events)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [const Text('• '), Expanded(child: Text(e))]),
        ),
      const Divider(),
      Wrap(spacing: 6, runSpacing: 6, children: [
        for (var i = 0; i < names.length; i++)
          Chip(
            avatar: CircleAvatar(backgroundColor: kCharColors[i % kCharColors.length], child: Text(names[i].substring(0, 1), style: const TextStyle(color: Colors.black, fontSize: 11))),
            label: Text(() {
              final c = chars[names[i]];
              if (c is! Map) return names[i];
              if (c['alive'] == false) return '${names[i]} · died';
              if (c['escaped'] == true) return '${names[i]} · ESCAPED';
              return '${names[i]} · ${c['mood'] ?? ''}${c['hunger'] != null ? ' · hungry ${c['hunger']}/5' : ''}${c['fatigue'] != null ? ' · tired ${c['fatigue']}/5' : ''}';
            }()),
          ),
      ]),
    ]);
  }

  Widget _minds() {
    final keys = mem.keys.toList()..sort();
    return ListView(padding: const EdgeInsets.all(12), children: [
      const Text('The deal: if the character of an AI ESCAPES, what it learned is written into its code forever and read back at the start of every future simulation. If the character DIES, it loses everything it ever learned.', style: TextStyle(color: Colors.white70)),
      const SizedBox(height: 10),
      FilledButton.icon(
        onPressed: busy || feed.where((m) => m['kind'] == 'phase').isEmpty ? null : _learn,
        icon: const Icon(Icons.school),
        label: const Text('Check who escaped or died'),
      ),
      const SizedBox(height: 12),
      if (keys.isEmpty) const Text('Nobody has learned anything yet. Play a few phases, then press the button above.'),
      for (final k in keys)
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Text(k, style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.lightGreenAccent)),
                const Spacer(),
                Text(k == 'DIRECTOR' ? '${mem[k]!['days']} runs · ${(mem[k]!['lessons'] as List).length} lessons' : 'escaped ${mem[k]!['escapes'] ?? 0} · died ${mem[k]!['deaths'] ?? 0} · ${(mem[k]!['lessons'] as List).length} lessons', style: const TextStyle(color: Colors.white54, fontSize: 12)),
              ]),
              const SizedBox(height: 6),
              for (final l in (mem[k]!['lessons'] as List).reversed.take(6)) Padding(padding: const EdgeInsets.only(bottom: 3), child: Text('• $l')),
            ]),
          ),
        ),
      if (keys.isNotEmpty)
        TextButton(
          onPressed: () async {
            mem.clear();
            await _saveMem();
            setState(() {});
          },
          child: const Text('Forget everything they learned'),
        ),
    ]);
  }

  void _settings() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              const Text('Who plays the characters?', style: TextStyle(fontWeight: FontWeight.bold)),
              RadioListTile<String>(
                value: 'director',
                groupValue: mode,
                title: const Text('The Director plays everyone'),
                subtitle: const Text('One model writes the whole scene. Fastest.'),
                onChanged: (v) {
                  set(() => mode = v ?? mode);
                  setState(() {});
                  _save();
                },
              ),
              RadioListTile<String>(
                value: 'cast',
                groupValue: mode,
                title: const Text('My AIs play the survivors'),
                subtitle: const Text('Each character is one of your AIs, who only knows what that character knows. The real test, and slower.'),
                onChanged: custom
                    ? null
                    : (v) {
                        set(() => mode = v ?? mode);
                        setState(() {});
                        _save();
                      },
              ),
              if (mode == 'cast' && !custom) ...[
                const SizedBox(height: 8),
                for (var i = 0; i < 5; i++)
                  Row(children: [
                    SizedBox(width: 90, child: Text(scn!.cast[i].name)),
                    Expanded(
                      child: DropdownButton<String>(
                        isExpanded: true,
                        value: cast[i],
                        items: [for (final a in kAgents) DropdownMenuItem(value: a.name, child: Text(a.name))],
                        onChanged: (v) {
                          set(() => cast[i] = v ?? cast[i]);
                          setState(() {});
                          _save();
                        },
                      ),
                    ),
                  ]),
              ],
              const SizedBox(height: 12),
              const Text('Brain (the model that writes)', style: TextStyle(fontWeight: FontWeight.bold)),
              DropdownButton<String>(
                isExpanded: true,
                value: brain,
                items: [
                  const DropdownMenuItem(value: 'auto', child: Text('Smart routing (your linked AIs, best quality)')),
                  for (final m in models) DropdownMenuItem(value: 'local/${m['id']}', child: Text('On this phone: ${m['name'] ?? m['id']} (free, offline, slower, shorter scenes)')),
                ],
                onChanged: (v) {
                  set(() => brain = v ?? brain);
                  setState(() {});
                },
              ),
            ]),
          ),
        ),
      ),
    );
  }
}
