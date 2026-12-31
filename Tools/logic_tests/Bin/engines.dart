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
import 'sandbox_runner_test.dart' as sandboxRunner;
import 'agent_registry_test.dart' as registry;
import 'agent_test.dart' as agent;
import 'mission_preflight_test.dart' as preflight;
import 'diagnostics_test.dart' as diagnostics;
import 'network_diagnosis_test.dart' as network;
import 'mission_step_test.dart' as missionStep;
import 'distill_test.dart' as distill;
import 'store_test.dart' as stores;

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
  await sandboxRunner.run(h);
  await registry.run(h);
  await agent.run(h);
  await missionStep.run(h);
  await preflight.run(h);
  await network.run(h);
  await diagnostics.run(h);
  await distill.run(h);
  await stores.run(h);
  h.report();
}
