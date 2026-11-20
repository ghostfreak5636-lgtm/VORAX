import 'dart:async';

import 'package:flutter/material.dart';

import '../native_bridge.dart';

// Download, test and manage the free AI models that run inside this phone (no internet needed afterwards).
// Pops with the model id when the person taps "Use in chat".
class LocalModelsPage extends StatefulWidget {
  const LocalModelsPage({super.key});
  @override
  State<LocalModelsPage> createState() => _LocalModelsPageState();
}

class _LocalModelsPageState extends State<LocalModelsPage> {
  Gateway? gw;
  Map<String, dynamic>? data;
  Map<String, dynamic>? device;
  String? error;
  Timer? timer;
  String testing = '';
  final tokenCtl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _init();
  }

  @override
  void dispose() {
    timer?.cancel();
    tokenCtl.dispose();
    super.dispose();
  }

  Future<void> _init() async {
    gw = await Gateway.connect();
    device = await NativeBridge.deviceInfo();
    if (gw == null) {
      if (mounted) setState(() => error = 'The background engine is not available. Update the app and open it again.');
      return;
    }
    await _refresh();
    timer = Timer.periodic(const Duration(seconds: 2), (_) => _refresh());
  }

  Future<void> _refresh() async {
    try {
      final d = await gw!.get('/admin/local');
      if (mounted) setState(() {
        data = d;
        error = null;
      });
    } catch (e) {
      if (mounted) setState(() => error = 'Cannot reach the on-device engine yet. Wait a few seconds and pull to refresh.\n$e');
    }
  }

  void _snack(String s) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s)));
  }

  String _size(num b) {
    if (b >= 1e9) return '${(b / 1e9).toStringAsFixed(2)} GB';
    return '${(b / 1e6).toStringAsFixed(0)} MB';
  }

  Future<void> _act(Future<void> Function() f) async {
    try {
      await f();
      await _refresh();
    } catch (e) {
      _snack(e.toString());
    }
  }

  Future<void> _download(Map m) async {
    final need = (m['bytes'] as num) - ((m['partial'] ?? 0) as num);
    final free = (data?['freeBytes'] ?? 0) as num;
    if (free > 0 && free < need + 300 * 1000 * 1000) {
      _snack('Not enough free storage. This needs ${_size(need)} and the phone has ${_size(free)} free.');
      return;
    }
    final ramGb = (m['ramGb'] ?? 0) as num;
    final totalMb = (device?['totalMb'] ?? 0) as num;
    if (ramGb > 0 && totalMb > 0 && totalMb / 1024 < ramGb - 1) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('This may be too big'),
          content: Text('${m['title']} works best with about $ramGb GB of RAM. This phone has about ${(totalMb / 1024).toStringAsFixed(1)} GB. It may be slow or close the app.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Download anyway')),
          ],
        ),
      );
      if (ok != true) return;
    }
    await _act(() async {
      await gw!.post('/admin/local/download', {'id': m['id']});
    });
  }

  Future<void> _test(Map m) async {
    setState(() => testing = m['id'].toString());
    try {
      final r = await gw!.post('/admin/local/test', {'id': m['id']}, seconds: 300);
      if (!mounted) return;
      await showDialog(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('It works'),
          content: Text('${r['reply']}\n\n${((r['ms'] ?? 0) / 1000).toStringAsFixed(1)} s on ${r['backend']}'),
          actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('OK'))],
        ),
      );
    } catch (e) {
      _snack(e.toString());
    }
    if (mounted) setState(() => testing = '');
    _refresh();
  }

  Future<void> _delete(Map m) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Delete this model?'),
        content: Text('${m['title']} will be removed from the phone. You can download it again later.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Delete')),
        ],
      ),
    );
    if (ok != true) return;
    await _act(() async {
      await gw!.delete('/admin/local/models/${Uri.encodeComponent(m['id'].toString())}');
    });
  }

  Widget _card(Map m) {
    final installed = m['installed'] == true;
    final state = (m['state'] ?? '').toString();
    final running = state == 'running';
    final done = (m['done'] ?? 0) as num;
    final total = (m['total'] ?? m['bytes'] ?? 1) as num;
    final partial = (m['partial'] ?? 0) as num;
    final err = (m['error'] ?? '').toString();
    final ram = (m['ramGb'] ?? 0) as num;
    final busy = testing == m['id'].toString();
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 6, 12, 6),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text(m['title'].toString(), style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16))),
            if (m['loaded'] == true) const Chip(label: Text('in memory'), visualDensity: VisualDensity.compact),
            if (installed && m['loaded'] != true) const Icon(Icons.check_circle, color: Colors.green, size: 20),
          ]),
          const SizedBox(height: 2),
          Text(m['note'].toString(), style: const TextStyle(fontSize: 13)),
          const SizedBox(height: 4),
          Text('${_size(m['bytes'] as num)}${ram > 0 ? ' · needs about $ram GB RAM' : ''}${m['gated'] == true ? ' · needs a Hugging Face token' : ''}',
              style: const TextStyle(fontSize: 12, color: Colors.grey)),
          if (running) ...[
            const SizedBox(height: 8),
            LinearProgressIndicator(value: total > 0 ? (done / total).clamp(0, 1).toDouble() : null),
            const SizedBox(height: 4),
            Text('${_size(done)} of ${_size(total)}', style: const TextStyle(fontSize: 12)),
          ] else if (!installed && partial > 0) ...[
            const SizedBox(height: 4),
            Text('Paused at ${_size(partial)}. Download will continue from there.', style: const TextStyle(fontSize: 12)),
          ],
          if (err.isNotEmpty && !installed)
            Padding(padding: const EdgeInsets.only(top: 4), child: Text(err, style: const TextStyle(color: Colors.redAccent, fontSize: 12))),
          const SizedBox(height: 6),
          Wrap(spacing: 8, runSpacing: 4, children: [
            if (running)
              OutlinedButton(onPressed: () => _act(() async => gw!.post('/admin/local/cancel', {'id': m['id']})), child: const Text('Pause'))
            else if (!installed)
              FilledButton(onPressed: () => _download(m), child: Text(partial > 0 ? 'Resume' : 'Download')),
            if (installed) ...[
              FilledButton(onPressed: () => Navigator.pop(context, m['id'].toString()), child: const Text('Use in chat')),
              OutlinedButton(onPressed: busy ? null : () => _test(m), child: Text(busy ? 'Loading…' : 'Test')),
              TextButton(onPressed: () => _delete(m), child: const Text('Delete')),
            ],
          ]),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final models = ((data?['models'] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    final engine = (data?['engine'] as Map?) ?? const {};
    final settings = (data?['settings'] as Map?) ?? const {};
    final free = (data?['freeBytes'] ?? 0) as num;
    return Scaffold(
      appBar: AppBar(title: const Text('On-device models'), actions: [
        IconButton(icon: const Icon(Icons.refresh), onPressed: _refresh),
      ]),
      body: error != null && data == null
          ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(error!)))
          : data == null
              ? const Center(child: CircularProgressIndicator())
              : RefreshIndicator(
                  onRefresh: _refresh,
                  child: ListView(children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                      child: Text(
                        'These models run fully on this phone, with no internet and no account once downloaded. '
                        'Start with a small one. Free storage: ${_size(free)}'
                        '${device?['totalMb'] != null ? ' · RAM: ${((device!['totalMb'] as num) / 1024).toStringAsFixed(1)} GB' : ''}.',
                        style: const TextStyle(fontSize: 13),
                      ),
                    ),
                    if (engine['available'] == false)
                      const Padding(
                        padding: EdgeInsets.all(16),
                        child: Text('This build was made without the on-device engine, so models can be downloaded but not run. Rebuild the app to enable it.',
                            style: TextStyle(color: Colors.orange)),
                      ),
                    for (final m in models) _card(m),
                    const Divider(height: 24),
                    SwitchListTile(
                      title: const Text('Use the GPU'),
                      subtitle: const Text('Can be faster on some phones. If it fails, the CPU is used instead.'),
                      value: settings['gpu'] == true,
                      onChanged: (v) => _act(() async => gw!.post('/admin/local/settings', {'gpu': v})),
                    ),
                    ListTile(
                      title: const Text('Hugging Face token (only for gated models)'),
                      subtitle: Text(settings['hfTokenSet'] == true ? 'A token is saved.' : 'None saved.'),
                      trailing: const Icon(Icons.edit),
                      onTap: () async {
                        tokenCtl.clear();
                        final ok = await showDialog<bool>(
                          context: context,
                          builder: (c) => AlertDialog(
                            title: const Text('Hugging Face token'),
                            content: TextField(controller: tokenCtl, obscureText: true, decoration: const InputDecoration(hintText: 'hf_… (leave empty to remove)')),
                            actions: [
                              TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
                              TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Save')),
                            ],
                          ),
                        );
                        if (ok == true) _act(() async => gw!.post('/admin/local/settings', {'hfToken': tokenCtl.text.trim()}));
                      },
                    ),
                    if (engine['loaded'] == true)
                      ListTile(
                        title: const Text('Free the memory now'),
                        subtitle: const Text('Unloads the model. It also unloads by itself when idle.'),
                        trailing: const Icon(Icons.memory),
                        onTap: () => _act(() async => gw!.post('/admin/local/unload', {})),
                      ),
                    const SizedBox(height: 24),
                  ]),
                ),
    );
  }
}
