#!/bin/bash
# Prints the CHANGELOG.md section of a version, and fails when there is none.
set -euo pipefail
VERSION="${1:?Usage: $0 <version>}"
NOTES="$(awk -v heading="## $VERSION" '/^## /{on = $0 == heading; next} on && (seen += NF)' "$(dirname "$0")/../CHANGELOG.md")"
[[ -n "$NOTES" ]] || { echo "CHANGELOG.md has no notes under \"## $VERSION\"." >&2; exit 1; }
printf '%s\n' "$NOTES"
