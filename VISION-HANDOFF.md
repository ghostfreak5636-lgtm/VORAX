# VISION (VORAX) - HANDOFF FOR ANY AI

Give this file to any AI (Claude, Gemini, ChatGPT...) together with the files it must change. It explains how the project works so nobody has to guess.

## What it is
Flutter chat app "Vision" (package com.example.ai_coder) with a Kotlin gateway called OMNILINK inside it (127.0.0.1:8787). Built on GitHub Actions from a phone. Owner builds from a phone (Huawei MGA-LX3, EMUI 12, Android 10 base, 8 GB RAM) in South Africa.

## Golden rules
1. NEVER tell the owner to uninstall the app. Chats and API keys live in SharedPreferences and are lost. Updates are installed over the old app (same signing key, versionCode = run number).
2. Do not change the pinned engine `litertlm-android:0.16.1` (newer versions crash on EMUI 12).
3. The sandbox usually has no Dart/Kotlin compiler. Be careful with: apostrophes inside single-quoted Dart strings (escape them), const widgets with non-const children, missing imports.
4. Keep HYDRA's safety rules (public data only, no fake accounts or reviews, paper trading only, BOSS approval for spending/contact/irreversible actions). Do not build anything that hacks, spies, impersonates or steals credentials.
5. Send whole replacement files, not snippets. Owner uploads: .dart -> lib/, pubspec.yaml -> repo root, build.yml -> .github/workflows/, native.zip -> repo root.

## Layout
- lib/main.dart: chat UI, menu (Playground, Board game, Simulation Room, Workshop, Smart routing, Providers, Memory, Backup), Backup/Restore through clipboard.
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
Next: 7. self-upgrade with automatic build fixing.
Also wanted: an auto-fix workflow (on a failed build, send the Dart errors to the owner's cloud model and commit the fix).
