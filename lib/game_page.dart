import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'native_bridge.dart';
import 'playground_page.dart';

// AI board games. Every AI move comes from a model that runs ON THIS PHONE, so it costs no tokens and works offline.
// The app keeps the rules: an AI can only ever choose from the legal moves, and you can sit on either side yourself.

final Random _rnd = Random();

abstract class Game {
  String get title;
  String get rules;
  List<String> get sides; // names of the two sides, e.g. Red / Yellow
  List<Color> get colors;
  int turn = 0; // 0 or 1
  int winner = -1; // -1 playing, 0 or 1 won, 2 draw
  List<String> legal();
  void apply(String m);
  String text();
  String hint(List<String> moves) => '';
  String? guess(List<String> moves) => null; // a sensible fallback move if the model fails
  String label(String m) => m;
  Widget view(void Function(String) play, bool humanTurn, VoidCallback refresh);
}

Widget _grid(int rows, int cols, Widget Function(int r, int c) cell, {double ratio = 1}) {
  return AspectRatio(
    aspectRatio: ratio * cols / rows,
    child: Column(children: [
      for (var r = 0; r < rows; r++)
        Expanded(child: Row(children: [for (var c = 0; c < cols; c++) Expanded(child: cell(r, c))])),
    ]),
  );
}

// =============================================================== Connect Four
class ConnectFour extends Game {
  static const rows = 6, cols = 7;
  List<List<int>> b = List.generate(rows, (_) => List.filled(cols, 0));
  @override
  String get title => 'Connect Four';
  @override
  String get rules => 'Discs fall to the lowest empty place in a column. Four in a row (across, down or diagonal) wins.';
  @override
  List<String> get sides => ['Red', 'Yellow'];
  @override
  List<Color> get colors => [Colors.redAccent, Colors.amber];

  @override
  List<String> legal() => [for (var c = 0; c < cols; c++) if (b[0][c] == 0) '${c + 1}'];

  int _drop(int c, int who) {
    for (var r = rows - 1; r >= 0; r--) {
      if (b[r][c] == 0) {
        b[r][c] = who;
        return r;
      }
    }
    return -1;
  }

  bool _wins(int who) {
    for (var r = 0; r < rows; r++) {
      for (var c = 0; c < cols; c++) {
        for (final d in const [
          [0, 1],
          [1, 0],
          [1, 1],
          [1, -1]
        ]) {
          var n = 0;
          for (var k = 0; k < 4; k++) {
            final rr = r + d[0] * k, cc = c + d[1] * k;
            if (rr < 0 || rr >= rows || cc < 0 || cc >= cols || b[rr][cc] != who) break;
            n++;
          }
          if (n == 4) return true;
        }
      }
    }
    return false;
  }

  int _winCol(int who) {
    for (final m in legal()) {
      final c = int.parse(m) - 1;
      final r = _drop(c, who);
      final w = _wins(who);
      b[r][c] = 0;
      if (w) return c + 1;
    }
    return -1;
  }

  @override
  void apply(String m) {
    final c = int.parse(m) - 1;
    _drop(c, turn + 1);
    if (_wins(turn + 1)) {
      winner = turn;
    } else if (legal().isEmpty) {
      winner = 2;
    } else {
      turn = 1 - turn;
    }
  }

  @override
  String text() {
    final s = StringBuffer('Columns 1 to 7, top row first. R = red, Y = yellow, . = empty\n');
    for (final row in b) {
      s.writeln(row.map((v) => v == 0 ? '.' : v == 1 ? 'R' : 'Y').join(' '));
    }
    return s.toString();
  }

  @override
  String hint(List<String> moves) {
    final w = _winCol(turn + 1);
    if (w > 0) return 'You can WIN now by playing column $w.';
    final k = _winCol(2 - turn);
    if (k > 0) return 'Your opponent threatens to win in column $k. Block it by playing column $k.';
    return '';
  }

  @override
  String? guess(List<String> moves) {
    final w = _winCol(turn + 1);
    if (w > 0) return '$w';
    final k = _winCol(2 - turn);
    if (k > 0) return '$k';
    final m = List<String>.from(moves)..sort((x, y) => (int.parse(x) - 4).abs() - (int.parse(y) - 4).abs());
    return m.first;
  }

