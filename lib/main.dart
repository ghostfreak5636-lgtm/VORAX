import 'dart:convert';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() => runApp(const App());

const defaultSys =
    'You are an expert coding assistant. Write complete, working, well-structured code in fenced code blocks. '
    'Explain briefly and clearly. When given screenshots or files, read them carefully and use them. '
    'Always answer in the language the user writes in.';

const presets = <String, List<String>>{
  'Unli': ['https://api.unli.dev/v1', 'auto'],
  'Rewind': ['https://api.rewind.ai/v1', 'qwen/qwen3.5-9b'],
  'OpenRouter': ['https://openrouter.ai/api/v1', 'openrouter/auto'],
  'OpenAI': ['https://api.openai.com/v1', 'gpt-4o'],
};

class Provider {
  String name, url, key, model;
  Provider(this.name, this.url, this.key, this.model);
  Map<String, dynamic> toJson() => {'name': name, 'url': url, 'key': key, 'model': model};
  factory Provider.fromJson(Map<String, dynamic> j) =>
      Provider(j['name'], j['url'], j['key'], j['model']);
}

class Thread {
  String id, title, providerName;
  List<Msg> msgs;
  Thread(this.id, this.title, this.providerName, this.msgs);
}

class App extends StatelessWidget {
  const App({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData.dark(useMaterial3: true),
        home: const ChatPage(),
      );
}

class Msg {
  String role;
  String text;
  List<String> images;
  bool cut = false;
  String shown = '';
  Msg(this.role, this.text, [List<String>? images]) : images = images ?? [];
}

class Paste {
  String name;
  String text;
  Paste(this.name, this.text);
}

class ChatPage extends StatefulWidget {
  const ChatPage({super.key});
  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> {
  final ctrl = TextEditingController();
  final scroll = ScrollController();
  final tts = FlutterTts();
  final player = AudioPlayer();
  final pendingImages = <String>[];
  String pendingFile = '';
  String pendingFileName = '';
  String sys = defaultSys;
  bool autoSpeak = false, busy = false;
  int maxTokens = 0, historyLimit = 30;
  final pastes = <Paste>[];
  int pasteCount = 0;
  String prevText = '';
  bool follow = true, showDown = false, animating = false;
  http.Client? client;

  List<Provider> providers = [];
  String activeProvider = '';
  List<Thread> threads = [];
  String activeThread = '';

  Provider get prov => providers.firstWhere(
        (p) => p.name == activeProvider,
        orElse: () => Provider('Unli', presets['Unli']![0], '', presets['Unli']![1]),
      );
  Thread get thread => threads.firstWhere((t) => t.id == activeThread);
  List<Msg> get msgs => thread.msgs;

  @override
  void initState() {
    super.initState();
    _load();
    scroll.addListener(_onScroll);
  }

  Future<void> _load() async {
    final p = await SharedPreferences.getInstance();
    final provJson = p.getString('providers');
    if (provJson != null) {
      providers = (jsonDecode(provJson) as List).map((e) => Provider.fromJson(e)).toList();
    }
    if (providers.isEmpty) {
      providers = [Provider('Unli', presets['Unli']![0], '', presets['Unli']![1])];
    }
    activeProvider = p.getString('activeProvider') ?? providers.first.name;

    final threadJson = p.getString('threads');
    if (threadJson != null) {
      threads = (jsonDecode(threadJson) as List)
          .map((t) => Thread(
                t['id'],
                t['title'],
                t['providerName'],
                (t['msgs'] as List)
                    .map((m) {
                      final x = Msg(m['role'], m['text'], List<String>.from(m['images'] ?? []));
                      x.shown = (m['shown'] ?? '') as String;
                      return x;
                    })
                    .toList(),
              ))
          .toList();
    }
    if (threads.isEmpty) _newThreadObj();
    activeThread = p.getString('activeThread') ?? threads.first.id;
    if (!threads.any((t) => t.id == activeThread)) activeThread = threads.first.id;

    setState(() {
      sys = p.getString('sys') ?? sys;
      autoSpeak = p.getBool('speak') ?? false;
      maxTokens = p.getInt('maxTokens') ?? 0;
      historyLimit = p.getInt('historyLimit') ?? 30;
    });
  }

  void _newThreadObj() {
    final t = Thread(DateTime.now().millisecondsSinceEpoch.toString(), 'New chat', activeProvider, []);
    threads.insert(0, t);
    activeThread = t.id;
  }

  Future<void> _save() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('providers', jsonEncode(providers.map((e) => e.toJson()).toList()));
    await p.setString('activeProvider', activeProvider);
    await p.setString(
        'threads',
        jsonEncode(threads
            .map((t) => {
                  'id': t.id,
                  'title': t.title,
                  'providerName': t.providerName,
                  'msgs': t.msgs
                      .map((m) => {'role': m.role, 'text': m.text, 'images': m.images, 'shown': m.shown})
                      .toList(),
                })
            .toList()));
    await p.setString('activeThread', activeThread);
    await p.setString('sys', sys);
    await p.setInt('maxTokens', maxTokens);
    await p.setInt('historyLimit', historyLimit);
    await p.setBool('speak', autoSpeak);
  }

