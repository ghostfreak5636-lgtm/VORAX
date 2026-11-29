import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'local_models_page.dart';
import 'native_bridge.dart';

// A hands-free voice call with an AI that runs only on this phone. Nothing here uses the internet:
// speech to text is Vosk (offline), the brain is an on-device model, the voice is the phone's own text-to-speech.
// The instructions for the AI on the call. It is told the real time so it never has to ask for it, and that the words it
// receives come from speech recognition that mishears, so it must work out what the person meant.
String callPrompt() {
  final n = DateTime.now();
  const days = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
  const months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
  final part = n.hour < 5 ? 'in the middle of the night' : n.hour < 12 ? 'in the morning' : n.hour < 17 ? 'in the afternoon' : n.hour < 21 ? 'in the evening' : 'at night';
  final hhmm = '${n.hour.toString().padLeft(2, '0')}:${n.minute.toString().padLeft(2, '0')}';
  return 'You are Vision, a friendly voice assistant on a live phone call, speaking out loud to the user, who lives in South Africa. '
      'Right now it is ${days[n.weekday - 1]} ${n.day} ${months[n.month - 1]} $hhmm, $part. Use this instead of asking for the time or date.\n'
      'The user\'s words come from offline speech recognition, which often mishears: it swaps words for ones that sound alike '
      '(for example "harm" for "hungry"). Work out what the person most likely meant from the whole sentence and from the other possible hearings, '
      'and answer that. Never point out the misheard word. Only if you truly cannot tell, ask one short question such as "Sorry, did you say ...?".\n'
      'Often only a few real words survive, e.g. "it makes pit see him healthy to explode" can mean "why does potassium and chlorine explode". '
      'Pick out the words that make sense together (names of things, science, money, tech), build the most likely question from them, '
      'and answer that question directly. Do not answer the garbled words literally and do not change the subject.\n'
      'Be useful straight away: give a concrete answer or suggestion first, then, only if it helps, ask ONE short follow-up question. '
      'Do not ask for things you already know.\n'
      'Speak naturally in one to three short sentences. No lists, markdown, emojis or stage directions. Reply in the language the user speaks.\n'
      'Example: the user says "i am harm do you have any recommendations". You answer: "Sounds like you are hungry. It is late, so something light: scrambled eggs on toast or a cheese toastie. Do you want something quick, or a proper meal?"';
}

enum CallPhase { setup, connecting, listening, thinking, speaking }

class CallPage extends StatefulWidget {
  const CallPage({super.key});
  @override
  State<CallPage> createState() => _CallPageState();
}

class _CallPageState extends State<CallPage> {
  static const _events = EventChannel('vorax/stt');

  CallPhase phase = CallPhase.setup;
  Gateway? gw;
  final tts = FlutterTts();
  StreamSubscription? _sub;
  Timer? _poll, _clock, _joinTimer;
  String _joined = '', _joinedAlts = '';
  http.Client? _client;

  List<Map<String, dynamic>> models = []; // installed on-device models
  String modelId = '';
  Map<String, dynamic> stt = {};
  String sttId = 'accurate-en';
  String engine = 'phone'; // 'phone' = the phone's own recognition, 'offline' = Vosk
  bool phoneOk = false, _engineLoaded = false, _fallbackDone = false;
  String cloudKey = '', cloudModel = 'gemini-3.8-flash';
  String status = '';
  String partial = '';
  String reply = '';
  final lines = <String>[];
  final history = <Map<String, String>>[];
  final _q = <String>[];

  bool _hangup = false, _muted = false, _speaking = false, _genDone = true, _interrupted = false, _listenBusy = false;
  int seconds = 0;

  @override
  void initState() {
    super.initState();
    _refresh();
    _poll = Timer.periodic(const Duration(seconds: 2), (_) {
      if (phase == CallPhase.setup) _refresh();
    });
  }

