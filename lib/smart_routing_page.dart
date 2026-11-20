import 'package:flutter/material.dart';

import 'native_bridge.dart';

// Shows and controls how the "Smart" provider sends each question to the AI that is best at it.
class SmartRoutingPage extends StatefulWidget {
  const SmartRoutingPage({super.key});
  @override
  State<SmartRoutingPage> createState() => _SmartRoutingPageState();
}

class _SmartRoutingPageState extends State<SmartRoutingPage> {
  Gateway? gw;
  Map<String, dynamic>? data;
  String? error;

  static const topics = <String, List<String>>{
    'code': ['Coding', 'Programming, errors, builds, GitHub, Pydroid, Kotlin, Flutter'],
    'finance': ['Money', 'Markets, crypto, trading, budgets. FRIDAY answers these'],
    'security': ['Security', 'Hacking news, passwords, threats. ULTRON answers these'],
    'reasoning': ['Thinking', 'Maths, planning, comparing, long or hard questions'],
    'quick': ['Quick', 'Short messages and small talk. A fast model answers'],
    'chat': ['General', 'Everything else'],
    'vision': ['Pictures', 'Screenshots and photos. A model that can see answers'],
  };

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      gw ??= await Gateway.connect();
      if (gw == null) {
        setState(() => error = 'The background engine is not available.');
        return;
      }
      final d = await gw!.get('/admin/routes');
      if (mounted) setState(() {
        data = d;
        error = null;
      });
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    }
  }

  Future<void> _save(Map<String, dynamic> body) async {
    try {
      await gw!.post('/admin/routes', body);
      await _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
    }
  }

  @override
  Widget build(BuildContext context) {
    final routes = Map<String, dynamic>.from((data?['routes'] as Map?) ?? {});
    final models = ((data?['models'] as List?) ?? const []).map((e) => e.toString()).toList();
    final recent = ((data?['recent'] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    final on = data?['smart'] != false;
    return Scaffold(
      appBar: AppBar(title: const Text('Smart routing'), actions: [IconButton(icon: const Icon(Icons.refresh), onPressed: _load)]),
      body: error != null && data == null
          ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(error!)))
          : data == null
              ? const Center(child: CircularProgressIndicator())
              : ListView(padding: const EdgeInsets.only(bottom: 24), children: [
                  SwitchListTile(
                    title: const Text('Send each question to the best AI'),
                    subtitle: const Text('Use the "Smart" provider in the chat. It reads what you ask and picks FRIDAY, ULTRON, JARVIS or the strongest model for that topic.'),
                    value: on,
                    onChanged: (v) => _save({'smart': v}),
                  ),
                  const Divider(),
                  for (final e in topics.entries) ...[
                    ListTile(
                      title: Text(e.value[0]),
                      subtitle: Text(e.value[1]),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: DropdownButton<String>(
                        isExpanded: true,
                        value: (routes[e.key] is List && (routes[e.key] as List).isNotEmpty && models.contains((routes[e.key] as List).first.toString()))
                            ? (routes[e.key] as List).first.toString()
                            : '',
                        items: [
                          const DropdownMenuItem(value: '', child: Text('Automatic (best available)')),
                          for (final m in models) DropdownMenuItem(value: m, child: Text(m, overflow: TextOverflow.ellipsis)),
                        ],
                        onChanged: (v) => _save({e.key: (v == null || v.isEmpty) ? <String>[] : [v]}),
                      ),
                    ),
                  ],
                  const Divider(),
                  const Padding(padding: EdgeInsets.fromLTRB(16, 8, 16, 4), child: Text('Recent decisions', style: TextStyle(fontWeight: FontWeight.bold))),
                  if (recent.isEmpty) const Padding(padding: EdgeInsets.all(16), child: Text('Nothing yet. Ask something with the Smart provider selected.')),
                  for (final r in recent)
                    ListTile(
                      dense: true,
                      title: Text('${r['category']} → ${r['model']}'),
                      subtitle: Text('${r['reason'] ?? ''}'.isEmpty ? '${r['t'] ?? ''}' : '${r['reason']}'),
                    ),
                ]),
    );
  }
}
