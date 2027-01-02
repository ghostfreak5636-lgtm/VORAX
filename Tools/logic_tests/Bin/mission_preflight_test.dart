import '../lib/mission_preflight.dart';
import 'harness.dart';

// The owner pressed Run and learned at step five that the engine had no agent called EDITH.
// The checklist must say that before anything is sent.
Future<void> run(Harness h) async {
  const agents = ['JARVIS', 'FRIDAY', 'ULTRON'];

  h.group('Preflight: the happy case');
  final ready = MissionPreflight.check(engine: true, agents: agents, chosen: ['JARVIS', 'FRIDAY'], laptop: true);
  h.t('nothing stops it', MissionPreflight.canRun(ready));
  h.t('four facts are reported', ready.length == 3, '${ready.length}');
  h.t('the engine is ok', ready.first.level == CheckLevel.ok, ready.first.line);
  h.t('the agent count is said', ready[1].line.contains('all registered'), ready[1].line);
  h.t('the laptop is ok', ready.last.level == CheckLevel.ok, ready.last.line);
  h.t('the summary says ready', MissionPreflight.summary(ready) == 'Ready to run.', MissionPreflight.summary(ready));

  h.group('Preflight: the agent that does not exist');
  final edith = MissionPreflight.check(engine: true, agents: agents, chosen: ['EDITH'], laptop: true);
  h.t('it stops the run', !MissionPreflight.canRun(edith));
  h.t('the missing name is shown', edith[1].line.contains('EDITH'), edith[1].line);
  h.t('what the engine has is shown', edith[1].line.contains('JARVIS'), edith[1].line);
  h.t('the summary leads with the fix', MissionPreflight.summary(edith).startsWith('Fix this first:'), MissionPreflight.summary(edith));
  h.t('a lower case tick is not a missing agent',
      MissionPreflight.canRun(MissionPreflight.check(engine: true, agents: agents, chosen: ['jarvis'], laptop: true)));

  h.group('Preflight: the engine is down');
  final down = MissionPreflight.check(engine: false, agents: const [], chosen: ['JARVIS'], laptop: true, engineError: 'connection refused');
  h.t('it stops the run', !MissionPreflight.canRun(down));
  h.t('the engine error is the reason', down.first.line.contains('connection refused'), down.first.line);
  h.t('no agent check is invented', down.length == 2, '${down.length}');

  h.group('Preflight: the engine has no agents');
  final none = MissionPreflight.check(engine: true, agents: const [], chosen: ['JARVIS'], laptop: true);
  h.t('it stops the run', !MissionPreflight.canRun(none));
  h.t('it says to register one', none[1].line.contains('register'), none[1].line);

  h.group('Preflight: nothing ticked');
  final noneTicked = MissionPreflight.check(engine: true, agents: agents, chosen: const [], laptop: true);
  h.t('it stops the run', !MissionPreflight.canRun(noneTicked));
  h.t('it says to tick one', noneTicked[1].line.contains('tick'), noneTicked[1].line);

  h.group('Preflight: no laptop is a warning, not a stop');
  final noLaptop = MissionPreflight.check(engine: true, agents: agents, chosen: ['JARVIS'], laptop: false);
  h.t('the run is still allowed', MissionPreflight.canRun(noLaptop), noLaptop.map((c) => c.line).join(' | '));
  h.t('the laptop check warns', noLaptop.last.level == CheckLevel.warn, noLaptop.last.line);
  h.t('it says file steps will fail', noLaptop.last.line.contains('will fail'), noLaptop.last.line);
  h.t('the summary carries the warning', MissionPreflight.summary(noLaptop).contains('warning'), MissionPreflight.summary(noLaptop));

  h.group('Preflight: an empty checklist');
  h.t('no checks means no summary', MissionPreflight.summary(const []).isEmpty);
  h.t('and nothing to stop', MissionPreflight.canRun(const []));

  h.group('Deliverable: notes are not a product');
  const goal = 'build me a video app I can sell';
  final notesOnly = MissionPreflight.deliverables(goal, [
    'write specs/shorter-uploader.md',
    'review threts into intel/auto-short/ultron.md',
  ]);
  h.t('a plan of documents stops a build goal', notesOnly.isStop, notesOnly.detail);
  h.t('it names the notes it found', notesOnly.detail.contains('.md'), notesOnly.detail);
  h.t('it says what a product file is', notesOnly.detail.contains('product'), notesOnly.detail);
  final real = MissionPreflight.deliverables(goal, [
    'write app/main.dart and app/pubspec.json',
    'run the app so the owner sees it',
  ]);
  h.t('a plan with code passes', !real.isStop, real.detail);
  h.t('it says which files', real.detail.contains('.dart'), real.detail);
  final thinking = MissionPreflight.deliverables('compare three routers for me', ['write notes.md']);
  h.t('a thinking goal may write notes', !thinking.isStop, thinking.detail);
  final roblox = MissionPreflight.deliverables('make a roblox game that earns robux', [
    'write Game/default.project.json and Game/src/Main.server.lua',
    'rojo_build into Game/Game.rbxlx',
  ]);
  h.t('a roblox plan counts as a product', !roblox.isStop, roblox.detail);
}
