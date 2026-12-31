import '../lib/diagnostics.dart';
import 'harness.dart';

// The owner can only send photos. The report is the thing he pastes instead, so its shape matters:
// every check listed, the failures repeated at the bottom, and no decoration to break a paste.
Future<void> run(Harness h) async {
  final all = [
    const CheckResult('helper answers /ping', true, 'helper vision-helper protocol 1'),
    const CheckResult('capabilities', true, 'protocol 1, features: 9'),
    const CheckResult('writes a file and proves it is on disk', true, 'C:\\W\\a.md (12 bytes, sha256 abcdef123456)'),
  ];
  final report = Diagnostics.report(all, helper: '192.168.0.33:8799', engine: '4 agents');
  h.t('the report names the helper', report.contains('192.168.0.33:8799'), report);
  h.t('the report names the engine', report.contains('4 agents'), report);
  h.t('the report counts the passes', report.contains('3 of 3 passed'), report);
  h.t('a passing report has no problem section', !report.contains('WHAT IS WRONG'), report);
  h.t('every check appears', all.every((c) => report.contains(c.name)), report);

  final withFailure = Diagnostics.report([
    const CheckResult('helper answers /ping', true, 'pong'),
    const CheckResult('can open the folder (reveal)', false, 'no — this helper is older than the app'),
  ]);
  h.t('a failure is counted', withFailure.contains('1 of 2 passed'), withFailure);
  h.t('the failures are repeated at the bottom', withFailure.contains('WHAT IS WRONG'), withFailure);
  h.t('the failing check and its reason are repeated',
      withFailure.contains('- can open the folder (reveal): no — this helper is older than the app'), withFailure);
  h.t('no old helper is mentioned when all pass', !report.contains('WHAT IS WRONG'));

  h.t('a check with no detail still reads', const CheckResult('x', true, '').toString().trim() == 'PASS  x');
  h.t('a failed check is marked FAIL', const CheckResult('x', false, 'why').toString() == 'FAIL  x  — why');
  h.t('an empty run says zero of zero', Diagnostics.report(const []).contains('0 of 0 passed'));
}
