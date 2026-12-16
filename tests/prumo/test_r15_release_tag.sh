#!/usr/bin/env bash
# prumo R15: the release tag matches the version. Copied from prumo; do not edit here.
# When RELEASE_TAG is set, it must be "v" plus the first line of VERSION at the repo top.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"

if [[ -z ${RELEASE_TAG-} ]]; then
  echo "R15: skipped: RELEASE_TAG is not set"
  exit 0
fi
if [[ ! -f "$root/VERSION" ]]; then
  echo "R15: VERSION is missing" >&2
  exit 1
fi
version=""
IFS= read -r version <"$root/VERSION" || true
if [[ $RELEASE_TAG != "v$version" ]]; then
  echo "R15: release tag $RELEASE_TAG does not match version v$version" >&2
  exit 1
fi
