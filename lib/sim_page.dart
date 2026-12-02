import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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

class SimPage extends StatefulWidget {
  const SimPage({super.key});
  @override
  State<SimPage> createState() => _SimPageState();
}

class _SimPageState extends State<SimPage> {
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

  @override
  void initState() {
    super.initState();
    _load();
    _models();
  }

  @override
  void dispose() {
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
    } catch (_) {}
    if (mounted) setState(() {});
  }

  Future<void> _save() async {
    try {
      final p = await SharedPreferences.getInstance();
      final keep = feed.length > 60 ? feed.sublist(feed.length - 60) : feed;
      await p.setString('sim_v1', jsonEncode({'id': custom ? 'custom' : scn?.id, 'custom': customText, 'mode': mode, 'phaseNo': phaseNo, 'cast': cast, 'feed': keep}));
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
          'Do not ask what to do next: the app will ask the user.\n\nSCENARIO:\n$customText';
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
    return b.toString();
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
        final sceneText = await _ask(_directorSystem(), '$user\n\nFor now do NOT resolve anything. In under 140 words describe the setting, the time, where each character is and what is going on, ending on the moment they must act.', 700);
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
                'Your own style as ${agent.name} should colour how ${c.name} thinks: ${agent.role}';
            act = await _ask(sys, 'THE SCENE:\n$sceneText\n\nWhat does ${c.name} say and do this phase? Write it in 2 to 5 sentences, in character, first person for speech. Be specific and a little risky: decide, do not wait.', 500, temp: 0.95);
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
      final text = await _ask(_directorSystem(), user, 2600);
      _add('DAY $day · PHASE ${ph + 1}', text, 'phase');
      phaseNo++;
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
        Expanded(
          child: feed.isEmpty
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
                          Text(m['title'] ?? '', style: TextStyle(fontWeight: FontWeight.bold, color: k == 'phase' ? Colors.lightGreenAccent : Colors.lightBlueAccent)),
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
