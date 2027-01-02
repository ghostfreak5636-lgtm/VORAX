import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import 'agent_registry.dart';
import 'agent_runner.dart';
import 'agent_transport.dart';
import 'audit.dart';
import 'helper_client.dart';
import 'helper_sessions.dart';
import 'helper_store.dart';
import 'laptop_bridge.dart';
import 'mission_engine.dart';
import 'mission_preflight.dart';
import 'mission_step.dart';
import 'model_intel.dart';
import 'native_bridge.dart';
import 'prompts.dart';
import 'sandbox.dart';
import 'vision_data_page.dart';
import 'vision_helper_tab.dart';
import 'vision_multimodal_tab.dart';
import 'vision_sandbox_tab.dart';
import 'vision_ui.dart';

// The Vision Centre: missions, measured models, memory, jobs, audit, profile and the laptop.
// One place for the upgrades, so the chat screen stays as it was.

class VisionCenterPage extends StatelessWidget {
  const VisionCenterPage({super.key});

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 9,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Vision Centre'),
          bottom: const TabBar(isScrollable: true, tabs: [
            Tab(text: 'Missions'),
            Tab(text: 'Models'),
            Tab(text: 'Memory'),
            Tab(text: 'Jobs'),
            Tab(text: 'Audit'),
            Tab(text: 'Profile'),
            Tab(text: 'Laptop'),
            Tab(text: 'Voice & images'),
            Tab(text: 'Sandbox'),
          ]),
        ),
        body: const TabBarView(children: [
          MissionTab(),
          ModelsTab(),
          MemoryTab(),
          JobsTab(),
          AuditTab(),
          ProfileTab(),
          LaptopTab(),
          MultimodalTab(),
          SandboxTab(),
        ]),
      ),
    );
  }
}

// ---------------------------------------------------------------- missions

const missionWorkers = ['JARVIS', 'FRIDAY', 'VODYANITSA', 'MARINER', 'ULTRON', 'EDITH'];

const _plannerPrompt = '''You are the planner of a mission. Break the goal into 2 to 8 tasks that can run in order or in parallel.
Every task must be doable by one agent with the tools it already has, and must say what "done" means.
Reply with JSON only, no prose, in this shape:
{"tasks":[{"id":"t1","title":"short name","task":"what the agent must do and how it proves it","agent":"JARVIS","depends_on":[]}]}
"agent" must be one of the available agents. Use "depends_on" only when a task really needs the output of another.
If the goal asks for something to use or sell (an app, a game, a website, a tool, a bot), the tasks must write
that product's own files with write_files: source files, a project file, assets. Notes are not the product. One
task may write a README.md, and the last task must run, build or open the thing so the owner can see it.''';

const _reportContract = '''Do the task and report back using exactly these eight headings, one per line. If a heading has nothing in it, write "none".
Assigned task:
Files inspected:
Files modified:
Actions performed:
Tests executed:
Test results:
Errors encountered:
Remaining work:
Never claim a test or an edit you did not make.''';

class MissionTab extends StatefulWidget {
  const MissionTab({super.key});
  @override
  State<MissionTab> createState() => _MissionTabState();
}

class _MissionTabState extends State<MissionTab> with AutomaticKeepAliveClientMixin {
  final goalCtl = TextEditingController();
  final selected = <String>{'JARVIS', 'FRIDAY'};