  @override
  Widget view(void Function(String) play, bool humanTurn, VoidCallback refresh) {
    final lg = legal();
    return AspectRatio(
      aspectRatio: cols / rows,
      child: Container(
        decoration: BoxDecoration(color: const Color(0xFF1E3A8A), borderRadius: BorderRadius.circular(12)),
        padding: const EdgeInsets.all(6),
        child: Row(children: [
          for (var c = 0; c < cols; c++)
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: humanTurn && lg.contains('${c + 1}') ? () => play('${c + 1}') : null,
                child: Column(children: [
                  for (var r = 0; r < rows; r++)
                    Expanded(
                      child: Container(
                        margin: const EdgeInsets.all(3),
                        decoration: BoxDecoration(shape: BoxShape.circle, color: b[r][c] == 0 ? const Color(0xFF0B1220) : colors[b[r][c] - 1]),
                      ),
                    ),
                ]),
              ),
            ),
        ]),
      ),
    );
  }
}

// =============================================================== Tic-tac-toe
class TicTacToe extends Game {
  List<int> b = List.filled(9, 0);
  static const lines = [
    [0, 1, 2], [3, 4, 5], [6, 7, 8], [0, 3, 6], [1, 4, 7], [2, 5, 8], [0, 4, 8], [2, 4, 6]
  ];
  @override
  String get title => 'Tic-tac-toe';
  @override
  String get rules => 'Take turns placing your mark on a numbered square. Three in a row wins.';
  @override
  List<String> get sides => ['X', 'O'];
  @override
  List<Color> get colors => [Colors.lightBlueAccent, Colors.pinkAccent];

  @override
  List<String> legal() => [for (var i = 0; i < 9; i++) if (b[i] == 0) '${i + 1}'];

  bool _won(int who) => lines.any((l) => l.every((i) => b[i] == who));

  int _winSq(int who) {
    for (final m in legal()) {
      final i = int.parse(m) - 1;
      b[i] = who;
      final w = _won(who);
      b[i] = 0;
      if (w) return i + 1;
    }
    return -1;
  }

  @override
  void apply(String m) {
    b[int.parse(m) - 1] = turn + 1;
    if (_won(turn + 1)) {
      winner = turn;
    } else if (legal().isEmpty) {
      winner = 2;
    } else {
      turn = 1 - turn;
    }
  }

  @override
  String text() {
    final s = StringBuffer('Squares are numbered 1 to 9 (left to right, top to bottom). X and O are marks, a number is an empty square.\n');
    for (var r = 0; r < 3; r++) {
      s.writeln([for (var c = 0; c < 3; c++) b[r * 3 + c] == 0 ? '${r * 3 + c + 1}' : b[r * 3 + c] == 1 ? 'X' : 'O'].join(' '));
    }
    return s.toString();
  }

  @override
  String hint(List<String> moves) {
    final w = _winSq(turn + 1);
    if (w > 0) return 'You can WIN now by playing square $w.';
    final k = _winSq(2 - turn);
    if (k > 0) return 'Your opponent threatens to win at square $k. Block it by playing square $k.';
    return '';
  }

  @override
  String? guess(List<String> moves) {
    final w = _winSq(turn + 1);
    if (w > 0) return '$w';
    final k = _winSq(2 - turn);
    if (k > 0) return '$k';
    for (final pref in const ['5', '1', '3', '7', '9']) {
      if (moves.contains(pref)) return pref;
    }
    return moves.first;
  }

  @override
  Widget view(void Function(String) play, bool humanTurn, VoidCallback refresh) {
    return Center(
      child: SizedBox(
        width: 300,
        child: _grid(3, 3, (r, c) {
          final i = r * 3 + c;
          return GestureDetector(
            onTap: humanTurn && b[i] == 0 ? () => play('${i + 1}') : null,
            child: Container(
              margin: const EdgeInsets.all(4),
              decoration: BoxDecoration(color: const Color(0xFF22222A), borderRadius: BorderRadius.circular(10)),
              child: Center(
                child: Text(b[i] == 0 ? '' : b[i] == 1 ? 'X' : 'O',
                    style: TextStyle(fontSize: 44, fontWeight: FontWeight.bold, color: b[i] == 0 ? Colors.white : colors[b[i] - 1])),
              ),
            ),
          );
        }),
      ),
    );
  }
}

// =============================================================== shared helpers for 8x8 games
String _sq(int r, int c) => '${String.fromCharCode(97 + c)}${8 - r}';
List<int> _rc(String s) => [8 - int.parse(s.substring(1, 2)), s.codeUnitAt(0) - 97];

// =============================================================== Checkers (American rules)
class Checkers extends Game {
  // r/R = red man/king (starts at the bottom, moves up), w/W = white man/king (starts at the top, moves down)
  List<List<String>> b = List.generate(8, (r) => List.generate(8, (c) => (r + c) % 2 == 1 ? (r < 3 ? 'w' : r > 4 ? 'r' : '.') : '.'));
  int? forcedR, forcedC; // a piece that must keep jumping
  String? sel;
  @override
  String get title => 'Checkers';
  @override
  String get rules => 'Pieces move one step diagonally forward, kings both ways. You must jump when you can (shown as x). Jump again if possible. Reach the far side to become a king. No moves left = you lose.';
  @override
  List<String> get sides => ['Red', 'White'];
  @override
  List<Color> get colors => [Colors.redAccent, Colors.white];

