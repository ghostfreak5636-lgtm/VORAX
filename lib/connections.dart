import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

// Connections: link the AI to any app or service in a few taps.
//  api      = a service with an address and a key (GitHub, Notion, Home Assistant, EDITH...)
//  webhook  = send a message into somewhere (Discord, Slack, Telegram, ntfy, Google Sheets...)
//  app link = open an app on this phone with the words filled in (WhatsApp, email, SMS, Maps...)

class Conn {
  String id, name, kind, url, body, mode;
  Map<String, String> headers;
  Conn(this.id, this.name, this.kind, this.url, this.body, this.headers, this.mode);
  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'kind': kind, 'url': url, 'body': body, 'headers': headers, 'mode': mode};
  factory Conn.fromJson(Map j) => Conn(
        (j['id'] ?? '').toString(),
        (j['name'] ?? '').toString(),
        (j['kind'] ?? 'api').toString(),
        (j['url'] ?? '').toString(),
        (j['body'] ?? '').toString(),
        {for (final e in ((j['headers'] ?? {}) as Map).entries) e.key.toString(): e.value.toString()},
        (j['mode'] ?? 'ask').toString(),
      );
}

class Field {
  final String key, label;
  final bool secret, optional;
  final String initial;
  const Field(this.key, this.label, {this.secret = false, this.optional = false, this.initial = ''});
}

class Preset {
  final String title, kind, url, body, help;
  final Map<String, String> headers;
  final List<Field> fields;
  const Preset(this.title, this.kind, this.url, this.fields, {this.body = '', this.headers = const {}, this.help = ''});
}

const kPresets = <Preset>[
  Preset('Discord', 'webhook', '{url}', [Field('url', 'Webhook address (Discord channel > Integrations > Webhooks)', secret: true)], body: '{"content": {text}}', help: 'The AI can post messages into one channel.'),
  Preset('Telegram bot', 'webhook', 'https://api.telegram.org/bot{token}/sendMessage', [Field('token', 'Bot token from @BotFather', secret: true), Field('chat', 'Your chat id')], body: '{"chat_id": "{chat}", "text": {text}}', help: 'The AI can message you on Telegram.'),
  Preset('Slack', 'webhook', '{url}', [Field('url', 'Incoming webhook address', secret: true)], body: '{"text": {text}}'),
  Preset('ntfy (free phone alerts)', 'webhook', 'https://ntfy.sh/{topic}', [Field('topic', 'Make up a private topic name, then subscribe to it in the ntfy app')], body: '', help: 'Free, no account. The AI can send you notifications.'),
  Preset('Google Sheet / Apps Script', 'webhook', '{url}', [Field('url', 'Web app address of your Apps Script', secret: true)], body: '{"text": {text}}'),
  Preset('GitHub', 'api', 'https://api.github.com', [Field('token', 'Personal access token', secret: true)], headers: {'Authorization': 'Bearer {token}', 'Accept': 'application/vnd.github+json'}, help: 'The AI can read and use your repos, issues and more.'),
  Preset('Notion', 'api', 'https://api.notion.com/v1', [Field('token', 'Integration token', secret: true)], headers: {'Authorization': 'Bearer {token}', 'Notion-Version': '2022-06-28'}),
  Preset('Home Assistant', 'api', '{url}/api', [Field('url', 'Address, like http://192.168.1.20:8123'), Field('token', 'Long-lived token', secret: true)], headers: {'Authorization': 'Bearer {token}'}),
  Preset('EDITH / GrowBot (this phone)', 'api', '{url}', [Field('url', 'Address', initial: 'http://127.0.0.1:8765'), Field('token', 'Token (if it has one)', secret: true, optional: true)], headers: {'Authorization': 'Bearer {token}'}),
  Preset('WhatsApp', 'app', 'https://wa.me/?text={text}', [], help: 'Opens WhatsApp with the message typed. You press send.'),
  Preset('Telegram app', 'app', 'https://t.me/share/url?url=&text={text}', [], help: 'Opens Telegram with the message typed.'),
  Preset('Email', 'app', 'mailto:{to}?subject={subject}&body={text}', [], help: 'Opens your email app with the message typed.'),
  Preset('SMS', 'app', 'sms:{to}?body={text}', [], help: 'Opens messages with the text typed.'),
  Preset('Maps', 'app', 'https://www.google.com/maps/search/?api=1&query={query}', []),
  Preset('YouTube search', 'app', 'https://www.youtube.com/results?search_query={query}', []),
  Preset('Any website or API', 'api', '{url}', [Field('url', 'Address'), Field('hname', 'Key header name, like Authorization', optional: true), Field('hvalue', 'Key header value, like Bearer abc123', secret: true, optional: true)], headers: {'{hname}': '{hvalue}'}),
  Preset('Any webhook', 'webhook', '{url}', [Field('url', 'Address', secret: true)], body: '{"text": {text}}'),
  Preset('Any app link', 'app', '{url}', [Field('url', 'Link with {text} or {query} where the words go, like https://example.com/?q={query}')]),
];

