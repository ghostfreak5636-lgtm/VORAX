import 'package:shared_preferences/shared_preferences.dart';

import '../lib/context_builder.dart';
import '../lib/memory_engine.dart';
import '../lib/mission_engine.dart';
import '../lib/personalization.dart';
import 'harness.dart';

// What the model is told about the owner, and whether a mission survives a restart.
Future<void> run(Harness h) async {
  h.group('Context: what the chat is told');
  final prefs = await SharedPreferences.getInstance();
  await prefs.clear();

  h.t('nothing known means no block at all', (await ContextBuilder.block()).isEmpty);

  final mem = MemoryEngine();
  await mem.load();
  await mem.add('Uses a Samsung phone and builds with Gradle', approved: true);
  await mem.add('Prefers short answers before detail', approved: true);
  await mem.add('A draft nobody approved', approved: false);
  await mem.add('My bank pin is 1234', approved: true, private: true);

  final block = await ContextBuilder.block();
  h.t('an approved memory reaches the prompt', block.contains('Samsung phone'), block);
  h.t('a draft memory stays out', !block.contains('draft nobody approved'), block);
  h.t('a private memory stays on the phone', !block.contains('bank pin'), block);
  h.t('the block explains itself to the model', block.contains('What you already know about this user'), block);

  await prefs.setString('memoryNotes', '- likes strong coffee');
  final withLegacy = await ContextBuilder.block();
  h.t('the old notes are included when asked for', withLegacy.contains('strong coffee'), withLegacy);
  final withoutLegacy = await ContextBuilder.block(legacy: false);
  h.t('the old notes can be left out (the chat adds them itself)', !withoutLegacy.contains('strong coffee'), withoutLegacy);

  final same = await ContextBuilder.block(legacy: false);
  h.t('the same memory is not repeated twice', '- Uses a Samsung phone and builds with Gradle'.allMatches(same).length == 1);

  final person = await Personalizer.load();
  await person.setOwner(name: 'Thabo');
  await person.addGoal('ship VORAX 2.0');
  await person.addProject('VORAX');
  final withProfile = await ContextBuilder.block();
  h.t('the owner name reaches the prompt', withProfile.contains('Thabo'), withProfile);
  h.t('an active goal reaches the prompt', withProfile.contains('ship VORAX 2.0'), withProfile);
  h.t('an active project reaches the prompt', withProfile.contains('Active projects: VORAX'), withProfile);

  final huge = await ContextBuilder.block(maxChars: 40);
  h.t('a small budget really cuts the block', huge.length < 400, '${huge.length}');

  h.group('Context: an explicit "remember that"');
  h.t('"remember that ..." is captured', ContextBuilder.rememberRequest('Remember that I use a Samsung') == 'I use a Samsung');
  h.t('lower case works', ContextBuilder.rememberRequest('remember, my daughter is called Naledi') == 'my daughter is called Naledi');
  h.t('"note that ..." works', ContextBuilder.rememberRequest('note that the release build needs SAFE_MODE=0') == 'the release build needs SAFE_MODE=0');
  h.t('a trailing question mark is dropped', ContextBuilder.rememberRequest('remember that I like dark themes?') == 'I like dark themes');
  h.t('a passing mention is not a memory', ContextBuilder.rememberRequest('I remember that film, it was good') == null);
  h.t('a plain question is not a memory', ContextBuilder.rememberRequest('what do you remember about me?') == null);
  h.t('an empty instruction is refused', ContextBuilder.rememberRequest('remember that ') == null);
  h.t('a giant instruction is refused', ContextBuilder.rememberRequest('remember that ${'x' * 500}') == null);

  h.group('Missions survive a restart');
  await MissionStore.clear();
  h.t('no saved mission at first', (await MissionStore.load()) == null);

  final engine = MissionEngine(
    workers: const ['JARVIS'],
    execute: (task, goal, worker) async {
      await Future<void>.delayed(const Duration(milliseconds: 5));
      return TaskRun.ok('done', worker: worker);
    },
  );
  final plan = [
    MissionTask(id: 't1', title: 'one', prompt: 'do one'),
    MissionTask(id: 't2', title: 'two', prompt: 'do two', deps: ['t1']),
  ];
  await engine.start('ship the release', plan);
  final snap = engine.snapshot();
  await MissionStore.save(snap);
  final back = await MissionStore.load();
  h.t('the saved mission comes back', back != null && back.goal == 'ship the release' && back.tasks.length == 2);

  // A task that was running when the phone died must come back as todo, never as done.
  final stuck = MissionSnapshot(
    id: 'm1',
    goal: 'half finished',
    created: 1,
    updated: 2,
    tasks: [
      MissionTask(id: 't1', title: 'done', prompt: 'p', state: TaskState.completed, report: 'ok'),
      MissionTask(id: 't2', title: 'cut off', prompt: 'p', state: TaskState.running, worker: 'JARVIS'),
    ],
  );
  await MissionStore.save(stuck);
  final resumed = await MissionStore.load();
  final revived = MissionEngine(workers: const ['JARVIS'], execute: (t, g, w) async => TaskRun.ok('again', worker: w));
  await revived.resume(resumed!);
  h.t('a task that was running goes back to the queue', revived.byId('t2')?.state != TaskState.completed, '${revived.byId('t2')?.state}');
  h.t('finished work stays finished', revived.byId('t1')?.state == TaskState.completed);

  await MissionStore.clear();
  h.t('clearing removes the saved mission', (await MissionStore.load()) == null);
}
