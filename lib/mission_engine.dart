import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

// MISSION ENGINE: a real task graph instead of a one-shot task list.
// Tasks have dependencies, five meaningful states, bounded parallel execution, retries,
// reassignment to another worker, cancellation, failure recovery and persistent state.
// The engine knows nothing about Flutter or about OMNILINK: a TaskExecutor is injected,
// so the same engine runs in the app (HTTP to agents) and in the logic tests (real async jobs).

enum TaskState { todo, blocked, running, completed, failed, cancelled }

TaskState taskStateFrom(String s) {
  for (final v in TaskState.values) {
    if (v.name == s) return v;
  }
  return TaskState.todo;
}

// What one worker run produced. A run is only a success when ok is true and a report exists.
class TaskRun {
  final bool ok;
  final String report;
  final String error;
  final String? worker;
  const TaskRun.ok(this.report, {this.worker}) : ok = true, error = '';
  const TaskRun.failed(this.error, {this.worker}) : ok = false, report = '';
}

typedef TaskExecutor = Future<TaskRun> Function(MissionTask task, String goal, String worker);

class MissionTask {
  final String id;
  String title;
  String prompt;
  final List<String> deps;
  String? worker;
  String? preferredWorker;
  int attempts;
  int reassignments;
  int maxAttempts;
  TaskState state;
  String report;
  String error;
  int startedAt;
  int finishedAt;

  MissionTask({
    required this.id,
    required this.title,
    required this.prompt,
    List<String>? deps,
    this.worker,
    this.preferredWorker,
    this.attempts = 0,
    this.reassignments = 0,
    this.maxAttempts = 2,
    this.state = TaskState.todo,
    this.report = '',
    this.error = '',
    this.startedAt = 0,
    this.finishedAt = 0,
  }) : deps = deps ?? <String>[];

  bool get isOpen => state == TaskState.todo || state == TaskState.blocked || state == TaskState.running;

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'prompt': prompt,
        'deps': deps,
        'worker': worker,
        'preferredWorker': preferredWorker,
        'attempts': attempts,
        'reassignments': reassignments,
        'maxAttempts': maxAttempts,
        'state': state.name,
        'report': report,
        'error': error,
        'startedAt': startedAt,
        'finishedAt': finishedAt,
      };

  static MissionTask fromJson(Map<String, dynamic> j) => MissionTask(
        id: '${j['id']}',
        title: (j['title'] ?? '').toString(),
        prompt: (j['prompt'] ?? '').toString(),
        deps: [for (final d in (j['deps'] as List? ?? const [])) d.toString()],
        worker: j['worker']?.toString(),
        preferredWorker: j['preferredWorker']?.toString(),
        attempts: (j['attempts'] as num?)?.toInt() ?? 0,
        reassignments: (j['reassignments'] as num?)?.toInt() ?? 0,
        maxAttempts: (j['maxAttempts'] as num?)?.toInt() ?? 2,
        state: taskStateFrom((j['state'] ?? 'todo').toString()),
        report: (j['report'] ?? '').toString(),
        error: (j['error'] ?? '').toString(),
        startedAt: (j['startedAt'] as num?)?.toInt() ?? 0,
        finishedAt: (j['finishedAt'] as num?)?.toInt() ?? 0,
      );
}

class MissionSnapshot {
  final String id;
  final String goal;
  final int created;
  final int updated;
  final List<MissionTask> tasks;

  MissionSnapshot({required this.id, required this.goal, required this.created, required this.updated, required this.tasks});

  Map<String, dynamic> toJson() => {
        'id': id,
        'goal': goal,
        'created': created,
        'updated': updated,
        'tasks': [for (final t in tasks) t.toJson()],
      };

  static MissionSnapshot fromJson(Map<String, dynamic> j) => MissionSnapshot(
        id: (j['id'] ?? '').toString(),
        goal: (j['goal'] ?? '').toString(),
        created: (j['created'] as num?)?.toInt() ?? 0,
        updated: (j['updated'] as num?)?.toInt() ?? 0,
        tasks: [for (final t in (j['tasks'] as List? ?? const [])) MissionTask.fromJson(Map<String, dynamic>.from(t as Map))],
      );
}

