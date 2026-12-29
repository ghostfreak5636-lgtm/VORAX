# Android signing migration

## Current facts

The README documents GitHub Releases as Vision's APK distribution channel. The repository was public while its Android signing keystore and password properties were tracked. Treat that signing identity as compromised. Removing the files from the current branch does not erase them from Git history or revoke APKs already signed with that identity.

The Build APK workflow now creates an unsigned artifact on normal builds. Publishing a signed release requires a manual run on `main`, the explicit `publish_release` input, and Actions secrets. The workflow does not generate or commit a keystore.

## Update compatibility

Android normally accepts an APK update only when the signing certificate matches the installed app. A new signing identity therefore will not update direct GitHub Release installs in place. Users would need to uninstall and reinstall, which can remove local app data. Do not publish a newly signed APK until the owner accepts this migration and the app's backup behavior is checked.

If the app was also distributed through Google Play with Play App Signing enabled, check the Play Console before changing anything. Play's signing-key upgrade process may preserve update delivery for eligible devices; it does not automatically make direct APK installs compatible with a new certificate.

## Required owner decision

Before configuring signing secrets or publishing:

1. Confirm whether any users installed Vision from Google Play, direct GitHub Releases, or both.
2. Confirm whether the owner accepts a new signing identity and the direct-install reinstall consequence.
3. Create a new signing identity on a trusted owner-controlled machine and keep its backup offline. Never reuse the exposed keystore or passwords.
4. Add the new keystore and its credentials as the four repository Actions secrets referenced by `.github/workflows/build.yml`.
5. Verify the certificate fingerprint privately, run a manual signed build, and inspect the APK before publishing.
6. If existing direct installs must keep updating, stop: a safe continuation requires a trusted, uncompromised copy of the original signing key or another supported distribution migration.

No signing identity was changed by this repository update. No new signed APK was published. Git history cleanup is separate from deleting the current tracked files and should be planned carefully because rewriting public history changes commit identifiers and does not remove copies or clones.
