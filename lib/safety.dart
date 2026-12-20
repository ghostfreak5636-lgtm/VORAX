// SAFETY for self-updates.
// 1. Tiers: the self-update AI may now read and change the WHOLE repo, but not every file is equal.
//      free   = normal code and docs.
//      warn   = changes how the app is built or what it can do (workflows, pubspec, Android): extra confirmation.
//      locked = the machinery that judges and repairs the AI (Guard, Self-Test, Repo Doctor, tests, autofix, lessons),
//               the update screen itself, secrets and signing keys, binaries. The AI can never write these.
//    Why: an AI that can edit its own judges can "fix" a failing check by weakening the check.
// 2. redact(): tokens and keys are removed from any text before it is sent to an AI.

enum Tier { free, warn, locked }

class TierInfo {
  final Tier tier;
  final String why;
  const TierInfo(this.tier, this.why);
}

const List<String> lockedFiles = [
  'lib/upgrade_page.dart',
  'lib/safety.dart',
  'lib/grounding.dart',
  'lib/repo_doctor.dart',
  'lib/selftest_page.dart',
  'lib/metrics.dart',
  'lib/lessons.dart',
  'lib/evolution_page.dart',
  'lessons.json',
  'LESSONS.md',
  'tools/lessons.py',
  'tools/test_lessons.py',
  '.github/workflows/logic-tests.yml',
  '.github/workflows/autofix.yml',
];

const List<String> lockedFolders = ['tools/logic_tests/', 'signing/', '.git/'];

const List<String> _textExt = ['dart', 'py', 'md', 'txt', 'json', 'yml', 'yaml', 'kt', 'kts', 'gradle', 'xml', 'sh', 'toml', 'cfg', 'properties', 'html', 'css', 'js'];

bool pathAllowed(String p) {
  if (p.isEmpty || p.length > 200) return false;
  if (p.startsWith('/') || p.contains('..') || p.contains('\\')) return false;
  return RegExp(r'^[A-Za-z0-9_./\-]+$').hasMatch(p);
}

String _ext(String p) {
  final i = p.lastIndexOf('.');
  return i < 0 ? '' : p.substring(i + 1).toLowerCase();
}

TierInfo tierOf(String path) {
  final p = path.trim();
  if (!pathAllowed(p)) return const TierInfo(Tier.locked, 'not a normal repo path');
  final low = p.toLowerCase();
  for (final d in lockedFolders) {
    if (low.startsWith(d)) return const TierInfo(Tier.locked, 'secrets, signing, tests or git internals');
  }
  for (final f in lockedFiles) {
    if (low == f.toLowerCase()) return const TierInfo(Tier.locked, 'judges, repairs or updates the AI itself');
  }
  for (final s in const ['secret', '.env', 'key.properties', 'keystore']) {
    if (low.contains(s)) return const TierInfo(Tier.locked, 'may hold secrets');
  }
  for (final e in const ['jks', 'keystore', 'pem', 'p12', 'key']) {
    if (_ext(low) == e) return const TierInfo(Tier.locked, 'a key file');
  }
  if (!_textExt.contains(_ext(low))) return const TierInfo(Tier.locked, 'not a text file (binary or archive)');
  if (low.startsWith('.github/workflows/')) return const TierInfo(Tier.warn, 'changes how GitHub builds or runs things');
  if (low == 'pubspec.yaml' || low == 'analysis_options.yaml' || low.startsWith('android/')) return const TierInfo(Tier.warn, 'changes the build or the Android app');
  return const TierInfo(Tier.free, 'normal code or docs');
}

// The highest risk among a set of files.
Tier worstTier(Iterable<String> paths) {
  var w = Tier.free;
  for (final p in paths) {
    final t = tierOf(p).tier;
    if (t == Tier.locked) return Tier.locked;
    if (t == Tier.warn) w = Tier.warn;
  }
  return w;
}

String lockedSummary() => '${lockedFiles.join(', ')}, anything in ${lockedFolders.join(', ')}, secrets, keys and binary files';

// Removes tokens and keys from text before it is sent to an AI.
String redact(String s) {
  var t = s;
  t = t.replaceAll(RegExp(r'github_pat_[A-Za-z0-9_]{20,}'), '[token removed]');
  t = t.replaceAll(RegExp(r'gh[pousr]_[A-Za-z0-9]{20,}'), '[token removed]');
  t = t.replaceAll(RegExp(r'AIza[0-9A-Za-z_\-]{30,}'), '[key removed]');
  t = t.replaceAll(RegExp(r'\bsk-[A-Za-z0-9_\-]{20,}'), '[key removed]');
  t = t.replaceAll(RegExp(r'\bgsk_[A-Za-z0-9]{20,}'), '[key removed]');
  t = t.replaceAllMapped(RegExp(r'''(api[_-]?key|token|secret|password)(\s*[:=]\s*)["']?[A-Za-z0-9_\-.]{16,}["']?''', caseSensitive: false), (m) => '${m.group(1)}${m.group(2)}[removed]');
  return t;
}
