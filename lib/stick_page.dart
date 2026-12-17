import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'native_bridge.dart';

// Stick animator: the AI writes stick-figure keyframes (angles), the app plays them,
// and saves an animated SVG (opens in any browser) plus the JSON into the VORAX folder.
const kStickDirs = ['/storage/emulated/0/VORAX/files', '/storage/emulated/0/VORAX'];

const _sys = 'You animate stick figures. Reply with ONLY one JSON object, no words, no code fences. Format:\n'
    '{"seconds":3,"figures":[{"name":"A","color":"#ffffff","frames":[{"t":0,"x":0.3,"y":0.62,"torso":0,"head":0,"la":[20,10],"ra":[-20,-10],"ll":[10,0],"rl":[-10,0]}]}]}\n'
    'Rules: canvas is 0..1 in both directions (y grows downward, ground near 0.85). x,y is the HIP position. All angles are degrees. '
    'Torso: 0 is upright, positive leans right. head: extra head tilt. Limb angles are absolute from straight DOWN, positive swings toward the right of the screen '
    '(180 is straight up). la/ra = left/right arm as [upper arm, forearm]. ll/rl = left/right leg as [thigh, shin]. '
    'Give 6 to 24 keyframes per figure with t in seconds ascending; the app smooths between them. Use real motion: bend knees, swing arms opposite to legs, move the hips up and down. '
    'Optional per figure: "scale" (default 1). Maximum 3 figures, maximum 12 seconds.';

class _Fr {
  double t, x, y, torso, head;
  List<double> la, ra, ll, rl;
  _Fr(this.t, this.x, this.y, this.torso, this.head, this.la, this.ra, this.ll, this.rl);
  static double _n(dynamic v, double d) => v is num ? v.toDouble() : d;
  static List<double> _p(dynamic v, List<double> d) =>
      v is List && v.length >= 2 ? [_n(v[0], d[0]), _n(v[1], d[1])] : d;
  factory _Fr.from(Map j) => _Fr(_n(j['t'], 0), _n(j['x'], 0.5), _n(j['y'], 0.6), _n(j['torso'], 0), _n(j['head'], 0),
      _p(j['la'], [15, 10]), _p(j['ra'], [-15, -10]), _p(j['ll'], [8, 0]), _p(j['rl'], [-8, 0]));
  static double _l(double a, double b, double k) => a + (b - a) * k;
  static List<double> _lp(List<double> a, List<double> b, double k) => [_l(a[0], b[0], k), _l(a[1], b[1], k)];
  static _Fr mix(_Fr a, _Fr b, double k) {
    k = k * k * (3 - 2 * k); // ease in and out
    return _Fr(_l(a.t, b.t, k), _l(a.x, b.x, k), _l(a.y, b.y, k), _l(a.torso, b.torso, k), _l(a.head, b.head, k),
        _lp(a.la, b.la, k), _lp(a.ra, b.ra, k), _lp(a.ll, b.ll, k), _lp(a.rl, b.rl, k));
  }
}

class _Fig {
  String name;
  Color color;
  double scale;
  List<_Fr> frames;
  _Fig(this.name, this.color, this.scale, this.frames);

  _Fr at(double t) {
    if (frames.isEmpty) return _Fr(0, .5, .6, 0, 0, [0, 0], [0, 0], [0, 0], [0, 0]);
    if (t <= frames.first.t) return frames.first;
    if (t >= frames.last.t) return frames.last;
    for (var i = 0; i < frames.length - 1; i++) {
      final a = frames[i], b = frames[i + 1];
      if (t >= a.t && t <= b.t) return _Fr.mix(a, b, b.t == a.t ? 0 : (t - a.t) / (b.t - a.t));
    }
    return frames.last;
  }
}

class _Anim {
  double seconds;
  List<_Fig> figs;
  _Anim(this.seconds, this.figs);

  static Color _col(dynamic v) {
    final s = (v ?? '#ffffff').toString().replaceAll('#', '');
    final n = int.tryParse(s.length == 6 ? s : 'ffffff', radix: 16) ?? 0xffffff;
    return Color(0xFF000000 | n);
  }

