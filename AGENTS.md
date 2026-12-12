<!-- Status: Tracked (public, contributor-facing). -->

# 週刊 Shūkan — Agent & Contributor Guide

**週刊 Shūkan** (`shukan`) is an open-source native iOS/iPadOS (iOS 26+) manga reader that runs unmodified Mihon extensions inside an embedded, statically linked, interpreter-only Eclipse OpenJ9 Java 17 VM.

> **Core rule:** Java is only an extension sandbox (`runtime/` + `host/`). Everything else (UI, library, database, downloads, reader, CloudKit sync) is native Swift (`app/`).

## Context Budget (Read On Demand)

Keep initial context lean. Do **not** preload component READMEs, `docs/bridge-contract.md`, or historical logs at startup — open only the specific file or section your task needs:

| Path | Purpose | Read when touching |
|---|---|---|
| `app/` | SwiftUI app (`Shukan.xcodeproj`), C JNI glue, `ShukanBridge` & `ShukanExtensions` packages | [app/README.md](app/README.md) |
| `host/` | Kotlin extension host (`Bridge.call` / `Bridge.callUtf8`), Mihon API, Android shims | [host/README.md](host/README.md) |
| `runtime/` | OpenJ9 Java 17 iOS & Simulator build pipeline (`build-all.sh`) and patches | [runtime/README.md](runtime/README.md) |
| `docs/bridge-contract.md` | Swift ↔ Kotlin wire contract (read only the relevant section via its top index) | Bridge/JNI changes |
| `docs/verify.md` | Build, test, Simulator, sweep, and archive commands | Verification |
| `docs/setup.md` | New-machine setup | Environment setup |
| `CONTRIBUTING.md` | Licensing, hygiene, and PR guidelines | Public contributions |
| `tools/` | Compatibility sweep (`sweep.sh`), symbol check, icon generator | Tooling / release |
| `build/`, `vendor/` | Gitignored build outputs, runtime archives, downloaded sources | — |

If optional local private notes exist (gitignored), read **only** the short owner/status summaries at startup; never read full decision logs or verbatim plans into context (grep or tail on demand).

## Non-Negotiable Rules

1. **GitHub branches & PRs:** Never commit or push directly to `main`. Do all work on a dedicated GitHub branch (or worktree) cut from `main`, push the branch, and publish a Pull Request against `main` with a clear description (changes, verification, unverified items, key decisions). Merge only after review passes and checks are green; prefer fast-forward merges and never rewrite history or force-push unless explicitly asked.
2. **Release tagging:** **Never** tag a commit as a new release on your own. Only create/push a release tag when the maintainer explicitly asks (routine fixes/PRs are tagged manually on a nightly/semi-nightly cadence, with version tags for major changes). When asked to tag, push only the named tag — never `git push --tags`.
3. **Public-repo hygiene (strict):** Tracked files, branch names, and commit messages must contain **no** personal references (names, emails, `/Users/...` paths, device IDs, Apple team IDs) and **no** references to any real third-party extension repository, signing key, specific extension, source, or manga site. Use invented names and reserved example domains (`example.org`, `.example`, `.invalid`, `.test`). **Approved exception (bundled Komga only):** the Komga extension, `demo.komga.org`, and `shukan-extensions` may be named where the preinstalled Komga feature requires them (`app/BundledExtensions.lock`, `app/Shukan/BundledSeed.json`, `app/Shukan/NOTICE.txt`, related docs). Run the hygiene check before every commit ([docs/verify.md](docs/verify.md)).
4. **Git identity & commits:** Use the configured global git identity; never override `user.name`/`user.email` and never add AI `Co-Authored-By` trailers or footers.
5. **No unapproved dependencies:** Never add a third-party library, Swift package, or Gradle dependency without explicit maintainer approval (Apple system frameworks are fine). Licence: MPL-2.0 for Shūkan code, copied upstream files keep their licence with origin in `host/NOTICE.md`, **no GPL**.
6. **Scope & scratch notes:** Respect each milestone's "Not included" list. Keep scratch notes, handoffs, and scans in gitignored paths.
7. **Tooling & network:** Use `~/.local/bin/python3` (3.13) + `uv pip` (never `/usr/bin/python3` or bare `pip`). Never install the Xcode Metal toolchain (`runtime/tools/metal-stub` handles it). Announce before contacting external hosts and never send personal details. Fetch Apple docs as JSON from `https://developer.apple.com/tutorials/data/documentation/<path>.json`.

## Quick Verification

Run the checks relevant to your change (full reference in [docs/verify.md](docs/verify.md)):

```bash
(cd app/Packages/ShukanBridge && swift test)
(cd app/Packages/ShukanExtensions && swift test)
(cd host && JAVA_HOME=/opt/homebrew/opt/openjdk@21 ./contract-tests.sh /opt/homebrew/opt/openjdk@21/bin/java)
(cd host && ./contract-tests.sh openj9)
(cd app && xcodebuild -project Shukan.xcodeproj -scheme Shukan -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' build)
```

- After `host/` changes, run `runtime/55-stage-host.sh`.
- After CLI Xcode builds that change localized strings, run `xcrun xcstringstool sync`.
- Before TestFlight/App Store upload, run `tools/check-exported-symbols.sh` on the archived executable.
