# Lessons learned (written by Auto-fix, with evidence)

Each lesson is something that really broke the build in this repo. The pattern, when there is one, was proven on the broken code.

## 2026-12-19  Never parse text written by an AI with plain jsonDecode: use looseJson(), and report blocks that still cannot be read back to the AI.
- error: a tool call written by an AI had real line breaks inside its code string; strict jsonDecode rejected it and the failure was swallowed, so the chat printed raw text (seen on the phone)
- file: lib/web_tools.dart, status: manual, source: manual: found on the phone, Dec 19 2026
- wrong: `final j = jsonDecode(m.group(1)!.trim());`
- fixed: `final j = looseJson(m.group(1)!.trim());`
- check pattern: `jsonDecode\(m\.group\(1\)!\.trim\(\)\)`

## 2026-12-19  Never name a local variable num: it hides the type num and breaks any `as num` cast in that block; use number.
- error: a local variable named num hides the type num, so `as num` casts in the same block stop compiling (caught in review of repo_doctor.dart)
- file: lib/repo_doctor.dart, status: manual, source: manual: found in review, Dec 19 2026
- wrong: `final num = r['run_number'];`
- fixed: `final number = r['run_number'];`
- check pattern: `\b(?:final|var)\s+num\s*=`

