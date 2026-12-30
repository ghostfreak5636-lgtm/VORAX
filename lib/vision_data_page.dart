import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'audit.dart';
import 'agent_runner.dart';
import 'context_builder.dart';
import 'memory_distiller.dart';
import 'overnight.dart';
import 'memory_engine.dart';
import 'personalization.dart';
import 'schedule_engine.dart';
import 'vision_ui.dart';

// MEMORY: what Vision remembers, with search, approval, privacy, conflicts, sync and migration.
class MemoryTab extends StatefulWidget {
  const MemoryTab({super.key});
  @override
  State<MemoryTab> createState() => _MemoryTabState();
}

class _MemoryTabState extends State<MemoryTab> with AutomaticKeepAliveClientMixin {
  final engine = MemoryEngine();
  final searchCtl = TextEditingController();
  final addCtl = TextEditingController();
  MemoryKind kind = MemoryKind.fact;
  bool private = false;
  String? error;
  bool loaded = false;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    searchCtl.dispose();
    addCtl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    await engine.load();
    if (mounted) setState(() => loaded = true);
  }

  Future<void> _add() async {
    final text = addCtl.text.trim();
    if (text.length < 3) {
      setState(() => error = 'Write a little more, so it is useful later.');
      return;
    }
    await engine.add(text, kind: kind, approved: true, private: private);
    addCtl.clear();
    if (mounted) setState(() => error = null);
  }

  Future<void> _export() async {
    final bundle = engine.exportForSync();
    await Clipboard.setData(ClipboardData(text: jsonEncode(bundle)));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Copied ${(bundle['items'] as List).length} memories (private ones stay here).')));
    }
  }

  Future<void> _import() async {
    final ctl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Paste memories from the other device'),
        content: TextField(controller: ctl, minLines: 4, maxLines: 8, decoration: const InputDecoration(border: OutlineInputBorder())),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Merge')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      final bundle = Map<String, dynamic>.from(jsonDecode(ctl.text.trim()) as Map);
      final r = engine.merge(bundle);
      if (!mounted) return;
      setState(() {});
      await showVisionText(context, 'Merge result', '${r.summary}${r.conflicts.isEmpty ? '' : '\n\nThe other device changed:\n${r.conflicts.join('\n')}'}');
    } catch (e) {
      if (mounted) setState(() => error = 'That text is not a memory export: $e');
    }
  }

  Future<void> _migrate() async {
    final ctl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Move the old memory across'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('Paste the old memory text (the lines that start with "-"). Vision adds every fact, then checks that all of them arrived.'),
          const SizedBox(height: 8),
          TextField(controller: ctl, minLines: 4, maxLines: 8, decoration: const InputDecoration(border: OutlineInputBorder())),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Migrate')),
        ],
      ),
    );
    if (ok != true) return;
    final report = await engine.migrateLegacyNotes(ctl.text);
    if (!mounted) return;
    setState(() {});
    await showVisionText(context, report.verified ? 'Migration verified' : 'Migration needs attention', '${report.summary}${report.missing.isEmpty ? '' : '\n\nMissing:\n${report.missing.join('\n')}'}');
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final t = Theme.of(context);
    if (!loaded) return const Center(child: CircularProgressIndicator());
    final hits = searchCtl.text.trim().isEmpty ? const <MemoryHit>[] : engine.search(searchCtl.text, top: 8, includeDrafts: true);
    final conflicts = engine.conflicts();
    final all = engine.active;
    return ListView(padding: const EdgeInsets.only(bottom: 24), children: [
      visionSection(context, 'What Vision remembers', note: engine.stats(), trailing: IconButton(icon: const Icon(Icons.refresh), onPressed: _load), children: [
        if (MemoryDistiller.waiting(engine) > 0)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(children: [
              Expanded(
                child: visionChip(context, '${MemoryDistiller.waiting(engine)} waiting for approval', icon: Icons.pending_actions, color: Theme.of(context).colorScheme.tertiary),
              ),
              TextButton(
                onPressed: () async {
                  for (final m in engine.items.where((i) => i.active && !i.approved).toList()) {
                    await engine.approve(m.id, isPrivate: m.private);
                  }
                  if (mounted) setState(() {});
                },
                child: const Text('Approve all'),
              ),
            ]),
          ),
        TextField(
          controller: searchCtl,
          decoration: const InputDecoration(border: OutlineInputBorder(), prefixIcon: Icon(Icons.search), hintText: 'Ask for something you told Vision before'),
          onChanged: (_) => setState(() {}),
        ),
        if (searchCtl.text.trim().isNotEmpty) ...[
          const SizedBox(height: 8),
          if (hits.isEmpty) visionEmpty(context, 'Nothing matches that yet.'),
          for (final h in hits)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(h.item.private ? Icons.lock_outline : Icons.memory, size: 18),
              title: Text(h.item.text),
              subtitle: Text('${h.item.kind.name} · match ${(h.similarity * 100).round()}%${h.item.private ? ' · stays on this phone' : ''}'),
            ),
        ],
      ]),
      visionSection(context, 'Add something to remember', children: [
        TextField(controller: addCtl, minLines: 1, maxLines: 3, decoration: const InputDecoration(border: OutlineInputBorder(), hintText: 'e.g. My sister Thandi visits on Sundays')),
        const SizedBox(height: 8),
        Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, children: [
          DropdownButton<MemoryKind>(
            value: kind,
            items: [for (final k in MemoryKind.values) DropdownMenuItem(value: k, child: Text(k.name))],
            onChanged: (v) => setState(() => kind = v ?? MemoryKind.fact),
          ),
          FilterChip(label: const Text('Keep on this phone'), selected: private, onSelected: (v) => setState(() => private = v)),
          FilledButton(onPressed: _add, child: const Text('Remember')),
        ]),
        if (error != null) Text(error!, style: TextStyle(color: t.colorScheme.error)),
      ]),
      if (conflicts.isNotEmpty)
        visionSection(context, 'Memories that disagree', note: 'Vision will not pick one silently. Choose the one that is still true.', children: [
          for (final c in conflicts)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('“${c.a.text}”\n“${c.b.text}”', style: t.textTheme.bodyMedium),
                Row(children: [
                  TextButton(onPressed: () async {
                    await engine.resolveConflict(c.a.id, c.b.id);
                    if (mounted) setState(() {});
                  }, child: const Text('Keep the first')),
                  TextButton(onPressed: () async {
                    await engine.resolveConflict(c.b.id, c.a.id);
                    if (mounted) setState(() {});
                  }, child: const Text('Keep the second')),
                ]),
              ]),
            ),
        ]),
      visionSection(context, 'All memories', note: '${all.length} kept. Tap one to approve, make it private, or forget it.', children: [
        if (all.isEmpty) visionEmpty(context, 'Nothing yet. Add a fact above, or let Vision save what you tell it.'),
        for (final m in all.reversed.take(60))
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(m.private ? Icons.lock_outline : (m.approved ? Icons.verified_outlined : Icons.drafts_outlined), size: 18),
            title: Text(m.text, maxLines: 2, overflow: TextOverflow.ellipsis),
            subtitle: Text('${m.kind.name} · ${clockTime(m.updated)}${m.approved ? '' : ' · waiting for you'}'),
            trailing: PopupMenuButton<String>(
              onSelected: (v) async {
                if (v == 'approve') await engine.approve(m.id, isPrivate: m.private);
                if (v == 'private') await engine.approve(m.id, isPrivate: !m.private);
                if (v == 'forget') await engine.forget(m.id);
                if (mounted) setState(() {});
              },
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'approve', child: Text('Approve')),
                PopupMenuItem(value: 'private', child: Text('Switch private')),
                PopupMenuItem(value: 'forget', child: Text('Forget')),
              ],
            ),
          ),
      ]),
      visionSection(context, 'Move and share', note: 'Private memories never leave this phone, and a merge never overwrites newer text silently.', children: [
        Wrap(spacing: 8, runSpacing: 8, children: [
          OutlinedButton.icon(onPressed: _export, icon: const Icon(Icons.ios_share), label: const Text('Copy for the other device')),
          OutlinedButton.icon(onPressed: _import, icon: const Icon(Icons.download), label: const Text('Merge from the other device')),
          OutlinedButton.icon(onPressed: _migrate, icon: const Icon(Icons.move_down), label: const Text('Migrate the old memory')),
          OutlinedButton.icon(
            onPressed: () async {
              final block = await ContextBuilder.block();
              if (!mounted) return;
              await showVisionText(context, 'What the chat sees', block.isEmpty ? 'Nothing yet. Vision starts every chat with no memory of you.' : block);
            },
            icon: const Icon(Icons.visibility_outlined),
            label: const Text('Preview what the chat sees'),
          ),
        ]),
      ]),
    ]);
  }
}

