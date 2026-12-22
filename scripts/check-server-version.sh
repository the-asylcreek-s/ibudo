#!/bin/bash
# Fails when the server bundle's sources differ from the release already tagged with their version.
# release-app.sh also re-signs the server, but it is mostly about the app, so it is left out on purpose.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="$(sed -n 's/^const ServerVersion = "\(.*\)"$/\1/p' TerminalServer/internal/hostapi/version.go)"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Cannot read ServerVersion." >&2; exit 1; }
# A shallow clone has no tags, so a released version would look new. Its commit count is wrong too.
[[ "$(git rev-parse --is-shallow-repository)" == false ]] || { echo "A release needs the full git history and tags." >&2; exit 1; }
TAG="server-v$VERSION"
if ! git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then
  echo "No local tag $TAG, so server $VERSION counts as unreleased."
  exit
fi
CHANGED="$(git diff --name-only "$TAG" -- \
  TerminalServer RemoteHelpers/ibudo-remote \
  Ibudo/remote-helpers Ibudo/shell-integration Ibudo/tool-integrations Ibudo/AppIcon.icon \
  scripts/build-terminal-server.sh scripts/embed-terminal-server.sh scripts/zig-toolchain.sh scripts/zig-sdk-shim.py \
  ':(exclude)*_test.go' ':(exclude)*/testdata/*' ':(exclude)TerminalServer/*.md' ':(exclude)RemoteHelpers/*.md' \
  ':(exclude)TerminalServer/Experiments' ':(exclude)TerminalServer/*.py')"
if [[ -n "$CHANGED" ]]; then
  printf 'The server changed since %s. Raise ServerVersion in TerminalServer/internal/hostapi/version.go.\n%s\n' "$TAG" "$CHANGED" >&2
  exit 1
fi
echo "Server $VERSION matches $TAG."