  bool _mine(String p, int who) => who == 0 ? (p == 'r' || p == 'R') : (p == 'w' || p == 'W');

  List<String> _movesFor(int r, int c, int who, bool jumpsOnly) {
    final p = b[r][c];
    final out = <String>[];
    final king = p == 'R' || p == 'W';
    final fwd = who == 0 ? -1 : 1;
    for (final dr in king ? [-1, 1] : [fwd]) {
      for (final dc in const [-1, 1]) {
        final r1 = r + dr, c1 = c + dc, r2 = r + 2 * dr, c2 = c + 2 * dc;
        if (r1 < 0 || r1 > 7 || c1 < 0 || c1 > 7) continue;
        if (!jumpsOnly && b[r1][c1] == '.') out.add('${_sq(r, c)}-${_sq(r1, c1)}');
        if (r2 >= 0 && r2 <= 7 && c2 >= 0 && c2 <= 7 && b[r1][c1] != '.' && !_mine(b[r1][c1], who) && b[r2][c2] == '.') {
          out.add('${_sq(r, c)}x${_sq(r2, c2)}');
        }
      }
    }
    return out;
  }

  @override
  List<String> legal() {
    if (forcedR != null) return _movesFor(forcedR!, forcedC!, turn, true);
    final jumps = <String>[], steps = <String>[];
    for (var r = 0; r < 8; r++) {
      for (var c = 0; c < 8; c++) {
        if (_mine(b[r][c], turn)) {
          for (final m in _movesFor(r, c, turn, false)) {
            (m.contains('x') ? jumps : steps).add(m);
          }
        }
      }
    }
    return jumps.isNotEmpty ? jumps : steps;
  }

  @override
  void apply(String m) {
    final jump = m.contains('x');
    final f = _rc(m.substring(0, 2)), t = _rc(m.substring(3, 5));
    var p = b[f[0]][f[1]];
    b[f[0]][f[1]] = '.';
    if (jump) b[(f[0] + t[0]) ~/ 2][(f[1] + t[1]) ~/ 2] = '.';
    var crowned = false;
    if (p == 'r' && t[0] == 0) {
      p = 'R';
      crowned = true;
    }
    if (p == 'w' && t[0] == 7) {
      p = 'W';
      crowned = true;
    }
    b[t[0]][t[1]] = p;
    forcedR = null;
    forcedC = null;
    sel = null;
    if (jump && !crowned && _movesFor(t[0], t[1], turn, true).isNotEmpty) {
      forcedR = t[0];
      forcedC = t[1];
      return; // same player keeps going
    }
    turn = 1 - turn;
    if (legal().isEmpty) winner = 1 - turn;
  }

  @override
  String text() {
    final s = StringBuffer('Squares a1 to h8 (a-h across, 1-8 up). r = red man, R = red king, w = white man, W = white king. Red moves up the board.\n');
    for (var r = 0; r < 8; r++) {
      s.writeln('${8 - r} ${b[r].join(' ')}');
    }
    s.writeln('  a b c d e f g h');
    return s.toString();
  }

  @override
  String hint(List<String> moves) => moves.any((m) => m.contains('x')) ? 'You must jump (a move with x).' : '';

  @override
  String? guess(List<String> moves) {
    final j = moves.where((m) => m.contains('x')).toList();
    return (j.isNotEmpty ? j : moves)[_rnd.nextInt((j.isNotEmpty ? j : moves).length)];
  }

  @override
  Widget view(void Function(String) play, bool humanTurn, VoidCallback refresh) {
    final lg = legal();
    return Center(
      child: SizedBox(
        width: 340,
        child: _grid(8, 8, (r, c) {
          final dark = (r + c) % 2 == 1;
          final p = b[r][c];
          final here = _sq(r, c);
          final target = sel != null && lg.any((m) => m.startsWith(sel!) && m.endsWith(here));
          return GestureDetector(
            onTap: !humanTurn
                ? null
                : () {
                    if (target) {
                      final m = lg.firstWhere((m) => m.startsWith(sel!) && m.endsWith(here));
                      play(m);
                    } else if (_mine(p, turn) && lg.any((m) => m.startsWith(here))) {
                      sel = here;
                      refresh();
                    }
                  },
            child: Container(
              color: here == sel ? Colors.green.shade700 : target ? Colors.green.shade900 : dark ? const Color(0xFF6D4C41) : const Color(0xFFD7CCC8),
              child: p == '.'
                  ? null
                  : Center(
                      child: Container(
                        margin: const EdgeInsets.all(4),
                        decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: (p == 'r' || p == 'R') ? Colors.redAccent : Colors.white,
                            border: Border.all(color: Colors.black54, width: 2)),
                        child: (p == 'R' || p == 'W') ? Center(child: Icon(Icons.star, size: 16, color: p == 'R' ? Colors.white : Colors.black87)) : null,
                      ),
                    ),
            ),
          );
        }),
      ),
    );
  }
}

