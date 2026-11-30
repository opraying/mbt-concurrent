#!/usr/bin/env bash
# Scaffold a minimal pure-MoonBit opraying/concurrent app under examples/<name>/.
# Usage: ./scripts/new-app.sh <name>
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

if [[ $# -ne 1 ]]; then
  echo "Usage: ./scripts/new-app.sh <name>" >&2
  exit 1
fi

NAME="$1"
if [[ ! "${NAME}" =~ ^[a-zA-Z0-9_-]+$ ]]; then
  echo "error: app name must match ^[a-zA-Z0-9_-]+$ (got '${NAME}')" >&2
  exit 1
fi

DIR="examples/${NAME}"
if [[ -e "${DIR}" ]]; then
  echo "error: ${DIR} already exists" >&2
  exit 1
fi

mkdir -p "${DIR}"

cat > "${DIR}/moon.pkg" <<'EOF'
import {
  "opraying/concurrent/Concurrent",
}

pkgtype(kind: "executable")

supported_targets = "native+js"
EOF

cat > "${DIR}/main.mbt" <<'EOF'
///|
fn main {
  println("hello from opraying/concurrent v" + @Concurrent.version())
}
EOF

echo "Created ${DIR}/ (run with: ./scripts/concurrent-build.sh run ${DIR})"