  static _Anim parse(String raw) {
    var s = raw.trim();
    final a = s.indexOf('{'), b = s.lastIndexOf('}');
    if (a < 0 || b <= a) throw 'The AI did not send an animation. Try again.';
    s = s.substring(a, b + 1);
    final j = jsonDecode(s) as Map;
    final figs = <_Fig>[];
    for (final f in ((j['figures'] as List?) ?? []).take(3)) {
      final fr = ((f['frames'] as List?) ?? []).whereType<Map>().map(_Fr.from).toList()..sort((x, y) => x.t.compareTo(y.t));
      figs.add(_Fig((f['name'] ?? 'A').toString(), _col(f['color']), _Fr._n(f['scale'], 1).clamp(0.4, 2.0).toDouble(), fr));
    }
    if (figs.isEmpty) throw 'No figures in the animation. Try again.';
    var sec = _Fr._n(j['seconds'], 0);
    for (final f in figs) {
      if (f.frames.isNotEmpty && f.frames.last.t > sec) sec = f.frames.last.t;
    }
    return _Anim(sec.clamp(0.5, 12).toDouble(), figs);
  }

  // every drawn line of one figure at time t: list of [x1,y1,x2,y2] and the head circle [cx,cy,r], in 0..1 units
  static (List<List<double>>, List<double>) pose(_Fig f, double t, double aspect) {
    final p = f.at(t);
    final u = 0.1 * f.scale; // size unit in canvas heights
    Offset d(double deg, double len) {
      final r = deg * math.pi / 180;
      return Offset(math.sin(r) * len, math.cos(r) * len);
    }

    final hip = Offset(p.x * aspect, p.y);
    final tr = p.torso * math.pi / 180;
    final neck = hip + Offset(math.sin(tr) * u * 1.6, -math.cos(tr) * u * 1.6);
    final hr = p.head * math.pi / 180 + tr;
    final headC = neck + Offset(math.sin(hr) * u * 0.55, -math.cos(hr) * u * 0.55);
    final sh = neck + Offset(math.sin(tr) * -u * 0.1, math.cos(tr) * u * 0.1);
    final lines = <List<double>>[];
    void seg(Offset a, Offset b) => lines.add([a.dx, a.dy, b.dx, b.dy]);
    seg(hip, neck);
    for (final arm in [p.la, p.ra]) {
      final e = sh + d(arm[0], u * 1.0);
      final h = e + d(arm[1], u * 0.95);
      seg(sh, e);
      seg(e, h);
    }
    for (final leg in [p.ll, p.rl]) {
      final k = hip + d(leg[0], u * 1.15);
      final fo = k + d(leg[1], u * 1.15);
      seg(hip, k);
      seg(k, fo);
    }
    return (lines, [headC.dx, headC.dy, u * 0.45]);
  }
}

class _Painter extends CustomPainter {
  final _Anim anim;
  final double t;
  _Painter(this.anim, this.t);
  @override
  void paint(Canvas c, Size s) {
    c.drawRect(Offset.zero & s, Paint()..color = const Color(0xFF15151B));
    final ground = Paint()..color = Colors.white12..strokeWidth = 2;
    c.drawLine(Offset(0, s.height * 0.86), Offset(s.width, s.height * 0.86), ground);
    final asp = s.width / s.height;
    for (final f in anim.figs) {
      final (lines, head) = _Anim.pose(f, t, asp);
      final pt = Paint()
        ..color = f.color
        ..strokeWidth = s.height * 0.012
        ..strokeCap = StrokeCap.round
        ..style = PaintingStyle.stroke;
      for (final l in lines) {
        c.drawLine(Offset(l[0] * s.height, l[1] * s.height), Offset(l[2] * s.height, l[3] * s.height), pt);
      }
      c.drawCircle(Offset(head[0] * s.height, head[1] * s.height), head[2] * s.height, pt);
    }
  }

  @override
  bool shouldRepaint(_Painter o) => o.t != t || o.anim != anim;
}

