import 'dart:convert';

// RUN CODE: the rules around running a program the AI wrote.
// Nothing here executes anything by itself. It decides what may run, with which limits, how a
// failure is classified, and whether a retry is allowed. The browser sandbox in web_tools.dart
// and the hidden WebView do the actual work; this file is the part that can be tested.

enum RunLang { js, python }

RunLang runLangFrom(String s) {
  final t = s.trim().toLowerCase();
  if (t == 'py' || t == 'python') return RunLang.python;
  return RunLang.js;
}

class RunLimits {
  final Duration timeout;
  final int maxFiles;
  final int maxFileChars;
  final int maxTotalChars;
  final int maxOutputChars;
  const RunLimits({
    this.timeout = const Duration(seconds: 20),
    this.maxFiles = 12,
    this.maxFileChars = 40000,
    this.maxTotalChars = 120000,
    this.maxOutputChars = 4000,
  });

  static const RunLimits js = RunLimits(timeout: Duration(seconds: 15));
  static const RunLimits python = RunLimits(timeout: Duration(seconds: 150), maxFiles: 12);
}

class RunRequest {
  final RunLang lang;
  final Map<String, String> files;
  final String entry;
  final Map<String, String> library; // approved Library files, read-only
  final RunLimits limits;

  const RunRequest({
    required this.lang,
    required this.files,
    this.entry = 'main',
    this.library = const {},
    this.limits = const RunLimits(),
  });
}

enum RunOutcome { ok, error, timeout, refused, limit }

enum RunErrorKind { none, syntax, undefinedName, missingImport, timeout, permission, network, memory, assertion, unknown }

class RunResult {
  final RunOutcome outcome;
  final String stdout;
  final String stderr;
  final RunErrorKind errorKind;
  final int durationMs;
  final String message;

  const RunResult({
    required this.outcome,
    this.stdout = '',
    this.stderr = '',
    this.errorKind = RunErrorKind.none,
    this.durationMs = 0,
    this.message = '',
  });

  bool get ok => outcome == RunOutcome.ok;
  String get evidence => ok ? 'exit 0 in ${durationMs}ms' : '${errorKind.name}: ${message.isEmpty ? stderr : message}';
}

class RunGuard {
  static const Set<String> _allowedExt = {
    '.js', '.mjs', '.cjs', '.json', '.py', '.txt', '.md', '.csv', '.ts', '.dart',
  };

  // Returns null when the request may run, or the reason it may not.
  static String? validate(RunRequest r) {
    if (r.files.isEmpty) return 'there is no code to run';
    if (r.files.length > r.limits.maxFiles) return 'too many files (${r.files.length}); the limit is ${r.limits.maxFiles}';
    var total = 0;
    for (final e in r.files.entries) {
      final path = e.key.trim();
      if (path.isEmpty) return 'a file has no name';
      if (path.startsWith('/') || path.startsWith('\\') || RegExp(r'^[A-Za-z]:').hasMatch(path)) {
        return 'file names must be relative ($path)';
      }
      if (path.split(RegExp(r'[/\\]')).contains('..')) return 'file names must stay inside the project ($path)';
      if (path.startsWith('library/')) return 'library files are read-only ($path)';
      final ext = path.contains('.') ? '.${path.split('.').last.toLowerCase()}' : '';
      if (!_allowedExt.contains(ext)) return 'that file type cannot be run ($path)';
      if (e.value.length > r.limits.maxFileChars) {
        return 'file $path is too large (${e.value.length} chars); the limit is ${r.limits.maxFileChars}';
      }
      total += e.value.length;
    }
    if (total > r.limits.maxTotalChars) return 'the project is too large ($total chars); the limit is ${r.limits.maxTotalChars}';
    if (r.files[r.entry] == null) {
      final alt = _resolveEntry(r);
      if (alt == null) return 'the entry file "${r.entry}" is not in the project';
    }
    return null;
  }

  static String? _resolveEntry(RunRequest r) {
    for (final key in r.files.keys) {
      final base = key.split('/').last;
      final noExt = base.contains('.') ? base.substring(0, base.lastIndexOf('.')) : base;
      if (noExt == r.entry || base == r.entry) return key;
    }
    return null;
  }

  static String entryFile(RunRequest r) {
    if (r.files[r.entry] != null) return r.entry;
    return _resolveEntry(r) ?? r.entry;
  }

