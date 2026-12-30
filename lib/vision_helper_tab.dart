import 'dart:convert';

import 'package:flutter/material.dart';

import 'audit.dart';
import 'helper_client.dart';
import 'vision_ui.dart';

// LAPTOP: agent sessions on the Windows helper. Every action still waits for the owner's
// approval on the laptop or on the phone; this screen only queues and reads results.

class LaptopTab extends StatefulWidget {
  const LaptopTab({super.key});
  @override
  State<LaptopTab> createState() => _LaptopTabState();
}

class _LaptopTabState extends State<LaptopTab> with AutomaticKeepAliveClientMixin {
  final urlCtl = TextEditingController();
  final keyCtl = TextEditingController();
  HelperClient? client;
  HelperCapabilities? caps;
  List<HelperSession> sessions = [];
  Map<String, dynamic>? resources;
  String? error;
  String status = '';
  bool busy = false;

  @override
  bool get wantKeepAlive => true;

  @override
  void dispose() {
    urlCtl.dispose();
    keyCtl.dispose();
    client?.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    final base = HelperClient.parseBase(urlCtl.text);
    if (base == null) {
      setState(() => error = 'Write the helper address like 192.168.1.5:8799 or https://my-pc:8799.');
      return;
    }
    final key = keyCtl.text.trim();
    if (key.length < 12) {
      setState(() => error = 'Paste the helper key from helper_key.txt on the laptop.');
      return;
    }
    setState(() {
      busy = true;
      error = null;
      status = 'Connecting…';
    });
    client?.dispose();
    client = HelperClient(base, key);
    try {
      final c = await client!.capabilitiesOrLegacy();
      var s = <HelperSession>[];
      if (c.supportsSessions) {
        try {
          s = await client!.sessions();
        } on HelperException {
          s = [];
        }
      }
      Map<String, dynamic>? r;
      try {
        r = await client!.resources();
      } on HelperException {
        r = null;
      }
      final audit = AuditLog();
      await audit.load();
      await audit.record(kind: AuditKind.desktop, actor: 'owner', action: 'helper_connect', params: {'host': base.host, 'protocol': c.protocol});
      if (!mounted) return;
      setState(() {
        caps = c;
        sessions = s;
        resources = r;
        busy = false;
        status = c.summary;
      });
    } on HelperException catch (e) {
      if (mounted) {
        setState(() {
          busy = false;
          caps = null;
          error = '${e.toString()}\n\nCheck three things: windows_helper.py is running on the laptop, '
              'the address is the one it printed (http://<laptop-ip>:8799), and the key is the one in helper_key.txt. '
              'The phone and the laptop must be on the same network.';
        });
      }
    }
  }

  Future<void> _refresh() async {
    final c = client;
    if (c == null) return;
    try {
      final s = await c.sessions();
      Map<String, dynamic>? r;
      try {
        r = await c.resources();
      } on HelperException {
        r = null;
      }
      if (mounted) {
        setState(() {
          sessions = s;
          resources = r;
        });
      }
    } on HelperException catch (e) {
      if (mounted) setState(() => error = e.toString());
    }
  }

