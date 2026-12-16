// One voice box for the whole app. Every screen (chat, call, simulation, playground) speaks through it,
// and every agent has its own voice.
//
// The voice tree (tried top to bottom, each branch has its own rest timer when it fails or runs out):
//   1) Gemini voice models (each model has its own free quota; each Gemini key in Providers adds more roots)
//   2) Groq Orpheus voice (if a Groq key is in Providers)
//   3) the phone's own voice, which always works
// Each agent gets a different Gemini voice, and a different pitch and speed on the phone voice.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

class VoiceBox {
  VoiceBox._();
  static final VoiceBox I = VoiceBox._();

  // The 30 Gemini voices, with a one-word feel for the picker.
  static const Map<String, String> geminiVoices = {
    'Zephyr': 'bright',
    'Puck': 'upbeat',
    'Charon': 'informative',
    'Kore': 'firm',
    'Fenrir': 'excitable',
    'Leda': 'youthful',
    'Orus': 'firm',
    'Aoede': 'breezy',
    'Callirrhoe': 'easy-going',
    'Autonoe': 'bright',
    'Enceladus': 'breathy',
    'Iapetus': 'clear',
    'Umbriel': 'easy-going',
    'Algieba': 'smooth',
    'Despina': 'smooth',
    'Erinome': 'clear',
    'Algenib': 'gravelly',
    'Rasalgethi': 'informative',
    'Laomedeia': 'upbeat',
    'Achernar': 'soft',
    'Alnilam': 'firm',
    'Schedar': 'even',
    'Gacrux': 'mature',
    'Pulcherrima': 'forward',
    'Achird': 'friendly',
    'Zubenelgenubi': 'casual',
    'Vindemiatrix': 'gentle',
    'Sadachbia': 'lively',
    'Sadaltager': 'knowledgeable',
    'Sulafat': 'warm',
  };

  // Who speaks: the agents, the chat itself, the simulation narrator.
  static const List<String> speakers = ['vision', 'jarvis', 'friday', 'vodyanitsa', 'mariner', 'ultron', 'edith', 'clipbot', 'amv', 'onair', 'narrator'];

  static const Map<String, String> _defaultVoice = {
    'vision': 'Kore',
    'jarvis': 'Charon',
    'friday': 'Aoede',
    'vodyanitsa': 'Gacrux',
    'mariner': 'Orus',
    'ultron': 'Algenib',
    'edith': 'Leda',
    'clipbot': 'Puck',
    'amv': 'Fenrir',
    'onair': 'Sadaltager',
    'narrator': 'Iapetus',
  };

  // Phone-voice backup: pitch and speed per speaker so they still sound different.
  static const Map<String, List<double>> _phoneTone = {
    'vision': [1.0, 1.0],
    'jarvis': [0.85, 0.95],
    'friday': [1.2, 1.05],
    'vodyanitsa': [0.95, 0.9],
    'mariner': [0.8, 0.95],
    'ultron': [0.6, 0.85],
    'edith': [1.35, 1.05],
    'clipbot': [1.25, 1.15],
    'amv': [1.1, 1.2],
    'onair': [0.9, 1.0],
    'narrator': [0.9, 0.95],
  };

  // Simulation characters get a voice from this pool, always the same one for the same name.
  static const List<String> _castPool = [
    'Zephyr', 'Callirrhoe', 'Autonoe', 'Enceladus', 'Umbriel', 'Algieba', 'Despina', 'Erinome', 'Rasalgethi', 'Laomedeia',
    'Achernar', 'Alnilam', 'Schedar', 'Pulcherrima', 'Achird', 'Zubenelgenubi', 'Vindemiatrix', 'Sadachbia', 'Sulafat'
  ];

  final FlutterTts _tts = FlutterTts();
  final AudioPlayer _player = AudioPlayer();
  bool _ttsReady = false;
  Completer<void>? _wait;
  int _gen = 0;
  final Map<String, DateTime> _restUntil = {}; // branch name -> when it may be tried again
  String lastVia = '';
  final Map<String, Uint8List> _cache = {};
  final List<String> _cacheOrder = [];