// =============================================================== Chess (simplified: no castling, no en passant, pawns become queens)
class Chess extends Game {
  late List<List<String>> b;
  int plies = 0;
  String? sel;
  Chess() {
    const back = 'rnbqkbnr';
    b = List.generate(8, (r) {
      if (r == 0) return back.split('');
      if (r == 1) return List.filled(8, 'p');
      if (r == 6) return List.filled(8, 'P');
      if (r == 7) return back.toUpperCase().split('');
      return List.filled(8, '.');
    });
  }
  @override
  String get title => 'Chess (simplified)';
  @override
  String get rules => 'Normal chess moves, with check and checkmate. No castling and no en passant. A pawn reaching the last rank becomes a queen.';
  @override
  List<String> get sides => ['White', 'Black'];
  @override
  List<Color> get colors => [Colors.white, Colors.blueGrey];

  bool _white(String p) => p != '.' && p == p.toUpperCase();
  bool _own(String p, int who) => p != '.' && (who == 0 ? _white(p) : !_white(p));
  bool _on(int r, int c) => r >= 0 && r < 8 && c >= 0 && c < 8;

  // squares a piece could move to ignoring check
  List<List<int>> _pseudo(List<List<String>> bd, int r, int c) {
    final p = bd[r][c], low = p.toLowerCase(), who = _white(p) ? 0 : 1;
    final out = <List<int>>[];
    void ray(List<List<int>> dirs) {
      for (final d in dirs) {
        var rr = r + d[0], cc = c + d[1];
        while (_on(rr, cc)) {
          if (bd[rr][cc] == '.') {
            out.add([rr, cc]);
          } else {
            if (!_own(bd[rr][cc], who)) out.add([rr, cc]);
            break;
          }
          rr += d[0];
          cc += d[1];
        }
      }
    }

    void jump(List<List<int>> ds) {
      for (final d in ds) {
        final rr = r + d[0], cc = c + d[1];
        if (_on(rr, cc) && !_own(bd[rr][cc], who)) out.add([rr, cc]);
      }
    }

    const diag = [[1, 1], [1, -1], [-1, 1], [-1, -1]], orth = [[1, 0], [-1, 0], [0, 1], [0, -1]];
    if (low == 'p') {
      final dr = who == 0 ? -1 : 1, start = who == 0 ? 6 : 1;
      if (_on(r + dr, c) && bd[r + dr][c] == '.') {
        out.add([r + dr, c]);
        if (r == start && bd[r + 2 * dr][c] == '.') out.add([r + 2 * dr, c]);
      }
      for (final dc in const [-1, 1]) {
        final rr = r + dr, cc = c + dc;
        if (_on(rr, cc) && bd[rr][cc] != '.' && !_own(bd[rr][cc], who)) out.add([rr, cc]);
      }
    } else if (low == 'n') {
      jump(const [[2, 1], [2, -1], [-2, 1], [-2, -1], [1, 2], [1, -2], [-1, 2], [-1, -2]]);
    } else if (low == 'b') {
      ray(diag);
    } else if (low == 'r') {
      ray(orth);
    } else if (low == 'q') {
      ray(diag);
      ray(orth);
    } else if (low == 'k') {
      jump([...diag, ...orth]);
    }
    return out;
  }

  bool _inCheck(List<List<String>> bd, int who) {
    final king = who == 0 ? 'K' : 'k';
    var kr = -1, kc = -1;
    for (var r = 0; r < 8; r++) {
      for (var c = 0; c < 8; c++) {
        if (bd[r][c] == king) {
          kr = r;
          kc = c;
        }
      }
    }
    if (kr < 0) return true;
    for (var r = 0; r < 8; r++) {
      for (var c = 0; c < 8; c++) {
        if (_own(bd[r][c], 1 - who)) {
          for (final m in _pseudo(bd, r, c)) {
            if (m[0] == kr && m[1] == kc) return true;
          }
        }
      }
    }
    return false;
  }

  List<List<String>> _after(int fr, int fc, int tr, int tc) {
    final n = [for (final row in b) List<String>.from(row)];
    var p = n[fr][fc];
    if (p == 'P' && tr == 0) p = 'Q';
    if (p == 'p' && tr == 7) p = 'q';
    n[tr][tc] = p;
    n[fr][fc] = '.';
    return n;
  }

