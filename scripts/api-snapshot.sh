#!/usr/bin/env bash
# API freeze helper comparing public <Pkg>/pkg.generated.mbti against a baseline.
#   scripts/api-snapshot.sh save <DIR>
#   scripts/api-snapshot.sh diff <DIR>
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="${HOME}/.moon/bin:${PATH}"
if [[ -z "${MOON_HOME:-}" && -d "../../mbt-platforms/local-registry/moon-home" && -d "../../mbt-platforms/local-registry/moon-home/registry/cache/moonbitlang/x" ]]; then
  export MOON_HOME="$(cd "../../mbt-platforms/local-registry/moon-home" && pwd)"
fi
unset MOON_REGISTRY_API MOONCAKES_REGISTRY

VERSION="$(sed -n 's/^version *= *"\([^"]*\)".*/\1/p' moon.mod | head -1)"
cmd="${1:-}"
dir="${2:-${API_BASELINE_DIR:-}}"
if [[ "$cmd" != "save" && "$cmd" != "diff" ]]; then
  echo "usage: $0 save|diff <DIR>  (or set API_BASELINE_DIR; module version ${VERSION})" >&2
  exit 2
fi
if [[ -z "$dir" ]]; then
  echo "error: baseline directory required — pass <DIR> or set API_BASELINE_DIR" >&2
  exit 2
fi

pkgs() {
  for f in */pkg.generated.mbti; do
    [[ -f "$f" ]] || continue
    p="${f%%/*}"
    case "$p" in
      examples | tests | internal) continue ;;
    esac
    echo "$p"
  done
}

case "$cmd" in
  save)
    moon info --target native >/dev/null
    rm -rf "$dir"
    mkdir -p "$dir"
    n=0
    for p in $(pkgs); do
      cp "$p/pkg.generated.mbti" "$dir/$p.mbti"
      n=$((n + 1))
    done
    git rev-parse HEAD > "$dir/REVISION" 2>/dev/null || true
    echo "saved $n package interfaces to $dir"
    ;;
  diff)
    moon info --target native >/dev/null
    [[ -d "$dir" ]] || { echo "no baseline at $dir (run: $0 save)" >&2; exit 2; }
    broke="$(mktemp)"
    rm -f "$broke"
    trap 'rm -f "$broke"' EXIT
    for p in $(pkgs) $(cd "$dir" && ls *.mbti 2>/dev/null | sed 's/\.mbti$//'); do echo "$p"; done | sort -u |
    while read -r p; do
      old="$dir/$p.mbti"
      new="$p/pkg.generated.mbti"
      if [[ ! -f "$new" ]]; then echo "REMOVED package $p"; echo 1 > "$broke"; continue; fi
      if [[ ! -f "$old" ]]; then echo "added package $p"; continue; fi
      rm_lines="$(comm -23 <(sort -u "$old") <(sort -u "$new") | grep -v '^\s*$' || true)"
      add_n="$(comm -13 <(sort -u "$old") <(sort -u "$new") | grep -vc '^\s*$' || true)"
      rm_n="$(printf '%s' "$rm_lines" | grep -c . || true)"
      if [[ "$rm_n" != 0 ]]; then
        echo "BREAKING $p: -$rm_n +$add_n"
        printf '%s\n' "$rm_lines" | head -20 | sed 's/^/  - /'
        echo 1 > "$broke"
      elif [[ "$add_n" != 0 ]]; then
        echo "additive $p: +$add_n"
      fi
    done
    if [[ -f "$broke" ]]; then exit 1; fi
    echo "no breaking API changes"
    ;;
esac
