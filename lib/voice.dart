// One voice box for the whole app. Every screen (chat, call, simulation, playground) speaks through it,
// and every agent has its own voice.
//
// Order of voices: 1) Gemini natural voice (free key, needs internet), 2) the phone's own voice as backup.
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
  DateTime _onlineBlockedUntil = DateTime.fromMillisecondsSinceEpoch(0);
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
  String _key = '';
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
      _key = '';
      final provs = jsonDecode(p.getString('providers') ?? '[]');
      if (provs is List) {
        for (final e in provs) {
          if (e is Map && (e['url'] ?? '').toString().contains('generativelanguage.googleapis.com') && (e['key'] ?? '').toString().trim().isNotEmpty) {
            _key = e['key'].toString().trim();
            break;
          }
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

  bool get hasGeminiKey => _key.isNotEmpty;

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

  Future<void> _speakInner(String text, String who, bool fast, bool interrupt) async {
    if (interrupt) await stop();
    final my = ++_gen;
    await load();
    final clean = cleanText(text);
    if (clean.isEmpty) return;
    lastError = '';
    lastUsedPhone = false;
    final chunks = _split(clean.length > 6000 ? clean.substring(0, 6000) : clean, 800);
    final useOnline = online && _key.isNotEmpty && DateTime.now().isAfter(_onlineBlockedUntil);
    if (!useOnline) {
      lastUsedPhone = true;
      await _phone(clean.length > 3500 ? clean.substring(0, 3500) : clean, who, my);
      return;
    }
    final voice = voiceFor(who);
    Future<Uint8List?> next = _synth(chunks[0], voice, fast);
    for (var i = 0; i < chunks.length; i++) {
      if (my != _gen) return;
      final bytes = await next;
      // start the next chunk while this one plays
      next = (i + 1 < chunks.length) ? _synth(chunks[i + 1], voice, fast) : Future<Uint8List?>.value(null);
      if (my != _gen) return;
      if (bytes == null) {
        // online voice failed: the phone voice reads the rest
        lastUsedPhone = true;
        await _phone(chunks.sublist(i).join(' '), who, my);
        return;
      }
      await _play(bytes, my);
    }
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

  Future<void> _play(Uint8List bytes, int my) async {
    final done = Completer<void>();
    _wait = done;
    final sub = _player.onPlayerComplete.listen((_) {
      if (!done.isCompleted) done.complete();
    });
    try {
      await _player.play(BytesSource(bytes));
      final secs = bytes.length ~/ 48000 + 6;
      await done.future.timeout(Duration(seconds: secs), onTimeout: () {});
    } catch (e) {
      lastError = 'Could not play the audio: $e';
    } finally {
      await sub.cancel();
    }
  }

  // ---------------------------------------------------------------- phone voice (backup)
  List<Map<String, String>>? _voices;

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
      if (_voices == null) {
        final list = <Map<String, String>>[];
        try {
          final vs = await _tts.getVoices;
          for (final v in (vs as List)) {
            final m = Map<String, dynamic>.from(v as Map);
            final n = (m['name'] ?? '').toString();
            final l = (m['locale'] ?? '').toString();
            if (l.toLowerCase().startsWith('en') && !n.contains('network')) list.add({'name': n, 'locale': l});
          }
        } catch (_) {}
        list.sort((a, b) => a['name']!.compareTo(b['name']!));
        _voices = list;
      }
      final vl = _voices!;
      if (vl.isNotEmpty) {
        var h = 0;
        for (final c in who.codeUnits) {
          h = (h * 31 + c) & 0x7fffffff;
        }
        final pick = who == 'vision' ? vl[0] : vl[h % vl.length];
        await _tts.setVoice(pick);
      }
    } catch (_) {}
  }

  Future<void> _phone(String text, String who, int my) async {
    if (my != _gen) return;
    try {
      await _phoneSetup(who);
      if (my != _gen) return;
      await _tts.speak(text).timeout(Duration(seconds: 10 + text.length ~/ 8), onTimeout: () => 0);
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

  // ---------------------------------------------------------------- Gemini natural voice
  Future<Uint8List?> _synth(String text, String voice, bool fast) async {
    final ck = voice + '|' + text;
    final hit = _cache[ck];
    if (hit != null) return hit;
    final secs = fast ? 12 : 40;
    final headers = {'Content-Type': 'application/json', 'x-goog-api-key': _key};
    String err = '';
    // Current API
    try {
      final r = await http
          .post(
            Uri.parse('https://generativelanguage.googleapis.com/v1beta/interactions'),
            headers: headers,
            body: jsonEncode({
              'model': 'gemini-3.8-flash-tts',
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
        if (data != null) return _remember(ck, base64Decode(data));
        err = 'No audio came back.';
      } else {
        err = 'Error ${r.statusCode}.';
        if (r.statusCode == 429) _onlineBlockedUntil = DateTime.now().add(const Duration(seconds: 45));
      }
    } catch (e) {
      err = e.toString();
    }
    if (fast) {
      lastError = err;
      return null;
    }
    // Older API as a backup
    try {
      final r = await http
          .post(
            Uri.parse('https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash-preview-tts:generateContent'),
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
        if (d is String) return _remember(ck, _wav(base64Decode(d)));
      } else if (err.isEmpty) {
        err = 'Error ${r.statusCode}.';
        if (r.statusCode == 429) _onlineBlockedUntil = DateTime.now().add(const Duration(seconds: 45));
      }
    } catch (e) {
      if (err.isEmpty) err = e.toString();
    }
    lastError = err;
    return null;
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
