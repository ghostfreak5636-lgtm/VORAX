import 'package:shared_preferences/shared_preferences.dart';

import '../lib/memory_distiller.dart';
import '../lib/memory_engine.dart';
import 'harness.dart';

// A memory the model wrote is only a draft until the owner approves it. These checks make sure
// a bad answer cannot become a permanent fact.
Future<void> run(Harness h) async {
  h.group('Distiller: reading facts out of an answer');

  final good = MemoryDistiller.parse(
    '{"facts":[{"text":"Builds VORAX on a Samsung phone","kind":"project","importance":0.9},'
    '{"text":"Prefers short answers","kind":"preference","importance":0.7}]}',
  );
  h.t('two facts are read', good.length == 2, '${good.length}');
  h.t('the kind is kept', good.first.kind == MemoryKind.project, good.first.kind.name);
  h.t('the importance is kept', good.first.importance == 0.9);
  h.t('a bare string is accepted', MemoryDistiller.parse('{"facts":["Uses Gradle for releases"]}').single.text == 'Uses Gradle for releases');

  h.t('a fenced answer is read', MemoryDistiller.parse('```json\n{"facts":[{"text":"Lives in Johannesburg"}]}\n```').single.text == 'Lives in Johannesburg');
  h.t('prose around the JSON is ignored', MemoryDistiller.parse('Here: {"facts":[{"text":"Ships on Fridays"}]} hope that helps').length == 1);
  h.t('nothing durable means nothing', MemoryDistiller.parse('{"facts":[]}').isEmpty);
  h.t('a broken answer means nothing', MemoryDistiller.parse('{"facts":[{"text":').isEmpty);
  h.t('an answer with no JSON means nothing', MemoryDistiller.parse('I found no facts.').isEmpty);

  final mixed = MemoryDistiller.parse('{"facts":['
      '{"text":"Uses a Samsung phone"},"Uses a Samsung phone",'
      '{"text":"What is the release date?"},'
      '{"text":"The assistant is helpful"},'
      '{"text":"I like it"},'
      '{"text":"short"},'
      '{"text":"${'x' * 300}"},'
      '{"text":"Wants offline speech to work"}]}');
  h.t('the same fact is not kept twice', mixed.where((f) => f.text == 'Uses a Samsung phone').length == 1);
  h.t('a question is not a fact', !mixed.any((f) => f.text.contains('release date')));
  h.t('a fact about the assistant is not kept', !mixed.any((f) => f.text.startsWith('The assistant')));
  h.t('a fact starting with "I" is not kept', !mixed.any((f) => f.text.startsWith('I ')));
  h.t('a fact that is too short is dropped', !mixed.any((f) => f.text == 'short'));
  h.t('a fact that is too long is dropped', !mixed.any((f) => f.text.length > 240));
  h.t('a good fact survives a mixed answer', mixed.any((f) => f.text == 'Wants offline speech to work'), '${mixed.map((f) => f.text)}');

  final many = MemoryDistiller.parse('{"facts":[${List.generate(12, (i) => '{"text":"Fact number $i is real"}').join(',')}]}');
  h.t('a flood of facts is capped', many.length == MemoryDistiller.maxFacts, '${many.length}');

  h.group('Distiller: a draft is not a memory until it is approved');
  final prefs = await SharedPreferences.getInstance();
  await prefs.clear();
  final engine = MemoryEngine();
  await engine.load();

  final added = await MemoryDistiller.save(engine, good);
  h.t('drafts are saved', added == 2, '$added');
  h.t('a draft is not approved', engine.active.every((m) => !m.approved));
  h.t('the count of drafts waiting is right', MemoryDistiller.waiting(engine) == 2, '${MemoryDistiller.waiting(engine)}');

  final again = await MemoryDistiller.save(engine, good);
  h.t('saving the same facts twice adds nothing', again == 0, '$again');

  await engine.approve(good.first.text.isEmpty ? '' : engine.active.first.id);
  h.t('approving one leaves one waiting', MemoryDistiller.waiting(engine) == 1, '${MemoryDistiller.waiting(engine)}');

  h.group('Distiller: when it is worth asking at all');
  h.t('a long first-person message is worth it', MemoryDistiller.worthDistilling('I build VORAX on my phone and I release with Gradle every Friday'));
  h.t('a short message is not', !MemoryDistiller.worthDistilling('I use Gradle'));
  h.t('a question is not', !MemoryDistiller.worthDistilling('Do you remember what I told you about my release process?'));
  h.t('a message about nothing personal is not', !MemoryDistiller.worthDistilling('Run the tests again please and show me the output of the helper'));

  final prompt = MemoryDistiller.prompt(['Uses a Samsung phone']);
  h.t('the prompt lists what is already known', prompt.contains('Uses a Samsung phone'));
  h.t('the prompt asks for JSON only', prompt.contains('Answer with JSON only'));
  h.t('the prompt forbids repeats', prompt.contains('do not repeat'));
}
