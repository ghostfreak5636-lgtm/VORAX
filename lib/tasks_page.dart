import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'memory_store.dart';
import 'native_bridge.dart';

// SCHEDULED TASKS: Vision does a job at a set time (every day, or once) and leaves a report waiting.
// It runs while the app is alive. Vision's engine keeps the app running in the background, but
// Huawei's battery manager can still stop it. If that happens, missed tasks run the next time you open the app.

class TaskRunner {
  static Timer? _t;
  static bool _running = false;
  static final ValueNotifier<int> changed = ValueNotifier<int>(0);

  static void start() {
    if (_t != null) return;
    check();
    _t = Timer.periodic(const Duration(seconds: 30), (_) => check());
  }

  static Future<List<Map<String, dynamic>>> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      final s = p.getString('tasks_v1');
      if (s == null) return [];
      return (jsonDecode(s) as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> save(List<Map<String, dynamic>> l) async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString('tasks_v1', jsonEncode(l));
    } catch (_) {}
    changed.value++;
  }

  static Future<List<Map<String, dynamic>>> reports() async {
    try {
      final p = await SharedPreferences.getInstance();
      final s = p.getString('task_reports_v1');
      if (s == null) return [];
      return (jsonDecode(s) as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> saveReports(List<Map<String, dynamic>> l) async {
    try {
      final p = await SharedPreferences.getInstance();
      while (l.length > 30) {
        l.removeLast();
      }
      await p.setString('task_reports_v1', jsonEncode(l));
    } catch (_) {}
    changed.value++;
  }

  // When the task should next have run (or was due), in milliseconds. null when it is off or already finished.
  static int? dueAt(Map<String, dynamic> t, DateTime now) {
    if (t['enabled'] != true) return null;
    final last = (t['lastRun'] is num) ? (t['lastRun'] as num).toInt() : 0;
    if (t['kind'] == 'once') {
      final at = (t['onceMs'] is num) ? (t['onceMs'] as num).toInt() : 0;
      if (at == 0 || last > 0) return null;
      return at <= now.millisecondsSinceEpoch ? at : null;
    }
    final h = (t['hour'] is num) ? (t['hour'] as num).toInt() : 8;
    final m = (t['minute'] is num) ? (t['minute'] as num).toInt() : 0;
    final today = DateTime(now.year, now.month, now.day, h, m).millisecondsSinceEpoch;
    if (today <= now.millisecondsSinceEpoch && last < today) return today;
    return null;
  }

  static Future<void> check() async {
    if (_running) return;
    final list = await load();
    final now = DateTime.now();
    for (final t in list) {
      if (dueAt(t, now) != null) {
        await run(t['id'].toString());
        return; // one at a time; the next check picks up the rest
      }
    }
  }

  static Future<void> run(String id) async {
    if (_running) return;
    _running = true;
    changed.value++;
    try {
      final list = await load();
      final i = list.indexWhere((t) => t['id'] == id);
      if (i < 0) return;
      final t = list[i];
      t['lastRun'] = DateTime.now().millisecondsSinceEpoch; // set first, so a crash never repeats it forever
      await save(list);
      String out;
      try {
        out = await _ask((t['prompt'] ?? '').toString());
      } catch (e) {
        out = 'This task could not run: $e';
      }
      final reps = await reports();
      reps.insert(0, {'id': DateTime.now().millisecondsSinceEpoch.toString(), 'task': t['title'], 'text': out, 'ts': DateTime.now().millisecondsSinceEpoch, 'read': false});
      await saveReports(reps);
      final l2 = await load();
      final j = l2.indexWhere((x) => x['id'] == id);
      if (j >= 0) {
        if (l2[j]['kind'] == 'once') l2[j]['enabled'] = false;
        await save(l2);
      }
    } finally {
      _running = false;
      changed.value++;
    }
  }

  static bool get running => _running;

  static Future<String> _ask(String prompt) async {
    final g = await Gateway.connect();
    if (g == null) throw 'The built-in gateway is not running.';
    String brain = 'auto';
    try {
      final p = await SharedPreferences.getInstance();
      brain = p.getString('workshop_brain') ?? 'auto';
    } catch (_) {}
    final n = DateTime.now();
    final mem = await MemoryStore.block(maxChars: 800);
    final ctx = await MemoryStore.context(prompt, top: 3);
    final sys = 'You are Vision doing a scheduled task for your owner while they are away. It is ${n.year}-${n.month.toString().padLeft(2, '0')}-${n.day.toString().padLeft(2, '0')} ${n.hour.toString().padLeft(2, '0')}:${n.minute.toString().padLeft(2, '0')}. '
        'Write a clear, useful report they can read in under a minute. You cannot browse or act on the phone from here, so use your knowledge, their notes and their files, and say plainly when you do not know something or need current data.$mem'
        '${ctx.isEmpty ? '' : '\n\nFrom their files:\n$ctx'}';
    Object? last;
    for (var i = 0; i < 3; i++) {
      try {
        final r = await http
            .post(Uri.parse('${g.root}/v1/chat/completions'),
                headers: {'Content-Type': 'application/json', 'Authorization': 'Bearer ${g.apiKey}'},
                body: jsonEncode({
                  'model': brain,
                  'temperature': 0.5,
                  'max_tokens': 2500,
                  'messages': [
                    {'role': 'system', 'content': sys},
                    {'role': 'user', 'content': prompt},
                  ]
                }))
            .timeout(const Duration(minutes: 8));
        if (r.statusCode >= 400) throw 'Error ${r.statusCode}';
        final j = jsonDecode(utf8.decode(r.bodyBytes));
        return (j['choices'][0]['message']['content'] ?? '').toString().trim();
      } catch (e) {
        last = e;
        await Future.delayed(Duration(seconds: 4 + i * 8));
      }
    }
    throw last ?? 'Unknown error';
  }
}

class TasksPage extends StatefulWidget {
  const TasksPage({super.key});
  @override
  State<TasksPage> createState() => _TasksPageState();
}

class _TasksPageState extends State<TasksPage> {
  List<Map<String, dynamic>> tasks = [];
  List<Map<String, dynamic>> reps = [];

  void _t() => _load();

  @override
  void initState() {
    super.initState();
    TaskRunner.start();
    TaskRunner.changed.addListener(_t);
    _load();
  }

  @override
  void dispose() {
    TaskRunner.changed.removeListener(_t);
    super.dispose();
  }

  Future<void> _load() async {
    tasks = await TaskRunner.load();
    reps = await TaskRunner.reports();
    if (mounted) setState(() {});
  }

  String _when(Map<String, dynamic> t) {
    String two(num x) => x.toInt().toString().padLeft(2, '0');
    if (t['kind'] == 'once') {
      final d = DateTime.fromMillisecondsSinceEpoch((t['onceMs'] as num).toInt());
      return 'Once, ${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
    }
    return 'Every day at ${two(t['hour'] as num)}:${two(t['minute'] as num)}';
  }

  void _new() {
    var kind = 'daily';
    var time = const TimeOfDay(hour: 8, minute: 0);
    var day = DateTime.now();
    final title = TextEditingController();
    final prompt = TextEditingController();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => Padding(
          padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.of(c).viewInsets.bottom),
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('New task', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
              const SizedBox(height: 8),
              TextField(controller: title, decoration: const InputDecoration(labelText: 'Name', hintText: 'Morning plan', border: OutlineInputBorder())),
              const SizedBox(height: 8),
              TextField(controller: prompt, minLines: 3, maxLines: 6, decoration: const InputDecoration(labelText: 'What should Vision do?', hintText: 'Give me a short plan for my day and one thing to learn about AI.', border: OutlineInputBorder())),
              const SizedBox(height: 8),
              SegmentedButton<String>(
                showSelectedIcon: false,
                segments: const [ButtonSegment(value: 'daily', label: Text('Every day')), ButtonSegment(value: 'once', label: Text('Once'))],
                selected: {kind},
                onSelectionChanged: (v) => set(() => kind = v.first),
              ),
              const SizedBox(height: 6),
              Row(children: [
                OutlinedButton.icon(
                    icon: const Icon(Icons.schedule),
                    label: Text('${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}'),
                    onPressed: () async {
                      final x = await showTimePicker(context: c, initialTime: time);
                      if (x != null) set(() => time = x);
                    }),
                const SizedBox(width: 8),
                if (kind == 'once')
                  OutlinedButton.icon(
                      icon: const Icon(Icons.calendar_today),
                      label: Text('${day.year}-${day.month.toString().padLeft(2, '0')}-${day.day.toString().padLeft(2, '0')}'),
                      onPressed: () async {
                        final x = await showDatePicker(context: c, initialDate: day, firstDate: DateTime.now().subtract(const Duration(days: 1)), lastDate: DateTime.now().add(const Duration(days: 365)));
                        if (x != null) set(() => day = x);
                      }),
              ]),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: () async {
                    if (prompt.text.trim().isEmpty) return;
                    final list = await TaskRunner.load();
                    final now = DateTime.now();
                    final t = <String, dynamic>{
                      'id': now.millisecondsSinceEpoch.toString(),
                      'title': title.text.trim().isEmpty ? 'Task' : title.text.trim(),
                      'prompt': prompt.text.trim(),
                      'kind': kind,
                      'hour': time.hour,
                      'minute': time.minute,
                      'enabled': true,
                      'lastRun': 0,
                    };
                    if (kind == 'once') {
                      t['onceMs'] = DateTime(day.year, day.month, day.day, time.hour, time.minute).millisecondsSinceEpoch;
                    } else {
                      // a daily task made after today's time starts tomorrow, not instantly
                      final today = DateTime(now.year, now.month, now.day, time.hour, time.minute);
                      if (today.isBefore(now)) t['lastRun'] = now.millisecondsSinceEpoch;
                    }
                    list.insert(0, t);
                    await TaskRunner.save(list);
                    if (c.mounted) Navigator.pop(c);
                  },
                  child: const Text('Save task'),
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final unread = reps.where((r) => r['read'] != true).length;
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Scheduled tasks'),
          bottom: TabBar(tabs: [const Tab(text: 'Tasks'), Tab(text: unread > 0 ? 'Reports ($unread new)' : 'Reports')]),
        ),
        floatingActionButton: FloatingActionButton.extended(onPressed: _new, icon: const Icon(Icons.add), label: const Text('New task')),
        body: TabBarView(children: [_tasksTab(), _reportsTab()]),
      ),
    );
  }

  Widget _tasksTab() {
    return ListView(padding: const EdgeInsets.fromLTRB(12, 12, 12, 90), children: [
      const Text(
          'Vision does these on time and leaves a report. For best results turn off battery saving for Vision (Settings > Battery > App launch > Vision > manage manually). If the app is stopped, missed tasks run when you open it again.',
          style: TextStyle(color: Colors.white60, fontSize: 12)),
      const SizedBox(height: 8),
      if (tasks.isEmpty) const Padding(padding: EdgeInsets.all(20), child: Text('No tasks yet. Tap "New task".', textAlign: TextAlign.center)),
      for (final t in tasks)
        Card(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(child: Text((t['title'] ?? '').toString(), style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15))),
                Switch(
                    value: t['enabled'] == true,
                    onChanged: (v) async {
                      t['enabled'] = v;
                      if (v && t['kind'] == 'once') t['lastRun'] = 0;
                      await TaskRunner.save(tasks);
                    }),
              ]),
              Text(_when(t), style: const TextStyle(color: Colors.lightBlueAccent, fontSize: 12)),
              const SizedBox(height: 4),
              Text((t['prompt'] ?? '').toString(), maxLines: 3, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white70)),
              Row(children: [
                TextButton.icon(onPressed: TaskRunner.running ? null : () => TaskRunner.run(t['id'].toString()), icon: const Icon(Icons.play_arrow), label: Text(TaskRunner.running ? 'Working…' : 'Run now')),
                TextButton.icon(
                    onPressed: () async {
                      tasks.removeWhere((x) => x['id'] == t['id']);
                      await TaskRunner.save(tasks);
                    },
                    icon: const Icon(Icons.delete_outline),
                    label: const Text('Delete')),
              ]),
            ]),
          ),
        ),
    ]);
  }

  Widget _reportsTab() {
    return ListView(padding: const EdgeInsets.all(12), children: [
      if (reps.isEmpty) const Padding(padding: EdgeInsets.all(20), child: Text('No reports yet.', textAlign: TextAlign.center)),
      for (final r in reps)
        Card(
          child: ExpansionTile(
            initiallyExpanded: r['read'] != true,
            onExpansionChanged: (open) async {
              if (open && r['read'] != true) {
                r['read'] = true;
                await TaskRunner.saveReports(reps);
              }
            },
            leading: Icon(r['read'] == true ? Icons.drafts : Icons.mark_email_unread, color: r['read'] == true ? null : Colors.lightGreenAccent),
            title: Text((r['task'] ?? '').toString()),
            subtitle: Text(DateTime.fromMillisecondsSinceEpoch((r['ts'] as num).toInt()).toString().substring(0, 16)),
            children: [Padding(padding: const EdgeInsets.all(12), child: SelectableText((r['text'] ?? '').toString()))],
          ),
        ),
    ]);
  }
}
