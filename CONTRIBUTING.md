<!-- Status: Tracked (public, contributor-facing). -->

# Contributing to 週刊 Shūkan

Thank you for your interest in contributing to **週刊 Shūkan** — a free, open-source, native iOS/iPadOS manga reader that runs unmodified Mihon extensions inside an embedded Eclipse OpenJ9 Java 17 VM.

Read [AGENTS.md](AGENTS.md) first for the repository map and core engineering rules.

## Project Principles & Scope

- **Architecture:** Java is only an extension sandbox (`runtime/` + `host/`). Everything else — UI, library, database, downloads, reader, CloudKit sync — is native Swift (`app/`).
- **Target platforms:** iPhone and iPad, iOS 26.0+, native SwiftUI with custom touches.
- **Scope:** Work follows the planned milestones. Ask before starting something outside them; out-of-scope ideas wait rather than going into mid-milestone PRs.
- **Non-goals:** Local file reading (CBZ/PDF/EPUB), non-Mihon extension formats, anime, or novels.
- **One preconfigured repository:** Shūkan ships with only its own `shukan-extensions` repository and the Komga extension preinstalled (pointing at the public Komga demo server on first launch). No other repository or extension is built in, and adult content stays hidden behind an opt-in toggle.

## Licensing

- Shūkan's own code is licensed under **MPL-2.0** (see `LICENSE`); new files carry `SPDX-License-Identifier: MPL-2.0`.
- Files copied or adapted from other projects keep their own licence (for example Suwayomi-Server's MPL-2.0 or the Android Open Source Project's Apache-2.0), with their origin recorded in `host/NOTICE.md`.
- The name **週刊 Shūkan** and the app icon are not licensed for use by forks; give a fork its own name and icon.
- **No GPL-licensed code** may be added to the app (App Store compatibility).
- **No new third-party dependencies** (Swift packages, Gradle/Maven artifacts, or vendored libraries) without maintainer approval first. Apple system frameworks are fine.

## Public-Repo Hygiene (Strict)

Tracked files in this repository must never contain:

- Personal references (real names, personal emails, local `/Users/...` home paths, device UDIDs, or Apple Developer Team IDs in docs/comments).
- Anything linking Shūkan to a real third-party extension repository: repository names, URLs, signing keys/fingerprints, or specific extensions and manga sites. This covers code, comments, tests, fixtures, docs, branch names and commit messages, since every commit stays public.

Use generic wording ("a repository", "a test extension"), invented names, reserved example domains (`example.org`, `.example`, `.invalid`, `.test`) and synthetic fixtures in `docs/bridge-fixtures/` and unit tests. Keep local scratch notes, sweep outputs, and real test data in gitignored paths (`build/` or local private notes).

## Getting Set Up

1. Follow [docs/setup.md](docs/setup.md) to install Xcode, Homebrew tools, OpenJDK 17/21, and Python 3.13 (`uv`).
2. Build the embedded runtime (`runtime/build-all.sh`) if you are working on the iOS app or Simulator; pure Swift package or Kotlin host changes can be tested without rebuilding the VM.
3. Run the verification suite in [docs/verify.md](docs/verify.md) before opening a PR.

## Pull Requests & Commits

- Work on a branch, never directly on `main`. Keep changes small, focused, and tied to a single milestone or bug fix, and open a PR against `main`; it is merged after review.
- Commit messages should be clear and plain
- Fast-forward merges onto `main` are preferred; do not force-push or rewrite shared history.
- If your change modifies the Swift ↔ Kotlin bridge, update [docs/bridge-contract.md](docs/bridge-contract.md) and the shared fixtures in `docs/bridge-fixtures/` in the same PR.
- If your change introduces a meaningful architectural trade-off, explain it in the PR description.
- Report what you verified, what you did not verify (for example, physical-device checks), and any external hosts contacted during testing.