  // The engine's own agent list, filled when the tab opens. Empty means "not known yet", and the
  // fixed list below is only a fallback for the case where the engine cannot be reached.
  List<String> registered = const [];
  String registryNote = '';
  String engineError = '';
  bool engineOk = false;
  bool laptop = false;
  // Every file this run can prove is on the laptop: path and the helper's byte count.
  final proved = <String, int>{};
  MissionEngine? engine;
  MissionPlan? plan;
  MissionSnapshot? saved;
  String? error;
  String status = '';
  bool planning = false;
  bool running = false;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _loadSaved();
    unawaited(_loadAgents());
  }

  // A ticked name the engine does not have wastes a whole step on 404 Unknown model.
  Future<void> _loadAgents() async {
    final link = await HelperStore.load();
    if (mounted) setState(() => laptop = link != null);
    try {
      final ep = await agentEndpoint();
      if (ep == null) {
        if (mounted) setState(() => engineError = 'the background engine is not available');
        return;
      }
      final names = await AgentTransport.agentNames(base: Uri.parse(ep.base), key: ep.key);
      if (!mounted) return;
      setState(() {
        engineOk = true;
        engineError = '';
        registered = names;
        final r = AgentRegistry.resolve(selected.toList(), names);
        selected
          ..clear()
          ..addAll(r.known);
        registryNote = names.isEmpty
            ? 'The engine listed no agents. Register an agent in OMNILINK before running a mission.'
            : AgentRegistry.warning(r.unknown, names);
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          engineOk = false;
          engineError = '$e';
          registryNote = 'Could not read the agent list from the engine: $e';
        });
      }
    }
  }

  List<Check> get checks => [
        ...MissionPreflight.check(
          engine: engineOk,
          agents: registered,
          chosen: selected.toList(),
          laptop: laptop,
          engineError: engineError,
        ),
        if (plan != null)
          MissionPreflight.deliverables(goalCtl.text.trim(), [for (final t in plan!.tasks) '${t.title} ${t.prompt}']),
      ];

  List<String> get workerChoices => registered.isEmpty ? missionWorkers : registered;

  Future<void> _loadSaved() async {
    final snap = await MissionStore.load();
    if (mounted) setState(() => saved = snap);
  }

  @override
  void dispose() {
    goalCtl.dispose();
    super.dispose();
  }

  // One place builds the engine, so a resumed mission behaves exactly like a fresh one.
  MissionEngine _buildEngine() => MissionEngine(
        workers: selected.toList(),
        maxConcurrent: 2,
        execute: (task, missionGoal, worker) async {
          try {
            final link = await HelperStore.load();
            final laptop = link != null;
            final text = await _ask(
              worker,
              'Mission goal: $missionGoal\n\nTask: ${task.prompt}\n\n'
              'If this task must produce a file, write it with write_file. Reading a file is not producing one.\n\n'
              '${laptop ? missionComputerNoteFor(MissionStep.fallbackPath(task.prompt, task.title)) : 'No laptop is connected, so you cannot run anything on it. Do not pretend you did.'}'
              '\n$_reportContract',
            );
            var body = text;
            var report = WorkerReport.parse(body);
            if (!report.complete) {
              // Models drift off the format. One firm reminder is cheaper than a failed step.
              final again = await _ask(
                worker,
                'Your last answer could not be read. Reply with ONLY the eight headings, one per line, '
                'each followed by one line of plain text. Write "none" when a heading has nothing.\n'
                'Assigned task:\nFiles inspected:\nFiles modified:\nActions performed:\n'
                'Tests executed:\nTest results:\nErrors encountered:\nRemaining work:\n\n'
                'Your last answer was:\n${text.length > 1200 ? text.substring(0, 1200) : text}',
              );
              body = again;
              report = WorkerReport.parse(again);
            }
            if (!report.complete) {
              final said = text.trim().replaceAll(RegExp(r'\s+'), ' ');
              return TaskRun.failed(
                'the agent did not answer with the eight headings (it said: "${said.length > 120 ? '${said.substring(0, 120)}…' : said}")',
                worker: worker,
              );
            }
            final tests = TestReport.parse(body);
            if (tests.failed > 0) {
              return TaskRun.failed('failing tests: ${tests.failures.take(3).join(' | ')}', worker: worker);
            }
            // The agent's laptop actions are the work. Until they run, the step has done nothing.
            final actions = MissionStep.computerActions(body).take(6).toList();
            final results = <Map<String, dynamic>>[];
            for (final a in actions) {
              final res = await _onLaptop(a);
              results.add(res);
              _noteWritten(a, res);
            }
            var v = MissionStep.verdict(
              prompt: task.prompt,
              report: body,
              actions: actions,
              results: results,
              hasLaptop: laptop,
            );
            var trace = v.trace;
            final silent = v.needsFile.isNotEmpty || v.line.contains('no laptop action');
            if (!v.ok && silent && laptop) {
              // The agent described the work but never wrote the file. One pointed retry: ask for the
              // action itself, not another description of it.
              final path = v.needsFile.isNotEmpty ? v.needsFile : MissionStep.fallbackPath(task.prompt, task.title);
              final second = await _ask(
                worker,
                'You did not write $path. Do not describe the work again. Reply with ONE fenced '
                'computer block that writes the complete document, like this:\n'
                '```computer\n{"type":"write_file","path":"$path","content":"...the whole document..."}\n```',
              );
              final more = MissionStep.computerActions(second).take(3).toList();
              for (final a in more) {
                actions.add(a);
                final res = await _onLaptop(a);
                results.add(res);
                _noteWritten(a, res);
              }
              var again = MissionStep.verdict(
                prompt: task.prompt,
                report: second,
                actions: more,
                results: results.sublist(results.length - more.length),
                hasLaptop: laptop,
              );
              if (again.ok) {
                v = again;
                trace = again.trace;
                body = second;
              } else {
                // Still no document. Keep the worker's own report as evidence, in a folder that
                // cannot be mistaken for the deliverable, and fail the step honestly.
                final reportAt = MissionStep.reportPath(task.title);
                final content = MissionStep.documentFrom(body);
                final res = await _onLaptop({'type': 'write_file', 'path': reportAt, 'content': content});
                final err = (res['error'] ?? '').toString();
                final remaining = MissionStep.remainingWork(body);
                final proof = err.isEmpty && MissionStep.writeProven(res, content.length)
                    ? ' Its report is at ${MissionStep.proofLine(MissionStep.savedPath(res, reportAt), res)}.'
                    : '';
                final broken = MissionStep.unreadableBlocks(body) + MissionStep.unreadableBlocks(second);
                v = StepVerdict(
                  false,
                  'the agent never wrote $path${remaining.isEmpty ? '' : ' (it says: "$remaining")'}.'
                  '${broken > 0 ? ' It did send $broken block(s) that could not be read.' : ''}$proof',
                );
              }
            }
            final clean = MissionStep.stripBlocks(body) + trace;
            if (!v.ok) return TaskRun.failed(v.line, worker: worker);
            return TaskRun.ok('$clean\n\n[step] ${v.line}', worker: worker);
          } catch (err) {
            return TaskRun.failed('$err', worker: worker);
          }
        },
      )..onChange = (e) {
        if (mounted) setState(() {});
        unawaited(MissionStore.save(e.snapshot()));
      };

  Future<void> _waitFor(MissionEngine e) async {
    while (mounted && e.busy) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
  }

  Future<String> _ask(String agent, String message) =>
      AgentRunner.ask(agent, message, action: 'mission_task');

  // A mission may drive the laptop, and every action waits for the owner's tap unless the owner has
  // already said "the rest of this mission". Approving seven actions one tap at a time is not
  // supervision, it is a queue.
  Future<Map<String, dynamic>> _onLaptop(Map<String, dynamic> action) async {
    final link = await HelperStore.load();
    if (link == null) return {'error': 'no laptop is connected'};
    final what = _describe(action);
    if (!mounted) return {'error': 'the mission screen was closed before this could be approved'};
    if (!_allowAll) {
      var rest = false;
      final yes = await showDialog<bool>(
        context: context,
        builder: (c) => StatefulBuilder(
          builder: (c, setLocal) => AlertDialog(
            title: const Text('Let the mission use the laptop?'),
            content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(what, maxLines: 6, overflow: TextOverflow.ellipsis),
              const SizedBox(height: 8),
              Row(children: [
                Checkbox(value: rest, onChanged: (v) => setLocal(() => rest = v ?? false)),
                const Expanded(child: Text('Allow every laptop action in this mission')),
              ]),
            ]),
            actions: [
              TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('No')),
              FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Allow')),
            ],
          ),
        ),
      );
      if (yes != true) {
        _activity.add('denied: $what');
        return {'error': 'the owner denied it'};
      }
      if (rest) {
        _allowAll = true;
        _activity.add('the owner allowed the rest of this mission');
      }
    }
    if (!mounted) return {'error': 'the mission screen was closed before this could be approved'};
    setState(() => _activity.add('sent: $what'));
    final res = await runComputer(link.address, link.key, action, () async => true);
    final err = (res['error'] ?? '').toString();
    if (mounted) {
      setState(() => _activity.add(err.isEmpty
          ? 'ok: $what${res['saved'] == null ? '' : ' → ${res['saved']}'}'
          : 'failed: $err'));
    }
    return res;
  }

  bool _allowAll = false;
  final List<String> _activity = [];

  // What the mission actually left on the laptop, so "6 of 6" is a list of files the owner can open
  // instead of a number he has to take on trust.
  final List<({String path, String proof})> _written = [];

  void _noteWritten(Map<String, dynamic> action, Map<String, dynamic> result) {
    final t = action['type'];
    if (t != 'write_file' && t != 'write_files') return;
    if ((result['error'] ?? '').toString().isNotEmpty) return;
    final path = MissionStep.savedPath(result, (action['path'] ?? '').toString());
    if (path.isEmpty) return;
    final size = result['size'] is int ? '${result['size']} bytes' : 'size not reported';
    final proof = '$path · $size';
    if (_written.any((w) => w.path == path)) return;
    if (mounted) setState(() => _written.add((path: path, proof: proof)));
  }

  String _describe(Map<String, dynamic> a) {
    final type = (a['type'] ?? 'computer').toString();
    if (type == 'write_files' && a['files'] is List) {
      final paths = (a['files'] as List).map((f) => f is Map ? '${f['path']}' : '').take(6).join(', ');
      return 'Write ${(a['files'] as List).length} file(s) into VisionWork on the laptop: $paths';
    }
    if (type == 'write_file') return 'Write ${a['path']} into VisionWork on the laptop';
    return jsonEncode(a);
  }

  Future<void> _makePlan() async {
    final goal = goalCtl.text.trim();
    if (goal.length < 8) {
      setState(() => error = 'Write the goal in one clear sentence first.');
      return;
    }
    if (selected.isEmpty) {
      setState(() => error = 'Pick at least one agent.');
      return;
    }
    if (registered.isNotEmpty) {
      final r = AgentRegistry.resolve(selected.toList(), registered);
      if (r.unknown.isNotEmpty) {
        setState(() => error = AgentRegistry.warning(r.unknown, registered));
        return;
      }
      if (r.known.isEmpty) {
        setState(() => error = 'Pick at least one agent the engine has.');
        return;
      }
    }
    setState(() {
      planning = true;
      error = null;
      status = 'Planning with ${selected.first}…';
      plan = null;
      engine = null;
    });
    try {
      final reply = await _ask(selected.first, '$_plannerPrompt\n\nAvailable agents: ${selected.join(', ')}.\n\nGoal: $goal');
      final p = MissionPlan.parse(reply, workers: selected.toList(), maxTasks: 12);
      if (!mounted) return;
      setState(() {
        plan = p;
        status = 'Plan ready: ${p.tasks.length} task(s).${p.note.isEmpty ? '' : ' ${p.note}'}';
        planning = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          error = 'Planning failed: $e';
          planning = false;
          status = '';
        });
      }
    }
  }

  Future<void> _runPlan() async {
    _allowAll = false;
    _activity.clear();
    final p = plan;
    if (p == null || running) return;
    final goal = goalCtl.text.trim();
    final e = _buildEngine();
    setState(() {
      engine = e;
      running = true;
      error = null;
      status = 'Running…';
    });
    try {
      await e.start(goal, p.tasks);
      await _waitFor(e);
      _collectProof(e);
      if (mounted) setState(() => status = 'Mission finished: ${e.summary().text}');
      await _showTheWork(e);
      await MissionStore.clear();
      if (mounted) setState(() => saved = null);
    } catch (err) {
      if (mounted) setState(() => error = 'Mission stopped: $err');
    } finally {
      // The legacy /request route opens a session per action on the helper, and it only has eight.
      // A finished mission is the moment to hand them all back, so the next run does not meet 429.
      unawaited(_freeSeats());
      if (mounted) setState(() => running = false);
    }
  }

  Future<void> _freeSeats() async {
    final link = await HelperStore.load();
    if (link == null) return;
    final freed = await HelperSessions.tidy(HelperClient(Uri.parse(link.address), link.key));
    if (freed > 0 && mounted) {
      setState(() => _activity.add('closed $freed laptop session(s) the mission left open'));
    }
  }

  // Read back what the run can prove from its own step reports, so the screen shows a list of
  // real files with real sizes rather than a sentence.
  void _collectProof(MissionEngine e) {
    proved.clear();
    final re = RegExp(r'([A-Za-z]:\\[^()\n]+\.\w+|VisionWork[/\\][^()\n]+\.\w+) \((\d+) bytes');
    for (final t in e.tasks) {
      for (final m in re.allMatches(t.report)) {
        proved[m.group(1)!] = int.tryParse(m.group(2)!) ?? 0;
      }
    }
  }

  // The owner's complaint was that the laptop screen did nothing at all. Files landing in a folder
  // he is not looking at is not visible work, so the mission offers to open that folder.
  Future<void> _showTheWork(MissionEngine e) async {
    if (!laptop) return;
    final wrote = e.tasks.where((t) => t.report.contains('[laptop] write_file')).length;
    if (wrote == 0) return;
    if (!mounted) return;
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Show the files on the laptop?'),
        content: Text('$wrote step(s) wrote files into VisionWork. Open that folder on the laptop now?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Not now')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Open the folder')),
        ],
      ),
    );
    if (yes != true) return;
    await _revealFolder();
  }

  Future<void> _revealFolder() async {
    final link = await HelperStore.load();
    if (link == null) return;
    final r = await runComputer(link.address, link.key, {'type': 'reveal'}, () async => true);
    if (!mounted) return;
    final err = (r['error'] ?? '').toString();
    if (err.isNotEmpty && err.contains('unknown action')) {
      // A helper from before the reveal action. Opening a written file still puts something on
      // the screen, and the folder comes with it in Explorer.
      final first = proved.keys.isEmpty ? '' : MissionStep.relativeToWork(proved.keys.first);
      if (first.isNotEmpty) {
        final o = await runComputer(link.address, link.key, {'type': 'open_file', 'path': first}, () async => true);
        final oerr = (o['error'] ?? '').toString();
        if (!mounted) return;
        if (oerr.isEmpty) {
          setState(() => status = 'Your helper is older than this app, so it opened $first instead of the '
              'folder. Re-download the helper from the Laptop tab to get the folder button.');
          return;
        }
      }
    }
    setState(() {
      status = err.isEmpty
          ? 'Opened ${(r['opened'] ?? 'VisionWork').toString()} on the laptop.'
          : 'Could not open the folder: $err (your helper may be older than this app; re-download it from the Laptop tab)';
    });
  }

  Future<void> _resume() async {
    final snap = saved;
    if (snap == null || running) return;
    final e = _buildEngine();
    setState(() {
      engine = e;
      running = true;
      error = null;
      status = 'Resuming ${snap.goal}…';
      goalCtl.text = snap.goal;
    });
    try {
      await e.resume(snap);
      await _waitFor(e);
      if (mounted) setState(() => status = 'Mission finished: ${e.summary().text}');
      await MissionStore.clear();
      if (mounted) setState(() => saved = null);
    } catch (err) {
      if (mounted) setState(() => error = 'Resume failed: $err');
    } finally {
      if (mounted) setState(() => running = false);
    }
  }

  Future<void> _discardSaved() async {
    await MissionStore.clear();
    if (mounted) setState(() => saved = null);
  }

  // What the step line says: the evidence first, then the agent's own words.
  String _taskLine(String report) {
    final step = RegExp(r'\[step\]\s*(.+)$', multiLine: true).firstMatch(report);
    if (step != null) return step.group(1)!.trim();
    final tests = TestReport.parse(report);
    if (tests.any) return tests.summary;
    final w = WorkerReport.parse(report);
    final actions = w.section('actions performed');
    if (actions.isNotEmpty && !actions.toLowerCase().startsWith('none')) return actions;
    final modified = w.filesModified;
    return modified.isEmpty ? 'report only' : modified;
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final e = engine;
    final summary = e?.summary();
    return ListView(padding: const EdgeInsets.only(bottom: 24), children: [
      visionSection(context, 'New mission',
          note: 'Vision plans the work, gives each task to an agent, and only accepts a task when the report shows real work.',
          children: [
            TextField(
              controller: goalCtl,
              minLines: 2,
              maxLines: 4,
              decoration: const InputDecoration(border: OutlineInputBorder(), hintText: 'What must be achieved? e.g. Make the release build pass and write down what was broken.'),
            ),
            const SizedBox(height: 10),
            Wrap(spacing: 6, runSpacing: 4, children: [
              for (final w in workerChoices)
                FilterChip(
                  label: Text(w),
                  selected: selected.contains(w),
                  onSelected: (v) => setState(() => v ? selected.add(w) : selected.remove(w)),
                ),
            ]),
            const SizedBox(height: 8),
            for (final c in checks)
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Icon(
                  switch (c.level) {
                    CheckLevel.ok => Icons.check_circle_outline,
                    CheckLevel.warn => Icons.info_outline,
                    CheckLevel.stop => Icons.error_outline,
                  },
                  size: 16,
                  color: switch (c.level) {
                    CheckLevel.ok => Colors.green,
                    CheckLevel.warn => Colors.amber,
                    CheckLevel.stop => Theme.of(context).colorScheme.error,
                  },
                ),
                const SizedBox(width: 6),
                Expanded(child: Text(c.line, style: const TextStyle(fontSize: 12))),
              ]),
            if (registryNote.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(registryNote, style: TextStyle(color: Theme.of(context).colorScheme.error, fontSize: 12)),
              ),
            const SizedBox(height: 6),
            Row(children: [
              FilledButton.icon(
                onPressed: planning ? null : _makePlan,
                icon: planning ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.account_tree_outlined),
                label: const Text('Plan'),
              ),
              const SizedBox(width: 10),
              FilledButton.tonalIcon(
                onPressed: plan == null || running || !MissionPreflight.canRun(checks) ? null : _runPlan,
                icon: const Icon(Icons.play_arrow),
                label: const Text('Run'),
              ),
            ]),
            if (proved.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text('On the laptop (${proved.length} file${proved.length == 1 ? '' : 's'}, proven by size and hash)',
                  style: Theme.of(context).textTheme.labelMedium),
              for (final f in proved.entries)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text('${f.key} · ${f.value} bytes', style: const TextStyle(fontSize: 11)),
                ),
              TextButton.icon(
                onPressed: running ? null : _revealFolder,
                icon: const Icon(Icons.folder_open, size: 16),
                label: const Text('Show VisionWork on the laptop'),
              ),
            ],
            if (status.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(status, style: Theme.of(context).textTheme.bodySmall),
            ],
            if (error != null) ...[
              const SizedBox(height: 8),
              Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ],
          ]),
      if (saved != null && engine == null)
        visionSection(context, 'Unfinished mission', note: 'Saved on this phone. Tasks that were running when the app stopped go back to the queue.', children: [
          Text(saved!.goal),
          const SizedBox(height: 6),
          Wrap(spacing: 8, children: [
            FilledButton.icon(onPressed: running ? null : _resume, icon: const Icon(Icons.play_arrow), label: const Text('Resume')),
            TextButton(onPressed: _discardSaved, child: const Text('Discard')),
          ]),
        ]),
      if (plan != null)
        visionSection(context, 'Plan', note: plan!.note.isEmpty ? null : plan!.note, children: [
          for (final t in plan!.tasks)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: CircleAvatar(radius: 12, child: Text(t.id.replaceAll('t', ''))),
              title: Text(t.title),
              subtitle: Text('${t.preferredWorker ?? 'any agent'}${t.deps.isEmpty ? '' : ' · after ${t.deps.join(', ')}'}\n${t.prompt}', maxLines: 3, overflow: TextOverflow.ellipsis),
            ),
        ]),
      if (e != null && e.tasks.isNotEmpty)
        visionSection(context, 'Mission progress',
            note: summary == null ? null : summary.text,
            children: [
              if (_written.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Expanded(
                        child: Text('Files this mission left on the laptop (${_written.length})',
                            style: Theme.of(context).textTheme.labelSmall),
                      ),
                      TextButton.icon(
                        onPressed: running ? null : () => _onLaptop({'type': 'reveal', 'path': '.'}),
                        icon: const Icon(Icons.folder_open, size: 16),
                        label: const Text('Folder'),
                      ),
                    ]),
                    for (final w in _written)
                      InkWell(
                        onTap: running ? null : () => _onLaptop({'type': 'open_file', 'path': w.path}),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: Text(w.proof,
                              style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis),
                        ),
                      ),
                    Text('Tap a file to open it on the laptop.', style: Theme.of(context).textTheme.bodySmall),
                  ]),
                ),
              if (_activity.isNotEmpty)
                Container(
                  margin: const EdgeInsets.only(bottom: 6),
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('What the laptop is doing', style: Theme.of(context).textTheme.labelSmall),
                    const SizedBox(height: 4),
                    for (final line in _activity.reversed.take(6).toList().reversed)
                      Text(line, style: const TextStyle(fontFamily: 'monospace', fontSize: 11), maxLines: 2, overflow: TextOverflow.ellipsis),
                  ]),
                ),
              if (e.tasks.any((t) => t.state == TaskState.failed || t.state == TaskState.blocked))
                Padding(
                  padding: const EdgeInsets.only(top: 4, bottom: 4),
                  child: Row(children: [
                    FilledButton.icon(
                      onPressed: running
                          ? null
                          : () {
                              final n = e.reviveFailed();
                              setState(() {});
                              unawaited(MissionStore.save(e.snapshot()));
                              ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                                content: Text(n == 0 ? 'nothing was waiting' : 'put $n step(s) back in the queue'),
                              ));
                            },
                      icon: const Icon(Icons.refresh),
                      label: const Text('Retry the failed steps'),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'A failed step stops the ones after it. This puts them back without starting a new plan.',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                  ]),
                ),
              for (final t in e.tasks)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    switch (t.state) {
                      TaskState.completed => Icons.check_circle,
                      TaskState.failed => Icons.error,
                      TaskState.blocked => Icons.pause_circle,
                      TaskState.running => Icons.sync,
                      TaskState.cancelled => Icons.cancel,
                      TaskState.todo => Icons.radio_button_unchecked,
                    },
                    color: switch (t.state) {
                      TaskState.completed => Colors.green,
                      TaskState.failed => Theme.of(context).colorScheme.error,
                      _ => Theme.of(context).colorScheme.primary,
                    },
                  ),
                  title: Text('${t.title} · ${t.worker ?? 'unassigned'}'),
                  subtitle: Text(
                    t.state == TaskState.failed
                        ? (t.error.isEmpty ? 'failed' : t.error)
                        : (t.report.isEmpty ? t.state.name : _taskLine(t.report)),
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ]),
    ]);
  }
}

