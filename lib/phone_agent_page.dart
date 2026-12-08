import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'memory_store.dart';
import 'native_bridge.dart';

// PHONE HELPER: say what you want done. Vision turns it into actions and shows each one as a card.
// Nothing happens until you tap Do it, and Android then shows its own screen for the final tap
// (the alarm, the text, the email, the call, the calendar event). It never acts in secret.

class PhoneAction {
  final String type;
  final Map<String, dynamic> args;
  String state = 'waiting'; // waiting, done, skipped, error
  String note = '';
  PhoneAction(this.type, this.args);
}

class PhoneAgentPage extends StatefulWidget {
  const PhoneAgentPage({super.key});
  @override
  State<PhoneAgentPage> createState() => _PhoneAgentPageState();
}

class _PhoneAgentPageState extends State<PhoneAgentPage> {
  final tc = TextEditingController();
  final List<PhoneAction> actions = [];
  String say = '';
  bool busy = false;
  String brain = 'auto';
  List<String> choices = ['auto'];

  @override
  void initState() {
    super.initState();
    _models();
  }

  Future<void> _models() async {
    final c = <String>['auto'];
    try {
      final p = await SharedPreferences.getInstance();
      brain = p.getString('workshop_brain') ?? 'auto';
      final g = await NativeBridge.invoke('geminiKey');
      if (g is String && g.contains('|') && !g.startsWith('error')) {
        final m = g.substring(g.indexOf('|') + 1);
        if (m.isNotEmpty) c.add(m);
      }
    } catch (_) {}
    if (!c.contains(brain)) c.add(brain);
    if (mounted) setState(() => choices = c);
  }

  String _now() {
    final n = DateTime.now();
    const d = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
    String t(int x) => x.toString().padLeft(2, '0');
    return '${d[n.weekday - 1]} ${n.year}-${t(n.month)}-${t(n.day)} ${t(n.hour)}:${t(n.minute)}';
  }

  Future<void> _plan() async {
    final req = tc.text.trim();
    if (req.isEmpty || busy) return;
    setState(() {
      busy = true;
      actions.clear();
      say = '';
    });
    try {
      final g = await Gateway.connect();
      if (g == null) throw 'The built-in gateway is not running.';
      final mem = await MemoryStore.block(maxChars: 500);
      final sys = 'You turn a request into phone actions. Reply with ONLY JSON: {"say":"one short friendly sentence","actions":[...]}. Current local time: ${_now()}. '
          'Allowed actions (use exactly these fields):\n'
          '{"type":"alarm","hour":0-23,"minute":0-59,"label":""}\n'
          '{"type":"timer","seconds":N,"label":""}\n'
          '{"type":"call","number":"+27..."}  (opens the dialer, the person presses call)\n'
          '{"type":"sms","number":"+27...","text":"message"}  (opens a draft, the person presses send)\n'
          '{"type":"email","to":"address","subject":"","body":""}  (opens a draft)\n'
          '{"type":"calendar","title":"","start":"YYYY-MM-DDTHH:MM","end":"YYYY-MM-DDTHH:MM","location":"","notes":""}\n'
          '{"type":"app","name":"app name as on the phone"}\n'
          '{"type":"url","url":"https://..."}\n{"type":"map","query":"place"}\n{"type":"search","query":"words"}\n'
          'Rules: never invent phone numbers or email addresses. If the person did not give one, put no such action and ask for it in "say". '
          'Never write messages that scam, threaten or impersonate anyone. If the request cannot be done with these actions, return an empty actions list and explain in "say".$mem';
      final r = await http
          .post(Uri.parse('${g.root}/v1/chat/completions'),
              headers: {'Content-Type': 'application/json', 'Authorization': 'Bearer ${g.apiKey}'},
              body: jsonEncode({
                'model': brain,
                'temperature': 0.2,
                'max_tokens': 1500,
                'messages': [
                  {'role': 'system', 'content': sys},
                  {'role': 'user', 'content': req},
                ]
              }))
          .timeout(const Duration(minutes: 5));
      if (r.statusCode >= 400) throw 'Error ${r.statusCode}';
      final raw = (jsonDecode(utf8.decode(r.bodyBytes))['choices'][0]['message']['content'] ?? '').toString();
      final a = raw.indexOf('{'), b = raw.lastIndexOf('}');
      if (a < 0 || b <= a) throw 'The AI did not answer in the right shape. Try again or pick another model.';
      final j = jsonDecode(raw.substring(a, b + 1)) as Map;
      say = (j['say'] ?? '').toString();
      for (final e in ((j['actions'] as List?) ?? const [])) {
        if (e is! Map) continue;
        final m = Map<String, dynamic>.from(e);
        final t = (m.remove('type') ?? '').toString();
        if (const ['alarm', 'timer', 'call', 'sms', 'email', 'calendar', 'app', 'url', 'map', 'search'].contains(t)) {
          if (t == 'calendar') {
            final s = DateTime.tryParse((m['start'] ?? '').toString());
            final en = DateTime.tryParse((m['end'] ?? '').toString());
            if (s != null) m['startMs'] = s.millisecondsSinceEpoch;
            if (en != null) m['endMs'] = en.millisecondsSinceEpoch;
          }
          actions.add(PhoneAction(t, m));
        }
      }
      if (actions.isEmpty && say.isEmpty) say = 'I could not turn that into a phone action.';
    } catch (e) {
      say = 'Problem: $e';
    }
    if (mounted) setState(() => busy = false);
  }