// ---------------------------------------------------------------- jobs

class JobsTab extends StatefulWidget {
  const JobsTab({super.key});
  @override
  State<JobsTab> createState() => _JobsTabState();
}

class _JobsTabState extends State<JobsTab> with AutomaticKeepAliveClientMixin {
  ScheduleEngine engine = ScheduleEngine();
  bool loaded = false;
  String? error;
  String? runningJob;
  String? sweep;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    engine = await ScheduleEngine.load();
    final last = await Overnight.lastReport();
    if (mounted) {
      setState(() {
        sweep = (last?['text'] ?? '').toString().isEmpty ? null : last!['text'].toString();
        loaded = true;
      });
    }
  }

  Future<void> _addJob() async {
    final title = TextEditingController();
    final prompt = TextEditingController();
    var repeat = JobRepeat.daily;
    final time = TimeOfDay.now();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, setLocal) => AlertDialog(
          title: const Text('New job'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: title, decoration: const InputDecoration(labelText: 'Name', border: OutlineInputBorder())),
            const SizedBox(height: 8),
            TextField(controller: prompt, minLines: 2, maxLines: 4, decoration: const InputDecoration(labelText: 'What should Vision do?', border: OutlineInputBorder())),
            const SizedBox(height: 8),
            DropdownButton<JobRepeat>(
              value: repeat,
              items: [for (final r in JobRepeat.values) DropdownMenuItem(value: r, child: Text(r.name))],
              onChanged: (v) => setLocal(() => repeat = v ?? JobRepeat.daily),
            ),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Add')),
          ],
        ),
      ),
    );
    if (ok != true) return;
    if (title.text.trim().isEmpty || prompt.text.trim().isEmpty) {
      setState(() => error = 'A job needs a name and a prompt.');
      return;
    }
    await engine.add(ScheduledJob(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      title: title.text.trim(),
      prompt: prompt.text.trim(),
      repeat: repeat,
      hour: time.hour,
      minute: time.minute,
    ));
    if (mounted) setState(() => error = null);
  }

  // Runs the job for real and records what actually happened. A job that could not run is a
  // failure in the history, never a cheerful "started".
  Future<void> _runNow(ScheduledJob job) async {
    if (runningJob != null) return;
    final audit = AuditLog();
    await audit.load();
    await audit.record(kind: AuditKind.scheduled, actor: 'owner', action: 'run_now', params: {'job': job.title}, approval: 'approved');
    setState(() => runningJob = job.id);
    final started = DateTime.now();
    try {
      final text = await AgentRunner.ask('jarvis', job.prompt, action: 'job_run', timeout: const Duration(minutes: 6));
      final ms = DateTime.now().difference(started).inMilliseconds;
      await engine.markRun(job.id, ok: true, text: text, durationMs: ms, approval: 'approved');
      if (job.title.trim().toLowerCase() == Overnight.title.toLowerCase()) {
        await Overnight.keepReport(text, at: DateTime.now().millisecondsSinceEpoch, ok: true);
      }
      if (mounted) {
        setState(() => sweep = text);
        await showVisionText(context, job.title, text);
      }
    } catch (e) {
      final ms = DateTime.now().difference(started).inMilliseconds;
      await engine.markRun(job.id, ok: false, error: '$e', durationMs: ms, approval: 'approved');
      if (mounted) setState(() => error = 'The job could not run: $e');
    } finally {
      if (mounted) setState(() => runningJob = null);
    }
  }

  Future<void> _installSweep() async {
    final added = await Overnight.install(engine);
    if (!mounted) return;
    setState(() {});
    if (!added) {
      setState(() => error = 'The overnight sweep is already scheduled.');
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Overnight sweep scheduled for 02:00. It runs the next time the app is open after that.')),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (!loaded) return const Center(child: CircularProgressIndicator());
    final now = DateTime.now();
    return ListView(padding: const EdgeInsets.only(bottom: 24), children: [
      visionSection(context, 'Overnight sweep', note: Overnight.describe(engine, DateTime.now()), children: [
        Text(
          'One job at 02:00 that reads the app and reports what is broken, what needs you, and what to do next. '
          'It runs the next time the app is open after that time, because Android will not wake an app by itself.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: 8),
        Wrap(spacing: 8, children: [
          FilledButton.icon(
            onPressed: Overnight.alreadyThere(engine) ? null : _installSweep,
            icon: const Icon(Icons.nightlight_outlined),
            label: Text(Overnight.alreadyThere(engine) ? 'Scheduled' : 'Schedule the sweep'),
          ),
          if (sweep != null)
            OutlinedButton.icon(
              onPressed: () => showVisionText(context, 'Last sweep', sweep!),
              icon: const Icon(Icons.article_outlined),
              label: const Text('Read the last report'),
            ),
        ]),
      ]),
      visionSection(context, 'Scheduled jobs', note: engine.stats(), trailing: IconButton(icon: const Icon(Icons.add), onPressed: _addJob), children: [
        if (engine.jobs.isEmpty) visionEmpty(context, 'No jobs yet. Add one and Vision will run it while the app is alive.'),
        for (final j in engine.jobs)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(j.title),
            subtitle: Text('${j.when}${j.requiresApproval ? ' · asks before acting' : ''}\nnext ${clockTime(engine.nextRun(j, now) ?? 0)} · last ${clockTime(j.lastRun)}${j.lastResult == null ? '' : ' · ${j.lastResult!.ok ? 'ok' : 'failed'}'}'),
            isThreeLine: true,
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
              Switch(
                value: j.enabled,
                onChanged: (v) async {
                  j.enabled = v;
                  await engine.save();
                  if (mounted) setState(() {});
                },
              ),
              PopupMenuButton<String>(
                onSelected: (v) async {
                  if (v == 'run') await _runNow(j);
                  if (v == 'delete') {
                    await engine.remove(j.id);
                    if (mounted) setState(() {});
                  }
                  if (v == 'history') {
                    final text = j.history.isEmpty ? 'No runs yet.' : j.history.reversed.map((r) => '${clockTime(r.at)} · ${r.ok ? 'ok' : 'failed'} · ${r.approval}${r.error.isEmpty ? '' : ' · ${r.error}'}').join('\n');
                    await showVisionText(context, j.title, text);
                  }
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'run', child: Text('Run now')),
                  PopupMenuItem(value: 'history', child: Text('History')),
                  PopupMenuItem(value: 'delete', child: Text('Delete')),
                ],
              ),
            ]),
          ),
      ]),
      visionSection(context, 'Why a job can be late', note: engine.androidNote, children: [
        if (error != null) Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        const Text('A job that was missed while the phone was off is written down as missed, with the reason. It is never counted as done.'),
      ]),
    ]);
  }
}

