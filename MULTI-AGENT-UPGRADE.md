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


## Windows helper integration supplied after the first package

The owner supplied the current `windows_helper.py` source. This package now includes `tools/patch_windows_helper.py`, an anchor-checked patcher intended to run beside that original file on Windows. It creates `windows_helper.py.bak` and adds:

- `GET /capabilities` (authenticated)
- `POST /sessions` to create a session bound to an agent identity
- `POST /sessions/{session_id}/request` to enqueue an action in that session
- `POST /sessions/{session_id}/approve/{request_id}` and `/deny/{request_id}`
- `GET /sessions/{session_id}/result/{request_id}`
- `DELETE /sessions/{session_id}` to close a session and deny its pending requests

Every action still passes the existing validation and `helper_policy.json` checks and remains owner-approved. Session IDs and cursor IDs are logical identifiers. They isolate agent ownership and request queues, but **do not create separate Windows desktops or independent physical mouse pointers**. All physical mouse/keyboard actions still target the one interactive Windows desktop and can contend for focus. The helper advertises this honestly; the app no longer labels logical cursor IDs as real independent cursors.

True simultaneous isolated desktops require an actual VM/RDP session host (for example, separately provisioned Windows VMs or user sessions with independent interactive desktops), plus a broker that routes each agent session to its own host. This helper does not silently create or log into Windows accounts, install virtualization software, or bypass owner approvals.

### Apply on the laptop

1. Copy `tools/patch_windows_helper.py` beside the existing `windows_helper.py`.
2. Run `python patch_windows_helper.py`.
3. Confirm it reports success and creates `windows_helper.py.bak`.
4. Restart the helper and test authenticated `GET /capabilities` from the phone.
5. Keep `helper_key.txt` private. Do not paste it into chat or commit it to source control.

The helper patch adds the protocol; the current Flutter mission runner still executes specialist LLM tasks in parallel and does not yet run an autonomous computer-use loop. Actual tool orchestration, screenshot interpretation, and per-agent desktop routing are a subsequent integration stage.
