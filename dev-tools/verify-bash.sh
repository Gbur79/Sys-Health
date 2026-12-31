#!/usr/bin/env bash
# [SRE-TOOLING: Unified Bash Verification Engine for eos-cleaner]
# Supports quiet 1-line NO_CHATTER mode for AI Hands / CI (-q)
set -Eeuo pipefail
IFS=$'\n\t'

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
project_root=$(cd -- "$script_dir/.." && pwd -P)

quiet=0
step_timeout=120
target_root="$project_root"
target_script=""
err_log="/tmp/sys-health-verify.log"

while (( $# > 0 )); do
    case "$1" in
        -q|--quiet)
            quiet=1
            shift
            ;;
        --timeout)
            step_timeout="${2:?--timeout requires seconds}"
            shift 2
            ;;
        --root)
            target_root="$(cd -- "${2:?--root requires directory}" && pwd -P)"
            shift 2
            ;;
        --target)
            target_script="${2:?--target requires file path}"
            shift 2
            ;;
        --log)
            err_log="${2:?--log requires file path}"
            shift 2
            ;;
        *)
            shift
            ;;
    esac
done

if [[ -z "$target_script" ]]; then
    target_script="$target_root/sys-health.sh"
fi

lint_bin="$target_root/dev-tools/lint-universalism.sh"
[[ -x "$lint_bin" ]] || lint_bin="$script_dir/lint-universalism.sh"

test_bin="$target_root/dev-tools/test-suite.sh"
[[ -x "$test_bin" ]] || test_bin="$script_dir/test-suite.sh"

if [[ ! -f "$target_script" ]]; then
    if (( quiet )); then
        echo "BASH_VERIFY: FAIL | TESTS: 0/0 | SHELLCHECK: SKIP | LINT: SKIP | TARGET: eos-cleaner"
        echo "DIAG_1: STEP=init;EXIT=1;TARGET=$target_script"
        echo "DIAG_2: SUMMARY=target script not found"
    else
        echo "Error: Target script '$target_script' not found." >&2
    fi
    exit 1
fi

: > "$err_log"

emit_fail() {
    local step="$1"
    local rc="$2"
    local sc_state="$3"
    local lint_state="$4"
    local test_state="$5"
    local raw_out="$6"
    local summary=""

    printf '=== [%s] (exit=%s) ===\n%s\n' "$step" "$rc" "$raw_out" >> "$err_log"
    if (( rc == 124 )); then
        summary="${step} timed out after ${step_timeout}s"
    else
        summary=$(printf '%s\n' "$raw_out" | sed 's/\x1b\[[0-9;]*m//g' | grep -v '^[[:space:]]*$' | head -n 1 | tr '|' '_' || true)
        [[ -n "$summary" ]] || summary="${step} failed with exit code ${rc} (empty output)"
    fi

    if (( quiet )); then
        echo "BASH_VERIFY: FAIL | TESTS: ${test_state} | SHELLCHECK: ${sc_state} | LINT: ${lint_state} | TARGET: eos-cleaner"
        echo "DIAG_1: STEP=${step};EXIT=${rc};TARGET=eos-cleaner"
        echo "DIAG_2: SUMMARY=${summary}"
        echo "FULL_LOG: ${err_log}"
    else
        echo "${step} failed (exit ${rc}):" >&2
        echo "$raw_out" >&2
    fi
    exit 1
}

