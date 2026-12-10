#!/usr/bin/env bash
# Generate the left-to-right maps into map/maps/ and print the QA report.
#
#   ./tools/map_forge/run_map_forge.sh [godot] [--maps a,b] [--preview out-dir]
#
# Godot binary resolution and the HOME/XDG_DATA_HOME redirection follow
# tests/run_suite.sh: a map generator that writes res://map/maps/*.tscn also
# writes Godot's user:// data, and CI/sandboxes must keep both inside the
# checkout. Pass GODOT_HOME / GODOT_DATA_HOME to redirect them elsewhere.
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
GODOT_BIN="${1:-}"
if [[ -z "$GODOT_BIN" ]]; then
	GODOT_BIN="${GODOT:-godot}"
fi
if [[ $# -gt 0 ]]; then shift; fi

export HOME="${GODOT_HOME:-$PROJECT_DIR/.godot-home}"
export XDG_DATA_HOME="${GODOT_DATA_HOME:-${XDG_DATA_HOME:-$PROJECT_DIR/.godot-home}}"
mkdir -p "$HOME" "$XDG_DATA_HOME"

exec "$GODOT_BIN" --headless --path "$PROJECT_DIR" \
	res://tools/map_forge/map_forge.tscn -- "$@"