  void newChat() {
    setState(_newThreadObj);
    _save();
  }

  void deleteThread(String id) {
    setState(() {
      threads.removeWhere((t) => t.id == id);
      if (threads.isEmpty) _newThreadObj();
      if (activeThread == id) activeThread = threads.first.id;
    });
    _save();
  }

  void openProviders() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (_) => StatefulBuilder(
        builder: (ctx, setSheet) => Padding(
          padding: EdgeInsets.fromLTRB(16, 16, 16, MediaQuery.of(ctx).viewInsets.bottom + 16),
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                const Text('Providers', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                IconButton(
                  icon: const Icon(Icons.add),
                  onPressed: () {
                    setState(() => providers.add(Provider('New ${providers.length + 1}', '', '', '')));
                    setSheet(() {});
                  },
                ),
              ]),
              for (final pr in List.of(providers))
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(10),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Row(children: [
                        Expanded(
                          child: TextFormField(
                            initialValue: pr.name,
                            decoration: const InputDecoration(labelText: 'Name'),
                            onChanged: (v) => pr.name = v,
                          ),
                        ),
                        if (providers.length > 1)
                          IconButton(
                            icon: const Icon(Icons.delete_outline),
                            onPressed: () {
                              setState(() {
                                if (activeProvider == pr.name) activeProvider = providers.first.name;
                                providers.remove(pr);
                              });
                              setSheet(() {});
                            },
                          ),
                      ]),
                      Wrap(spacing: 6, children: [
                        for (final preset in presets.entries)
                          ActionChip(
                            label: Text(preset.key, style: const TextStyle(fontSize: 11)),
                            onPressed: () => setSheet(() {
                              pr.url = preset.value[0];
                              pr.model = preset.value[1];
                            }),
                          ),
                      ]),
                      TextFormField(
                        initialValue: pr.url,
                        decoration: const InputDecoration(labelText: 'Base URL'),
                        onChanged: (v) => pr.url = v,
                      ),
                      TextFormField(
                        initialValue: pr.key,
                        obscureText: true,
                        decoration: const InputDecoration(labelText: 'API key'),
                        onChanged: (v) => pr.key = v,
                      ),
                      TextFormField(
                        initialValue: pr.model,
                        decoration: const InputDecoration(labelText: 'Model'),
                        onChanged: (v) => pr.model = v,
                      ),
                    ]),
                  ),
                ),
              const SizedBox(height: 8),
              FilledButton(
                onPressed: () {
                  setState(() {
                    if (!providers.any((p) => p.name == activeProvider) && providers.isNotEmpty) {
                      activeProvider = providers.first.name;
                    }
                  });
                  _save();
                  Navigator.pop(context);
                },
                child: const Text('Save'),
              ),
            ]),
          ),
        ),
      ),
    );
  }

  void _toBottom() => WidgetsBinding.instance.addPostFrameCallback((_) {
        if (follow && scroll.hasClients) scroll.jumpTo(scroll.position.maxScrollExtent);
      });

  // Follow new text only while the reader is at the bottom; show an arrow when they scroll up.
  void _onScroll() {
    if (animating || !scroll.hasClients) return;
    final atBottom = scroll.position.maxScrollExtent - scroll.position.pixels < 120;
    if (follow != atBottom || showDown == atBottom) {
      setState(() {
        follow = atBottom;
        showDown = !atBottom;
      });
    }
  }

  // A big paste turns into an attachment chip instead of flooding the message box.
  void _onType(String v) {
    final old = prevText;
    prevText = v;
    if (v.length - old.length < 1000) return;
    var a = 0;
    while (a < old.length && a < v.length && old[a] == v[a]) {
      a++;
    }
    var b = 0;
    while (b < old.length - a && b < v.length - a && old[old.length - 1 - b] == v[v.length - 1 - b]) {
      b++;
    }
    final inserted = v.substring(a, v.length - b);
    if (inserted.length < 1000) return;
    pasteCount++;
    final rest = v.substring(0, a) + v.substring(v.length - b);
    ctrl.value = TextEditingValue(text: rest, selection: TextSelection.collapsed(offset: a));
    prevText = rest;
    setState(() => pastes.add(Paste('pasted_text_$pasteCount.txt', inserted)));
  }

  void _previewPaste(Paste ps) {
    showDialog(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(ps.name),
        content: SingleChildScrollView(child: SelectableText(ps.text)),
        actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Close'))],
      ),
    );
  }

  void _goDown() {
    if (!scroll.hasClients) return;
    animating = true;
    setState(() {
      follow = true;
      showDown = false;
    });
    scroll
        .animateTo(scroll.position.maxScrollExtent, duration: const Duration(milliseconds: 250), curve: Curves.easeOut)
        .whenComplete(() => animating = false);
  }

  // The linked OMNILINK gateway (port 8787 or named OMNILINK) provides the Puter xAI voice.
  Provider? get _omniProv {
    for (final p in providers) {
      if (p.url.contains(':8787') || p.name.toLowerCase().contains('omnilink')) return p;
    }
    return null;
  }

  Future<void> speak(String t) async {
    final clean = t.replaceAll(RegExp(r'```[\s\S]*?```'), ' code block. ');
    await tts.stop();
    await player.stop();
    final o = _omniProv;
    if (o != null) {
      try {
        final base = o.url.endsWith('/') ? o.url.substring(0, o.url.length - 1) : o.url;
        final r = await http
            .post(
              Uri.parse('$base/audio/speech'),
              headers: {'Content-Type': 'application/json', 'Authorization': 'Bearer ${o.key}'},
              body: jsonEncode({'input': clean}),
            )
            .timeout(const Duration(seconds: 45));
        if (r.statusCode == 200 && r.bodyBytes.isNotEmpty) {
          await player.play(BytesSource(r.bodyBytes));
          return;
        }
      } catch (_) {}
    }
    await tts.speak(clean);
  }

  Map<String, dynamic> _toApi(Msg m) {
    if (m.images.isEmpty) return {'role': m.role, 'content': m.text};
    return {
      'role': m.role,
      'content': [
        {'type': 'text', 'text': m.text.isEmpty ? 'Look at this.' : m.text},
        for (final i in m.images) {'type': 'image_url', 'image_url': {'url': i}},
      ]
    };
  }

  Future<void> send() => _sendCore(ctrl.text.trim(), true);

  Future<void> sendText(String t) => _sendCore(t, false);

  void shorten(Msg m) {
    final lastAssistant = msgs.lastWhere((x) => x.role == 'assistant', orElse: () => m);
    if (identical(lastAssistant, m)) {
      sendText('Shorten your last answer to the key points only. Keep it brief.');
    } else {
      sendText('Shorten this to the key points only:\n\n${m.text}');
    }
  }

  Future<void> _sendCore(String t, bool manual) async {
    if (busy || (t.isEmpty && (!manual || (pendingImages.isEmpty && pendingFile.isEmpty && pastes.isEmpty)))) return;
    var text = t;
    var shown = '';
    if (manual && pendingFile.isNotEmpty) {
      text = '$text\n\n[Attached file: $pendingFileName]\n$pendingFile';
      shown = t + '\n\n📎 ' + pendingFileName;
    }
    if (manual && pastes.isNotEmpty) {
      final labels = <String>[];
      for (final ps in pastes) {
        text = '$text\n\n[Pasted text: ${ps.name}]\n${ps.text}';
        labels.add('📎 ${ps.name} (${ps.text.length} chars)');
      }
      final head = shown.isEmpty ? t : shown;
      shown = head + '\n\n' + labels.join('\n');
    }
    final um = Msg('user', text, manual ? List.of(pendingImages) : <String>[]);
    um.shown = shown;
    msgs.add(um);
    final reply = Msg('assistant', '');
    msgs.add(reply);
    if (thread.title == 'New chat' && t.isNotEmpty) {
      thread.title = t.length > 30 ? '${t.substring(0, 30)}…' : t;
    }
    if (manual) {
      ctrl.clear();
      pendingImages.clear();
      pendingFile = '';
      pendingFileName = '';
      pastes.clear();
      prevText = '';
    }
    follow = true;
    showDown = false;
    setState(() => busy = true);
    _toBottom();
    final p = prov;
    try {
      client = http.Client();
      final base = p.url.replaceAll(RegExp(r'/+$'), '');
      final req = http.Request('POST', Uri.parse('$base/chat/completions'));
      req.headers.addAll({'Content-Type': 'application/json', 'Authorization': 'Bearer ${p.key}'});
      var hist = msgs.where((m) => !identical(m, reply)).toList();
      if (historyLimit > 0 && hist.length > historyLimit) hist = hist.sublist(hist.length - historyLimit);
      while (hist.length > 1 && hist.first.role != 'user') {
        hist = hist.sublist(1);
      }
      req.body = jsonEncode({
        'model': p.model,
        'stream': true,
        if (maxTokens > 0) 'max_tokens': maxTokens,
        'messages': [
          {'role': 'system', 'content': sys},
          ...hist.map(_toApi),
        ],
      });
      final res = await client!.send(req);
      if (res.statusCode != 200) {
        reply.text = 'Error ${res.statusCode}: ${await res.stream.bytesToString()}';
      } else {
        await for (final line in res.stream.transform(utf8.decoder).transform(const LineSplitter())) {
          if (!line.startsWith('data:')) continue;
          final d = line.substring(5).trim();
          if (d == '[DONE]') break;
          try {
            final ch = jsonDecode(d)['choices'][0];
            final delta = ch['delta']?['content'];
            if (delta is String) {
              setState(() => reply.text += delta);
              _toBottom();
            }
            if (ch['finish_reason'] == 'length') reply.cut = true;
          } catch (_) {}
        }
      }
    } catch (e) {
      if (reply.text.isEmpty) reply.text = 'Error: $e';
    } finally {
      client?.close();
      client = null;
      if (mounted) setState(() => busy = false);
      _save();
      if (autoSpeak && reply.text.isNotEmpty && !reply.text.startsWith('Error')) speak(reply.text);
    }
  }

  void stop() {
    client?.close();
  }

  Future<void> pickImage() async {
    final f = await ImagePicker().pickImage(source: ImageSource.gallery, imageQuality: 80, maxWidth: 1600);
    if (f == null) return;
    final b = await f.readAsBytes();
    setState(() => pendingImages.add('data:image/jpeg;base64,${base64Encode(b)}'));
  }

  Future<void> pickFile() async {
    final f = await FilePicker.pickFile();
    if (f == null) return;
    final bytes = await f.readAsBytes();
    var s = utf8.decode(bytes, allowMalformed: true);
    if (s.length > 30000) s = s.substring(0, 30000);
    setState(() {
      pendingFile = s;
      pendingFileName = f.name;
    });
  }

  void openSettings() {
    final s = TextEditingController(text: sys);
    final mt = TextEditingController(text: maxTokens > 0 ? '$maxTokens' : '');
    final hl = TextEditingController(text: '$historyLimit');
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (_) => Padding(
        padding: EdgeInsets.fromLTRB(16, 16, 16, MediaQuery.of(context).viewInsets.bottom + 16),
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('System prompt', style: TextStyle(fontWeight: FontWeight.bold)),
            TextField(controller: s, maxLines: 6, decoration: const InputDecoration(border: OutlineInputBorder())),
            const SizedBox(height: 12),
            const Text('Max reply length in tokens (empty = provider default)', style: TextStyle(fontWeight: FontWeight.bold)),
            TextField(
              controller: mt,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(border: OutlineInputBorder(), hintText: 'e.g. 8000'),
            ),
            const SizedBox(height: 12),
            const Text('Past messages to send (0 = all)', style: TextStyle(fontWeight: FontWeight.bold)),
            TextField(
              controller: hl,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(border: OutlineInputBorder()),
            ),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: () async {
                setState(() {
                  sys = s.text;
                  maxTokens = (int.tryParse(mt.text.trim()) ?? 0).clamp(0, 200000).toInt();
                  historyLimit = (int.tryParse(hl.text.trim()) ?? 30).clamp(0, 500).toInt();
                });
                await _save();
                if (mounted) Navigator.pop(context);
              },
              child: const Text('Save'),
            ),
          ]),
        ),
      ),
    );
  }

  Widget bubble(Msg m) {
    final me = m.role == 'user';
    final shownText = m.shown.isNotEmpty ? m.shown : m.text;
    return Align(
      alignment: me ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 4, horizontal: 8),
        padding: const EdgeInsets.all(10),
        constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.92),
        decoration: BoxDecoration(
          color: me ? Colors.indigo.shade700 : Colors.grey.shade900,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (m.images.isNotEmpty) Text('[${m.images.length} image(s) attached]', style: const TextStyle(fontStyle: FontStyle.italic)),
          MarkdownBody(data: shownText.isEmpty ? '...' : shownText, selectable: true),
          if (!me && m.text.isNotEmpty)
            Row(mainAxisSize: MainAxisSize.min, children: [
              IconButton(
                icon: const Icon(Icons.copy, size: 18),
                onPressed: () => Clipboard.setData(ClipboardData(text: m.text)),
              ),
              IconButton(icon: const Icon(Icons.volume_up, size: 18), onPressed: () => speak(m.text)),
              IconButton(
                icon: const Icon(Icons.compress, size: 18),
                tooltip: 'Shorten',
                onPressed: busy ? null : () => shorten(m),
              ),
              if (m.cut)
                TextButton.icon(
                  icon: const Icon(Icons.fast_forward, size: 18),
                  label: const Text('Continue'),
                  onPressed: busy ? null : () => sendText('Continue exactly where you stopped.'),
                ),
            ]),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (providers.isEmpty || threads.isEmpty) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    return Scaffold(
      drawer: Drawer(
        child: SafeArea(
          child: Column(children: [
            ListTile(
              leading: const Icon(Icons.add_comment_outlined),
              title: const Text('New chat'),
              onTap: () {
                Navigator.pop(context);
                newChat();
              },
            ),
            const Divider(height: 1),
            Expanded(
              child: ListView(
                children: [
                  for (final t in threads)
                    ListTile(
                      selected: t.id == activeThread,
                      title: Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text(t.providerName, style: const TextStyle(fontSize: 11)),
                      trailing: IconButton(
                        icon: const Icon(Icons.delete_outline, size: 18),
                        onPressed: () => deleteThread(t.id),
                      ),
                      onTap: () {
                        setState(() => activeThread = t.id);
                        _save();
                        Navigator.pop(context);
                      },
                    ),
                ],
              ),
            ),
          ]),
        ),
      ),
      appBar: AppBar(
        title: DropdownButtonHideUnderline(
          child: DropdownButton<String>(
            value: activeProvider,
            dropdownColor: Theme.of(context).colorScheme.surface,
            items: [for (final p in providers) DropdownMenuItem(value: p.name, child: Text(p.name))],
            onChanged: (v) {
              setState(() {
                activeProvider = v!;
                thread.providerName = v;
              });
              _save();
            },
          ),
        ),
        actions: [
          IconButton(
            icon: Icon(autoSpeak ? Icons.record_voice_over : Icons.voice_over_off),
            onPressed: () {
              setState(() => autoSpeak = !autoSpeak);
              _save();
            },
          ),
          IconButton(icon: const Icon(Icons.stop_circle_outlined), onPressed: () {
            tts.stop();
            player.stop();
          }),
          IconButton(icon: const Icon(Icons.dns_outlined), onPressed: openProviders),
          IconButton(icon: const Icon(Icons.settings), onPressed: openSettings),
        ],
      ),
      body: SafeArea(
        child: Column(children: [
          Expanded(
            child: Stack(children: [
              ListView.builder(
                controller: scroll,
                itemCount: msgs.length,
                itemBuilder: (_, i) => bubble(msgs[i]),
              ),
              if (showDown)
                Positioned(
                  right: 12,
                  bottom: 12,
                  child: FloatingActionButton.small(
                    heroTag: 'scrollDown',
                    onPressed: _goDown,
                    child: const Icon(Icons.arrow_downward),
                  ),
                ),
            ]),
          ),
          if (pendingImages.isNotEmpty || pendingFile.isNotEmpty || pastes.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Wrap(spacing: 6, runSpacing: 4, children: [
                if (pendingImages.isNotEmpty) Chip(label: Text('${pendingImages.length} image(s)'), onDeleted: () => setState(pendingImages.clear)),
                if (pendingFile.isNotEmpty)
                  Chip(label: Text(pendingFileName), onDeleted: () => setState(() => pendingFile = '')),
                for (final ps in pastes)
                  InputChip(
                    avatar: const Icon(Icons.description_outlined, size: 18),
                    label: Text('${ps.name} (${ps.text.length} chars)'),
                    onPressed: () => _previewPaste(ps),
                    onDeleted: () => setState(() => pastes.remove(ps)),
                  ),
              ]),
            ),
          Row(children: [
            PopupMenuButton<String>(
              icon: const Icon(Icons.attach_file),
              onSelected: (v) => v == 'img' ? pickImage() : pickFile(),
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'img', child: Text('Image')),
                PopupMenuItem(value: 'file', child: Text('File (text/code)')),
              ],
            ),
            Expanded(
              child: TextField(
                controller: ctrl,
                onChanged: _onType,
                minLines: 1,
                maxLines: 5,
                decoration: const InputDecoration(hintText: 'Message...', border: InputBorder.none),
              ),
            ),
            IconButton(
              icon: Icon(busy ? Icons.stop : Icons.send),
              onPressed: busy ? stop : send,
            ),
          ]),
        ]),
      ),
    );
  }
}
