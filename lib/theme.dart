import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

// A look = colours + a painted animated background. The app can change its look by itself,
// a bit like Windows Spotlight, but it changes the colours of the whole app too.
class Look {
  final String name;
  final List<Color> bg;
  final Color accent, glow;
  final int style; // 1 grid, 2 stars, 3 orb, 4 waves, 5 core
  const Look(this.name, this.bg, this.accent, this.glow, this.style);
}

const kLooks = <Look>[
  Look('Neon Aura', [Color(0xFF0A0418), Color(0xFF1B0B3A), Color(0xFF0A0418)], Color(0xFFB06CFF), Color(0xFF7A3CFF), 3),
  Look('System Blue', [Color(0xFF020A1F), Color(0xFF06205A), Color(0xFF020A1F)], Color(0xFF3DA5FF), Color(0xFF1766FF), 1),
  Look('Quantum Violet', [Color(0xFF12062B), Color(0xFF3A1478), Color(0xFF0B0418)], Color(0xFFC38BFF), Color(0xFF8A2BE2), 2),
  Look('Deep Ocean', [Color(0xFF01101C), Color(0xFF03304D), Color(0xFF010A12)], Color(0xFF29D3FF), Color(0xFF0A84C6), 4),
  Look('Core Teal', [Color(0xFF020807), Color(0xFF06241F), Color(0xFF020807)], Color(0xFF4DFFD2), Color(0xFF12B58F), 5),
  Look('Ember', [Color(0xFF140603), Color(0xFF3A1206), Color(0xFF0B0302)], Color(0xFFFF8A4C), Color(0xFFE0471B), 2),
  Look('Planet Earth', [Color(0xFF050A18), Color(0xFF0E2148), Color(0xFF040712)], Color(0xFF6FB7FF), Color(0xFF2F6BFF), 3),
  Look('Rose Nebula', [Color(0xFF14040F), Color(0xFF3B0F33), Color(0xFF0B0309)], Color(0xFFFF7AD9), Color(0xFFC02C9A), 2),
  Look('Midnight Grid', [Color(0xFF05060F), Color(0xFF14183A), Color(0xFF05060F)], Color(0xFF8C9CFF), Color(0xFF4A5BFF), 1),
  Look('Aurora Waves', [Color(0xFF03130F), Color(0xFF0B3A33), Color(0xFF020B09)], Color(0xFF5CFFB0), Color(0xFF1FBF7A), 4),
];

class Themer extends ChangeNotifier {
  static final Themer I = Themer();
  int idx = 0;
  bool auto = true, glass = true, motion = true;
  int everyMin = 60; // 0 = every time the app opens
  DateTime last = DateTime.now();
  Timer? _t;

  Look get look => kLooks[idx % kLooks.length];

  Future<void> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      final s = p.getString('look_v1');
      if (s != null) {
        final j = jsonDecode(s) as Map;
        idx = (j['idx'] is num) ? (j['idx'] as num).toInt() % kLooks.length : 0;
        auto = j['auto'] != false;
        glass = j['glass'] != false;
        motion = j['motion'] != false;
        everyMin = (j['every'] is num) ? (j['every'] as num).toInt() : 60;
        last = DateTime.fromMillisecondsSinceEpoch((j['last'] is num) ? (j['last'] as num).toInt() : 0);
      } else {
        idx = math.Random().nextInt(kLooks.length);
      }
    } catch (_) {}
    if (auto && (everyMin == 0 || DateTime.now().difference(last).inMinutes >= everyMin)) _shuffle(save: false);
    _t?.cancel();
    _t = Timer.periodic(const Duration(minutes: 1), (_) {
      if (auto && everyMin > 0 && DateTime.now().difference(last).inMinutes >= everyMin) shuffle();
    });
  }

  void _shuffle({bool save = true}) {
    final r = math.Random();
    var n = idx;
    for (var k = 0; k < 20 && n == idx; k++) {
      n = r.nextInt(kLooks.length);
    }
    idx = n;
    last = DateTime.now();
    if (save) {
      _save();
      notifyListeners();
    }
  }

  void shuffle() => _shuffle();

  void pick(int i) {
    idx = i % kLooks.length;
    last = DateTime.now();
    _save();
    notifyListeners();
  }

  void update({bool? a, bool? g, bool? m, int? every}) {
    if (a != null) auto = a;
    if (g != null) glass = g;
    if (m != null) motion = m;
    if (every != null) everyMin = every;
    _save();
    notifyListeners();
  }

  Future<void> _save() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString('look_v1', jsonEncode({'idx': idx, 'auto': auto, 'glass': glass, 'motion': motion, 'every': everyMin, 'last': last.millisecondsSinceEpoch}));
    } catch (_) {}
  }

  ThemeData theme() {
    final l = look;
    final base = ThemeData.dark(useMaterial3: true);
    return base.copyWith(
      colorScheme: ColorScheme.fromSeed(seedColor: l.accent, brightness: Brightness.dark).copyWith(primary: l.accent),
      scaffoldBackgroundColor: glass ? Colors.transparent : l.bg[0],
      appBarTheme: AppBarTheme(
        backgroundColor: glass ? Colors.black.withOpacity(0.28) : l.bg[0],
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
    );
  }
}

