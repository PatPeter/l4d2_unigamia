#!/usr/bin/env bash
# Compile l4d2_unigamia and push it to the L4D2 server.
#
# Usage: ./build.sh [--no-push]
#   --no-push       Only compile into addons/sourcemod/plugins/.
#
# Override the server location with SERVER_SM=/path/to/addons/sourcemod.
set -euo pipefail

PLUGIN="l4d2_unigamia"
PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_SM="$PROJECT_DIR/addons/sourcemod"
SERVER_SM="${SERVER_SM:-$HOME/left4dead2/left4dead2/addons/sourcemod}"
SERVER_ROOT="$(cd "$SERVER_SM/../../.." && pwd)"

PUSH=1
for arg in "$@"; do
	case "$arg" in
		--no-push) PUSH=0 ;;
		-h|--help) sed -n '2,7p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
		*) echo "Unknown option: $arg" >&2; exit 1 ;;
	esac
done

# Use the server's own compiler (matching its architecture) so the bytecode
# version always matches the installed SourceMod.
if file -L "$SERVER_ROOT/srcds_linux" 2>/dev/null | grep -q "64-bit"; then
	SPCOMP="$SERVER_SM/scripting/spcomp64"
else
	SPCOMP="$SERVER_SM/scripting/spcomp"
fi
[[ -x "$SPCOMP" ]] || { echo "Compiler not found: $SPCOMP" >&2; exit 1; }

# --- Compile ---
mkdir -p "$PROJECT_SM/plugins"
OUT="$PROJECT_SM/plugins/$PLUGIN.smx"
INCLUDES=(-i"$SERVER_SM/scripting/include")
[[ -d "$PROJECT_SM/scripting/include" ]] && INCLUDES=(-i"$PROJECT_SM/scripting/include" "${INCLUDES[@]}")

echo "==> Compiling with $(basename "$SPCOMP")"
LOG="$("$SPCOMP" "$PROJECT_SM/scripting/$PLUGIN.sp" "${INCLUDES[@]}" -o"$OUT" 2>&1)" \
	|| { echo "$LOG" >&2; echo "==> Compile FAILED" >&2; exit 1; }
echo "$LOG" | grep -iE "warning|error" || true
echo "==> Built $OUT"

[[ "$PUSH" -eq 1 ]] || exit 0

# --- Push ---
echo "==> Pushing to $SERVER_SM"
install -m 644 "$OUT" "$SERVER_SM/plugins/$PLUGIN.smx"
echo "    plugins/$PLUGIN.smx"
# The config is only copied the first time, so edits made on the server are kept.
if [[ ! -e "$SERVER_SM/configs/$PLUGIN.cfg" ]]; then
	install -m 644 "$PROJECT_SM/configs/$PLUGIN.cfg" "$SERVER_SM/configs/$PLUGIN.cfg"
	echo "    configs/$PLUGIN.cfg"
else
	echo "    configs/$PLUGIN.cfg already on server -- not overwritten"
fi

echo "==> Done. On the server: sm plugins reload $PLUGIN (or change map)."