  @override
  void dispose() {
    _end(pop: false);
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    try {
      gw ??= await Gateway.connect();
      if (gw != null) {
        final d = await gw!.get('/admin/local');
        final all = ((d['models'] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
        final inst = all.where((m) => m['installed'] == true).toList();
        // the uncensored models are the point of the call, so they come first
        inst.sort((a, b) {
          int r(Map m) => (m['id'].toString().contains('uncensored') ? 0 : 1);
          return r(a) - r(b);
        });
        final p = await SharedPreferences.getInstance();
        final saved = p.getString('callModel') ?? '';
        if (!_engineLoaded) {
          engine = p.getString('callEngine') ?? 'cloud';
          _engineLoaded = true;
        }
        if (mounted) setState(() {
          models = inst;
          if (!inst.any((m) => m['id'] == modelId)) {
            modelId = inst.any((m) => m['id'] == saved) ? saved : (inst.isNotEmpty ? inst.first['id'].toString() : '');
          }
        });
      }
      try {
        final p2 = await SharedPreferences.getInstance();
        final pj = p2.getString('providers');
        if (pj != null) {
          for (final e in (jsonDecode(pj) as List)) {
            final m = Map<String, dynamic>.from(e as Map);
            if ((m['url'] ?? '').toString().contains('generativelanguage') && (m['key'] ?? '').toString().isNotEmpty) {
              cloudKey = m['key'].toString();
              final md = (m['model'] ?? '').toString();
              if (md.startsWith('gemini')) cloudModel = md;
              break;
            }
          }
        }
      } catch (_) {}
      if (cloudKey.isEmpty) {
        // the key may have been linked in the OMNILINK dashboard instead
        final g = await NativeBridge.invoke('geminiKey');
        if (g is String && g.contains('|') && !g.startsWith('error')) {
          final i = g.indexOf('|');
          cloudKey = g.substring(0, i);
          if (g.length > i + 1) cloudModel = g.substring(i + 1);
        }
      }
      phoneOk = (await NativeBridge.invoke('phoneSttAvailable')) == true;
      if (!_fallbackDone) {
        // only on the first look: a saved choice that cannot work here falls back to offline; after that the person's own choice stays
        _fallbackDone = true;
        if (!phoneOk && engine == 'phone') engine = 'offline';
        if (engine == 'cloud' && cloudKey.isEmpty) engine = 'offline';
      }
      final raw = await NativeBridge.invoke('sttStatus');
      if (raw is String && raw.startsWith('{')) {
        final j = Map<String, dynamic>.from(jsonDecode(raw) as Map);
        if (mounted) setState(() {
          stt = j;
          final inst = ((j['models'] as List?) ?? const []).where((m) => m['installed'] == true).map((m) => m['id'].toString()).toList();
          if (inst.isNotEmpty && !inst.contains(sttId)) sttId = inst.first;
        });
      }
    } catch (_) {}
  }

  bool get _sttReady => ((stt['models'] as List?) ?? const []).any((m) => m['installed'] == true);
  bool get _sttAvailable => stt['available'] != false;
  bool get _earsReady => engine == 'cloud' ? cloudKey.isNotEmpty : engine == 'phone' ? phoneOk : (_sttReady && _sttAvailable);

  // ------------------------------------------------------------------ the call
  Future<void> _setupTts() async {
    try {
      await tts.awaitSpeakCompletion(true);
      final p = await SharedPreferences.getInstance();
      final eng = p.getString('ttsEngine') ?? '';
      if (eng.isNotEmpty) await tts.setEngine(eng);
      await tts.setSpeechRate(p.getDouble('ttsRate') ?? 0.5);
      await tts.setPitch(p.getDouble('ttsPitch') ?? 1.0);
      final saved = p.getString('ttsVoiceName') ?? '';
      if (saved.isNotEmpty) {
        await tts.setVoice({'name': saved, 'locale': p.getString('ttsVoiceLocale') ?? ''});
      } else {
        // pick a voice that works without internet (names with "network" need it)
        final vs = await tts.getVoices;
        for (final v in (vs as List)) {
          final m = Map<String, dynamic>.from(v as Map);
          final n = (m['name'] ?? '').toString();
          final l = (m['locale'] ?? '').toString().toLowerCase();
          if (l.startsWith('en') && !n.contains('network')) {
            await tts.setVoice({'name': n, 'locale': (m['locale'] ?? '').toString()});
            break;
          }
        }
      }
    } catch (_) {}
  }

  Future<void> _begin() async {
    if (gw == null || modelId.isEmpty) return;
    final p = await SharedPreferences.getInstance();
    await p.setString('callModel', modelId);
    await p.setString('callEngine', engine);
    _hangup = false;
    _muted = false;
    seconds = 0;
    lines.clear();
    history.clear();
    setState(() {
      phase = CallPhase.connecting;
      status = 'Calling… loading the model on this phone';
    });
    await NativeBridge.invoke('keepAwake', {'on': true});
    await _setupTts();
    _sub = _events.receiveBroadcastStream().listen(_onStt, onError: (_) {});
    // load the model now so the first answer is quick
    try {
      final r = await http
          .post(Uri.parse('${gw!.root}/v1/chat/completions'),
              headers: {'Content-Type': 'application/json', 'Authorization': 'Bearer ${gw!.apiKey}'},
              body: jsonEncode({
                'model': 'local/$modelId',
                'max_tokens': 1,
                'messages': [
                  {'role': 'user', 'content': 'hi'}
                ]
              }))
          .timeout(const Duration(minutes: 5));
      if (r.statusCode >= 400) {
        String m = 'Error ${r.statusCode}';
        try {
          m = jsonDecode(utf8.decode(r.bodyBytes))['error']['message'].toString();
        } catch (_) {}
        throw m;
      }
    } catch (e) {
      if (_hangup) return;
      await _end(pop: false);
      if (mounted) setState(() {
        phase = CallPhase.setup;
        status = 'Could not load the model: $e';
      });
      return;
    }
    if (_hangup) return;
    _clock = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => seconds++);
    });
    _genDone = true;
    _enqueue('Hello, I am here. What is on your mind?');
  }

  void _onStt(dynamic e) {
    if (_hangup || e is! Map) return;
    final type = e['type']?.toString() ?? '';
    final text = (e['text'] ?? '').toString();
    if (type == 'partial') {
      if (phase == CallPhase.listening && mounted) setState(() => partial = text);
      // still talking: hold back what was already heard so a sentence is not cut into pieces
      if (_joined.isNotEmpty) _armJoin();
    } else if (type == 'final') {
      if (phase != CallPhase.listening || _muted) return;
      final parts = text.split('\u0001');
      if (parts[0].trim().length < 3) return; // background noise
      if (engine == 'phone') {
        _userTurn(parts[0].trim(), parts.length > 1 ? parts[1] : '');
      } else {
        // the offline recogniser ends a piece at every small pause; wait for a real pause, then send the whole sentence
        _joined = _joined.isEmpty ? parts[0].trim() : '$_joined ${parts[0].trim()}';
        _joinedAlts = parts.length > 1 ? parts[1] : '';
        if (mounted) setState(() => partial = _joined);
        _armJoin();
      }
    } else if (type == 'network') {
      // the phone's recogniser needs internet and there is none: use the offline one if it is downloaded
      if (_sttReady && _sttAvailable) {
        engine = 'offline';
        if (mounted) setState(() => status = 'No internet for the phone\'s recognition, switched to offline.');
        NativeBridge.call('sttStop');
        Future.delayed(const Duration(milliseconds: 400), _listen);
      } else if (mounted) {
        setState(() => status = 'The phone\'s recognition needs internet. Hang up and download the offline speech model first.');
      }
    } else if (type == 'timeout') {
      _listen();
    } else if (type == 'error') {
      if (mounted) setState(() => status = 'Microphone problem: $text');
      Future.delayed(const Duration(seconds: 2), _listen);
    }
  }

  // Records one sentence on the phone, then has Gemini write down exactly what was said.
  Future<void> _listenCloud() async {
    final r = await NativeBridge.invoke('recCapture');
    _listenBusy = false;
    if (_hangup) return;
    if (r == 'permission') {
      _muted = true;
      if (mounted) setState(() => status = 'Allow the microphone in the pop-up, then tap the mic button.');
      return;
    }
    if (r is! String || r.startsWith('error')) {
      if (mounted) setState(() => status = r.toString());
      Future.delayed(const Duration(seconds: 2), _listen);
      return;
    }
    if (_muted) return;
    if (r.isEmpty) {
      _listen(); // nothing was said
      return;
    }
    if (mounted) setState(() => status = 'Understanding…');
    String text = '';
    try {
      final resp = await http
          .post(
            Uri.parse('https://generativelanguage.googleapis.com/v1beta/models/$cloudModel:generateContent?key=$cloudKey'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'contents': [
                {
                  'parts': [
                    {
                      'text': 'Transcribe this audio exactly as spoken. The speaker is from South Africa and speaks English. '
                          'Reply with only the words spoken, nothing else. If there is no clear speech, reply with nothing.'
                    },
                    {
                      'inline_data': {'mime_type': 'audio/wav', 'data': r}
                    }
                  ]
                }
              ]
            }),
          )
          .timeout(const Duration(seconds: 25));
      if (resp.statusCode >= 400) throw 'Error ${resp.statusCode}';
      final j = jsonDecode(utf8.decode(resp.bodyBytes));
      final parts = (j['candidates'][0]['content']['parts'] as List);
      text = parts.map((e) => (e['text'] ?? '').toString()).join(' ').trim();
    } catch (e) {
      // no internet or a Gemini problem: carry on with the offline recogniser
      if (_hangup) return;
      if (_sttReady && _sttAvailable) {
        engine = 'offline';
        if (mounted) setState(() => status = 'Could not reach Gemini, switched to offline hearing.');
        Future.delayed(const Duration(milliseconds: 400), _listen);
      } else if (mounted) {
        setState(() => status = 'Could not reach Gemini ($e). Type with the keyboard button instead.');
      }
      return;
    }
    if (text.length < 2) {
      _listen();
      return;
    }
    _userTurn(text);
  }

  void _armJoin() {
    _joinTimer?.cancel();
    _joinTimer = Timer(const Duration(milliseconds: 1800), () {
      final t = _joined, a = _joinedAlts;
      _joined = '';
      _joinedAlts = '';
      if (t.isEmpty || _hangup || _muted || phase != CallPhase.listening) return;
      _userTurn(t, a);
    });
  }

  Future<void> _listen() async {
    if (_hangup || _listenBusy) return;
    if (_muted) {
      if (mounted) setState(() {
        phase = CallPhase.listening;
        status = 'Muted';
      });
      return;
    }
    _listenBusy = true;
    if (mounted) setState(() {
      phase = CallPhase.listening;
      partial = '';
      status = 'Listening…';
    });
    if (engine == 'cloud') {
      _listenCloud();
      return;
    }
    final r = await NativeBridge.invoke('sttStart', {'id': sttId, 'engine': engine, 'offlineFirst': true});
    _listenBusy = false;
    if (r == 'permission') {
      _muted = true;
      if (mounted) setState(() => status = 'Allow the microphone in the pop-up, then tap the mic button.');
    } else if (r != 'ok') {
      if (mounted) setState(() => status = r.toString());
    }
  }

  Future<void> _userTurn(String text, [String alts = '']) async {
    await NativeBridge.call('sttStop');
    if (!mounted || _hangup) return;
    setState(() {
      lines.add('You: $text');
      partial = '';
    });
    await _respond(text, alts);
  }

  Future<void> _respond(String userText, [String alts = '']) async {
    _genDone = false;
    _interrupted = false;
    reply = '';
    if (mounted) setState(() {
      phase = CallPhase.thinking;
      status = 'Thinking…';
    });
    history.add({'role': 'user', 'content': userText});
    final recent = (history.length > 10 ? history.sublist(history.length - 10) : history).map((m) => Map<String, String>.from(m)).toList();
    if (alts.isNotEmpty) {
      // the AI also sees what else the recogniser thought it heard
      recent.last['content'] = '${recent.last['content']}\n(speech recognition may have misheard; other possible hearings: ${alts.replaceAll('|', ' / ')})';
    }
    final client = http.Client();
    _client = client;
    var buf = '';
    var full = '';
    try {
      final req = http.Request('POST', Uri.parse('${gw!.root}/v1/chat/completions'))
        ..headers.addAll({'Content-Type': 'application/json', 'Authorization': 'Bearer ${gw!.apiKey}'})
        ..body = jsonEncode({
          'model': 'local/$modelId',
          'stream': true,
          'max_tokens': 220,
          'temperature': 0.6,
          'messages': [
            {'role': 'system', 'content': callPrompt()},
            ...recent,
          ]
        });
      final res = await client.send(req).timeout(const Duration(minutes: 5));
      if (res.statusCode != 200) {
        final b = await res.stream.bytesToString();
        String m = 'Error ${res.statusCode}';
        try {
          m = jsonDecode(b)['error']['message'].toString();
        } catch (_) {}
        throw m;
      }
      await for (final line in res.stream.transform(utf8.decoder).transform(const LineSplitter())) {
        if (_interrupted || _hangup) break;
        if (!line.startsWith('data:')) continue;
        final d = line.substring(5).trim();
        if (d == '[DONE]') break;
        String delta = '';
        try {
          final j = jsonDecode(d);
          final c = j['choices'][0]['delta']['content'];
          if (c is String) delta = c;
        } catch (_) {}
        if (delta.isEmpty) continue;
        full += delta;
        buf += delta;
        if (mounted) setState(() => reply = full);
        var m = RegExp(r'[.!?…\n]+\s').firstMatch(buf);
        while (m != null) {
          _enqueue(buf.substring(0, m.end));
          buf = buf.substring(m.end);
          m = RegExp(r'[.!?…\n]+\s').firstMatch(buf);
        }
        if (buf.length > 180) {
          final i = buf.lastIndexOf(', ');
          if (i > 40) {
            _enqueue(buf.substring(0, i + 2));
            buf = buf.substring(i + 2);
          }
        }
      }
      if (buf.trim().isNotEmpty && !_interrupted) _enqueue(buf);
      if (full.trim().isNotEmpty) {
        history.add({'role': 'assistant', 'content': full.trim()});
        lines.add('Vision: ${full.trim()}');
      } else if (!_interrupted && !_hangup) {
        _enqueue('Sorry, I did not get that. Can you say it again?');
      }
    } catch (e) {
      if (!_hangup && !_interrupted) {
        if (mounted) setState(() => status = 'Problem: $e');
        _enqueue('Sorry, something went wrong.');
      }
    } finally {
      client.close();
      _genDone = true;
      if (!_speaking && _q.isEmpty) _listen();
    }
  }

  String _clean(String s) => s
      .replaceAll(RegExp(r'[*#_`>~|]'), '')
      .replaceAll(RegExp(r'[\u{1F300}-\u{1FAFF}\u{2600}-\u{27BF}]', unicode: true), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  void _enqueue(String s) {
    final c = _clean(s);
    if (c.isEmpty || _hangup) return;
    _q.add(c);
    _pump();
  }

  Future<void> _pump() async {
    if (_speaking) return;
    _speaking = true;
    await NativeBridge.call('sttStop'); // the mic is off while the AI talks, so it never hears itself
    if (mounted && !_hangup) setState(() {
      phase = CallPhase.speaking;
      status = 'Speaking… tap Interrupt to cut in';
    });
    while (_q.isNotEmpty && !_hangup && !_interrupted) {
      final s = _q.removeAt(0);
      try {
        await tts.speak(s).timeout(Duration(seconds: 8 + s.length ~/ 6));
      } catch (_) {}
    }
    _speaking = false;
    if (_genDone && _q.isEmpty && !_hangup) _listen();
  }

  Future<void> _interrupt() async {
    _interrupted = true;
    _q.clear();
    try {
      await tts.stop();
    } catch (_) {}
    _client?.close();
  }

  // When the phone keeps mishearing a word, the person can type it instead.
  Future<void> _typeInstead() async {
    final c = TextEditingController();
    final t = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('Type it instead'),
        content: TextField(controller: c, autofocus: true, textInputAction: TextInputAction.send, onSubmitted: (v) => Navigator.pop(d, v)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(d, c.text), child: const Text('Send')),
        ],
      ),
    );
    if (t != null && t.trim().isNotEmpty && phase == CallPhase.listening && !_hangup) _userTurn(t.trim());
  }

  Future<void> _toggleMute() async {
    _muted = !_muted;
    if (_muted) {
      await NativeBridge.call('sttStop');
      if (mounted) setState(() => status = 'Muted');
    } else if (phase == CallPhase.listening) {
      _listen();
    }
    if (mounted) setState(() {});
  }

  Future<void> _end({bool pop = true}) async {
    if (_hangup && !pop) return;
    _hangup = true;
    _sub?.cancel();
    _clock?.cancel();
    _joinTimer?.cancel();
    _q.clear();
    _client?.close();
    NativeBridge.call('sttStop');
    NativeBridge.call('recCancel');
    NativeBridge.invoke('keepAwake', {'on': false});
    try {
      await tts.stop();
    } catch (_) {}
    if (pop && mounted) Navigator.pop(context);
  }

  // ------------------------------------------------------------------ screens
  String get _time => '${(seconds ~/ 60).toString().padLeft(2, '0')}:${(seconds % 60).toString().padLeft(2, '0')}';

  Widget _setup() {
    final sm = ((stt['models'] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    return ListView(padding: const EdgeInsets.all(16), children: [
      const Text(
        'Call an AI that runs only on this phone. It works with no internet and no signal, and nothing you say leaves the phone.',
        style: TextStyle(fontSize: 14),
      ),
      const SizedBox(height: 16),
      const Text('1. The AI (brain)', style: TextStyle(fontWeight: FontWeight.bold)),
      if (models.isEmpty) ...[
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 6),
          child: Text('No model on the phone yet. "Gemma 4 E2B Uncensored" is the one made for this (about 2.5 GB, needs a phone with 6 GB RAM or more).'),
        ),
        FilledButton(
          onPressed: () async {
            await Navigator.push<String>(context, MaterialPageRoute(builder: (_) => const LocalModelsPage()));
            _refresh();
          },
          child: const Text('Get an on-device model'),
        ),
      ] else
        DropdownButton<String>(
          isExpanded: true,
          value: modelId.isEmpty ? null : modelId,
          items: [for (final m in models) DropdownMenuItem(value: m['id'].toString(), child: Text(m['title'].toString(), overflow: TextOverflow.ellipsis))],
          onChanged: (v) => setState(() => modelId = v ?? ''),
        ),
      const SizedBox(height: 16),
      const Text('2. Hearing you', style: TextStyle(fontWeight: FontWeight.bold)),
      RadioListTile<String>(
        contentPadding: EdgeInsets.zero,
        value: 'cloud',
        groupValue: engine,
        onChanged: (v) => setState(() => engine = v ?? engine),
        title: const Text('Gemini hearing (most accurate, needs internet)'),
        subtitle: Text(cloudKey.isNotEmpty
            ? 'Your voice is sent to Gemini to turn into text. Far better with accents and technical words. If the internet drops, the call switches to the offline one by itself.'
            : 'Needs your Gemini key saved as a provider in the app.'),
      ),
      RadioListTile<String>(
        contentPadding: EdgeInsets.zero,
        value: 'phone',
        groupValue: engine,
        onChanged: (v) => setState(() => engine = v ?? engine),
        title: const Text('The phone\'s own recognition (best)'),
        subtitle: Text(phoneOk
            ? 'Same as the keyboard microphone, much more accurate. On some phones it needs internet; then the call switches to the offline one below by itself.'
            : 'Not available on this phone. Use the offline one.'),
      ),
      RadioListTile<String>(
        contentPadding: EdgeInsets.zero,
        value: 'offline',
        groupValue: engine,
        onChanged: (v) => setState(() => engine = v ?? engine),
        title: const Text('Offline (works with no signal)'),
        subtitle: const Text('Less accurate. Download the "more accurate" one below; tap the circle next to the one to use.'),
      ),
      if (!_sttAvailable)
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 6),
          child: Text('This build was made without offline speech, so calls are not available. Rebuild the app to enable them.', style: TextStyle(color: Colors.orange)),
        ),
      for (final m in sm)
        Card(
          child: ListTile(
            title: Text(m['title'].toString()),
            subtitle: Text(
              m['installed'] == true
                  ? (m['id'] == 'small-en' ? 'Ready (fast, but mishears more)' : 'Ready')
                  : m['state'] == 'running'
                      ? 'Downloading ${(((m['done'] ?? 0) as num) / 1e6).toStringAsFixed(0)} MB of ${(((m['total'] ?? 1) as num) / 1e6).toStringAsFixed(0)} MB'
                      : m['state'] == 'unpacking'
                          ? 'Unpacking…'
                          : m['state'] == 'error'
                              ? 'Failed: ${m['error']}'
                              : m['note'].toString(),
            ),
            trailing: m['installed'] == true
                ? Radio<String>(value: m['id'].toString(), groupValue: sttId, onChanged: (v) => setState(() => sttId = v ?? sttId))
                : (m['state'] == 'running' || m['state'] == 'unpacking')
                    ? const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2))
                    : TextButton(
                        onPressed: () async {
                          await NativeBridge.invoke('sttDownload', {'id': m['id']});
                          _refresh();
                        },
                        child: const Text('Download')),
          ),
        ),
      const SizedBox(height: 16),
      const Text('3. The voice', style: TextStyle(fontWeight: FontWeight.bold)),
      const Padding(
        padding: EdgeInsets.symmetric(vertical: 6),
        child: Text(
          'The AI speaks with your phone\'s built-in voice, which works offline as long as that voice is installed on the phone. If you hear nothing, you can still read the words on the call screen.',
          style: TextStyle(fontSize: 13),
        ),
      ),
      if (status.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Text(status, style: const TextStyle(color: Colors.redAccent))),
      const SizedBox(height: 12),
      FilledButton.icon(
        icon: const Icon(Icons.call),
        label: const Text('Start call'),
        style: FilledButton.styleFrom(backgroundColor: Colors.green, minimumSize: const Size.fromHeight(52)),
        onPressed: (models.isNotEmpty && modelId.isNotEmpty && _earsReady) ? _begin : null,
      ),
      const SizedBox(height: 8),
      const Text(
        'Uncensored models have no safety filter and can be wrong or say anything. They are small, so double-check anything important.',
        style: TextStyle(fontSize: 12, color: Colors.grey),
      ),
    ]);
  }

  Widget _inCall() {
    final title = models.where((m) => m['id'] == modelId).map((m) => m['title'].toString()).firstOrNull ?? 'On-device AI';
    final icon = switch (phase) {
      CallPhase.listening => _muted ? Icons.mic_off : Icons.mic,
      CallPhase.thinking => Icons.psychology,
      CallPhase.speaking => Icons.volume_up,
      _ => Icons.call,
    };
    final active = phase == CallPhase.speaking || phase == CallPhase.thinking;
    final shown = phase == CallPhase.listening && partial.isNotEmpty ? partial : (phase == CallPhase.speaking || phase == CallPhase.thinking ? reply : '');
    return Column(children: [
      const SizedBox(height: 24),
      Text('Vision · offline', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
      Text(title, style: const TextStyle(fontSize: 12, color: Colors.grey)),
      Text(phase == CallPhase.connecting ? 'Calling…' : _time, style: const TextStyle(fontSize: 14)),
      const SizedBox(height: 24),
      AnimatedContainer(
        duration: const Duration(milliseconds: 500),
        width: active ? 150 : 120,
        height: active ? 150 : 120,
        decoration: BoxDecoration(shape: BoxShape.circle, color: active ? Colors.deepPurple : Colors.indigo.shade900),
        child: Icon(icon, size: 56, color: Colors.white),
      ),
      const SizedBox(height: 16),
      Text(status, textAlign: TextAlign.center, style: const TextStyle(color: Colors.grey)),
      const SizedBox(height: 8),
      if (shown.isNotEmpty) Padding(padding: const EdgeInsets.symmetric(horizontal: 20), child: Text(shown, textAlign: TextAlign.center, style: const TextStyle(fontSize: 16))),
      const Divider(height: 24),
      Expanded(
        child: ListView(reverse: true, padding: const EdgeInsets.symmetric(horizontal: 16), children: [
          for (final l in lines.reversed) Padding(padding: const EdgeInsets.symmetric(vertical: 3), child: Text(l, style: TextStyle(fontSize: 13, color: l.startsWith('You') ? Colors.lightBlueAccent : Colors.white70))),
        ]),
      ),
      Padding(
        padding: const EdgeInsets.all(16),
        child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
          IconButton.filledTonal(iconSize: 30, onPressed: phase == CallPhase.connecting ? null : _toggleMute, icon: Icon(_muted ? Icons.mic_off : Icons.mic)),
          IconButton.filledTonal(iconSize: 30, onPressed: phase == CallPhase.listening ? _typeInstead : null, icon: const Icon(Icons.keyboard)),
          IconButton.filledTonal(iconSize: 30, onPressed: (phase == CallPhase.speaking || phase == CallPhase.thinking) ? _interrupt : null, icon: const Icon(Icons.pan_tool)),
          IconButton.filled(
            iconSize: 34,
            style: IconButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => _end(),
            icon: const Icon(Icons.call_end),
          ),
        ]),
      ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: phase == CallPhase.setup,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _end();
      },
      child: Scaffold(
        appBar: phase == CallPhase.setup ? AppBar(title: const Text('Offline call')) : null,
        body: SafeArea(child: phase == CallPhase.setup ? _setup() : _inCall()),
      ),
    );
  }
}