class _BgPainter extends CustomPainter {
  final Look look;
  final Animation<double> t;
  _BgPainter(this.look, this.t) : super(repaint: t);

  @override
  void paint(Canvas c, Size s) {
    final w = s.width, h = s.height, v = t.value;
    final r = Offset.zero & s;
    c.drawRect(
      r,
      Paint()..shader = LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: look.bg).createShader(r),
    );
    // slow drifting glows
    for (var i = 0; i < 3; i++) {
      final a = 2 * math.pi * (v + i / 3);
      final ctr = Offset(w * (0.5 + 0.38 * math.sin(a + i)), h * (0.35 + 0.28 * math.cos(a * 0.8 + i * 2)));
      final rad = w * (0.75 + 0.1 * i);
      c.drawCircle(
        ctr,
        rad,
        Paint()..shader = RadialGradient(colors: [look.glow.withOpacity(0.30 - i * 0.05), look.glow.withOpacity(0)]).createShader(Rect.fromCircle(center: ctr, radius: rad)),
      );
    }
    final line = Paint()
      ..color = look.accent.withOpacity(0.10)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    switch (look.style) {
      case 1: // grid with a scanning line
        for (var x = 0.0; x < w; x += 44) {
          c.drawLine(Offset(x, 0), Offset(x, h), line);
        }
        for (var y = 0.0; y < h; y += 44) {
          c.drawLine(Offset(0, y), Offset(w, y), line);
        }
        c.drawRect(Rect.fromLTWH(0, h * v - 30, w, 60), Paint()..shader = LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [look.accent.withOpacity(0), look.accent.withOpacity(0.10), look.accent.withOpacity(0)]).createShader(Rect.fromLTWH(0, h * v - 30, w, 60)));
        break;
      case 2: // twinkling stars
        final rnd = math.Random(7);
        for (var i = 0; i < 80; i++) {
          final x = rnd.nextDouble() * w, y = rnd.nextDouble() * h, ph = rnd.nextDouble() * 6.28;
          final al = 0.25 + 0.55 * (0.5 + 0.5 * math.sin(2 * math.pi * v * 6 + ph));
          c.drawCircle(Offset(x, y), 0.6 + rnd.nextDouble() * 1.4, Paint()..color = Colors.white.withOpacity(al * 0.8));
        }
        break;
      case 3: // glowing orb with rings
        final ctr = Offset(w / 2, h * 0.30);
        final rad = w * 0.26;
        c.drawCircle(ctr, rad * 1.5, Paint()..shader = RadialGradient(colors: [look.accent.withOpacity(0.35), look.accent.withOpacity(0)]).createShader(Rect.fromCircle(center: ctr, radius: rad * 1.5)));
        c.drawCircle(ctr, rad, Paint()..shader = RadialGradient(center: const Alignment(-0.3, -0.4), colors: [Colors.white.withOpacity(0.55), look.accent.withOpacity(0.55), look.glow.withOpacity(0.15)]).createShader(Rect.fromCircle(center: ctr, radius: rad)));
        for (var i = 1; i <= 3; i++) {
          final pulse = 0.5 + 0.5 * math.sin(2 * math.pi * (v * 4 + i / 3));
          c.drawCircle(ctr, rad * (1.2 + i * 0.28), Paint()..color = look.accent.withOpacity(0.05 + 0.12 * pulse)..style = PaintingStyle.stroke..strokeWidth = 1.5);
        }
        break;
      case 4: // flowing waves
        for (var k = 0; k < 6; k++) {
          final path = Path();
          for (var x = 0.0; x <= w; x += 8) {
            final y = h * (0.55 + k * 0.06) + 18 * math.sin(x / w * 6.28 * (1.2 + k * 0.2) + 2 * math.pi * v * (k.isEven ? 3 : -3));
            x == 0 ? path.moveTo(x, y) : path.lineTo(x, y);
          }
          c.drawPath(path, Paint()..color = look.accent.withOpacity(0.10 + 0.02 * k)..style = PaintingStyle.stroke..strokeWidth = 1.6);
        }
        break;
      case 5: // a core with fibres
        final ctr = Offset(w / 2, h * 0.38);
        final rnd = math.Random(3);
        for (var i = 0; i < 48; i++) {
          final ang = rnd.nextDouble() * 6.28 + v * 0.6;
          final len = w * (0.25 + 0.30 * rnd.nextDouble()) * (0.85 + 0.15 * math.sin(2 * math.pi * v * 5 + i));
          final p2 = ctr + Offset(math.cos(ang), math.sin(ang)) * len;
          c.drawLine(ctr + Offset(math.cos(ang), math.sin(ang)) * 24, p2, line..color = look.accent.withOpacity(0.16));
          c.drawCircle(p2, 2.2, Paint()..color = look.accent.withOpacity(0.55));
        }
        c.drawCircle(ctr, 26, Paint()..color = look.accent.withOpacity(0.35));
        break;
    }
    // darken a little so text stays readable
    c.drawRect(r, Paint()..color = Colors.black.withOpacity(0.28));
  }

  @override
  bool shouldRepaint(_BgPainter o) => o.look != look;
}