  @override
  List<String> legal() {
    final out = <String>[];
    for (var r = 0; r < 8; r++) {
      for (var c = 0; c < 8; c++) {
        if (_own(b[r][c], turn)) {
          for (final m in _pseudo(b, r, c)) {
            if (!_inCheck(_after(r, c, m[0], m[1]), turn)) out.add('${_sq(r, c)}${_sq(m[0], m[1])}');
          }
        }
      }
    }
    return out;
  }

  @override
  void apply(String m) {
    final f = _rc(m.substring(0, 2)), t = _rc(m.substring(2, 4));
    b = _after(f[0], f[1], t[0], t[1]);
    sel = null;
    plies++;
    turn = 1 - turn;
    if (legal().isEmpty) {
      winner = _inCheck(b, turn) ? 1 - turn : 2;
    } else if (plies >= 240) {
      winner = 2;
    }
  }

  @override
  String text() {
    final s = StringBuffer('Squares a1 to h8. Capitals are White (moving up the board), lower case is Black. K king, Q queen, R rook, B bishop, N knight, P pawn.\n');
    for (var r = 0; r < 8; r++) {
      s.writeln('${8 - r} ${b[r].join(' ')}');
    }
    s.writeln('  a b c d e f g h');
    return s.toString();
  }

  @override
  String hint(List<String> moves) => _inCheck(b, turn) ? 'You are in check: you must get out of it.' : '';

  @override
  String? guess(List<String> moves) {
    // prefer the capture of the most valuable piece, otherwise a random legal move
    const val = {'p': 1, 'n': 3, 'b': 3, 'r': 5, 'q': 9, 'k': 0};
    String? best;
    var bv = 0;
    for (final m in moves) {
      final t = _rc(m.substring(2, 4));
      final v = val[b[t[0]][t[1]].toLowerCase()] ?? 0;
      if (v > bv) {
        bv = v;
        best = m;
      }
    }
    return best ?? moves[_rnd.nextInt(moves.length)];
  }

  static const glyph = {
    'K': '♔', 'Q': '♕', 'R': '♖', 'B': '♗', 'N': '♘', 'P': '♙',
    'k': '♚', 'q': '♛', 'r': '♜', 'b': '♝', 'n': '♞', 'p': '♟'
  };

  @override
  Widget view(void Function(String) play, bool humanTurn, VoidCallback refresh) {
    final lg = legal();
    return Center(
      child: SizedBox(
        width: 340,
        child: _grid(8, 8, (r, c) {
          final here = _sq(r, c);
          final p = b[r][c];
          final target = sel != null && lg.contains('$sel$here');
          final light = (r + c) % 2 == 0;
          return GestureDetector(
            onTap: !humanTurn
                ? null
                : () {
                    if (target) {
                      play('$sel$here');
                    } else if (_own(p, turn) && lg.any((m) => m.startsWith(here))) {
                      sel = here;
                      refresh();
                    }
                  },
            child: Container(
              color: here == sel ? Colors.green.shade600 : target ? Colors.green.shade800 : light ? const Color(0xFFEEEED2) : const Color(0xFF769656),
              child: Center(
                child: Text(p == '.' ? (target ? '•' : '') : glyph[p] ?? '', style: TextStyle(fontSize: 26, color: _white(p) ? Colors.white : Colors.black, shadows: const [Shadow(color: Colors.black87, blurRadius: 3)])),
              ),
            ),
          );
        }),
      ),
    );
  }
}

// =============================================================== Ludo (short two-player version)
class Ludo extends Game {
  static const loop = 28; // cells on the shared ring
  List<List<int>> pos = [List.filled(4, 0), List.filled(4, 0)]; // 0 = in the yard, 1..27 = on the ring, 28 = home
  int dice = _rnd.nextInt(6) + 1;
  @override
  String get title => 'Ludo (short)';
  @override
  String get rules => 'Roll a 6 to bring a token out of the yard. Move one token the number rolled. Landing on an opponent token sends it back to the yard. Get all 4 tokens home (28) first. A 6 gives another roll.';
  @override
  List<String> get sides => ['Blue', 'Green'];
  @override
  List<Color> get colors => [Colors.lightBlueAccent, Colors.greenAccent];

  int _abs(int who, int p) => (14 * who + p - 1) % loop;

  @override
  List<String> legal() {
    final out = <String>[];
    for (var i = 0; i < 4; i++) {
      final p = pos[turn][i];
      if (p == 0 && dice == 6) out.add('${i + 1}');
      if (p >= 1 && p < 28 && p + dice <= 28) out.add('${i + 1}');
    }
    return out.isEmpty ? ['pass'] : out;
  }