  // Settings (loaded from the saved preferences; the chat screen can also push its live values with apply()).
  bool online = true;
  String globalGemini = 'Kore';
  double rate = 0.5;
  double pitch = 1.0;
  String engine = '';
  String phoneVoiceName = '';
  String phoneVoiceLocale = '';
  List<String> _geminiKeys = [];
  String _groqKey = '';
  Map<String, String> _map = {};

  bool _live = false; // true once the chat screen has pushed its live settings
  String lastError = '';
  bool lastUsedPhone = false;

  // Agent name found inside any text (a provider name, a model name), otherwise 'vision'.
  static String whoFrom(String hint) {
    final h = hint.toLowerCase();
    for (final s in speakers) {
      if (s != 'vision' && s != 'narrator' && h.contains(s)) return s;
    }
    return 'vision';
  }

  Future<void> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      if (!_live) {
        online = p.getBool('ttsOnline') ?? true;
        globalGemini = p.getString('ttsGeminiVoice') ?? 'Kore';
        rate = p.getDouble('ttsRate') ?? 0.5;
        pitch = p.getDouble('ttsPitch') ?? 1.0;
        engine = p.getString('ttsEngine') ?? '';
        phoneVoiceName = p.getString('ttsVoiceName') ?? '';
        phoneVoiceLocale = p.getString('ttsVoiceLocale') ?? '';
      }
      final raw = p.getString('voice_map_v1');
      _map = {};
      if (raw != null && raw.isNotEmpty) {
        final j = jsonDecode(raw);
        if (j is Map) j.forEach((k, v) => _map[k.toString()] = v.toString());
      }
      _geminiKeys = [];
      _groqKey = '';
      final provs = jsonDecode(p.getString('providers') ?? '[]');
      if (provs is List) {
        for (final e in provs) {
          if (e is! Map) continue;
          final url = (e['url'] ?? '').toString();
          final k = (e['key'] ?? '').toString().trim();
          if (k.isEmpty) continue;
          if (url.contains('generativelanguage.googleapis.com') && !_geminiKeys.contains(k)) _geminiKeys.add(k);
          if (url.contains('api.groq.com') && _groqKey.isEmpty) _groqKey = k;
        }
      }
    } catch (_) {}
  }

  // The chat screen pushes its live (maybe not yet saved) settings.
  void apply({required bool onlineOn, required String gemini, required double speed, required double tone, required String ttsEngine, required String phoneName, required String phoneLocale}) {
    _live = true;
    online = onlineOn;
    globalGemini = gemini;
    rate = speed;
    pitch = tone;
    engine = ttsEngine;
    phoneVoiceName = phoneName;
    phoneVoiceLocale = phoneLocale;
  }

  bool get hasGeminiKey => _geminiKeys.isNotEmpty || _groqKey.isNotEmpty;

  String voiceFor(String who) {
    if (who.startsWith('cast:')) {
      final name = who.substring(5).toLowerCase();
      var h = 0;
      for (final c in name.codeUnits) {
        h = (h * 31 + c) & 0x7fffffff;
      }
      return _castPool[h % _castPool.length];
    }
    final saved = _map[who];
    if (saved != null && geminiVoices.containsKey(saved)) return saved;
    if (who == 'vision') return geminiVoices.containsKey(globalGemini) ? globalGemini : 'Kore';
    return _defaultVoice[who] ?? 'Kore';
  }

  Future<void> setVoice(String who, String voice) async {
    _map[who] = voice;
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString('voice_map_v1', jsonEncode(_map));
    } catch (_) {}
  }

  Future<void> resetVoices() async {
    _map = {};
    try {
      final p = await SharedPreferences.getInstance();
      await p.remove('voice_map_v1');
    } catch (_) {}
  }

  String cleanText(String t) {
    return t
        .replaceAll(RegExp(r'```[\s\S]*?```'), ' code block. ')
        .replaceAll(RegExp(r'^@@@.*$', multiLine: true), ' ')
        .replaceAll(RegExp(r'[*#`_>\[\]|]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  Future<void> stop() async {
    _gen++;
    final w = _wait;
    if (w != null && !w.isCompleted) w.complete();
    _queue.clear();
    try {
      await _player.stop();
    } catch (_) {}
    try {
      await _tts.stop();
    } catch (_) {}
  }

  // Speaks and returns when the voice has finished (or was stopped). fast: the call screen, which must not wait long for the online voice.
  Future<void> speak(String text, {String who = 'vision', bool fast = false}) async {
    await _speakInner(text, who, fast, true);
  }

  static const int maxChars = 100000; // the most that is read in one go
  static const int maxOnlineChunks = 12; // about 9,000 characters read by the online voice; the phone voice reads the rest, so the free quota is not used up

  Future<void> _speakInner(String text, String who, bool fast, bool interrupt) async {
    if (interrupt) await stop();
    final my = ++_gen;
    await load();
    final clean = cleanText(text);
    if (clean.isEmpty) return;
    lastError = '';
    lastUsedPhone = false;
    final chunks = _split(clean.length > maxChars ? clean.substring(0, maxChars) : clean, 800);
    final useOnline = online && hasGeminiKey;
    if (!useOnline) {
      lastUsedPhone = true;
      lastVia = 'phone';
      await _phone(clean.length > maxChars ? clean.substring(0, maxChars) : clean, who, my);
      return;
    }
    final voice = voiceFor(who);
    Future<Uint8List?> next = _synth(chunks[0], who, voice, fast);
    for (var i = 0; i < chunks.length; i++) {
      if (my != _gen) return;
      if (i >= maxOnlineChunks) {
        lastUsedPhone = true;
        lastVia = 'phone';
        await _phone(chunks.sublist(i).join(' '), who, my);
        return;
      }
      final bytes = await next;
      // start the next chunk while this one plays
      next = (i + 1 < chunks.length && i + 1 < maxOnlineChunks) ? _synth(chunks[i + 1], who, voice, fast) : Future<Uint8List?>.value(null);
      if (my != _gen) return;
      if (bytes == null || _tooShort(bytes, chunks[i])) {
        // online voice failed, or sent audio that stops early: the phone voice reads from here to the end
        if (bytes != null) lastError = 'The online voice stopped early.';
        lastUsedPhone = true;
        lastVia = 'phone';
        await _phone(chunks.sublist(i).join(' '), who, my);
        return;
      }
      final ok = await _play(bytes, my);
      if (!ok && my == _gen) {
        lastUsedPhone = true;
        lastVia = 'phone';
        await _phone(chunks.sublist(i).join(' '), who, my);
        return;
      }
    }
  }

  // True when a clip is much shorter than the words it should be saying (the online voice sometimes stops in the middle).
  bool _tooShort(Uint8List b, String text) {
    try {
      if (text.length < 200 || b.length < 100) return false;
      if (b[0] == 0x52 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x46) {
        final byteRate = ByteData.sublistView(b).getUint32(28, Endian.little);
        if (byteRate > 4000) return (b.length - 44) / byteRate < text.length / 30;
      }
    } catch (_) {}
    return false;
  }

  List<String> _split(String t, int max) {
    final out = <String>[];
    var rest = t;
    while (rest.length > max) {
      var cut = rest.lastIndexOf(RegExp(r'[.!?] '), max);
      if (cut < max ~/ 3) cut = rest.lastIndexOf(' ', max);
      if (cut < 1) cut = max;
      out.add(rest.substring(0, cut + 1).trim());
      rest = rest.substring(cut + 1).trim();
    }
    if (rest.isNotEmpty) out.add(rest);
    return out;
  }

  Future<bool> _play(Uint8List bytes, int my) async {
    final done = Completer<void>();
    _wait = done;
    final sub = _player.onPlayerComplete.listen((_) {
      if (!done.isCompleted) done.complete();
    });
    try {
      await _player.play(BytesSource(bytes));
      await done.future.timeout(Duration(seconds: _secsFor(bytes)), onTimeout: () {});
      return true;
    } catch (e) {
      lastError = 'Could not play the audio: $e';
      return false;
    } finally {
      await sub.cancel();
    }
  }

  // How long a WAV clip lasts, read from its own header (so slower or different formats are not cut off early), plus some spare time.
  int _secsFor(Uint8List b) {
    try {
      if (b.length > 44 && b[0] == 0x52 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x46) {
        final byteRate = ByteData.sublistView(b).getUint32(28, Endian.little);
        if (byteRate > 4000) return (b.length / byteRate * 1.3).ceil() + 10;
      }
    } catch (_) {}
    return (b.length / 24000).ceil() + 15; // unknown format: assume it could be slow
  }

  // ---------------------------------------------------------------- phone voice (backup)
  Future<void> _phoneSetup(String who) async {
    if (!_ttsReady) {
      try {
        await _tts.awaitSpeakCompletion(true);
      } catch (_) {}
      _ttsReady = true;
    }
    try {
      if (engine.isNotEmpty) await _tts.setEngine(engine);
      final tone = _phoneTone[who] ?? [1.0, 1.0];
      final isCast = who.startsWith('cast:');
      var pitchMul = tone[0];
      var rateMul = tone[1];
      if (isCast) {
        var h = 0;
        for (final c in who.codeUnits) {
          h = (h * 31 + c) & 0x7fffffff;
        }
        pitchMul = 0.75 + (h % 7) * 0.1;
        rateMul = 0.95 + ((h ~/ 7) % 4) * 0.05;
      }
      await _tts.setPitch((pitch * pitchMul).clamp(0.5, 2.0).toDouble());
      await _tts.setSpeechRate((rate * rateMul).clamp(0.2, 1.0).toDouble());
      // Several English voices on the phone: pick a different one per speaker (the saved one is for the chat itself).
      if (who == 'vision' && phoneVoiceName.isNotEmpty) {
        await _tts.setVoice({'name': phoneVoiceName, 'locale': phoneVoiceLocale});
        return;
      }
      // No voice switching here: a voice that is not installed on the phone would stay silent. Pitch and speed make the agents differ.
    } catch (_) {}
  }

  Future<void> _phone(String text, String who, int my) async {
    if (my != _gen) return;
    try {
      await _phoneSetup(who);
      if (my != _gen) return;
      // Android's speech engine refuses very long text, so a long reply is read in pieces, one after the other.
      for (final piece in _split(text, 1500)) {
        if (my != _gen) return;
        await _tts.speak(piece).timeout(Duration(seconds: 20 + piece.length ~/ 4), onTimeout: () => 0);
      }
    } catch (_) {}
  }

  // ---------------------------------------------------------------- one after the other (playground)
  final List<List<String>> _queue = [];
  bool _running = false;

  // Adds a line to the reading list; it is read after the lines before it.
  void enqueue(String text, String who) {
    _queue.add([text, who]);
    if (!_running) _run();
  }

  Future<void> _run() async {
    _running = true;
    try {
      while (_queue.isNotEmpty) {
        final item = _queue.removeAt(0);
        await _speakInner(item[0], item[1], false, false);
      }
    } finally {
      _running = false;
    }
  }

  // ---------------------------------------------------------------- the online voice tree
  // Groq has six English voices; each speaker gets one.
  static const Map<String, String> _groqVoice = {
    'vision': 'hannah',
    'jarvis': 'austin',
    'friday': 'autumn',
    'vodyanitsa': 'diana',
    'mariner': 'troy',
    'ultron': 'troy',
    'edith': 'hannah',
    'clipbot': 'daniel',
    'amv': 'daniel',
    'onair': 'austin',
    'narrator': 'daniel',
  };
  static const List<String> _geminiModels = ['gemini-3.8-flash-tts', 'gemini-3.8-flash-lite-tts', 'gemini-3.1-flash-tts-preview', 'gemini-2.5-flash-preview-tts'];

  bool _resting(String branch) {
    final t = _restUntil[branch];
    return t != null && DateTime.now().isBefore(t);
  }

  void _rest(String branch, int status) {
    // 429 = out of quota for now; 401/403/404 = this branch is not set up for the key; anything else = short pause
    final secs = status == 429 ? 90 : ((status == 401 || status == 403 || status == 404) ? 600 : 20);
    _restUntil[branch] = DateTime.now().add(Duration(seconds: secs));
  }

  Future<Uint8List?> _synth(String text, String who, String voice, bool fast) async {
    final ck = voice + '|' + text;
    final hit = _cache[ck];
    if (hit != null) {
      lastVia = 'gemini (saved clip)';
      return hit;
    }
    // one chunk gets at most 30 seconds across all the online voices, then the phone voice takes over (12 on calls)
    final deadline = DateTime.now().add(Duration(seconds: fast ? 12 : 30));
    int secs() => deadline.difference(DateTime.now()).inSeconds.clamp(4, 20).toInt();
    bool late() => DateTime.now().isAfter(deadline);
    var tried = 0;
    var errs = <String>[];
    // Branch 1: Gemini, every key, every voice model
    for (var ki = 0; ki < _geminiKeys.length; ki++) {
      for (final model in _geminiModels) {
        if (late() || (fast && tried >= 2)) break;
        final branch = 'gemini:$ki:$model';
        if (_resting(branch)) continue;
        tried++;
        final r = await _gemini(_geminiKeys[ki], model, text, voice, secs());
        if (r.bytes != null) {
          lastVia = 'gemini ${model.replaceFirst('gemini-', '')}${ki > 0 ? ' (key ${ki + 1})' : ''}';
          return _remember(ck, r.bytes!);
        }
        errs.add('$model ${r.err}');
        _rest(branch, r.status);
      }
    }
    // Branch 2: Groq Orpheus
    if (_groqKey.isNotEmpty && !_resting('groq') && !late() && !(fast && tried >= 2)) {
      tried++;
      final r = await _groq(text, _groqVoice[who] ?? 'hannah', secs());
      if (r.bytes != null) {
        lastVia = 'groq orpheus';
        return r.bytes;
      }
      errs.add('groq ${r.err}');
      _rest('groq', r.status);
    }
    lastError = errs.isEmpty ? 'Every online voice is resting.' : errs.take(3).join(' | ');
    return null;
  }

  Future<_Clip> _gemini(String key, String model, String text, String voice, int secs) async {
    final headers = {'Content-Type': 'application/json', 'x-goog-api-key': key};
    try {
      if (model.startsWith('gemini-2.5')) {
        // older API shape
        final r = await http
            .post(
              Uri.parse('https://generativelanguage.googleapis.com/v1beta/models/$model:generateContent'),
              headers: headers,
              body: jsonEncode({
                'contents': [
                  {
                    'parts': [
                      {'text': text}
                    ]
                  }
                ],
                'generationConfig': {
                  'responseModalities': ['AUDIO'],
                  'speechConfig': {
                    'voiceConfig': {
                      'prebuiltVoiceConfig': {'voiceName': voice}
                    }
                  }
                },
              }),
            )
            .timeout(Duration(seconds: secs));
        if (r.statusCode == 200) {
          final j = jsonDecode(utf8.decode(r.bodyBytes));
          final d = j['candidates'][0]['content']['parts'][0]['inlineData']['data'];
          if (d is String) return _Clip(_wav(base64Decode(d)), 200, '');
          return _Clip(null, 200, 'no audio');
        }
        return _Clip(null, r.statusCode, 'error ${r.statusCode}');
      }
      final r = await http
          .post(
            Uri.parse('https://generativelanguage.googleapis.com/v1beta/interactions'),
            headers: headers,
            body: jsonEncode({
              'model': model,
              'input': [
                {
                  'type': 'user_input',
                  'content': [
                    {'type': 'text', 'text': text}
                  ]
                }
              ],
              'response_format': {'type': 'audio'},
              'generation_config': {
                'speech_config': [
                  {'voice': voice}
                ]
              },
            }),
          )
          .timeout(Duration(seconds: secs));
      if (r.statusCode == 200) {
        final j = jsonDecode(utf8.decode(r.bodyBytes));
        String? data;
        for (final st in ((j['steps'] ?? []) as List)) {
          for (final c in ((st['content'] ?? []) as List)) {
            if (c is Map && c['data'] is String) data = c['data'] as String;
          }
        }
        if (data != null) return _Clip(base64Decode(data), 200, '');
        return _Clip(null, 200, 'no audio');
      }
      return _Clip(null, r.statusCode, 'error ${r.statusCode}');
    } catch (e) {
      return _Clip(null, 0, 'failed');
    }
  }

  // Groq takes 200 characters at a time, so a long piece is cut up, fetched together, and joined into one clip.
  Future<_Clip> _groq(String text, String voice, int secs) async {
    try {
      final parts = _split(text, 190);
      if (parts.length > 5) parts.removeRange(5, parts.length);
      final results = await Future.wait(parts.map((p) async {
        final r = await http
            .post(
              Uri.parse('https://api.groq.com/openai/v1/audio/speech'),
              headers: {'Content-Type': 'application/json', 'Authorization': 'Bearer $_groqKey'},
              body: jsonEncode({'model': 'canopylabs/orpheus-v1-english', 'input': p, 'voice': voice, 'response_format': 'wav'}),
            )
            .timeout(Duration(seconds: secs));
        return r;
      }));
      for (final r in results) {
        if (r.statusCode != 200) return _Clip(null, r.statusCode, 'error ${r.statusCode}');
      }
      final joined = _joinWav([for (final r in results) r.bodyBytes]);
      if (joined == null) return _Clip(null, 200, 'bad audio');
      return _Clip(joined, 200, '');
    } catch (e) {
      return _Clip(null, 0, 'failed');
    }
  }

  // Joins WAV clips of the same format into one.
  Uint8List? _joinWav(List<Uint8List> clips) {
    int dataAt(Uint8List b) {
      for (var i = 12; i + 8 <= b.length; i++) {
        if (b[i] == 0x64 && b[i + 1] == 0x61 && b[i + 2] == 0x74 && b[i + 3] == 0x61) return i + 8;
      }
      return -1;
    }

    if (clips.isEmpty) return null;
    final first = clips[0];
    final f = dataAt(first);
    if (f < 0) return null;
    if (clips.length == 1) return first;
    final pcm = <int>[...first.sublist(f)];
    for (var k = 1; k < clips.length; k++) {
      final d = dataAt(clips[k]);
      if (d < 0) return null;
      pcm.addAll(clips[k].sublist(d));
    }
    final out = Uint8List.fromList([...first.sublist(0, f), ...pcm]);
    final bd = ByteData.view(out.buffer);
    bd.setUint32(4, out.length - 8, Endian.little);
    bd.setUint32(f - 4, pcm.length, Endian.little);
    return out;
  }

  Uint8List _remember(String key, Uint8List b) {
    _cache[key] = b;
    _cacheOrder.add(key);
    while (_cacheOrder.length > 14) {
      _cache.remove(_cacheOrder.removeAt(0));
    }
    return b;
  }

  Uint8List _wav(Uint8List pcm) {
    final h = ByteData(44);
    void str(int o, String v) {
      for (var i = 0; i < v.length; i++) {
        h.setUint8(o + i, v.codeUnitAt(i));
      }
    }

    str(0, 'RIFF');
    h.setUint32(4, 36 + pcm.length, Endian.little);
    str(8, 'WAVE');
    str(12, 'fmt ');
    h.setUint32(16, 16, Endian.little);
    h.setUint16(20, 1, Endian.little);
    h.setUint16(22, 1, Endian.little);
    h.setUint32(24, 24000, Endian.little);
    h.setUint32(28, 48000, Endian.little);
    h.setUint16(32, 2, Endian.little);
    h.setUint16(34, 16, Endian.little);
    str(36, 'data');
    h.setUint32(40, pcm.length, Endian.little);
    return Uint8List.fromList([...h.buffer.asUint8List(), ...pcm]);
  }
}

class _Clip {
  final Uint8List? bytes;
  final int status;
  final String err;
  _Clip(this.bytes, this.status, this.err);
}
