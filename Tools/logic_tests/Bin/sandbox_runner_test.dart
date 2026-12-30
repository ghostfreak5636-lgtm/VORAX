import '../lib/sandbox.dart';
import '../lib/sandbox_runner.dart';
import 'harness.dart';

// The runner answers with one string. Everything the app concludes from it is decided here.
Future<void> run(Harness h) async {
  h.group('Runner output: reading what really happened');

  final ok = RunnerOutput.interpret('Output:\n2 + 3 = 5\nPASS add works', durationMs: 120);
  h.t('a clean run is ok', ok.ok, ok.evidence);
  h.t('the printed text is kept', ok.stdout.contains('2 + 3 = 5'), ok.stdout);
  h.t('the run time is recorded', ok.durationMs == 120);

  final failed = RunnerOutput.interpret('Output:\nstarting\n\nERROR: TypeError: add is not a function', durationMs: 90);
  h.t('an error is not ok', !failed.ok, failed.evidence);
  h.t('the output before the error is kept', failed.stdout.contains('starting'), failed.stdout);
  h.t('the error text is kept', failed.stderr.contains('is not a function'), failed.stderr);
  h.t('the error is classified, not guessed', failed.errorKind != RunErrorKind.none, failed.errorKind.name);

  final busy = RunnerOutput.interpret('error: another program is still running', durationMs: 1);
  h.t('a refusal is reported as a refusal', busy.outcome == RunOutcome.refused, busy.outcome.name);
  h.t('the reason is kept', busy.message.contains('still running'), busy.message);

  final slow = RunnerOutput.interpret('Output:\n\nERROR: Timed out after 15 seconds (an endless loop)', durationMs: 15000);
  h.t('a timeout is a timeout', slow.outcome == RunOutcome.timeout && slow.errorKind == RunErrorKind.timeout, slow.outcome.name);

  final silent = RunnerOutput.interpret('Output:\nThe program ran but printed nothing (use print or console.log).', durationMs: 40);
  h.t('printing nothing is not a failure', silent.ok);
  h.t('printing nothing is recognised', RunnerOutput.printedNothing(silent));

  final nothing = RunnerOutput.interpret('', durationMs: 0);
  h.t('an empty answer is an error, never a pass', !nothing.ok && nothing.errorKind == RunErrorKind.unknown);

  h.group('Repair: reading a whole project out of an answer');
  final base = RunRequest(lang: RunLang.js, files: {'main.js': 'throw new Error("x")'}, entry: 'main.js', limits: RunLimits.js);

  final good = SandboxFix.parse(
    'Here you go:\n```json\n{"files":{"main.js":"console.log(1)","helper.js":"module.exports = 1"},"note":"added the helper"}\n```\nDone.',
    base,
  );
  h.t('a fenced JSON answer is read', good != null && good.files.length == 2, '${good?.files.keys}');
  h.t('the entry file is kept', good?.entry == 'main.js', '${good?.entry}');
  h.t('the language is kept', good?.lang == RunLang.js);
  h.t('the note is read too', SandboxFix.note('{"files":{"main.js":"x"},"note":"added the helper"}') == 'added the helper');

  final prose = SandboxFix.parse('Sure! {"files":{"main.js":"console.log(2)"}} that should work', base);
  h.t('JSON with prose around it still works', prose != null && prose.files['main.js'] == 'console.log(2)');

  h.t('no JSON means no repair', SandboxFix.parse('I could not fix it, sorry.', base) == null);
  h.t('broken JSON means no repair', SandboxFix.parse('{"files":{"main.js":', base) == null);
  h.t('an answer without the entry file is refused', SandboxFix.parse('{"files":{"other.js":"x"}}', base) == null);
  h.t('an empty file is refused', SandboxFix.parse('{"files":{"main.js":"   "}}', base) == null);
  h.t('a path outside the project is refused', SandboxFix.parse('{"files":{"../../etc/passwd.js":"x","main.js":"y"}}', base) == null);
  h.t('a file type that cannot run is refused', SandboxFix.parse('{"files":{"main.js":"x","tool.exe":"y"}}', base) == null);
  h.t('a non-string file body is ignored', SandboxFix.parse('{"files":{"main.js":"x","bad.js":42}}', base)?.files.length == 1);

  final prompt = SandboxFix.prompt(base, failed);
  h.t('the prompt carries the real error', prompt.contains('is not a function'), prompt.split('\n').first);
  h.t('the prompt asks for the whole project as JSON', prompt.contains('"files"') && prompt.contains('main.js'));
  h.t('the prompt forbids the network', prompt.contains('do not use the network'));
}
