#!/usr/bin/env bash
# Format or check formatting of all non-generated MoonBit sources via moonfmt.
# Usage: ./scripts/check-fmt.sh [check|write]
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

export PATH="${HOME}/.moon/bin:${PATH}"
MODE="${1:-check}"
FILES=()
while IFS= read -r f; do
  [[ -f "${f}" ]] && FILES+=("${f}")
done < <(find . -name '*.mbt' ! -name '*.generated.mbt' ! -path './_build/*' ! -path './.mooncakes/*' ! -path './_release/*' | sort)

if [[ ${#FILES[@]} -eq 0 ]]; then
  echo "fmt: 0 files"
  exit 0
fi

case "${MODE}" in
  write)
    for f in "${FILES[@]}"; do
      moonfmt -w "${f}"
    done
    echo "fmt: wrote ${#FILES[@]} files"
    ;;
  check)
    bad=0
    for f in "${FILES[@]}"; do
      if ! diff -u "${f}" <(moonfmt "${f}") >/dev/null 2>&1; then
        echo "fmt: unformatted: ${f}" >&2
        bad=1
      fi
    done
    if [[ "${bad}" -ne 0 ]]; then
      echo "fmt: run ./scripts/concurrent-build.sh fmt" >&2
      exit 1
    fi
    echo "fmt: ok (${#FILES[@]} files)"
    ;;
  *)
    echo "usage: $0 [check|write]" >&2
    exit 2
    ;;
esac
