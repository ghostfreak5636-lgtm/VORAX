# VISION (VORAX) - HANDOFF FOR ANY AI

Give this file to any AI (Claude, Gemini, ChatGPT...) together with the files it must change. It explains how the project works so nobody has to guess.

## What it is
Flutter chat app "Vision" (package com.example.ai_coder) with a Kotlin gateway called OMNILINK inside it (127.0.0.1:8787). Built on GitHub Actions from a phone. Owner builds from a phone (Huawei MGA-LX3, EMUI 12, Android 10 base, 8 GB RAM) in South Africa.

## Golden rules
1. NEVER tell the owner to uninstall the app. Chats and API keys live in SharedPreferences and are lost. Updates are installed over the old app (same signing key, versionCode = run number).
2. Do not change the pinned engine `litertlm-android:0.16.1` (newer versions crash on EMUI 12).
3. The sandbox usually has no Dart/Kotlin compiler. Be careful with: apostrophes inside single-quoted Dart strings (escape them), const widgets with non-const children, missing imports.
4. Keep HYDRA's safety rules (public data only, no fake accounts or reviews, paper trading only, BOSS approval for spending/contact/irreversible actions). Do not build anything that hacks, spies, impersonates or steals credentials.
5. NEVER report a result (fixed, tested, uploaded, passed, a number, a model name) that no tool or GitHub run returned. Say "I cannot verify that". See lib/grounding.dart.
6. Send whole replacement files, not snippets. Owner uploads: .dart -> lib/, pubspec.yaml -> repo root, build.yml and autofix.yml -> .github/workflows/, native.zip -> repo root.

