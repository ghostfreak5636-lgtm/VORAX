import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

// The rules for what the AI may do on the phone and on the laptop.
// Each action is Always allow, Ask me, or Never. "Trust" is a timed switch that lets "Ask me" actions run
// without a tap, but it never covers the private ones and it never covers anything on the fixed list
// (deleting, paying, sending, posting, passwords). Those always ask.
class Policy {
  Policy._();
  static final Policy I = Policy._();

  static const String allow = 'allow', ask = 'ask', never = 'never';

  // action -> (what it does, default setting)
  static const Map<String, List<String>> phoneActions = {
    'get_battery': ['Read the battery level', 'allow'],
    'get_device_info': ['Read the phone model', 'allow'],
    'wifi_state': ['Check Wi-Fi and mobile data', 'allow'],
    'volume_get': ['Read the volume', 'allow'],
    'volume_set': ['Change the volume', 'allow'],
    'flashlight_on': ['Flashlight on', 'allow'],
    'flashlight_off': ['Flashlight off', 'allow'],
    'launch_app': ['Open an app', 'allow'],
    'open_url': ['Open a web link', 'allow'],
    'ui_dump': ['Read what is on the screen', 'ask'],
    'ui_click': ['Tap a button by its words', 'ask'],
    'ui_tap': ['Tap a spot on the screen', 'ask'],
    'ui_swipe': ['Swipe or scroll', 'ask'],
    'ui_type': ['Type into a text box', 'ask'],
    'ui_back': ['Press back', 'ask'],
    'ui_home': ['Press home', 'ask'],
    'file_list': ['List files in a folder', 'ask'],
    'file_read': ['Read a text file', 'ask'],
    'clipboard_get': ['Read the clipboard', 'ask'],
    'clipboard_set': ['Copy text to the clipboard', 'ask'],
    'notifications': ['Read recent notifications', 'ask'],
  };

  static const Map<String, List<String>> computerActions = {
    'screenshot': ['Take a picture of the laptop screen', 'ask'],
    'click': ['Click with the mouse', 'ask'],
    'open': ['Open an allowed app or a web link', 'ask'],
    'type': ['Type on the keyboard', 'ask'],
    'key': ['Press keys like Ctrl+S', 'ask'],
    'run': ['Run an allowed command', 'ask'],
    'write_files': ['Save files into the VisionWork folder on the laptop', 'ask'],
    'write_file': ['Save one file into the VisionWork folder', 'ask'],
    'read_file': ['Read a file from the VisionWork folder', 'allow'],
    'list_files': ['List the VisionWork folder', 'allow'],
    'open_file': ['Open a file from VisionWork (like a Roblox place)', 'ask'],
    'install_rojo': ['Download Rojo, the Roblox tool, from its GitHub page', 'ask'],
    'rojo_build': ['Build a Roblox place file with Rojo', 'ask'],
  };

  // Trust time never covers these. They only run without asking if you set them to Always allow yourself.
  static const Set<String> private = {
    'phone:file_list',
    'phone:file_read',
    'phone:clipboard_get',
    'phone:clipboard_set',
    'phone:notifications',
    'computer:type',
    'computer:key',
    'computer:run',
    'computer:install_rojo',
  };

  Map<String, String> _phone = {};
  Map<String, String> _computer = {};
  int trustUntil = 0;
  List<Map<String, dynamic>> entries = [];
  bool _loaded = false;

  bool get trusting => DateTime.now().millisecondsSinceEpoch < trustUntil;

  Future<void> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      final j = jsonDecode(p.getString('policy_v1') ?? '{}');
      _phone = Map<String, String>.from((j['phone'] ?? {}) as Map);
      _computer = Map<String, String>.from((j['computer'] ?? {}) as Map);
      final l = jsonDecode(p.getString('policy_log') ?? '[]');
      entries = [for (final e in (l as List)) Map<String, dynamic>.from(e as Map)];
    } catch (_) {}
    _loaded = true;
  }

  Future<void> _save() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString('policy_v1', jsonEncode({'phone': _phone, 'computer': _computer}));
    } catch (_) {}
  }

  String setting(String kind, String action) {
    final mine = (kind == 'phone' ? _phone : _computer)[action];
    if (mine == allow || mine == ask || mine == never) return mine!;
    final d = (kind == 'phone' ? phoneActions : computerActions)[action];
    return d == null ? ask : d[1];
  }

  Future<void> set(String kind, String action, String value) async {
    (kind == 'phone' ? _phone : _computer)[action] = value;
    await _save();
  }

  Future<void> resetAll() async {
    _phone = {};
    _computer = {};
    trustUntil = 0;
    await _save();
  }

  void trust(int minutes) {
    trustUntil = minutes <= 0 ? 0 : DateTime.now().add(Duration(minutes: minutes)).millisecondsSinceEpoch;
  }

  // The fixed list for the laptop: deleting keys always ask.
  static bool floorComputer(Map<String, dynamic> act) {
    if ((act['type'] ?? '') != 'key') return false;
    final k = act['keys'];
    if (k is! List) return false;
    for (final e in k) {
      final s = e.toString().toLowerCase();
      if (s == 'delete' || s == 'del') return true;
    }
    return false;
  }

  // 'allow', 'ask' or 'never'. floor = the action touches something on the fixed list.
  String decide(String kind, String action, {bool floor = false, bool auto = false}) {
    final base = setting(kind, action);
    if (base == never) return never;
    if (floor) return ask;
    if (base == allow) return allow;
    final sensitive = private.contains('$kind:$action');
    if (!sensitive && (trusting || (auto && kind == 'phone'))) return allow;
    return ask;
  }

  void log(String kind, String action, String what, String verdict) {
    var w = what.replaceAll('\n', ' ');
    if (w.length > 140) w = w.substring(0, 140);
    entries.insert(0, {'t': DateTime.now().millisecondsSinceEpoch, 'k': kind, 'a': action, 's': w, 'v': verdict});
    if (entries.length > 100) entries = entries.sublist(0, 100);
    () async {
      try {
        final p = await SharedPreferences.getInstance();
        await p.setString('policy_log', jsonEncode(entries));
      } catch (_) {}
    }();
  }

  Future<void> clearLog() async {
    entries = [];
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString('policy_log', '[]');
    } catch (_) {}
  }

  bool get loaded => _loaded;
}

