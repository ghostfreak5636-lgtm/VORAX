import 'harness.dart';
import '../lib/model_intel.dart';

Future<void> run(Harness h) async {
  h.group('Model intelligence: measured numbers only');
  final now = DateTime.now().millisecondsSinceEpoch;
  BenchmarkSample s(String model, TaskKind kind, {int ms = 1000, bool ok = true, double? quality, int tokens = 100, double? mem, int? at}) =>
      BenchmarkSample(model: model, kind: kind, latencyMs: ms, ok: ok, quality: quality, tokensIn: tokens, tokensOut: 0, memoryMb: mem, at: at ?? now);

  // ---------------------------------------------------------------- nothing measured
  final empty = ModelIntel();
  final none = empty.pick(TaskKind.coding);
  h.t('no measurements => no model is selected', !none.ok && none.model == null);
  h.t('the reason says it is unbenchmarked, not zero', none.reason.contains('benchmarked'), none.reason);
  h.t('stats for an unmeasured model are empty, not zero-scored', !empty.stats('ghost', TaskKind.coding).benchmarked);
  h.t('report never invents numbers', empty.report().contains('No model has been benchmarked'), empty.report());
  h.t('unmeasured model report says not benchmarked', empty.report(models: ['qwen']).contains('not benchmarked'));

  // ---------------------------------------------------------------- real samples
  final intel = ModelIntel()
    ..record(s('qwen', TaskKind.coding, ms: 1200, quality: 0.8, mem: 512))
    ..record(s('qwen', TaskKind.coding, ms: 800, quality: 0.9, mem: 480))
    ..record(s('gemma', TaskKind.coding, ms: 3000, quality: 0.5))
    ..record(s('gemma', TaskKind.coding, ms: 2600, ok: false));
  final q = intel.stats('qwen', TaskKind.coding);
  h.t('runs and successes are counted', q.runs == 2 && q.successes == 2, '${q.runs}/${q.successes}');
  h.t('average latency comes from the samples', q.avgLatencyMs == 1000, '${q.avgLatencyMs}');
  h.t('quality averages only graded samples', q.avgQuality != null && (q.avgQuality! - 0.85).abs() < 0.001, '${q.avgQuality}');
  h.t('memory is reported when the gateway gives it', q.memoryMb == 496, '${q.memoryMb}');
  final g = intel.stats('gemma', TaskKind.coding);
  h.t('a failure lowers the success rate', (g.successRate - 0.5).abs() < 0.001, '${g.successRate}');
  h.t('ungraded samples leave quality null', g.avgQuality == 0.5, '${g.avgQuality}');

  // ---------------------------------------------------------------- selection
  final pick = intel.pick(TaskKind.coding);
  h.t('the better measured model wins', pick.model == 'qwen', '${pick.model} · ${pick.reason}');
  h.t('selection only considers measured models', pick.considered.toSet().containsAll({'qwen', 'gemma'}) && pick.considered.length == 2, '${pick.considered}');
  h.t('selection for another task kind is not borrowed', !intel.pick(TaskKind.research).ok);
  h.t('a measured model is preferred over an unmeasured candidate', intel.pick(TaskKind.coding, among: ['qwen', 'unmeasured']).model == 'qwen');
  h.t('minRuns filters out thin evidence', intel.pick(TaskKind.coding, minRuns: 3).model == null);

  // ---------------------------------------------------------------- availability
  final av = ModelIntel()
    ..record(s('qwen', TaskKind.coding, quality: 0.9))
    ..record(s('gemma', TaskKind.coding, quality: 0.6));
  av.markUnavailable('qwen', const Duration(minutes: 5));
  h.t('an unavailable model is skipped even when best', av.pick(TaskKind.coding).model == 'gemma', '${av.pick(TaskKind.coding).model}');
  h.t('availability comes back after the cooldown', av.pick(TaskKind.coding, nowMs: now + 6 * 60 * 1000).model == 'qwen');
  av.record(s('qwen', TaskKind.coding, ok: true, quality: 0.9));
  h.t('a successful call clears the cooldown', av.isAvailable('qwen'));

  // ---------------------------------------------------------------- persistence
  await intel.save();
  final loaded = await ModelIntel.load();
  h.t('benchmarks survive a save and load', loaded.samples.length == intel.samples.length, '${loaded.samples.length}');
  h.t('loaded numbers still pick the same model', loaded.pick(TaskKind.coding).model == 'qwen');

  // ---------------------------------------------------------------- the benchmarker runs real code
  var calls = 0;
  final bench = ModelBenchmarker((model, task) async {
    calls++;
    if (task.kind == TaskKind.multimodal) throw 'this model cannot take images';
    if (task.kind == TaskKind.research) return (text: '   ', tokensIn: 0, tokensOut: 0, memoryMb: null);
    return (text: 'an answer for ${task.name}', tokensIn: 12, tokensOut: 34, memoryMb: 700.0);
  });
  final outcomes = await bench.measure('probe', tasks: BenchmarkTask.standard, grade: (t) => t.contains('an answer') ? 1.0 : 0.0);
  h.t('one real call per benchmark task', calls == BenchmarkTask.standard.length, 'calls: $calls');
  final good = outcomes.where((o) => o.ok).toList();
  h.t('unsupported multimodal task is recorded as failed, not passed', outcomes.firstWhere((o) => o.sample?.kind == TaskKind.multimodal).sample?.ok == false);
  h.t('an empty answer is not a pass', outcomes.firstWhere((o) => o.sample?.kind == TaskKind.research).sample?.ok == false);
  h.t('token usage is kept when the runner reports it', good.first.sample!.tokens == 46, '${good.first.sample!.tokens}');
  h.t('quality is only recorded because a grader ran', good.first.sample!.quality == 1.0);
  final noGrade = await ModelBenchmarker((m, t) async => (text: 'fine', tokensIn: 1, tokensOut: 1, memoryMb: null))
      .measure('probe2', tasks: [BenchmarkTask.standard.first]);
  h.t('without a grader quality stays null', noGrade.first.sample!.quality == null);
  h.t('a runner that throws produces a failed sample with the error', outcomes.last.error.isNotEmpty && outcomes.last.sample!.ok == false);
}
