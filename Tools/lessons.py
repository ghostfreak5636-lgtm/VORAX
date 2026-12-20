"""Lessons learned by Auto-fix, with evidence, and a check that stops the same mistake coming back.

  python3 tools/lessons.py check     scan lib/ for code that repeats a known mistake (exit 1 if found)
  python3 tools/lessons.py render    rewrite LESSONS.md from lessons.json

A lesson is only trusted as a CHECK when its pattern is proven: it must match the lines that were wrong and must not
match anything in the repaired code. A pattern that fails this proof is dropped and the lesson is kept as a note.
Written by the Auto-fix workflow. The self-update AI cannot edit this file or lessons.json (locked in lib/safety.dart).
"""
import datetime
import hashlib
import json
import os
import re
import sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), '..'))
LESSONS = os.path.join(ROOT, 'lessons.json')
MD = os.path.join(ROOT, 'LESSONS.md')
LIBDIR = os.path.join(ROOT, 'lib')
MAX_LESSONS = 60
# Python-only regex features: the app checks the same patterns with Dart, which does not have them.
NOT_PORTABLE = ('(?P', '(?i', '(?m', '(?s', '(?x', '(?#', '(?(', '\\Z', '\\A')


def load(path=LESSONS):
    try:
        with open(path, encoding='utf-8') as f:
            j = json.load(f)
        return j.get('lessons', []) if isinstance(j, dict) else j
    except Exception:
        return []


def save(lessons, path=LESSONS):
    with open(path, 'w', encoding='utf-8') as f:
        json.dump({'lessons': lessons}, f, indent=1, ensure_ascii=False)
        f.write('\n')


def parse_diff(text):
    """git diff -U0 output -> {file: {'removed': [...], 'added': [...]}}"""
    out, cur = {}, None
    for line in text.split('\n'):
        if line.startswith('+++ '):
            name = line[4:].strip()
            cur = name[2:] if name.startswith('b/') else name
            out.setdefault(cur, {'removed': [], 'added': []})
        elif line.startswith('--- '):
            continue
        elif cur and line.startswith('-'):
            out[cur]['removed'].append(line[1:])
        elif cur and line.startswith('+'):
            out[cur]['added'].append(line[1:])
    return out


def pattern_ok(pattern):
    if not pattern or len(pattern) > 160:
        return False, 'empty or too long'
    if any(x in pattern for x in NOT_PORTABLE):
        return False, 'uses a Python-only regex feature'
    try:
        rx = re.compile(pattern)
    except re.error as e:
        return False, 'does not compile: %s' % e
    if rx.search(''):
        return False, 'matches an empty line'
    if len(re.sub(r'[^A-Za-z0-9_]', '', pattern)) < 4:
        return False, 'too generic'
    return True, ''


def repo_lines(libdir=LIBDIR):
    for dirpath, _, files in os.walk(libdir):
        for n in sorted(files):
            if n.endswith('.dart'):
                p = os.path.join(dirpath, n)
                with open(p, encoding='utf-8', errors='replace') as f:
                    for i, line in enumerate(f, 1):
                        yield p, i, line.rstrip('\n')


def validate_pattern(pattern, removed, libdir=LIBDIR):
    """The proof: matches at least one wrong line, matches nothing in the repaired code."""
    ok, why = pattern_ok(pattern)
    if not ok:
        return False, why
    rx = re.compile(pattern)
    if not any(rx.search(l.strip()) or rx.search(l) for l in removed):
        return False, 'does not match the wrong lines it was made from'
    for p, i, line in repo_lines(libdir):
        if rx.search(line):
            return False, 'also matches current code (%s:%d)' % (os.path.relpath(p, ROOT), i)
    return True, ''


def make_id(code, rule):
    return hashlib.sha1(('%s|%s' % (code, rule)).encode('utf-8')).hexdigest()[:8]


def add_lesson(entry, path=LESSONS):
    ls = [l for l in load(path) if l.get('id') != entry['id']]
    ls.append(entry)
    ls = ls[-MAX_LESSONS:]
    save(ls, path)
    return ls


