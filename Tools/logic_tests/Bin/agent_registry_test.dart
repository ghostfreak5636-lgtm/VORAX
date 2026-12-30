import '../lib/agent_registry.dart';
import 'harness.dart';

// A mission picked EDITH, the engine answered 404 Unknown model "edith", and five steps were
// spent on a name nobody had registered. The list must come from the engine, and a ticked name
// must be matched to the engine's own spelling before it is sent.
Future<void> run(Harness h) async {
  const models = '''
{"object":"list","data":[
 {"id":"auto","object":"model","owned_by":"gateway"},
 {"id":"JARVIS","object":"model","owned_by":"agent"},
 {"id":"FRIDAY","object":"model","owned_by":"agent"},
 {"id":"ULTRON","object":"model","owned_by":"agent"},
 {"id":"Gemini/gemini-2.5-flash","object":"model","owned_by":"provider"}
]}''';

  h.group('Agent registry: who the engine has');
  final names = AgentRegistry.agentNames(models);
  h.t('only agents are listed', names.length == 3, '$names');
  h.t('the gateway itself is not an agent', !names.contains('auto'), '$names');
  h.t('providers are not agents', !names.any((n) => n.contains('Gemini')), '$names');
  h.t('the order is kept', names.first == 'JARVIS', '$names');
  h.t('broken json is an empty list', AgentRegistry.agentNames('not json').isEmpty);
  h.t('a body without data is an empty list', AgentRegistry.agentNames('{"object":"list"}').isEmpty);
  h.t('a data list of junk is skipped', AgentRegistry.agentNames('{"data":[1,"x",null]}').isEmpty);

  h.group('Agent registry: matching a ticked name');
  final ok = AgentRegistry.resolve(['jarvis', 'ULTRON'], names);
  h.t('a lower case tick finds the agent', ok.known.contains('JARVIS'), '${ok.known}');
  h.t('the engine spelling is used', ok.known.first == 'JARVIS', '${ok.known}');
  h.t('nothing is unknown when all are there', ok.unknown.isEmpty, '${ok.unknown}');

  final bad = AgentRegistry.resolve(['JARVIS', 'EDITH'], names);
  h.t('an agent the engine does not have is unknown', bad.unknown.contains('EDITH'), '${bad.unknown}');
  h.t('the ones it has are still known', bad.known.contains('JARVIS'), '${bad.known}');

  final dup = AgentRegistry.resolve(['jarvis', 'JARVIS'], names);
  h.t('the same agent twice is listed once', dup.known.length == 1, '${dup.known}');

  final trimmed = AgentRegistry.resolve([' FRIDAY '], names);
  h.t('spaces around a name are ignored', trimmed.known.contains('FRIDAY'), '${trimmed.known}');

  h.group('Agent registry: what the owner is told');
  final w = AgentRegistry.warning(['EDITH'], names);
  h.t('the missing name is in the warning', w.contains('EDITH'), w);
  h.t('it says the agent is not registered', w.contains('not registered'), w);
  h.t('it lists what the engine does have', w.contains('JARVIS'), w);
  h.t('it says what to do', w.toLowerCase().contains('untick'), w);
  h.t('no warning when nothing is missing', AgentRegistry.warning(const [], names).isEmpty);
  h.t('several missing names are plural', AgentRegistry.warning(['EDITH', 'MARINER'], names).contains('are not registered'),
      AgentRegistry.warning(['EDITH', 'MARINER'], names));
  h.t('an empty engine list is said plainly',
      AgentRegistry.warning(['EDITH'], const []).contains('listed no agents'),
      AgentRegistry.warning(['EDITH'], const []));
}
