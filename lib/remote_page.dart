import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'helper_client.dart';
import 'helper_sessions.dart';
import 'helper_store.dart';

// LAPTOP REMOTE: the laptop screen in the phone, and the phone in the laptop.
// Every action still goes through the helper's owner-approval gate; this page only makes the gate
// cheap to use. Nothing here claims an action ran until the helper reports a result.
class RemotePage extends StatefulWidget {
  const RemotePage({super.key});
  @override
  State<RemotePage> createState() => _RemotePageState();
}

class _RemotePageState extends State<RemotePage> {
  HelperClient? client;
  String session = '';
  String status = 'Not connected.';
  bool busy = false;
  bool allowAll = false;
  Uint8List? shot;
  double screenW = 0, screenH = 0;
  final typed = TextEditingController();
  final opened = TextEditingController();
  final scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _connect();
  }

  @override
  void dispose() {
    // Give the seat back: the laptop only has eight and leaves the remote screen more than once.
    final c = client;
    final id = session;
    if (c != null && id.isNotEmpty) unawaited(HelperSessions.release(c, id));
    typed.dispose();
    opened.dispose();
    scroll.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    final link = await HelperStore.load();
    if (link == null) {
      if (mounted) setState(() => status = 'No laptop is connected. Add it on the Helper tab first.');
      return;
    }
    final c = HelperClient(Uri.parse(link.address), link.key);
    try {
      final s = await HelperSessions.acquire(c, 'vision-remote');
      if (!mounted) return;
      setState(() {
        client = c;
        session = s.id;
        status = 'Connected. Tap the screen picture to click there.';
      });
      await shotNow();
    } on HelperException catch (e) {
      if (mounted) setState(() => status = 'Could not reach the laptop: ${e.message}');
    }
  }

  // One approval covers the whole remote session, otherwise the phone would ask before every click.
  Future<bool> _may(String what) async {
    if (allowAll) return true;
    if (!mounted) return false;
    var rest = false;
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, setLocal) => AlertDialog(
          title: const Text('Use the laptop?'),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(what),
            const SizedBox(height: 8),
            Row(children: [
              Checkbox(value: rest, onChanged: (v) => setLocal(() => rest = v ?? false)),
              const Expanded(child: Text('Allow the rest of this session')),
            ]),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('No')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Allow')),
          ],
        ),
      ),
    );
    if (yes == true && rest) allowAll = true;
    return yes == true;
  }

  Future<Map<String, dynamic>> _run(Map<String, dynamic> action, String what) async {
    final c = client;
    if (c == null || session.isEmpty) {
      setState(() => status = 'Not connected.');
      return const {};
    }
    if (busy) return const {};
    if (!await _may(what)) {
      if (mounted) setState(() => status = 'You said no: $what');
      return const {};
    }
    setState(() {
      busy = true;
      status = 'sent: $what';
    });
    try {
      final id = await c.request(session, action);
      await c.approve(session, id);
      final r = await c.waitForResult(session, id, limit: const Duration(seconds: 40));
      if (!mounted) return const {};
      final res = r.result ?? const {};
      final err = (res['error'] ?? '').toString();
      setState(() {
        status = r.status == 'done' && err.isEmpty ? 'done: $what' : 'failed: ${err.isEmpty ? r.status : err}';
        busy = false;
      });
      return res;
    } on HelperException catch (e) {
      if (mounted) {
        setState(() {
          busy = false;
          status = 'failed: ${e.message}';
        });
      }
      return const {};
    }
  }

  Future<void> shotNow() async {
    final res = await _run({'type': 'screenshot'}, 'take a screenshot of the laptop');
    final b64 = (res['image_png_b64'] ?? '').toString();
    if (b64.isEmpty || !mounted) return;
    setState(() {
      shot = base64Decode(b64);
      screenW = (res['screen_width'] as num?)?.toDouble() ?? 0;
      screenH = (res['screen_height'] as num?)?.toDouble() ?? 0;
    });
  }

  // The picture is smaller than the screen, so a tap is scaled back to real screen pixels.
  Future<void> _tapAt(Offset local, Size shown) async {
    if (screenW <= 0 || screenH <= 0 || shown.width <= 0 || shown.height <= 0) return;
    final x = (local.dx / shown.width * screenW).round();
    final y = (local.dy / shown.height * screenH).round();
    await _run({'type': 'click', 'x': x, 'y': y}, 'click at $x,$y');
    await shotNow();
  }

  Future<void> _typeText() async {
    final t = typed.text;
    if (t.trim().isEmpty) return;
    await _run({'type': 'type', 'text': t}, 'type "${t.length > 30 ? '${t.substring(0, 30)}…' : t}"');
    typed.clear();
    await shotNow();
  }

  Future<void> _key(String name, {List<String>? combo}) async {
    await _run({'type': 'key', 'keys': combo ?? [name]}, 'press ${(combo ?? [name]).join('+')}');
    await shotNow();
  }

  Future<void> _open() async {
    final t = opened.text.trim();
    if (t.isEmpty) return;
    await _run({'type': 'open_file', 'path': t}, 'open ${t}');
    opened.clear();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Laptop remote'),
        actions: [
          IconButton(
            tooltip: 'Refresh the screen',
            onPressed: busy ? null : shotNow,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: ListView(
        controller: scroll,
        padding: const EdgeInsets.all(12),
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(color: scheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(8)),
            child: Row(children: [
              if (busy) const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
              if (busy) const SizedBox(width: 8),
              Expanded(child: Text(status, style: const TextStyle(fontSize: 12))),
            ]),
          ),
          const SizedBox(height: 10),
          if (shot == null)
            AspectRatio(
              aspectRatio: 16 / 9,
              child: Container(
                decoration: BoxDecoration(color: scheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(10)),
                alignment: Alignment.center,
                child: const Text('No screen picture yet. Tap refresh.'),
              ),
            )
          else
            LayoutBuilder(builder: (c, box) {
              final ratio = screenW > 0 && screenH > 0 ? screenW / screenH : 16 / 9;
              final shown = Size(box.maxWidth, box.maxWidth / ratio);
              return GestureDetector(
                onTapDown: (d) => _tapAt(d.localPosition, shown),
                child: Container(
                  decoration: BoxDecoration(border: Border.all(color: scheme.outlineVariant), borderRadius: BorderRadius.circular(6)),
                  child: Image.memory(shot!, width: shown.width, height: shown.height, fit: BoxFit.fill, gaplessPlayback: true),
                ),
              );
            }),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(
              child: TextField(
                controller: typed,
                decoration: const InputDecoration(labelText: 'Type on the laptop', isDense: true, border: OutlineInputBorder()),
                onSubmitted: (_) => _typeText(),
              ),
            ),
            const SizedBox(width: 6),
            FilledButton(onPressed: busy ? null : _typeText, child: const Text('Type')),
          ]),
          const SizedBox(height: 8),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final k in const ['enter', 'tab', 'escape', 'backspace', 'up', 'down', 'left', 'right'])
              ActionChip(label: Text(k), onPressed: busy ? null : () => _key(k)),
            ActionChip(label: const Text('ctrl+s'), onPressed: busy ? null : () => _key('', combo: const ['ctrl', 's'])),
            ActionChip(label: const Text('alt+tab'), onPressed: busy ? null : () => _key('', combo: const ['alt', 'tab'])),
          ]),
          const SizedBox(height: 8),
          // The helper only opens the programs on its list and only runs the commands on its list, so a
          // free text box here would just be a machine for producing 400s. Show the real list instead.
          Align(alignment: Alignment.centerLeft, child: Text('Open on the laptop', style: Theme.of(context).textTheme.labelSmall)),
          const SizedBox(height: 4),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final app in const ['notepad', 'calculator', 'paint', 'explorer', 'task manager', 'chrome', 'edge', 'obs'])
              ActionChip(
                label: Text(app),
                onPressed: busy ? null : () => _run({'type': 'open', 'target': app}, 'open $app'),
              ),
          ]),
          const SizedBox(height: 10),
          Align(alignment: Alignment.centerLeft, child: Text('Run on the laptop', style: Theme.of(context).textTheme.labelSmall)),
          const SizedBox(height: 4),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final cmd in const ['hostname', 'whoami', 'ipconfig', 'tasklist', 'systeminfo'])
              ActionChip(
                label: Text(cmd),
                onPressed: busy ? null : () => _run({'type': 'run', 'command': cmd}, 'run $cmd'),
              ),
          ]),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(
              child: TextField(
                controller: opened,
                decoration: const InputDecoration(
                    labelText: 'Write or open a file in VisionWork', isDense: true, border: OutlineInputBorder()),
                onSubmitted: (_) => _open(),
              ),
            ),
            const SizedBox(width: 6),
            FilledButton(onPressed: busy ? null : _open, child: const Text('Open file')),
          ]),
          const SizedBox(height: 12),
          Text(
            'Every action waits for your tap unless you ticked "allow the rest of this session". '
            'An older helper may not know some of these actions; the status line above says so instead of pretending.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}