  Future<void> _newSession() async {
    final c = client;
    if (c == null) return;
    final ctl = TextEditingController(text: 'vision');
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('New agent session'),
        content: TextField(controller: ctl, decoration: const InputDecoration(labelText: 'Agent name', border: OutlineInputBorder())),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Create')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await c.createSession(ctl.text.trim().isEmpty ? 'vision' : ctl.text.trim());
      await _refresh();
    } on HelperException catch (e) {
      if (mounted) setState(() => error = e.toString());
    }
  }

  Future<void> _close(HelperSession s) async {
    final c = client;
    if (c == null) return;
    try {
      await c.closeSession(s.id);
      await _refresh();
    } on HelperException catch (e) {
      if (mounted) setState(() => error = e.toString());
    }
  }

  Future<void> _queue(HelperSession s) async {
    final c = client;
    if (c == null) return;
    final ctl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('Queue an action'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('Describe it as JSON, for example {"type":"list_files"} or {"type":"read_file","path":"notes.txt"}. The owner still approves it on the laptop.'),
          const SizedBox(height: 8),
          TextField(controller: ctl, minLines: 2, maxLines: 5, decoration: const InputDecoration(border: OutlineInputBorder())),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Queue')),
        ],
      ),
    );
    if (ok != true) return;
    setState(() {
      busy = true;
      error = null;
    });
    final audit = AuditLog();
    await audit.load();
    try {
      final action = jsonDecodeMap(ctl.text);
      final id = await c.request(s.id, action);
      final result = await c.waitForResult(s.id, id, limit: const Duration(seconds: 45));
      await audit.record(
        kind: AuditKind.desktop,
        actor: s.agent,
        action: (action['type'] ?? 'action').toString(),
        params: action,
        approval: result.status == 'denied' ? 'denied' : 'approved',
        result: result.done ? 'ok' : (result.status == 'denied' ? 'refused' : 'error'),
        error: result.error,
      );
      if (!mounted) return;
      setState(() {
        busy = false;
        status = result.describe();
      });
    } on HelperException catch (e) {
      if (mounted) {
        setState(() {
          busy = false;
          error = e.toString();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final c = caps;
    return ListView(padding: const EdgeInsets.only(bottom: 24), children: [
      visionSection(context, 'Connect to the laptop',
          note: 'Run windows_helper.py on the PC, then use the address it prints and the key from helper_key.txt. The key stays on this phone and in the helper; it is never written to the audit log.',
          children: [
            TextField(controller: urlCtl, keyboardType: TextInputType.url, decoration: const InputDecoration(labelText: 'Address', hintText: '192.168.1.5:8799', border: OutlineInputBorder())),
            const SizedBox(height: 8),
            TextField(controller: keyCtl, obscureText: true, decoration: const InputDecoration(labelText: 'Helper key', border: OutlineInputBorder())),
            const SizedBox(height: 8),
            FilledButton.icon(
              onPressed: busy ? null : _connect,
              icon: busy ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.link),
              label: const Text('Connect'),
            ),
            if (status.isNotEmpty) ...[const SizedBox(height: 8), Text(status, style: Theme.of(context).textTheme.bodySmall)],
            if (caps != null && caps!.limitations.isNotEmpty)
        Container(
          margin: const EdgeInsets.only(top: 8),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.tertiaryContainer,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('The laptop is running an older helper', style: Theme.of(context).textTheme.labelLarge),
            const SizedBox(height: 4),
            Text(caps!.limitations.join(' '), style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(height: 6),
            SelectableText(
              'github.com/ghostfreak5636-lgtm/VORAX/blob/fix/windows-helper-protocol/Tools/windows_helper.py',
              style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
            ),
          ]),
        ),
      if (error != null) ...[const SizedBox(height: 8), Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error))],
          ]),
      if (c != null) ...[
        visionSection(context, 'What this helper can do', note: c.summary, trailing: IconButton(icon: const Icon(Icons.refresh), onPressed: _refresh), children: [
          Wrap(spacing: 6, runSpacing: 4, children: [
            for (final f in c.features) visionChip(context, f, icon: Icons.check),
            for (final l in c.limitations) visionChip(context, l, icon: Icons.info_outline, color: Theme.of(context).colorScheme.tertiary),
          ]),
        ]),
        if (resources != null)
          visionSection(context, 'The machine right now', note: 'Measured by the helper; anything it cannot read is left empty instead of guessed.', children: [
            visionLine(context, 'CPU cores', '${resources!['cpu_count'] ?? '?'}'),
            visionLine(context, 'Load', resources!['load_avg'] == null ? 'not reported by this platform' : '${resources!['load_avg']}'),
            visionLine(context, 'Memory', (resources!['memory'] as Map?)?['total_mb'] == null ? 'not reported' : '${(resources!['memory'] as Map)['available_mb']} MB free of ${(resources!['memory'] as Map)['total_mb']} MB'),
            visionLine(context, 'Disk', (resources!['disk'] as Map?)?['free_mb'] == null ? 'not reported' : '${(resources!['disk'] as Map)['free_mb']} MB free'),
            visionLine(context, 'Waiting actions', '${resources!['pending_requests'] ?? 0}'),
          ]),
        visionSection(context, 'Agent sessions', note: 'Each agent gets its own session and cursor id. The Windows desktop itself is shared, so mouse and keyboard actions take turns.', trailing: IconButton(icon: const Icon(Icons.add), onPressed: _newSession), children: [
          if (sessions.isEmpty) visionEmpty(context, 'No sessions open.'),
          for (final s in sessions)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text('${s.agent} · ${s.status}'),
              subtitle: Text('cursor ${s.cursorId}\ncreated ${clockTime(s.created)}'),
              isThreeLine: true,
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                IconButton(icon: const Icon(Icons.send_outlined), tooltip: 'Queue an action', onPressed: busy ? null : () => _queue(s)),
                IconButton(icon: const Icon(Icons.close), tooltip: 'Close the session', onPressed: () => _close(s)),
              ]),
            ),
        ]),
      ],
    ]);
  }
}

Map<String, dynamic> jsonDecodeMap(String text) {
  final trimmed = text.trim();
  if (!trimmed.startsWith('{')) throw HelperException('the action must be JSON in { } braces');
  final decoded = jsonDecodeAny(trimmed);
  if (decoded is! Map) throw HelperException('the action must be a JSON object');
  return Map<String, dynamic>.from(decoded);
}

Object? jsonDecodeAny(String text) => const JsonDecoder().convert(text);