// The eight headings every worker report must use. A claim is only "evidenced" when the
// matching section names something specific; "None" and "not available" count as empty.
class WorkerReport {
  static const List<String> headings = [
    'assigned task',
    'files inspected',
    'files modified',
    'actions performed',
    'tests executed',
    'test results',
    'errors encountered',
    'remaining work',
  ];

  final Map<String, String> sections;
  WorkerReport(this.sections);

  String section(String heading) => sections[heading.toLowerCase()] ?? '';

  String get filesInspected => section('files inspected');
  String get filesModified => section('files modified');
  String get testsExecuted => section('tests executed');
  String get testResults => section('test results');

  static bool _empty(String v) {
    final s = v.trim().toLowerCase();
    return s.isEmpty || s == 'none' || s == 'n/a' || s.startsWith('none ') || s.startsWith('not available') || s.startsWith('no tests');
  }

  bool get claimsTests => !_empty(testsExecuted);
  bool get claimsEdits => !_empty(filesModified);
  bool get complete => sections.length >= 6;

  static WorkerReport parse(String text) {
    final out = <String, String>{};
    var current = '';
    final b = StringBuffer();
    void flush() {
      if (current.isNotEmpty) out[current] = b.toString().trim();
      b.clear();
    }

    for (final raw in text.split('\n')) {
      // Only strip markdown around the heading: underscores and backticks inside a report
      // are file names (lib/smart_routing_page.dart) and must survive.
      final line = raw
          .trim()
          .replaceFirst(RegExp(r'^[#>*\-\s]+'), '')
          .replaceFirst(RegExp(r'^\*\*'), '')
          .replaceAll('**:', ':')
          .replaceFirst(RegExp(r'\*\*$'), '')
          .trim();
      final m = RegExp(r'^(?:\d{1,2}[.)]\s*)?([A-Za-z ]{3,24})\s*[:\-–]\s*(.*)$').firstMatch(line);
      if (m != null) {
        final name = m.group(1)!.trim().toLowerCase();
        if (headings.contains(name)) {
          flush();
          current = name;
          b.write(m.group(2)!.trim());
          continue;
        }
      }
      if (line.toLowerCase().replaceAll(RegExp(r'[^a-z ]'), '') == (current.isEmpty ? '' : current)) continue;
      if (current.isNotEmpty) b.write(b.isEmpty ? line : '\n$line');
    }
    flush();
    return WorkerReport(out);
  }
}

class MissionSummary {
  final int total, completed, failed, cancelled, blocked, running, todo;
  const MissionSummary(this.total, this.completed, this.failed, this.cancelled, this.blocked, this.running, this.todo);

  bool get finished => running == 0 && todo == 0 && blocked == 0;

  String get text => 'total $total · completed $completed · running $running · todo $todo · blocked $blocked · failed $failed · cancelled $cancelled';
}

class MissionCycleException implements Exception {
  final String message;
  MissionCycleException(this.message);
  @override
  String toString() => message;
}

class MissionEngine {
  final TaskExecutor execute;
  final List<String> workers;
  final int maxConcurrent;
  final int maxTasks;
  final int maxAttempts;
  void Function(MissionEngine engine)? onChange;

  final List<MissionTask> _tasks = [];
  String goal = '';
  String id = '';
  int created = 0;
  bool _started = false;
  bool _stopped = false;
  int _running = 0;
  final Set<String> _busyWorkers = {};
  final Map<String, List<String>> _tried = {};

  MissionEngine({
    required this.execute,
    required this.workers,
    this.maxConcurrent = 4,
    this.maxTasks = 200,
    this.maxAttempts = 2,
  });

  List<MissionTask> get tasks => List.unmodifiable(_tasks);
  bool get started => _started;
  bool get busy => _running > 0 || _tasks.any((t) => t.state == TaskState.todo);
  int get runningCount => _running;

  MissionTask? byId(String taskId) {
    for (final t in _tasks) {
      if (t.id == taskId) return t;
    }
    return null;
  }

  MissionSummary summary() {
    int c(TaskState s) => _tasks.where((t) => t.state == s).length;
    return MissionSummary(_tasks.length, c(TaskState.completed), c(TaskState.failed), c(TaskState.cancelled),
        c(TaskState.blocked), c(TaskState.running), c(TaskState.todo));
  }

