#!/usr/bin/env bash
# ==============================================================================
# sys-health Dev Tool: Function Slice Extractor & SRE Tooling
# Extracts isolated function slices, dependencies, and compact telemetry
# Designed for Sol (GPT-5.6 Sol) Brain & Gemini Flash Hands architecture.
# ==============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TARGET_FILE="${SCRIPT_DIR}/../sys-health.sh"
SUMMARY_FILE="${XDG_STATE_HOME:-$HOME/.local/state}/system-health/summary.json"

show_usage() {
    cat <<EOF
Usage:
  $(basename "$0") <function_name>             Extract function slice with line numbers
  $(basename "$0") <func> --deps | --deps <f>  Extract slice WITH global variables & helper dependencies
  $(basename "$0") --lint <func|file>          Ultra-fast syntax check (bash -n + optional shellcheck)
  $(basename "$0") --test (-T) [args...]       Run hermetic regression test-suite in compact mode
  $(basename "$0") --telemetry (-t)           Output compact summary.json status (15-20 lines)
  $(basename "$0") --lines (-L) <start>:<end>  Extract exact numbered line range (max 100 lines) for verbatim anchors
  $(basename "$0") --prompt <func> [error]     Generate ready-to-paste Fast Bugfix Prompt for SRE Auditor
  $(basename "$0") --list (-l)                 List all functions in sys-health.sh
EOF
    exit 1
}

