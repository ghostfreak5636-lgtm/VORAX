import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

// MODEL INTELLIGENCE: what each model actually did, measured on this phone.
// Nothing here guesses. A model with no samples is "not benchmarked" and can never be
// selected as if it were tested. Measurements come from real calls: latency, success,
// token counts, resource use where the gateway reports it, and a quality score only when a
// grader actually produced one.

enum TaskKind { conversation, coding, research, reasoning, multimodal }

TaskKind taskKindFrom(String s) {
  final t = s.trim().toLowerCase();
  for (final k in TaskKind.values) {
    if (k.name == t) return k;
  }
  return TaskKind.conversation;
}

class BenchmarkSample {
  final String model;
  final TaskKind kind;
  final int latencyMs;
  final bool ok;
  final int tokensIn;
  final int tokensOut;
  final double? memoryMb;
  final double? quality; // 0..1, null when nobody graded it
  final int at;
  final String note;

  const BenchmarkSample({
    required this.model,
    required this.kind,
    required this.latencyMs,
    required this.ok,
    this.tokensIn = 0,
    this.tokensOut = 0,
    this.memoryMb,
    this.quality,
    required this.at,
    this.note = '',
  });

  int get tokens => tokensIn + tokensOut;

  Map<String, dynamic> toJson() => {
        'model': model,
        'kind': kind.name,
        'latencyMs': latencyMs,
        'ok': ok,
        'tokensIn': tokensIn,
        'tokensOut': tokensOut,
        'memoryMb': memoryMb,
        'quality': quality,
        'at': at,
        'note': note,
      };

  static BenchmarkSample fromJson(Map<String, dynamic> j) => BenchmarkSample(
        model: (j['model'] ?? '').toString(),
        kind: taskKindFrom((j['kind'] ?? '').toString()),
        latencyMs: (j['latencyMs'] as num?)?.toInt() ?? 0,
        ok: j['ok'] == true,
        tokensIn: (j['tokensIn'] as num?)?.toInt() ?? 0,
        tokensOut: (j['tokensOut'] as num?)?.toInt() ?? 0,
        memoryMb: (j['memoryMb'] as num?)?.toDouble(),
        quality: (j['quality'] as num?)?.toDouble(),
        at: (j['at'] as num?)?.toInt() ?? 0,
        note: (j['note'] ?? '').toString(),
      );
}

// Only what the samples support. An empty group is "not benchmarked", not "zero".
class ModelStats {
  final String model;
  final TaskKind kind;
  final int runs;
  final int successes;
  final int failures;
  final double avgLatencyMs;
  final double? avgQuality;
  final int tokens;
  final double? memoryMb;
  final int lastAt;

  const ModelStats({
    required this.model,
    required this.kind,
    required this.runs,
    required this.successes,
    required this.failures,
    required this.avgLatencyMs,
    required this.avgQuality,
    required this.tokens,
    required this.memoryMb,
    required this.lastAt,
  });

  static const ModelStats empty = ModelStats(
      model: '', kind: TaskKind.conversation, runs: 0, successes: 0, failures: 0,
      avgLatencyMs: 0, avgQuality: null, tokens: 0, memoryMb: null, lastAt: 0);

  bool get benchmarked => runs > 0;
  double get successRate => runs == 0 ? 0 : successes / runs;

  String describe() {
    if (!benchmarked) return '$model: not benchmarked for ${kind.name}';
    final q = avgQuality == null ? 'quality not graded' : 'quality ${(avgQuality! * 100).round()}%';
    final mem = memoryMb == null ? 'memory not reported' : '${memoryMb!.round()} MB';
    return '$model · ${kind.name}: ${successes}/${runs} ok (${(successRate * 100).round()}%), '
        'avg ${avgLatencyMs.round()} ms, $q, $tokens tokens, $mem';
  }
}

class Selection {
  final String? model;
  final String reason;
  final List<String> considered;
  const Selection(this.model, this.reason, this.considered);
  bool get ok => model != null;
}

class ModelIntel {
  static const String storeKey = 'model_benchmarks_v1';
  static const int keepSamples = 400;

  final List<BenchmarkSample> samples;
  final Map<String, int> unavailableUntil; // model -> ms epoch
  ModelIntel({List<BenchmarkSample>? samples, Map<String, int>? unavailableUntil})
      : samples = samples ?? <BenchmarkSample>[],
        unavailableUntil = unavailableUntil ?? <String, int>{};

