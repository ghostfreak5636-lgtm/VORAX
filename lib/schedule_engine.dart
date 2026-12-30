import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

// SCHEDULED JOBS: persistent jobs that survive an app restart, with history, failure
// notifications, and an approval rule that cannot be bypassed by a job.
// Android can stop a background app, so a missed job is reported as missed instead of being
// silently skipped, and a job that uses tools still needs the owner's approval.

enum JobKind { prompt, research, report, toolWorkflow }

JobKind jobKindFrom(String s) {
  for (final k in JobKind.values) {
    if (k.name == s) return k;
  }
  return JobKind.prompt;
}

enum JobRepeat { once, daily, weekly }

JobRepeat jobRepeatFrom(String s) {
  for (final k in JobRepeat.values) {
    if (k.name == s) return k;
  }
  return JobRepeat.daily;
}

class JobRun {
  final int at;
  final bool ok;
  final String text;
  final String error;
  final int durationMs;
  final String approval; // auto | approved | denied | missed

  const JobRun({
    required this.at,
    required this.ok,
    this.text = '',
    this.error = '',
    this.durationMs = 0,
    this.approval = 'auto',
  });

  Map<String, dynamic> toJson() => {
        'at': at,
        'ok': ok,
        'text': text,
        'error': error,
        'durationMs': durationMs,
        'approval': approval,
      };

  static JobRun fromJson(Map<String, dynamic> j) => JobRun(
        at: (j['at'] as num?)?.toInt() ?? 0,
        ok: j['ok'] == true,
        text: (j['text'] ?? '').toString(),
        error: (j['error'] ?? '').toString(),
        durationMs: (j['durationMs'] as num?)?.toInt() ?? 0,
        approval: (j['approval'] ?? 'auto').toString(),
      );
}

class ScheduledJob {
  final String id;
  String title;
  String prompt;
  JobKind kind;
  JobRepeat repeat;
  int hour;
  int minute;
  int weekday; // 1 = Monday ... 7 = Sunday, used by weekly jobs
  int onceMs;
  bool enabled;
  bool toolEnabled; // may use web, files, repo or the laptop while running
  bool notifyOnFailure;
  int lastRun;
  final List<JobRun> history;

  ScheduledJob({
    required this.id,
    required this.title,
    required this.prompt,
    this.kind = JobKind.prompt,
    this.repeat = JobRepeat.daily,
    this.hour = 8,
    this.minute = 0,
    this.weekday = 1,
    this.onceMs = 0,
    this.enabled = true,
    this.toolEnabled = false,
    this.notifyOnFailure = true,
    this.lastRun = 0,
    List<JobRun>? history,
  }) : history = history ?? <JobRun>[];

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'prompt': prompt,
        'kind': kind.name,
        'repeat': repeat.name,
        'hour': hour,
        'minute': minute,
        'weekday': weekday,
        'onceMs': onceMs,
        'enabled': enabled,
        'toolEnabled': toolEnabled,
        'notifyOnFailure': notifyOnFailure,
        'lastRun': lastRun,
        'history': [for (final r in history) r.toJson()],
      };

  static ScheduledJob fromJson(Map<String, dynamic> j) => ScheduledJob(
        id: (j['id'] ?? '').toString(),
        title: (j['title'] ?? 'Job').toString(),
        prompt: (j['prompt'] ?? '').toString(),
        kind: jobKindFrom((j['kind'] ?? '').toString()),
        repeat: jobRepeatFrom((j['repeat'] ?? 'daily').toString()),
        hour: (j['hour'] as num?)?.toInt() ?? 8,
        minute: (j['minute'] as num?)?.toInt() ?? 0,
        weekday: (j['weekday'] as num?)?.toInt() ?? 1,
        onceMs: (j['onceMs'] as num?)?.toInt() ?? 0,
        enabled: j['enabled'] != false,
        toolEnabled: j['toolEnabled'] == true,
        notifyOnFailure: j['notifyOnFailure'] != false,
        lastRun: (j['lastRun'] as num?)?.toInt() ?? 0,
        history: [for (final r in (j['history'] as List? ?? const [])) JobRun.fromJson(Map<String, dynamic>.from(r as Map))],
      );

  String get when {
    String two(int x) => x.toString().padLeft(2, '0');
    if (repeat == JobRepeat.once) {
      final d = DateTime.fromMillisecondsSinceEpoch(onceMs);
      return 'Once, ${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
    }
    if (repeat == JobRepeat.weekly) {
      const names = ['', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
      return 'Every ${names[weekday.clamp(1, 7)]} at ${two(hour)}:${two(minute)}';
    }
    return 'Every day at ${two(hour)}:${two(minute)}';
  }

  // A job that can act outside the phone never runs without the owner's decision.
  bool get requiresApproval => toolEnabled || kind == JobKind.toolWorkflow;

  JobRun? get lastResult => history.isEmpty ? null : history.last;
}

