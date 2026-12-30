import 'harness.dart';
import '../lib/audit.dart';

Future<void> run(Harness h) async {
  h.group('Audit: one log, central redaction');
  final log = AuditLog();
  await log.load();
  await log.clear();

  await log.record(kind: AuditKind.webSearch, actor: 'vision', action: 'web_search', params: {'query': 'android foreground service limits'}, durationMs: 820);
  await log.record(
    kind: AuditKind.codeRun,
    actor: 'vision',
    action: 'run_code',
    params: {'lang': 'py', 'code': 'print(1)', 'token': 'ghp_abcdefghijklmnopqrstuvwxyz0123456789'},
    result: 'error',
    durationMs: 1500,
    error: 'SyntaxError: invalid syntax',
  );
  await log.record(kind: AuditKind.desktop, actor: 'jarvis', action: 'click', params: {'x': 10, 'y': 20}, approval: 'approved', durationMs: 120);
  h.t('actions are recorded', log.entries.length == 3, '${log.entries.length}');
  final entry = log.entries.first;
  h.t('an entry carries time, actor, action and duration', entry.at > 0 && entry.actor == 'vision' && entry.action == 'web_search' && entry.durationMs == 820);
  h.t('an entry prints as one readable line', entry.line.contains('webSearch') && entry.line.contains('vision') && entry.line.contains('820ms'), entry.line);

  // ---------------------------------------------------------------- redaction
  final codeRun = log.entries[1];
  h.t('a token in a parameter is removed', !codeRun.params.contains('ghp_'), codeRun.params);
  h.t('a parameter named token is hidden entirely', codeRun.params.contains('[hidden]'), codeRun.params);
  h.t('normal parameters are kept', log.entries.first.params.contains('foreground service'), log.entries.first.params);
  h.t('nested values are redacted too', !AuditRedactor.params({'outer': {'inner': 'key AIzaSyA1234567890abcdefghijklmnopqrstuv'}}).contains('AIza'));
  h.t('secret-looking key names are detected', AuditRedactor.looksSecret('api_key') && AuditRedactor.looksSecret('Authorization') && AuditRedactor.looksSecret('user_password'));
  h.t('ordinary key names are not treated as secrets', !AuditRedactor.looksSecret('query') && !AuditRedactor.looksSecret('url'));
  final long = AuditRedactor.params({'body': 'x' * 5000});
  h.t('long values are cut, with the real length shown', long.contains('chars)') && long.length < 900, '${long.length} chars');
  h.t('an error message is redacted before storage', !log.entries[1].error.contains('ghp_'), log.entries[1].error);

  // ---------------------------------------------------------------- query and export
  h.t('filtering by kind works', log.query(kind: AuditKind.desktop).length == 1);
  h.t('filtering by result works', log.query(result: 'error').length == 1);
  h.t('newest entries come first', log.query().first.kind == AuditKind.desktop, log.query().first.kind.name);
  h.t('a limit is respected', log.query(limit: 2).length == 2);
  h.t('the export is readable text', log.exportText().contains('Vision audit log') && log.exportText().contains('run_code'), log.exportText().split('\n').first);
  h.t('stats summarise by kind and result', log.stats().contains('3 actions') && log.stats().contains('error 1'), log.stats());
  h.t('an empty log says so', AuditLog().stats().contains('No audited actions'));

  // ---------------------------------------------------------------- persistence
  final reloaded = AuditLog();
  await reloaded.load();
  h.t('the log survives a reload', reloaded.entries.length == 3, '${reloaded.entries.length}');
  h.t('redaction survives the reload', !reloaded.entries[1].params.contains('ghp_'));
  await reloaded.clear();
  final cleared = AuditLog();
  await cleared.load();
  h.t('clearing removes the stored log', cleared.entries.isEmpty);
}