  // ---------------------------------------------------------------- recording
  void record(BenchmarkSample s) {
    if (s.model.trim().isEmpty) return;
    samples.add(s);
    while (samples.length > keepSamples) {
      samples.removeAt(0);
    }
    if (s.ok) unavailableUntil.remove(s.model);
  }

  void markUnavailable(String model, Duration howLong) {
    unavailableUntil[model] = DateTime.now().add(howLong).millisecondsSinceEpoch;
  }

  bool isAvailable(String model, [int? nowMs]) {
    final until = unavailableUntil[model];
    if (until == null) return true;
    return (nowMs ?? DateTime.now().millisecondsSinceEpoch) >= until;
  }

  // ---------------------------------------------------------------- reading
  List<BenchmarkSample> samplesFor(String model, TaskKind kind) =>
      samples.where((s) => s.model == model && s.kind == kind).toList();

  ModelStats stats(String model, TaskKind kind) {
    final mine = samplesFor(model, kind);
    if (mine.isEmpty) {
      return ModelStats(
        model: model, kind: kind, runs: 0, successes: 0, failures: 0, avgLatencyMs: 0,
        avgQuality: null, tokens: 0, memoryMb: null, lastAt: 0,
      );
    }
    var latency = 0.0, tokens = 0, ok = 0;
    var qualitySum = 0.0, qualityN = 0, memSum = 0.0, memN = 0, last = 0;
    for (final s in mine) {
      latency += s.latencyMs;
      tokens += s.tokens;
      if (s.ok) ok++;
      if (s.quality != null) {
        qualitySum += s.quality!;
        qualityN++;
      }
      if (s.memoryMb != null) {
        memSum += s.memoryMb!;
        memN++;
      }
      if (s.at > last) last = s.at;
    }
    return ModelStats(
      model: model,
      kind: kind,
      runs: mine.length,
      successes: ok,
      failures: mine.length - ok,
      avgLatencyMs: latency / mine.length,
      avgQuality: qualityN == 0 ? null : qualitySum / qualityN,
      tokens: tokens,
      memoryMb: memN == 0 ? null : memSum / memN,
      lastAt: last,
    );
  }

  // Models that really have samples for this kind of task, best first.
  List<ModelStats> ranked(TaskKind kind, {Iterable<String>? among, int minRuns = 1, int? nowMs}) {
    final pool = among ?? samples.map((s) => s.model).toSet();
    final out = <ModelStats>[];
    for (final m in pool.toSet()) {
      if (!isAvailable(m, nowMs)) continue;
      final st = stats(m, kind);
      if (st.runs >= minRuns) out.add(st);
    }
    out.sort((a, b) {
      final qa = a.avgQuality, qb = b.avgQuality;
      if (qa != null && qb != null && (qa - qb).abs() > 0.001) return qb.compareTo(qa);
      if (qa != null && qb == null) return -1;
      if (qa == null && qb != null) return 1;
      final sa = a.successRate, sb = b.successRate;
      if ((sa - sb).abs() > 0.001) return sb.compareTo(sa);
      return a.avgLatencyMs.compareTo(b.avgLatencyMs);
    });
    return out;
  }

  // Automatic per-task selection. Returns null (and says why) when nothing has been measured,
  // so the caller falls back to its normal routing instead of pretending it has data.
  Selection pick(TaskKind kind, {Iterable<String>? among, int minRuns = 1, int? nowMs}) {
    final list = ranked(kind, among: among, minRuns: minRuns, nowMs: nowMs);
    if (list.isEmpty) {
      return Selection(null, 'no model has been benchmarked for ${kind.name} yet; using normal routing', const []);
    }
    final best = list.first;
    return Selection(best.model, best.describe(), [for (final s in list) s.model]);
  }

  // ---------------------------------------------------------------- reporting
  String report({Iterable<String>? models}) {
    final b = StringBuffer();
    final pool = (models ?? samples.map((s) => s.model)).toSet().toList()..sort();
    if (pool.isEmpty) return 'No model has been benchmarked yet. Run a benchmark to get real numbers.';
    for (final m in pool) {
      for (final k in TaskKind.values) {
        final st = stats(m, k);
        if (st.benchmarked) b.writeln('- ${st.describe()}');
      }
      if (!TaskKind.values.any((k) => stats(m, k).benchmarked)) {
        b.writeln('- $m: not benchmarked (no measurements yet)');
      }
    }
    return b.toString().trimRight();
  }

