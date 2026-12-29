# Vision (VORAX) 2.0

Flutter chat app + the OMNILINK gateway (Kotlin) in one APK, built by GitHub Actions.

## What's new in 2.0
- **Free AI models that run on the phone** (Qwen3, Gemma 3, Qwen2.5 Coder ...) through Google LiteRT-LM. Open the download icon in the app, pick a model, tap Download, then "Use in chat". No internet and no account needed afterwards.
- The on-device models also appear in the gateway as `local/<id>`, so JARVIS, FRIDAY, ULTRON, EDITH and any API-key client can use them. `auto` falls back to them when the internet is down.
- Resumable downloads, storage and RAM checks, GPU option, automatic unloading when idle or low on memory. Dashboard has an "On-device models" card too.
- "Only this one (private)" provider mode: that provider is used alone and never silently falls back to a cloud AI.
- Faster streaming (no repaint per token), Stop no longer jumps to another provider, saved chats no longer store pictures, corrupted saves are recovered instead of crashing.
- Gateway: safer WebView, atomic config saves with a backup, Android 14 foreground-service type.
- Build: arm64 only, Gradle caching, and an automatic fallback build (without the on-device engine) if the engine ever fails to compile. Look for the warning in the Actions log.

## Build
1. Review [the signing migration guide](docs/SIGNING_MIGRATION.md) before creating or changing signing credentials.
2. Pushes build an unsigned APK artifact. A signed GitHub Release requires an owner-approved signing identity, configured Actions secrets, and a manual release workflow run on `main`.
3. `native.zip` holds the Kotlin sources. Edit them by unzipping, changing, and zipping again.

## Which model?
| Phone | Try |
|---|---|
| 4 GB RAM | Qwen3 0.6B or Gemma 3 1B (about 0.6 GB each) |
| 8 GB RAM | Qwen3 1.7B, Qwen2.5 Coder 1.5B, Qwen3.5 2B, Qwen3 4B |

Gemma needs a free Hugging Face token (paste it on the On-device models screen). Own `.litertlm` files placed in the app's models folder are listed automatically.

## Security notes
- The formerly tracked Android signing identity was exposed while this repository was public. Treat it as compromised. Current tracked signing files have been removed from this development branch, but Git history and previously signed APKs remain. Follow the signing migration guide before publishing another signed APK.
- The gateway only listens on 127.0.0.1 and needs a key.
- GitHub Actions runs the helper protocol, app logic, lessons, and Flutter analysis checks. Signed release builds remain gated by the migration described above.