  // Library files are only readable when the owner added them to the Library; a program can
  // never reach anything else on the phone.
  static String? libraryAccess(RunRequest r, String name) {
    if (!r.library.containsKey(name)) return 'refused: "$name" is not an approved Library file';
    return null;
  }

  static RunErrorKind classify(String text) {
    final t = text.toLowerCase();
    if (t.trim().isEmpty) return RunErrorKind.none;
    if (t.contains('syntaxerror') || t.contains('syntax error') || t.contains('unexpected token')) return RunErrorKind.syntax;
    if (t.contains('timed out') || t.contains('timeout')) return RunErrorKind.timeout;
    if (t.contains('modulenotfounderror') || t.contains('no module named') || t.contains('cannot find module') || t.contains('importerror')) return RunErrorKind.missingImport;
    if (t.contains('permissionerror') || t.contains('access denied') || t.contains('not allowed')) return RunErrorKind.permission;
    if (t.contains('memoryerror') || t.contains('out of memory') || t.contains('allocation failed')) return RunErrorKind.memory;
    if (t.contains('assertionerror') || t.contains('assert')) return RunErrorKind.assertion;
    if (t.contains('networkerror') || t.contains('failed to fetch') || t.contains('connection refused')) return RunErrorKind.network;
    if (t.contains('is not defined') || t.contains('nameerror') || t.contains('undefined is not') || t.contains('cannot read properties of undefined')) return RunErrorKind.undefinedName;
    return RunErrorKind.unknown;
  }

  static String fixHint(RunErrorKind kind) {
    switch (kind) {
      case RunErrorKind.syntax:
        return 'Fix the syntax first: the program did not even start.';
      case RunErrorKind.undefinedName:
        return 'A name is used before it exists; check spelling and the order of declarations.';
      case RunErrorKind.missingImport:
        return 'An import is missing. In this sandbox only the standard library and the preloaded packages exist.';
      case RunErrorKind.timeout:
        return 'The program ran too long. Look for an endless loop or a very large input.';
      case RunErrorKind.permission:
        return 'The sandbox refused an operation. Programs cannot read the phone or the network here.';
      case RunErrorKind.memory:
        return 'The program used too much memory. Stream the data or work on smaller pieces.';
      case RunErrorKind.assertion:
        return 'A test assertion failed: the behaviour is wrong, not the syntax.';
      case RunErrorKind.network:
        return 'Network access is not available inside the sandbox.';
      case RunErrorKind.none:
        return 'The program ran.';
      case RunErrorKind.unknown:
        return 'Read the last line of the error and change the smallest thing that explains it.';
    }
  }

  // A retry needs evidence: a real error message from a real run, and attempts left.
  static bool canRetry(RunResult last, int attempt, {int maxAttempts = 3}) {
    if (attempt >= maxAttempts) return false;
    if (last.ok) return false;
    if (last.outcome == RunOutcome.refused || last.outcome == RunOutcome.limit) return false;
    return last.message.trim().isNotEmpty || last.stderr.trim().isNotEmpty;
  }
}

class FixAttempt {
  final int attempt;
  final RunResult result;
  final bool repaired;
  const FixAttempt(this.attempt, this.result, this.repaired);
  String get summary => 'attempt $attempt: ${result.ok ? 'passed' : result.errorKind.name} · ${result.evidence}';
}

class FixLoopResult {
  final List<FixAttempt> attempts;
  final RunResult last;
  const FixLoopResult(this.attempts, this.last);
  bool get ok => last.ok;
  String get trail => attempts.map((a) => a.summary).join('\n');
}

// Evidence-based retry loop: run, hand the real error to the repair function, run again.
// No error text means no retry, and the loop always stops.
class FixLoop {
  final int maxAttempts;
  const FixLoop({this.maxAttempts = 3});

  Future<FixLoopResult> run(
    RunRequest request,
    Future<RunResult> Function(RunRequest) execute,
    Future<RunRequest?> Function(RunResult failed, int attempt) repair,
  ) async {
    final attempts = <FixAttempt>[];
    var current = request;
    var last = await execute(current);
    attempts.add(FixAttempt(1, last, false));
    var attempt = 1;
    while (RunGuard.canRetry(last, attempt, maxAttempts: maxAttempts)) {
      final fixed = await repair(last, attempt);
      if (fixed == null) break;
      final why = RunGuard.validate(fixed);
      if (why != null) {
        last = RunResult(outcome: RunOutcome.refused, message: why);
        attempts.add(FixAttempt(attempt + 1, last, true));
        break;
      }
      current = fixed;
      attempt++;
      last = await execute(current);
      attempts.add(FixAttempt(attempt, last, true));
    }
    return FixLoopResult(attempts, last);
  }
}