class ScheduleEngine {
  static const String storeKey = 'scheduled_jobs_v1';
  static const int keepHistory = 20;
  // A job missed by up to this much still runs when the app comes back.
  static const Duration missedGrace = Duration(hours: 6);

  final List<ScheduledJob> jobs;
  ScheduleEngine({List<ScheduledJob>? jobs}) : jobs = jobs ?? <ScheduledJob>[];

  static Future<ScheduleEngine> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(storeKey);
      if (raw == null || raw.isEmpty) return ScheduleEngine();
      return ScheduleEngine(jobs: [
        for (final e in (jsonDecode(raw) as List)) ScheduledJob.fromJson(Map<String, dynamic>.from(e as Map)),
      ]);
    } catch (_) {
      return ScheduleEngine();
    }
  }

  Future<void> save() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(storeKey, jsonEncode([for (final j in jobs) j.toJson()]));
    } catch (_) {}
  }

  ScheduledJob? byId(String id) {
    for (final j in jobs) {
      if (j.id == id) return j;
    }
    return null;
  }

  Future<ScheduledJob> add(ScheduledJob job) async {
    jobs.add(job);
    await save();
    return job;
  }

  Future<bool> remove(String id) async {
    final j = byId(id);
    if (j == null) return false;
    jobs.remove(j);
    await save();
    return true;
  }

  // ---------------------------------------------------------------- timing
  // The next moment this job should run, strictly after now.
  int? nextRun(ScheduledJob job, DateTime now) {
    if (!job.enabled) return null;
    if (job.repeat == JobRepeat.once) {
      if (job.onceMs == 0 || job.lastRun > 0) return null;
      return job.onceMs > now.millisecondsSinceEpoch ? job.onceMs : null;
    }
    if (job.repeat == JobRepeat.weekly) {
      for (var add = 0; add <= 7; add++) {
        final d = DateTime(now.year, now.month, now.day, job.hour, job.minute).add(Duration(days: add));
        if (d.weekday != job.weekday) continue;
        if (d.millisecondsSinceEpoch <= now.millisecondsSinceEpoch) continue;
        if (job.lastRun >= d.millisecondsSinceEpoch) continue;
        return d.millisecondsSinceEpoch;
      }
      return null;
    }
    var d = DateTime(now.year, now.month, now.day, job.hour, job.minute);
    if (d.millisecondsSinceEpoch <= now.millisecondsSinceEpoch || job.lastRun >= d.millisecondsSinceEpoch) {
      d = d.add(const Duration(days: 1));
    }
    return d.millisecondsSinceEpoch;
  }

  // When this job last should have run (the most recent slot at or before now).
  int? lastSlot(ScheduledJob job, DateTime now) {
    if (job.repeat == JobRepeat.once) return job.onceMs == 0 ? null : job.onceMs;
    if (job.repeat == JobRepeat.weekly) {
      for (var back = 0; back <= 7; back++) {
        final d = DateTime(now.year, now.month, now.day, job.hour, job.minute).subtract(Duration(days: back));
        if (d.weekday != job.weekday) continue;
        if (d.millisecondsSinceEpoch > now.millisecondsSinceEpoch) continue;
        return d.millisecondsSinceEpoch;
      }
      return null;
    }
    var d = DateTime(now.year, now.month, now.day, job.hour, job.minute);
    if (d.millisecondsSinceEpoch > now.millisecondsSinceEpoch) d = d.subtract(const Duration(days: 1));
    return d.millisecondsSinceEpoch;
  }

  // Jobs whose slot has arrived and that have not run for that slot yet.
  List<ScheduledJob> due(DateTime now) {
    final out = <ScheduledJob>[];
    for (final j in jobs) {
      if (!j.enabled) continue;
      final slot = lastSlot(j, now);
      if (slot == null) continue;
      if (slot > now.millisecondsSinceEpoch) continue;
      if (j.lastRun >= slot) continue;
      // A slot from long ago is not a job to run now: it is reported as missed instead, so a
      // job that was never run does not fire the moment the app is opened days later.
      if (now.difference(DateTime.fromMillisecondsSinceEpoch(slot)) > missedGrace) continue;
      out.add(j);
    }
    return out;
  }

  // A job missed while the app was closed. Inside the grace window it is still worth running;
  // outside it the run is recorded as missed, with the reason, instead of pretending it happened.
  bool shouldRunMissed(ScheduledJob job, DateTime now) {
    final slot = lastSlot(job, now);
    if (slot == null || job.lastRun >= slot) return false;
    return now.difference(DateTime.fromMillisecondsSinceEpoch(slot)) <= missedGrace;
  }

  bool missedBeyondGrace(ScheduledJob job, DateTime now) {
    final slot = lastSlot(job, now);
    if (slot == null || job.lastRun >= slot) return false;
    return now.difference(DateTime.fromMillisecondsSinceEpoch(slot)) > missedGrace;
  }

  // ---------------------------------------------------------------- results
  Future<JobRun> markRun(String jobId, {required bool ok, String text = '', String error = '', int durationMs = 0, String approval = 'auto', int? at}) async {
    final job = byId(jobId);
    if (job == null) throw StateError('unknown job $jobId');
    final run = JobRun(
      at: at ?? DateTime.now().millisecondsSinceEpoch,
      ok: ok,
      text: text,
      error: error,
      durationMs: durationMs,
      approval: approval,
    );
    job.history.add(run);
    while (job.history.length > keepHistory) {
      job.history.removeAt(0);
    }
    job.lastRun = run.at;
    if (job.repeat == JobRepeat.once) job.enabled = false;
    await save();
    return run;
  }

  Future<JobRun> markMissed(String jobId, {required int slotMs}) async {
    final job = byId(jobId);
    if (job == null) throw StateError('unknown job $jobId');
    final run = JobRun(
      at: slotMs,
      ok: false,
      error: 'missed: the phone was off or Vision was stopped at that time',
      approval: 'missed',
    );
    job.history.add(run);
    while (job.history.length > keepHistory) {
      job.history.removeAt(0);
    }
    job.lastRun = slotMs;
    await save();
    return run;
  }

  // What the owner sees when a job fails.
  String notification(ScheduledJob job, JobRun run) {
    if (run.ok || !job.notifyOnFailure) return '';
    final reason = run.error.isEmpty ? 'it did not finish' : run.error;
    return 'Scheduled job "${job.title}" failed: $reason. Open Vision > Scheduled jobs to see it.';
  }

  // Jobs that may run unattended: no tools, no owner decision needed.
  List<ScheduledJob> get unattended => jobs.where((j) => j.enabled && !j.requiresApproval).toList();
  List<ScheduledJob> get needingApproval => jobs.where((j) => j.enabled && j.requiresApproval).toList();

  // Android keeps the app alive with a foreground service; Huawei still kills background apps.
  String get androidNote =>
      'Vision runs jobs while the app is alive. For jobs while the screen is off, allow Vision to run in the background '
      '(Settings > Battery > App launch > Vision > manage manually) and keep the foreground notification on. '
      'A job that needs tools still waits for your approval.';

  String stats() {
    if (jobs.isEmpty) return 'No scheduled jobs.';
    final enabled = jobs.where((j) => j.enabled).length;
    final failures = jobs.where((j) => j.lastResult?.ok == false).length;
    return '${jobs.length} jobs ($enabled enabled), $failures with a failed last run, '
        '${needingApproval.length} that need approval before they act';
  }
}