class LookBackground extends StatefulWidget {
  const LookBackground({super.key});
  @override
  State<LookBackground> createState() => _LookBackgroundState();
}

class _LookBackgroundState extends State<LookBackground> with SingleTickerProviderStateMixin {
  late final AnimationController ctl = AnimationController(vsync: this, duration: const Duration(seconds: 120));

  @override
  void initState() {
    super.initState();
    Themer.I.addListener(_sync);
    _motion();
  }

  void _motion() {
    if (Themer.I.motion && Themer.I.glass) {
      if (!ctl.isAnimating) ctl.repeat();
    } else {
      ctl.stop();
    }
  }

  void _sync() {
    _motion();
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    Themer.I.removeListener(_sync);
    ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!Themer.I.glass) return const SizedBox.shrink();
    final l = Themer.I.look;
    return Positioned.fill(
      child: IgnorePointer(
        child: RepaintBoundary(
          child: AnimatedSwitcher(
            duration: const Duration(seconds: 2),
            child: SizedBox.expand(key: ValueKey(l.name), child: CustomPaint(painter: _BgPainter(l, ctl))),
          ),
        ),
      ),
    );
  }
}

class LookPage extends StatefulWidget {
  const LookPage({super.key});
  @override
  State<LookPage> createState() => _LookPageState();
}

class _LookPageState extends State<LookPage> {
  @override
  void initState() {
    super.initState();
    Themer.I.addListener(_r);
  }

  void _r() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    Themer.I.removeListener(_r);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = Themer.I;
    return Scaffold(
      appBar: AppBar(title: const Text('Look and background')),
      body: ListView(padding: const EdgeInsets.all(12), children: [
        SwitchListTile(
          title: const Text('Change the look by itself'),
          subtitle: const Text('Colours and background both change, a bit like Windows Spotlight.'),
          value: t.auto,
          onChanged: (v) => t.update(a: v),
        ),
        if (t.auto)
          ListTile(
            title: const Text('How often'),
            trailing: DropdownButton<int>(
              value: const [0, 15, 60, 360, 1440].contains(t.everyMin) ? t.everyMin : 60,
              items: const [
                DropdownMenuItem(value: 0, child: Text('Each time I open the app')),
                DropdownMenuItem(value: 15, child: Text('Every 15 minutes')),
                DropdownMenuItem(value: 60, child: Text('Every hour')),
                DropdownMenuItem(value: 360, child: Text('Every 6 hours')),
                DropdownMenuItem(value: 1440, child: Text('Every day')),
              ],
              onChanged: (v) => t.update(every: v),
            ),
          ),
        SwitchListTile(title: const Text('Show it behind the chats'), subtitle: const Text('Off = plain dark screens in the look\'s colour.'), value: t.glass, onChanged: (v) => t.update(g: v)),
        SwitchListTile(title: const Text('Gentle movement'), subtitle: const Text('Turn off to save battery.'), value: t.motion, onChanged: (v) => t.update(m: v)),
        Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: FilledButton.tonal(onPressed: t.shuffle, child: const Text('Surprise me now'))),
        const SizedBox(height: 8),
        const Text('Pick one (this turns auto-change off)', style: TextStyle(color: Colors.white70)),
        const SizedBox(height: 8),
        GridView.count(
          crossAxisCount: 2,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 10,
          crossAxisSpacing: 10,
          childAspectRatio: 0.9,
          children: [
            for (var i = 0; i < kLooks.length; i++)
              GestureDetector(
                onTap: () {
                  t.update(a: false);
                  t.pick(i);
                },
                child: Stack(children: [
                  Positioned.fill(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(14),
                      child: CustomPaint(painter: _BgPainter(kLooks[i], const AlwaysStoppedAnimation<double>(0.3))),
                    ),
                  ),
                  Positioned.fill(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: i == t.idx ? kLooks[i].accent : Colors.white12, width: i == t.idx ? 2.5 : 1),
                      ),
                    ),
                  ),
                  Positioned(left: 10, bottom: 8, child: Text(kLooks[i].name, style: const TextStyle(fontWeight: FontWeight.bold))),
                  if (i == t.idx) Positioned(right: 8, top: 8, child: Icon(Icons.check_circle, color: kLooks[i].accent)),
                ]),
              ),
          ],
        ),
      ]),
    );
  }
}
