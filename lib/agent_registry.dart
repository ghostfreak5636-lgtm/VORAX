import 'dart:convert';

// WHO THE ENGINE ACTUALLY HAS.
// The mission screen offered a fixed list of names (JARVIS, EDITH, …) and sent whatever was
// ticked. When the engine does not have that agent it answers 404 Unknown model, and the mission
// burns a step on a name nobody registered. So the list comes from the engine, and a ticked name
// is matched to the engine's own spelling before anything is sent.

class AgentRegistry {
  // /v1/models returns every model the gateway can serve. The agents are the ones it owns as
  // "agent"; providers come back as their own owner name.
  static List<String> agentNames(String body) {
    dynamic j;
    try {
      j = jsonDecode(body);
    } catch (_) {
      return const [];
    }
    final data = j is Map ? j['data'] : null;
    if (data is! List) return const [];
    final out = <String>[];
    for (final m in data) {
      if (m is! Map) continue;
      final id = (m['id'] ?? '').toString();
      final owner = (m['owned_by'] ?? '').toString().toLowerCase();
      if (id.isEmpty) continue;
      if (owner == 'agent' || owner == 'agents') out.add(id);
    }
    return out;
  }

  // Ticked names that the engine has, in the engine's spelling, and the ones it does not have.
  static ({List<String> known, List<String> unknown}) resolve(List<String> wanted, List<String> available) {
    final byLower = {for (final a in available) a.toLowerCase(): a};
    final known = <String>[];
    final unknown = <String>[];
    for (final w in wanted) {
      final hit = byLower[w.trim().toLowerCase()];
      if (hit == null) {
        unknown.add(w);
      } else if (!known.contains(hit)) {
        known.add(hit);
      }
    }
    return (known: known, unknown: unknown);
  }

  // What to tell the owner when a ticked agent is not there. Empty when everything is fine.
  static String warning(List<String> unknown, List<String> available) {
    if (unknown.isEmpty) return '';
    final names = unknown.join(', ');
    final has = available.isEmpty ? 'the engine listed no agents' : 'the engine has ${available.join(', ')}';
    return '$names ${unknown.length == 1 ? 'is' : 'are'} not registered in OMNILINK ($has). '
        'Untick ${unknown.length == 1 ? 'it' : 'them'} or register the agent in the engine.';
  }
}