class Connections {
  static final List<Conn> list = [];
  static final ValueNotifier<int> changed = ValueNotifier<int>(0);

  static Future<void> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      final s = p.getString('connections_v1');
      list.clear();
      if (s != null) {
        for (final e in (jsonDecode(s) as List)) {
          list.add(Conn.fromJson(e as Map));
        }
      }
    } catch (_) {}
  }

  static Future<void> save() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString('connections_v1', jsonEncode(list.map((c) => c.toJson()).toList()));
    } catch (_) {}
    changed.value++;
  }

  static Conn? find(String name) {
    final n = name.trim().toLowerCase();
    for (final c in list) {
      if (c.name.toLowerCase() == n) return c;
    }
    for (final c in list) {
      if (c.name.toLowerCase().contains(n) && n.isNotEmpty) return c;
    }
    return null;
  }

  // text the AI sees in its instructions (only when something is connected)
  static String note() {
    if (list.isEmpty) return '';
    final b = StringBuffer('\n\nThe user has connected these apps for you: ');
    b.write(list.map((c) => '${c.name} (${c.kind == 'api' ? 'service: use method + path' : c.kind == 'webhook' ? 'send a message: use text' : 'opens an app on this phone: use text, query, to or subject'})').join('; '));
    b.write('. To use one, put a fenced block in your reply:\n```connect\n{"app":"NAME","text":"..."}\n```\n'
        'For a service: {"app":"GitHub","method":"GET","path":"/user/repos","body":{...}}. The user is asked to approve unless they allowed it. After the block you get the result. Use connections only when the user asks for something they can do.');
    return b.toString();
  }

  static String describe(Conn c, Map act) {
    if (c.kind == 'api') return '${(act['method'] ?? 'GET').toString().toUpperCase()} ${c.name} ${act['path'] ?? ''}';
    final t = (act['text'] ?? act['query'] ?? '').toString();
    return '${c.kind == 'webhook' ? 'Send to' : 'Open'} ${c.name}: ${t.length > 200 ? t.substring(0, 200) : t}';
  }

  static bool autoAllowed(Conn c, Map act) {
    if (c.mode == 'allow') return true;
    if (c.mode == 'reads' && c.kind == 'api' && (act['method'] ?? 'GET').toString().toUpperCase() == 'GET') return true;
    return false;
  }

  static String _fill(String s, Map<String, String> v) {
    v.forEach((k, val) => s = s.replaceAll('{$k}', val));
    return s;
  }

  // used when saving a preset: fills the user's answers in, keeps {text} etc. for later
  static Conn fromPreset(Preset p, String name, Map<String, String> v, {String? id}) {
    final heads = <String, String>{};
    p.headers.forEach((k, val) {
      final refs = RegExp(r'\{(\w+)\}').allMatches(k + val).map((m) => m.group(1)!);
      if (refs.any((r) => v.containsKey(r) && v[r]!.trim().isEmpty)) return;
      final hk = _fill(k, v).trim();
      if (hk.isEmpty) return;
      heads[hk] = _fill(val, v);
    });
    return Conn(id ?? DateTime.now().millisecondsSinceEpoch.toString(), name, p.kind, _fill(p.url, v).trim(), _fill(p.body, v), heads, 'ask');
  }

  static Future<String> run(Conn c, Map act, {Future<String> Function(String url)? openUrl}) async {
    try {
      if (c.kind == 'app') {
        var u = c.url;
        for (final k in ['text', 'query', 'to', 'subject']) {
          u = u.replaceAll('{$k}', Uri.encodeComponent((act[k] ?? (k == 'query' ? act['text'] : '') ?? '').toString()));
        }
        if (openUrl == null) return 'error: the phone hands (OMNILINK) are not running, so apps cannot be opened';
        final r = await openUrl(u);
        return 'Opened ${c.name}. $r';
      }
      final heads = {...c.headers};
      http.Response r;
      if (c.kind == 'webhook') {
        final text = (act['text'] ?? '').toString();
        if (c.body.isEmpty) {
          heads['Content-Type'] = 'text/plain; charset=utf-8';
          r = await http.post(Uri.parse(c.url), headers: heads, body: text).timeout(const Duration(seconds: 25));
        } else {
          heads['Content-Type'] = 'application/json';
          final body = act['body'] != null ? jsonEncode(act['body']) : c.body.replaceAll('{text}', jsonEncode(text));
          r = await http.post(Uri.parse(c.url), headers: heads, body: body).timeout(const Duration(seconds: 25));
        }
      } else {
        final method = (act['method'] ?? 'GET').toString().toUpperCase();
        var path = (act['path'] ?? '').toString();
        if (path.isNotEmpty && !path.startsWith('/') && !path.startsWith('?')) path = '/$path';
        final uri = Uri.parse(c.url.replaceAll(RegExp(r'/+$'), '') + path);
        final req = http.Request(method, uri);
        req.headers.addAll(heads);
        if (act['body'] != null && method != 'GET') {
          req.headers['Content-Type'] = 'application/json';
          req.body = act['body'] is String ? act['body'] as String : jsonEncode(act['body']);
        }
        r = await http.Response.fromStream(await req.send().timeout(const Duration(seconds: 30)));
      }
      final text = utf8.decode(r.bodyBytes, allowMalformed: true);
      return 'status ${r.statusCode}\n${text.length > 2500 ? text.substring(0, 2500) : text}';
    } catch (e) {
      return 'error: $e';
    }
  }
}

