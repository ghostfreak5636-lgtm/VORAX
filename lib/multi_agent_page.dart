import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'native_bridge.dart';

class MissionAgent {
  final String id;
  String worker;
  String status;
  String task;
  String report;
  MissionAgent(this.id, {String? worker, this.status = 'waiting', this.task = '', this.report = ''}) : worker = worker ?? id;
}

class MultiAgentPage extends StatefulWidget {
  const MultiAgentPage({super.key});
  @override
  State<MultiAgentPage> createState() => _MultiAgentPageState();
}

class _MultiAgentPageState extends State<MultiAgentPage> {
  final mission = TextEditingController();
  String root = '', key = '', helperUrl = '', helperKey = '';
  List<String> available = [];
  final selected = <String>{};
  final agents = <MissionAgent>[];
  List<Map<String, dynamic>> history = [];
  String phase = 'Connect to OMNILINK to load agents.';
  String supervisorReport = '';
  bool loading = true, running = false;
  String cursorStatus = 'Desktop helper not connected';

  Map<String, String> get headers => {'Content-Type': 'application/json', 'Authorization': 'Bearer $key'};

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    mission.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final g = await Gateway.connect();
      if (g == null || g.apiKey.isEmpty) throw 'OMNILINK is not running or its app key is missing.';
      root = g.root;
      key = g.apiKey;
      final p = await SharedPreferences.getInstance();
      helperUrl = (p.getString('helperUrl') ?? '').trim().replaceAll(RegExp(r'/+$'), '');
      helperKey = (p.getString('helperKey') ?? '').trim();
      final r = await http.get(Uri.parse('$root/v1/agents'), headers: headers).timeout(const Duration(seconds: 15));
      if (r.statusCode != 200) throw 'Could not load agents: HTTP ${r.statusCode}';
      final j = jsonDecode(utf8.decode(r.bodyBytes));
      available = ((j['data'] ?? []) as List).map((e) => (e['id'] ?? '').toString()).where((e) => e.isNotEmpty).toList();
      if (!available.contains('vision')) throw 'The Vision supervisor agent is not configured in OMNILINK.';
      selected
        ..clear()
        ..addAll(available.where((e) => e != 'vision').take(4));
      if (helperUrl.isNotEmpty && helperKey.isNotEmpty) {
        try {
          final c = await http.get(Uri.parse('$helperUrl/capabilities'), headers: {'X-Helper-Key': helperKey}).timeout(const Duration(seconds: 4));
          if (c.statusCode == 200) {
            final caps = jsonDecode(c.body);
            final features = (caps is Map && caps['features'] is List) ? (caps['features'] as List).map((e) => e.toString()).toSet() : <String>{};
            final v = features.contains('virtual_cursor_ids');
            final q = features.contains('session_scoped_requests');
            final d = features.contains('desktop_sessions');
            cursorStatus = '${q ? 'Agent-isolated request queues available' : 'Session queues unavailable'} · ${v ? 'Logical cursor IDs available' : 'Logical cursor IDs unavailable'} · ${d ? 'Isolated desktop sessions available' : 'Separate OS desktops require a VM/RDP host'}';
          } else {
            cursorStatus = 'Helper connected, but multi-session capability is not advertised.';
          }
        } catch (_) {
          cursorStatus = 'Helper configured; multi-cursor capability endpoint unavailable.';
        }
      } else {
        cursorStatus = 'No Windows helper configured. Agent missions can still run in parallel.';
      }
      final raw = p.getString('vision_missions_v1');
      if (raw != null) history = (jsonDecode(raw) as List).map((e) => Map<String, dynamic>.from(e as Map)).take(12).toList();
      phase = available.isEmpty ? 'No agents are configured in OMNILINK.' : 'Ready. Select agents and assign a mission.';
    } catch (e) {
      phase = '$e';
    }
    if (mounted) setState(() => loading = false);
  }

  Future<String> _chat(String agent, String prompt, {int seconds = 150}) async {
    final r = await http.post(Uri.parse('$root/v1/agents/$agent/chat/completions'), headers: headers, body: jsonEncode({
      'messages': [
        {'role': 'user', 'content': prompt}
      ],
      'temperature': 0.25,
      'max_tokens': 2200,
    })).timeout(Duration(seconds: seconds));
    if (r.statusCode != 200) throw 'HTTP ${r.statusCode}: ${r.body.length > 700 ? r.body.substring(0, 700) : r.body}';
    final j = jsonDecode(utf8.decode(r.bodyBytes));
    final c = (j['choices']?[0]?['message']?['content'] ?? '').toString().trim();
    if (c.isEmpty) throw 'Agent returned an empty response.';
    return c.length > 7000 ? c.substring(0, 7000) : c;
  }

  String _workerPrompt(MissionAgent a, String goal) =>
      'MISSION ID: ${DateTime.now().microsecondsSinceEpoch}\\n'
      'You are a specialist worker for Vision. Work only on your assigned task using the context supplied in this conversation. This integration does not give you file, shell, machine, or test-runner access. Do not claim that you inspected or modified files or ran tests unless the evidence is present in this conversation.\\n'
      'Return these eight headings and state "None" or "Not available in this text-only run" where applicable: '
      '1. Assigned task; 2. Files inspected; 3. Files modified; 4. Actions performed; '
      '5. Tests executed; 6. Test results; 7. Errors encountered; 8. Remaining work.\\n\\n'
      'ASSIGNED TASK:\\n${a.task}\\n\\nOVERALL OWNER GOAL:\\n$goal';
  String _jsonObject(String s) {
    final a = s.indexOf('{'), b = s.lastIndexOf('}');
    if (a < 0 || b <= a) throw 'Vision planner did not return a JSON task plan.';
    return s.substring(a, b + 1);
  }

  Future<void> _runMission() async {
    final goal = mission.text.trim();
    if (goal.isEmpty || running) return;
    if (selected.isEmpty) {
      setState(() => phase = 'Select at least one specialist agent.');
      return;
    }
    setState(() {
      running = true;
      supervisorReport = '';
      agents
        ..clear()
        ..addAll(selected.map((e) => MissionAgent(e, status: 'planning')));
      phase = 'Vision is decomposing the mission…';
    });
    try {
      final plannerPrompt = 'You are Vision, the mission commander. Decompose the owner\'s mission into independent, non-overlapping specialist tasks for only these available agents: ${selected.join(', ')}. Use every selected agent only if useful; do not invent agents. Return ONLY valid JSON, no markdown, in this exact shape: {"tasks":[{"agent":"agent_id","task":"specific task and expected deliverable"}]}. Create at most ${selected.length} tasks, one per agent. Tasks must be research/analysis/planning/code-review text work only. Do not claim agents can access files, screens, cursors, APIs, or machines unless the task input explicitly supplies that capability. Mission: $goal';
      final planText = await _chat('vision', plannerPrompt, seconds: 100);
      final plan = jsonDecode(_jsonObject(planText));
      final rawTasks = (plan['tasks'] as List?) ?? const [];
      final mapped = <String, String>{};
      for (final item in rawTasks) {
        if (item is! Map) continue;
        final id = (item['agent'] ?? '').toString().toLowerCase();
        final task = (item['task'] ?? '').toString().trim();
        if (selected.contains(id) && task.isNotEmpty && !mapped.containsKey(id)) mapped[id] = task;
      }
      for (final a in agents) {
        a.task = mapped[a.id] ?? 'Independently analyse this mission from your specialist perspective. Provide a concrete, evidence-aware deliverable, identify assumptions and risks, and state what you could not verify. Mission: $goal';
        a.status = 'working';
      }
      if (mounted) setState(() => phase = 'Running ${agents.length} agents concurrently…');
      final results = await Future.wait(agents.map((a) async {
        try {
          final out = await _chat(a.worker, _workerPrompt(a, goal));
          a.report = out;
          a.status = 'reported';
          if (mounted) setState(() {});
          return '${a.id.toUpperCase()} REPORT (worker ${a.worker}):\n$out';
        } catch (e) {
          a.report = '$e';
          a.status = 'failed';
          if (mounted) setState(() {});
          return '${a.id.toUpperCase()} FAILED: $e';
        }
      }));
      // One bounded reassignment uses an available, previously idle specialist.
      // It keeps the failed task intact and records which backup actually ran it.
      final backups = available.where((id) => id != 'vision' && !selected.contains(id)).toList();
      for (var i = 0; i < agents.length && backups.isNotEmpty; i++) {
        final a = agents[i];
        if (a.status != 'failed') continue;
        final backup = backups.removeAt(0);
        final originalWorker = a.worker;
        a.worker = backup;
        a.status = 'reassigning';
        if (mounted) setState(() => phase = 'Reassigning ${a.id.toUpperCase()} task to ${backup.toUpperCase()}…');
        try {
          final out = await _chat(backup, _workerPrompt(a, goal));
          a.report = 'Reassigned from $originalWorker to $backup.\n\n$out';
          a.status = 'reported (reassigned)';
          results[i] = '${a.id.toUpperCase()} REPORT (reassigned to $backup):\n${a.report}';
        } catch (e) {
          a.report = 'Original worker $originalWorker failed; reassigned worker $backup failed too: $e';
          a.status = 'failed';
          results[i] = '${a.id.toUpperCase()} FAILED after reassignment to $backup: $e';
        }
        if (mounted) setState(() {});
      }
      if (mounted) setState(() => phase = 'Vision is checking agent reports…');
      final reviewPrompt = 'You are Vision, the mission supervisor. Review the reports below against the owner goal. Identify contradictions, unsupported claims, missing work, duplicated work and concrete next steps. Do not pretend you independently verified anything; distinguish agent claims from verified evidence. Give each agent a verdict (accepted / needs correction / failed), then produce a consolidated result and a short list of remaining blockers.\n\nOWNER GOAL:\n$goal\n\nAGENT REPORTS:\n${results.join('\n\n---\n\n')}';
      supervisorReport = await _chat('vision', reviewPrompt, seconds: 120);
      final record = {
        'goal': goal,
        'time': DateTime.now().millisecondsSinceEpoch,
        'agents': [for (final a in agents) {'id': a.id, 'worker': a.worker, 'status': a.status, 'task': a.task, 'report': a.report}],
        'review': supervisorReport,
      };
      history.insert(0, record);
      if (history.length > 12) history = history.take(12).toList();
      final p = await SharedPreferences.getInstance();
      await p.setString('vision_missions_v1', jsonEncode(history));
      phase = 'Mission run complete. Vision reviewed the reports; see the verdicts below.';
    } catch (e) {
      phase = 'Mission stopped: $e';
    } finally {
      if (mounted) setState(() => running = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Vision · Agent Command Centre'), actions: [IconButton(onPressed: loading ? null : _load, icon: const Icon(Icons.refresh), tooltip: 'Refresh agents')]),
      body: loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(padding: const EdgeInsets.all(14), children: [
              Card(child: Padding(padding: const EdgeInsets.all(12), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Row(children: [Icon(Icons.hub), SizedBox(width: 8), Text('Mission control', style: TextStyle(fontWeight: FontWeight.bold))]),
                const SizedBox(height: 6),
                Text(phase),
                const SizedBox(height: 8),
                Text('Computer concurrency: $cursorStatus', style: const TextStyle(fontSize: 12, color: Colors.white70)),
                const SizedBox(height: 8),
                const Text('Agents receive separate assignments and return independent reports. Vision reviews the combined results before presenting a mission outcome. This first integration runs parallel agent jobs; actual independent mouse/keyboard sessions require the Windows helper to implement the advertised multi-cursor and desktop-session protocol.', style: TextStyle(fontSize: 12)),
              ]))),
              const SizedBox(height: 8),
              const Text('Choose specialist agents', style: TextStyle(fontWeight: FontWeight.bold)),
              for (final id in available.where((e) => e != 'vision')) CheckboxListTile(dense: true, value: selected.contains(id), title: Text(id.toUpperCase()), subtitle: const Text('Independent mission worker'), onChanged: running ? null : (v) => setState(() { if (v == true) { if (selected.length < 4) selected.add(id); } else { selected.remove(id); } })),
              const SizedBox(height: 8),
              TextField(controller: mission, minLines: 3, maxLines: 7, enabled: !running, decoration: const InputDecoration(border: OutlineInputBorder(), labelText: 'Mission for Vision', hintText: 'Describe the outcome you want Vision and her agents to achieve.')),
              const SizedBox(height: 10),
              FilledButton.icon(onPressed: running ? null : _runMission, icon: running ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.rocket_launch), label: Text(running ? 'Mission running…' : 'Plan and execute mission')),
              if (agents.isNotEmpty) ...[
                const SizedBox(height: 18),
                const Text('Live agent lanes', style: TextStyle(fontWeight: FontWeight.bold)),
                for (final a in agents) Card(child: ListTile(leading: Icon(a.status.startsWith('reported') ? Icons.task_alt : a.status == 'failed' ? Icons.error_outline : Icons.sync, color: a.status == 'failed' ? Colors.redAccent : null), title: Text(a.id.toUpperCase()), subtitle: Text('${a.status.toUpperCase()} · worker ${a.worker.toUpperCase()}\n${a.task}', maxLines: 5, overflow: TextOverflow.ellipsis), isThreeLine: true, trailing: a.status == 'working' ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : null)),
              ],
              if (supervisorReport.isNotEmpty) ...[
                const SizedBox(height: 12),
                const Text('Vision supervisor review', style: TextStyle(fontWeight: FontWeight.bold)),
                Card(child: Padding(padding: const EdgeInsets.all(12), child: SelectableText(supervisorReport))),
                for (final a in agents) if (a.report.isNotEmpty) ExpansionTile(title: Text('${a.id.toUpperCase()} · ${a.status}'), subtitle: Text(a.task, maxLines: 2, overflow: TextOverflow.ellipsis), children: [Padding(padding: const EdgeInsets.all(12), child: SelectableText(a.report))]),
              ],
              if (history.isNotEmpty) ...[
                const SizedBox(height: 18),
                const Text('Previous mission reports', style: TextStyle(fontWeight: FontWeight.bold)),
                for (final h in history) ListTile(leading: const Icon(Icons.history), title: Text((h['goal'] ?? '').toString(), maxLines: 2, overflow: TextOverflow.ellipsis), subtitle: Text(DateTime.fromMillisecondsSinceEpoch((h['time'] as num?)?.toInt() ?? 0).toString()), onTap: () => showDialog(context: context, builder: (_) => AlertDialog(title: const Text('Saved mission report'), content: SingleChildScrollView(child: SelectableText((h['review'] ?? '').toString())), actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))]))),
              ],
            ]),
    );
  }
}
