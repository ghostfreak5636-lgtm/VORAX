import 'harness.dart';
import '../lib/schedule_engine.dart';

Future<void> run(Harness h) async {
  h.group('Scheduled jobs: timing, history, approval, missed runs');
  ScheduledJob job(String id, {JobRepeat repeat = JobRepeat.daily, int hour = 8, int minute = 0, int weekday = 1, int onceMs = 0, bool enabled = true, bool tools = false, JobKind kind = JobKind.prompt}) =>
      ScheduledJob(id: id, title: id, prompt: 'do $id', repeat: repeat, hour: hour, minute: minute, weekday: weekday, onceMs: onceMs, enabled: enabled, toolEnabled: tools, kind: kind);

  final engine = ScheduleEngine();
  final morning = job('morning', hour: 8);

  // ---------------------------------------------------------------- next run
  final beforeEight = DateTime(2026, 12, 30, 7, 30);
  final afterEight = DateTime(2026, 12, 30, 9, 0);
  h.t('a daily job before its time runs today', engine.nextRun(morning, beforeEight) == DateTime(2026, 12, 30, 8).millisecondsSinceEpoch);
  h.t('a daily job after its time runs tomorrow', engine.nextRun(morning, afterEight) == DateTime(2026, 12, 31, 8).millisecondsSinceEpoch);
  h.t('a disabled job has no next run', engine.nextRun(job('off', enabled: false), beforeEight) == null);

  final weekly = job('weekly', repeat: JobRepeat.weekly, weekday: 5, hour: 18); // Friday
  final wednesday = DateTime(2026, 12, 30, 12); // a Wednesday
  final nextWeekly = engine.nextRun(weekly, wednesday);
  h.t('a weekly job picks the right weekday', nextWeekly != null && DateTime.fromMillisecondsSinceEpoch(nextWeekly).weekday == 5, '$nextWeekly');
  h.t('a weekly job is not scheduled today when today is not its day', DateTime.fromMillisecondsSinceEpoch(nextWeekly!).day == 1, '${DateTime.fromMillisecondsSinceEpoch(nextWeekly)}');

  final once = job('once', repeat: JobRepeat.once, onceMs: DateTime(2027, 1, 5, 9).millisecondsSinceEpoch);
  h.t('a future one-time job has a next run', engine.nextRun(once, beforeEight) == once.onceMs);
  h.t('a past one-time job has no next run', engine.nextRun(job('past', repeat: JobRepeat.once, onceMs: DateTime(2026, 1, 1).millisecondsSinceEpoch), beforeEight) == null);
  h.t('a one-time job that already ran has no next run', engine.nextRun(once..lastRun = 5, beforeEight) == null);

  // ---------------------------------------------------------------- due
  engine.jobs.addAll([morning, job('evening', hour: 20), job('off', enabled: false)]);
  final dueAt0810 = engine.due(DateTime(2026, 12, 30, 8, 10));
  h.t('a job whose time passed is due', dueAt0810.any((j) => j.id == 'morning'), dueAt0810.map((j) => j.id).join(','));
  h.t('a job later today is not due yet', dueAt0810.every((j) => j.id != 'evening'));
  h.t('a disabled job is never due', dueAt0810.every((j) => j.id != 'off'));
  morning.lastRun = DateTime(2026, 12, 30, 8).millisecondsSinceEpoch;
  h.t('a job that already ran for this slot is not due again', engine.due(DateTime(2026, 12, 30, 8, 30)).every((j) => j.id != 'morning'));

  // ---------------------------------------------------------------- missed runs
  final missed = job('missed', hour: 8);
  engine.jobs.add(missed);
  h.t('a job missed two hours ago is worth running now', engine.shouldRunMissed(missed, DateTime(2026, 12, 30, 10)));
  h.t('a job missed ten hours ago is not run silently', !engine.shouldRunMissed(missed, DateTime(2026, 12, 30, 18)) && engine.missedBeyondGrace(missed, DateTime(2026, 12, 30, 18)));
  final run = await engine.markMissed('missed', slotMs: DateTime(2026, 12, 30, 8).millisecondsSinceEpoch);
  h.t('a missed run is recorded with a reason', !run.ok && run.error.contains('missed'), run.error);
  h.t('a recorded miss does not repeat forever', !engine.shouldRunMissed(missed, DateTime(2026, 12, 30, 10)));

  // ---------------------------------------------------------------- history
  final history = job('history', hour: 7);
  engine.jobs.add(history);
  for (var i = 0; i < 25; i++) {
    await engine.markRun('history', ok: i.isEven, text: 'run $i');
  }
  h.t('history is capped', history.history.length == ScheduleEngine.keepHistory, '${history.history.length}');
  h.t('the newest run is last', history.history.last.text == 'run 24', history.history.last.text);
  h.t('lastRun follows the newest run', history.lastRun == history.history.last.at);
  final onceJob = job('oncejob', repeat: JobRepeat.once, onceMs: DateTime(2026, 12, 31, 9).millisecondsSinceEpoch);
  engine.jobs.add(onceJob);
  await engine.markRun('oncejob', ok: true, text: 'done');
  h.t('a one-time job switches itself off after running', !onceJob.enabled);

  // ---------------------------------------------------------------- failure notifications and approval
  final failedRun = await engine.markRun('history', ok: false, error: 'provider returned 500');
  h.t('a failure produces a notification', engine.notification(history, failedRun).contains('provider returned 500'), engine.notification(history, failedRun));
  h.t('a success produces no notification', engine.notification(history, JobRun(at: 1, ok: true)) == '');
  history.notifyOnFailure = false;
  h.t('a job can turn failure notifications off', engine.notification(history, failedRun) == '');
  history.notifyOnFailure = true;

  final toolJob = job('tools', tools: true);
  final flowJob = job('flow', kind: JobKind.toolWorkflow);
  engine.jobs.addAll([toolJob, flowJob]);
  h.t('a tool-using job needs approval', toolJob.requiresApproval && flowJob.requiresApproval);
  h.t('a plain prompt job runs unattended', !morning.requiresApproval);
  h.t('unattended jobs exclude the ones needing approval', engine.unattended.every((j) => !j.requiresApproval));
  h.t('jobs needing approval are listed', engine.needingApproval.length >= 2, '${engine.needingApproval.length}');
  h.t('the Android note names the battery setting', engine.androidNote.contains('Battery') && engine.androidNote.contains('approval'));

  // ---------------------------------------------------------------- persistence
  await engine.save();
  final reloaded = await ScheduleEngine.load();
  h.t('jobs survive a reload', reloaded.jobs.length == engine.jobs.length, '${reloaded.jobs.length} vs ${engine.jobs.length}');
  final reloadedHistory = reloaded.byId('history');
  h.t('history survives a reload', reloadedHistory != null && reloadedHistory.history.length == ScheduleEngine.keepHistory);
  h.t('the next run is still computed after a reload', reloaded.nextRun(reloaded.byId('morning')!, DateTime(2026, 12, 30, 7)) != null);
  h.t('removing a job works', await reloaded.remove('morning') && reloaded.byId('morning') == null);
  h.t('stats describe the schedule honestly', reloaded.stats().contains('jobs'), reloaded.stats());
}
