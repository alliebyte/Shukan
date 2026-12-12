<!-- Status: Tracked (public, contributor-facing). -->

# 週刊 Shūkan — Agent & Contributor Guide

**週刊 Shūkan** (ASCII: `shukan`) is a free, open-source, native iOS/iPadOS (iOS 26+) manga reader that runs unmodified Mihon extensions inside an embedded, statically linked, interpreter-only Eclipse OpenJ9 Java 17 VM.

> **Core architecture:** Java is only an extension sandbox. Everything else (UI, library, database, downloads, reader, CloudKit sync) is native Swift.

## Repository Map

| Path | Purpose | Read first |
|---|---|---|
| `app/` | SwiftUI app (`Shukan.xcodeproj`), C JNI glue (`ShukanJava.c`), Swift packages `ShukanBridge` & `ShukanExtensions` | [app/README.md](app/README.md) |
| `host/` | Kotlin extension host (`Bridge.call` / `Bridge.callUtf8`), Mihon API, Android shims, contract tests | [host/README.md](host/README.md) |
| `runtime/` | OpenJ9 Java 17 iOS & Simulator build pipeline (`build-all.sh`) and patches | [runtime/README.md](runtime/README.md) |
| `docs/` | Bridge contract and its fixtures, setup, verification | [docs/bridge-contract.md](docs/bridge-contract.md) |
| `tools/` | Extension compatibility sweep (`sweep.sh`), archive symbol check, icon generator | — |
| `build/`, `vendor/` | Gitignored build outputs, runtime archives, downloaded sources | — |

## Documentation Index

Load only what your task needs:

- **Bridge contract (source of truth for Swift ↔ Kotlin):** [docs/bridge-contract.md](docs/bridge-contract.md)
- **New-machine setup:** [docs/setup.md](docs/setup.md)
- **Build, test & verification commands:** [docs/verify.md](docs/verify.md)
- **Contributor guidelines:** [CONTRIBUTING.md](CONTRIBUTING.md)
- **Optional local notes (gitignored, not in the repo):** If present in your checkout, check local private notes for current status, owner preferences, and the local model roster before starting work.

## Non-Negotiable Rules

1. **Public-repo hygiene:** Tracked files must contain **no** personal references (names, emails, home paths, device IDs, Apple team IDs) and **no** references linking the project to any real third-party extension repository (repository names, URLs, signing keys, specific extensions, or manga sites). Never name a specific extension, source or manga site anywhere public: code, comments, tests, fixtures, docs, branch names or commit messages. Use invented names and reserved example domains (`example.org`, `.example`, `.invalid`, `.test`). **Approved exception (bundled Komga only):** the Komga extension, the official Komga demo server (`demo.komga.org`) and the project's own `shukan-extensions` repository may be named where the preinstalled Komga feature needs them (`app/BundledExtensions.lock`, `app/Shukan/BundledSeed.json`, `app/Shukan/NOTICE.txt`, related docs). The rule still applies to every other extension, source and repository.
2. **Git & commits:**
   - Commit under the configured global git identity; never override `user.name` or `user.email`.
   - Build each milestone or sub-milestone on its own branch (or worktree) cut from `main`. Merge it into `main` only after its review passes and its tests are green.
   - Fast-forward merges only (`git merge --ff-only`). Never rewrite history or force-push unless explicitly requested.
   - Run the public-hygiene check before every commit (see [docs/verify.md](docs/verify.md)).
3. **No unapproved dependencies:** Never add a new third-party library, Swift package, or Gradle dependency without explicit maintainer approval (Apple system frameworks are fine). Licence policy: MPL-2.0 for Shūkan code, copied upstream files keep their own licence with origin noted, **no GPL**.
4. **Scope discipline:** Respect each milestone's "Not included" list. Ideas outside the current milestone wait for a later one instead of being added mid-milestone.
5. **Working notes stay untracked:** Scratch notes, handoffs, scans, and agent reference Markdown go in gitignored paths (never committed).
6. **Python & tooling:** Use Python 3.13 (`~/.local/bin/python3`) and `uv pip` into a 3.13 venv; never system `/usr/bin/python3` or bare `pip`. Do **not** install the Xcode Metal toolchain (`runtime/tools/metal-stub` handles it).
7. **External network access:** State clearly up front before contacting any external host, and never send personal details in external requests.
8. **Apple documentation:** Web pages are JS-rendered; fetch structured JSON from `https://developer.apple.com/tutorials/data/documentation/<path>.json` instead of guessing from memory.

## Quick Build & Verification

Run the checks relevant to your change (full details in [docs/verify.md](docs/verify.md)):

```bash
# 1. Swift packages (fast, offline)
(cd app/Packages/ShukanBridge && swift test)
(cd app/Packages/ShukanExtensions && swift test)

# 2. Kotlin host contract tests (HotSpot 21 + embedded OpenJ9)
(cd host && JAVA_HOME=/opt/homebrew/opt/openjdk@21 ./contract-tests.sh /opt/homebrew/opt/openjdk@21/bin/java)
(cd host && ./contract-tests.sh openj9)

# 3. iOS Simulator build (runs the real OpenJ9 VM on Apple Silicon)
(cd app && xcodebuild -project Shukan.xcodeproj -scheme Shukan -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' build)
```

- After changing host code, restage jars for the app with `runtime/55-stage-host.sh`.
- After command-line Xcode builds that change localized strings, run `xcrun xcstringstool sync` (see [app/README.md](app/README.md)).
- Before any TestFlight / App Store upload, run `tools/check-exported-symbols.sh` on the archived executable (see [docs/verify.md](docs/verify.md)).

## Commit & Merge Checklist

- [ ] Work is on its milestone branch, not directly on `main`; the review has passed before the merge.
- [ ] Relevant tests pass (Swift packages, host contract tests on HotSpot & OpenJ9, Simulator build).
- [ ] Public-hygiene check passes (no personal refs, no extension-repo links/names/keys).
- [ ] No new unapproved third-party dependencies.
- [ ] Commit message has no AI co-author trailer or footer.
- [ ] Decision log and status notes updated if a design decision or milestone changed.
