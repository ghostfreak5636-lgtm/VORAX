# Vision Multi-Agent Upgrade

## Implemented in this project

- New **Vision Agent Command Centre** screen, opened from the main menu.
- Reads the configured OMNILINK agent list and uses the existing `vision` agent as mission planner and supervisor.
- Vision decomposes an owner mission into one task per selected specialist agent.
- Up to four selected agents are called concurrently through the existing `/v1/agents/{id}/chat/completions` API.
- Each agent receives an isolated task prompt and returns its own report/status.
- Vision reviews the collected reports, identifies unsupported claims and blockers, and writes a consolidated mission review.
- The last 12 mission reports are saved locally in SharedPreferences under `vision_missions_v1`.
- Existing agent memory, routing, providers, permissions, and OMNILINK gateway endpoints are reused; no new provider keys are required.

## Cursor and desktop-session integration boundary

The repository contains the Android app and `native.zip`, but it does **not** contain the external `windows_helper.py` program that currently handles laptop requests. The current helper contract exposed in `main.dart` is a single `/request` approval queue. It does not define independent cursor IDs, per-agent desktop sessions, session lifecycle, or session isolation. Adding pretend cursor IDs in the Flutter app would not create real independent cursors.

The new screen therefore probes `GET /capabilities` (with `X-Helper-Key`) and reports whether the helper advertises `virtual_cursors` and `desktop_sessions`. Until the external helper implements those capabilities, the UI clearly reports them as unavailable. No unverified mouse/keyboard actions are sent.

Required helper extension for the next stage:

- `GET /capabilities` -> `{"features":["virtual_cursors","desktop_sessions"]}` when genuinely supported.
- `POST /sessions` -> create an isolated session for an agent, returning a unique `session_id` and cursor identifier.
- `POST /sessions/{session_id}/request` -> queue an action within that session, preserving the existing owner approval model.
- `POST /sessions/{session_id}/approve/{request_id}` and `/deny/{request_id}`.
- `GET /sessions/{session_id}/result/{request_id}`.
- `DELETE /sessions/{session_id}` -> close and clean up the session.
- Sessions must be isolated at the OS/VM boundary for true simultaneous desktops. Separate virtual cursor overlays on one desktop are not equivalent to independent desktops and may still contend for keyboard focus.

## Safety and resource policy

- Maximum four concurrent specialist jobs in the UI.
- The agent tasks are text planning/research/analysis only in this first stage; they must not claim machine access or tool execution.
- The owner still controls the Windows helper approval flow.
- The system does not claim to have inspected files, screens, or external machines unless a real tool result is supplied.
- Parallelism is bounded by the phone, gateway, network, provider rate limits, and available model capacity. “Near no limits” is not technically possible; this implementation uses bounded concurrency to avoid exhausting those resources.

## Verification limitation

This environment did not have Flutter or Dart available, so Android compilation and live provider execution were not performed. ZIP integrity and source-level integration checks should be run before installation.


## Windows Helper protocol status

The corrected, canonical helper is tracked at `Tools/windows_helper.py`. It preserves protocol 1 legacy routes and exposes authenticated `/v1/` aliases, keeps pending requests scoped to their session, and serializes physical desktop actions. `Tools/windows_helper_protocol_tests.py` exercises authentication, ping, pending requests, approval/denial, result retrieval, expiration, and serialization. GitHub Actions runs these tests.

`Tools/patch_windows_helper.py` is now a fail-closed compatibility stub. It will not insert routes into an older helper. Use the tracked canonical file and run the protocol harness; do not apply the obsolete text-insertion patch.

The Flutter command centre still assigns parallel text tasks to OMNILINK agents and reviews their reports. It does not yet create Git worktrees, execute code workers, detect file conflicts, or automatically reassign failed work. Session identifiers in the helper isolate request ownership, but do not create independent Windows desktops or cursors. Those features require a separate, reviewed workspace-worker implementation and are not claimed as complete.
