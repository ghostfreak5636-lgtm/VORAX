import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'audit.dart';
import 'helper_client.dart';
import 'helper_sessions.dart';
import 'diagnostics.dart';
import 'network_diagnosis.dart';
import 'helper_store.dart';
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
  HelperLink? saved;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _loadSaved();
  }

  Future<void> _loadSaved() async {
    final link = await HelperStore.load();
    if (!mounted) return;
    setState(() {
      saved = link;
      if (link != null) {
        urlCtl.text = link.address;
        keyCtl.text = link.key;
      }
    });
    if (link != null && link.complete) await _connect(remember: false);
  }

  Future<void> _forget() async {
    await HelperStore.clear();
    if (!mounted) return;
    setState(() {
      saved = null;
      caps = null;
      sessions = [];
      resources = null;
      status = '';
      error = null;
      keyCtl.clear();
    });
  }

  @override
  void dispose() {
    urlCtl.dispose();
    keyCtl.dispose();
    client?.dispose();
    super.dispose();
  }

  // A first try gives up after 10s. A phone on a weak Wi-Fi link needs longer, and "try again
  // slowly" is a different question from "try again".
  Duration attemptTimeout = const Duration(seconds: 10);

  // The report the owner can copy in one tap, because a photo of a dialog is all he could send.
  List<CheckResult> checks = const [];
  bool checking = false;

  Future<void> _runDiagnostics() async {
    final c = client;
    if (c == null) {
      setState(() => error = 'Connect to the laptop first, then run the diagnostics.');
      return;
    }
    setState(() {
      checking = true;
      checks = const [];
    });
    final out = await Diagnostics.helperChecks(c);
    if (!mounted) return;
    setState(() {
      checking = false;
      checks = out;
    });
  }

  Future<void> _copyReport() async {
    final text = Diagnostics.report(checks, helper: urlCtl.text.trim());
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    setState(() => status = 'Diagnostics copied. Paste them into the chat.');
  }

  Future<void> _connectPatiently() async {
    attemptTimeout = const Duration(seconds: 30);
    setState(() => status = 'Connecting again, allowing 30s…');
    try {
      await _connect();
    } finally {
      attemptTimeout = const Duration(seconds: 10);
    }
  }

  Future<void> _connect({bool remember = true}) async {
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
    client = HelperClient(base, key, timeout: attemptTimeout);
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
      final corrected = client!.address;
      if (client!.downgraded) urlCtl.text = corrected.toString();
      final link = HelperLink(
        address: corrected.toString(),
        key: key,
        lastOk: DateTime.now().millisecondsSinceEpoch,
        platform: c.platform,
        protocol: c.protocol,
      );
      if (remember) await HelperStore.save(link);
      if (!mounted) return;
      setState(() {
        caps = c;
        sessions = s;
        resources = r;
        busy = false;
        saved = link;
        status = c.legacy
            ? 'Connected to ${link.label} with an older helper'
            : client!.downgraded
                ? 'Connected to ${link.label} over plain http: the helper has no certificate, so https was not possible. The address is corrected above and saved.'
                : 'Connected to ${link.label}';
      });
    } on HelperException catch (e) {
      final why = await NetworkDiagnosis.explain(host: base.host);
      if (mounted) {
        setState(() {
          busy = false;
          caps = null;
          status = '';
          error = '${e.toString()}\n\n${_nextStep(e)}\n\nWhat this phone can see: ${why.cause}.\n${why.action}';
        });
      }
    }
  }

  // One sentence that names the thing to change, chosen from what the helper said.
  String _nextStep(HelperException e) {
    final m = e.message.toLowerCase();
    if (m.contains('plain http')) {
      return 'The helper has no certificate. Use http://<laptop-ip>:8799, not https.';
    }
    if (m.contains('answered http 404')) {
      return 'Something answered on that port but not the helper route. Check the port windows_helper.py printed.';
    }
    if (m.contains('wrong or missing key')) {
      return 'The key does not match. Copy it again from helper_key.txt on the laptop.';
    }
    if (m.contains('did not answer')) {
      return 'The address is right but nothing replied in time. Check that windows_helper.py is still running and that the phone and laptop are on the same network.';
    }
    if (m.contains('could not reach')) {
      return 'Nothing answered at that address. Check the laptop IP (ipconfig), port 8799, and the Windows firewall for python.';
    }
    return 'Check that windows_helper.py is running, the address is the one it printed, and the key is from helper_key.txt.';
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

  // The laptop allows eight sessions and keeps them. The owner should be able to take them back
  // without reinstalling anything, so this button exists and says how many it closed.
  Future<void> _closeAll() async {
    final c = client;
    if (c == null) return;
    try {
      final freed = await HelperSessions.tidy(c);
      await _refresh();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(freed == 0 ? 'Nothing to close: every session is in use.' : 'Closed $freed session(s).'),
        ));
      }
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
            Wrap(spacing: 8, runSpacing: 8, children: [
              FilledButton.icon(
                onPressed: busy ? null : _connect,
                icon: busy ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.link),
                label: const Text('Connect'),
              ),
              if (error != null)
                OutlinedButton.icon(
                  onPressed: busy ? null : _connectPatiently,
                  icon: const Icon(Icons.hourglass_bottom),
                  label: const Text('Try again, 30s'),
                ),
              if (saved != null)
                OutlinedButton.icon(
                  onPressed: busy ? null : _forget,
                  icon: const Icon(Icons.link_off),
                  label: const Text('Forget this laptop'),
                ),
            ]),
            if (saved != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  'Remembered on this phone: ${saved!.label}${saved!.lastOk == 0 ? '' : ' · last connected ${clockTime(saved!.lastOk)}'}. '
                  'The key is kept here, never in the audit log.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            if (status.isNotEmpty) ...[const SizedBox(height: 8), Text(status, style: Theme.of(context).textTheme.bodySmall)],
            const SizedBox(height: 10),
            Wrap(spacing: 8, runSpacing: 8, children: [
              OutlinedButton.icon(
                onPressed: checking || client == null ? null : _runDiagnostics,
                icon: checking
                    ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.medical_information_outlined, size: 18),
                label: const Text('Run diagnostics'),
              ),
              if (checks.isNotEmpty)
                TextButton.icon(
                  onPressed: _copyReport,
                  icon: const Icon(Icons.copy_all, size: 18),
                  label: const Text('Copy report'),
                ),
            ]),
            if (checks.isNotEmpty) ...[
              const SizedBox(height: 6),
              for (final c in checks)
                Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Icon(
                        switch (c.kind) {
                          CheckKind.pass => Icons.check_circle,
                          CheckKind.fail => Icons.error_outline,
                          CheckKind.note => Icons.info_outline,
                        },
                        size: 15,
                        color: switch (c.kind) {
                          CheckKind.pass => Theme.of(context).colorScheme.primary,
                          CheckKind.fail => Theme.of(context).colorScheme.error,
                          CheckKind.note => Theme.of(context).colorScheme.onSurfaceVariant,
                        }),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text('${c.name}${c.detail.isEmpty ? '' : ' — ${c.detail}'}',
                          style: Theme.of(context).textTheme.bodySmall),
                    ),
                  ]),
                ),
            ],
            if (caps != null && !caps!.legacy && !caps!.has('reveal_written_files'))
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
                  Text(
                    'It can still write files, and Vision now proves each write by reading the file back. '
                    'What it cannot do: open the VisionWork folder on the laptop, and report its own size and hash. '
                    'Replace windows_helper.py on the laptop and press Connect again to get both.',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 6),
                  const SelectableText(
                    'github.com/ghostfreak5636-lgtm/VORAX/blob/fix/windows-helper-protocol/Tools/windows_helper.py',
                    style: TextStyle(fontFamily: 'monospace', fontSize: 11),
                  ),
                ]),
              ),
            if (caps != null && caps!.legacy)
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
            Text(
              'This helper has no /capabilities route, so the app cannot ask what it can do. '
              'Replace windows_helper.py on the laptop with the current file, then press Connect again.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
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
        visionSection(context, 'Agent sessions', note: 'Each agent gets its own session and cursor id. The Windows desktop itself is shared, so mouse and keyboard actions take turns.', trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          IconButton(tooltip: 'Close every session nothing is using', icon: const Icon(Icons.layers_clear), onPressed: _closeAll),
          IconButton(tooltip: 'New agent session', icon: const Icon(Icons.add), onPressed: _newSession),
        ]), children: [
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
