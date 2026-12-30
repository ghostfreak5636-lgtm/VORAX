import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

// PERSONALISATION: who the owner is, what they are working on, and what Vision suggests.
// A suggestion is a draft. It is never turned into an action by itself: the owner accepts it,
// edits it, or dismisses it, and only then does anything happen.

enum ProjectStatus { active, paused, done }

ProjectStatus projectStatusFrom(String s) {
  for (final k in ProjectStatus.values) {
    if (k.name == s) return k;
  }
  return ProjectStatus.active;
}

class Project {
  final String id;
  String name;
  String summary;
  ProjectStatus status;
  int updated;

  Project({required this.id, required this.name, this.summary = '', this.status = ProjectStatus.active, int? updated})
      : updated = updated ?? DateTime.now().millisecondsSinceEpoch;

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'summary': summary, 'status': status.name, 'updated': updated};

  static Project fromJson(Map<String, dynamic> j) => Project(
        id: (j['id'] ?? '').toString(),
        name: (j['name'] ?? '').toString(),
        summary: (j['summary'] ?? '').toString(),
        status: projectStatusFrom((j['status'] ?? 'active').toString()),
        updated: (j['updated'] as num?)?.toInt(),
      );
}

class OwnerProfile {
  String name;
  String language;
  String timezone;
  List<String> goals;
  Map<String, String> preferences;
  List<Project> projects;

  OwnerProfile({
    this.name = '',
    this.language = 'en',
    this.timezone = '',
    List<String>? goals,
    Map<String, String>? preferences,
    List<Project>? projects,
  })  : goals = goals ?? <String>[],
        preferences = preferences ?? <String, String>{},
        projects = projects ?? <Project>[];

  List<Project> get activeProjects => projects.where((p) => p.status == ProjectStatus.active).toList();

  Map<String, dynamic> toJson() => {
        'name': name,
        'language': language,
        'timezone': timezone,
        'goals': goals,
        'preferences': preferences,
        'projects': [for (final p in projects) p.toJson()],
      };

  static OwnerProfile fromJson(Map<String, dynamic> j) => OwnerProfile(
        name: (j['name'] ?? '').toString(),
        language: (j['language'] ?? 'en').toString(),
        timezone: (j['timezone'] ?? '').toString(),
        goals: [for (final g in (j['goals'] as List? ?? const [])) g.toString()],
        preferences: {
          for (final e in Map<String, dynamic>.from(j['preferences'] as Map? ?? const {}).entries) e.key: e.value.toString()
        },
        projects: [for (final p in (j['projects'] as List? ?? const [])) Project.fromJson(Map<String, dynamic>.from(p as Map))],
      );

  String get summary {
    final parts = <String>[];
    if (name.isNotEmpty) parts.add('Owner: $name');
    if (goals.isNotEmpty) parts.add('Goals: ${goals.join('; ')}');
    if (activeProjects.isNotEmpty) parts.add('Working on: ${activeProjects.map((p) => p.name).join(', ')}');
    if (preferences.isNotEmpty) parts.add('Preferences: ${preferences.entries.map((e) => '${e.key} = ${e.value}').join('; ')}');
    return parts.join('\n');
  }
}

enum SuggestionState { proposed, accepted, dismissed }

// A draft or a reminder. It carries the reason and the memories it came from, so the owner can
// judge it instead of trusting it.
class Suggestion {
  final String id;
  final String kind; // draft | reminder
  final String title;
  final String body;
  final String reason;
  final List<String> sources;
  final int created;
  SuggestionState state;

  Suggestion({
    required this.id,
    required this.kind,
    required this.title,
    required this.body,
    this.reason = '',
    List<String>? sources,
    int? created,
    this.state = SuggestionState.proposed,
  })  : sources = sources ?? <String>[],
        created = created ?? DateTime.now().millisecondsSinceEpoch;

  bool get needsOwnerAction => true; // never executed by Vision on its own

  Map<String, dynamic> toJson() => {
        'id': id,
        'kind': kind,
        'title': title,
        'body': body,
        'reason': reason,
        'sources': sources,
        'created': created,
        'state': state.name,
      };

  static Suggestion fromJson(Map<String, dynamic> j) => Suggestion(
        id: (j['id'] ?? '').toString(),
        kind: (j['kind'] ?? 'draft').toString(),
        title: (j['title'] ?? '').toString(),
        body: (j['body'] ?? '').toString(),
        reason: (j['reason'] ?? '').toString(),
        sources: [for (final s in (j['sources'] as List? ?? const [])) s.toString()],
        created: (j['created'] as num?)?.toInt(),
        state: SuggestionState.values.firstWhere((s) => s.name == (j['state'] ?? 'proposed'), orElse: () => SuggestionState.proposed),
      );
}

class Personalizer {
  static const String profileKey = 'owner_profile_v1';
  static const String suggestionsKey = 'owner_suggestions_v1';
  static const int keepSuggestions = 30;

  final OwnerProfile profile;
  final List<Suggestion> suggestions;

  Personalizer({OwnerProfile? profile, List<Suggestion>? suggestions})
      : profile = profile ?? OwnerProfile(),
        suggestions = suggestions ?? <Suggestion>[];

  static Future<Personalizer> load() async {
    final p = Personalizer();
    try {
      final prefs = await SharedPreferences.getInstance();
      final rawProfile = prefs.getString(profileKey);
      if (rawProfile != null && rawProfile.isNotEmpty) {
        final j = OwnerProfile.fromJson(Map<String, dynamic>.from(jsonDecode(rawProfile) as Map));
        p.profile
          ..name = j.name
          ..language = j.language
          ..timezone = j.timezone
          ..goals = j.goals
          ..preferences = j.preferences
          ..projects = j.projects;
      }
      final rawSug = prefs.getString(suggestionsKey);
      if (rawSug != null && rawSug.isNotEmpty) {
        for (final e in (jsonDecode(rawSug) as List)) {
          p.suggestions.add(Suggestion.fromJson(Map<String, dynamic>.from(e as Map)));
        }
      }
    } catch (_) {}
    return p;
  }

