import 'harness.dart';
import 'mission_test.dart' as mission;
import 'model_intel_test.dart' as modelIntel;
import 'memory_test.dart' as memory;
import 'audit_test.dart' as audit;
import 'schedule_test.dart' as schedule;
import 'sandbox_test.dart' as sandbox;
import 'helper_test.dart' as helper;
import 'personalization_test.dart' as personal;
import 'multimodal_test.dart' as multimodal;
import 'context_test.dart' as context;

// Runs the engine suites. Kept apart from Bin/main.dart so the original 97 logic checks
// keep their own output, and CI can run both.
Future<void> main() async {
  final h = Harness();
  await mission.run(h);
  await modelIntel.run(h);
  await memory.run(h);
  await audit.run(h);
  await schedule.run(h);
  await sandbox.run(h);
  await helper.run(h);
  await personal.run(h);
  await multimodal.run(h);
  await context.run(h);
  h.report();
}