// ---------------------------------------------------------------- audit

class AuditTab extends StatefulWidget {
  const AuditTab({super.key});
  @override
  State<AuditTab> createState() => _AuditTabState();
}

class _AuditTabState extends State<AuditTab> with AutomaticKeepAliveClientMixin {
  AuditLog log = AuditLog();
  AuditKind? filter;
  bool loaded = false;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    await log.load();
    if (mounted) setState(() => loaded = true);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (!loaded) return const Center(child: CircularProgressIndicator());
    final entries = log.query(kind: filter, limit: 200);
    return ListView(padding: const EdgeInsets.only(bottom: 24), children: [
      visionSection(context, 'Everything Vision did', note: log.stats(), trailing: IconButton(icon: const Icon(Icons.refresh), onPressed: _load), children: [
        Wrap(spacing: 6, runSpacing: 4, children: [
          ChoiceChip(label: const Text('all'), selected: filter == null, onSelected: (_) => setState(() => filter = null)),
          for (final k in AuditKind.values)
            ChoiceChip(label: Text(k.name), selected: filter == k, onSelected: (v) => setState(() => filter = v ? k : null)),
        ]),
        const SizedBox(height: 6),
        Wrap(spacing: 8, runSpacing: 8, children: [
          OutlinedButton.icon(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: log.exportText()));
              if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Audit log copied.')));
            },
            icon: const Icon(Icons.copy_all),
            label: const Text('Copy the log'),
          ),
          OutlinedButton.icon(
            onPressed: () async {
              final ok = await showDialog<bool>(
                context: context,
                builder: (c) => AlertDialog(
                  title: const Text('Clear the audit log?'),
                  content: const Text('This deletes the history of what Vision did. It cannot be undone.'),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Keep it')),
                    FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Clear')),
                  ],
                ),
              );
              if (ok == true) {
                await log.clear();
                if (mounted) setState(() {});
              }
            },
            icon: const Icon(Icons.delete_outline),
            label: const Text('Clear'),
          ),
        ]),
      ]),
      visionSection(context, 'Newest first', note: 'Secrets are removed before anything is written here.', children: [
        if (entries.isEmpty) visionEmpty(context, 'Nothing recorded yet.'),
        for (final e in entries)
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(
              e.result == 'ok' ? Icons.check_circle_outline : (e.result == 'refused' ? Icons.block : Icons.error_outline),
              size: 18,
              color: e.result == 'ok' ? Colors.green : Theme.of(context).colorScheme.error,
            ),
            title: Text('${e.kind.name} · ${e.action}'),
            subtitle: Text('${e.when} · ${e.actor} · ${e.approval} · ${e.durationMs}ms${e.params == '{}' ? '' : '\n${e.params}'}${e.error.isEmpty ? '' : '\n${e.error}'}'),
          ),
      ]),
    ]);
  }
}

