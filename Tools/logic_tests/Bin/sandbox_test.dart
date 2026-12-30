import 'dart:io';

import 'harness.dart';
import '../lib/sandbox.dart';

// The generated sandbox pages are not just inspected here: the JavaScript harness really runs
// in node and the Python harness really runs in python3, so multi-file projects are verified.
Future<void> run(Harness h) async {
  h.group('Run code: limits, classification, evidence-based retries');

  RunRequest req(Map<String, String> files, {RunLang lang = RunLang.js, String entry = 'main', Map<String, String> library = const {}}) =>
      RunRequest(lang: lang, files: files, entry: entry, library: library);

  // ---------------------------------------------------------------- what may run
  h.t('empty project is refused', RunGuard.validate(req({})) != null);
  h.t('a simple project is allowed', RunGuard.validate(req({'main.js': 'console.log(1)'})) == null);
  h.t('an absolute path is refused', RunGuard.validate(req({'/etc/passwd': 'x'})) != null);
  h.t('a parent-directory path is refused', RunGuard.validate(req({'../x.js': 'x'})) != null);
  h.t('a shell script cannot be run', RunGuard.validate(req({'main.js': 'x', 'run.sh': 'rm -rf /'})) != null);
  h.t('a huge file is refused', RunGuard.validate(req({'main.js': 'x' * 40001})) != null);
  h.t('a missing entry file is refused', RunGuard.validate(req({'other.js': 'x'})) != null);
  h.t('a short entry name finds main.js', RunGuard.validate(req({'main.js': 'x'})) == null);
  h.t('too many files are refused', RunGuard.validate(req({for (var i = 0; i < 13; i++) 'f$i.js': 'x'})) != null);
  h.t('library files are read-only', RunGuard.validate(req({'main.js': 'x', 'library/a.txt': 'x'})) != null);
  final lib = req({'main.js': 'x'}, library: {'notes.txt': 'hello'});
  h.t('an approved library file is readable', RunGuard.libraryAccess(lib, 'notes.txt') == null);
  h.t('an unapproved file is not readable', (RunGuard.libraryAccess(lib, 'secrets.txt') ?? '').contains('refused'));

  // ---------------------------------------------------------------- classification
  h.t('syntax error is named', RunGuard.classify('SyntaxError: Unexpected token }') == RunErrorKind.syntax);
  h.t('undefined name is named', RunGuard.classify("ReferenceError: foo is not defined") == RunErrorKind.undefinedName);
  h.t('python name error is named', RunGuard.classify('NameError: name x is not defined') == RunErrorKind.undefinedName);
  h.t('missing module is named', RunGuard.classify("ModuleNotFoundError: No module named 'requests'") == RunErrorKind.missingImport);
  h.t('js missing module is named', RunGuard.classify('Error: Cannot find module ./lib') == RunErrorKind.missingImport);
  h.t('timeout is named', RunGuard.classify('Timed out after 15 seconds') == RunErrorKind.timeout);
  h.t('memory error is named', RunGuard.classify('MemoryError: unable to allocate 2 GiB') == RunErrorKind.memory);
  h.t('assertion failure is named', RunGuard.classify('AssertionError: expected 3 got 4') == RunErrorKind.assertion);
  h.t('permission refusal is named', RunGuard.classify('PermissionError: [Errno 13] Permission denied') == RunErrorKind.permission);
  h.t('empty error text is not an error', RunGuard.classify('') == RunErrorKind.none);
  h.t('each error kind has a concrete hint', RunErrorKind.values.every((k) => RunGuard.fixHint(k).length > 10));

  // ---------------------------------------------------------------- retry rules
  const failed = RunResult(outcome: RunOutcome.error, stderr: 'ReferenceError: x is not defined', errorKind: RunErrorKind.undefinedName, message: 'x is not defined');
  h.t('a real error allows a retry', RunGuard.canRetry(failed, 1));
  h.t('no retry when the attempt limit is reached', !RunGuard.canRetry(failed, 3, maxAttempts: 3));
  h.t('no retry after success', !RunGuard.canRetry(const RunResult(outcome: RunOutcome.ok), 1));
  h.t('no retry without evidence', !RunGuard.canRetry(const RunResult(outcome: RunOutcome.error), 1));
  h.t('a refusal is not retried', !RunGuard.canRetry(const RunResult(outcome: RunOutcome.refused, message: 'not allowed'), 1));

  // ---------------------------------------------------------------- the loop itself
  var runs = 0;
  final loop = await FixLoop(maxAttempts: 3).run(
    req({'main.js': 'broken'}),
    (r) async {
      runs++;
      return r.files['main.js'] == 'fixed'
          ? const RunResult(outcome: RunOutcome.ok, stdout: 'hello', durationMs: 12)
          : const RunResult(outcome: RunOutcome.error, stderr: 'SyntaxError: Unexpected token', errorKind: RunErrorKind.syntax, message: 'SyntaxError: Unexpected token');
    },
    (bad, attempt) async => req({'main.js': 'fixed'}),
  );
  h.t('the fix loop retries after a real error', runs == 2, 'runs: $runs');
  h.t('the loop reports success only after a passing run', loop.ok && loop.last.stdout == 'hello');
  h.t('the loop keeps an evidence trail', loop.trail.contains('attempt 1') && loop.trail.contains('attempt 2'), loop.trail);

  var stuckRuns = 0;
  final stuck = await FixLoop(maxAttempts: 2).run(
    req({'main.js': 'broken'}),
    (r) async {
      stuckRuns++;
      return const RunResult(outcome: RunOutcome.error, stderr: 'still broken', message: 'still broken');
    },
    (bad, attempt) async => req({'main.js': 'still broken'}),
  );
  h.t('the loop stops at the attempt limit', stuckRuns == 2 && !stuck.ok, 'runs: $stuckRuns');
  final noRepair = await FixLoop().run(
    req({'main.js': 'broken'}),
    (r) async => const RunResult(outcome: RunOutcome.error, stderr: 'boom', message: 'boom'),
    (bad, attempt) async => null,
  );
  h.t('the loop stops when no repair is offered', noRepair.attempts.length == 1);
  final refusedRepair = await FixLoop().run(
    req({'main.js': 'broken'}),
    (r) async => const RunResult(outcome: RunOutcome.error, stderr: 'boom', message: 'boom'),
    (bad, attempt) async => req({'../../etc/passwd': 'x'}),
  );
  h.t('a repair that breaks the rules is refused, not run', refusedRepair.last.outcome == RunOutcome.refused, refusedRepair.last.message);

  // ---------------------------------------------------------------- test reports
  final tr = TestReport.parse('PASS add works\nok subtract\nFAIL divide by zero\nrandom chatter\nnot ok mod');
  h.t('test results are counted from real output', tr.passed == 2 && tr.failed == 2, tr.summary);
  h.t('failures keep their line', tr.failures.length == 2 && tr.failures.first.contains('divide'), tr.failures.join(' | '));
  h.t('output without results says so', !TestReport.parse('hello').any && TestReport.parse('hello').summary.contains('no test results'));

  // ---------------------------------------------------------------- the JS harness really runs
  final jsProject = req({
    'main.js': "const math = require('./math');\nconsole.log('sum=' + math.add(2, 3));\nconsole.log('lib=' + readLibrary('notes.txt'));",
    'math.js': 'exports.add = function(a, b){ return a + b; };',
  }, library: {'notes.txt': 'from the library'});
  h.t('multi-file project passes the guard', RunGuard.validate(jsProject) == null);
  final jsSource = buildJsHarness(jsProject);
  h.t('the JS harness defines modules and library access', jsSource.contains('__def(') && jsSource.contains('readLibrary'));
  final jsDir = Directory.systemTemp.createTempSync('vision_js_');
  final jsFile = File('${jsDir.path}/harness.js')..writeAsStringSync(jsSource);
  final nodeRun = await Process.run('node', [jsFile.path]);
  h.t('the JS harness runs a two-file project in node', nodeRun.exitCode == 0 && '${nodeRun.stdout}'.contains('sum=5'),
      nodeRun.exitCode == 0 ? '${nodeRun.stdout}'.trim() : '${nodeRun.stderr}');
  h.t('library access works from inside the program', '${nodeRun.stdout}'.contains('from the library'), '${nodeRun.stdout}'.trim());
  jsDir.deleteSync(recursive: true);

  // ---------------------------------------------------------------- the Python harness really runs
  final pyProject = req({
    'main.py': 'import helpers\nprint(helpers.greet("owner"))\nprint(read_library("notes.txt"))',
    'helpers.py': 'def greet(name):\n    return "hello " + name',
  }, lang: RunLang.python, entry: 'main.py', library: {'notes.txt': 'python library text'});
  h.t('the python project passes the guard', RunGuard.validate(pyProject) == null);
  final pyDir = Directory.systemTemp.createTempSync('vision_py_');
  final pySource = buildPyHarness(pyProject, base: pyDir.path);
  final pyFile = File('${pyDir.path}/harness.py')..writeAsStringSync(pySource);
  final pyRun = await Process.run('python3', [pyFile.path]);
  h.t('the python harness imports its own module and runs', pyRun.exitCode == 0 && '${pyRun.stdout}'.contains('hello owner'),
      pyRun.exitCode == 0 ? '${pyRun.stdout}'.trim() : '${pyRun.stderr}');
  h.t('python library access works', '${pyRun.stdout}'.contains('python library text'), '${pyRun.stdout}'.trim());
  pyDir.deleteSync(recursive: true);
}
