import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'native_bridge.dart';
import 'playground_page.dart';

// Connect Four for your AIs. Only the models that run on this phone are used, so it never costs a token and works
// with no internet. The app keeps the rules (an AI can never make an illegal move); the AI chooses the move and talks.

const int kCols = 7, kRows = 6;

class GamePage extends StatefulWidget {
  const GamePage({super.key});
  @override
  State<GamePage> createState() => _GamePageState();
}

class _GamePageState extends State<GamePage> {
  // board[row][col]: 0 empty, 1 red, 2 yellow; row 0 is the top
  List<List<int>> board = List.generate(kRows, (_) => List.filled(kCols, 0));
  final List<String> log = [];
  List<Map<String, dynamic>> models = [];
  String modelId = '';
  PgAgent red = kAgents[0], yellow = kAgents[4];
  int turn = 1; // whose move it is
  int winner = 0; // 0 none, 1 red, 2 yellow, 3 draw
  bool running = false, thinking = false, _stop = false;
  Gateway? gw;
  String status = '';

  @override
  void initState() {
    super.initState();
    _models();
  }

  @override
  void dispose() {
    _stop = true;
    super.dispose();
  }

  Future<void> _models() async {
    try {
      gw ??= await Gateway.connect();
      if (gw != null) {
        final d = await gw!.get('/admin/local');
        final all = ((d['models'] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
        models = all.where((m) => m['installed'] == true).toList();
        if (models.isNotEmpty && !models.any((m) => m['id'] == modelId)) modelId = models.first['id'].toString();
      }
    } catch (e) {
      status = 'Could not read the on-device models: $e';
    }
    if (models.isEmpty && status.isEmpty) status = 'No on-device model is downloaded yet. Open On-device models first.';
    if (mounted) setState(() {});
  }

  // ------------------------------------------------------------------ rules
  List<int> _legal() => [for (var c = 0; c < kCols; c++) if (board[0][c] == 0) c];

  int _drop(int col, int who) {
    for (var r = kRows - 1; r >= 0; r--) {
      if (board[r][col] == 0) {
        board[r][col] = who;
        return r;
      }
    }
    return -1;
  }

  bool _wins(int who) {
    const dirs = [
      [0, 1],
      [1, 0],
      [1, 1],
      [1, -1]
    ];
    for (var r = 0; r < kRows; r++) {
      for (var c = 0; c < kCols; c++) {
        for (final d in dirs) {
          var n = 0;
          for (var k = 0; k < 4; k++) {
            final rr = r + d[0] * k, cc = c + d[1] * k;
            if (rr < 0 || rr >= kRows || cc < 0 || cc >= kCols || board[rr][cc] != who) break;
            n++;
          }
          if (n == 4) return true;
        }
      }
    }
    return false;
  }

  // a column where `who` would win right now, or -1
  int _winningCol(int who) {
    for (final c in _legal()) {
      final r = _drop(c, who);
      final w = _wins(who);
      board[r][c] = 0;
      if (w) return c;
    }
    return -1;
  }

  String _boardText() {
    final b = StringBuffer('  1 2 3 4 5 6 7\n');
    for (final row in board) {
      b.writeln('  ${row.map((v) => v == 0 ? '.' : v == 1 ? 'R' : 'Y').join(' ')}');
    }
    return b.toString();
  }

  // ------------------------------------------------------------------ one move
  Future<void> _move() async {
    if (thinking || winner != 0) return;
    setState(() => thinking = true);
    final me = turn, opp = turn == 1 ? 2 : 1;
    final a = me == 1 ? red : yellow;
    final legal = _legal();
    final win = _winningCol(me), block = _winningCol(opp);
    var hint = '';
    if (win >= 0) {
      hint = 'You can WIN right now by playing column ${win + 1}.';
    } else if (block >= 0) {
      hint = 'Your opponent threatens to win in column ${block + 1}. Block it by playing column ${block + 1}.';
    }
    final sys = 'You are ${a.name} playing Connect Four against ${(me == 1 ? yellow : red).name}. ${a.role} ${a.personal} '
        'You play ${me == 1 ? 'R (red)' : 'Y (yellow)'}. Discs fall to the lowest empty place in a column. Four in a row wins.';
    final user = 'Board (columns 1 to 7, top row first, . is empty):\n${_boardText()}\nLegal columns: ${legal.map((c) => c + 1).join(', ')}.\n$hint\n'
        'Reply in exactly this form and nothing else: MOVE: <column number> | SAY: <one short sentence in your own voice>';
    int col = -1;
    String say = '';
    try {
      final g = gw ?? await Gateway.connect();
      gw = g;
      if (g == null) throw 'The built-in gateway is not running.';
      final r = await http
          .post(Uri.parse('${g.root}/v1/chat/completions'),
              headers: {'Content-Type': 'application/json', 'Authorization': 'Bearer ${g.apiKey}'},
              body: jsonEncode({
                'model': 'local/$modelId',
                'temperature': 0.7,
                'max_tokens': 60,
                'messages': [
                  {'role': 'system', 'content': sys},
                  {'role': 'user', 'content': user},
                ]
              }))
          .timeout(const Duration(minutes: 4));
      if (r.statusCode >= 400) throw 'Error ${r.statusCode}';
      final txt = (jsonDecode(utf8.decode(r.bodyBytes))['choices'][0]['message']['content'] ?? '').toString();
      final m = RegExp(r'MOVE:\s*(\d)').firstMatch(txt) ?? RegExp(r'(\d)').firstMatch(txt);
      if (m != null) col = int.parse(m.group(1)!) - 1;
      final s = RegExp(r'SAY:\s*(.+)', dotAll: true).firstMatch(txt);
      if (s != null) say = s.group(1)!.trim().split('\n').first.trim();
    } catch (e) {
      status = 'The model had a problem ($e). The app played for ${a.name}.';
    }
    if (!legal.contains(col)) {
      // never an illegal move: take the winning or blocking column if there is one, otherwise pick the middle-most legal column
      col = win >= 0 ? win : block >= 0 ? block : (legal..sort((x, y) => (x - 3).abs() - (y - 3).abs())).first;
      if (say.isEmpty) say = '...';
    }
    _drop(col, me);
    log.add('${a.name} plays column ${col + 1}${say.isNotEmpty ? ': "$say"' : ''}');
    if (_wins(me)) {
      winner = me;
      log.add('${a.name} wins!');
    } else if (_legal().isEmpty) {
      winner = 3;
      log.add('Draw.');
    } else {
      turn = opp;
    }
    if (mounted) setState(() => thinking = false);
  }

  Future<void> _run() async {
    if (running || modelId.isEmpty) return;
    setState(() {
      running = true;
      _stop = false;
      status = '';
    });
    while (!_stop && mounted && winner == 0) {
      await _move();
      await Future.delayed(const Duration(milliseconds: 500));
    }
    if (mounted) setState(() => running = false);
  }

  void _reset() {
    setState(() {
      board = List.generate(kRows, (_) => List.filled(kCols, 0));
      log.clear();
      turn = 1;
      winner = 0;
      status = '';
    });
  }

  // ------------------------------------------------------------------ screen
  Widget _picker(String label, PgAgent v, ValueChanged<PgAgent> on, Color c) {
    return Expanded(
      child: DropdownButton<String>(
        isExpanded: true,
        value: v.name,
        hint: Text(label),
        items: [for (final a in kAgents) DropdownMenuItem(value: a.name, child: Text(a.name, style: TextStyle(color: a.color)))],
        onChanged: running ? null : (n) => on(kAgents.firstWhere((a) => a.name == n)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final now = turn == 1 ? red : yellow;
    return Scaffold(
      appBar: AppBar(title: const Text('Connect Four · AIs')),
      body: ListView(padding: const EdgeInsets.all(12), children: [
        Row(children: [
          const Icon(Icons.circle, color: Colors.redAccent, size: 18),
          const SizedBox(width: 6),
          _picker('Red', red, (a) => setState(() => red = a), Colors.redAccent),
          const SizedBox(width: 12),
          const Icon(Icons.circle, color: Colors.amber, size: 18),
          const SizedBox(width: 6),
          _picker('Yellow', yellow, (a) => setState(() => yellow = a), Colors.amber),
        ]),
        if (models.isNotEmpty)
          DropdownButton<String>(
            isExpanded: true,
            value: modelId,
            items: [for (final m in models) DropdownMenuItem(value: m['id'].toString(), child: Text('Brain: ${m['name'] ?? m['id']}'))],
            onChanged: running ? null : (v) => setState(() => modelId = v ?? modelId),
          ),
        if (status.isNotEmpty) Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: Text(status, style: const TextStyle(color: Colors.orangeAccent))),
        const SizedBox(height: 8),
        AspectRatio(
          aspectRatio: kCols / kRows,
          child: Container(
            decoration: BoxDecoration(color: const Color(0xFF1E3A8A), borderRadius: BorderRadius.circular(12)),
            padding: const EdgeInsets.all(6),
            child: Column(children: [
              for (var r = 0; r < kRows; r++)
                Expanded(
                  child: Row(children: [
                    for (var c = 0; c < kCols; c++)
                      Expanded(
                        child: Container(
                          margin: const EdgeInsets.all(3),
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: board[r][c] == 0 ? const Color(0xFF0B1220) : board[r][c] == 1 ? Colors.redAccent : Colors.amber,
                          ),
                        ),
                      ),
                  ]),
                ),
            ]),
          ),
        ),
        const SizedBox(height: 10),
        Text(
          winner == 0 ? (thinking ? '${now.name} is thinking…' : '${now.name} to move') : winner == 3 ? 'Draw' : '${(winner == 1 ? red : yellow).name} wins!',
          style: const TextStyle(fontSize: 18),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 8),
        Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          OutlinedButton(onPressed: running || thinking || winner != 0 || modelId.isEmpty ? null : _move, child: const Text('One move')),
          const SizedBox(width: 8),
          if (!running)
            FilledButton(onPressed: winner != 0 || modelId.isEmpty ? null : _run, child: const Text('Play on'))
          else
            FilledButton(onPressed: () => setState(() => _stop = true), child: const Text('Pause')),
          const SizedBox(width: 8),
          OutlinedButton(onPressed: running ? null : _reset, child: const Text('New game')),
        ]),
        const SizedBox(height: 12),
        for (final l in log.reversed.take(30)) Padding(padding: const EdgeInsets.symmetric(vertical: 2), child: Text(l, style: const TextStyle(fontSize: 13))),
      ]),
    );
  }
}