class PolicyPage extends StatefulWidget {
  const PolicyPage({super.key});

  @override
  State<PolicyPage> createState() => _PolicyPageState();
}

class _PolicyPageState extends State<PolicyPage> {
  @override
  void initState() {
    super.initState();
    Policy.I.load().then((_) {
      if (mounted) setState(() {});
    });
  }

  String _time(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    String two(int n) => n < 10 ? '0$n' : '$n';
    return '${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
  }

  Widget _row(String kind, String action, List<String> info) {
    final cur = Policy.I.setting(kind, action);
    final priv = Policy.private.contains('$kind:$action');
    return ListTile(
      dense: true,
      title: Text(action),
      subtitle: Text(info[0] + (priv ? '  (private: trust time does not cover it)' : '')),
      trailing: DropdownButton<String>(
        value: cur,
        underline: const SizedBox(),
        items: const [
          DropdownMenuItem(value: 'allow', child: Text('Always allow')),
          DropdownMenuItem(value: 'ask', child: Text('Ask me')),
          DropdownMenuItem(value: 'never', child: Text('Never')),
        ],
        onChanged: (v) async {
          if (v == null) return;
          await Policy.I.set(kind, action, v);
          if (mounted) setState(() {});
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = Policy.I;
    final left = p.trusting ? ((p.trustUntil - DateTime.now().millisecondsSinceEpoch) / 60000).ceil() : 0;
    return Scaffold(
      appBar: AppBar(title: const Text('Rules and activity log')),
      body: ListView(
        children: [
          Card(
            margin: const EdgeInsets.all(12),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('Always asks, whatever the rules say', style: TextStyle(fontWeight: FontWeight.bold)),
                const SizedBox(height: 4),
                const Text('Deleting anything, paying or buying, sending messages or posts, confirming, passwords, and anything you cannot undo. Only "Never" can change these, and it makes them stricter.'),
              ]),
            ),
          ),
          Card(
            margin: const EdgeInsets.symmetric(horizontal: 12),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(p.trusting ? 'Trusting the AI for $left more minutes' : 'Trust is off', style: const TextStyle(fontWeight: FontWeight.bold)),
                const SizedBox(height: 4),
                const Text('While trust is on, "Ask me" actions run without a tap. Private ones and the fixed list above still ask.'),
                const SizedBox(height: 8),
                Wrap(spacing: 8, children: [
                  FilledButton.tonal(onPressed: () => setState(() => p.trust(15)), child: const Text('15 min')),
                  FilledButton.tonal(onPressed: () => setState(() => p.trust(60)), child: const Text('1 hour')),
                  OutlinedButton(onPressed: () => setState(() => p.trust(0)), child: const Text('Stop')),
                ]),
              ]),
            ),
          ),
          const Padding(padding: EdgeInsets.fromLTRB(16, 16, 16, 0), child: Text('Phone', style: TextStyle(fontWeight: FontWeight.bold))),
          for (final e in Policy.phoneActions.entries) _row('phone', e.key, e.value),
          const Padding(padding: EdgeInsets.fromLTRB(16, 16, 16, 0), child: Text('Laptop', style: TextStyle(fontWeight: FontWeight.bold))),
          for (final e in Policy.computerActions.entries) _row('computer', e.key, e.value),
          Padding(
            padding: const EdgeInsets.all(12),
            child: OutlinedButton(
              onPressed: () async {
                await Policy.I.resetAll();
                if (mounted) setState(() {});
              },
              child: const Text('Back to the safe defaults'),
            ),
          ),
          ExpansionTile(
            title: Text('Activity log (${p.entries.length})'),
            children: [
              for (final e in p.entries.take(60))
                ListTile(
                  dense: true,
                  title: Text('${e['k']} · ${e['a']} · ${e['v']}'),
                  subtitle: Text('${_time((e['t'] ?? 0) as int)}  ${e['s']}'),
                ),
              TextButton(
                onPressed: () async {
                  await Policy.I.clearLog();
                  if (mounted) setState(() {});
                },
                child: const Text('Clear the log'),
              ),
            ],
          ),
          const SizedBox(height: 40),
        ],
      ),
    );
  }
}
