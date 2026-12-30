// BEFORE A MISSION RUNS, SAY WHAT IT IS MISSING.
// The owner pressed Run and learned at the fifth step that the engine had no agent called EDITH.
// These are the four facts a mission needs, checked up front so the screen can say them before a
// single request is sent. Pure Dart, so the wording and the rules are tested.

enum CheckLevel { ok, warn, stop }

class Check {
  final String what;
  final CheckLevel level;
  final String detail;
  const Check(this.what, this.level, this.detail);

  bool get isStop => level == CheckLevel.stop;
  String get line => '$what: $detail';
}

class MissionPreflight {
  // engine: the OMNILINK gateway answered and listed agents.
  // agents: the names the engine will answer for.
  // chosen: the names ticked on the screen.
  // laptop: a saved helper link, or null.
  static List<Check> check({
    required bool engine,
    required List<String> agents,
    required List<String> chosen,
    required bool laptop,
    String engineError = '',
  }) {
    final out = <Check>[];
    if (!engine) {
      out.add(Check('Engine', CheckLevel.stop,
          engineError.isEmpty ? 'OMNILINK is not answering, so no agent can be asked anything' : engineError));
    } else {
      out.add(Check('Engine', CheckLevel.ok, agents.isEmpty ? 'answering' : 'answering with ${agents.length} agent(s)'));
    }

    if (engine && agents.isEmpty) {
      out.add(const Check('Agents', CheckLevel.stop, 'the engine lists no agents; register one in OMNILINK'));
    } else if (engine) {
      final missing = chosen.where((c) => !agents.any((a) => a.toLowerCase() == c.trim().toLowerCase())).toList();
      if (chosen.isEmpty) {
        out.add(const Check('Agents', CheckLevel.stop, 'tick at least one agent'));
      } else if (missing.isNotEmpty) {
        out.add(Check('Agents', CheckLevel.stop, '${missing.join(', ')} not in the engine (it has ${agents.join(', ')})'));
      } else {
        out.add(Check('Agents', CheckLevel.ok, '${chosen.length} ticked, all registered'));
      }
    }

    out.add(laptop
        ? const Check('Laptop', CheckLevel.ok, 'connected, so steps can write files into VisionWork')
        : const Check('Laptop', CheckLevel.warn,
            'not connected: steps can only report, and a step that must write a file will fail'));

    return out;
  }

  // A mission may run when nothing is a hard stop. A missing laptop is allowed: analysis steps
  // still work, and the ones that need a file will say so instead of pretending.
  static bool canRun(List<Check> checks) => !checks.any((c) => c.isStop);

  static String summary(List<Check> checks) {
    if (checks.isEmpty) return '';
    if (!canRun(checks)) return 'Fix this first: ${checks.firstWhere((c) => c.isStop).line}';
    final warns = checks.where((c) => c.level == CheckLevel.warn).toList();
    return warns.isEmpty ? 'Ready to run.' : 'Ready, with a warning: ${warns.first.line}';
  }
}
