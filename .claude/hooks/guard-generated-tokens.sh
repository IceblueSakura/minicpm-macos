#!/bin/sh
# PreToolUse guard: generated design tokens are synced from ../minicpm-design, never hand-edited (AGENTS.md).
path=$(jq -r '.tool_input.file_path // empty')
case "$path" in
  *.generated.swift | */Colors.xcassets/*)
    echo "Blocked: $path is generated. Change tokens in ../minicpm-design, then run: bash scripts/sync-tokens.sh ../minicpm-design" >&2
    exit 2
    ;;
esac
exit 0
