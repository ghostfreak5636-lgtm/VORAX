import 'dart:io';

// Small test harness for the engine suites. Same PASS/FAIL format as Bin/main.dart so the
// CI log reads the same way for every group.
class Harness {
  int pass = 0;
  int fail = 0;
  final List<String> failed = [];

  void t(String name, bool ok, [String note = '']) {
    if (ok) {
      pass++;
    } else {
      fail++;
      failed.add(name);
    }
    print('${ok ? 'PASS' : 'FAIL'}  $name${note.isEmpty ? '' : '  | $note'}');
  }

  void group(String title) => print('--- $title');

  int report() {
    print('\nRESULT: $pass passed, $fail failed');
    if (fail > 0) {
      print('failed checks: ${failed.join(' | ')}');
      exitCode = 1;
    }
    return fail;
  }
}