  Future<void> save() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(profileKey, jsonEncode(profile.toJson()));
      await prefs.setString(suggestionsKey, jsonEncode([for (final s in suggestions) s.toJson()]));
    } catch (_) {}
  }

  // ---------------------------------------------------------------- profile
  Future<void> setOwner({String? name, String? language, String? timezone}) async {
    if (name != null) profile.name = name.trim();
    if (language != null) profile.language = language.trim();
    if (timezone != null) profile.timezone = timezone.trim();
    await save();
  }

  Future<bool> addGoal(String goal) async {
    final g = goal.trim();
    if (g.length < 3) return false;
    if (profile.goals.any((x) => x.toLowerCase() == g.toLowerCase())) return false;
    profile.goals.add(g);
    await save();
    return true;
  }

  Future<bool> removeGoal(String goal) async {
    final before = profile.goals.length;
    profile.goals.removeWhere((x) => x.toLowerCase() == goal.trim().toLowerCase());
    await save();
    return profile.goals.length != before;
  }

  Future<void> setPreference(String key, String value) async {
    if (key.trim().isEmpty) return;
    profile.preferences[key.trim()] = value.trim();
    await save();
  }

  Future<Project> addProject(String name, {String summary = ''}) async {
    final p = Project(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      name: name.trim(),
      summary: summary.trim(),
    );
    profile.projects.add(p);
    await save();
    return p;
  }

  Future<bool> setProjectStatus(String id, ProjectStatus status) async {
    for (final p in profile.projects) {
      if (p.id == id) {
        p.status = status;
        p.updated = DateTime.now().millisecondsSinceEpoch;
        await save();
        return true;
      }
    }
    return false;
  }

  // ---------------------------------------------------------------- suggestions
  // Drafts and reminders are built from what the owner wrote (goals, projects, approved memory).
  // Nothing is invented: every suggestion names the goal or project it came from.
  List<Suggestion> generate({List<String> approvedMemory = const [], DateTime? now}) {
    final at = now ?? DateTime.now();
    final out = <Suggestion>[];
    for (final p in profile.activeProjects) {
      out.add(Suggestion(
        id: '${p.id}-update',
        kind: 'draft',
        title: 'Draft an update for ${p.name}',
        body: 'Write a short progress note for ${p.name}${p.summary.isEmpty ? '' : ' (${p.summary})'} based on what changed since the last note. '
            'Vision drafts it; you decide whether to send or keep it.',
        reason: 'Active project: ${p.name}',
        sources: ['project:${p.name}'],
        created: at.millisecondsSinceEpoch,
      ));
    }
    for (final g in profile.goals) {
      final covered = profile.activeProjects.any((p) => p.name.toLowerCase().contains(g.toLowerCase()) || g.toLowerCase().contains(p.name.toLowerCase()));
      if (covered) continue;
      out.add(Suggestion(
        id: 'goal-${g.hashCode}',
        kind: 'draft',
        title: 'First step for: $g',
        body: 'Break "$g" into three concrete next actions and pick the smallest one for today. This is a draft plan; nothing is started until you say so.',
        reason: 'Goal with no project yet: $g',
        sources: ['goal:$g'],
        created: at.millisecondsSinceEpoch,
      ));
    }
    if (approvedMemory.isNotEmpty) {
      out.add(Suggestion(
        id: 'memory-reminder',
        kind: 'reminder',
        title: 'Remember to follow up',
        body: 'You asked Vision to remember: ${approvedMemory.take(3).join(' · ')}. Should any of this be turned into a reminder?',
        reason: 'From memory the owner approved',
        sources: [for (final m in approvedMemory.take(3)) 'memory:$m'],
        created: at.millisecondsSinceEpoch,
      ));
    }
    return out;
  }

  // Adds suggestions that are not already waiting, and never re-adds a dismissed one.
  Future<int> refresh({List<String> approvedMemory = const []}) async {
    final fresh = generate(approvedMemory: approvedMemory);
    var added = 0;
    for (final s in fresh) {
      final seen = suggestions.any((x) => x.id == s.id && x.state != SuggestionState.dismissed);
      if (seen) continue;
      if (suggestions.any((x) => x.id == s.id && x.state == SuggestionState.dismissed)) continue;
      suggestions.insert(0, s);
      added++;
    }
    while (suggestions.length > keepSuggestions) {
      suggestions.removeLast();
    }
    if (added > 0) await save();
    return added;
  }

  List<Suggestion> get proposed => suggestions.where((s) => s.state == SuggestionState.proposed).toList();

  // Accepting a suggestion only marks it accepted and hands the text back to the caller.
  // No job is created, no message is sent, nothing is executed here.
  Future<String?> accept(String id) async {
    for (final s in suggestions) {
      if (s.id != id) continue;
      s.state = SuggestionState.accepted;
      await save();
      return s.body;
    }
    return null;
  }

  Future<bool> dismiss(String id) async {
    for (final s in suggestions) {
      if (s.id != id) continue;
      s.state = SuggestionState.dismissed;
      await save();
      return true;
    }
    return false;
  }

  String stats() {
    final p = proposed;
    return '${profile.activeProjects.length} active projects, ${profile.goals.length} goals, '
        '${profile.preferences.length} preferences, ${p.length} suggestion(s) waiting for you';
  }
}