// ---------------------------------------------------------------- profile

class ProfileTab extends StatefulWidget {
  const ProfileTab({super.key});
  @override
  State<ProfileTab> createState() => _ProfileTabState();
}

class _ProfileTabState extends State<ProfileTab> with AutomaticKeepAliveClientMixin {
  Personalizer? p;
  final nameCtl = TextEditingController();
  final goalCtl = TextEditingController();
  final projectCtl = TextEditingController();

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    nameCtl.dispose();
    goalCtl.dispose();
    projectCtl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final loaded = await Personalizer.load();
    if (!mounted) return;
    setState(() {
      p = loaded;
      nameCtl.text = loaded.profile.name;
    });
  }

  Future<void> _refresh() async {
    final engine = MemoryEngine();
    await engine.load();
    final approved = engine.active.where((m) => m.approved).map((m) => m.text).toList();
    final added = await p!.refresh(approvedMemory: approved);
    if (!mounted) return;
    setState(() {});
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(added == 0 ? 'Nothing new to suggest.' : '$added suggestion(s) ready for you.')));
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final profile = p;
    if (profile == null) return const Center(child: CircularProgressIndicator());
    return ListView(padding: const EdgeInsets.only(bottom: 24), children: [
      visionSection(context, 'You', note: 'Vision uses this to be useful without asking the same thing twice.', children: [
        TextField(controller: nameCtl, decoration: const InputDecoration(labelText: 'Your name', border: OutlineInputBorder()), onSubmitted: (v) async {
          await profile.setOwner(name: v);
          if (mounted) setState(() {});
        }),
        const SizedBox(height: 8),
        Text('Goals', style: Theme.of(context).textTheme.labelLarge),
        for (final g in profile.profile.goals)
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(g),
            trailing: IconButton(icon: const Icon(Icons.close, size: 18), onPressed: () async {
              await profile.removeGoal(g);
              if (mounted) setState(() {});
            }),
          ),
        Row(children: [
          Expanded(child: TextField(controller: goalCtl, decoration: const InputDecoration(labelText: 'Add a goal', border: OutlineInputBorder()))),
          IconButton(icon: const Icon(Icons.add), onPressed: () async {
            if (await profile.addGoal(goalCtl.text)) goalCtl.clear();
            if (mounted) setState(() {});
          }),
        ]),
        const SizedBox(height: 8),
        Text('Projects', style: Theme.of(context).textTheme.labelLarge),
        for (final pr in profile.profile.projects)
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(pr.name),
            subtitle: Text('${pr.status.name}${pr.summary.isEmpty ? '' : ' · ${pr.summary}'}'),
            trailing: PopupMenuButton<ProjectStatus>(
              onSelected: (s) async {
                await profile.setProjectStatus(pr.id, s);
                if (mounted) setState(() {});
              },
              itemBuilder: (_) => [for (final s in ProjectStatus.values) PopupMenuItem(value: s, child: Text(s.name))],
            ),
          ),
        Row(children: [
          Expanded(child: TextField(controller: projectCtl, decoration: const InputDecoration(labelText: 'Add a project', border: OutlineInputBorder()))),
          IconButton(icon: const Icon(Icons.add), onPressed: () async {
            if (projectCtl.text.trim().isNotEmpty) {
              await profile.addProject(projectCtl.text);
              projectCtl.clear();
            }
            if (mounted) setState(() {});
          }),
        ]),
      ]),
      visionSection(context, 'Suggestions for you', note: 'Drafts and reminders only. Vision never sends, posts or starts anything from here: you accept a suggestion and then decide.', trailing: IconButton(icon: const Icon(Icons.refresh), onPressed: _refresh), children: [
        if (profile.proposed.isEmpty) visionEmpty(context, 'Nothing waiting. Add a goal or a project and ask for suggestions.'),
        for (final s in profile.proposed)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(s.title, style: Theme.of(context).textTheme.titleSmall),
              Text(s.body, style: Theme.of(context).textTheme.bodySmall),
              Text('Why: ${s.reason}', style: Theme.of(context).textTheme.labelSmall),
              Row(children: [
                TextButton(onPressed: () async {
                  final text = await profile.accept(s.id);
                  if (!mounted) return;
                  setState(() {});
                  if (text != null) {
                    await Clipboard.setData(ClipboardData(text: text));
                    if (!mounted) return;
                    await showVisionText(context, 'Accepted (copied)', '$text\n\nNothing was sent. Paste it where you want it, or edit it first.');
                  }
                }, child: const Text('Accept and copy')),
                TextButton(onPressed: () async {
                  await profile.dismiss(s.id);
                  if (mounted) setState(() {});
                }, child: const Text('Dismiss')),
              ]),
            ]),
          ),
      ]),
    ]);
  }
}
