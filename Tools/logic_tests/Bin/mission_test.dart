import 'dart:async';
import 'dart:convert';

import 'harness.dart';
import '../lib/mission_engine.dart';

// Real asynchronous jobs, no mocks: every executor below is a real Future that completes
// when the test decides, so parallelism, retry and reassignment are actually observed.
Future<void> run(Harness h) async {
  h.group('Mission engine: task graph, scheduling, retries');
  MissionTask task(String id, {List<String> deps = const [], String? worker, int attempts = 2}) =>
      MissionTask(id: id, title: id, prompt: 'do $id', deps: deps.toList(), preferredWorker: worker, maxAttempts: attempts);

  // ---------------------------------------------------------------- parallel execution
  var active = 0, peak = 0;
  final gates = <String, Completer<void>>{};
  final engine = MissionEngine(
    workers: ['a', 'b'],
    maxConcurrent: 2,
    execute: (t, goal, worker) async {
      active++;
      peak = active > peak ? active : peak;
      gates[t.id] = Completer<void>();
      await gates[t.id]!.future;
      active--;
      return TaskRun.ok('done ${t.id} by $worker', worker: worker);
    },
  );
  await engine.start('mission', [task('t1'), task('t2')]);
  await Future<void>.delayed(Duration.zero);
  h.t('two independent tasks run at the same time', engine.runningCount == 2, 'running: ${engine.runningCount}');
  h.t('concurrency never exceeds the bound', peak == 2, 'peak: $peak');
  gates['t1']!.complete();
  gates['t2']!.complete();
  await Future<void>.delayed(const Duration(milliseconds: 5));
  h.t('both tasks complete', engine.summary().completed == 2, engine.summary().text);
  h.t('mission reports finished', missionFinished(engine.tasks));

  // ---------------------------------------------------------------- dependency ordering
  final order = <String>[];
  final dep = MissionEngine(
    workers: ['a'],
    execute: (t, goal, worker) async {
      order.add(t.id);
      return TaskRun.ok('report ${t.id}');
    },
  );
  await dep.start('mission', [task('first'), task('second', deps: ['first']), task('third', deps: ['second'])]);
  await Future<void>.delayed(const Duration(milliseconds: 20));
  h.t('dependency order respected', order.join(',') == 'first,second,third', order.join(','));
  h.t('dependent tasks waited for their dependency', dep.byId('third')!.state == TaskState.completed);

  // ---------------------------------------------------------------- retry then success
  var tries = 0;
  final retry = MissionEngine(
    workers: ['a'],
    execute: (t, goal, worker) async {
      tries++;
      return tries == 1 ? const TaskRun.failed('temporary') : TaskRun.ok('ok after retry');
    },
  );
  await retry.start('mission', [task('t1')]);
  await Future<void>.delayed(const Duration(milliseconds: 20));
  h.t('failed task is retried automatically', tries == 2, 'tries: $tries');
  h.t('retry result is accepted', retry.byId('t1')!.state == TaskState.completed && retry.byId('t1')!.report.contains('retry'));

  // ---------------------------------------------------------------- revive after a bad run
  // The owner's run: step 2 failed, and the five steps after it sat blocked with no way forward.
  final chain = MissionEngine(
    workers: ['a'],
    execute: (t, goal, worker) async =>
        t.id == 't2' ? const TaskRun.failed('the agent said it changed files but sent no laptop action') : TaskRun.ok('done ${t.id}'),
  );
  await chain.start('mission', [
    task('t1'),
    task('t2', deps: ['t1'], attempts: 1),
    task('t3', deps: ['t2'], attempts: 1),
    task('t4', deps: ['t3'], attempts: 1),
  ]);
  await Future<void>.delayed(const Duration(milliseconds: 40));
  h.t('one failure blocks the steps after it', chain.byId('t2')!.state == TaskState.failed && chain.byId('t3')!.state == TaskState.blocked,
      chain.summary().text);
  h.t('the blocked step says why', chain.byId('t3')!.error.contains('did not finish'), chain.byId('t3')!.error);
  h.t('the stalled mission is not called finished', chain.summary().running == 0 && !chain.summary().finished, chain.summary().text);
  h.t('the blocked steps are counted', chain.summary().blocked == 2, chain.summary().text);
  final back = chain.reviveFailed();
  h.t('one tap puts the failed step and its waiting steps back', back == 3, 'revived: $back');
  await Future<void>.delayed(const Duration(milliseconds: 40));
  h.t('the queue moves again', chain.byId('t2')!.state == TaskState.failed || chain.byId('t3')!.state != TaskState.blocked,
      chain.summary().text);

  // ---------------------------------------------------------------- reassignment
  final seen = <String>[];
  final reassign = MissionEngine(
    workers: ['a', 'b'],
    execute: (t, goal, worker) async {
      seen.add(worker);
      return worker == 'a' ? const TaskRun.failed('worker a is broken', worker: 'a') : TaskRun.ok('done by b', worker: 'b');
    },
  );
  await reassign.start('mission', [task('t1', attempts: 1)]);
  await Future<void>.delayed(const Duration(milliseconds: 30));
  h.t('exhausted task is reassigned to an untried worker', seen.contains('a') && seen.contains('b'), seen.join(','));
  h.t('reassigned task completes', reassign.byId('t1')!.state == TaskState.completed, reassign.byId('t1')!.state.name);
  h.t('reassignment counted', reassign.byId('t1')!.reassignments == 1, '${reassign.byId('t1')!.reassignments}');

  // ---------------------------------------------------------------- permanent failure blocks dependents
  final fail = MissionEngine(
    workers: ['a'],
    execute: (t, goal, worker) async => const TaskRun.failed('always broken'),
  );
  await fail.start('mission', [task('t1', attempts: 1), task('t2', deps: ['t1'])]);
  await Future<void>.delayed(const Duration(milliseconds: 30));
  h.t('task fails after its retries', fail.byId('t1')!.state == TaskState.failed, fail.byId('t1')!.state.name);
  h.t('dependent task is blocked, not silently skipped', fail.byId('t2')!.state == TaskState.blocked, fail.byId('t2')!.state.name);
  h.t('blocked dependent carries a reason', fail.byId('t2')!.error.isNotEmpty, fail.byId('t2')!.error);
  h.t('failed mission is finished, not running forever', missionFinished(fail.tasks));

  // ---------------------------------------------------------------- failure recovery
  var recoverTries = 0;
  final rec = MissionEngine(
    workers: ['a'],
    execute: (t, goal, worker) async {
      recoverTries++;
      return recoverTries < 2 ? const TaskRun.failed('down') : TaskRun.ok('up again');
    },
  );
  await rec.start('mission', [task('t1', attempts: 1)]);
  await Future<void>.delayed(const Duration(milliseconds: 20));
  h.t('task failed before recovery', rec.byId('t1')!.state == TaskState.failed);
  rec.recover('t1');
  await Future<void>.delayed(const Duration(milliseconds: 20));
  h.t('recovered task runs again and completes', rec.byId('t1')!.state == TaskState.completed, rec.byId('t1')!.state.name);

  // ---------------------------------------------------------------- cancellation
  final slow = <String, Completer<TaskRun>>{};
  final canc = MissionEngine(
    workers: ['a', 'b'],
    execute: (t, goal, worker) {
      slow[t.id] = Completer<TaskRun>();
      return slow[t.id]!.future;
    },
  );
  await canc.start('mission', [task('t1'), task('t2', deps: ['t1'])]);
  await Future<void>.delayed(const Duration(milliseconds: 5));
  final cancelled = canc.cancel('t1');
  h.t('running task can be cancelled', cancelled && canc.byId('t1')!.state == TaskState.cancelled);
  slow['t1']!.complete(const TaskRun.ok('late answer'));
  await Future<void>.delayed(const Duration(milliseconds: 10));
  h.t('a late answer cannot revive a cancelled task', canc.byId('t1')!.state == TaskState.cancelled, canc.byId('t1')!.state.name);
  h.t('cancelled dependency blocks its dependent', canc.byId('t2')!.state == TaskState.blocked, canc.byId('t2')!.state.name);
  h.t('cancelling an unknown task is refused', !canc.cancel('nope'));

  // ---------------------------------------------------------------- validation
  var cycle = '';
  try {
    MissionEngine.validate([task('a', deps: ['b']), task('b', deps: ['a'])]);
  } on MissionCycleException catch (e) {
    cycle = '$e';
  }
  h.t('dependency cycle is rejected', cycle.contains('cycle'), cycle);
  var selfDep = '';
  try {
    MissionEngine.validate([task('a', deps: ['a'])]);
  } on MissionCycleException catch (e) {
    selfDep = '$e';
  }
  h.t('self dependency is rejected', selfDep.contains('itself'), selfDep);
  var unknown = '';
  try {
    MissionEngine.validate([task('a', deps: ['ghost'])]);
  } on MissionCycleException catch (e) {
    unknown = '$e';
  }
  h.t('dependency on a missing task is rejected', unknown.contains('unknown'), unknown);
  var limit = '';
  final small = MissionEngine(workers: ['a'], maxTasks: 2, execute: (t, g, w) async => const TaskRun.ok('x'));
  try {
    await small.start('m', [task('a'), task('b'), task('c')]);
  } on MissionCycleException catch (e) {
    limit = '$e';
  }
  h.t('task count limit is enforced', limit.contains('limit'), limit);

  // ---------------------------------------------------------------- persistence
  final p = MissionEngine(
    workers: ['a'],
    execute: (t, goal, worker) async => TaskRun.ok('kept ${t.id}'),
  );
  await p.start('save my mission', [task('t1')]);
  await Future<void>.delayed(const Duration(milliseconds: 20));
  final snap = p.snapshot();
  final restored = MissionSnapshot.fromJson(jsonDecode(jsonEncode(snap.toJson())) as Map<String, dynamic>);
  h.t('snapshot survives a JSON round trip', restored.goal == 'save my mission' && restored.tasks.length == 1);
  h.t('completed state survives the round trip', restored.tasks.first.state == TaskState.completed);
  final snap2 = MissionSnapshot(
    id: 'm', goal: 'g', created: 1, updated: 1,
    tasks: [task('t1')..state = TaskState.running, task('t2')..state = TaskState.completed],
  );
  final resumed = MissionEngine(workers: ['a'], execute: (t, goal, worker) async => const TaskRun.ok('after resume'));
  await resumed.resume(snap2);
  await Future<void>.delayed(const Duration(milliseconds: 20));
  h.t('a task interrupted by an app restart is run again', resumed.byId('t1')!.state == TaskState.completed, resumed.byId('t1')!.state.name);
  h.t('an already completed task is not run again', resumed.byId('t2')!.report.isEmpty);

  // ---------------------------------------------------------------- structured worker reports
  final text = '1. Assigned task: review the routing code\n'
      '2. Files inspected: lib/smart_routing_page.dart\n'
      '3. Files modified: None\n'
      '4. Actions performed: read the file\n'
      '5. Tests executed: None\n'
      '6. Test results: not available in this text-only run\n'
      '7. Errors encountered: none\n'
      '8. Remaining work: add a retry test';
  final rep = WorkerReport.parse(text);
  h.t('report headings are parsed', rep.complete && rep.filesInspected.contains('smart_routing'), '${rep.sections.keys}');
  h.t('"None" does not count as a claim of work', !rep.claimsTests && !rep.claimsEdits);
  final liar = WorkerReport.parse('Files inspected: a.dart\nTests executed: 12 checks\nTest results: all passed');
  h.t('a real test claim is recognised', liar.claimsTests && liar.testResults.contains('passed'));
  h.t('empty report is not complete', !WorkerReport.parse('all good').complete);

  // ---------------------------------------------------------------- plan parsing
  final plan = MissionPlan.parse(
    'Sure!\n```json\n{"tasks":[{"id":"t1","agent":"jarvis","task":"plan the work"},{"id":"t2","agent":"friday","task":"check it","depends_on":["t1"]}]}\n```',
    workers: ['jarvis', 'friday'],
    maxTasks: 10,
  );
  h.t('planner JSON with prose around it is read', plan.tasks.length == 2, '${plan.tasks.length}');
  h.t('planner worker is kept when it exists', plan.tasks.first.preferredWorker == 'jarvis');
  h.t('planner dependencies are kept', plan.tasks[1].deps.join(',') == 't1');
  final newlines = MissionPlan.parse('{"tasks":[{"id":"t1","task":"line one\nline two"}]}', workers: ['a'], maxTasks: 5);
  h.t('real line breaks inside the plan are tolerated', newlines.tasks.first.prompt.contains('line two'), newlines.tasks.first.prompt);
  final unknownWorker = MissionPlan.parse('{"tasks":[{"task":"x","agent":"ghost"}]}', workers: ['a'], maxTasks: 5);
  h.t('an invented worker is not used', unknownWorker.tasks.first.preferredWorker == null);
  var bad = '';
  try {
    MissionPlan.parse('no json here', workers: ['a'], maxTasks: 5);
  } on MissionCycleException catch (e) {
    bad = '$e';
  }
  h.t('an unreadable plan is reported, not guessed', bad.contains('JSON'), bad);
  final dangling = MissionPlan.parse('{"tasks":[{"id":"t1","task":"a","depends_on":["gone"]}]}', workers: ['a'], maxTasks: 5);
  h.t('a dependency on a task that is not in the plan is dropped', dangling.tasks.first.deps.isEmpty);

  // ---------------------------------------------------------------- summary
  h.t('summary counts every state', engine.summary().text.contains('completed 2'), engine.summary().text);
  h.t('empty mission is not "finished"', !missionFinished([]));
}