  // ---------------------------------------------------------------- persistence
  Map<String, dynamic> toJson() => {
        'samples': [for (final s in samples) s.toJson()],
        'unavailable': unavailableUntil,
      };

  static ModelIntel fromJson(Map<String, dynamic> j) => ModelIntel(
        samples: [for (final s in (j['samples'] as List? ?? const [])) BenchmarkSample.fromJson(Map<String, dynamic>.from(s as Map))],
        unavailableUntil: {
          for (final e in Map<String, dynamic>.from(j['unavailable'] as Map? ?? const {}).entries)
            e.key: (e.value as num?)?.toInt() ?? 0
        },
      );

  static Future<ModelIntel> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(storeKey);
      if (raw == null || raw.isEmpty) return ModelIntel();
      return fromJson(Map<String, dynamic>.from(jsonDecode(raw) as Map));
    } catch (_) {
      return ModelIntel();
    }
  }

  Future<void> save() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(storeKey, jsonEncode(toJson()));
    } catch (_) {}
  }
}

// The benchmark itself: it runs a prompt through a caller-supplied function that returns the
// real answer and its timing. No answer, no sample. A grader is optional, and without one the
// sample has no quality score (never an invented one).
class BenchmarkTask {
  final TaskKind kind;
  final String prompt;
  final String name;
  const BenchmarkTask(this.kind, this.name, this.prompt);

  static const List<BenchmarkTask> standard = [
    BenchmarkTask(TaskKind.conversation, 'greeting',
        'In two sentences, explain what you can help me with today. Be concrete.'),
    BenchmarkTask(TaskKind.coding, 'fibonacci',
        'Write a Dart function that returns the nth Fibonacci number iteratively, with one test call shown.'),
    BenchmarkTask(TaskKind.research, 'sources',
        'Name three primary sources a person should read to understand how Android background services are restricted, and why each is useful.'),
    BenchmarkTask(TaskKind.reasoning, 'logic',
        'A bat and a ball cost 1.10 in total. The bat costs 1.00 more than the ball. How much is the ball? Show the reasoning in three steps.'),
    BenchmarkTask(TaskKind.multimodal, 'image',
        'Describe the attached image in one sentence and name one detail that proves you saw it.'),
  ];
}

class BenchmarkOutcome {
  final BenchmarkSample? sample;
  final String error;
  const BenchmarkOutcome(this.sample, this.error);
  bool get ok => sample != null;
}

typedef BenchmarkRunner = Future<({String text, int tokensIn, int tokensOut, double? memoryMb})> Function(
    String model, BenchmarkTask task);

class ModelBenchmarker {
  final BenchmarkRunner run;
  ModelBenchmarker(this.run);

  // One real call per task. A failure is recorded as a failed sample (that is data), and a
  // task that is not supported by the model is recorded with the error, never as a pass.
  Future<List<BenchmarkOutcome>> measure(String model, {List<BenchmarkTask> tasks = BenchmarkTask.standard, double? Function(String answer)? grade}) async {
    final out = <BenchmarkOutcome>[];
    for (final t in tasks) {
      final started = DateTime.now();
      try {
        final r = await run(model, t);
        final text = r.text.trim();
        if (text.isEmpty) {
          out.add(BenchmarkOutcome(
            BenchmarkSample(model: model, kind: t.kind, latencyMs: _ms(started), ok: false, at: DateTime.now().millisecondsSinceEpoch, note: 'empty answer'),
            'empty answer',
          ));
          continue;
        }
        out.add(BenchmarkOutcome(
          BenchmarkSample(
            model: model,
            kind: t.kind,
            latencyMs: _ms(started),
            ok: true,
            tokensIn: r.tokensIn,
            tokensOut: r.tokensOut,
            memoryMb: r.memoryMb,
            quality: grade == null ? null : grade(text),
            at: DateTime.now().millisecondsSinceEpoch,
            note: t.name,
          ),
          '',
        ));
      } catch (e) {
        out.add(BenchmarkOutcome(
          BenchmarkSample(model: model, kind: t.kind, latencyMs: _ms(started), ok: false, at: DateTime.now().millisecondsSinceEpoch, note: '$e'),
          '$e',
        ));
      }
    }
    return out;
  }

  static int _ms(DateTime started) => DateTime.now().difference(started).inMilliseconds;
}
