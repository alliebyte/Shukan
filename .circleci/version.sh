# shellcheck shell=bash
# Sourced by the release scripts from the repository root. Sets TAG and VERSION. Without a version
# tag this is a rehearsal: TAG is empty and nothing may be published or uploaded.
TAG="${CIRCLE_TAG:-}"
if [ -z "$TAG" ]; then
  VERSION="$(sed -nE 's/.*(SHUKAN|MARKETING)_VERSION = ([0-9.]+);.*/\2/p' app/Shukan.xcodeproj/project.pbxproj | head -1)"
  echo "No version tag: rehearsing $VERSION. Nothing will be published or uploaded."
elif [[ "$TAG" =~ ^v[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]; then
  VERSION="${TAG#v}"
else
  echo "error: $TAG is not a version tag such as v0.1.4." >&2
  exit 1
fi
: "${VERSION:?}"