## Layout
- lib/main.dart: chat UI, menu (Playground, Board game, Simulation Room, Workshop, Smart routing, Providers, Memory, Backup), Backup/Restore through clipboard.
- lib/upgrade_page.dart: self-upgrade screen (see roadmap 7). Do not let the AI edit it.
- .github/workflows/autofix.yml: build auto-repair (see roadmap 7).
- lib/web_tools.dart: chat tools (web search, read page, run code, Library search, schedule task). See roadmap 6.
- lib/native_bridge.dart: `NativeBridge.invoke(method)` over MethodChannel `vorax/native`; `Gateway.connect()` gives root, admin token, apiKey; `get/post/delete`.
- lib/call_page.dart: voice call. Engines: cloud (Gemini hearing via recCapture + generateContent), phone (SpeechRecognizer), offline (Vosk).
- lib/playground_page.dart: AI team group chat (JARVIS, FRIDAY, VODYANITSA, MARINER, ULTRON, EDITH, CLIPBOT, AMV, ONAIR) and HYDRA mode. Key 'playground_v1'.
- lib/game_page.dart: Connect Four, Tic-Tac-Toe, Checkers, Chess (simplified), Ludo; play vs AIs; on-device models via `local/<id>`.
- lib/sim_page.dart: Simulation Room (7 worlds). Read / Watch (animated map) / Minds tabs. Director + cast mode. Escape = AI keeps lessons ('sim_mem_v1'), death = AI loses them. Reader voice toggle. Key 'sim_v1'.
- lib/workshop_page.dart: Workshop. Makes documents, slides, spreadsheets, sites, dashboards, diagrams, animations as single HTML files. Big kinds are built in stages (plan, CSS, one section at a time) with retries and resume. Needs `webview_flutter` in pubspec.yaml. Key 'workshop_v1'.
- native.zip -> Kotlin: omnilink/*.kt (GatewayServer, Agents, SmartRoute, LocalLlm, LocalChat, LocalModels, Stt, PhoneStt, Recorder, Store), MainActivity.kt, stubs.
- .github/workflows/build.yml: builds APK, has fallback tiers, signs with fixed key, publishes release `build-<run_number>`. The step "Check the Dart code first" prints a short Dart error list in the run Summary.

## Gateway API
OpenAI compatible: POST /v1/chat/completions with `Authorization: Bearer <apiKey>`. Models: `auto` (smart routing), `local/<id>` (on-device), agent names (jarvis, friday, ultron, edith, vision), or a provider model name. Admin: GET /admin/local lists on-device models with `installed`.
Thinking models spend max_tokens on thinking, so give generous budgets and trim to the last full sentence if finish_reason == 'length'.

## Roadmap (agreed with the owner)
1. Workshop - done (needs build confirmation).
2. Memory and files: remembers across chats, reads files the owner picks.
3. Run code: run Python/JS the AI wrote, test it, report errors.
4. Act on the phone: alarms, messages, open apps, read screen; every action needs the owner's tap to approve.
5. Work on its own: scheduled/background tasks via a foreground service, with a report waiting.
Done since: parts 1-5 above are built. Auto-switch (failover) is built: when a provider hits a limit or fails, the app tries the next one (chosen provider, other cloud, smart gateway, on-device last) and shows "switched: X hit its limit -> Y" under the reply and in a snackbar. The gateway ("auto" and agents) does the same inside and reports it in the response header `x-omnilink-switched`. A failed AI is skipped for a while (cooldown).
6. Chat with tools and web search is built: lib/web_tools.dart (WebTools: web_search via DuckDuckGo with Wikipedia fallback, web_read with a block on localhost/private addresses and non-80/443 ports, notes_search over the Library, schedule with owner approval; CodeRunner: run_code in a hidden WebView, JS offline, Python via Pyodide). The chat asks with a ```tool JSON block, main.dart `_afterTools` runs it and sends a [tool results] message back (max 4 rounds). Settings: Phone & bubble -> Web and tools (default on).
7. Self-upgrade with automatic build fixing is built. (a) lib/upgrade_page.dart (menu: Upgrade Vision): owner types a change, the app reads lib/*.dart from GitHub with the owner's fine-grained token (kept in SharedPreferences, never sent to an AI), asks the gateway model `auto` for a plan and then search/replace edits (`=== EDIT path / --- OLD / --- NEW / === END`, `=== CREATE path`), shows them for approval, commits ONE commit through the Git Data API, then polls Actions and shows the release download link. Only lib/*.dart may change; lib/upgrade_page.dart itself is protected. Undo = a new commit that restores the previous tree. (b) .github/workflows/autofix.yml: runs when `Build APK` fails; runs flutter analyze, asks Gemini then Groq (or AUTOFIX_* custom) for small edits, keeps them only if the error count drops, commits `autofix: ...` (max 3 in a row) and starts a new build with `gh workflow run build.yml` (a push by the workflow token does not trigger builds by itself). Secrets needed in the repo: GEMINI_API_KEY and/or GROQ_API_KEY. Dart errors only: Kotlin/Gradle failures are reported in the run summary, not fixed.
Next ideas: scheduled tasks that can use web search; autofix for Kotlin in native.zip.

## Added in Dec 2026 (all written without a compiler, check the first build)
- Phone hands (Hands.kt, HandsService.kt, NotifyService.kt): the app's own phone control replaces Brahma. Autopilot mode (message starts with "autopilot").
- lib/policy.dart: per-action allow/ask/never rules, timed trust, activity log. Laptop link: windows_helper.py on port 8799 (Tailscale ok), approval in-app.
- Smart routing: dead models (404 1h, 410 6h, no-credits 1h), 140 s failover budget, timeouts scale with message and max_tokens, base URLs forgive "URL: " prefixes. OMNILINK dashboard has an Edit button for linked AIs.
- Vision chat: message action bar (copy, share=clipboard, read aloud, thumbs, retry, edit and resend). Thinking display. Offline models and AI World removed.
- Playground: Non-stop mode lives in static state so it survives leaving the page, with a watchdog (20 s) and backoff; agents can [ASK: ...] BOSS through a phone notification with a reply box (Ask.kt, /v1/ask/notify, /v1/ask/inbox); purple scroll-down button; edit and retry.
- lib/stick_page.dart: Stick animator (AI writes keyframes, plays them, saves SVG+JSON to VORAX/animations). Stick Nodes files cannot be written (no tested writer); the .nodes figures are not used yet.
- lib/theme.dart: Look and background. 10 looks, painted animated backgrounds, auto-change like Windows Spotlight, settings page. Applies through MaterialApp.builder and a transparent Scaffold.
- lib/connections.dart: Connections. Presets (Discord, Telegram, Slack, ntfy, Sheets, GitHub, Notion, Home Assistant, EDITH, WhatsApp/email/SMS/Maps/YouTube links, custom). The AI uses a ```connect block; permission per connection (ask / reads freely / always). Key 'connections_v1'.
- Still open: review of upgrade_page.dart, use the .nodes figures, connect other phones, resume non-stop after the app restarts.

## Added Dec 19 2026: truth guard and Repo Doctor
- lib/grounding.dart (Guard): in Playground work/HYDRA modes every agent message is checked. A claim of something done or measured with no [TOOL RESULT] just before it, or a model name / statistic no tool or BOSS ever gave, is flagged UNVERIFIED. The others see it shortened and marked; an agent with 3 flags is muted for them; 12 clean messages remove a flag. The flagged agent gets a correction in its own prompt. Old history is swept once per session. Temperature is 0.3 outside chat mode (was 0.9). Strikes are stored in key 'guard_v1'. Chat mode is not checked (banter).
- lib/repo_doctor.dart (menu: Repo Doctor): reads the newest failed GitHub Actions run, the failed step and the real log, matches a playbook of known failures, asks the AI for a fix that must quote a log line as EVIDENCE (not in the log = plan discarded), shows it for approval, commits, starts a new run (needs workflow_dispatch) and reports FIXED only when GitHub says success. Stops after 3 unsuccessful fixes. Same token as Upgrade Vision (key 'upg_token'), needs Actions read/write and Contents (plus Workflows if a workflow file changes).
- autofix.yml no longer hard-codes a Gemini model: it asks Google for the live list and tries up to 3.
- AMV persona no longer claims it reads analytics (it has no such tool).
- Written without a Dart compiler: check the first build.
- lib/selftest_page.dart (menu: Self-Test): offline checks of Guard and Repo Doctor, live AI trap questions, and a per-agent honesty probe (with and without the truth rules). Produces a copyable report. It never touches real strikes, the Playground or GitHub. repo_doctor.dart now exposes docAnalyse / docHits / docEvidenceOk and RepoDoctorPage.planRules for it.
- Chat tool calls (found by a real failed test, Dec 19): the model wrote a run_code call with real line breaks inside "code"; strict jsonDecode threw, the catch swallowed it, and the raw ```tool block was shown while nothing ran. Fixed with looseJson() in web_tools.dart (used by WebTools.parse, parsePhoneCalls, parseAgentCalls). A block that still cannot be read is now reported back to the AI ([tool results] error) instead of being ignored. The tool note tells the model: valid JSON with \n inside code, run_code cannot see attached files, GitHub failures go to Repo Doctor, never claim an unverified result.
- Attachments: a .zip is now unpacked (file list + small text files, 24000 chars budget). Before, the zip bytes were read as UTF-8 text.
- Rule: never put the answer key in anything you attach to the chat AI.
- Repo Doctor from the chat (Dec 19): repo_doctor.dart now has shared functions (_diagnoseRun, _planFix, docAsk, docOkPath, docBal, docView) used by BOTH the screen and DoctorEngine. Chat tools: repo_diagnose {"repo":"owner/name"}, repo_fix {} (plans from the real log, shows cause + proof + exact change in the approval dialog, commits only if approved, then starts a new run), repo_check {} (FIXED only when GitHub says success). Wired in main.dart _afterTools and described in WebTools.note(). Same safety rules as the screen: evidence gate, 3-fix stop, allowed file types, no secrets. One-time setup: the GitHub token must be saved once in Menu > Repo Doctor (key 'upg_token').
- Tool loop fix (found from real screenshots, Dec 19 15:18-15:20): after 3 phone actions the loop stopped silently, so the AI never answered and the user had to nudge it 4 times; meanwhile the model drifted (thought "fix the repo" meant "set it up", opened the wrong project, called ui_dump for no reason). Now: (1) the user's request is pinned into every [phone results] / [tool results] message, (2) an identical phone action is refused with "already done", (3) at the limit (6 phone rounds, 5 tool rounds) the app sends one final "answer now, no more tools" message and ignores further tool blocks (phoneFinal / toolFinal), (4) result bubbles are labelled with the action names, (5) the phone note says: no ui_dump unless asked about the screen, GitHub workflow failures are not phone tasks.
- Real Dart tests (Dec 19): a Dart SDK was installed in the sandbox (conda-forge dart-sdk) and the pure logic was executed for real: tools/logic_tests (python3 tools/logic_tests/extract.py, then dart pub get, dart run bin/main.dart) and the workflow .github/workflows/logic-tests.yml. 28 checks: Guard, Repo Doctor log reading + evidence gate, chat tool parser. The Flutter UI files cannot be type-checked this way (they only passed the Dart parser); the Build APK step and autofix.yml are the check for those.
- Found by those tests and the phone Self-Test: the Guard called an invented "Shipped Today | auth-service v2.3.1 | ✅ Deployed" report CLEAN. Now flagged: status words after a check mark, and unsourced version numbers. Reasoning models returned EMPTY answers (token budget used thinking): docAsk now retries 3 times with a doubling budget and a "answer directly" nudge; Self-Test uses docAsk. Missing-package hint now warns that the import name is not always the pip name.

## Continuous learning system (Dec 20 2026)
Goal: Vision should improve faster than its mistakes spread, and every step must be checkable and reversible.
- Whole-repo self-update (lib/upgrade_page.dart): reads the git tree, not only lib/. lib/safety.dart decides per file: FREE (normal code/docs), WARN (workflows, pubspec, android: extra confirm dialog), LOCKED (never writable by the AI: the update screen, Guard, Self-Test, Repo Doctor, metrics, lessons, evolution page, tools/, logic tests, autofix.yml, logic-tests.yml, lessons.json, secrets, keys, binaries). Reason: an AI that can edit its own judges can weaken them. Existing non-lib files can be edited but never re-created over.
- Approval screen: shows risk chips per file, last build + logic-test status from GitHub, health warning (Self-Test got worse), a skeptical second-opinion review (same gateway, different prompt: NOT a different model) and a one-tap undo. Extra confirmation if WARN files, health warning or RISKY verdict.
- Lessons (tools/lessons.py, lessons.json, LESSONS.md): Auto-fix writes a lesson after every repair with evidence (compiler error, wrong lines, fixed lines) and a regex pattern that is only kept if it matches the wrong lines and nothing in the repaired code. The fixer reads past rules; the update screen feeds them to the AI and retries once if its edits repeat a lesson; CI (logic-tests.yml) fails if code repeats one (python3 tools/lessons.py check). Two manual seed lessons exist (num-shadow, strict-json).
- Evolution screen (menu): health numbers (lib/metrics.dart), lessons from GitHub, learned notes.
- Internet learning (lib/learning.dart): chat tools learn_save {text, source} / learn_list. Notes are DRAFTS with source link + date; only notes the owner confirms on the Evolution screen are shown to the AI (self-updates and Repo Doctor). Web text is untrusted.
- Main-chat Truth Guard (Guard.reviewChat, Msg.flag): a reply that claims it ran/tested/pushed/deployed with no tool result before it, or quotes numbers nobody gave, gets an orange warning. It never blocks. Talk about its own code is not flagged.
- Metrics: Self-Test group totals per run, Guard flag rate, Repo Doctor FIXED/NOT_FIXED, self-update outcomes. redact() strips tokens/keys from every text sent to an AI (update screen, Repo Doctor).
- Verification: tools/logic_tests (91 checks, real Dart, run in CI), tools/test_lessons.py (12 checks), type-check of the screens against generated Flutter stubs (a canary with 3 planted errors was caught). main.dart and playground_page.dart were only parsed, not type-checked.
