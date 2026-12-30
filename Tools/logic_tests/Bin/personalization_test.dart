import 'harness.dart';
import '../lib/personalization.dart';

Future<void> run(Harness h) async {
  h.group('Personalisation: profile, goals, drafts that never self-execute');
  final p = Personalizer();
  await p.setOwner(name: 'Sipho', language: 'en', timezone: 'Africa/Johannesburg');
  h.t('the owner profile is stored', p.profile.name == 'Sipho' && p.profile.timezone.startsWith('Africa'), p.profile.summary);
  h.t('a too short goal is refused', !await p.addGoal('ab'));
  h.t('a goal is added', await p.addGoal('Ship Vision 2.1'));
  h.t('the same goal is not added twice', !await p.addGoal('ship vision 2.1'));
  h.t('a goal can be removed', await p.removeGoal('Ship Vision 2.1') && p.profile.goals.isEmpty);
  await p.addGoal('Ship Vision 2.1');
  await p.setPreference('answer style', 'short, no code comments');
  h.t('preferences are stored', p.profile.preferences['answer style'] == 'short, no code comments');
  final project = await p.addProject('VORAX app', summary: 'Flutter + OMNILINK gateway');
  h.t('a project is added and active', p.profile.activeProjects.length == 1 && project.name == 'VORAX app');
  await p.setProjectStatus(project.id, ProjectStatus.paused);
  h.t('a project can be paused', p.profile.activeProjects.isEmpty);
  await p.setProjectStatus(project.id, ProjectStatus.active);

  // ---------------------------------------------------------------- suggestions are drafts
  final drafts = p.generate(approvedMemory: ['the owner uses a Huawei phone']);
  h.t('an active project produces a draft', drafts.any((d) => d.kind == 'draft' && d.title.contains('VORAX')), drafts.map((d) => d.title).join(' | '));
  h.t('a goal with no project produces a first-step draft', drafts.any((d) => d.title.contains('Ship Vision')));
  h.t('approved memory produces a reminder with sources', drafts.any((d) => d.kind == 'reminder' && d.sources.any((s) => s.startsWith('memory:'))));
  h.t('every suggestion names where it came from', drafts.every((d) => d.reason.isNotEmpty && d.sources.isNotEmpty));
  h.t('every suggestion needs an owner action', drafts.every((d) => d.needsOwnerAction));

  final added = await p.refresh(approvedMemory: ['the owner uses a Huawei phone']);
  h.t('refresh stores the suggestions', added == drafts.length && p.proposed.length == drafts.length, '$added');
  final again = await p.refresh(approvedMemory: ['the owner uses a Huawei phone']);
  h.t('refresh does not duplicate suggestions', again == 0 && p.proposed.length == drafts.length);

  // ---------------------------------------------------------------- accepting does nothing else
  final jobsBefore = p.profile.projects.length;
  final acceptedText = await p.accept(p.proposed.first.id);
  h.t('accepting returns the draft text', acceptedText != null && acceptedText.isNotEmpty);
  h.t('accepting marks the suggestion accepted', p.proposed.length == drafts.length - 1);
  h.t('accepting creates no job, project or message', p.profile.projects.length == jobsBefore && p.profile.goals.length == 1);
  final dismissed = await p.dismiss(p.proposed.first.id);
  h.t('a suggestion can be dismissed', dismissed && p.proposed.length == drafts.length - 2);
  await p.refresh(approvedMemory: ['the owner uses a Huawei phone']);
  h.t('a dismissed suggestion is not offered again', p.proposed.length == drafts.length - 2);
  h.t('accepting an unknown suggestion returns nothing', await p.accept('nope') == null);

  // ---------------------------------------------------------------- persistence
  await p.save();
  final loaded = await Personalizer.load();
  h.t('the profile survives a reload', loaded.profile.name == 'Sipho' && loaded.profile.goals.length == 1);
  h.t('suggestions survive a reload with their state', loaded.suggestions.any((s) => s.state == SuggestionState.accepted));
  h.t('stats describe the profile honestly', loaded.stats().contains('active projects'), loaded.stats());
}
