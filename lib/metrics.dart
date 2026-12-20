import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

// METRICS: is Vision getting better or worse? Kept on the phone, small, no personal data.
//   selftest events   : pass / warn / fail counts per Self-Test group, each time you run one
//   guard counters    : how many agent or chat replies were checked and how many were flagged
//   doctor events     : Repo Doctor outcomes (FIXED, NOT_FIXED, DECLINED)
//   upgrade events    : self-update commits and whether the build worked
// A self-update shows a red warning if the health got worse since the previous Self-Test.

// True when a group's latest Self-Test has more FAILs than the one before it.
String? healthNote(List<Map<String, dynamic>> events) {
  final byGroup = <String, List<Map<String, dynamic>>>{};
  for (final e in events) {
    if (e['k'] == 'selftest') byGroup.putIfAbsent('${e['g']}', () => []).add(e);
  }
  final bad = <String>[];
  byGroup.forEach((g, l) {
    if (l.length < 2) return;
    final a = l[l.length - 2], b = l.last;
    final fa = (a['fail'] as num?)?.toInt() ?? 0, fb = (b['fail'] as num?)?.toInt() ?? 0;
    if (fb > fa) bad.add('$g: $fb failing now, $fa before');
  });
  if (bad.isEmpty) return null;
  return 'Health got worse since the last Self-Test: ${bad.join('; ')}.';
}

String summarize(List<Map<String, dynamic>> events, int guardTotal, int guardFlagged) {
  final b = StringBuffer();
  final byGroup = <String, Map<String, dynamic>>{};
  for (final e in events) {
    if (e['k'] == 'selftest') byGroup['${e['g']}'] = e;
  }
  if (byGroup.isEmpty) {
    b.writeln('Self-Test: not run yet.');
  } else {
    byGroup.forEach((g, e) => b.writeln('Self-Test $g: pass ${e['pass']}, warn ${e['warn']}, fail ${e['fail']} (${'${e['t']}'.substring(0, 10)})'));
  }
  if (guardTotal > 0) {
    final pct = (guardFlagged * 1000 / guardTotal).round() / 10;
    b.writeln('Truth Guard: $guardFlagged of $guardTotal replies flagged ($pct%, about ${(guardFlagged * 100 / guardTotal).round()} per 100).');
  } else {
    b.writeln('Truth Guard: no replies checked yet.');
  }
  final d = events.where((e) => e['k'] == 'doctor').toList();
  final fixed = d.where((e) => e['v'] == 'FIXED').length, notFixed = d.where((e) => e['v'] == 'NOT_FIXED').length;
  b.writeln(fixed + notFixed == 0 ? 'Repo Doctor: no finished fixes yet.' : 'Repo Doctor: $fixed fixed, $notFixed not fixed (${(fixed * 100 / (fixed + notFixed)).round()}% success).');
  final u = events.where((e) => e['k'] == 'upgrade').toList();
  final ok = u.where((e) => e['v'] == 'build_ok').length, badB = u.where((e) => e['v'] == 'build_failed').length;
  b.writeln(u.isEmpty ? 'Self-updates: none yet.' : 'Self-updates: ${u.where((e) => e['v'] == 'committed').length} committed, $ok built OK, $badB failed to build.');
  return b.toString().trimRight();
}

class Metrics {
  static const _ev = 'metrics_events_v1', _gt = 'metrics_guard_total', _gf = 'metrics_guard_flagged';

  static Future<List<Map<String, dynamic>>> events() async {
    try {
      final p = await SharedPreferences.getInstance();
      final s = p.getString(_ev);
      if (s == null) return [];
      return (jsonDecode(s) as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> log(String kind, Map<String, dynamic> data) async {
    try {
      final l = await events();
      l.add({'t': DateTime.now().toIso8601String(), 'k': kind, ...data});
      while (l.length > 300) {
        l.removeAt(0);
      }
      final p = await SharedPreferences.getInstance();
      await p.setString(_ev, jsonEncode(l));
    } catch (_) {}
  }

  static Future<void> logSelfTest(String group, int pass, int warn, int fail) => log('selftest', {'g': group, 'pass': pass, 'warn': warn, 'fail': fail});

  // Rolling counters: halved when they get big, so the rate follows recent behaviour.
  static Future<void> countGuard(bool flagged) async {
    try {
      final p = await SharedPreferences.getInstance();
      var t = (p.getInt(_gt) ?? 0) + 1, f = (p.getInt(_gf) ?? 0) + (flagged ? 1 : 0);
      if (t > 600) {
        t = t ~/ 2;
        f = f ~/ 2;
      }
      await p.setInt(_gt, t);
      await p.setInt(_gf, f);
    } catch (_) {}
  }

  static Future<String?> healthWarning() async => healthNote(await events());

  static Future<String> summary() async {
    final p = await SharedPreferences.getInstance();
    return summarize(await events(), p.getInt(_gt) ?? 0, p.getInt(_gf) ?? 0);
  }
}