// ---------------------------------------------------------------- models

class ModelsTab extends StatefulWidget {
  const ModelsTab({super.key});
  @override
  State<ModelsTab> createState() => _ModelsTabState();
}

class _ModelsTabState extends State<ModelsTab> with AutomaticKeepAliveClientMixin {
  ModelIntel intel = ModelIntel();
  List<String> models = [];
  String? chosen;
  String? error;
  String status = '';
  bool busy = false;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final gw = await Gateway.connect();
      if (gw == null) throw 'The background engine is not available.';
      final d = await gw.get('/admin/routes');
      final list = ((d['models'] as List?) ?? const []).map((e) => e.toString()).toList();
      final i = await ModelIntel.load();
      if (!mounted) return;
      setState(() {
        models = list;
        intel = i;
        chosen = chosen ?? (list.isEmpty ? null : list.first);
        error = null;
      });
    } catch (e) {
      if (mounted) setState(() => error = 'Cannot read the model list: $e');
    }
  }

  Future<void> _benchmark() async {
    final model = chosen;
    if (model == null) return;
    setState(() {
      busy = true;
      status = 'Testing $model with real calls…';
      error = null;
    });
    try {
      final gw = await Gateway.connect();
      if (gw == null) throw 'The background engine is not available.';
      final runner = ModelBenchmarker((m, task) async {
        final r = await http
            .post(Uri.parse('${gw.root}/v1/chat/completions'),
                headers: {'Content-Type': 'application/json', 'Authorization': 'Bearer ${gw.apiKey}'},
                body: jsonEncode({
                  'model': m,
                  'temperature': 0.2,
                  'max_tokens': 400,
                  'messages': [
                    {'role': 'user', 'content': task.prompt}
                  ]
                }))
            .timeout(const Duration(minutes: 3));
        if (r.statusCode >= 400) throw 'error ${r.statusCode}';
        final j = jsonDecode(utf8.decode(r.bodyBytes));
        final text = (j['choices'][0]['message']['content'] ?? '').toString();
        final usage = (j['usage'] as Map?) ?? const {};
        return (
          text: text,
          tokensIn: (usage['prompt_tokens'] as num?)?.toInt() ?? 0,
          tokensOut: (usage['completion_tokens'] as num?)?.toInt() ?? 0,
          memoryMb: null,
        );
      });
      // A multimodal task is skipped for a model that has no vision, instead of counting it as a failure.
      final tasks = BenchmarkTask.standard.where((t) => t.kind != TaskKind.multimodal).toList();
      final outcomes = await runner.measure(model, tasks: tasks);
      final audit = AuditLog();
      await audit.load();
      for (final o in outcomes) {
        if (o.sample != null) intel.record(o.sample!);
        await audit.record(
          kind: AuditKind.learning,
          actor: 'vision',
          action: 'benchmark',
          params: {'model': model, 'task': o.sample?.note ?? '', 'ok': o.ok},
          result: o.ok ? 'ok' : 'error',
          error: o.error,
          durationMs: o.sample?.latencyMs ?? 0,
        );
      }
      await intel.save();
      final fails = outcomes.where((o) => !o.ok).length;
      if (!mounted) return;
      setState(() {
        busy = false;
        status = 'Tested $model: ${outcomes.length - fails} of ${outcomes.length} calls answered. Quality is only scored when someone grades the answers, so it stays empty here.';
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          busy = false;
          error = 'Test failed: $e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return ListView(padding: const EdgeInsets.only(bottom: 24), children: [
      visionSection(context, 'Measured, not guessed',
          note: 'Vision remembers what each model actually did on this phone: speed, success, and quality only when a person graded the answer. A model with no runs is never picked as if it were tested.',
          trailing: IconButton(icon: const Icon(Icons.refresh), onPressed: _load),
          children: [
            if (models.isEmpty) visionEmpty(context, 'No models are listed yet. Open Smart routing once the engine is running.'),
            if (models.isNotEmpty)
              DropdownButtonFormField<String>(
                initialValue: chosen,
                items: [for (final m in models) DropdownMenuItem(value: m, child: Text(m, overflow: TextOverflow.ellipsis))],
                onChanged: (v) => setState(() => chosen = v),
                decoration: const InputDecoration(labelText: 'Model', border: OutlineInputBorder()),
              ),
            const SizedBox(height: 8),
            FilledButton.icon(
              onPressed: busy || chosen == null ? null : _benchmark,
              icon: busy ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.speed),
              label: const Text('Run a real test'),
            ),
            if (status.isNotEmpty) ...[const SizedBox(height: 8), Text(status, style: Theme.of(context).textTheme.bodySmall)],
            if (error != null) ...[const SizedBox(height: 8), Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error))],
          ]),
      visionSection(context, 'Best for each kind of work', children: [
        for (final kind in TaskKind.values)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(width: 110, child: Text(kind.name, style: Theme.of(context).textTheme.bodySmall)),
              Expanded(
                child: Builder(builder: (c) {
                  final pick = intel.pick(kind, among: models.isEmpty ? null : models);
                  return Text(pick.ok ? '${pick.model} — ${pick.reason}' : pick.reason);
                }),
              ),
            ]),
          ),
        const SizedBox(height: 6),
        OutlinedButton(
          onPressed: () => showVisionText(context, 'Model report', intel.report(models: models.isEmpty ? null : models)),
          child: const Text('Show the full report'),
        ),
      ]),
    ]);
  }
}
