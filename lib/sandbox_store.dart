import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'sandbox.dart';

// PROJECTS THAT WAIT FOR YOU.
// A sandbox project is a few files and an entry point. They are kept on the phone so a program
// written on the bus is still there tonight. Old ones are dropped rather than growing forever,
// and the owner is told which one was dropped.

class SandboxProject {
  final String id;
  String name;
  RunLang lang;
  Map<String, String> files;
  String entry;
  int updated;

  SandboxProject({
    required this.id,
    required this.name,
    required this.lang,
    required this.files,
    required this.entry,
    int? updated,
  }) : updated = updated ?? DateTime.now().millisecondsSinceEpoch;

  int get chars => files.values.fold(0, (a, b) => a + b.length);

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'lang': lang.name,
        'files': files,
        'entry': entry,
        'updated': updated,
      };

  static SandboxProject? fromJson(Map<String, dynamic> j) {
    final filesRaw = j['files'];
    if (filesRaw is! Map || filesRaw.isEmpty) return null;
    final files = <String, String>{};
    filesRaw.forEach((k, v) {
      if (v is String) files[k.toString()] = v;
    });
    if (files.isEmpty) return null;
    final entry = (j['entry'] ?? '').toString();
    return SandboxProject(
      id: (j['id'] ?? '').toString(),
      name: (j['name'] ?? 'untitled').toString(),
      lang: runLangFrom((j['lang'] ?? 'js').toString()),
      files: files,
      entry: files.containsKey(entry) ? entry : files.keys.first,
      updated: (j['updated'] as num?)?.toInt(),
    );
  }

  // The same project saved twice replaces the first, so a name means one project.
  bool sameAs(SandboxProject other) => name.trim().toLowerCase() == other.name.trim().toLowerCase();
}

class SandboxStore {
  static const String key = 'vision_sandbox_projects_v1';
  static const int keep = 12;

  final List<SandboxProject> projects;

  SandboxStore({List<SandboxProject>? projects}) : projects = projects ?? <SandboxProject>[];

  static Future<SandboxStore> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(key);
      if (raw == null || raw.isEmpty) return SandboxStore();
      final out = <SandboxProject>[];
      for (final e in (jsonDecode(raw) as List)) {
        final proj = SandboxProject.fromJson(Map<String, dynamic>.from(e as Map));
        if (proj != null) out.add(proj);
      }
      return SandboxStore(projects: out);
    } catch (_) {
      return SandboxStore();
    }
  }

  Future<void> save() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(key, jsonEncode([for (final s in projects) s.toJson()]));
    } catch (_) {}
  }

  // Returns the name of a project that had to be dropped, or null.
  Future<String?> put(SandboxProject project) async {
    projects.removeWhere((p) => p.sameAs(project) || p.id == project.id);
    projects.insert(0, project);
    String? dropped;
    while (projects.length > keep) {
      dropped = projects.removeLast().name;
    }
    await save();
    return dropped;
  }

  SandboxProject? byId(String id) {
    for (final p in projects) {
      if (p.id == id) return p;
    }
    return null;
  }

  Future<bool> remove(String id) async {
    final before = projects.length;
    projects.removeWhere((p) => p.id == id);
    if (projects.length == before) return false;
    await save();
    return true;
  }

  String stats() => projects.isEmpty ? 'nothing saved yet' : '${projects.length} saved · newest ${projects.first.name}';
}
