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


  // THE PLAN HAS TO BE THE PRODUCT.
  // The owner's goal was to make money and every plan he received was six .md notes. A plan whose
  // steps only name documents cannot produce anything a person could use or buy, so it is stopped
  // before the first request is sent, with the step that caused it named.
  static final RegExp _productGoal = RegExp(
      r'\b(build|make|create|code|develop|ship|launch|sell|earn|monetis|monetiz|app|game|website|web site|store|saas|bot|tool|dashboard|api|site)\b',
      caseSensitive: false);
  static final RegExp _documentFile = RegExp(r'\.(md|markdown|txt|rst)\b', caseSensitive: false);
  static final RegExp _productFile = RegExp(
      r'\.(lua|luau|py|js|ts|tsx|jsx|dart|html|css|scss|json|rbxlx|rbxl|cs|go|rs|java|kt|swift|sql|yml|yaml|toml|sh|ps1|bat|xml|glsl|obj|gltf|png|svg)\b',
      caseSensitive: false);

  static List<String> productFiles(Iterable<String> taskTexts) => [
        for (final t in taskTexts)
          for (final m in _productFile.allMatches(t)) m.group(0)!.toLowerCase()
      ];

  static Check deliverables(String goal, List<String> taskTexts) {
    if (!_productGoal.hasMatch(goal) || taskTexts.isEmpty) {
      return const Check('Deliverable', CheckLevel.ok, 'the goal asks for thinking, so notes are the deliverable');
    }
    final product = productFiles(taskTexts);
    if (product.isEmpty) {
      final notes = <String>[
        for (final t in taskTexts)
          for (final m in _documentFile.allMatches(t)) m.group(0)!.toLowerCase()
      ];
      return Check(
        'Deliverable',
        CheckLevel.stop,
        'this plan writes notes${notes.isEmpty ? '' : ' (${notes.toSet().join(', ')})'} and no product files. '
            'A goal that asks for an app, a game or anything to sell needs the product\'s own files: code, '
            'scene files, a project file. Ask for that, or the mission only fills a folder.',
      );
    }
    return Check('Deliverable', CheckLevel.ok, 'this plan writes ${product.toSet().join(', ')}');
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