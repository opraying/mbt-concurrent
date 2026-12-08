#!/usr/bin/env bash
# Fail when the hand-written `pub fn version() -> String` literal disagrees
# with the version in moon.mod (the two drift when a release bumps only one).
#
#   scripts/check-version.sh <Pkg/file.mbt that defines version()>
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

src="${1:?usage: scripts/check-version.sh <file defining pub fn version()>}"
want="$(sed -n 's/^version *= *"\([^"]*\)".*/\1/p' moon.mod | head -1)"
got="$(awk '/^pub fn version\(\) -> String/ { f = 1; next } f && /"/ { match($0, /"[^"]*"/); print substr($0, RSTART + 1, RLENGTH - 2); exit }' "${src}")"

if [[ -z "${want}" || -z "${got}" ]]; then
  echo "check-version: cannot read version (moon.mod: '${want}', ${src}: '${got}')" >&2
  exit 1
fi
if [[ "${got}" != "${want}" ]]; then
  echo "check-version: ${src} version() returns \"${got}\" but moon.mod is \"${want}\"" >&2
  exit 1
fi
echo "check-version: ok (${want})"
