import 'harness.dart';
import '../lib/memory_engine.dart';

// Isolated storage for the sync test: two devices, two lists, no shared plugin store.
class ListBackend implements MemoryBackend {
  final List<MemoryItem> data;
  ListBackend([List<MemoryItem>? start]) : data = start ?? [];
  @override
  Future<List<MemoryItem>> load() async => [for (final i in data) i.copy()];
  @override
  Future<void> save(List<MemoryItem> items) async {
    data
      ..clear()
      ..addAll(items);
  }
}

Future<void> run(Harness h) async {
  h.group('Memory: embeddings, retrieval, privacy, sync, migration');
  final mem = MemoryEngine();
  await mem.load();

  await mem.add('My computer is a Huawei laptop with 8 GB of RAM.', kind: MemoryKind.fact, approved: true, importance: 0.8);
  await mem.add('The owner lives in South Africa and works on Android apps.', approved: true);
  await mem.add('The owner prefers short answers without code comments.', kind: MemoryKind.preference, approved: true, importance: 0.9);
  await mem.add('Draft note from the web: LiteRT 0.17 was released.', source: 'web');
  h.t('memories are stored', mem.active.length == 4, mem.stats());

  // ---------------------------------------------------------------- embeddings
  final e = const LocalEmbedder();
  h.t('the embedder is deterministic', LocalEmbedder.cosine(e.embed('hello world'), e.embed('hello world')) > 0.99);
  h.t('unrelated text scores low', LocalEmbedder.cosine(e.embed('banana bread recipe'), e.embed('github actions failure')) < 0.2);
  h.t('synonyms are expanded (laptop == computer)', LocalEmbedder.cosine(e.embed('laptop'), e.embed('computer')) > 0.9);
  h.t('word order still matters for pairs', LocalEmbedder.cosine(e.embed('red car'), e.embed('blue car')) < 0.99);

  // ---------------------------------------------------------------- retrieval
  final laptop = mem.search('what laptop do I use?');
  h.t('semantic search finds the memory that shares no exact word', laptop.isNotEmpty && laptop.first.item.text.contains('Huawei'), laptop.isEmpty ? 'nothing' : laptop.first.item.text);
  h.t('similarity is reported with the hit', laptop.first.similarity > 0.1, '${laptop.first.similarity}');
  final style = mem.search('how should answers look?');
  h.t('a preference is recalled for a style question', style.any((x) => x.item.kind == MemoryKind.preference), style.map((x) => x.item.text).join(' | '));
  h.t('nonsense returns nothing', mem.search('quantum chromodynamics').isEmpty);
  h.t('a draft is not recalled by default', mem.search('LiteRT release').every((x) => x.item.source != 'web'));
  h.t('a draft is recalled when drafts are allowed', mem.search('LiteRT release', includeDrafts: true).isNotEmpty);

  final block = mem.promptBlock('what laptop do I use');
  h.t('prompt block is formatted for a system prompt', block.contains('What you remember') && block.contains('Huawei'), block);
  h.t('prompt block respects its size limit', mem.promptBlock('laptop computer owner', maxChars: 40).length < 200);

  // ---------------------------------------------------------------- privacy
  final priv = await mem.add('My bank PIN reminder is in the drawer.', private: true, approved: true);
  h.t('a private memory is stored', priv != null);
  h.t('private memories are skipped when not allowed', mem.search('bank pin drawer', includePrivate: false).isEmpty);
  h.t('private memories are found when allowed', mem.search('bank pin drawer').isNotEmpty);
  final bundle = mem.exportForSync();
  final exported = (bundle['items'] as List).map((x) => Map<String, dynamic>.from(x as Map)).toList();
  h.t('private memories are never exported', exported.every((x) => x['private'] != true) && exported.length == 4, '${exported.length} exported');

  final secret = await mem.add('My GitHub token is ghp_abcdefghijklmnopqrstuvwxyz0123456789 keep it safe');
  h.t('a secret is redacted before it is stored', secret != null && !secret.text.contains('ghp_'), secret?.text ?? 'not stored');
  h.t('the redacted memory says something was removed', secret!.text.contains('[token removed]'), secret.text);

  // ---------------------------------------------------------------- duplicates and supersede
  final before = mem.active.length;
  await mem.add('My computer is a Huawei laptop with 8 GB of RAM.');
  h.t('the same fact is not stored twice', mem.active.length == before, '${mem.active.length}');
  final oldId = mem.active.firstWhere((i) => i.text.contains('Huawei')).id;
  final newer = await mem.supersede(oldId, 'My computer is a Lenovo laptop with 16 GB of RAM.', approved: true);
  h.t('supersede creates the new memory', newer != null && mem.active.any((i) => i.text.contains('Lenovo')));
  h.t('supersede deactivates the old memory', !mem.active.any((i) => i.text.contains('Huawei')));
  h.t('supersede keeps the history', mem.items.any((i) => i.id == oldId && !i.active));
  h.t('retrieval returns the newer value', mem.search('laptop ram').first.item.text.contains('Lenovo'));

  // ---------------------------------------------------------------- conflicts
  final c = MemoryEngine();
  await c.load();
  await c.add('The owner uses a Samsung phone.', approved: true);
  await c.add('The owner uses a Samsung phone only.', approved: true);
  await c.add('The owner likes long walks.', approved: true);
  final conf = c.conflicts();
  h.t('near-identical memories are flagged as a conflict', conf.isNotEmpty, conf.map((x) => x.describe).join(' | '));
  h.t('unrelated memories are not a conflict', conf.every((x) => !x.describe.contains('walks')));
  await c.resolveConflict(conf.first.a.id, conf.first.b.id);
  h.t('resolving a conflict deactivates the loser', c.conflicts().isEmpty, '${c.active.length} active');

  // ---------------------------------------------------------------- sync
  final phone = MemoryEngine(backend: ListBackend());
  await phone.load();
  await phone.add('The owner is building Vision.', approved: true);
  await phone.add('A private phone-only note about the bank.', approved: true, private: true);
  final laptopMem = MemoryEngine(backend: ListBackend());
  await laptopMem.load();
  final r1 = laptopMem.merge(phone.exportForSync());
  h.t('sync adds the other device memories', r1.added >= 1 && laptopMem.active.isNotEmpty, r1.summary);
  h.t('sync never brings a private memory across', laptopMem.active.every((i) => !i.text.contains('bank')), r1.summary);

  final older = MemoryItem(id: 'x1', text: 'Old laptop value', created: 1000, updated: 1000, approved: true);
  final newerRemote = MemoryItem(id: 'x1', text: 'New laptop value', created: 1000, updated: 5000, approved: true);
  final m1 = MemoryEngine();
  m1.items.add(older);
  final r2 = m1.merge({
    'items': [newerRemote.toJson()]
  });
  h.t('newer remote wins in a merge', m1.byId('x1')!.text == 'New laptop value' && r2.updated == 1, r2.summary);
  h.t('the change is reported as a conflict for the owner', r2.conflicts.isNotEmpty, r2.conflicts.join(' | '));
  final r3 = m1.merge({
    'items': [older.toJson()]
  });
  h.t('older remote does not overwrite local', m1.byId('x1')!.text == 'New laptop value' && r3.skipped == 1, r3.summary);

  // ---------------------------------------------------------------- persistence
  await mem.forget(secret.id);
  h.t('forget removes the memory', mem.byId(secret.id) == null);
  final reloaded = MemoryEngine();
  await reloaded.load();
  h.t('memories survive a reload through the backend', reloaded.active.length == mem.active.length, '${reloaded.active.length} vs ${mem.active.length}');
  h.t('retrieval works after a reload', reloaded.search('laptop ram').isNotEmpty);

  // ---------------------------------------------------------------- migration from the old format
  final legacy = '- Owner name is Sipho\n- Uses a Huawei phone\n- Wants short answers';
  final mig = MemoryEngine();
  await mig.load();
  final report = await mig.migrateLegacyNotes(legacy);
  h.t('every old fact is migrated', report.found == 3 && report.migrated == 3, report.summary);
  h.t('migration is verified only when nothing is missing', report.verified);
  h.t('migrated facts are approved and searchable', mig.search('what phone does the owner use').isNotEmpty);
  final bad = const MigrationReport(found: 3, migrated: 2, missing: ['x']);
  h.t('an incomplete migration is not verified and says why', !bad.verified && bad.summary.contains('NOT verified'), bad.summary);

  h.t('stats describe the memory honestly', mig.stats().contains('memories'), mig.stats());
}
