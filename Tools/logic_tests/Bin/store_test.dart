import 'package:shared_preferences/shared_preferences.dart';

import '../lib/helper_client.dart';
import '../lib/helper_store.dart';
import '../lib/overnight.dart';
import '../lib/sandbox.dart';
import '../lib/sandbox_store.dart';
import '../lib/schedule_engine.dart';
import 'harness.dart';
import '../lib/models.dart';

// Saved projects and the overnight sweep. Both are storage plus rules, so both can be checked
// without a phone: what survives, what is dropped, and what is never claimed.
Future<void> run(Harness h) async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.clear();

  h.group('Sandbox projects: kept, replaced, and never silently lost');
  final store = SandboxStore();
  final dropped = await store.put(SandboxProject(id: '1', name: 'Parser', lang: RunLang.js, files: {'main.js': 'console.log(1)'}, entry: 'main.js'));
  h.t('a project is saved', store.projects.length == 1 && dropped == null);
  h.t('nothing is dropped when there is room', dropped == null);

  await store.put(SandboxProject(id: '2', name: 'parser', lang: RunLang.python, files: {'main.py': 'print(1)'}, entry: 'main.py'));
  h.t('the same name replaces, it does not duplicate', store.projects.length == 1, '${store.projects.length}');
  h.t('the newer version wins', store.projects.first.lang == RunLang.python);

  final again = await SandboxStore.load();
  h.t('projects survive a restart', again.projects.length == 1 && again.projects.first.files.containsKey('main.py'));
  h.t('the entry file survives', again.projects.first.entry == 'main.py');

  for (var i = 0; i < SandboxStore.keep + 3; i++) {
    await store.put(SandboxProject(id: 'x$i', name: 'p$i', lang: RunLang.js, files: {'main.js': 'x'}, entry: 'main.js'));
  }
  h.t('the list is capped', store.projects.length == SandboxStore.keep, '${store.projects.length}');
  h.t('the newest is first', store.projects.first.name == 'p${SandboxStore.keep + 2}', store.projects.first.name);
  final overflow = await store.put(SandboxProject(id: 'last', name: 'last', lang: RunLang.js, files: {'main.js': 'x'}, entry: 'main.js'));
  h.t('the owner is told what was dropped', overflow != null && overflow.isNotEmpty, '$overflow');

  h.t('a saved project can be removed', await store.remove('last'));
  h.t('removing something unknown reports it', !await store.remove('nope'));
  h.t('stats mention the newest project', store.stats().contains('saved'));

  h.group('Sandbox projects: a broken record is skipped, not fatal');
  final recovered = SandboxStore(projects: [
    if (SandboxProject.fromJson({'id': 'a', 'name': 'good', 'files': {'main.js': 'x'}, 'entry': 'main.js'}) != null)
      SandboxProject.fromJson({'id': 'a', 'name': 'good', 'files': {'main.js': 'x'}, 'entry': 'main.js'})!,
  ]);
  h.t('a record without files is refused', SandboxProject.fromJson({'id': 'b', 'name': 'bad'}) == null);
  h.t('a record with no matching entry falls back to the first file',
      SandboxProject.fromJson({'id': 'c', 'name': 'c', 'files': {'a.js': 'x'}, 'entry': 'gone.js'})?.entry == 'a.js');
  h.t('a good record loads', recovered.projects.single.name == 'good');

  h.group('Overnight sweep: scheduled once, described honestly');
  final engine = ScheduleEngine();
  h.t('nothing is scheduled at first', !Overnight.alreadyThere(engine));
  h.t('installing works', await Overnight.install(engine));
  h.t('installing twice is refused', !await Overnight.install(engine));
  h.t('exactly one sweep exists', engine.jobs.where((j) => j.title == Overnight.title).length == 1, '${engine.jobs.length}');
  h.t('the sweep is daily at 02:00', engine.jobs.single.hour == 2 && engine.jobs.single.minute == 0);
  h.t('the sweep has a real prompt', engine.jobs.single.prompt.contains('overnight sweep'));

  final now = DateTime(2026, 12, 30, 14, 52);
  final desc = Overnight.describe(engine, now);
  h.t('the next run is described, not invented', desc.startsWith('next 31/12 at 02:00'), desc);
  engine.jobs.single.enabled = false;
  h.t('a paused sweep says so', Overnight.describe(engine, now) == 'paused');
  h.t('an absent sweep says so', Overnight.describe(ScheduleEngine(), now) == 'not scheduled');

  await Overnight.keepReport('Broken: none.\nNeeds you: nothing.\nNext: keep going.', at: 1700000000000, ok: true);
  final report = await Overnight.lastReport();
  h.t('the last report is kept', report != null && report['text'].toString().contains('Broken: none'));
  h.t('the report keeps its time', report?['at'] == 1700000000000);

  h.group('Laptop link: remembered, shown, and forgotten');
  h.t('nothing is remembered at first', await HelperStore.load() == null);
  await HelperStore.save(const HelperLink(address: 'http://192.168.0.33:8799', key: 'abcdefghijklmnopqrstuvwx', platform: 'win32', protocol: 2, lastOk: 1700000000000));
  final link = await HelperStore.load();
  h.t('the link survives a restart', link != null && link.address == 'http://192.168.0.33:8799');
  h.t('the key survives too', link?.key == 'abcdefghijklmnopqrstuvwx');
  h.t('the platform is remembered', link?.platform == 'win32');
  h.t('the link counts as complete', link?.complete == true);
  h.t('the label is the host, never the key', link?.label == '192.168.0.33', '${link?.label}');
  await HelperStore.clear();
  h.t('forgetting really forgets', await HelperStore.load() == null);

  h.t('a link without a key is refused', HelperLink.fromJson({'address': 'http://x:8799', 'key': 'short'}) == null);
  h.t('a link without an address is refused', HelperLink.fromJson({'key': 'abcdefghijklmnopqrstuvwx'}) == null);
  h.t('a short key is not complete', const HelperLink(address: 'http://x:8799', key: 'short').complete == false);

  h.group('Capabilities: an old helper is marked, a normal one is not');
  final normal = HelperCapabilities.fromJson({
    'ok': true,
    'protocol_version': 2,
    'features': ['session_scoped_requests', 'owner_approval'],
    'limitations': ['one physical Windows desktop'],
    'platform': 'win32',
  });
  h.t('a current helper is not marked old', !normal.legacy);
  h.t('its limitations are kept as notes', normal.limitations.single.contains('physical'));
  h.t('it supports sessions', normal.supportsSessions);
  final fallback = HelperCapabilities(ok: true, protocol: 1, features: const <String>{}, limitations: const [], platform: 'win32', legacy: true);
  h.t('the fallback is marked old', fallback.legacy);
  h.t('the fallback claims no sessions', !fallback.supportsSessions);
  h.t('the fallback claims no file operations', !fallback.supportsFileOps);

  h.group('Threads: order that does not shuffle');
  Thread thread(String id, int at) => Thread(id, 'chat $id', 'p', [], updatedAt: at);
  final list = [thread('a', 10), thread('b', 30), thread('c', 20)];
  final ordered = Thread.ordered(list, 'a');
  h.t('the open chat is first', ordered.first.id == 'a', ordered.map((t) => t.id).join(','));
  h.t('the rest are newest first', ordered.map((t) => t.id).skip(1).join(',') == 'b,c', ordered.map((t) => t.id).join(','));
  h.t('the saved list is not changed', list.map((t) => t.id).join(',') == 'a,b,c', list.map((t) => t.id).join(','));
  final ties = Thread.ordered([thread('x', 5), thread('y', 5), thread('z', 5)], null);
  h.t('equal times keep their order', ties.map((t) => t.id).join(',') == 'x,y,z', ties.map((t) => t.id).join(','));
  final old = Thread.fromJson({'id': 'q', 'title': 't', 'providerName': 'p', 'msgs': []});
  h.t('a chat saved before this change still loads', old.updatedAt == 0 && old.id == 'q');
  final round = Thread.fromJson(thread('r', 99).toJson());
  h.t('the time survives a save and a load', round.updatedAt == 99, '${round.updatedAt}');
}