  @override
  void apply(String m) {
    var again = false;
    if (m != 'pass') {
      final i = int.parse(m) - 1;
      final p = pos[turn][i];
      final np = p == 0 ? 1 : p + dice;
      pos[turn][i] = np;
      if (np >= 1 && np <= 27) {
        final a = _abs(turn, np);
        for (var j = 0; j < 4; j++) {
          final q = pos[1 - turn][j];
          if (q >= 1 && q <= 27 && _abs(1 - turn, q) == a) pos[1 - turn][j] = 0;
        }
      }
      if (pos[turn].every((x) => x == 28)) {
        winner = turn;
        return;
      }
      again = dice == 6;
    }
    if (!again) turn = 1 - turn;
    dice = _rnd.nextInt(6) + 1;
  }

  @override
  String text() {
    String line(int who) => List.generate(4, (i) => 'token ${i + 1} at ${pos[who][i]}').join(', ');
    return 'Position 0 = yard, 1 to 27 = on the ring, 28 = home.\nYour tokens: ${line(turn)}\nOpponent tokens: ${line(1 - turn)}\nYou rolled a $dice.';
  }

  @override
  String hint(List<String> moves) {
    for (final m in moves) {
      if (m == 'pass') continue;
      final i = int.parse(m) - 1;
      final p = pos[turn][i];
      final np = p == 0 ? 1 : p + dice;
      if (np == 28) return 'Token $m can reach home now.';
      if (np <= 27) {
        final a = _abs(turn, np);
        for (var j = 0; j < 4; j++) {
          final q = pos[1 - turn][j];
          if (q >= 1 && q <= 27 && _abs(1 - turn, q) == a) return 'Token $m would capture an opponent token.';
        }
      }
    }
    return '';
  }

  @override
  String? guess(List<String> moves) {
    if (moves.length == 1) return moves.first;
    // push the token that is furthest along but not yet home
    var best = moves.first, bp = -1;
    for (final m in moves) {
      final p = pos[turn][int.parse(m) - 1];
      if (p > bp) {
        bp = p;
        best = m;
      }
    }
    return best;
  }

  @override
  String label(String m) => m == 'pass' ? 'passes (no move with a $dice)' : 'moves token $m with a $dice';

  @override
  Widget view(void Function(String) play, bool humanTurn, VoidCallback refresh) {
    final lg = legal();
    Widget side(int who) {
      return Row(children: [
        SizedBox(width: 60, child: Text(sides[who], style: TextStyle(color: colors[who]))),
        for (var i = 0; i < 4; i++)
          Expanded(
            child: GestureDetector(
              onTap: humanTurn && turn == who && lg.contains('${i + 1}') ? () => play('${i + 1}') : null,
              child: Container(
                margin: const EdgeInsets.all(3),
                padding: const EdgeInsets.symmetric(vertical: 10),
                decoration: BoxDecoration(
                    color: const Color(0xFF22222A),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: humanTurn && turn == who && lg.contains('${i + 1}') ? colors[who] : Colors.transparent, width: 2)),
                child: Column(children: [
                  Text('${i + 1}', style: TextStyle(color: colors[who], fontWeight: FontWeight.bold)),
                  Text(pos[who][i] == 0 ? 'yard' : pos[who][i] == 28 ? 'HOME' : '${pos[who][i]}', style: const TextStyle(fontSize: 12)),
                ]),
              ),
            ),
          ),
      ]);
    }

    // the ring: 28 cells, tokens shown as coloured dots
    final cells = <Widget>[];
    for (var k = 0; k < loop; k++) {
      final dots = <Widget>[];
      for (var who = 0; who < 2; who++) {
        for (var i = 0; i < 4; i++) {
          final p = pos[who][i];
          if (p >= 1 && p <= 27 && _abs(who, p) == k) dots.add(Icon(Icons.circle, size: 10, color: colors[who]));
        }
      }
      cells.add(Container(
        width: 36,
        height: 30,
        margin: const EdgeInsets.all(2),
        decoration: BoxDecoration(color: const Color(0xFF22222A), borderRadius: BorderRadius.circular(6), border: Border.all(color: k == 0 ? colors[0] : k == 14 ? colors[1] : Colors.white12)),
        child: Wrap(alignment: WrapAlignment.center, children: dots),
      ));
    }
    return Column(children: [
      Text('Dice: $dice   (${sides[turn]} to roll and move)', style: const TextStyle(fontSize: 18)),
      const SizedBox(height: 8),
      Wrap(alignment: WrapAlignment.center, children: cells),
      const SizedBox(height: 8),
      side(0),
      side(1),
      if (humanTurn && lg.length == 1 && lg.first == 'pass')
        Padding(padding: const EdgeInsets.only(top: 8), child: FilledButton(onPressed: () => play('pass'), child: const Text('No move: pass'))),
    ]);
  }
}