[[ $# -eq 0 ]] && show_usage

# --- 1. Compact Telemetry Mode ---
if [[ "$1" == "--telemetry" || "$1" == "-t" ]]; then
    if [[ ! -f "$SUMMARY_FILE" ]]; then
        echo "Error: Summary file not found at $SUMMARY_FILE" >&2
        exit 1
    fi
    if command -v jq &>/dev/null; then
        jq '{status: .status, counts: .counts, flagged: .flagged, remediations: .actionable_remediations}' "$SUMMARY_FILE"
    else
        cat "$SUMMARY_FILE"
    fi
    exit 0
fi

# --- 2. List All Functions ---
if [[ "$1" == "--list" || "$1" == "-l" ]]; then
    grep -n -E '^[a-zA-Z0-9_-]+\(\)[[:space:]]*\{' "$TARGET_FILE" | awk -F: '{print $1, $2}'
    exit 0
fi

# --- 2b. Bounded Verbatim Line-Range Extractor (Max 100 Lines) ---
if [[ "$1" == "--lines" || "$1" == "-L" ]]; then
    range="${2:-}"
    if [[ ! "$range" =~ ^([0-9]+):([0-9]+)$ ]]; then
        echo "Error: Usage: $(basename "$0") --lines <start>:<end>" >&2
        exit 1
    fi
    s_line="${BASH_REMATCH[1]}"
    e_line="${BASH_REMATCH[2]}"
    if (( e_line < s_line )) || (( (e_line - s_line + 1) > 100 )); then
        echo "Error: Invalid range ${s_line}:${e_line} (max 100 lines per call to preserve token guardrails)" >&2
        exit 1
    fi
    echo "# --- [VERBATIM LINES: ${s_line}-${e_line}] ---"
    awk -v s="$s_line" -v e="$e_line" 'NR>=s && NR<=e {printf "%d: %s\n", NR, $0}' "$TARGET_FILE"
    exit 0
fi

# --- 3. Run Hermetic Regression Test Suite in Compact Mode ---
if [[ "$1" == "--test" || "$1" == "-T" ]]; then
    shift
    exec "${SCRIPT_DIR}/test-suite.sh" -q "$@"
fi

# --- 4. Fast Syntax Linter ---
if [[ "$1" == "--lint" ]]; then
    target="${2:-}"
    [[ -z "$target" ]] && show_usage
    tmp="$(mktemp --suffix=.sh)"
    
    if [[ -f "$target" ]]; then
        cp "$target" "$tmp"
    else
        # Extract function body with mock helpers
        if ! func_body="$("$0" "$target")"; then
            echo "Error: Could not extract '$target' for linting" >&2
            rm -f "$tmp"
            exit 1
        fi
        cat <<'EOF' > "$tmp"
#!/usr/bin/env bash
ok() { :; }; warn() { :; }; fail() { :; }; info() { :; }; log() { :; }
add_row() { :; }; audit_wrap_text() { echo "$1"; }; section() { :; }
export SYS_HEALTH_ROOT="" STATE_DIR="/tmp" LOG_FILE="/tmp/log" SUMMARY_FILE="/tmp/sum"
EOF
        echo "$func_body" >> "$tmp"
    fi

    if ! err="$(bash -n "$tmp" 2>&1)"; then
        echo "✖ Syntax error in '$target':"
        echo "$err" | sed 's/^/  /'
        rm -f "$tmp"
        exit 1
    fi

    if command -v shellcheck &>/dev/null; then
        sc_out="$(shellcheck -s bash -f gcc "$tmp" 2>&1 || true)"
        if [[ -n "$sc_out" ]]; then
            echo "⚠ Shellcheck notices in '$target':"
            echo "$sc_out" | sed 's/^/  /'
        else
            echo "✔ Syntax clean: '$target' passed bash -n and shellcheck"
        fi
    else
        echo "✔ Syntax clean: '$target' passed bash -n"
    fi
    rm -f "$tmp"
    exit 0
fi

# --- 5. Generate Fast Bugfix Prompt for Sol ---
if [[ "$1" == "--prompt" ]]; then
    func="${2:-}"
    err="${3:-None reported}"
    [[ -z "$func" ]] && show_usage
    echo "=== COPY PROMPT BELOW FOR SOL (GPT-5.6 Sol) ==="
    echo "Sol, architectural bugfix w module $func:"
    echo "Symptom: $err"
    echo "Telemetry:"
    if [[ -f "$SUMMARY_FILE" ]] && command -v jq &>/dev/null; then
        jq -c '{status: .status, counts: .counts, flagged: .flagged}' "$SUMMARY_FILE" 2>/dev/null || echo "{}"
    fi
    echo "Target Code & Context:"
    "$0" --deps "$func"
    echo "Cel: Przygotuj drop-in universal patch dla Gemini Flash (Hands)."
    exit 0
fi

# --- 6. Function Slice and Dependency Extraction ---
with_deps=0
func_name=""

if [[ "$1" == "--deps" ]]; then
    with_deps=1
    func_name="${2:-}"
elif [[ "${2:-}" == "--deps" ]]; then
    with_deps=1
    func_name="$1"
else
    func_name="$1"
fi

[[ -z "$func_name" ]] && show_usage

if ! [[ -f "$TARGET_FILE" ]]; then
    echo "Error: Target file not found at $TARGET_FILE" >&2
    exit 1
fi

start_line="$(grep -n -E "^${func_name}\(\)[[:space:]]*\{" "$TARGET_FILE" | head -n1 | cut -d: -f1 || true)"

if [[ -z "$start_line" ]]; then
    echo "Error: Function '${func_name}()' not found in $TARGET_FILE" >&2
    exit 1
fi

# Locate the end of the function using awk brace-depth tracking
read -r start_line end_line <<< "$(awk -v fn="$func_name" '
    index($0, fn "() {") == 1 || index($0, fn "()  {") == 1 {
        start = NR
        depth = 0
        found = 1
    }
    found {
        o = gsub(/\{/, "{")
        c = gsub(/\}/, "}")
        depth += (o - c)
        if (depth <= 0 && NR >= start) {
            print start, NR
            exit
        }
    }
' "$TARGET_FILE")"

if [[ -z "$start_line" || -z "$end_line" ]]; then
    echo "Error: Could not locate bounds for '${func_name}()'" >&2
    exit 1
fi

# Include preceding SRE audit tag if present
prev_line=$((start_line - 1))
if (( prev_line >= 1 )) && sed -n "${prev_line}p" "$TARGET_FILE" | grep -qE '^# \[(SRE-AUDIT|AUDIT)'; then
    start_line=$prev_line
fi

func_slice="$(sed -n "${start_line},${end_line}p" "$TARGET_FILE")"

if (( with_deps == 1 )); then
    globals="$(grep -oE '\b(SYS_HEALTH_[A-Z0-9_]+|STATE_DIR|LOG_FILE|SUMMARY_FILE|STATE_SNAPSHOT|RAW_DIR|CONFIG_FILE|VERSION|ACTION|SKIP_INTEGRITY|DNS_TEST_[A-Z0-9_]+|DRY_RUN|DEEP_CLEAN)\b' <<< "$func_slice" | sort -u | paste -sd, - | sed 's/,/, /g' || true)"
    all_funcs="$(grep -E '^[a-zA-Z0-9_-]+\(\)[[:space:]]*\{' "$TARGET_FILE" | cut -d\( -f1)"
    calls="$(grep -oE '\b[a-zA-Z0-9_-]+\b' <<< "$func_slice" | grep -F -x -f <(echo "$all_funcs") | grep -v "^${func_name}$" | sort -u | paste -sd, - | sed 's/,/, /g' || true)"
    
    echo "# --- [CONTEXT & DEPENDENCIES: ${func_name}()] ---"
    [[ -n "$globals" ]] && echo "# Globals referenced : $globals"
    [[ -n "$calls" ]]   && echo "# Helper calls       : $calls"
fi

echo "# --- [SLICE: ${func_name}() | Lines: ${start_line}-${end_line}] ---"
echo "$func_slice"
