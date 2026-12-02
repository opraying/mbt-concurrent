#!/usr/bin/env bash
# Unified generate, check, test, build, run, publish-check, fmt, and pack CLI for mbt-concurrent.
#
# Usage:
#   ./scripts/concurrent-build.sh generate [Pkg ...] [--with-deps] [-j N|--jobs N] [--force] [--check]
#   ./scripts/concurrent-build.sh check [Pkg ...]
#   ./scripts/concurrent-build.sh test [moon test args...]
#   ./scripts/concurrent-build.sh build <path> [args...]
#   ./scripts/concurrent-build.sh run <path> [-- args...]
#   ./scripts/concurrent-build.sh pack [--generate] [--check] [-j N]
#   ./scripts/concurrent-build.sh publish-check
#   ./scripts/concurrent-build.sh fmt | fmt-check
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${REPO_ROOT}"

export PATH="${HOME}/.moon/bin:${PATH}"

if [[ -z "${MOON_HOME:-}" && -d "${REPO_ROOT}/../../mbt-platforms/local-registry/moon-home" && -d "${REPO_ROOT}/../../mbt-platforms/local-registry/moon-home/registry/cache/moonbitlang/x" ]]; then
  export MOON_HOME="$(cd "${REPO_ROOT}/../../mbt-platforms/local-registry/moon-home" && pwd)"
fi
unset MOON_REGISTRY_API MOONCAKES_REGISTRY

usage() {
  cat <<'EOF'
Usage:
  ./scripts/concurrent-build.sh <command> [args...]

Core commands:
  generate [Pkg ...] [--with-deps] [-j N|--jobs N] [--force] [--check]
                           No-op stamp (pure-MoonBit module with no codegen step).
  check [Pkg ...]          Run ONE `moon check --deny-warn` per target (`native`, `wasm`, and `js`, or `MOON_TARGET`).
  test [args...]           Run `moon test` on `native`, `wasm`, and `js` (or `MOON_TARGET`).
  build <path> [args...]   Run `moon build <path> --target <native|wasm|js>`.
  run <path> [-- args...]  Run `moon run <path> --target <native|wasm|js>`.
  pack [--generate] [--check] [-j N]
                           Stage consumer SDK tarball under _release/.

Quality commands:
  publish-check            Verify tree invariants, 0-warning check, and .moonignore archive.
  fmt                      Format tracked MoonBit sources via moonfmt.
  fmt-check                Verify MoonBit formatting without modifying files.
EOF
}

strip_pkg_prefix() {
  local p="$1"
  p="${p#opraying/concurrent/}"
  printf '%s\n' "${p}"
}

cmd="${1:-}"
[[ $# -gt 0 ]] && shift
case "${cmd}" in
  generate|generated)
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --check|--with-deps|--force) shift ;;
        -j|--jobs)
          if [[ $# -lt 2 || ! "$2" =~ ^[1-9][0-9]*$ ]]; then
            echo "error: $1 requires a positive integer" >&2
            exit 1
          fi
          shift 2
          ;;
        -j*)
          jval="${1#-j}"
          if [[ ! "${jval}" =~ ^[1-9][0-9]*$ ]]; then
            echo "error: -j requires a positive integer" >&2
            exit 1
          fi
          shift
          ;;
        --jobs=*)
          jval="${1#--jobs=}"
          if [[ ! "${jval}" =~ ^[1-9][0-9]*$ ]]; then
            echo "error: --jobs requires a positive integer" >&2
            exit 1
          fi
          shift
          ;;
        -h|--help) usage; exit 0 ;;
        --*)
          echo "error: unknown flag for generate: $1" >&2
          exit 1
          ;;
        *) shift ;;
      esac
    done
    echo "concurrent-build: pure-MoonBit source tree (no codegen step required)"
    ;;
  check)
    PKGS=()
    for a in "$@"; do
      case "$a" in
        -h|--help) usage; exit 0 ;;
        *) PKGS+=("$(strip_pkg_prefix "$a")") ;;
      esac
    done
    if [[ -n "${MOON_TARGET:-}" ]]; then
      moon check --deny-warn --target "${MOON_TARGET}" ${PKGS[@]+"${PKGS[@]}"}
    else
      moon check --deny-warn --target native ${PKGS[@]+"${PKGS[@]}"}
      moon check --deny-warn --target wasm ${PKGS[@]+"${PKGS[@]}"}
      moon check --deny-warn --target js ${PKGS[@]+"${PKGS[@]}"}
    fi
    ;;
  test)
    if [[ -n "${MOON_TARGET:-}" ]]; then
      moon test --target "${MOON_TARGET}" "$@"
    else
      moon test --target native "$@"
      moon test --target wasm "$@"
      moon test --target js "$@"
    fi
    ;;
  build)
    if [[ $# -eq 0 ]]; then
      echo "error: build requires <path>" >&2
      exit 1
    fi
    if [[ "$1" == "-h" || "$1" == "--help" ]]; then
      usage
      exit 0
    fi
    moon build "$@" --target "${MOON_TARGET:-native}"
    ;;
  run)
    if [[ $# -eq 0 ]]; then
      echo "error: run requires <path>" >&2
      exit 1
    fi
    if [[ "$1" == "-h" || "$1" == "--help" ]]; then
      usage
      exit 0
    fi
    moon run "$@" --target "${MOON_TARGET:-native}"
    ;;
  publish-check)
    ./scripts/check-tree.sh
    "$0" check
    list="$(moon package --list --target-dir _build/publish-check 2>&1)"
    if grep -E '^(examples|docs|tests|node_modules|scripts|\.zed|\.direnv|\.mooncakes|_build|_cache|_release|scratchpad)/|(^|/)pkg\.generated\.mbti$|(^|/)\.DS_Store$|^(flake\.nix|flake\.lock|\.envrc)$' <<<"${list}" >&2; then
      echo "error: archive would ship excluded files (see .moonignore)" >&2
      exit 1
    fi
    echo "publish-check: ok ($(awk '/^[A-Za-z_.\/-]+$/{n++} END{print n+0}' <<<"${list}") files in the archive)"
    ;;
  pack)
    ./scripts/pack-sdk.sh "$@"
    ;;
  fmt)
    ./scripts/check-fmt.sh write
    ;;
  fmt-check)
    ./scripts/check-fmt.sh check
    ;;
  -h|--help|help|"")
    usage
    ;;
  *)
    echo "unknown command: ${cmd}" >&2
    usage >&2
    exit 2
    ;;
esac