  void _notify() {
    final f = onChange;
    if (f != null) f(this);
  }

  // ---------------------------------------------------------------- validation
  static void validate(List<MissionTask> tasks) {
    final ids = <String>{};
    for (final t in tasks) {
      if (t.id.trim().isEmpty) throw MissionCycleException('every task needs an id');
      if (!ids.add(t.id)) throw MissionCycleException('duplicate task id ${t.id}');
    }
    for (final t in tasks) {
      for (final d in t.deps) {
        if (!ids.contains(d)) throw MissionCycleException('task ${t.id} depends on unknown task $d');
        if (d == t.id) throw MissionCycleException('task ${t.id} depends on itself');
      }
    }
    final state = <String, int>{}; // 0 unvisited, 1 visiting, 2 done
    void visit(String taskId) {
      final s = state[taskId] ?? 0;
      if (s == 2) return;
      if (s == 1) throw MissionCycleException('dependency cycle through task $taskId');
      state[taskId] = 1;
      final t = tasks.firstWhere((x) => x.id == taskId);
      for (final d in t.deps) {
        visit(d);
      }
      state[taskId] = 2;
    }

    for (final t in tasks) {
      visit(t.id);
    }
  }

  // ---------------------------------------------------------------- lifecycle
  Future<void> start(String missionGoal, List<MissionTask> plan) async {
    if (_started) throw StateError('this mission already started');
    if (plan.isEmpty) throw MissionCycleException('a mission needs at least one task');
    if (plan.length > maxTasks) throw MissionCycleException('too many tasks (${plan.length}); the limit is $maxTasks');
    validate(plan);
    goal = missionGoal;
    id = DateTime.now().microsecondsSinceEpoch.toString();
    created = DateTime.now().millisecondsSinceEpoch;
    _tasks
      ..clear()
      ..addAll(plan);
    for (final t in _tasks) {
      if (t.maxAttempts <= 0) t.maxAttempts = maxAttempts;
      if (t.state == TaskState.running) t.state = TaskState.todo;
    }
    _started = true;
    _stopped = false;
    _pump();
  }

  // Restores a saved mission. Tasks that were running when the app died go back to todo,
  // so no work is silently lost or silently counted as finished.
  Future<void> resume(MissionSnapshot snap) async {
    goal = snap.goal;
    id = snap.id;
    created = snap.created;
    _tasks
      ..clear()
      ..addAll(snap.tasks);
    for (final t in _tasks) {
      if (t.state == TaskState.running) {
        t.state = TaskState.todo;
        t.worker = null;
      }
    }
    _started = true;
    _stopped = false;
    _pump();
  }

  MissionSnapshot snapshot() => MissionSnapshot(
        id: id,
        goal: goal,
        created: created,
        updated: DateTime.now().millisecondsSinceEpoch,
        tasks: _tasks,
      );

  void stop() {
    _stopped = true;
    _notify();
  }

  bool cancel(String taskId) {
    final t = byId(taskId);
    if (t == null) return false;
    if (t.state == TaskState.completed) return false;
    t.state = TaskState.cancelled;
    t.finishedAt = DateTime.now().millisecondsSinceEpoch;
    t.error = 'cancelled by the owner';
    _pump();
    return true;
  }

  // Failure recovery: put a failed, blocked or cancelled task back in the queue.
  bool recover(String taskId) {
    final t = byId(taskId);
    if (t == null) return false;
    if (t.state == TaskState.completed || t.state == TaskState.running) return false;
    t.state = TaskState.todo;
    t.attempts = 0;
    t.error = '';
    t.worker = null;
    _tried.remove(t.id);
    _pump();
    return true;
  }

  // ---------------------------------------------------------------- scheduling
  bool _depsDone(MissionTask t) => t.deps.every((d) => byId(d)?.state == TaskState.completed);
  bool _depsDead(MissionTask t) =>
      t.deps.any((d) => const [TaskState.failed, TaskState.cancelled, TaskState.blocked].contains(byId(d)?.state));

