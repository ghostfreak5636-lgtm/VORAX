# VORAX (Vision) — notes for the next agent

## How to test without the owner's phone
The owner builds and tests from a Huawei phone that cannot use `adb`, and he can only send
screenshots. Two things stand in for a device:

- `Tools/fake_helper.py` — speaks the real helper protocol over real HTTP (same routes, same
  `session_id` shape, same `exists`/`size`/`sha256` write proof), writing to a temp folder.
  `--legacy` behaves like a helper from before `reveal` and answers `unknown action type`.
  `test/fake_helper_test.dart` starts it and drives the app's own `HelperClient`, so the
  app↔helper contract is covered without hardware.
- `lib/diagnostics.dart` — the in-app "Run diagnostics" button on the Laptop tab. It runs the same
  checks and prints a plain-text report the owner can copy in one tap, instead of photographing a
  dialog.

## The rule this app lives by
Never report success that was not measured. A write is not done until the helper re-reads the file
and returns `size` + `sha256`. A step is not done because an action ran: a screenshot, `read_file`
or `list_files` cannot complete a step that must produce a file (`MissionStep.isObservation`).

## Verification before every push
`flutter analyze` (must stay at 0 errors, 73 known infos/warnings), `flutter test`,
`dart run Bin/engines.dart` in `Tools/logic_tests` (extract first with `python3 extract.py`),
`python3 -m unittest discover -s Tools`, `python3 Tools/windows_helper_protocol_tests.py --helper Tools/windows_helper.py`.
Push to BOTH `feat/vision-nine-upgrades` and `fix/windows-helper-protocol`; trigger
`gh workflow run "Build APK" --ref fix/windows-helper-protocol -f build_signed_personal_apk=true`
for the signed artifact (~40.4 MB, `vision-apk-signed-existing-key`).
