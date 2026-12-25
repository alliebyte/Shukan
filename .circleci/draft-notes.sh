#!/bin/bash
# Prints release notes written by OpenCode Go from the commits and pull requests since the previous
# version tag, followed by the notes already in a file. Fails, printing nothing, when it can't.
#
#   VERSION=0.1.4 .circleci/draft-notes.sh <tag or commit> <file with the current notes>
set -euo pipefail
ref="$1"
current="$2"
skip() { echo "No drafted notes: $1" >&2; exit 1; }

[ -n "${OPENCODE_API_KEY:-}" ] || skip "OPENCODE_API_KEY is not set."
if grep -qF '<!-- opencode-summary -->' "$current"; then skip "an earlier run already added them."; fi
prev="$(git describe --tags --abbrev=0 --match 'v*' "$ref^" 2>/dev/null || true)"
commits="$(git log -n 200 --format='%s' "${prev:+$prev..}$ref")"
[ -n "$commits" ] || skip "no commits found."

# Titles and descriptions of the pull requests in this range, capped.
prs=""
for n in $(printf '%s\n' "$commits" | sed -nE 's/^Merge pull request #([0-9]+) .*/\1/p; s/.*\(#([0-9]+)\)$/\1/p' | sort -un | head -n 15); do
  body="$(gh pr view "$n" --json number,title,body --jq '"PR #\(.number): \(.title)\n\(.body // "" | .[0:1500])"' 2>/dev/null || true)"
  if [ -n "$body" ]; then prs="$prs$body"$'\n\n---\n\n'; fi
done

rules="$(cat <<'PROMPT'
Write release notes in GitHub Markdown for Shūkan, an iOS manga reader, from the commit subjects and pull request descriptions provided. Rules: (1) Use only what the subjects and descriptions say; invent nothing and do not guess at details. (2) Write for end users: rewrite each change as plain, user-facing language in the present tense, instead of copying the subject verbatim. (3) Skip internal-only work (CI, release workflow, docs, tests, refactors, code-review or lint fixes, dependency or version bumps) unless it clearly changes what users see. (4) Merge related commits into a single bullet and cover every important user-facing change. (5) Never mention milestone numbers or internal codes (such as M12, M14, M15), class or file names, or commit prefixes; describe the feature itself. (6) Never use emojis. (7) Classify carefully: New is a brand-new capability, screen or setting; Improvements is a refinement, polish or performance gain to something that already existed; Fixes is a bug fix or a crash, data or reliability correction. Put each item in exactly one section, and order each section with the most important item first. (8) The highlight is one sentence naming the two or three most notable changes. (9) Keep every bullet short: aim for about 20 words at most, and go longer only when absolutely necessary. Do not list every minor option or setting; be concise, not verbose. Use this exact layout:

## Shūkan <version>

<One-sentence highlight.>

### New
- ...

### Improvements
- ...

### Fixes
- ...

At most 5 bullets per section. Omit empty sections. Output only the Markdown starting with the heading.
PROMPT
)"
request="$(jq -n --arg rules "$rules" --arg v "$VERSION" --arg commits "$commits" --arg prs "$prs" '
  ($commits | split("\n") | map(select(length > 0)) | .[:60] | join("\n")) as $subjects |
  ($prs | .[:12000]) as $prtext |
  {
    model: "muse-ember-1.1",
    reasoning_effort: "high",
    max_tokens: 20000,
    temperature: 0.2,
    messages: [
      {role: "system", content: $rules},
      {role: "user", content: ("Version " + $v + "\n\nCommit subjects:\n" + $subjects
        + (if $prtext == "" then "" else "\n\nPull request titles and descriptions:\n" + $prtext end))}
    ]
  }')"
# OpenCode Go asks each client to name itself and send a session ID.
reply="$(curl -sSf --max-time 180 https://opencode.ai/inference/go/openai/v1/chat/completions \
  -H "Authorization: Bearer $OPENCODE_API_KEY" -H 'Content-Type: application/json' \
  -A 'release-notes-script/1.0' -H "x-opencode-session: $(uuidgen)" \
  -d "$request" | jq -r '.choices[0].message.content // empty')" || skip "the OpenCode request failed."
[ -n "$reply" ] || skip "OpenCode returned an empty answer."
printf '<!-- opencode-summary -->\n%s\n' "$reply"
if [ -s "$current" ]; then printf '\n%s\n' "$(cat "$current")"; fi