  String? _freeWorker(MissionTask t) {
    final want = t.preferredWorker;
    if (want != null && workers.contains(want) && !_busyWorkers.contains(want)) return want;
    final tried = _tried[t.id] ?? const <String>[];
    for (final w in workers) {
      if (_busyWorkers.contains(w) || tried.contains(w)) continue;
      return w;
    }
    for (final w in workers) {
      if (!_busyWorkers.contains(w)) return w;
    }
    return null;
  }

  void _pump() {
    if (!_started || _stopped) {
      _notify();
      return;
    }
    var changed = true;
    while (changed) {
      changed = false;
      for (final t in _tasks) {
        if (t.state == TaskState.blocked && _depsDone(t)) {
          t.state = TaskState.todo;
          t.error = '';
          changed = true;
        }
        if (t.state != TaskState.todo) continue;
        if (_depsDead(t)) {
          t.state = TaskState.blocked;
          t.error = 'a task it depends on did not finish';
          changed = true;
          continue;
        }
        if (!_depsDone(t)) continue;
        if (_running >= maxConcurrent) continue;
        final w = _freeWorker(t);
        if (w == null) continue;
        _launch(t, w);
        changed = true;
      }
    }
    _notify();
  }

  void _launch(MissionTask t, String worker) {
    t.state = TaskState.running;
    t.worker = worker;
    t.attempts += 1;
    t.startedAt = DateTime.now().millisecondsSinceEpoch;
    t.error = '';
    _running += 1;
    _busyWorkers.add(worker);
    _tried.putIfAbsent(t.id, () => <String>[]).add(worker);
    unawaited(Future(() async {
      TaskRun run;
      try {
        run = await execute(t, goal, worker);
      } catch (e) {
        run = TaskRun.failed('$e', worker: worker);
      }
      _running -= 1;
      _busyWorkers.remove(worker);
      _finish(t, run);
    }));
  }

  // One tap after a bad run: the failed steps go back in the queue and the steps that were only
  // waiting on them are released, so a single bad answer does not freeze the rest of the plan.
  int reviveFailed() {
    var revived = 0;
    for (final t in _tasks) {
      if (t.state == TaskState.failed) {
        t.state = TaskState.todo;
        t.error = '';
        t.attempts = 0;
        t.reassignments = 0;
        t.worker = null;
        revived += 1;
      }
    }
    var changed = true;
    while (changed) {
      changed = false;
      for (final t in _tasks) {
        if (t.state != TaskState.blocked) continue;
        if (_depsDead(t)) continue;
        t.state = TaskState.todo;
        t.error = '';
        revived += 1;
        changed = true;
      }
    }
    _pump();
    return revived;
  }

  void _finish(MissionTask t, TaskRun run) {
    if (t.state != TaskState.running) {
      // cancelled or recovered while it was running: the late answer is not allowed to count.
      _pump();
      return;
    }
    if (run.ok && run.report.trim().isNotEmpty) {
      t.state = TaskState.completed;
      t.report = run.report;
      t.error = '';
      t.finishedAt = DateTime.now().millisecondsSinceEpoch;
      _pump();
      return;
    }
    final why = run.ok ? 'the worker returned an empty report' : (run.error.isEmpty ? 'the worker failed' : run.error);
    t.error = why;
    final tried = _tried[t.id] ?? const <String>[];
    final untried = workers.where((w) => !tried.contains(w)).toList();
    if (t.attempts < t.maxAttempts) {
      t.state = TaskState.todo; // retry, same or another free worker
      t.worker = null;
    } else if (untried.isNotEmpty) {
      t.state = TaskState.todo; // reassignment to a worker that has not tried this task yet
      t.reassignments += 1;
      t.attempts = 0;
      t.worker = null;
      t.preferredWorker = untried.first;
    } else {
      t.state = TaskState.failed;
      t.finishedAt = DateTime.now().millisecondsSinceEpoch;
    }
    _pump();
  }
}

// Turns the planner's JSON into tasks. Tolerant on purpose: models add prose, code fences
// and real line breaks inside strings, and a plan that cannot be read must be reported, not guessed.
class MissionPlan {
  final List<MissionTask> tasks;
  final String note;
  MissionPlan(this.tasks, [this.note = '']);

