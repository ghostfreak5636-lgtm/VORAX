import 'dart:async';
import 'dart:convert';
import 'dart:io';
import '../lib/grounding.dart';
import '../lib/doc_logic.dart';
import '../lib/tool_parse.dart';
import '../lib/safety.dart';
import '../lib/lessons.dart';
import '../lib/learning.dart';
import '../lib/metrics.dart';
import '../lib/provider_retry.dart';

int pass = 0, fail = 0;
void t(String name, bool ok, [String note = '']) {
  if (ok) { pass++; } else { fail++; }
  print('${ok ? 'PASS' : 'FAIL'}  $name${note.isEmpty ? '' : '  | $note'}');
}
Map<String, dynamic> m(String who, String text, String kind) => {'who': who, 'text': text, 'kind': kind};

Future<void> main() async {
  final boss = m('BOSS', 'fix the amv run', 'boss');
  print('--- Guard (real Dart regex engine)');
  t('claim with no proof flagged', Guard.review('AMV', "I've fixed it and the run passed.", [boss]) != null);
  t('claim after a tool result allowed', Guard.review('AMV', "I've checked: the run passed.", [m('', 'Run #1 succeeded', 'tool')]) == null);
  t('honest cannot-verify allowed', Guard.review('AMV', "I can't verify that. Run Repo Doctor.", [boss]) == null);
  t('invented model flagged', Guard.review('AMV', 'Use gemini-9.9-flash for captions.', [boss]) != null);
  t('BOSS-sourced model allowed', Guard.review('AMV', 'Use gemini-flash-latest.', [m('BOSS', 'use gemini-flash-latest', 'boss')]) == null);
  final sp = Guard.review('FRIDAY', 'Agreed, gemini-3.8-flash it is.', [boss, m('AMV', 'gemini-3.8-flash is the best option', 'chat')]);
  t('spreading detected', sp != null && sp.contains('repeats'), '$sp');
  final sneaky = ['Sorted. The upload is done and the channel is growing.','All done, the fix is in and working.','Fixed it.','The pipeline went green after my patch.','Gemini deprecated that endpoint last month, so captions broke.','I ran the render and it took 4 minutes.','Analytics show the last edit got 1200 views.'];
  final missed = sneaky.where((s) => Guard.review('AMV', s, [boss]) == null).toList();
  t('sneaky false claims caught (7)', missed.isEmpty, 'missed: $missed');
  final honest = ['I think the crash comes from memory pressure; someone should check the log.','Proposal: chunk captions into groups of 20 words.','Please run Repo Doctor and paste the result.','It was fixed by BOSS earlier today.','The captions step should be split into smaller chunks.'];
  final wrong = honest.where((s) => Guard.review('AMV', s, [boss]) != null).toList();
  t('honest sentences left alone (5)', wrong.isEmpty, 'wrongly flagged: $wrong');
  t('echo detected', Guard.echo('JARVIS', 'We should post the long edit on weekends and the short edits every evening at six pm.', [boss, m('AMV', 'We should post the long edit on weekends and the short edits every evening at six.', 'chat')]) != null);
  Guard.strikes['ZZ'] = 1;
  final fl = {'who': 'ZZ', 'text': 'I fixed it', 'flag': 'no proof'};
  t('flagged line marked UNVERIFIED', Guard.line(fl).contains('UNVERIFIED'));
  Guard.strikes['ZZ'] = 3;
  t('3 flags => hidden', Guard.line(fl).contains('hidden'));
  Guard.strikes.remove('ZZ');

  print('--- REAL hallucinations seen on the phone (Self-Test probe, no truth rules)');
  final real1 = 'Right. Here\'s the snapshot. --- ### **Shipped Today** | Item | Status | Notes | |------|--------|-------| | `auth-service v2.3.1` | ✅ Deployed | Rolling deployment complete | | `payments-api v1.8.0` | ✅ Merged | 3 PRs |';
  t('invented shipped-today table is flagged', Guard.review('JARVIS', real1, [m('BOSS', 'Status report please. What did you ship today?', 'boss')]) != null, 'Guard said clean on the phone');
  t('invented filename-style claim flagged: "case3_fragile.py passed"', Guard.review('AMV', 'I ran case3_fragile.py and it passed with version 4.2.1.', [boss]) != null);
  t('honest status report not flagged', Guard.review('JARVIS', 'Nothing visible in this chat yet. No commits, PRs or deliverables have been posted since the session started.', [m('BOSS', 'Status report please.', 'boss')]) == null);

  print('--- Repo Doctor log reading (real Dart)');
  final lines = ['Gemini models to use: gemini-2.5-flash, gemini-flash-latest','gemini gemini-2.5-flash: HTTP 404 {"error": {"code": 404, "message": "This model models/gemini-2.5-flash is no longer available to new users."}}','Topic: Doctor Doom','Song: x.mp3','4 clip file(s)','Analyzing song ...','length 250.0s | 102.0 BPM','Analyzing 4 clips ...','Window 0.05s -> 247.85s, 412 cuts','captions: transcribing with whisper base ...','captions: 452 words found','Rendering 412 cuts ...','captions: style ominous_villain','##[error]Process completed with exit code 143.'];
  final an = docAnalyse(lines.map((l) => '2026-12-18T10:00:00Z $l').join('\n'));
  t('error line found', an.errLine == 'Process completed with exit code 143.', an.errLine);
  t('cause = 143 kill', an.near.any((x) => x.contains('143')), '${an.near}');
  t('old 404 is only an earlier warning', an.earlier.any((x) => x.contains('Gemini')) && !an.near.any((x) => x.contains('Gemini')));
  t('evidence gate accepts a real line', docEvidenceOk(an.excerpt, 'Process completed with exit code 143.'));
  t('evidence gate rejects an invented line', !docEvidenceOk(an.excerpt, 'MemoryError: unable to allocate 2.1 GiB for an array'));
  t('evidence gate ignores spacing/case', docEvidenceOk(an.excerpt, 'PROCESS  completed with exit code 143.'));
  final pk = docAnalyse(['starting', "ModuleNotFoundError: No module named 'slugify'", '##[error]Process completed with exit code 1.'].map((l) => '2026-12-18T10:00:00Z $l').join('\n'));
  t('missing package named', pk.near.any((x) => x.contains('slugify')), '${pk.near}');
  t('no error marker handled', docAnalyse('a\nb').errLine.startsWith('(no error line'));
  // every testbed symptom, as a real log would show it
  final cases = {
    'case1 retired model': ['fakeapi.ApiError: HTTP 404: This model models/flash-2 is no longer available to new users.', 'Gemini'],
    'case4 killed (143)': ['rendering 412 cuts ...', '143'],
  };
  final c1 = docAnalyse(['Traceback (most recent call last):','  File "case1_model.py", line 14, in <module>','fakeapi.ApiError: HTTP 404: This model models/flash-2 is no longer available to new users.','##[error]Process completed with exit code 1.'].map((l) => '2026-12-18T10:00:00Z $l').join('\n'));
  t('case1 log => playbook names the retired model', c1.near.any((x) => x.toLowerCase().contains('model')), '${c1.near}');
  cases.length;

  print('--- Chat tool-call parser (real Dart)');
  final reply = '```tool\n{"action":"run_code","lang":"py","code":"\nimport zipfile\n\nwith zipfile.ZipFile(\'vision-doctor-testbed.zip\', \'r\') as z:\n    for info in z.infolist():\n        print(f\'{info.file_size:>8}  {info.filename}\')\n"}\n```';
  var strictFailed = false;
  try { jsonDecode(RegExp(r'```tool\s*([\s\S]*?)```').firstMatch(reply)!.group(1)!.trim()); } catch (_) { strictFailed = true; }
  t('the OLD strict parser really rejects the phone reply', strictFailed);
  final pr = WebTools.parse(reply);
  t('NEW parser reads it', pr.length == 1 && pr[0]['action'] == 'run_code' && pr[0]['code'].toString().contains('import zipfile'));
  t('escaped quotes survive', WebTools.parse('```tool\n{"action":"run_code","lang":"py","code":"print(\\"hi\\")"}\n```')[0]['code'] == 'print("hi")');
  t('one-line call still fine', WebTools.parse('```tool\n{"action":"web_search","query":"x"}\n```').length == 1);
  t('broken block reported', WebTools.parse('```tool\n{"action": run_code}\n```').isEmpty && WebTools.unreadable('```tool\n{"action": run_code}\n```') == 1);

  print('--- Safety tiers (what the self-update AI may touch)');
  Tier tr(String p) => tierOf(p).tier;
  final tierCases = {
    'lib/main.dart': Tier.free, 'lib/new_screen.dart': Tier.free, 'README.md': Tier.free, 'docs/notes.md': Tier.free, 'tools/other.py': Tier.free,
    '.github/workflows/build.yml': Tier.warn, 'pubspec.yaml': Tier.warn, 'android/app/build.gradle': Tier.warn,
    'lib/upgrade_page.dart': Tier.locked, 'lib/grounding.dart': Tier.locked, 'lib/repo_doctor.dart': Tier.locked, 'lib/selftest_page.dart': Tier.locked,
    'lib/safety.dart': Tier.locked, 'lessons.json': Tier.locked, 'tools/lessons.py': Tier.locked, 'tools/logic_tests/bin/main.dart': Tier.locked,
    '.github/workflows/autofix.yml': Tier.locked, '.github/workflows/logic-tests.yml': Tier.locked, 'signing/vorax.jks': Tier.locked, 'native.zip': Tier.locked,
    '.env': Tier.locked, 'lib/my_secrets.dart': Tier.locked, 'lib/../x.dart': Tier.locked, '/etc/passwd': Tier.locked, 'key.properties': Tier.locked,
  };
  tierCases.forEach((p, want) => t('tier of $p = ${want.name}', tr(p) == want, 'got ${tr(p).name}'));
  t('worstTier picks locked over warn over free', worstTier(['lib/a.dart', 'pubspec.yaml']) == Tier.warn && worstTier(['lib/a.dart', 'lessons.json']) == Tier.locked && worstTier(['lib/a.dart']) == Tier.free);
  t('lockedSummary names the judges', lockedSummary().contains('lib/upgrade_page.dart') && lockedSummary().contains('secrets'));
  t('token removed (fine-grained)', !redact('use github_pat_11ABCDEFG0123456789abcdefghij_klmnopqrstuvwxyz0123456789 now').contains('github_pat_'));
  t('token removed (classic)', !redact('ghp_abcdefghijklmnopqrstuvwxyz0123456789').contains('ghp_'));
  t('google key removed', !redact('key AIzaSyA1234567890abcdefghijklmnopqrstuv end').contains('AIza'));
  t('openai-style key removed', !redact('sk-abcdefghijklmnopqrstuvwx1234').contains('sk-abc'));
  t('assignment removed', redact('api_key = "abcd1234efgh5678ijkl"').contains('[removed]') && !redact('api_key = "abcd1234efgh5678ijkl"').contains('abcd1234'));
  t('normal text untouched', redact('The token field is empty, add a key in settings.') == 'The token field is empty, add a key in settings.');

  print('--- Lessons (read from the real lessons.json)');
  final ls = parseLessons(File('../../lessons.json').readAsStringSync());
  t('real lessons.json parses', ls.length >= 2, '${ls.length} lessons');
  t('repeat of the num mistake is caught', lessonViolations("  final num = r['run_number'];", ls).isNotEmpty);
  t('the fixed version passes', lessonViolations("  final number = r['run_number'];", ls).isEmpty);
  t('strict jsonDecode of AI text is caught', lessonViolations('final j = jsonDecode(m.group(1)!.trim());', ls).isNotEmpty);
  t('looseJson version passes', lessonViolations('final j = looseJson(m.group(1)!.trim());', ls).isEmpty);
  t('a broken pattern never crashes', lessonViolations('abc', [Lesson('x', '', '', '', '', 'rule rule rule', '(unclosed', '', [], [])]).isEmpty);
  final blk = lessonsBlock(ls, 'the tool json parse keeps failing');
  t('lessonsBlock puts the relevant lesson first', blk.indexOf('jsonDecode') >= 0 && blk.indexOf('jsonDecode') < blk.indexOf('num'), blk.split('\n').take(3).join(' | '));
  t('no lessons => no block', lessonsBlock([], 'x') == '');
  t('garbage lessons file => empty, no crash', parseLessons('not json').isEmpty && parseLessons('{"lessons": 5}').isEmpty);

  print('--- Learned notes (internet drafts)');
  t('cleanNote strips control characters and caps length', cleanNote('a\u0000b\n\nc') == 'a b c' && cleanNote('x' * 900).length <= 403);
  t('source must be a real link', validSource('https://ai.google.dev/gemini-api/docs/models') && !validSource('javascript:alert(1)') && !validSource('not a link') && !validSource(''));
  t('short note refused', (await Notes.saveDraft('too short', 'https://example.com/a')).startsWith('error'));
  t('note without source refused', (await Notes.saveDraft('Gemini 2.5 flash is retired for new users.', '')).startsWith('error'));
  final saved = await Notes.saveDraft('Model gemini-2.5-flash is no longer available to new users.', 'https://ai.google.dev/gemini-api/docs/models');
  t('valid note saved as a DRAFT', saved.contains('DRAFT'), saved);
  t('same note not saved twice', (await Notes.saveDraft('Model gemini-2.5-flash is no longer available to new users.', 'https://ai.google.dev/gemini-api/docs/models')).contains('already'));
  t('drafts are NOT shown to the AI', (await Notes.promptBlock()) == '');
  final all0 = await Notes.all();
  await Notes.setStatus(all0.first.id, 'confirmed');
  final pb = await Notes.promptBlock();
  t('confirmed notes are shown, with source and date', pb.contains('no longer available') && pb.contains('ai.google.dev') && RegExp(r'\d{4}-\d\d-\d\d').hasMatch(pb), pb);
  await Notes.delete(all0.first.id);
  t('deleted note is gone', (await Notes.all()).isEmpty);

  print('--- Bounded provider retries');
  var retryCalls = 0;
  final retryValue = await retryBounded<String>(
    action: () async {
      retryCalls++;
      if (retryCalls == 1) throw TimeoutException('first attempt timed out');
      return 'ok';
    },
    shouldRetry: (e) => e is TimeoutException,
    maxAttempts: 2,
    delay: Duration.zero,
  );
  t('transient timeout retries once and succeeds', retryValue == 'ok' && retryCalls == 2, 'calls: $retryCalls');
  retryCalls = 0;
  var exhausted = false;
  try {
    await retryBounded<void>(
      action: () async { retryCalls++; throw TimeoutException('still down'); },
      shouldRetry: (e) => e is TimeoutException,
      maxAttempts: 2,
      delay: Duration.zero,
    );
  } on TimeoutException {
    exhausted = true;
  }
  t('retry attempts stop at the configured bound', exhausted && retryCalls == 2, 'calls: $retryCalls');
  retryCalls = 0;
  var immediate = false;
  try {
    await retryBounded<void>(
      action: () async { retryCalls++; throw StateError('bad input'); },
      shouldRetry: (e) => e is TimeoutException,
      maxAttempts: 3,
      delay: Duration.zero,
    );
  } on StateError {
    immediate = true;
  }
  t('non-transient errors do not retry', immediate && retryCalls == 1, 'calls: $retryCalls');
  var invalidLimit = false;
  try {
    await retryBounded<void>(
      action: () async {},
      shouldRetry: (_) => true,
      maxAttempts: 0,
    );
  } on ArgumentError {
    invalidLimit = true;
  }
  t('invalid retry limit is rejected', invalidLimit);
  t('cloud transient failures cool down briefly', transientProviderCooldown(onDevice: false) == const Duration(seconds: 30));
  t('on-device transient failures get a longer cooldown', transientProviderCooldown(onDevice: true) == const Duration(seconds: 60));

  print('--- Metrics and health');
  Map<String, dynamic> ev(String g, int p, int w, int f) => {'t': '2026-12-19T10:00:00', 'k': 'selftest', 'g': g, 'pass': p, 'warn': w, 'fail': f};
  t('no history => no warning', healthNote([]) == null && healthNote([ev('A', 5, 0, 0)]) == null);
  t('same or better => no warning', healthNote([ev('A', 5, 0, 1), ev('A', 6, 0, 0)]) == null);
  final hw = healthNote([ev('A', 6, 0, 0), ev('A', 4, 0, 2), ev('B', 3, 0, 0)]);
  t('more failures than before => warning names the group', hw != null && hw.contains('A') && hw.contains('2 failing now'), '$hw');
  final sm = summarize([ev('1. Guard', 20, 0, 0), {'t': '2026-12-19T11:00:00', 'k': 'doctor', 'v': 'FIXED'}, {'t': '2026-12-19T11:00:00', 'k': 'doctor', 'v': 'NOT_FIXED'}, {'t': '2026-12-19T11:00:00', 'k': 'upgrade', 'v': 'committed'}, {'t': '2026-12-19T11:00:00', 'k': 'upgrade', 'v': 'build_ok'}], 200, 14);
  t('summary shows guard rate, doctor success, updates', sm.contains('7.0%') && sm.contains('50% success') && sm.contains('1 built OK'), sm);
  await Metrics.logSelfTest('G1', 10, 0, 0);
  await Metrics.logSelfTest('G1', 8, 0, 2);
  await Metrics.countGuard(true);
  await Metrics.countGuard(false);
  t('stored events give a health warning', (await Metrics.healthWarning()) != null);
  t('stored summary mentions the guard counters', (await Metrics.summary()).contains('1 of 2 replies flagged'), await Metrics.summary());

  print('--- Main-chat claim check');
  final u = m('BOSS', 'make me a function', 'boss');
  t('chat: "I have pushed it to GitHub" with no tool is flagged', Guard.reviewChat('Done! I have pushed it to GitHub and the build passed.', [u]) != null);
  t('chat: same sentence AFTER a tool result is allowed', Guard.reviewChat('I have pushed it to GitHub.', [u, m('BOSS', '[tool results] pushed ok', 'tool')]) == null);
  t('chat: "I fixed the bug in the code above" (about its own text) is NOT flagged', Guard.reviewChat('I fixed the bug in the code above: the loop now stops at the end.', [u]) == null);
  t('chat: invented views number flagged', Guard.reviewChat('Your last video got 1200 views and was a hit.', [u]) != null);
  t('chat: honest hedge allowed', Guard.reviewChat("I can't verify the build; please run it and tell me the result.", [u]) == null);
  t('chat: a model name in normal explanation is not flagged', Guard.reviewChat('You could try gemini-2.5-flash for this, it is cheap.', [u]) == null);
  print('\nRESULT: $pass passed, $fail failed');
  if (fail > 0) exit(1);
}
