#!/usr/bin/env bash
set -euo pipefail

# One-way validated token sync from the sibling `minicpm-design` specification repository.
# Never modifies `minicpm-design`.
REPO_ROOT=$(cd "$(dirname "$0")/.." && pwd)
DESIGN_DIR=${1:-"$REPO_ROOT/../minicpm-design"}

if [[ ! -f "$DESIGN_DIR/tools/tokens.mjs" ]]; then
    printf 'Usage: %s [PATH_TO_MINICPM_DESIGN]\n' "$0" >&2
    printf 'Could not find tools/tokens.mjs under: %s\n' "$DESIGN_DIR" >&2
    exit 2
fi

NODE_BIN=${NODE_BIN:-$(command -v node 2>/dev/null || ls /nix/store/*-nodejs-*/bin/node 2>/dev/null | head -n 1 || true)}
if [[ -z "$NODE_BIN" || ! -x "$NODE_BIN" ]]; then
    printf 'Node.js 22+ is required (set NODE_BIN or add node to PATH).\n' >&2
    exit 2
fi

"$NODE_BIN" "$DESIGN_DIR/tools/tokens.mjs" --export-macos "$REPO_ROOT"
