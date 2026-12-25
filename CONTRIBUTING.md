<!-- Status: Tracked (public, contributor-facing). -->

# Contributing to 週刊 Shūkan

Thank you for contributing to **週刊 Shūkan** — an open-source native iOS/iPadOS (26.0+) manga reader running unmodified Mihon extensions inside an embedded Eclipse OpenJ9 Java 17 VM. Read [AGENTS.md](AGENTS.md) first for the repo map and core rules.

## Principles & Scope

- **Architecture:** Java is only an extension sandbox (`runtime/` + `host/`); everything else is native Swift (`app/`).
- **Scope:** Follow planned milestones; ask before starting out-of-scope work. Local files are CBZ, ZIP and image folders. Non-goals: PDF, EPUB and CBR files, non-Mihon extensions, anime, novels.
- **Bundled repo:** Shūkan ships only its own `shukan-extensions` repo and the Komga extension pointing at `demo.komga.org`. No other repo/extension is built in; adult content is opt-in.

## Licensing & Dependencies

- Shūkan code is **MPL-2.0** (`SPDX-License-Identifier: MPL-2.0`). Copied upstream files keep their licence with origin in `host/NOTICE.md`. **No GPL** code may be added.
- The **週刊 Shūkan** name and app icon are not licensed for forks.
- **No new third-party dependencies** (Swift, Gradle, or vendored) without maintainer approval (Apple frameworks are fine).

## Public-Repo Hygiene (Strict)

Tracked files, branch names, and commit messages must never contain personal references (names, emails, `/Users/...` paths, device UDIDs, Apple Team IDs) or anything linking Shūkan to a real third-party extension repository, signing key, specific extension, source, or manga site (except the approved bundled Komga exception in [AGENTS.md](AGENTS.md)). Use generic wording, invented names, reserved example domains (`example.org`, `.example`, `.invalid`, `.test`), and synthetic fixtures.

## Setup, Pull Requests & Releases

1. Follow [docs/setup.md](docs/setup.md) and run relevant checks from [docs/verify.md](docs/verify.md).
2. **Branches & PRs:** Do all work on a dedicated branch cut from `main` (never commit directly to `main`), push it, and open a Pull Request against `main` with a clear description covering: what changed, what was verified, what was not verified (e.g., physical-device checks), architectural trade-offs, and any external hosts contacted.
3. **Commits:** Plain, clear messages; no AI co-author trailers. Fast-forward merges preferred; never force-push shared history.
4. **Bridge changes:** Update [docs/bridge-contract.md](docs/bridge-contract.md) and `docs/bridge-fixtures/` in the same PR.
5. **Releases:** Release tags are created only by the maintainer (never tag commits automatically in PRs or branches).