def render_md(lessons, path=MD):
    b = ['# Lessons learned (written by Auto-fix, with evidence)\n',
         'Each lesson is something that really broke the build in this repo. The pattern, when there is one, was proven on the broken code.\n']
    for l in reversed(lessons):
        b.append('## %s  %s' % (l.get('date', ''), l.get('rule', '')))
        b.append('- error: %s' % l.get('error', ''))
        b.append('- file: %s, status: %s, source: %s' % (l.get('file', ''), l.get('status', ''), l.get('source', 'autofix')))
        if l.get('removed'):
            b.append('- wrong: `%s`' % ' / '.join(x.strip() for x in l['removed'][:3]))
        if l.get('added'):
            b.append('- fixed: `%s`' % ' / '.join(x.strip() for x in l['added'][:3]))
        b.append('- check pattern: %s\n' % (('`%s`' % l['pattern']) if l.get('pattern') else 'none (note only)'))
    with open(path, 'w', encoding='utf-8') as f:
        f.write('\n'.join(b) + '\n')


def violations(lessons=None, libdir=LIBDIR):
    lessons = load() if lessons is None else lessons
    found = []
    rxs = []
    for l in lessons:
        if l.get('pattern'):
            try:
                rxs.append((l, re.compile(l['pattern'])))
            except re.error:
                pass
    for p, i, line in repo_lines(libdir):
        for l, rx in rxs:
            if rx.search(line):
                found.append('%s:%d repeats lesson %s: %s' % (os.path.relpath(p, ROOT), i, l.get('id'), l.get('rule')))
    return found


def _json_from(text):
    if not text:
        return None
    m = re.search(r'\{[\s\S]*\}', text)
    if not m:
        return None
    try:
        return json.loads(m.group(0))
    except Exception:
        return None


SYSTEM = ('You write one lesson from a real Flutter/Dart build error that was just repaired. Use ONLY the error and the diff shown. '
          'Reply with JSON only: {"rule": "<one sentence starting with Never or Always, naming the mistake and the fix>", '
          '"pattern": "<a simple regex (no inline flags, no named groups) that matches the WRONG code line from the removed lines, or empty if no safe regex exists>"}')


def record_fix(errs_before, errs_after, diff_text, ask, parent, libdir=LIBDIR, path=LESSONS, md=MD):
    """Writes up to 3 lessons for the errors that went away. `ask(system, user)` may fail or return None: the lesson is
    then recorded with the evidence only. Returns the entries written."""
    still = {(e['file'], e['code'], e['msg']) for e in errs_after}
    fixed = [e for e in errs_before if (e['file'], e['code'], e['msg']) not in still]
    diff = parse_diff(diff_text)
    status = 'analyzer-clean' if not errs_after else 'partial'
    today = datetime.date.today().isoformat()
    done, seen = [], set()
    for e in fixed:
        key = (e['code'], e['file'])
        if key in seen or len(done) >= 3:
            continue
        seen.add(key)
        d = diff.get(e['file'], {'removed': [], 'added': []})
        removed = [x for x in d['removed'] if x.strip()][:3]
        added = [x for x in d['added'] if x.strip()][:3]
        error = '%s (%s) at %s:%d' % (e['msg'], e['code'], e['file'], e['line'])
        rule = 'Compiler error %s in %s was repaired by Auto-fix (see the wrong and fixed lines).' % (e['code'], e['file'])
        pattern = ''
        if ask and removed:
            try:
                reply = ask(SYSTEM, 'Compiler error: %s\nWrong lines (removed):\n%s\nFixed lines (added):\n%s' % (error, '\n'.join(removed), '\n'.join(added)))
                j = _json_from(reply)
                if j and isinstance(j.get('rule'), str) and len(j['rule'].strip()) >= 12:
                    rule = j['rule'].strip()[:260]
                    cand = (j.get('pattern') or '').strip()
                    if cand:
                        ok, _ = validate_pattern(cand, removed, libdir)
                        pattern = cand if ok else ''
            except Exception:
                pass
        entry = {'id': make_id(e['code'], rule), 'date': today, 'code': e['code'], 'error': error[:300], 'file': e['file'],
                 'rule': rule, 'pattern': pattern, 'status': status, 'source': 'autofix on %s' % parent,
                 'removed': removed, 'added': added}
        add_lesson(entry, path)
        done.append(entry)
    if done:
        render_md(load(path), md)
    return done


if __name__ == '__main__':
    cmd = sys.argv[1] if len(sys.argv) > 1 else 'check'
    if cmd == 'render':
        render_md(load())
        print('LESSONS.md written')
    else:
        v = violations()
        print('%d lesson(s) checked against lib/' % len([l for l in load() if l.get('pattern')]))
        for x in v:
            print('VIOLATION', x)
        sys.exit(1 if v else 0)