check_files=("$target_script")
if [[ "$target_root" == "$project_root" && "$target_script" == "$project_root/sys-health.sh" ]]; then
    for f in "$project_root"/dev-tools/*.sh; do
        [[ -f "$f" ]] && check_files+=("$f")
    done
fi

# 1. Bash Syntax (bash -n)
syntax_out=""
syntax_rc=0
syntax_out=$(timeout "${step_timeout}s" bash -n "${check_files[@]}" 2>&1) || syntax_rc=$?
if (( syntax_rc != 0 )); then
    emit_fail "syntax" "$syntax_rc" "UNTESTED" "UNTESTED" "UNTESTED" "$syntax_out"
fi

# 1b. Embedded jq Filter Compile Gate (<0.1s fail-fast before 30s ShellCheck + 20s tests)
if command -v jq &>/dev/null && command -v python3 &>/dev/null; then
    jq_out=""
    jq_rc=0
    jq_out=$(timeout "${step_timeout}s" python3 - "$target_script" 2>&1 <<'PY'
import re, subprocess, sys

src = open(sys.argv[1], encoding="utf-8").read()
marker = "'. as $prev |"
end_marker = "' > \"$tmp_summary\""
start = src.find(marker)
if start == -1:
    sys.exit(0)
end = src.find(end_marker, start)
if end == -1:
    print("jq_syntax: could not locate end marker for generate_summary_json filter", file=sys.stderr)
    sys.exit(2)

jq_call_start = src.rfind("| jq", 0, start)
header = src[jq_call_start:start] if jq_call_start != -1 else ""
args = []
for kind, name in re.findall(r"--(argjson|arg)\s+([A-Za-z_][A-Za-z0-9_]*)", header):
    if kind == "argjson":
        args.extend(["--argjson", name, "null"])
    else:
        args.extend(["--arg", name, ""])

prog = src[start + 1 : end]
p = subprocess.run(["jq", "-n", *args, prog], capture_output=True, text=True)
if p.returncode == 3:
    sys.stderr.write(p.stderr)
    sys.exit(3)
PY
) || jq_rc=$?
    if (( jq_rc != 0 )); then
        emit_fail "jq_syntax" "$jq_rc" "UNTESTED" "UNTESTED" "UNTESTED" "$jq_out"
    fi
fi

# 2. ShellCheck Static Analysis (Parallel CI-aligned GCC error gate + full-monolith SC2154/SC2155 variable & pipefail gate — PATCH-065)
sc1_tmp=$(mktemp)
sc2_tmp=$(mktemp)
trap 'rm -f "${sc1_tmp:-}" "${sc2_tmp:-}"' EXIT

timeout "${step_timeout}s" shellcheck -x -s bash -f gcc -S error -e SC1090,SC1091,SC1105,SC2168,SC2316 "${check_files[@]}" >"$sc1_tmp" 2>&1 &
sc1_pid=$!
timeout "${step_timeout}s" shellcheck -x -s bash -f gcc -i SC2154,SC2155 -e SC1090,SC1091,SC1105,SC2034,SC2168,SC2316 "${check_files[@]}" >"$sc2_tmp" 2>&1 &
sc2_pid=$!

sc1_rc=0
sc2_rc=0
wait "$sc1_pid" || sc1_rc=$?
wait "$sc2_pid" || sc2_rc=$?

sc1_out=$(< "$sc1_tmp")
sc2_out=$(< "$sc2_tmp")
rm -f "$sc1_tmp" "$sc2_tmp"

if (( sc1_rc != 0 )); then
    emit_fail "shellcheck" "$sc1_rc" "FAIL" "UNTESTED" "UNTESTED" "$sc1_out"
fi
if (( sc2_rc != 0 )); then
    emit_fail "shellcheck" "$sc2_rc" "FAIL" "UNTESTED" "UNTESTED" "$sc2_out"
fi

# 3. Universalism & Systemd Contract Linter
lint_out=""
lint_rc=0
lint_out=$(timeout "${step_timeout}s" "$lint_bin" -q --root "$target_root" --target "$target_script" 2>&1) || lint_rc=$?
if (( lint_rc != 0 )); then
    emit_fail "lint" "$lint_rc" "PASS" "FAIL" "UNTESTED" "$lint_out"
fi

# 4. Hermetic Test Suite
test_out=""
test_rc=0
test_out=$(timeout "${step_timeout}s" "$test_bin" -q 2>&1) || test_rc=$?
if (( test_rc != 0 )); then
    emit_fail "test" "$test_rc" "PASS" "PASS" "FAIL" "$test_out"
fi

clean_test_out=$(printf '%s\n' "$test_out" | sed 's/\x1b\[[0-9;]*m//g')
pass_count=$(printf '%s\n' "$clean_test_out" | sed -nE 's/.*ALL ([0-9]+) TESTS PASSED.*/\1/p' | tail -n 1)
pass_count="${pass_count:-0}"

if (( pass_count == 0 )); then
    emit_fail "test" 1 "PASS" "PASS" "ZERO_TESTS" "Anti-Green-Test-Illusion Gate violated: 0 tests executed"
fi

# 5. README Test Count Badge & Coverage Line Synchronization Gate (PATCH-064)
if [[ -f "$target_root/README.md" ]] && grep -q 'SRE%20Tests-' "$target_root/README.md"; then
    if ! grep -q "SRE%20Tests-${pass_count}%2F${pass_count}%20Passing" "$target_root/README.md" || \
       ! grep -q "\*\*Coverage:\*\* ${pass_count} deterministic assertions" "$target_root/README.md"; then
        emit_fail "readme_sync" 1 "PASS" "PASS" "${pass_count}/${pass_count}" \
            "$target_root/README.md: test count badge or Coverage line out of sync with actual pass_count (${pass_count})"
    fi
fi

printf '=== [PASS] ===\n%s\n' "$clean_test_out" > "$err_log"
if (( quiet )); then
    echo "BASH_VERIFY: PASS | TESTS: ${pass_count}/${pass_count} | SHELLCHECK: CLEAN | LINT: CLEAN | TARGET: eos-cleaner"
else
    echo "✔ All Bash checks passed: syntax, shellcheck, universalism lint, and ${pass_count}/${pass_count} hermetic tests."
fi
exit 0