class StickPage extends StatefulWidget {
  const StickPage({super.key});
  @override
  State<StickPage> createState() => _StickPageState();
}

class _StickPageState extends State<StickPage> with SingleTickerProviderStateMixin {
  final ctrl = TextEditingController();
  late final AnimationController clock = AnimationController(vsync: this, duration: const Duration(seconds: 3));
  _Anim? anim;
  String rawJson = '';
  String status = '';
  bool busy = false;
  String folderInfo = '';

  @override
  void initState() {
    super.initState();
    _scan();
  }

  @override
  void dispose() {
    clock.dispose();
    ctrl.dispose();
    super.dispose();
  }

  Future<String?> _dir() async {
    for (final p in kStickDirs) {
      if (await Directory(p).exists()) return p;
    }
    return null;
  }

  Future<void> _scan() async {
    final d = await _dir();
    if (d == null) {
      if (mounted) setState(() => folderInfo = 'The VORAX folder was not found on this phone (or the app has no file access).');
      return;
    }
    final b = StringBuffer('Folder: $d\n');
    try {
      for (final e in Directory(d).listSync()) {
        if (e is Directory) {
          var n = 0;
          try {
            n = e.listSync().length;
          } catch (_) {}
          b.writeln('  ${e.path.split('/').last}: $n items');
        }
      }
    } catch (e) {
      b.writeln('Could not read it: $e');
    }
    if (mounted) setState(() => folderInfo = b.toString().trim());
  }

  Future<void> _make() async {
    final t = ctrl.text.trim();
    if (t.isEmpty || busy) return;
    setState(() {
      busy = true;
      status = 'The AI is animating…';
    });
    try {
      final g = await Gateway.connect();
      if (g == null) throw 'The built-in gateway is not running. Open the OMNILINK dashboard once.';
      final r = await http
          .post(Uri.parse('${g.root}/v1/chat/completions'),
              headers: {'Content-Type': 'application/json', 'Authorization': 'Bearer ${g.apiKey}'},
              body: jsonEncode({
                'model': 'auto',
                'temperature': 0.6,
                'max_tokens': 6000,
                'messages': [
                  {'role': 'system', 'content': _sys},
                  {'role': 'user', 'content': (rawJson.isNotEmpty && anim != null ? 'Current animation:\n$rawJson\n\nChange it like this: ' : 'Animate: ') + t},
                ]
              }))
          .timeout(const Duration(minutes: 3));
      if (r.statusCode >= 400) {
        String m = 'Error ${r.statusCode}';
        try {
          m = jsonDecode(utf8.decode(r.bodyBytes))['error']['message'].toString();
        } catch (_) {}
        throw m;
      }
      final out = (jsonDecode(utf8.decode(r.bodyBytes))['choices'][0]['message']['content'] ?? '').toString();
      final a = _Anim.parse(out);
      rawJson = out.substring(out.indexOf('{'), out.lastIndexOf('}') + 1);
      clock.duration = Duration(milliseconds: (a.seconds * 1000).round());
      setState(() {
        anim = a;
        status = 'Ready: ${a.seconds.toStringAsFixed(1)} s, ${a.figs.length} figure(s). Ask for changes, or save it.';
      });
      clock.repeat();
    } catch (e) {
      setState(() => status = 'Problem: $e');
    }
    if (mounted) setState(() => busy = false);
  }