  static MissionPlan parse(String text, {required List<String> workers, required int maxTasks, int maxAttempts = 2}) {
    final body = _jsonBody(text);
    if (body == null) throw MissionCycleException('the planner did not return a JSON task list');
    dynamic j;
    try {
      j = jsonDecode(body);
    } catch (_) {
      try {
        j = jsonDecode(_escapeControlChars(body));
      } catch (_) {
        throw MissionCycleException('the planner JSON could not be read');
      }
    }
    if (j is! Map || j['tasks'] is! List) throw MissionCycleException('the planner JSON has no "tasks" list');
    final raw = (j['tasks'] as List).whereType<Map>().toList();
    if (raw.isEmpty) throw MissionCycleException('the planner returned no tasks');
    final out = <MissionTask>[];
    var dropped = 0;
    for (var i = 0; i < raw.length; i++) {
      if (out.length >= maxTasks) {
        dropped = raw.length - out.length;
        break;
      }
      final m = raw[i];
      final prompt = (m['task'] ?? m['prompt'] ?? '').toString().trim();
      if (prompt.isEmpty) {
        dropped++;
        continue;
      }
      final wanted = (m['agent'] ?? m['worker'] ?? '').toString().trim();
      final taskId = (m['id'] ?? 't${i + 1}').toString().trim();
      final deps = <String>[];
      for (final d in (m['depends_on'] ?? m['deps'] ?? const [])) {
        final s = d.toString().trim();
        if (s.isNotEmpty) deps.add(s);
      }
      out.add(MissionTask(
        id: taskId,
        title: (m['title'] ?? '').toString().trim().isEmpty ? 'Task ${out.length + 1}' : (m['title'] ?? '').toString().trim(),
        prompt: prompt,
        deps: deps,
        preferredWorker: workers.contains(wanted) ? wanted : null,
        maxAttempts: maxAttempts,
      ));
    }
    if (out.isEmpty) throw MissionCycleException('the planner returned no usable tasks');
    final known = out.map((t) => t.id).toSet();
    for (final t in out) {
      t.deps.removeWhere((d) => !known.contains(d)); // a dependency on a dropped task would block forever
    }
    MissionEngine.validate(out);
    return MissionPlan(out, dropped > 0 ? '$dropped task(s) were dropped (empty or over the limit)' : '');
  }

  static String? _jsonBody(String text) {
    final start = text.indexOf('{');
    final end = text.lastIndexOf('}');
    if (start < 0 || end <= start) return null;
    return text.substring(start, end + 1);
  }

  static String _escapeControlChars(String raw) {
    final b = StringBuffer();
    var inStr = false, esc = false;
    for (final u in raw.runes) {
      final c = String.fromCharCode(u);
      if (inStr) {
        if (esc) {
          b.write(c);
          esc = false;
        } else if (c == r'\') {
          b.write(c);
          esc = true;
        } else if (c == '"') {
          inStr = false;
          b.write(c);
        } else if (c == '\n') {
          b.write(r'\n');
        } else if (c == '\r') {
          b.write(r'\r');
        } else if (c == '\t') {
          b.write(r'\t');
        } else {
          b.write(c);
        }
      } else {
        if (c == '"') inStr = true;
        b.write(c);
      }
    }
    return b.toString();
  }
}

// A mission is finished when nothing is running or waiting, and every task ended in a
// terminal state. Blocked tasks count as finished only when their cause is terminal.
bool missionFinished(List<MissionTask> tasks) {
  if (tasks.isEmpty) return false;
  return tasks.every((t) => const [TaskState.completed, TaskState.failed, TaskState.cancelled, TaskState.blocked].contains(t.state));
}

// A mission survives a restart. What is saved is the plan and the progress, nothing else: a task
// that was running when the app died comes back as todo, so no work is silently counted as done.
class MissionStore {
  static const String key = 'vision_mission_v1';

  static Future<void> save(MissionSnapshot snap) async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(key, jsonEncode(snap.toJson()));
    } catch (_) {}
  }

  static Future<MissionSnapshot?> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(key);
      if (raw == null || raw.isEmpty) return null;
      final snap = MissionSnapshot.fromJson(Map<String, dynamic>.from(jsonDecode(raw) as Map));
      if (snap.tasks.isEmpty) return null;
      return snap;
    } catch (_) {
      return null;
    }
  }

  static Future<void> clear() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.remove(key);
    } catch (_) {}
  }
}