// Turns program output into a test report. Only lines that really say PASS/FAIL are counted.
class TestReport {
  final int passed;
  final int failed;
  final List<String> failures;
  const TestReport(this.passed, this.failed, this.failures);

  static TestReport parse(String output) {
    var pass = 0, fail = 0;
    final fails = <String>[];
    for (final raw in output.split('\n')) {
      final line = raw.trim();
      final low = line.toLowerCase();
      if (RegExp(r'^(pass|ok|passed)\b').hasMatch(low)) {
        pass++;
      } else if (RegExp(r'^(fail|failed|not ok)\b').hasMatch(low)) {
        fail++;
        fails.add(line);
      }
    }
    return TestReport(pass, fail, fails);
  }

  bool get any => passed > 0 || failed > 0;
  String get summary => !any ? 'The program printed no test results.' : '$passed passed, $failed failed';
}

// ---------------------------------------------------------------- sandbox page builders
// Multi-file projects: each file becomes a module. The entry file runs last.
// Kept as plain strings so they can be checked without Flutter (and in node).
String buildJsHarness(RunRequest r) {
  final entry = RunGuard.entryFile(r);
  final b = StringBuffer();
  b.writeln('(function(){');
  b.writeln('  var __defs = {}, __cache = {};');
  b.writeln(r'  function __norm(n){ n = String(n).replace(/^\.\//, "").replace(/^\//, ""); return n.replace(/\.(js|mjs|cjs)$/, ""); }');
  b.writeln('  function __def(name, fn){ __defs[__norm(name)] = fn; }');
  b.writeln('  function __req(name){');
  b.writeln('    var k = __norm(name);');
  b.writeln('    if (__cache[k]) return __cache[k].exports;');
  b.writeln('    var m = {exports:{}}; __cache[k] = m;');
  b.writeln('    var fn = __defs[k];');
  b.writeln('    if (!fn) throw new Error("Cannot find module " + name);');
  b.writeln('    fn(m, m.exports, __req); return m.exports;');
  b.writeln('  }');
  b.writeln('  var __library = ${jsonEncode(r.library)};');
  b.writeln('  globalThis.readLibrary = function(name){');
  b.writeln('    if (!Object.prototype.hasOwnProperty.call(__library, name)) throw new Error("Library file not available: " + name);');
  b.writeln('    return __library[name];');
  b.writeln('  };');
  b.writeln('  globalThis.listLibrary = function(){ return Object.keys(__library); };');
  r.files.forEach((path, code) {
    final name = path.split('/').last;
    b.writeln('  __def(${jsonEncode(name)}, function(module, exports, require){');
    b.writeln(code);
    b.writeln('  });');
  });
  b.writeln('  __req(${jsonEncode(entry.split('/').last)});');
  b.writeln('})();');
  return b.toString();
}

// Python runs in Pyodide. The files are written into its virtual file system first, so a
// multi-file project imports its own modules exactly as it would on a computer.
String buildPyHarness(RunRequest r, {String base = '/project'}) {
  final entry = RunGuard.entryFile(r);
  final b = StringBuffer();
  b.writeln('import os, sys, json');
  b.writeln('__files = ${jsonEncode(r.files)}');
  b.writeln('__library = ${jsonEncode(r.library)}');
  b.writeln('__base = ${jsonEncode(base)}');
  b.writeln('os.makedirs(__base, exist_ok=True)');
  b.writeln('for __name, __src in __files.items():');
  b.writeln('    __path = os.path.join(__base, __name)');
  b.writeln('    os.makedirs(os.path.dirname(__path) or __base, exist_ok=True)');
  b.writeln('    with open(__path, "w") as __f: __f.write(__src)');
  b.writeln('def read_library(name):');
  b.writeln('    if name not in __library: raise PermissionError("Library file not available: " + name)');
  b.writeln('    return __library[name]');
  b.writeln('def list_library():');
  b.writeln('    return sorted(__library)');
  b.writeln('sys.path.insert(0, __base)');
  b.writeln('__entry = os.path.join(__base, ${jsonEncode(entry)})');
  b.writeln('__code = open(__entry).read()');
  b.writeln('__globals = {"__name__": "__main__", "__file__": __entry, "read_library": read_library, "list_library": list_library}');
  b.writeln('exec(compile(__code, __entry, "exec"), __globals)');
  return b.toString();
}