  String _svg(_Anim a) {
    const h = 540.0, fps = 12;
    final w = 960.0, asp = w / h;
    final n = (a.seconds * fps).ceil();
    final b = StringBuffer('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${w.toInt()} ${h.toInt()}" width="${w.toInt()}" height="${h.toInt()}">\n');
    b.writeln('<rect width="100%" height="100%" fill="#15151b"/><line x1="0" y1="${(h * .86).toInt()}" x2="${w.toInt()}" y2="${(h * .86).toInt()}" stroke="#333" stroke-width="2"/>');
    final dur = n / fps;
    for (var i = 0; i < n; i++) {
      final t = i / fps;
      final begin = '${(i / fps).toStringAsFixed(3)}s';
      b.write('<g visibility="hidden"><set attributeName="visibility" to="visible" begin="$begin;rep.end+$begin" dur="${(1 / fps).toStringAsFixed(3)}s"/>');
      for (final f in a.figs) {
        final (lines, head) = _Anim.pose(f, t, asp);
        final col = '#${(f.color.value & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
        b.write('<g stroke="$col" stroke-width="6" stroke-linecap="round" fill="none">');
        for (final l in lines) {
          b.write('<line x1="${(l[0] * h).toStringAsFixed(1)}" y1="${(l[1] * h).toStringAsFixed(1)}" x2="${(l[2] * h).toStringAsFixed(1)}" y2="${(l[3] * h).toStringAsFixed(1)}"/>');
        }
        b.write('<circle cx="${(head[0] * h).toStringAsFixed(1)}" cy="${(head[1] * h).toStringAsFixed(1)}" r="${(head[2] * h).toStringAsFixed(1)}"/></g>');
      }
      b.writeln('</g>');
    }
    b.writeln('<rect width="0" height="0" visibility="hidden"><animate id="rep" attributeName="x" from="0" to="0" begin="0s;rep.end" dur="${dur.toStringAsFixed(3)}s"/></rect>');
    b.writeln('</svg>');
    return b.toString();
  }

  Future<void> _save() async {
    final a = anim;
    if (a == null) return;
    try {
      final base = await _dir() ?? '/storage/emulated/0/VORAX';
      final dir = Directory('$base/animations');
      await dir.create(recursive: true);
      final stamp = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final slug = ctrl.text.trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '_');
      final name = 'anim_${stamp}_${slug.substring(0, slug.length.clamp(0, 24))}';
      await File('${dir.path}/$name.svg').writeAsString(_svg(a));
      await File('${dir.path}/$name.json').writeAsString(rawJson);
      setState(() => status = 'Saved to ${dir.path}/$name.svg (open it in a browser). The .json next to it is the editable animation.');
    } catch (e) {
      setState(() => status = 'Could not save: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Stick animator'), actions: [
        IconButton(icon: const Icon(Icons.refresh), tooltip: 'Look in the VORAX folder', onPressed: _scan),
      ]),
      body: ListView(padding: const EdgeInsets.all(12), children: [
        AspectRatio(
          aspectRatio: 16 / 9,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: anim == null
                ? const ColoredBox(color: Color(0xFF15151B), child: Center(child: Text('Describe a scene below', style: TextStyle(color: Colors.white54))))
                : AnimatedBuilder(animation: clock, builder: (_, __) => CustomPaint(painter: _Painter(anim!, clock.value * anim!.seconds))),
          ),
        ),
        const SizedBox(height: 8),
        TextField(
          controller: ctrl,
          minLines: 1,
          maxLines: 4,
          decoration: const InputDecoration(hintText: 'e.g. two stickmen fight, one does a roundhouse kick', border: OutlineInputBorder()),
        ),
        const SizedBox(height: 8),
        Row(children: [
          Expanded(child: FilledButton(onPressed: busy ? null : _make, child: Text(anim == null ? 'Animate' : 'Change it'))),
          const SizedBox(width: 8),
          OutlinedButton(onPressed: anim == null ? null : _save, child: const Text('Save')),
          const SizedBox(width: 8),
          OutlinedButton(
            onPressed: rawJson.isEmpty ? null : () => Clipboard.setData(ClipboardData(text: rawJson)),
            child: const Text('Copy'),
          ),
        ]),
        if (busy) const Padding(padding: EdgeInsets.only(top: 8), child: LinearProgressIndicator()),
        if (status.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Text(status, style: const TextStyle(color: Colors.white70))),
        const Divider(height: 28),
        const Text('Your Stick Nodes files', style: TextStyle(fontWeight: FontWeight.bold)),
        const SizedBox(height: 4),
        Text(folderInfo.isEmpty ? 'Looking…' : folderInfo, style: const TextStyle(color: Colors.white60, fontSize: 12)),
      ]),
    );
  }
}