class ConnectionsPage extends StatefulWidget {
  final Future<String> Function(String url)? openUrl;
  const ConnectionsPage({super.key, this.openUrl});
  @override
  State<ConnectionsPage> createState() => _ConnectionsPageState();
}

class _ConnectionsPageState extends State<ConnectionsPage> {
  @override
  void initState() {
    super.initState();
    Connections.changed.addListener(_r);
  }

  void _r() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    Connections.changed.removeListener(_r);
    super.dispose();
  }

  Future<void> _add() async {
    final p = await showModalBottomSheet<Preset>(
      context: context,
      isScrollControlled: true,
      builder: (c) => SafeArea(
        child: ListView(shrinkWrap: true, children: [
          const Padding(padding: EdgeInsets.all(16), child: Text('What do you want to connect?', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold))),
          for (final p in kPresets)
            ListTile(
              leading: Icon(p.kind == 'api' ? Icons.hub : p.kind == 'webhook' ? Icons.send : Icons.open_in_new),
              title: Text(p.title),
              subtitle: p.help.isEmpty ? null : Text(p.help),
              onTap: () => Navigator.pop(c, p),
            ),
        ]),
      ),
    );
    if (p != null && mounted) await _form(p);
  }

  Future<void> _form(Preset p, [Conn? edit]) async {
    final name = TextEditingController(text: edit?.name ?? p.title.split(' (').first.replaceAll(' / ', ' '));
    final ctls = {for (final f in p.fields) f.key: TextEditingController(text: f.initial)};
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(p.title),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: name, decoration: const InputDecoration(labelText: 'Name the AI will use')),
            for (final f in p.fields)
              TextField(controller: ctls[f.key], obscureText: f.secret, decoration: InputDecoration(labelText: f.label + (f.optional ? ' (optional)' : ''))),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Connect')),
        ],
      ),
    );
    if (ok != true) return;
    final nm = name.text.trim();
    if (nm.isEmpty) return;
    final v = {for (final f in p.fields) f.key: ctls[f.key]!.text.trim()};
    final cn = Connections.fromPreset(p, nm, v, id: edit?.id);
    if (edit != null) {
      cn.mode = edit.mode;
      final i = Connections.list.indexWhere((x) => x.id == edit.id);
      if (i >= 0) Connections.list[i] = cn;
    } else {
      Connections.list.removeWhere((x) => x.name.toLowerCase() == nm.toLowerCase());
      Connections.list.add(cn);
    }
    await Connections.save();
  }

  Future<void> _test(Conn c) async {
    final act = c.kind == 'api' ? {'method': 'GET', 'path': ''} : {'text': 'Hello from Vision', 'query': 'hello'};
    final r = await Connections.run(c, act, openUrl: widget.openUrl);
    if (!mounted) return;
    showDialog(
      context: context,
      builder: (x) => AlertDialog(
        title: Text('Test: ${c.name}'),
        content: SingleChildScrollView(child: SelectableText(r.length > 800 ? r.substring(0, 800) : r)),
        actions: [TextButton(onPressed: () => Navigator.pop(x), child: const Text('OK'))],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Connections')),
      floatingActionButton: FloatingActionButton.extended(onPressed: _add, icon: const Icon(Icons.add), label: const Text('Connect an app')),
      body: Connections.list.isEmpty
          ? const Center(child: Padding(padding: EdgeInsets.all(24), child: Text('Nothing connected yet.\nTap "Connect an app", pick one, answer one or two questions, done. Then just ask Vision, for example "message me on Telegram when it finishes".', textAlign: TextAlign.center)))
          : ListView(padding: const EdgeInsets.fromLTRB(12, 12, 12, 90), children: [
              for (final c in Connections.list)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Row(children: [
                        Icon(c.kind == 'api' ? Icons.hub : c.kind == 'webhook' ? Icons.send : Icons.open_in_new, size: 20),
                        const SizedBox(width: 8),
                        Expanded(child: Text(c.name, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold))),
                        IconButton(icon: const Icon(Icons.delete_outline), tooltip: 'Remove', onPressed: () async {
                          Connections.list.remove(c);
                          await Connections.save();
                        }),
                      ]),
                      Row(children: [
                        const Text('AI may use it: '),
                        DropdownButton<String>(
                          value: ['ask', 'reads', 'allow'].contains(c.mode) ? c.mode : 'ask',
                          items: [
                            const DropdownMenuItem(value: 'ask', child: Text('Ask me each time')),
                            if (c.kind == 'api') const DropdownMenuItem(value: 'reads', child: Text('Reads freely, asks to change')),
                            const DropdownMenuItem(value: 'allow', child: Text('Always')),
                          ],
                          onChanged: (v) async {
                            c.mode = v ?? 'ask';
                            await Connections.save();
                          },
                        ),
                        const Spacer(),
                        TextButton(onPressed: () => _test(c), child: const Text('Test')),
                      ]),
                    ]),
                  ),
                ),
            ]),
    );
  }
}