// =============================================================== the screen
Game _make(String name) {
  switch (name) {
    case 'Tic-tac-toe':
      return TicTacToe();
    case 'Checkers':
      return Checkers();
    case 'Chess (simplified)':
      return Chess();
    case 'Ludo (short)':
      return Ludo();
    default:
      return ConnectFour();
  }
}

const List<String> kGameNames = ['Connect Four', 'Tic-tac-toe', 'Checkers', 'Chess (simplified)', 'Ludo (short)'];

class GamePage extends StatefulWidget {
  const GamePage({super.key});
  @override
  State<GamePage> createState() => _GamePageState();
}

class _GamePageState extends State<GamePage> {
  String gameName = 'Connect Four';
  late Game game = _make(gameName);
  final List<String> side = ['YOU', 'JARVIS'];
  final List<String> log = [];
  List<Map<String, dynamic>> models = [];
  String modelId = '', status = '';
  bool running = false, thinking = false, _stop = false;
  Gateway? gw;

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
    if (models.isEmpty && status.isEmpty) status = 'No on-device model is downloaded yet. Open On-device models first (you can still play against a friend, but the AIs need a model).';
    if (mounted) setState(() {});
  }

  bool _isHuman(int s) => side[s] == 'YOU';
  bool get _hasAi => !_isHuman(0) || !_isHuman(1);
  PgAgent _agent(String n) => kAgents.firstWhere((a) => a.name == n, orElse: () => kAgents.first);

  // ---------------------------------------------------------------- an AI move
  Future<void> _aiMove() async {
    if (thinking || game.winner != -1) return;
    final s = game.turn;
    final moves = game.legal();
    final a = _agent(side[s]);
    String? pick;
    var say = '';
    if (moves.length == 1) {
      pick = moves.first; // forced: no need to wait for the model
    } else if (modelId.isNotEmpty) {
      setState(() => thinking = true);
      final shown = moves.length > 70 ? moves.sublist(0, 70) : moves;
      final sys = 'You are ${a.name} playing ${game.title} against ${_isHuman(1 - s) ? 'BOSS (a human)' : side[1 - s]}. ${a.role} ${a.personal} '
          'You play ${game.sides[s]}. Rules: ${game.rules}';
      final user = '${game.text()}\nLegal moves: ${shown.join(', ')}\n${game.hint(moves)}\n'
          'Reply in exactly this form and nothing else: MOVE: <one of the legal moves, written exactly> | SAY: <one short sentence in your own voice>';
      try {
        final g = gw ?? await Gateway.connect();
        gw = g;
        if (g == null) throw 'The built-in gateway is not running.';
        final r = await http
            .post(Uri.parse('${g.root}/v1/chat/completions'),
                headers: {'Content-Type': 'application/json', 'Authorization': 'Bearer ${g.apiKey}'},
                body: jsonEncode({
                  'model': 'local/$modelId',
                  'temperature': 0.6,
                  'max_tokens': 70,
                  'messages': [
                    {'role': 'system', 'content': sys},
                    {'role': 'user', 'content': user},
                  ]
                }))
            .timeout(const Duration(minutes: 4));
        if (r.statusCode >= 400) throw 'Error ${r.statusCode}';
        final txt = (jsonDecode(utf8.decode(r.bodyBytes))['choices'][0]['message']['content'] ?? '').toString();
        final m = RegExp(r'MOVE:\s*([A-Za-z0-9\-]+)').firstMatch(txt);
        final want = (m?.group(1) ?? '').toLowerCase();
        for (final mv in moves) {
          if (mv.toLowerCase() == want) pick = mv;
        }
        pick ??= moves.cast<String?>().firstWhere((mv) => mv != null && want.isNotEmpty && mv.toLowerCase().startsWith(want) && want.length >= 3, orElse: () => null);
        final sm = RegExp(r'SAY:\s*(.+)', dotAll: true).firstMatch(txt);
        if (sm != null) say = sm.group(1)!.trim().split('\n').first.trim();
      } catch (e) {
        status = 'The model had a problem ($e). The app played for ${a.name}.';
      }
    }
    pick ??= game.guess(moves) ?? moves.first;
    log.add('${a.name} (${game.sides[s]}) ${game.label(pick)}${say.isNotEmpty ? ': "$say"' : ''}');
    game.apply(pick);
    _afterMove();
    if (mounted) setState(() => thinking = false);
  }

  void _afterMove() {
    if (game.winner == 2) {
      log.add('Draw.');
    } else if (game.winner >= 0) {
      log.add('${side[game.winner] == 'YOU' ? 'You win' : '${side[game.winner]} wins'}!');
    }
  }

  // ---------------------------------------------------------------- your move
  void _humanMove(String m) {
    if (thinking || game.winner != -1 || !_isHuman(game.turn)) return;
    final s = game.turn;
    log.add('You (${game.sides[s]}) ${game.label(m)}');
    game.apply(m);
    _afterMove();
    setState(() {});
    _drive();
  }

  // keep AIs moving until it is a human's turn, the game ends, or the player pauses
  Future<void> _drive() async {
    if (running) return;
    running = true;
    _stop = false;
    if (mounted) setState(() {});
    while (!_stop && mounted && game.winner == -1 && !_isHuman(game.turn)) {
      await _aiMove();
      await Future.delayed(const Duration(milliseconds: 400));
    }
    running = false;
    if (mounted) setState(() {});
  }

  void _reset() {
    _stop = true;
    setState(() {
      game = _make(gameName);
      log.clear();
      status = '';
      running = false;
      thinking = false;
    });
    Future.delayed(const Duration(milliseconds: 300), () {
      if (mounted && !_isHuman(game.turn)) _drive();
    });
  }

  Widget _who(int s) {
    final names = ['YOU', ...kAgents.map((a) => a.name)];
    return Expanded(
      child: DropdownButton<String>(
        isExpanded: true,
        value: side[s],
        items: [for (final n in names) DropdownMenuItem(value: n, child: Text(n, style: TextStyle(color: n == 'YOU' ? Colors.white : _agent(n).color)))],
        onChanged: running || thinking ? null : (v) => setState(() => side[s] = v ?? side[s]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final w = game.winner;
    final turnName = side[game.turn] == 'YOU' ? 'Your move' : '${side[game.turn]} to move';
    final humanTurn = w == -1 && _isHuman(game.turn) && !thinking;
    return Scaffold(
      appBar: AppBar(title: const Text('AI board games')),
      body: ListView(padding: const EdgeInsets.all(12), children: [
        DropdownButton<String>(
          isExpanded: true,
          value: gameName,
          items: [for (final g in kGameNames) DropdownMenuItem(value: g, child: Text(g))],
          onChanged: running || thinking
              ? null
              : (v) {
                  gameName = v ?? gameName;
                  _reset();
                },
        ),
        Row(children: [
          Icon(Icons.circle, color: game.colors[0], size: 16),
          const SizedBox(width: 6),
          _who(0),
          const SizedBox(width: 12),
          Icon(Icons.circle, color: game.colors[1], size: 16),
          const SizedBox(width: 6),
          _who(1),
        ]),
        if (models.isNotEmpty && _hasAi)
          DropdownButton<String>(
            isExpanded: true,
            value: modelId,
            items: [for (final m in models) DropdownMenuItem(value: m['id'].toString(), child: Text('Brain: ${m['name'] ?? m['id']}'))],
            onChanged: running || thinking ? null : (v) => setState(() => modelId = v ?? modelId),
          ),
        if (status.isNotEmpty) Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: Text(status, style: const TextStyle(color: Colors.orangeAccent))),
        Text(game.rules, style: const TextStyle(fontSize: 12, color: Colors.white54)),
        const SizedBox(height: 10),
        game.view(_humanMove, humanTurn, () => setState(() {})),
        const SizedBox(height: 10),
        Text(
          w == -1 ? (thinking ? '${side[game.turn]} is thinking…' : turnName) : w == 2 ? 'Draw' : (side[w] == 'YOU' ? 'You win!' : '${side[w]} wins!'),
          style: const TextStyle(fontSize: 18),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 8),
        Wrap(alignment: WrapAlignment.center, spacing: 8, runSpacing: 8, children: [
          if (_hasAi && !running && w == -1 && !_isHuman(game.turn))
            FilledButton(onPressed: () => _drive(), child: Text(_isHuman(0) || _isHuman(1) ? 'Let it move' : 'Play on')),
          if (_hasAi && !running && w == -1 && !_isHuman(game.turn) && !_isHuman(1 - game.turn))
            OutlinedButton(onPressed: () => _aiMove(), child: const Text('One move')),
          if (running) FilledButton(onPressed: () => setState(() => _stop = true), child: const Text('Pause')),
          OutlinedButton(onPressed: thinking ? null : _reset, child: const Text('New game')),
        ]),
        const SizedBox(height: 12),
        for (final l in log.reversed.take(40)) Padding(padding: const EdgeInsets.symmetric(vertical: 2), child: Text(l, style: const TextStyle(fontSize: 13))),
      ]),
    );
  }
}
