import 'dart:convert';
import 'dart:io';
import '../lib/grounding.dart';
import '../lib/doc_logic.dart';
import '../lib/tool_parse.dart';

int pass = 0, fail = 0;
void t(String name, bool ok, [String note = '']) {
  if (ok) { pass++; } else { fail++; }
  print('${ok ? 'PASS' : 'FAIL'}  $name${note.isEmpty ? '' : '  | $note'}');
}
Map<String, dynamic> m(String who, String text, String kind) => {'who': who, 'text': text, 'kind': kind};

void main() {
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
  print('\nRESULT: $pass passed, $fail failed');
  if (fail > 0) exit(1);
}
