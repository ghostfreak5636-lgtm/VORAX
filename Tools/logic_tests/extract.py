"""Copies the pure-logic parts of the real app source into this small Dart project so they can be run WITHOUT Flutter.
Run from anywhere:  python3 tools/logic_tests/extract.py   then   cd tools/logic_tests && dart pub get && dart run bin/main.dart"""
import os
here = os.path.dirname(os.path.abspath(__file__))
lib = os.path.join(here, "..", "..", "lib")
out = os.path.join(here, "lib")
os.makedirs(out, exist_ok=True)
def rd(n): return open(os.path.join(lib, n), encoding="utf-8").read()
def wr(n, t): open(os.path.join(out, n), "w", encoding="utf-8").write(t)
wr("grounding.dart", rd("grounding.dart"))
wr("provider_retry.dart", rd("provider_retry.dart"))
for name in ("safety.dart", "lessons.dart", "learning.dart", "metrics.dart"):
    wr(name, rd(name))
# Engine modules: pure Dart (no Flutter, no plugins), so the real code runs in these tests.
for name in ("mission_engine.dart", "model_intel.dart", "memory_engine.dart", "audit.dart",
             "sandbox.dart", "schedule_engine.dart", "personalization.dart", "multimodal.dart",
             "helper_client.dart", "helper_sessions.dart", "context_builder.dart", "sandbox_runner.dart", "memory_distiller.dart", "sandbox_store.dart", "overnight.dart", "helper_store.dart", "agent_transport.dart", "mission_step.dart", "agent_registry.dart", "mission_preflight.dart", "network_diagnosis.dart", "diagnostics.dart", "models.dart", "prompts.dart"):
    if os.path.exists(os.path.join(lib, name)):
        wr(name, rd(name))
# Copies left behind by earlier runs would be analysed as real code; drop them.
for obsolete in ("agent_runner.dart",):
    p = os.path.join(out, obsolete)
    if os.path.exists(p):
        os.remove(p)
rd_ = rd("repo_doctor.dart")
wr("doc_logic.dart", "import 'dart:convert';\n\n" + rd_[rd_.index("class _Known {"):rd_.index("class _DEdit {")])
w = rd("web_tools.dart")
i = w.index("dynamic looseJson"); j = w.index("class WebTools {")
k = w.index("  static List<Map<String, dynamic>> parse"); n = w.index("\n  }\n", w.index("static int unreadable")) + 5
import re
rx = re.search(r"  static final RegExp rx = .*?;\n", w, re.S).group(0)
wr("tool_parse.dart", "import 'dart:convert';\n\n" + w[i:j] + "class WebTools {\n" + rx + w[k:n] + "}\n")
print("extracted grounding.dart, doc_logic.dart, tool_parse.dart")
