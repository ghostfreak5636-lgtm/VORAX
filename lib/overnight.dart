import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'schedule_engine.dart';

// THE OVERNIGHT SWEEP.
// One job, once a night, that asks an agent to look at the whole app and report: what is broken,
// what is stale, what needs the owner. It is a normal scheduled job, so it runs through the same
// audited path as everything else and never invents a result when it could not run.

class Overnight {
  static const String title = 'Overnight sweep';
  static const int hour = 2;
  static const int minute = 0;

  static const String prompt = 'You are doing the overnight sweep of this app. Be brief and concrete.\n'
      '1. Look at what the app can currently do and list anything that is broken, half-finished or '
      'silently failing.\n'
      '2. List anything that needs the owner: approvals waiting, keys missing, models that are down.\n'
      '3. Give at most three things worth doing next, in order, each one sentence.\n'
      'Answer in three short sections: Broken, Needs you, Next. No code, no preamble.';

  static bool alreadyThere(ScheduleEngine engine) => engine.jobs.any((j) => j.title.trim().toLowerCase() == title.toLowerCase());

  static ScheduledJob make({int hour = hour, int minute = minute}) => ScheduledJob(
        id: 'overnight-${DateTime.now().microsecondsSinceEpoch}',
        title: title,
        prompt: prompt,
        kind: JobKind.report,
        repeat: JobRepeat.daily,
        hour: hour,
        minute: minute,
      );

  // Adds the job once. Adding it twice is a mistake, not a feature, so the second call says so.
  static Future<bool> install(ScheduleEngine engine) async {
    if (alreadyThere(engine)) return false;
    await engine.add(make());
    return true;
  }

  static String describe(ScheduleEngine engine, DateTime now) {
    final job = engine.jobs.where((j) => j.title.trim().toLowerCase() == title.toLowerCase()).firstOrNull;
    if (job == null) return 'not scheduled';
    if (!job.enabled) return 'paused';
    final next = engine.nextRun(job, now);
    if (next == null) return 'no next run';
    final at = DateTime.fromMillisecondsSinceEpoch(next);
    return 'next ${at.day.toString().padLeft(2, '0')}/${at.month.toString().padLeft(2, '0')} at ${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}';
  }

  // The sweep's report is kept so the owner can read last night's result without scrolling
  // through job history.
  static const String reportKey = 'vision_overnight_report_v1';

  static Future<void> keepReport(String text, {required int at, required bool ok}) async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(reportKey, jsonEncode({'text': text, 'at': at, 'ok': ok}));
    } catch (_) {}
  }

  static Future<Map<String, dynamic>?> lastReport() async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(reportKey);
      if (raw == null || raw.isEmpty) return null;
      return Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } catch (_) {
      return null;
    }
  }
}