  String _two(dynamic x) => (x is num ? x.toInt() : int.tryParse('$x') ?? 0).toString().padLeft(2, '0');

  (IconData, String, String) _look(PhoneAction a) {
    final m = a.args;
    switch (a.type) {
      case 'alarm':
        return (Icons.alarm, 'Set an alarm', '${_two(m['hour'])}:${_two(m['minute'])}${(m['label'] ?? '').toString().isEmpty ? '' : '  "${m['label']}"'}');
      case 'timer':
        final s = (m['seconds'] is num) ? (m['seconds'] as num).toInt() : 60;
        return (Icons.timer, 'Start a timer', s >= 120 ? '${(s / 60).round()} minutes' : '$s seconds');
      case 'call':
        return (Icons.call, 'Open the dialer', '${m['number']}  (you press call)');
      case 'sms':
        return (Icons.sms, 'Draft a text message to ${m['number']}', '"${m['text']}"\n(you press send)');
      case 'email':
        return (Icons.email, 'Draft an email to ${m['to']}', 'Subject: ${m['subject']}\n${m['body']}\n(you press send)');
      case 'calendar':
        return (Icons.event, 'Add a calendar event', '${m['title']}\n${m['start'] ?? ''} to ${m['end'] ?? ''}${(m['location'] ?? '').toString().isEmpty ? '' : '\nAt ${m['location']}'}\n(you press save)');
      case 'app':
        return (Icons.apps, 'Open an app', '${m['name']}');
      case 'url':
        return (Icons.open_in_browser, 'Open a web page', '${m['url']}');
      case 'map':
        return (Icons.map, 'Show on the map', '${m['query']}');
      default:
        return (Icons.search, 'Search the web', '${m['query']}');
    }
  }

  Future<void> _do(PhoneAction a) async {
    final r = await NativeBridge.invoke('phoneAction', {'type': a.type, 'args': jsonEncode(a.args)});
    final s = (r ?? '').toString();
    setState(() {
      if (s.startsWith('ok')) {
        a.state = 'done';
        a.note = s.length > 3 ? s.substring(4) : '';
      } else {
        a.state = 'error';
        a.note = s.replaceFirst('error: ', '');
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Phone helper'),
        actions: [
          PopupMenuButton<String>(
            tooltip: 'Which AI plans it',
            icon: const Icon(Icons.memory),
            onSelected: (b) async {
              setState(() => brain = b);
              final p = await SharedPreferences.getInstance();
              await p.setString('workshop_brain', b);
            },
            itemBuilder: (_) => [for (final c in choices) CheckedPopupMenuItem(value: c, checked: brain == c, child: Text(c == 'auto' ? 'Auto (smart routing)' : c))],
          ),
        ],
      ),
      body: ListView(padding: const EdgeInsets.all(14), children: [
        const Text('Tell Vision what you need. It shows each step as a card. Nothing happens until you tap "Do it", and Android then asks for the final tap itself.', style: TextStyle(color: Colors.white70)),
        const SizedBox(height: 10),
        TextField(controller: tc, minLines: 2, maxLines: 5, decoration: const InputDecoration(hintText: 'e.g. "Wake me at 6:30, then remind me about the dentist on Friday at 10"', border: OutlineInputBorder())),
        const SizedBox(height: 8),
        FilledButton.icon(onPressed: busy ? null : _plan, icon: const Icon(Icons.checklist), label: const Text('Plan it')),
        if (busy) const Padding(padding: EdgeInsets.only(top: 8), child: LinearProgressIndicator()),
        if (say.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 12), child: Text(say, style: const TextStyle(fontSize: 15))),
        const SizedBox(height: 6),
        for (final a in actions)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Icon(_look(a).$1, color: a.state == 'done' ? Colors.lightGreenAccent : a.state == 'error' ? Colors.redAccent : null),
                  const SizedBox(width: 8),
                  Expanded(child: Text(_look(a).$2, style: const TextStyle(fontWeight: FontWeight.bold))),
                ]),
                const SizedBox(height: 6),
                Text(_look(a).$3),
                const SizedBox(height: 8),
                if (a.state == 'waiting')
                  Row(children: [
                    FilledButton(onPressed: () => _do(a), child: const Text('Do it')),
                    const SizedBox(width: 8),
                    OutlinedButton(onPressed: () => setState(() => a.state = 'skipped'), child: const Text('Skip')),
                  ])
                else
                  Text(a.state == 'done' ? 'Opened. ${a.note}' : a.state == 'skipped' ? 'Skipped.' : 'Could not do it: ${a.note}', style: TextStyle(color: a.state == 'error' ? Colors.redAccent : Colors.white60)),
              ]),
            ),
          ),
      ]),
    );
  }
}
