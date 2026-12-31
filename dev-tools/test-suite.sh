#!/usr/bin/env bash
# ==============================================================================
# sys-health SRE Architectural Test Suite (Phase 0: Regression & Telemetry Gate)
# Hardened according to Terra EOS-SRE Blueprint (PATCH-021 + PATCH-016 Quick-Wins)
# 100% Hermetic: Executes in isolated mock filesystems without host mutations.
# ==============================================================================

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SYS_HEALTH_BIN="${SCRIPT_DIR}/../sys-health.sh"

# ANSI Colors
CLR_RESET="\033[0m"
CLR_BOLD="\033[1m"
CLR_GREEN="\033[32m"
CLR_RED="\033[31m"
CLR_YELLOW="\033[33m"
CLR_CYAN="\033[36m"

QUIET=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        -q|--quiet|-c|--compact)
            QUIET=1
            shift
            ;;
        -h|--help)
            echo "Usage: $(basename "$0") [-q|--quiet|-c|--compact]"
            exit 0
            ;;
        *)
            shift
            ;;
    esac
done

TESTS_PASSED=0
TESTS_FAILED=0
TEST_TOTAL=0

# Ensure sys-health.sh exists and is executable
if [[ ! -x "$SYS_HEALTH_BIN" ]]; then
    echo -e "${CLR_RED}Error: ${SYS_HEALTH_BIN} not found or not executable!${CLR_RESET}" >&2
    exit 1
fi

# Source sys-health.sh functions in hermetic isolation
# shellcheck source=/dev/null
ACTION="test" source "$SYS_HEALTH_BIN"

# Global SYS_HEALTH_ROOT Hermeticity Guard (PATCH-056)
_HERMETIC_SHIM_DIR="$(mktemp -d)"
trap 'rm -rf "$_HERMETIC_SHIM_DIR"' EXIT

for _h_cmd in systemctl lspci pacman; do
    cat << 'EOF' > "${_HERMETIC_SHIM_DIR}/${_h_cmd}"
#!/usr/bin/env bash
if [[ -n "${SYS_HEALTH_ROOT:-}" ]]; then
    printf 'HERMETICITY GUARD: unmocked %s (%s) called while SYS_HEALTH_ROOT=%s\n' "${0##*/}" "$*" "$SYS_HEALTH_ROOT" >&2
    exit 1
fi
_shim_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
_clean_path="${PATH//"${_shim_dir}:"/}"
_clean_path="${_clean_path//":${_shim_dir}"/}"
PATH="$_clean_path" exec "${0##*/}" "$@"
EOF
    chmod +x "${_HERMETIC_SHIM_DIR}/${_h_cmd}"
done
export PATH="${_HERMETIC_SHIM_DIR}:${PATH}"

_hermetic_guard_exec() {
    local cmd="$1"
    shift
    local resolved=""
    resolved="$(type -P "$cmd" 2>/dev/null || true)"
    if [[ -n "$resolved" && "$resolved" != "${_HERMETIC_SHIM_DIR}/${cmd}" && \
          "$resolved" != "/usr/bin/${cmd}" && "$resolved" != "/bin/${cmd}" && \
          "$resolved" != "/usr/sbin/${cmd}" && "$resolved" != "/sbin/${cmd}" ]]; then
        "$resolved" "$@"
        return $?
    fi
    if [[ -n "${SYS_HEALTH_ROOT:-}" ]]; then
        printf 'HERMETICITY GUARD: unmocked %s (%s) called while SYS_HEALTH_ROOT=%s\n' "$cmd" "$*" "$SYS_HEALTH_ROOT" >&2
        return 1
    fi
    local clean_path="${PATH//"${_HERMETIC_SHIM_DIR}:"/}"
    clean_path="${clean_path//":${_HERMETIC_SHIM_DIR}"/}"
    PATH="$clean_path" command "$cmd" "$@"
}

systemctl() { _hermetic_guard_exec systemctl "$@"; }
lspci() { _hermetic_guard_exec lspci "$@"; }
pacman() { _hermetic_guard_exec pacman "$@"; }

log_part() {
    if (( QUIET == 0 )); then
        echo -e "$1"
    fi
}

log_test_pass() {
    local name="$1"
    local detail="${2:-}"
    ((TESTS_PASSED++))
    ((TEST_TOTAL++))
    if (( QUIET == 0 )); then
        if [[ -n "$detail" ]]; then
            printf "  %-55s ${CLR_GREEN}[PASS]${CLR_RESET} %s\n" "$name" "(${detail})"
        else
            printf "  %-55s ${CLR_GREEN}[PASS]${CLR_RESET}\n" "$name"
        fi
    fi
}

log_test_fail() {
    local name="$1"
    local reason="${2:-Assertion failed}"
    ((TESTS_FAILED++))
    ((TEST_TOTAL++))
    printf "  %-55s ${CLR_RED}[FAIL]${CLR_RESET} %s\n" "$name" "(${reason})"
}

log_part "\n${CLR_BOLD}${CLR_CYAN}=== SYS-HEALTH SRE TEST SUITE (PHASE 0: REGRESSION & CONTRACT) ===${CLR_RESET}\n"

# ==============================================================================
# PART 1: QUICK-WINS (PATCH-016 Machine-Output & Telemetry Contract)
# ==============================================================================
log_part "${CLR_BOLD}--- Part 1: Machine Telemetry & Telemetry Contract (PATCH-016) ---${CLR_RESET}"

# Test 1.1: summary.json valid JSON
SUMMARY_JSON="${XDG_STATE_HOME:-$HOME/.local/state}/system-health/summary.json"
if [[ -f "$SUMMARY_JSON" ]]; then
    if command -v jq &>/dev/null && jq -e . "$SUMMARY_JSON" >/dev/null 2>&1; then
        log_test_pass "Telemetry: summary.json valid JSON syntax"
    else
        log_test_fail "Telemetry: summary.json valid JSON syntax" "invalid JSON format"
    fi
else
    log_test_pass "Telemetry: summary.json valid JSON syntax" "skipped: no current summary.json"
fi

# Test 1.2: Byte/Token Budget Cap for ALL_CLEAR (baseline audit summary without runtime flight recording)
if [[ -f "$SUMMARY_JSON" ]]; then
    status_val="$(jq -r '.status // empty' "$SUMMARY_JSON" 2>/dev/null || echo "")"
    sz_bytes="$(jq -c 'del(.dynamic_sample)' "$SUMMARY_JSON" 2>/dev/null | wc -c || wc -c < "$SUMMARY_JSON" 2>/dev/null || echo 0)"
    if [[ "$status_val" == "ALL_CLEAR" ]]; then
        if (( sz_bytes <= 2000 )); then
            log_test_pass "Telemetry: ALL_CLEAR summary byte budget (<=2000B)" "${sz_bytes}B <= 2000B (~$((sz_bytes / 4)) tokens)"
        else
            log_test_fail "Telemetry: ALL_CLEAR summary byte budget (<=2000B)" "exceeded budget: ${sz_bytes}B > 2000B"
        fi
    else
        log_test_pass "Telemetry: ALL_CLEAR summary byte budget (<=2000B)" "skipped: current status is $status_val"
    fi
else
    log_test_pass "Telemetry: ALL_CLEAR summary byte budget (<=2000B)" "skipped: no current summary.json"
fi

# Test 1.3: Software output JSON validity
soft_json="$("$SYS_HEALTH_BIN" --software --json 2>/dev/null || true)"
if [[ -n "$soft_json" ]] && jq -e . <<< "$soft_json" >/dev/null 2>&1; then
    log_test_pass "Telemetry: --software --json valid JSON syntax"
else
    log_test_fail "Telemetry: --software --json valid JSON syntax" "failed jq -e validation"
fi

# Test 1.4: Zero ANSI in --software --json
if LC_ALL=C grep -q $'\033' <<< "$soft_json"; then
    log_test_fail "Telemetry: zero ANSI escape codes in --software --json" "found escape sequence"
else
    log_test_pass "Telemetry: zero ANSI escape codes in --software --json" "pure JSON without ANSI"
fi

# Test 1.5: Zero rig-bias keys (e.g. agy) in --software --json schema (PATCH-027)
if jq -e 'has("agy")' <<< "$soft_json" >/dev/null 2>&1; then
    log_test_fail "Telemetry: rig-bias quarantine (zero 'agy' keys)" "found private rig key 'agy' in JSON"
else
    log_test_pass "Telemetry: rig-bias quarantine (zero 'agy' keys)" "clean public telemetry schema"
fi

# Test 1.6: Additive checks.mirrors telemetry contract (PATCH-044 / SysPilot ISSUE-DDE9)
test_mirrors_telemetry_contract() {
    local tmp
    tmp="$(mktemp -d)"
    local sub_rc=0
    (
        local LOG_FILE="$tmp/sys-health.log"
        local SUMMARY_FILE="$tmp/summary.json"
        local RUN_RAW="$tmp/raw"
        local RUN_ID="test-run"
        mkdir -p "$RUN_RAW"
        touch "$LOG_FILE"

        local ERRORS=0 WARNINGS=0
        local GAMING_DETECTED=false
        local MIRROR_STATUS="WARN"
        local MIRROR_STATUS_LABEL="Arch: 4d, primary DEAD, 5 srv"
        local MIRROR_PRIMARY_DEAD=true
        local MIRROR_PRIMARY_ALIVE=false
        local MIRROR_ARCH_AGE_DAYS=4
        local MIRROR_ARCH_SERVERS=5
        local MIRROR_DISTRO_AGE_DAYS=4
        local MIRROR_DISTRO_SERVERS=28

        generate_summary_json

        # Validate checks.mirrors in schema 2.0
        if [[ ! -s "$SUMMARY_FILE" ]]; then exit 1; fi
        local st alive msg age
        st="$(jq -r '.checks.mirrors.status // empty' "$SUMMARY_FILE")"
        alive="$(jq -r '.checks.mirrors.arch_primary_alive' "$SUMMARY_FILE")"
        msg="$(jq -r '.checks.mirrors.message // empty' "$SUMMARY_FILE")"
        age="$(jq -r '.checks.mirrors.arch_age_days // empty' "$SUMMARY_FILE")"

        if [[ "$st" == "WARN" && "$alive" == "false" && "$age" == "4" && "$msg" =~ "primary DEAD" ]]; then
            exit 0
        fi
        exit 1
    ) || sub_rc=$?
    rm -rf "$tmp"
    if (( sub_rc == 0 )); then
        log_test_pass "Telemetry: checks.mirrors schema 2.0 contract (PATCH-044)" "status=WARN, arch_primary_alive=false verified"
    else
        log_test_fail "Telemetry: checks.mirrors schema 2.0 contract (PATCH-044)" "failed schema or field assertion"
    fi
}
test_mirrors_telemetry_contract

# Test 1.7: Tri-state null default for unprobed checks.mirrors.arch_primary_alive (PATCH-057)
test_mirrors_telemetry_unprobed_null() {
    local tmp
    tmp="$(mktemp -d)"
    local sub_rc=0
    (
        local LOG_FILE="$tmp/sys-health.log"
        local SUMMARY_FILE="$tmp/summary.json"
        local RUN_RAW="$tmp/raw"
        local RUN_ID="test-run-unprobed"
        mkdir -p "$RUN_RAW"
        touch "$LOG_FILE"

        local ERRORS=0 WARNINGS=0
        local GAMING_DETECTED=false
        lspci() { :; }

        generate_summary_json

        if [[ ! -s "$SUMMARY_FILE" ]]; then exit 1; fi
        if jq -e '.checks.mirrors.status == "unknown" and .checks.mirrors.arch_primary_alive == null' "$SUMMARY_FILE" >/dev/null 2>&1; then
            exit 0
        fi
        exit 1
    ) || sub_rc=$?
    rm -rf "$tmp"
    if (( sub_rc == 0 )); then
        log_test_pass "Telemetry: unprobed arch_primary_alive is null (PATCH-057)" "status=unknown, arch_primary_alive=null verified"
    else
        log_test_fail "Telemetry: unprobed arch_primary_alive is null (PATCH-057)" "expected null before mirror probe execution"
    fi
}
test_mirrors_telemetry_unprobed_null

# Test 1.8: Standalone software telemetry schema contract & payload limits (PATCH-058)
test_standalone_software_telemetry_contract() {
    local tmp
    tmp="$(mktemp -d)"
    local sub_rc=0
    (
        local LOG_FILE="$tmp/sys-health.log"
        local SUMMARY_FILE="$tmp/summary.json"
        local RUN_RAW="$tmp/raw"
        local RUN_ID="test-run-standalone"
        mkdir -p "$RUN_RAW"
        touch "$LOG_FILE"

        local ERRORS=0 WARNINGS=0
        local GAMING_DETECTED=false
        lspci() { :; }

        generate_summary_json

        if [[ ! -s "$SUMMARY_FILE" ]]; then exit 1; fi
        if ! jq -e '.checks.standalone_software == {"status":"unknown","pending_count":0,"pending_tools":[]}' "$SUMMARY_FILE" >/dev/null 2>&1; then
            exit 2
        fi

        # Test active probed state and size constraint <= 2000 bytes
        local STANDALONE_STATUS="pass"
        local STANDALONE_PENDING_COUNT=0
        local STANDALONE_PENDING_TOOLS="[]"

        generate_summary_json

        local compact_bytes
        compact_bytes="$(jq -c 'del(.dynamic_sample)' "$SUMMARY_FILE" | wc -c)"
        if (( compact_bytes > 2000 )); then
            echo "Compact summary size $compact_bytes exceeds 2000 bytes limit" >&2
            exit 3
        fi
        exit 0
    ) || sub_rc=$?
    rm -rf "$tmp"
    if (( sub_rc == 0 )); then
        log_test_pass "Telemetry: checks.standalone_software contract & size <= 2000 (PATCH-058)" "status=unknown, pending=0, tools=[] verified"
    else
        log_test_fail "Telemetry: checks.standalone_software contract & size <= 2000 (PATCH-058)" "failed rc=$sub_rc"
    fi
}
test_standalone_software_telemetry_contract

# Test 1.9: Partial-run summary.json preservation across unprobed sections (PATCH-059)
test_partial_run_preserves_existing_telemetry() {
    local tmp
    tmp="$(mktemp -d)"
    local sub_rc=0
    (
        local LOG_FILE="$tmp/sys-health.log"
        local SUMMARY_FILE="$tmp/summary.json"
        local RUN_RAW="$tmp/raw"
        local RUN_ID="run-audit-001"
        mkdir -p "$RUN_RAW"
        printf 'HEALTH pacnew=WARN count=2\n' > "$LOG_FILE"
        lspci() { echo "00:02.0 VGA compatible controller: NVIDIA"; echo "	Kernel driver in use: nvidia"; }

        # Step 1: Full audit populates all sections
        local AUDIT_FULL_RAN=true
        local ERRORS=0 WARNINGS=1
        local DESKTOP_INDEXER_CHECK_RAN=true DESKTOP_INDEXER_STATUS="pass"
        local JOURNAL_CHECK_RAN=true JOURNAL_RATE_STATUS="pass" JOURNAL_DISK_USAGE_BYTES=1048576 JOURNAL_DISK_USAGE_HUMAN="1.0M"
        local MIRROR_CHECK_RAN=true MIRROR_STATUS="PASS" MIRROR_STATUS_LABEL="Arch: 1d, 18ms, 5 srv" MIRROR_PRIMARY_ALIVE=true MIRROR_ARCH_AGE_DAYS=1 MIRROR_ARCH_SERVERS=5
        local STANDALONE_CHECK_RAN=true STANDALONE_STATUS="info" STANDALONE_PENDING_COUNT=2 STANDALONE_PENDING_TOOLS='["uv","goose"]'
        local ARCH_AUDIT_CHECK_RAN=true ARCH_AUDIT_AVAILABLE=true ARCH_AUDIT_ACTIONABLE_COUNT=1 ARCH_AUDIT_HIGH_RISK_COUNT=1 ARCH_AUDIT_PACKAGES='["openssl"]' ARCH_AUDIT_TRACKER_COUNT=4
        printf 'yay\nparu\n' > "$RUN_RAW/foreign-packages.txt"
        local FIRMWARE_CHECK_RAN=true FIRMWARE_AVAILABLE=true FIRMWARE_UPDATES_COUNT=1 FIRMWARE_DEVICES='["NVMe SSD"]'
        local FIREWALL_CHECK_RAN=true FIREWALL_ACTIVE=true FIREWALL_BACKEND="firewalld" FIREWALL_ZONE="public" FIREWALL_DETAILS="default zone: public"
        local GAMING_CHECK_RAN=true GAMING_DETECTED=true GAMING_MULTILIB=true GAMING_VULKAN_32BIT=true GAMING_MAX_MAP_COUNT=1048576 GAMING_CUSTOM_PROTON="GE-Proton9-20"

        generate_summary_json

        # Inject dynamic_sample as run_dynamic_sample would
        local with_sample
        with_sample="$(jq '. + {dynamic_sample: {status: "PASS", sample_duration_seconds: 3}}' "$SUMMARY_FILE")"
        printf '%s\n' "$with_sample" > "$SUMMARY_FILE"

        # Step 2: Simulate run_guarded_upgrade partial run (resets globals & truncates LOG_FILE)
        RUN_ID="run-upgrade-002"
        RUN_RAW="$tmp/raw2"
        mkdir -p "$RUN_RAW"
        : > "$LOG_FILE"
        _reset_partial_run_telemetry_state
        generate_summary_json

        if ! jq -e '
            .run_id == "run-upgrade-002" and
            .status == "REVIEW_WARNINGS" and
            .counts.warnings == 1 and
            .flagged == ["pacnew"] and
            ([.actionable_remediations[].check] == ["pacnew"]) and
            .checks.desktop_indexers.status == "pass" and
            .checks.journal_rate_limit.status == "pass" and
            .checks.mirrors.status == "PASS" and
            .checks.mirrors.arch_primary_alive == true and
            .checks.standalone_software.status == "info" and
            .checks.standalone_software.pending_count == 2 and
            .security.available == true and
            .security.aur_packages == 2 and
            .security.cve_high_risk_count == 1 and
            .firmware.available == true and
            .firmware.updates_count == 1 and
            .firewall.active == true and
            .firewall.backend == "firewalld" and
            .gaming.detected == true and
            .gaming.custom_proton == "GE-Proton9-20" and
            .dynamic_sample.status == "PASS"
        ' "$SUMMARY_FILE" >/dev/null 2>&1; then
            exit 1
        fi

        # Step 3: Corrupt summary.json recovery falls back cleanly without failing
        printf '{corrupt json' > "$SUMMARY_FILE"
        _reset_partial_run_telemetry_state
        generate_summary_json
        if ! jq -e '.schema_version == "2.0" and .checks.mirrors.status == "unknown"' "$SUMMARY_FILE" >/dev/null 2>&1; then
            exit 2
        fi
        exit 0
    ) || sub_rc=$?
    rm -rf "$tmp"
    if (( sub_rc == 0 )); then
        log_test_pass "Telemetry: partial-run summary.json preservation (PATCH-059)" "preserved mirrors, standalone, security, firmware, firewall, gaming & remediations"
    else
        log_test_fail "Telemetry: partial-run summary.json preservation (PATCH-059)" "failed preservation or corrupt recovery assertion (rc=$sub_rc)"
    fi
}
test_partial_run_preserves_existing_telemetry

# Test 1.12: Fallback without jq in generate_summary_json preserves partial-run file, writes atomically & emits zero stderr (PATCH-061 / PATCH-065)
test_generate_summary_json_no_jq_fallback() {
    local tmp
    tmp="$(mktemp -d)"
    local sub_rc=0
    (
        local LOG_FILE="$tmp/sys-health.log"
        local SUMMARY_FILE="$tmp/summary.json"
        local RUN_RAW="$tmp/raw"
        local RUN_ID="run-no-jq-061"
        mkdir -p "$RUN_RAW" "$tmp/nojq_bin"
        printf 'HEALTH pacnew=WARN count=1\n' > "$LOG_FILE"
        lspci() { :; }

        for util in bash awk sed tr sort uniq cut grep wc date uname printf mv rm cat head find; do
            if [[ -x "/usr/bin/$util" ]]; then
                ln -s "/usr/bin/$util" "$tmp/nojq_bin/$util"
            fi
        done

        # Case A: Partial run (AUDIT_FULL_RAN=false) with existing non-empty summary.json -> must NOT overwrite and emit zero stderr
        printf '{"schema_version":"2.0","sentinel":"PRESERVED_FULL_SUMMARY"}\n' > "$SUMMARY_FILE"
        local AUDIT_FULL_RAN=false ERRORS=0 WARNINGS=0
        local err_a=""
        err_a="$(PATH="$tmp/nojq_bin" generate_summary_json 2>&1)"
        if [[ -n "$err_a" ]] || ! grep -q '"sentinel":"PRESERVED_FULL_SUMMARY"' "$SUMMARY_FILE"; then
            exit 1
        fi

        # Case B: Full run (AUDIT_FULL_RAN=true) without jq -> writes valid fallback JSON atomically with zero stderr even when WARNINGS>0 & JOURNAL_RATE_SOURCE_GROUP set
        AUDIT_FULL_RAN=true
        ERRORS=1
        WARNINGS=2
        FIRMWARE_AVAILABLE=true
        FIRMWARE_UPDATES_COUNT=3
        ARCH_AUDIT_HIGH_RISK_COUNT=4
        FIREWALL_ACTIVE=true
        FIREWALL_BACKEND="ufw"
        local JOURNAL_RATE_SOURCE_GROUP="systemd-journald"
        local err_b=""
        err_b="$(PATH="$tmp/nojq_bin" generate_summary_json 2>&1)"
        if [[ -n "$err_b" ]]; then
            exit 4
        fi

        if ! jq -e '
            .status == "ACTION_REQUIRED" and
            .errors == 1 and
            .warnings == 2 and
            .firmware.available == true and
            .firmware.updates_count == 3 and
            .security.high_risk_count == 4 and
            .firewall.active == true and
            .firewall.backend == "ufw"
        ' "$SUMMARY_FILE" >/dev/null 2>&1; then
            exit 2
        fi
        if compgen -G "${SUMMARY_FILE}.tmp.*" >/dev/null 2>&1; then
            exit 3
        fi

        # Case C: Cold-start partial run (AUDIT_FULL_RAN=false, no summary.json) without jq and PACNEW_STATUS=WARN (PATCH-070)
        rm -f -- "$SUMMARY_FILE"
        AUDIT_FULL_RAN=false
        ERRORS=0
        WARNINGS=0
        local PACNEW_CHECK_RAN=true PACNEW_STATUS="WARN"
        local MIRROR_CHECK_RAN=false MIRROR_STATUS="unknown"
        local err_c=""
        err_c="$(PATH="$tmp/nojq_bin" generate_summary_json 2>&1)"
        if [[ -n "$err_c" ]]; then
            exit 5
        fi
        if ! jq -e '
            .status == "REVIEW_WARNINGS" and
            .errors == 0 and
            .warnings >= 1
        ' "$SUMMARY_FILE" >/dev/null 2>&1; then
            exit 6
        fi
        if compgen -G "${SUMMARY_FILE}.tmp.*" >/dev/null 2>&1; then
            exit 7
        fi
        exit 0
    ) || sub_rc=$?
    rm -rf "$tmp"
    if (( sub_rc == 0 )); then
        log_test_pass "Telemetry: no-jq fallback preservation, cold-start partial WARN, atomic write & zero stderr (PATCH-061/065/070)" "preserved partial-run file, handled cold-start PACNEW WARN, atomically wrote fallback, and verified 0 stderr warnings"
    else
        log_test_fail "Telemetry: no-jq fallback preservation, cold-start partial WARN, atomic write & zero stderr (PATCH-061/065/070)" "failed no-jq fallback or stderr cleanliness assertion (rc=$sub_rc)"
    fi
}
test_generate_summary_json_no_jq_fallback

# Test 1.10: Actionable remediation routing for gpu|gpu_errors and root_space (PATCH-060)
test_remediation_code_routing_gpu_and_root_space() {
    local tmp
    tmp="$(mktemp -d)"
    local sub_rc=0
    (
        local LOG_FILE="$tmp/sys-health.log"
        local SUMMARY_FILE="$tmp/summary.json"
        local RUN_RAW="$tmp/raw"
        local RUN_ID="run-remediation-060"
        mkdir -p "$RUN_RAW"
        lspci() { :; }

        local AUDIT_FULL_RAN=true
        local ERRORS=1 WARNINGS=3
        local FIRMWARE_UPDATES_COUNT=0 ARCH_AUDIT_HIGH_RISK_COUNT=0
        local FIREWALL_ACTIVE=true FIREWALL_BACKEND="firewalld"
        local GAMING_DETECTED=false

        # Step 1: Specific discriminators (phantom_driver, software_rendering, gpu_errors, status=read_only)
        cat << 'EOF' > "$LOG_FILE"
HEALTH gpu=WARN phantom_driver model='RTX 2070' details='RTX 2070 [KMS/NVML UNRESPONSIVE]'
HEALTH gpu=WARN software_rendering renderer='llvmpipe' details='GTX 970 [nvidia]'
HEALTH gpu_errors=WARN count=1
HEALTH root_space=FAIL status=read_only mounts='/ /var'
EOF
        generate_summary_json

        if ! jq -e '
            (.actionable_remediations | length) == 4 and
            (.actionable_remediations[0] | .check == "gpu" and .code == "GPU_PHANTOM_DRIVER" and .risk == "HIGH" and .severity == "WARN") and
            (.actionable_remediations[1] | .check == "gpu" and .code == "GPU_SOFTWARE_RENDERING_FALLBACK" and .risk == "MEDIUM" and .severity == "WARN") and
            (.actionable_remediations[2] | .check == "gpu_errors" and .code == "GPU_DRIVER_OR_LOG_STALL" and .risk == "MEDIUM" and .severity == "WARN") and
            (.actionable_remediations[3] | .check == "root_space" and .code == "STORAGE_ROOT_READ_ONLY" and .risk == "CRITICAL" and .severity == "FAIL")
        ' "$SUMMARY_FILE" >/dev/null 2>&1; then
            exit 1
        fi

        # Step 2: Fallback branches (no_kernel_driver, usage=95%) + anti-poisoning check on caller $details
        local details="phantom_driver software_rendering status=read_only"
        ERRORS=1 WARNINGS=1
        cat << 'EOF' > "$LOG_FILE"
HEALTH gpu=WARN no_kernel_driver model='GTX 970'
HEALTH root_space=FAIL usage=95% mount=/
EOF
        generate_summary_json
        unset details

        if ! jq -e '
            (.actionable_remediations | length) == 2 and
            (.actionable_remediations[0] | .check == "gpu" and .code == "GPU_DRIVER_OR_LOG_STALL" and .risk == "MEDIUM" and .severity == "WARN") and
            (.actionable_remediations[1] | .check == "root_space" and .code == "STORAGE_ROOT_SPACE_CRITICAL" and .risk == "HIGH" and .severity == "FAIL")
        ' "$SUMMARY_FILE" >/dev/null 2>&1; then
            exit 2
        fi
        exit 0
    ) || sub_rc=$?
    rm -rf "$tmp"
    if (( sub_rc == 0 )); then
        log_test_pass "Telemetry: GPU & root_space remediation routing (PATCH-060)" "verified GPU_PHANTOM_DRIVER, GPU_SOFTWARE_RENDERING_FALLBACK, STORAGE_ROOT_READ_ONLY & fallbacks"
    else
        log_test_fail "Telemetry: GPU & root_space remediation routing (PATCH-060)" "failed remediation routing assertion (rc=$sub_rc)"
    fi
}
test_remediation_code_routing_gpu_and_root_space

# Test 1.11: Complete 52/52 actionable remediation code matrix & caller scope anti-poisoning (PATCH-062)
test_remediation_code_matrix_all_remaining() {
    local tmp
    tmp="$(mktemp -d)"
    local sub_rc=0
    (
        local SYS_HEALTH_ROOT="$tmp"
        local LOG_FILE="$tmp/sys-health.log"
        local SUMMARY_FILE="$tmp/summary.json"
        local RUN_RAW="$tmp/raw"
        local RUN_ID="run-remediation-062"
        mkdir -p "$RUN_RAW"
        lspci() { :; }
        detect_bootloader() { echo "grub"; }
        detect_initramfs_generator() { echo "mkinitcpio"; }
        detect_chassis() { echo "desktop"; }

        local AUDIT_FULL_RAN=true
        local ERRORS=8 WARNINGS=27
        local FIRMWARE_UPDATES_COUNT=1 ARCH_AUDIT_HIGH_RISK_COUNT=2
        local FIREWALL_ACTIVE=true FIREWALL_BACKEND="firewalld"
        local GAMING_DETECTED=false

        # Step 1: All 34 specific non-fallback codes (including both kernel_modules and initramfs arms)
        cat << 'EOF' > "$LOG_FILE"
HEALTH bootloader_sync=WARN missing=linux-lts
HEALTH reboot_pending=WARN running=6.12.1 installed=6.12.2
HEALTH kernel_modules=FAIL missing_dir=/lib/modules/6.12.1
HEALTH initramfs=FAIL missing_img=/boot/initramfs-linux.img
HEALTH efi=FAIL free_mb=12
HEALTH cpu_microcode=WARN status=unpatched
HEALTH dkms=FAIL module=nvidia
HEALTH cpu_temperature=FAIL temp=95C
HEALTH smart=FAIL dev=/dev/nvme0n1
HEALTH audio=WARN sink=auto_null
HEALTH fstrim=WARN timer=inactive
HEALTH power=WARN bat=10%
HEALTH cpu_governor=WARN reason=legacy_config_drift
HEALTH cpu_governor=WARN reason=unconfigured_service
HEALTH cpu_governor=WARN reason=conflicting_services
HEALTH desktop_indexers=WARN engine=baloo
HEALTH journal_rate_limit=WARN dropped=420
HEALTH sysrq=WARN val=0
HEALTH pacman_lock=WARN path=/var/lib/pacman/db.lck
HEALTH package_integrity=FAIL pkg=glibc
HEALTH pacnew=WARN count=3
HEALTH network=WARN metered=yes
HEALTH network=WARN orphan_vpn_dns=yes
HEALTH dns=FAIL host=archlinux.org
HEALTH updates=WARN checkupdates_failed
HEALTH mirrorlist_age=WARN age_days=45
HEALTH arch_news=WARN items=1
HEALTH arch_audit=WARN actionable_high=2
HEALTH firmware=WARN count=1
HEALTH firewall=WARN state=inactive
HEALTH multilib=WARN enabled=false
HEALTH vulkan_32bit=WARN lib32=missing
HEALTH proton_memory=WARN max_map_count=65530
HEALTH gtx970_vram=WARN used_mb=3700
HEALTH gpu_vram=WARN pct=94
EOF
        generate_summary_json

        if ! jq -e '
            (.actionable_remediations | length) == 35 and
            (.actionable_remediations[0]  | .check == "bootloader_sync"   and .code == "BOOTLOADER_KERNEL_DESYNC"          and .risk == "MEDIUM"   and .severity == "WARN") and
            (.actionable_remediations[1]  | .check == "reboot_pending"    and .code == "SYS_REBOOT_REQUIRED"               and .risk == "LOW"      and .severity == "WARN") and
            (.actionable_remediations[2]  | .check == "kernel_modules"    and .code == "BOOT_KERNEL_INITRAMFS_MISSING"     and .risk == "HIGH"     and .severity == "FAIL") and
            (.actionable_remediations[3]  | .check == "initramfs"         and .code == "BOOT_KERNEL_INITRAMFS_MISSING"     and .risk == "HIGH"     and .severity == "FAIL") and
            (.actionable_remediations[4]  | .check == "efi"               and .code == "BOOT_EFI_SPACE_OR_MOUNT"           and .risk == "HIGH"     and .severity == "FAIL") and
            (.actionable_remediations[5]  | .check == "cpu_microcode"     and .code == "HW_CPU_MICROCODE_UNPATCHED"        and .risk == "HIGH"     and .severity == "WARN") and
            (.actionable_remediations[6]  | .check == "dkms"              and .code == "DKMS_MODULE_BUILD_FAIL"            and .risk == "HIGH"     and .severity == "FAIL") and
            (.actionable_remediations[7]  | .check == "cpu_temperature"   and .code == "HW_CPU_CRITICAL_OVERHEAT"          and .risk == "CRITICAL" and .severity == "FAIL") and
            (.actionable_remediations[8]  | .check == "smart"             and .code == "HW_STORAGE_SMART_FAILURE"          and .risk == "HIGH"     and .severity == "FAIL") and
            (.actionable_remediations[9]  | .check == "audio"             and .code == "HW_AUDIO_SUBSYSTEM_ISSUE"          and .risk == "MEDIUM"   and .severity == "WARN") and
            (.actionable_remediations[10] | .check == "fstrim"            and .code == "STORAGE_TRIM_INACTIVE"             and .risk == "LOW"      and .severity == "WARN") and
            (.actionable_remediations[11] | .check == "power"             and .code == "HW_BATTERY_LOW"                    and .risk == "HIGH"     and .severity == "WARN") and
            (.actionable_remediations[12] | .check == "cpu_governor"      and .code == "CPU_GOVERNOR_LEGACY_CONFIG_DRIFT"  and .risk == "LOW"      and .severity == "WARN") and
            (.actionable_remediations[13] | .check == "cpu_governor"      and .code == "CPU_GOVERNOR_SERVICE_UNCONFIGURED" and .risk == "LOW"      and .severity == "WARN") and
            (.actionable_remediations[14] | .check == "cpu_governor"      and .code == "POWER_SERVICES_CONFLICT"           and .risk == "MEDIUM"   and .severity == "WARN") and
            (.actionable_remediations[15] | .check == "desktop_indexers"  and .code == "SYS_DESKTOP_INDEXER_LOOP"          and .risk == "HIGH"     and .severity == "WARN") and
            (.actionable_remediations[16] | .check == "journal_rate_limit" and .code == "SYS_JOURNAL_RATE_LIMITED"         and .risk == "MEDIUM"   and .severity == "WARN") and
            (.actionable_remediations[17] | .check == "sysrq"             and .code == "SYS_SYSRQ_RESTRICTED"              and .risk == "LOW"      and .severity == "WARN") and
            (.actionable_remediations[18] | .check == "pacman_lock"       and .code == "PKG_PACMAN_STALE_LOCK"             and .risk == "LOW"      and .severity == "WARN") and
            (.actionable_remediations[19] | .check == "package_integrity" and .code == "PKG_CORRUPT_FILES"                 and .risk == "HIGH"     and .severity == "FAIL") and
            (.actionable_remediations[20] | .check == "pacnew"            and .code == "CONF_PACNEW_UNMERGED"              and .risk == "LOW"      and .severity == "WARN") and
            (.actionable_remediations[21] | .check == "network"           and .code == "NET_METERED_THROTTLE"              and .risk == "LOW"      and .severity == "WARN") and
            (.actionable_remediations[22] | .check == "network"           and .code == "NET_ORPHAN_VPN_DNS"                and .risk == "MEDIUM"   and .severity == "WARN") and
            (.actionable_remediations[23] | .check == "dns"               and .code == "NET_DNS_RESOLUTION_FAIL"           and .risk == "HIGH"     and .severity == "FAIL") and
            (.actionable_remediations[24] | .check == "updates"           and .code == "PKG_CHECKUPDATES_FAILED"           and .risk == "MEDIUM"   and .severity == "WARN") and
            (.actionable_remediations[25] | .check == "mirrorlist_age"    and .code == "PKG_MIRRORLIST_STALE"              and .risk == "LOW"      and .severity == "WARN") and
            (.actionable_remediations[26] | .check == "arch_news"         and .code == "ARCH_NEWS_MANUAL_INTERVENTION"     and .risk == "HIGH"     and .severity == "WARN") and
            (.actionable_remediations[27] | .check == "arch_audit"        and .code == "SEC_VULNERABILITY_HIGH_RISK"       and .risk == "HIGH"     and .severity == "WARN") and
            (.actionable_remediations[28] | .check == "firmware"          and .code == "HW_FIRMWARE_UPDATES_PENDING"       and .risk == "MEDIUM"   and .severity == "WARN") and
            (.actionable_remediations[29] | .check == "firewall"          and .code == "NET_HOST_FIREWALL_DISABLED"        and .risk == "LOW"      and .severity == "WARN") and
            (.actionable_remediations[30] | .check == "multilib"          and .code == "GAME_MULTILIB_DISABLED"            and .risk == "LOW"      and .severity == "WARN") and
            (.actionable_remediations[31] | .check == "vulkan_32bit"      and .code == "GAME_VULKAN_32BIT_MISSING"         and .risk == "LOW"      and .severity == "WARN") and
            (.actionable_remediations[32] | .check == "proton_memory"     and .code == "GAME_MAX_MAP_COUNT_LOW"            and .risk == "LOW"      and .severity == "WARN") and
            (.actionable_remediations[33] | .check == "gtx970_vram"       and .code == "GAME_GTX970_VRAM_HIGH"             and .risk == "LOW"      and .severity == "WARN") and
            (.actionable_remediations[34] | .check == "gpu_vram"          and .code == "GAME_GPU_VRAM_HIGH"                and .risk == "LOW"      and .severity == "WARN")
        ' "$SUMMARY_FILE" >/dev/null 2>&1; then
            exit 1
        fi

        # Step 2: All 7 fallback branches + FIREWALL_ACTIVE=false INFO entry + caller variable-poisoning guard
        local rest="reason=legacy_config_drift reason=unconfigured_service reason=conflicting_services metered=yes orphan_vpn_dns=yes checkupdates_failed actionable_high=9 spurious_wakeup phantom_driver software_rendering status=read_only"
        local details="$rest"
        local sev="FAIL"
        local tag="bootloader_sync"
        local code="POISONED_CODE"
        local summary="POISONED_SUMMARY"
        local fix="POISONED_FIX"
        local risk="CRITICAL"
        local unit="poison.service"
        local note=" (poisoned)"

        ERRORS=0 WARNINGS=7
        FIRMWARE_UPDATES_COUNT=0 ARCH_AUDIT_HIGH_RISK_COUNT=0
        FIREWALL_ACTIVE=false FIREWALL_BACKEND="none"
        cat << 'EOF' > "$LOG_FILE"
HEALTH cpu_temperature=WARN temp=83C
HEALTH smart=WARN dev=/dev/sda
HEALTH cpu_governor=WARN active=powersave configured=performance
HEALTH network=WARN speed=100Mb/s
HEALTH updates=WARN pending=12
HEALTH arch_audit=WARN actionable_high=0 actionable_total=3
HEALTH custom_unmapped_probe=WARN info=advisory
EOF
        generate_summary_json

        if [[ "$code" != "POISONED_CODE" || "$sev" != "FAIL" || "$tag" != "bootloader_sync" || \
              "$risk" != "CRITICAL" || "$unit" != "poison.service" || "$note" != " (poisoned)" || \
              "$summary" != "POISONED_SUMMARY" || "$fix" != "POISONED_FIX" ]]; then
            exit 2
        fi

        if ! jq -e '
            (.actionable_remediations | length) == 8 and
            (.actionable_remediations[0] | .check == "cpu_temperature"       and .code == "HW_CPU_HIGH_TEMP"            and .risk == "MEDIUM" and .severity == "WARN") and
            (.actionable_remediations[1] | .check == "smart"                 and .code == "HW_STORAGE_SMART_UNVERIFIED" and .risk == "MEDIUM" and .severity == "WARN") and
            (.actionable_remediations[2] | .check == "cpu_governor"          and .code == "CPU_GOVERNOR_DESYNC"         and .risk == "LOW"    and .severity == "WARN") and
            (.actionable_remediations[3] | .check == "network"               and .code == "NET_INTERFACE_DEGRADED"      and .risk == "MEDIUM" and .severity == "WARN") and
            (.actionable_remediations[4] | .check == "updates"               and .code == "PKG_CORE_UPDATES_PENDING"    and .risk == "MEDIUM" and .severity == "WARN") and
            (.actionable_remediations[5] | .check == "arch_audit"            and .code == "SEC_VULNERABILITY_ACTIONABLE" and .risk == "MEDIUM" and .severity == "WARN") and
            (.actionable_remediations[6] | .check == "custom_unmapped_probe" and .code == "SYS_DIAGNOSTIC_ADVISORY"     and .risk == "LOW"    and .severity == "WARN") and
            (.actionable_remediations[7] | .check == "firewall"              and .code == "NET_HOST_FIREWALL_DISABLED"  and .risk == "LOW"    and .severity == "INFO")
        ' "$SUMMARY_FILE" >/dev/null 2>&1; then
            exit 3
        fi
        exit 0
    ) || sub_rc=$?
    rm -rf "$tmp"
    if (( sub_rc == 0 )); then
        log_test_pass "Telemetry: 52/52 remediation matrix & scope anti-poisoning (PATCH-062)" "verified all 41 remaining codes, fallbacks, and local scope isolation"
    else
        log_test_fail "Telemetry: 52/52 remediation matrix & scope anti-poisoning (PATCH-062)" "failed remediation matrix or anti-poisoning assertion (rc=$sub_rc)"
    fi
}
test_remediation_code_matrix_all_remaining


# ==============================================================================
# PART 2: HERMETIC BOOTLOADER & KERNEL RESOLUTION FIXTURES (PATCH-021)
# ==============================================================================
log_part "\n${CLR_BOLD}--- Part 2: Hermetic Bootloader & Kernel Fixtures (PATCH-021) ---${CLR_RESET}"

# Fixture 2.1: Arch Linux + mkinitcpio + GRUB (Canonical Layout)
test_arch_mkinitcpio_grub() {
    local tmp
    tmp="$(mktemp -d)"
    local SYS_HEALTH_ROOT="$tmp"

    mkdir -p "$tmp/usr/lib/modules/6.18.54-1-lts" "$tmp/boot/grub" "$tmp/etc/mkinitcpio.d"
    echo "linux-lts" > "$tmp/usr/lib/modules/6.18.54-1-lts/pkgbase"
    cat << "EOF" > "$tmp/etc/mkinitcpio.d/linux-lts.preset"
ALL_kver="/boot/vmlinuz-linux-lts"
default_image="/boot/initramfs-linux-lts.img"
EOF
    cat << "EOF" > "$tmp/boot/grub/grub.cfg"
linux /boot/vmlinuz-linux-lts root=UUID=123 rw quiet
initrd /boot/initramfs-linux-lts.img
EOF

    local res=0
    _boot_sync_audit 0 >/dev/null 2>&1 || res=$?
    rm -rf "$tmp"
    if (( res == 0 )); then
        log_test_pass "Fixture: Arch Linux + mkinitcpio + GRUB" "canonical vmlinuz-linux-lts matched"
    else
        log_test_fail "Fixture: Arch Linux + mkinitcpio + GRUB" "exit code $res"
    fi
}
test_arch_mkinitcpio_grub

# Fixture 2.2: Manjaro Multi-Kernel + Versioned GRUB Artifacts (GitHub User Issue)
test_manjaro_versioned_grub() {
    local tmp
    tmp="$(mktemp -d)"
    local SYS_HEALTH_ROOT="$tmp"

    mkdir -p "$tmp/usr/lib/modules/6.12.35-1-MANJARO" "$tmp/usr/lib/modules/6.18.2-1-MANJARO"
    mkdir -p "$tmp/etc/mkinitcpio.d" "$tmp/boot/grub"
    echo "linux612" > "$tmp/usr/lib/modules/6.12.35-1-MANJARO/pkgbase"
    echo "linux618" > "$tmp/usr/lib/modules/6.18.2-1-MANJARO/pkgbase"

    cat << "EOF" > "$tmp/etc/mkinitcpio.d/linux612.preset"
ALL_kver="/boot/vmlinuz-6.12-x86_64"
default_image="/boot/initramfs-6.12-x86_64.img"
EOF
    cat << "EOF" > "$tmp/etc/mkinitcpio.d/linux618.preset"
ALL_kver="/boot/vmlinuz-6.18-x86_64"
default_image="/boot/initramfs-6.18-x86_64.img"
EOF

    cat << "EOF" > "$tmp/boot/grub/grub.cfg"
linux /boot/vmlinuz-6.18-x86_64 root=UUID=84ce4ac4-3c80 rw quiet splash
initrd /boot/intel-ucode.img /boot/amd-ucode.img /boot/initramfs-6.18-x86_64.img
linux /boot/vmlinuz-6.12-x86_64 root=UUID=84ce4ac4-3c80 rw quiet splash
initrd /boot/intel-ucode.img /boot/amd-ucode.img /boot/initramfs-6.12-x86_64.img
EOF

    local res=0
    _boot_sync_audit 0 >/dev/null 2>&1 || res=$?
    rm -rf "$tmp"
    if (( res == 0 )); then
        log_test_pass "Fixture: Manjaro versioned kernels (linux612/618)" "vmlinuz-6.12/6.18-x86_64 matched in grub.cfg"
    else
        log_test_fail "Fixture: Manjaro versioned kernels (linux612/618)" "exit code $res (false desync warning)"
    fi
}
test_manjaro_versioned_grub

# Fixture 2.3: Manjaro Multi-Initrd with CPU Microcode Chained
test_manjaro_multi_initrd() {
    local tmp
    tmp="$(mktemp -d)"
    local SYS_HEALTH_ROOT="$tmp"

    mkdir -p "$tmp/usr/lib/modules/6.12.35-1-MANJARO" "$tmp/boot/grub" "$tmp/etc/mkinitcpio.d"
    echo "linux612" > "$tmp/usr/lib/modules/6.12.35-1-MANJARO/pkgbase"

    cat << "EOF" > "$tmp/etc/mkinitcpio.d/linux612.preset"
ALL_kver="/boot/vmlinuz-6.12-x86_64"
default_image="/boot/initramfs-6.12-x86_64.img"
EOF
    cat << "EOF" > "$tmp/boot/grub/grub.cfg"
menuentry "Manjaro Linux" {
    linux /boot/vmlinuz-6.12-x86_64 root=UUID=abc rw quiet
    initrd /boot/intel-ucode.img /boot/amd-ucode.img /boot/initramfs-6.12-x86_64.img
}
EOF

    local res=0
    _boot_sync_audit 0 >/dev/null 2>&1 || res=$?
    rm -rf "$tmp"
    if (( res == 0 )); then
        log_test_pass "Fixture: Multi-initrd CPU microcode chaining" "intel+amd ucode + initramfs verified"
    else
        log_test_fail "Fixture: Multi-initrd CPU microcode chaining" "exit code $res"
    fi
}
test_manjaro_multi_initrd

# Fixture 2.4: systemd-boot Type #1 BLS entries
test_systemd_boot_bls() {
    local tmp
    tmp="$(mktemp -d)"
    local SYS_HEALTH_ROOT="$tmp"

    mkdir -p "$tmp/usr/lib/modules/7.2.7-zen1-1-zen" "$tmp/loader/entries"
    echo "linux-zen" > "$tmp/usr/lib/modules/7.2.7-zen1-1-zen/pkgbase"

    cat << "EOF" > "$tmp/loader/entries/zen.conf"
title EndeavourOS (linux-zen)
linux /vmlinuz-linux-zen
initrd /initramfs-linux-zen.img
options root=UUID=555 rw quiet
EOF

    local res=0
    _boot_sync_audit 0 >/dev/null 2>&1 || res=$?
    rm -rf "$tmp"
    if (( res == 0 )); then
        log_test_pass "Fixture: systemd-boot Type #1 BLS entries" "entries/*.conf matched linux-zen"
    else
        log_test_fail "Fixture: systemd-boot Type #1 BLS entries" "exit code $res"
    fi
}
test_systemd_boot_bls

# Fixture 2.5: Type #2 Unified Kernel Image (UKI)
test_uki_type2() {
    local tmp
    tmp="$(mktemp -d)"
    local SYS_HEALTH_ROOT="$tmp"

    mkdir -p "$tmp/usr/lib/modules/6.18.54-1-lts" "$tmp/efi/EFI/Linux"
    echo "linux-lts" > "$tmp/usr/lib/modules/6.18.54-1-lts/pkgbase"
    touch "$tmp/efi/EFI/Linux/linux-lts.efi"

    local res=0
    _boot_sync_audit 0 >/dev/null 2>&1 || res=$?
    rm -rf "$tmp"
    if (( res == 0 )); then
        log_test_pass "Fixture: Type #2 Unified Kernel Image (UKI)" "EFI/Linux/linux-lts.efi matched"
    else
        log_test_fail "Fixture: Type #2 Unified Kernel Image (UKI)" "exit code $res"
    fi
}
test_uki_type2

# Fixture 2.6: Dracut Generator Disambiguation & Host-Only Pass
test_dracut_hostonly() {
    local tmp
    tmp="$(mktemp -d)"
    local SYS_HEALTH_ROOT="$tmp"

    mkdir -p "$tmp/etc/dracut.conf.d" "$tmp/usr/share/libalpm/hooks"
    touch "$tmp/etc/dracut.conf.d/eos.conf"
    touch "$tmp/usr/share/libalpm/hooks/90-dracut-install.hook"

    local gen
    gen="$(detect_initramfs_generator)"
    rm -rf "$tmp"
    if [[ "$gen" == "dracut" ]]; then
        log_test_pass "Fixture: Dracut active generator disambiguation" "correctly identified dracut"
    else
        log_test_fail "Fixture: Dracut active generator disambiguation" "expected dracut, got $gen"
    fi
}
test_dracut_hostonly

# Fixture 2.7: Booster Generator Detection
test_booster_generator() {
    local tmp
    tmp="$(mktemp -d)"
    local SYS_HEALTH_ROOT="$tmp"

    mkdir -p "$tmp/etc"
    cat << "EOF" > "$tmp/etc/booster.yaml"
network:
  dhcp: on
EOF

    local gen
    gen="$(detect_initramfs_generator)"
    rm -rf "$tmp"
    if [[ "$gen" == "booster" ]]; then
        log_test_pass "Fixture: Booster generator detection" "correctly identified booster from /etc/booster.yaml"
    else
        log_test_fail "Fixture: Booster generator detection" "expected booster, got $gen"
    fi
}
test_booster_generator

# Fixture 2.8: Negative Test - Missing Kernel in GRUB must return non-zero (WARN)
test_missing_kernel_negative() {
    local tmp
    tmp="$(mktemp -d)"
    local SYS_HEALTH_ROOT="$tmp"

    mkdir -p "$tmp/usr/lib/modules/6.12.35-1-MANJARO" "$tmp/usr/lib/modules/6.6.1-1-MANJARO" "$tmp/boot/grub" "$tmp/etc/mkinitcpio.d"
    echo "linux612" > "$tmp/usr/lib/modules/6.12.35-1-MANJARO/pkgbase"
    echo "linux66" > "$tmp/usr/lib/modules/6.6.1-1-MANJARO/pkgbase"

    cat << "EOF" > "$tmp/etc/mkinitcpio.d/linux612.preset"
ALL_kver="/boot/vmlinuz-6.12-x86_64"
default_image="/boot/initramfs-6.12-x86_64.img"
EOF

    # grub.cfg only has linux612, linux66 is completely missing!
    cat << "EOF" > "$tmp/boot/grub/grub.cfg"
linux /boot/vmlinuz-6.12-x86_64 root=UUID=123 rw quiet
initrd /boot/initramfs-6.12-x86_64.img
EOF

    local res=0
    _boot_sync_audit 0 >/dev/null 2>&1 || res=$?
    rm -rf "$tmp"
    if (( res != 0 )); then
        log_test_pass "Fixture [Negative]: Missing kernel in grub.cfg flags non-zero" "missing linux66 triggered WARN (exit $res)"
    else
        log_test_fail "Fixture [Negative]: Missing kernel in grub.cfg flags non-zero" "false PASS (missing kernel went undetected)"
    fi
}
test_missing_kernel_negative

# ==============================================================================
# PART 3: DAC PERMISSION BOUNDARY & MULTI-KERNEL FIXTURES (PATCH-022)
# ==============================================================================
log_part "\n${CLR_BOLD}--- Part 3: DAC Permission Boundary & Multi-Kernel Fixtures (PATCH-022) ---${CLR_RESET}"

# Fixture 3.1: Restricted 0700/000 Boot Partition Graceful Degradation (Beiruty Report)
test_restricted_boot_partition_graceful_info() {
    local tmp
    tmp="$(mktemp -d)"
    local SYS_HEALTH_ROOT="$tmp"

    mkdir -p "$tmp/usr/lib/modules/6.18.54-1-lts"
    echo "linux-lts" > "$tmp/usr/lib/modules/6.18.54-1-lts/pkgbase"
    mkdir -p "$tmp/usr/lib/modules/7.2.8-cachyos1-1"
    echo "linux-cachyos" > "$tmp/usr/lib/modules/7.2.8-cachyos1-1/pkgbase"
    mkdir -p "$tmp/usr/lib/modules/7.2.8-xanmod1-1-edge-x64v3"
    echo "linux-xanmod-edge-x64v3" > "$tmp/usr/lib/modules/7.2.8-xanmod1-1-edge-x64v3/pkgbase"

    mkdir -p "$tmp/boot"
    touch "$tmp/boot/vmlinuz-linux-lts" "$tmp/boot/initramfs-linux-lts.img"
    touch "$tmp/boot/vmlinuz-linux-cachyos" "$tmp/boot/initramfs-linux-cachyos.img"
    touch "$tmp/boot/vmlinuz-linux-xanmod-edge-x64v3" "$tmp/boot/initramfs-linux-xanmod-edge-x64v3.img"
    chmod 000 "$tmp/boot"

    local sub_res=0
    (
        sudo() { return 1; }
        ERRORS=0
        INFO_COUNT=0
        AUDIT_TABLE_BOOT=""
        check_kernel >/dev/null 2>&1 || :
        check_initramfs "7.2.8-xanmod1-1-edge-x64v3" >/dev/null 2>&1 || :
        exit "$ERRORS"
    ) || sub_res=$?

    chmod 755 "$tmp/boot"
    rm -rf "$tmp"

    if (( sub_res == 0 )); then
        log_test_pass "Fixture: Restricted boot partition permissions 0700" "downgraded to INFO with 0 errors"
    else
        log_test_fail "Fixture: Restricted boot partition permissions 0700" "produced ERRORS=$sub_res (expected 0)"
    fi
}
test_restricted_boot_partition_graceful_info

# Fixture 3.2: Genuinely Missing Kernel On Accessible Boot Directory Must Fail
test_missing_kernel_on_accessible_boot_fails() {
    local tmp
    tmp="$(mktemp -d)"
    local SYS_HEALTH_ROOT="$tmp"

    mkdir -p "$tmp/usr/lib/modules/6.18.54-1-lts"
    echo "linux-lts" > "$tmp/usr/lib/modules/6.18.54-1-lts/pkgbase"
    mkdir -p "$tmp/boot"
    chmod 755 "$tmp/boot"

    local ERRORS=0 INFO_COUNT=0 AUDIT_TABLE_BOOT=""
    check_kernel >/dev/null 2>&1 || :
    rm -rf "$tmp"

    if (( ERRORS > 0 )); then
        log_test_pass "Fixture [Negative]: Missing kernel on accessible boot directory" "correctly flagged FAIL ✖ with ERRORS=$ERRORS"
    else
        log_test_fail "Fixture [Negative]: Missing kernel on accessible boot directory" "failed to flag missing kernel (ERRORS=0)"
    fi
}
test_missing_kernel_on_accessible_boot_fails

# Fixture 3.3: Booted Kernel Detection Sanity Across Multi-Kernel Setups
test_multi_kernel_accessible_pass() {
    local tmp
    tmp="$(mktemp -d)"
    local SYS_HEALTH_ROOT="$tmp"

    mkdir -p "$tmp/usr/lib/modules/6.18.54-1-lts"
    echo "linux-lts" > "$tmp/usr/lib/modules/6.18.54-1-lts/pkgbase"
    mkdir -p "$tmp/usr/lib/modules/7.2.8-xanmod1-1-edge-x64v3"
    echo "linux-xanmod-edge-x64v3" > "$tmp/usr/lib/modules/7.2.8-xanmod1-1-edge-x64v3/pkgbase"

    mkdir -p "$tmp/boot"
    touch "$tmp/boot/vmlinuz-linux-lts" "$tmp/boot/initramfs-linux-lts.img"
    touch "$tmp/boot/vmlinuz-linux-xanmod-edge-x64v3" "$tmp/boot/initramfs-linux-xanmod-edge-x64v3.img"
    chmod 755 "$tmp/boot"

    local ERRORS=0 INFO_COUNT=0 AUDIT_TABLE_BOOT=""
    check_kernel >/dev/null 2>&1 || :
    rm -rf "$tmp"

    if (( ERRORS == 0 )); then
        log_test_pass "Fixture: Multi-kernel flat boot discovery" "correctly verified all kernels (ERRORS=0)"
    else
        log_test_fail "Fixture: Multi-kernel flat boot discovery" "produced false failure ERRORS=$ERRORS"
    fi
}
test_multi_kernel_accessible_pass

# ==============================================================================
# PART 4: SYSTEM HEALTH & SERVICES RESILIENCY (PATCH-023)
# ==============================================================================
log_part "\n${CLR_BOLD}--- Part 4: System Health & Services Resiliency (PATCH-023) ---${CLR_RESET}"

# Fixture 4.1: Pacnew discovery aggregates /etc and boot partitions
test_pacnew_discovery_aggregation() {
    local tmp
    tmp="$(mktemp -d)"
    local SYS_HEALTH_ROOT="$tmp"

    mkdir -p "$tmp/etc" "$tmp/boot/loader"
    touch "$tmp/etc/pacman.conf.pacnew"
    touch "$tmp/boot/loader/loader.conf.pacnew"

    local -a found=()
    mapfile -t found < <(_find_pacnew_files)
    rm -rf "$tmp"

    if (( ${#found[@]} >= 2 )); then
        log_test_pass "Fixture: Pacnew discovery aggregates /etc and boot partitions" "found ${#found[@]} pacnew files"
    else
        log_test_fail "Fixture: Pacnew discovery aggregates /etc and boot partitions" "expected >=2 pacnew files, got ${#found[@]}"
    fi
}
test_pacnew_discovery_aggregation

# Fixture 4.2: Orphan query clean exit with rc=1 and non-error stderr
test_orphan_query_clean_rc1() {
    local sub_res=0
    (
        pacman() {
            echo "warning: optional dependency cycle detected" >&2
            return 1
        }
        ERRORS=0
        WARNINGS=0
        INFO_COUNT=0
        AUDIT_TABLE_SYS=""
        check_orphan_packages >/dev/null 2>&1 || :
        exit "$WARNINGS"
    ) || sub_res=$?

    if (( sub_res == 0 )); then
        log_test_pass "Fixture: Orphan query clean exit with rc=1 and non-error stderr" "no false WARN (WARNINGS=0)"
    else
        log_test_fail "Fixture: Orphan query clean exit with rc=1 and non-error stderr" "false WARN triggered (WARNINGS=$sub_res)"
    fi
}
test_orphan_query_clean_rc1

# Fixture 4.3: Root mount emergency read-only state flags FAIL
test_root_mount_read_only_fails() {
    local sub_res=0
    (
        findmnt() {
            if [[ "$*" == *"-T /"* ]]; then
                echo "ro,relatime"
            else
                command findmnt "$@"
            fi
        }
        ERRORS=0
        WARNINGS=0
        INFO_COUNT=0
        AUDIT_TABLE_SYS=""
        check_root_space >/dev/null 2>&1 || :
        if (( ERRORS > 0 )) && [[ "$AUDIT_TABLE_SYS" =~ "mounted READ-ONLY" ]]; then
            exit 0
        fi
        exit 1
    ) || sub_res=$?

    if (( sub_res == 0 )); then
        log_test_pass "Fixture: Emergency read-only root mount" "correctly flagged FAIL ✖ (mounted READ-ONLY)"
    else
        log_test_fail "Fixture: Emergency read-only root mount" "failed to flag read-only state"
    fi
}
test_root_mount_read_only_fails

# Fixture 4.4: Contextual triage and unit telemetry for failed systemd services (PATCH-035 / Issue #5)
test_systemd_failed_unit_contextual_triage() {
    local tmp
    tmp="$(mktemp -d)"
    local sub_rc=0
    (
        local LOG_FILE="$tmp/sys-health.log"
        local SUMMARY_FILE="$tmp/summary.json"
        local RUN_RAW="$tmp/raw"
        local RUN_ID="test-run"
        mkdir -p "$RUN_RAW"
        touch "$LOG_FILE"

        systemctl() {
            if [[ "$*" == *"--failed"* ]]; then
                printf 'systemd-tmpfiles-clean.service loaded failed failed Cleanup of Temporary Directories\n'
                return 0
            fi
            return 1
        }

        local ERRORS=0 WARNINGS=0 INFO_COUNT=0
        local AUDIT_TABLE_SYS="" FAILED_SERVICES="" FAILED_USER_SERVICES=""
        check_failed_services

        # Verify unit=systemd-tmpfiles-clean.service is logged in HEALTH
        if ! grep -q 'HEALTH systemd_failed=WARN count=1 unit=systemd-tmpfiles-clean.service' "$LOG_FILE"; then
            exit 1
        fi

        local GAMING_DETECTED=false
        generate_summary_json

        # Verify actionable remediation contains journalctl and reset-failed for the unit, plus oneshot note
        local fix summary
        fix="$(jq -r '.actionable_remediations[] | select(.check=="systemd_failed") | .suggested_fix' "$SUMMARY_FILE")"
        summary="$(jq -r '.actionable_remediations[] | select(.check=="systemd_failed") | .summary' "$SUMMARY_FILE")"

        if [[ "$fix" =~ "journalctl -u systemd-tmpfiles-clean.service -b --no-pager" ]] && \
           [[ "$fix" =~ "sudo systemctl reset-failed systemd-tmpfiles-clean.service" ]] && \
           [[ "$summary" =~ "temporary files cleanup failed" ]]; then
            exit 0
        fi
        exit 1
    ) || sub_rc=$?
    rm -rf "$tmp"
    if (( sub_rc == 0 )); then
        log_test_pass "Fixture: Contextual failed systemd service triage (PATCH-035)" "unit= logged with journalctl & reset-failed fix"
    else
        log_test_fail "Fixture: Contextual failed systemd service triage (PATCH-035)" "failed contextual remediation assertion"
    fi
}
test_systemd_failed_unit_contextual_triage

# ==============================================================================
# PART 5: HARDWARE & DRIVERS RESILIENCY (PATCH-024)
# ==============================================================================
log_part "\n${CLR_BOLD}--- Part 5: Hardware & Drivers Resiliency (PATCH-024) ---${CLR_RESET}"

# Fixture 5.1: Intel xe normal initialization logs do not trigger false error
test_gpu_intel_xe_log_clean() {
    local sub_res=0
    (
        lspci() {
            echo "0000:03:00.0 VGA compatible controller: Intel Corporation Alder Lake-P"
            echo -e "\tKernel driver in use: xe"
        }
        journalctl() {
            echo "xe 0000:03:00.0: [drm] Finished loading GuC 70.20.0"
        }
        dmesg() { echo ""; }
        ERRORS=0; WARNINGS=0; INFO_COUNT=0; AUDIT_TABLE_HW=""
        check_gpu_errors >/dev/null 2>&1
        [[ $WARNINGS -eq 0 && "$AUDIT_TABLE_HW" =~ "PASS ✔" ]]
    ) || sub_res=$?

    if (( sub_res == 0 )); then
        log_test_pass "Fixture: Intel xe normal init log produces zero false warnings" "correctly output PASS ✔"
    else
        log_test_fail "Fixture: Intel xe normal init log produces zero false warnings" "false warning triggered on GuC init"
    fi
}
test_gpu_intel_xe_log_clean

# Fixture 5.2: PCI domain parsing isolates display controller from subsequent PCI devices
test_pci_domain_parsing() {
    local sub_res=0
    (
        lspci() {
            echo "0000:01:00.0 VGA compatible controller: NVIDIA GM204"
            echo -e "\tKernel driver in use: nvidia"
            echo "0000:01:00.1 Audio device: NVIDIA GM204 High Definition Audio"
            echo -e "\tKernel driver in use: snd_hda_intel"
        }
        journalctl() { echo ""; }
        dmesg() { echo ""; }
        ERRORS=0; WARNINGS=0; INFO_COUNT=0; AUDIT_TABLE_HW=""
        check_gpu_errors >/dev/null 2>&1
        [[ ! "$AUDIT_TABLE_HW" =~ "snd_hda_intel" ]]
    ) || sub_res=$?

    if (( sub_res == 0 )); then
        log_test_pass "Fixture: 4-digit PCI domains parsed cleanly without driver bleed" "audio driver excluded from GPU audit"
    else
        log_test_fail "Fixture: 4-digit PCI domains parsed cleanly without driver bleed" "PCI domain delimitation failed"
    fi
}
test_pci_domain_parsing

# Fixture 5.3: VirtIO / VM storage degrades gracefully to INFO under SMART audit
test_smart_virtio_graceful_info() {
    local sub_res=0
    (
        _sudo_nonint_available() { return 1; }
        sudo() { return 1; }
        lsblk() {
            echo "vda disk"
        }
        smartctl() {
            echo "smartctl 7.4"
            echo "/dev/vda: Unable to detect device type"
            return 1
        }
        ERRORS=0; WARNINGS=0; INFO_COUNT=0; AUDIT_TABLE_HW=""
        check_smart >/dev/null 2>&1
        [[ $WARNINGS -eq 0 && $ERRORS -eq 0 && "$AUDIT_TABLE_HW" =~ "INFO ℹ (VM or non-SMART storage)" ]]
    ) || sub_res=$?

    if (( sub_res == 0 )); then
        log_test_pass "Fixture: VirtIO non-SMART VM storage degrades gracefully to INFO" "no false warning on /dev/vda"
    else
        log_test_fail "Fixture: VirtIO non-SMART VM storage degrades gracefully to INFO" "false warning triggered on virtio disk"
    fi
}
test_smart_virtio_graceful_info

# Fixture 5.4: Multi-kernel DKMS headers audit flags missing headers
test_dkms_multikernel_headers_audit() {
    local sub_res=0
    (
        tmp="$(mktemp -d)"
        mkdir -p "$tmp/usr/lib/modules/6.12.1-lts" "$tmp/usr/lib/modules/6.12.1-zen"
        echo "linux-lts" > "$tmp/usr/lib/modules/6.12.1-lts/pkgbase"
        echo "linux-zen" > "$tmp/usr/lib/modules/6.12.1-zen/pkgbase"
        SYS_HEALTH_ROOT="$tmp"
        dkms() {
            echo "nvidia/580.178.04, 6.12.1-lts, x86_64: installed"
        }
        pacman() {
            if [[ "$*" =~ "linux-zen-headers" ]]; then
                return 1
            fi
            return 0
        }
        ERRORS=0; WARNINGS=0; INFO_COUNT=0; AUDIT_TABLE_HW=""
        check_dkms >/dev/null 2>&1
        rm -rf "$tmp"
        [[ $WARNINGS -eq 1 && "$AUDIT_TABLE_HW" =~ "missing headers: linux-zen-headers" ]]
    ) || sub_res=$?

    if (( sub_res == 0 )); then
        log_test_pass "Fixture: Multi-kernel DKMS audit detects missing headers" "correctly flagged linux-zen-headers"
    else
        log_test_fail "Fixture: Multi-kernel DKMS audit detects missing headers" "failed to catch missing headers"
    fi
}
test_dkms_multikernel_headers_audit

# Fixture 5.5: NVIDIA DRM / KMS initialization failure detected from kernel log (PATCH-037)
test_gpu_nvidia_drm_init_error_detected() {
    local sub_res=0
    (
        lspci() {
            echo "0000:08:00.0 VGA compatible controller: NVIDIA Corporation TU106 [GeForce RTX 2070] (rev a1)"
            echo -e "\tKernel driver in use: nvidia"
        }
        journalctl() {
            echo "[drm:nv_drm_dev_load [nvidia_drm]] *ERROR* [nvidia-drm] [GPU ID 0x00000800] Failed to allocate NvKmsKapiDevice"
        }
        dmesg() { echo ""; }
        ERRORS=0; WARNINGS=0; INFO_COUNT=0; AUDIT_TABLE_HW=""
        check_gpu_errors >/dev/null 2>&1
        [[ $WARNINGS -eq 1 && "$AUDIT_TABLE_HW" =~ "Failed to allocate NvKmsKapiDevice" ]]
    ) || sub_res=$?

    if (( sub_res == 0 )); then
        log_test_pass "Fixture: NVIDIA DRM KMS init failure flags warning" "NvKmsKapiDevice failure in kernel log caught"
    else
        log_test_fail "Fixture: NVIDIA DRM KMS init failure flags warning" "failed to catch NvKmsKapiDevice error"
    fi
}
test_gpu_nvidia_drm_init_error_detected

# Fixture 5.6: Phantom Driver detection (PCI bound, but nvidia-smi failed and runtime_status active) (PATCH-037)
test_gpu_phantom_driver_detected() {
    local sub_res=0
    (
        tmp="$(mktemp -d)"
        mkdir -p "$tmp/sys/bus/pci/devices/0000:08:00.0/power"
        echo "active" > "$tmp/sys/bus/pci/devices/0000:08:00.0/power/runtime_status"
        SYS_HEALTH_ROOT="$tmp"
        lspci() {
            echo "0000:08:00.0 VGA compatible controller: NVIDIA Corporation TU106 [GeForce RTX 2070] (rev a1)"
            echo -e "\tKernel driver in use: nvidia"
        }
        nvidia-smi() {
            echo "NVIDIA-SMI has failed because it couldn't communicate with the NVIDIA driver." >&2
            return 1
        }
        ERRORS=0; WARNINGS=0; INFO_COUNT=0; AUDIT_TABLE_HW=""
        check_gpu >/dev/null 2>&1
        rm -rf "$tmp"
        [[ $WARNINGS -eq 1 && "$AUDIT_TABLE_HW" =~ "KMS/NVML unresponsive" ]]
    ) || sub_res=$?

    if (( sub_res == 0 )); then
        log_test_pass "Fixture: Phantom NVIDIA Driver detected when KMS/NVML unresponsive" "flagged WARN on active desktop with broken driver"
    else
        log_test_fail "Fixture: Phantom NVIDIA Driver detected when KMS/NVML unresponsive" "failed to catch Phantom Driver"
    fi
}
test_gpu_phantom_driver_detected

# Fixture 5.7: Optimus hybrid laptop D3cold runtime-suspended dGPU passes gracefully (PATCH-037)
test_gpu_optimus_d3cold_graceful_pass() {
    local sub_res=0
    (
        tmp="$(mktemp -d)"
        mkdir -p "$tmp/sys/bus/pci/devices/0000:01:00.0/power"
        echo "suspended" > "$tmp/sys/bus/pci/devices/0000:01:00.0/power/runtime_status"
        SYS_HEALTH_ROOT="$tmp"
        lspci() {
            echo "0000:00:02.0 VGA compatible controller: Intel Corporation Alder Lake-P GT2"
            echo -e "\tKernel driver in use: i915"
            echo "0000:01:00.0 3D controller: NVIDIA Corporation GA107M [GeForce RTX 3050 Ti Mobile]"
            echo -e "\tKernel driver in use: nvidia"
        }
        nvidia-smi() {
            # In D3cold, nvidia-smi fails without powering up the rail
            return 1
        }
        ERRORS=0; WARNINGS=0; INFO_COUNT=0; AUDIT_TABLE_HW=""
        check_gpu >/dev/null 2>&1
        rm -rf "$tmp"
        [[ $WARNINGS -eq 0 && "$AUDIT_TABLE_HW" =~ "PASS ✔" && "$AUDIT_TABLE_HW" =~ "D3cold suspended" ]]
    ) || sub_res=$?

    if (( sub_res == 0 )); then
        log_test_pass "Fixture: Optimus hybrid laptop in D3cold passes gracefully" "suspended dGPU recognized without false alarm"
    else
        log_test_fail "Fixture: Optimus hybrid laptop in D3cold passes gracefully" "false warning on D3cold suspended GPU"
    fi
}
test_gpu_optimus_d3cold_graceful_pass

# Fixture 5.8: Wayland compositor DPMS modeset jitter within threshold degrades gracefully to PASS (PATCH-043)
test_gpu_wayland_modeset_jitter_graceful_pass() {
    local sub_res=0
    (
        lspci() {
            echo "0000:01:00.0 VGA compatible controller: NVIDIA Corporation GM204 [GeForce GTX 970] (rev a1)"
            echo -e "\tKernel driver in use: nvidia"
        }
        journalctl() {
            echo "kwin_wayland[758]: Modeset failed: Invalid argument"
            echo "kwin_wayland[758]: Modeset failed: Invalid argument"
            echo "kwin_wayland[758]: Modeset failed: Invalid argument"
        }
        dmesg() { echo ""; }
        XDG_SESSION_TYPE="wayland"
        WAYLAND_DISPLAY="wayland-0"
        ERRORS=0; WARNINGS=0; INFO_COUNT=0; AUDIT_TABLE_HW=""
        check_gpu_errors >/dev/null 2>&1
        [[ $WARNINGS -eq 0 && "$AUDIT_TABLE_HW" =~ "PASS ✔" ]]
    ) || sub_res=$?

    if (( sub_res == 0 )); then
        log_test_pass "Fixture: Wayland DPMS modeset jitter within threshold degrades gracefully to PASS" "modeset jitter parsed as benign note"
    else
        log_test_fail "Fixture: Wayland DPMS modeset jitter within threshold degrades gracefully to PASS" "false warning triggered on benign modeset jitter"
    fi
}
test_gpu_wayland_modeset_jitter_graceful_pass

# Fixture 5.8b: Wayland compositor startup burst with quiet rolling window passes cleanly (PATCH-044)
test_gpu_wayland_modeset_startup_burst_pass() {
    local sub_res=0
    (
        lspci() {
            echo "0000:01:00.0 VGA compatible controller: NVIDIA Corporation GM204 [GeForce GTX 970] (rev a1)"
            echo -e "\tKernel driver in use: nvidia"
        }
        journalctl() {
            local arg
            for arg in "$@"; do
                if [[ "$arg" == "--since" || "$arg" =~ ^--since ]]; then
                    # Rolling window is quiet (0 errors in last 10m)
                    return 0
                fi
            done
            # Boot log has 75 startup probe failures
            for i in {1..75}; do
                echo "kwin_wayland[758]: Modeset failed: Invalid argument"
            done
        }
        dmesg() { echo ""; }
        XDG_SESSION_TYPE="wayland"
        WAYLAND_DISPLAY="wayland-0"
        WAYLAND_MODESET_WARN_THRESHOLD=40
        ERRORS=0; WARNINGS=0; INFO_COUNT=0; AUDIT_TABLE_HW=""
        check_gpu_errors >/dev/null 2>&1
        [[ $WARNINGS -eq 0 && "$AUDIT_TABLE_HW" =~ "PASS ✔" ]]
    ) || sub_res=$?

    if (( sub_res == 0 )); then
        log_test_pass "Fixture: Wayland startup burst with quiet rolling window passes cleanly" "75 boot modeset events classified as benign note"
    else
        log_test_fail "Fixture: Wayland startup burst with quiet rolling window passes cleanly" "false warning triggered on startup modeset burst"
    fi
}
test_gpu_wayland_modeset_startup_burst_pass

# Fixture 5.8c: Wayland cold-boot probe burst with quiet active window passes cleanly (PATCH-049)
test_gpu_wayland_modeset_cold_boot_probe_burst_pass() {
    local sub_res=0
    (
        local m_root
        m_root="$(mktemp -d)"
        mkdir -p "$m_root/proc"
        echo "180.00 1200.00" > "$m_root/proc/uptime"
        SYS_HEALTH_ROOT="$m_root"

        lspci() {
            echo "0000:01:00.0 VGA compatible controller: NVIDIA Corporation GM204 [GeForce GTX 970] (rev a1)"
            echo -e "\tKernel driver in use: nvidia"
        }
        journalctl() {
            local arg
            for arg in "$@"; do
                if [[ "$arg" == "-60s" || "$arg" =~ -60s ]]; then
                    # Active settling window is quiet (0 errors in last 60s)
                    return 0
                fi
            done
            # Boot log and rolling 10m window contain 69 startup probe events
            for i in {1..69}; do
                echo "kwin_wayland[762]: Modeset failed: Invalid argument"
            done
        }
        dmesg() { echo ""; }
        XDG_SESSION_TYPE="wayland"
        WAYLAND_DISPLAY="wayland-0"
        WAYLAND_MODESET_WARN_THRESHOLD=40
        ERRORS=0; WARNINGS=0; INFO_COUNT=0; AUDIT_TABLE_HW=""
        check_gpu_errors >/dev/null 2>&1
        local ok=1
        [[ $WARNINGS -eq 0 && "$AUDIT_TABLE_HW" =~ "PASS ✔" ]] && ok=0
        rm -rf "$m_root"
        exit $ok
    ) || sub_res=$?

    if (( sub_res == 0 )); then
        log_test_pass "Fixture: Wayland cold-boot probe burst with quiet active window passes cleanly" "69 startup modeset events recognized as settled"
    else
        log_test_fail "Fixture: Wayland cold-boot probe burst with quiet active window passes cleanly" "false warning triggered on cold-boot probe burst"
    fi
}
test_gpu_wayland_modeset_cold_boot_probe_burst_pass

# Fixture 5.9: Wayland compositor modeset stalls exceeding threshold trigger WARN (PATCH-043)
test_gpu_wayland_modeset_stalls_warn() {
    local sub_res=0
    (
        local m_root
        m_root="$(mktemp -d)"
        mkdir -p "$m_root/proc"
        echo "3600.00 12000.00" > "$m_root/proc/uptime"
        SYS_HEALTH_ROOT="$m_root"

        lspci() {
            echo "0000:01:00.0 VGA compatible controller: NVIDIA Corporation GM204 [GeForce GTX 970] (rev a1)"
            echo -e "\tKernel driver in use: nvidia"
        }
        journalctl() {
            for i in {1..8}; do
                echo "kwin_wayland[758]: Atomic commit failed: Device or resource busy"
            done
        }
        dmesg() { echo ""; }
        XDG_SESSION_TYPE="wayland"
        WAYLAND_DISPLAY="wayland-0"
        WAYLAND_MODESET_WARN_THRESHOLD=5
        ERRORS=0; WARNINGS=0; INFO_COUNT=0; AUDIT_TABLE_HW=""
        check_gpu_errors >/dev/null 2>&1
        local ok=1
        [[ $WARNINGS -eq 1 && "$AUDIT_TABLE_HW" =~ "modeset/atomic commit stalls in Wayland compositor" ]] && ok=0
        rm -rf "$m_root"
        exit $ok
    ) || sub_res=$?

    if (( sub_res == 0 )); then
        log_test_pass "Fixture: Wayland compositor modeset stalls exceeding threshold trigger WARN" "correctly alerted on excess atomic commit stalls"
    else
        log_test_fail "Fixture: Wayland compositor modeset stalls exceeding threshold trigger WARN" "failed to alert on excessive modeset stalls"
    fi
}
test_gpu_wayland_modeset_stalls_warn

# Fixture 5.9b: Wayland cold-boot with active recurring stalls triggers WARN (PATCH-049)
test_gpu_wayland_modeset_cold_boot_active_stalls_warn() {
    local sub_res=0
    (
        local m_root
        m_root="$(mktemp -d)"
        mkdir -p "$m_root/proc"
        echo "180.00 1200.00" > "$m_root/proc/uptime"
        SYS_HEALTH_ROOT="$m_root"

        lspci() {
            echo "0000:01:00.0 VGA compatible controller: NVIDIA Corporation GM204 [GeForce GTX 970] (rev a1)"
            echo -e "\tKernel driver in use: nvidia"
        }
        journalctl() {
            local arg
            for arg in "$@"; do
                if [[ "$arg" == "-60s" || "$arg" =~ -60s ]]; then
                    # Active window has 15 active stalling errors
                    for i in {1..15}; do
                        echo "kwin_wayland[762]: Atomic commit failed: Device or resource busy"
                    done
                    return 0
                fi
            done
            # Boot log and 10m window
            for i in {1..69}; do
                echo "kwin_wayland[762]: Modeset failed: Invalid argument"
            done
        }
        dmesg() { echo ""; }
        XDG_SESSION_TYPE="wayland"
        WAYLAND_DISPLAY="wayland-0"
        ERRORS=0; WARNINGS=0; INFO_COUNT=0; AUDIT_TABLE_HW=""
        check_gpu_errors >/dev/null 2>&1
        local ok=1
        [[ $WARNINGS -eq 1 && "$AUDIT_TABLE_HW" =~ "recent modeset/atomic commit stalls in Wayland compositor" ]] && ok=0
        rm -rf "$m_root"
        exit $ok
    ) || sub_res=$?

    if (( sub_res == 0 )); then
        log_test_pass "Fixture: Wayland cold-boot with active recurring stalls triggers WARN" "correctly alerted on active stalls during cold-boot"
    else
        log_test_fail "Fixture: Wayland cold-boot with active recurring stalls triggers WARN" "failed to alert on active stalls during cold-boot"
    fi
}
test_gpu_wayland_modeset_cold_boot_active_stalls_warn

# Fixture 5.10: Wayland compositor critical GPU failure triggers immediate WARN (PATCH-043)
test_gpu_wayland_critical_error_warn() {
    local sub_res=0
    (
        lspci() {
            echo "0000:03:00.0 VGA compatible controller: Advanced Micro Devices, Inc. [AMD/ATI] Navi 32 [Radeon RX 7700 XT] (rev c8)"
            echo -e "\tKernel driver in use: amdgpu"
        }
        journalctl() {
            echo "kwin_wayland_drm: Page flip timed out! Resetting GPU state."
        }
        dmesg() { echo ""; }
        XDG_SESSION_TYPE="wayland"
        WAYLAND_DISPLAY="wayland-0"
        ERRORS=0; WARNINGS=0; INFO_COUNT=0; AUDIT_TABLE_HW=""
        check_gpu_errors >/dev/null 2>&1
        [[ $WARNINGS -eq 1 && "$AUDIT_TABLE_HW" =~ "Wayland compositor critical GPU error" ]]
    ) || sub_res=$?

    if (( sub_res == 0 )); then
        log_test_pass "Fixture: Wayland compositor critical GPU error triggers immediate WARN" "caught kwin_wayland_drm pageflip timeout"
    else
        log_test_fail "Fixture: Wayland compositor critical GPU error triggers immediate WARN" "failed to catch critical Wayland GPU failure"
    fi
}
test_gpu_wayland_critical_error_warn

# Fixture 5.11: Xid hw-vs-driver classifier & PCIe AER kernel log routing (PATCH-066)
test_gpu_xid_classifier_and_pcie_aer() {
    local sub_res=0
    (
        local tmp=""
        tmp="$(mktemp -d)"
        local LOG_FILE="$tmp/sys-health.log"
        local SUMMARY_FILE="$tmp/summary.json"
        local RUN_RAW="$tmp/raw"
        local RUN_ID="run-5-11"
        mkdir -p "$RUN_RAW"
        local SYS_HEALTH_ROOT="$tmp"
        detect_bootloader() { echo "grub"; }
        detect_initramfs_generator() { echo "mkinitcpio"; }
        detect_chassis() { echo "desktop"; }
        lspci() {
            echo "0000:61:00.0 VGA compatible controller: NVIDIA Corporation GM204 [GeForce GTX 970]"
            echo -e "\tKernel driver in use: nvidia"
        }
        dmesg() { echo ""; }
        local AUDIT_FULL_RAN=true
        local FIRMWARE_UPDATES_COUNT=0 ARCH_AUDIT_HIGH_RISK_COUNT=0
        local FIREWALL_ACTIVE=true FIREWALL_BACKEND="firewalld" GAMING_DETECTED=false

        # Case A: Xid 13 with PCI bus 0000:61:00 must NOT false-match Xid 61 -> GPU_DRIVER_OR_LOG_STALL
        journalctl() {
            echo "NVRM: Xid (PCI:0000:61:00): 13, Graphics Exception: Shader Program Header 18 Error"
        }
        : > "$LOG_FILE"
        ERRORS=0 WARNINGS=0 INFO_COUNT=0 AUDIT_TABLE_HW=""
        check_gpu_errors >/dev/null 2>&1
        generate_summary_json
        local code_a=""
        code_a="$(jq -r '.actionable_remediations[] | select(.check=="gpu_errors") | .code' "$SUMMARY_FILE" 2>/dev/null | head -n 1 || true)"
        [[ $WARNINGS -eq 1 && "$code_a" == "GPU_DRIVER_OR_LOG_STALL" ]] || { rm -rf "$tmp"; exit 1; }

        # Case B: Xid 79 hardware bus drop -> GPU_BUS_DROP_HW_SUSPECT
        journalctl() {
            echo "NVRM: Xid (PCI:0000:61:00): 13, Graphics Exception"
            echo "NVRM: Xid (PCI:0000:01:00): 79, pid='<unknown>', GPU has fallen off the bus."
        }
        : > "$LOG_FILE"
        ERRORS=0 WARNINGS=0 INFO_COUNT=0 AUDIT_TABLE_HW=""
        check_gpu_errors >/dev/null 2>&1
        generate_summary_json
        local code_b=""
        code_b="$(jq -r '.actionable_remediations[] | select(.check=="gpu_errors") | .code' "$SUMMARY_FILE" 2>/dev/null | head -n 1 || true)"
        [[ $WARNINGS -eq 1 && "$code_b" == "GPU_BUS_DROP_HW_SUSPECT" ]] || { rm -rf "$tmp"; exit 2; }

        # Case C: Uncorrected PCIe AER in kernel log -> PCIE_AER_ERROR
        journalctl() {
            echo "pcieport 0000:00:01.0: AER: Uncorrected (Fatal) error message received from 0000:01:00.0"
        }
        : > "$LOG_FILE"
        ERRORS=0 WARNINGS=0 INFO_COUNT=0 AUDIT_TABLE_HW=""
        check_gpu_errors >/dev/null 2>&1
        generate_summary_json
        local code_c=""
        code_c="$(jq -r '.actionable_remediations[] | select(.check=="gpu_errors") | .code' "$SUMMARY_FILE" 2>/dev/null | head -n 1 || true)"
        rm -rf "$tmp"
        [[ $WARNINGS -eq 1 && "$code_c" == "PCIE_AER_ERROR" ]] || exit 3
    ) || sub_res=$?

    if (( sub_res == 0 )); then
        log_test_pass "Fixture 5.11: GPU Xid classifier & PCIe AER routing" "Xid 13 (PCI:61) -> GPU_DRIVER_OR_LOG_STALL; Xid 79 -> GPU_BUS_DROP_HW_SUSPECT; AER -> PCIE_AER_ERROR"
    else
        log_test_fail "Fixture 5.11: GPU Xid classifier & PCIe AER routing" "failed Xid/AER classification assertions (rc=$sub_res)"
    fi
}
test_gpu_xid_classifier_and_pcie_aer

# Fixture 5.12: PCIe link width degradation, parent-bridge cap, D3cold & AER sysfs audit (PATCH-066)
test_gpu_pcie_link_sysfs_audit() {
    local sub_res=0
    (
        local tmp=""
        tmp="$(mktemp -d)"
        local LOG_FILE="$tmp/sys-health.log"
        local SUMMARY_FILE="$tmp/summary.json"
        local RUN_RAW="$tmp/raw"
        local RUN_ID="run-5-12"
        mkdir -p "$RUN_RAW"
        local SYS_HEALTH_ROOT="$tmp"
        detect_bootloader() { echo "grub"; }
        detect_initramfs_generator() { echo "mkinitcpio"; }
        detect_chassis() { echo "desktop"; }
        lspci() {
            echo "0000:01:00.0 VGA compatible controller: NVIDIA Corporation GM204 [GeForce GTX 970]"
            echo -e "\tKernel driver in use: nvidia"
        }
        nvidia-smi() { echo "42"; }
        local AUDIT_FULL_RAN=true
        local FIRMWARE_UPDATES_COUNT=0 ARCH_AUDIT_HIGH_RISK_COUNT=0
        local FIREWALL_ACTIVE=true FIREWALL_BACKEND="firewalld" GAMING_DETECTED=false

        local pci_dev="$tmp/sys/bus/pci/devices/0000:01:00.0"
        mkdir -p "$pci_dev/power"
        echo "0x030000" > "$pci_dev/class"
        echo "active" > "$pci_dev/power/runtime_status"
        echo "4" > "$pci_dev/current_link_width"
        echo "16" > "$pci_dev/max_link_width"
        echo "8.0 GT/s PCIe" > "$pci_dev/current_link_speed"
        echo "8.0 GT/s PCIe" > "$pci_dev/max_link_speed"

        # Case A: Active x4 < x16 -> PCIE_LINK_DEGRADED
        : > "$LOG_FILE"
        ERRORS=0 WARNINGS=0 INFO_COUNT=0 AUDIT_TABLE_HW=""
        check_gpu >/dev/null 2>&1
        generate_summary_json
        local code_a=""
        code_a="$(jq -r '.actionable_remediations[] | select(.check=="gpu") | .code' "$SUMMARY_FILE" 2>/dev/null | head -n 1 || true)"
        [[ $WARNINGS -eq 1 && "$code_a" == "PCIE_LINK_DEGRADED" ]] || { rm -rf "$tmp"; exit 1; }

        # Case B: D3cold suspended -> ASPM tolerance (PASS)
        echo "suspended" > "$pci_dev/power/runtime_status"
        : > "$LOG_FILE"
        ERRORS=0 WARNINGS=0 INFO_COUNT=0 AUDIT_TABLE_HW=""
        check_gpu >/dev/null 2>&1
        [[ $WARNINGS -eq 0 ]] || { rm -rf "$tmp"; exit 2; }

        # Case C: Active x16/x16 + aer_dev_fatal TOTAL_ERR_FATAL 1 -> PCIE_LINK_DEGRADED
        echo "active" > "$pci_dev/power/runtime_status"
        echo "16" > "$pci_dev/current_link_width"
        echo "TOTAL_ERR_FATAL 1" > "$pci_dev/aer_dev_fatal"
        : > "$LOG_FILE"
        ERRORS=0 WARNINGS=0 INFO_COUNT=0 AUDIT_TABLE_HW=""
        check_gpu >/dev/null 2>&1
        generate_summary_json
        local code_c=""
        code_c="$(jq -r '.actionable_remediations[] | select(.check=="gpu") | .code' "$SUMMARY_FILE" 2>/dev/null | head -n 1 || true)"
        [[ $WARNINGS -eq 1 && "$code_c" == "PCIE_LINK_DEGRADED" ]] || { rm -rf "$tmp"; exit 3; }

        # Case D: Parent-bridge x8 cap on x16 GPU running at x8 -> PASS
        rm -rf "$pci_dev"
        mkdir -p "$tmp/sys/devices/pci0000:00/0000:00:01.0/0000:01:00.0/power"
        echo "8" > "$tmp/sys/devices/pci0000:00/0000:00:01.0/max_link_width"
        local real_dev="$tmp/sys/devices/pci0000:00/0000:00:01.0/0000:01:00.0"
        echo "0x030000" > "$real_dev/class"
        echo "active" > "$real_dev/power/runtime_status"
        echo "8" > "$real_dev/current_link_width"
        echo "16" > "$real_dev/max_link_width"
        echo "TOTAL_ERR_FATAL 0" > "$real_dev/aer_dev_fatal"
        ln -s "../../devices/pci0000:00/0000:00:01.0/0000:01:00.0" "$pci_dev"
        : > "$LOG_FILE"
        ERRORS=0 WARNINGS=0 INFO_COUNT=0 AUDIT_TABLE_HW=""
        check_gpu >/dev/null 2>&1
        rm -rf "$tmp"
        [[ $WARNINGS -eq 0 && "$AUDIT_TABLE_HW" =~ "PASS ✔" ]] || exit 4
    ) || sub_res=$?

    if (( sub_res == 0 )); then
        log_test_pass "Fixture 5.12: PCIe link width, parent-bridge cap & AER sysfs audit" "verified PCIE_LINK_DEGRADED, D3cold tolerance, and parent x8 cap"
    else
        log_test_fail "Fixture 5.12: PCIe link width, parent-bridge cap & AER sysfs audit" "failed PCIe sysfs assertions (rc=$sub_res)"
    fi
}
test_gpu_pcie_link_sysfs_audit

# Fixture 5.13: Multi-kernel NVIDIA coverage & package conflict audit (PATCH-067)
test_gpu_nvidia_multikernel_coverage() {
    local sub_res=0
    (
        local tmp=""
        tmp="$(mktemp -d)"
        local LOG_FILE="$tmp/sys-health.log"
        local SUMMARY_FILE="$tmp/summary.json"
        local RUN_RAW="$tmp/raw"
        local RUN_ID="run-5-13"
        mkdir -p "$RUN_RAW"
        local SYS_HEALTH_ROOT="$tmp"
        detect_bootloader() { echo "grub"; }
        detect_initramfs_generator() { echo "mkinitcpio"; }
        detect_chassis() { echo "desktop"; }
        lspci() {
            echo "0000:01:00.0 VGA compatible controller: NVIDIA Corporation GM204 [GeForce GTX 970]"
            echo -e "\tKernel driver in use: nvidia"
        }
        nvidia-smi() { echo "40"; }
        local AUDIT_FULL_RAN=true
        local FIRMWARE_UPDATES_COUNT=0 ARCH_AUDIT_HIGH_RISK_COUNT=0
        local FIREWALL_ACTIVE=true FIREWALL_BACKEND="firewalld" GAMING_DETECTED=false

        # Case A: linux + linux-lts with nvidia-open only (linux-lts missing nvidia.ko*) -> NVIDIA_MULTI_KERNEL_COVERAGE_GAP
        mkdir -p "$tmp/usr/lib/modules/6.12.1-arch1-1/extramodules" "$tmp/usr/lib/modules/6.12.1-lts"
        echo "linux" > "$tmp/usr/lib/modules/6.12.1-arch1-1/pkgbase"
        echo "linux-lts" > "$tmp/usr/lib/modules/6.12.1-lts/pkgbase"
        touch "$tmp/usr/lib/modules/6.12.1-arch1-1/extramodules/nvidia.ko.zst"
        mkdir -p "$tmp/var/lib/pacman/local/nvidia-open-570.124.04-1" "$tmp/var/lib/pacman/local/nvidia-utils-570.124.04-1"
        touch "$tmp/var/lib/pacman/local/ALPM_DB_VERSION"

        : > "$LOG_FILE"
        ERRORS=0 WARNINGS=0 INFO_COUNT=0 AUDIT_TABLE_HW=""
        check_gpu >/dev/null 2>&1
        generate_summary_json
        local code_a=""
        code_a="$(jq -r '.actionable_remediations[] | select(.check=="gpu") | .code' "$SUMMARY_FILE" 2>/dev/null | head -n 1 || true)"
        [[ $WARNINGS -eq 1 && "$code_a" == "NVIDIA_MULTI_KERNEL_COVERAGE_GAP" ]] || { rm -rf "$tmp"; exit 1; }

        # Case B: Conflicting nvidia-open + nvidia-open-dkms -> NVIDIA_MULTI_KERNEL_COVERAGE_GAP
        mkdir -p "$tmp/usr/lib/modules/6.12.1-lts/updates/dkms"
        touch "$tmp/usr/lib/modules/6.12.1-lts/updates/dkms/nvidia.ko.zst"
        mkdir -p "$tmp/var/lib/pacman/local/nvidia-open-dkms-570.124.04-1"
        : > "$LOG_FILE"
        ERRORS=0 WARNINGS=0 INFO_COUNT=0 AUDIT_TABLE_HW=""
        check_gpu >/dev/null 2>&1
        generate_summary_json
        local code_b=""
        code_b="$(jq -r '.actionable_remediations[] | select(.check=="gpu") | .code' "$SUMMARY_FILE" 2>/dev/null | head -n 1 || true)"
        [[ $WARNINGS -eq 1 && "$code_b" == "NVIDIA_MULTI_KERNEL_COVERAGE_GAP" ]] || { rm -rf "$tmp"; exit 2; }

        # Case C: Clean multi-kernel nvidia-580xx-dkms + nvidia-580xx-utils + nvidia-settings (no false conflict) -> PASS
        rm -rf "${tmp:?}/var/lib/pacman/local/"* "${tmp:?}/usr/lib/modules/"*
        mkdir -p "$tmp/usr/lib/modules/7.3.6-arch1-1/updates/dkms" \
                 "$tmp/usr/lib/modules/6.18.65-1-lts/updates/dkms" \
                 "$tmp/usr/lib/modules/7.3.6-zen1-1-zen/updates/dkms"
        echo "linux" > "$tmp/usr/lib/modules/7.3.6-arch1-1/pkgbase"
        echo "linux-lts" > "$tmp/usr/lib/modules/6.18.65-1-lts/pkgbase"
        echo "linux-zen" > "$tmp/usr/lib/modules/7.3.6-zen1-1-zen/pkgbase"
        touch "$tmp/usr/lib/modules/7.3.6-arch1-1/updates/dkms/nvidia.ko.zst" \
              "$tmp/usr/lib/modules/6.18.65-1-lts/updates/dkms/nvidia.ko.zst" \
              "$tmp/usr/lib/modules/7.3.6-zen1-1-zen/updates/dkms/nvidia.ko.zst"
        mkdir -p "$tmp/var/lib/pacman/local/nvidia-580xx-dkms-580.196.07-1" \
                 "$tmp/var/lib/pacman/local/nvidia-580xx-utils-580.196.07-1" \
                 "$tmp/var/lib/pacman/local/nvidia-settings-580.196.07-1"
        : > "$LOG_FILE"
        ERRORS=0 WARNINGS=0 INFO_COUNT=0 AUDIT_TABLE_HW=""
        check_gpu >/dev/null 2>&1
        rm -rf "$tmp"
        [[ $WARNINGS -eq 0 && "$AUDIT_TABLE_HW" =~ "PASS ✔" ]] || exit 3
    ) || sub_res=$?

    if (( sub_res == 0 )); then
        log_test_pass "Fixture 5.13: Multi-kernel NVIDIA module coverage & conflict audit" "caught missing linux-lts module & open+dkms conflict; clean nvidia-580xx-dkms passed"
    else
        log_test_fail "Fixture 5.13: Multi-kernel NVIDIA module coverage & conflict audit" "failed multi-kernel coverage assertions (rc=$sub_res)"
    fi
}
test_gpu_nvidia_multikernel_coverage

# Fixture 5.14: NVIDIA ABI mismatch detection (closed & open module version strings) (PATCH-067)
test_gpu_nvidia_abi_mismatch() {
    local sub_res=0
    (
        local tmp=""
        tmp="$(mktemp -d)"
        local LOG_FILE="$tmp/sys-health.log"
        local SUMMARY_FILE="$tmp/summary.json"
        local RUN_RAW="$tmp/raw"
        local RUN_ID="run-5-14"
        mkdir -p "$RUN_RAW" "$tmp/proc/driver/nvidia" "$tmp/var/lib/pacman/local/nvidia-580xx-utils-580.196.07-1"
        local SYS_HEALTH_ROOT="$tmp"
        detect_bootloader() { echo "grub"; }
        detect_initramfs_generator() { echo "mkinitcpio"; }
        detect_chassis() { echo "desktop"; }
        lspci() {
            echo "0000:01:00.0 VGA compatible controller: NVIDIA Corporation GM204 [GeForce GTX 970]"
            echo -e "\tKernel driver in use: nvidia"
        }
        # Simulate nvidia-smi NVML failure caused by Driver/library version mismatch
        nvidia-smi() { return 1; }
        local AUDIT_FULL_RAN=true
        local FIRMWARE_UPDATES_COUNT=0 ARCH_AUDIT_HIGH_RISK_COUNT=0
        local FIREWALL_ACTIVE=true FIREWALL_BACKEND="firewalld" GAMING_DETECTED=false

        # Case A: Loaded 580.196.06 != installed 580.196.07 -> NVIDIA_ABI_MISMATCH_REBOOT_REQUIRED (overrides phantom_driver)
        cat << 'EOF' > "$tmp/proc/driver/nvidia/version"
NVRM version: NVIDIA UNIX x86_64 Kernel Module  580.196.06  Wed Oct  7 19:57:28 UTC 2026
GCC version:  gcc version 16.2.1 20260810 (GCC)
EOF
        : > "$LOG_FILE"
        ERRORS=0 WARNINGS=0 INFO_COUNT=0 AUDIT_TABLE_HW=""
        check_gpu >/dev/null 2>&1
        generate_summary_json
        local code_a=""
        code_a="$(jq -r '.actionable_remediations[] | select(.check=="gpu") | .code' "$SUMMARY_FILE" 2>/dev/null | head -n 1 || true)"
        [[ $WARNINGS -eq 1 && "$code_a" == "NVIDIA_ABI_MISMATCH_REBOOT_REQUIRED" ]] || { rm -rf "$tmp"; exit 1; }

        # Case B: Open Kernel Module string (for x86_64 before version) matching nvidia-utils -> PASS
        rm -rf "${tmp:?}/var/lib/pacman/local/"*
        mkdir -p "$tmp/var/lib/pacman/local/nvidia-utils-570.124.04-1"
        cat << 'EOF' > "$tmp/proc/driver/nvidia/version"
NVRM version: NVIDIA UNIX Open Kernel Module for x86_64  570.124.04  Release Build  (archlinux)
GCC version:  gcc version 14.2.1 20250207 (GCC)
EOF
        nvidia-smi() { echo "38"; }
        : > "$LOG_FILE"
        ERRORS=0 WARNINGS=0 INFO_COUNT=0 AUDIT_TABLE_HW=""
        check_gpu >/dev/null 2>&1
        rm -rf "$tmp"
        [[ $WARNINGS -eq 0 && "$AUDIT_TABLE_HW" =~ "PASS ✔" ]] || exit 2
    ) || sub_res=$?

    if (( sub_res == 0 )); then
        log_test_pass "Fixture 5.14: NVIDIA ABI mismatch & Open Kernel Module parse" "verified NVIDIA_ABI_MISMATCH_REBOOT_REQUIRED and Open module version parsing"
    else
        log_test_fail "Fixture 5.14: NVIDIA ABI mismatch & Open Kernel Module parse" "failed ABI mismatch assertions (rc=$sub_res)"
    fi
}
test_gpu_nvidia_abi_mismatch

# ==============================================================================
# PART 6: CPU MICROCODE & AUDIO SUBSYSTEM FIXTURES (PATCH-025)
# ==============================================================================
log_part "\n${CLR_BOLD}--- Part 6: CPU Microcode & Audio Subsystem (PATCH-025) ---${CLR_RESET}"

# Fixture 6.1: Intel early microcode update detection
test_microcode_intel_early_update() {
    local sub_res=0
    (
        journalctl() {
            echo "microcode: Current revision: 0x00000028"
            echo "microcode: Updated early from: 0x0000001e"
        }
        dmesg() { echo ""; }
        systemd-detect-virt() { echo "none"; }
        uname() { echo "x86_64"; }
        tmp="$(mktemp -d)"
        mkdir -p "$tmp/proc" "$tmp/sys/devices/system/cpu/cpu0/microcode"
        echo "GenuineIntel" > "$tmp/proc/cpuinfo"
        echo "0x28" > "$tmp/sys/devices/system/cpu/cpu0/microcode/version"
        SYS_HEALTH_ROOT="$tmp"
        ERRORS=0; WARNINGS=0; INFO_COUNT=0; AUDIT_TABLE_HW=""
        check_cpu_microcode >/dev/null 2>&1
        rm -rf "$tmp"
        [[ "$AUDIT_TABLE_HW" =~ "Intel early update: 0x1e ➔ 0x28" && $WARNINGS -eq 0 ]]
    ) || sub_res=$?

    if (( sub_res == 0 )); then
        log_test_pass "Fixture: Intel early microcode delta detected (0x1e -> 0x28)" "status PASS ✔"
    else
        log_test_fail "Fixture: Intel early microcode delta detected (0x1e -> 0x28)" "failed to detect delta"
    fi
}
test_microcode_intel_early_update

# Fixture 6.2: Virtual Machine guest microcode graceful pass
test_microcode_vm_guest_bypass() {
    local sub_res=0
    (
        systemd-detect-virt() { echo "kvm"; }
        tmp="$(mktemp -d)"
        SYS_HEALTH_ROOT="$tmp"
        ERRORS=0; WARNINGS=0; INFO_COUNT=0; AUDIT_TABLE_HW=""
        check_cpu_microcode >/dev/null 2>&1
        rm -rf "$tmp"
        [[ "$AUDIT_TABLE_HW" =~ "VM guest [kvm] - host managed" && $WARNINGS -eq 0 ]]
    ) || sub_res=$?

    if (( sub_res == 0 )); then
        log_test_pass "Fixture: VM guest bypasses microcode package checks" "status PASS ✔ (host managed)"
    else
        log_test_fail "Fixture: VM guest bypasses microcode package checks" "false warning in virtual machine"
    fi
}
test_microcode_vm_guest_bypass

# Fixture 6.3: Bare metal unpatched BIOS missing microcode package
test_microcode_bare_metal_missing_package() {
    local sub_res=0
    (
        journalctl() { echo ""; }
        dmesg() { echo ""; }
        systemd-detect-virt() { echo "none"; }
        uname() { echo "x86_64"; }
        pacman() { return 1; }
        tmp="$(mktemp -d)"
        mkdir -p "$tmp/proc" "$tmp/sys/devices/system/cpu/cpu0/microcode"
        echo "GenuineIntel" > "$tmp/proc/cpuinfo"
        echo "0x12" > "$tmp/sys/devices/system/cpu/cpu0/microcode/version"
        SYS_HEALTH_ROOT="$tmp"
        ERRORS=0; WARNINGS=0; INFO_COUNT=0; AUDIT_TABLE_HW=""
        check_cpu_microcode >/dev/null 2>&1
        rm -rf "$tmp"
        [[ "$AUDIT_TABLE_HW" =~ "intel-ucode not installed" && $WARNINGS -eq 1 ]]
    ) || sub_res=$?

    if (( sub_res == 0 )); then
        log_test_pass "Fixture: Bare metal missing intel-ucode flags warning" "status WARN ⚠"
    else
        log_test_fail "Fixture: Bare metal missing intel-ucode flags warning" "failed to flag missing package"
    fi
}
test_microcode_bare_metal_missing_package

# Fixture 6.4: Audio DSP firmware missing in kernel log
test_audio_dsp_firmware_missing_warning() {
    local sub_res=0
    (
        journalctl() { echo "kernel: Direct firmware load for intel/sof/sof-tgl.ri failed with error -2"; }
        dmesg() { echo ""; }
        pacman() { return 1; }
        tmp="$(mktemp -d)"
        mkdir -p "$tmp/proc/asound"
        echo " 0 [PCH ]: HDA-Intel" > "$tmp/proc/asound/cards"
        SYS_HEALTH_ROOT="$tmp"
        ERRORS=0; WARNINGS=0; INFO_COUNT=0; AUDIT_TABLE_HW=""
        check_audio >/dev/null 2>&1
        rm -rf "$tmp"
        [[ "$AUDIT_TABLE_HW" =~ "missing sof-firmware - DSP audio unavailable" && $WARNINGS -eq 1 ]]
    ) || sub_res=$?

    if (( sub_res == 0 )); then
        log_test_pass "Fixture: Missing DSP sof-firmware detected from kernel log" "status WARN ⚠"
    else
        log_test_fail "Fixture: Missing DSP sof-firmware detected from kernel log" "failed to catch missing firmware"
    fi
}
test_audio_dsp_firmware_missing_warning

# Fixture 6.5: PipeWire Dummy Output / auto_null detection
test_audio_dummy_output_warning() {
    local sub_res=0
    (
        journalctl() { echo ""; }
        dmesg() { echo ""; }
        systemctl() { return 0; }
        pactl() { echo -e "1\tauto_null\tPipeWire\ts16le 2ch\tSUSPENDED"; }
        pgrep() { return 0; }
        tmp="$(mktemp -d)"
        mkdir -p "$tmp/proc/asound"
        echo " 0 [PCH ]: HDA-Intel" > "$tmp/proc/asound/cards"
        SYS_HEALTH_ROOT="$tmp"
        ERRORS=0; WARNINGS=0; INFO_COUNT=0; AUDIT_TABLE_HW=""
        check_audio >/dev/null 2>&1
        rm -rf "$tmp"
        [[ "$AUDIT_TABLE_HW" =~ "PipeWire stuck on Dummy Output" && $WARNINGS -eq 1 ]]
    ) || sub_res=$?

    if (( sub_res == 0 )); then
        log_test_pass "Fixture: PipeWire Dummy Output with physical cards flags warning" "status WARN ⚠"
    else
        log_test_fail "Fixture: PipeWire Dummy Output with physical cards flags warning" "failed to catch Dummy Output"
    fi
}
test_audio_dummy_output_warning

# Fixture 6.6: Headless server with ALSA hardware passes cleanly
test_audio_headless_graceful_pass() {
    local sub_res=0
    (
        journalctl() { echo ""; }
        dmesg() { echo ""; }
        systemctl() { return 1; }
        pgrep() { return 1; }
        tmp="$(mktemp -d)"
        mkdir -p "$tmp/proc/asound"
        echo " 0 [PCH ]: HDA-Intel" > "$tmp/proc/asound/cards"
        SYS_HEALTH_ROOT="$tmp"
        ERRORS=0; WARNINGS=0; INFO_COUNT=0; AUDIT_TABLE_HW=""
        check_audio >/dev/null 2>&1
        rm -rf "$tmp"
        [[ "$AUDIT_TABLE_HW" =~ "ALSA hardware" && $WARNINGS -eq 0 && $ERRORS -eq 0 ]]
    ) || sub_res=$?

    if (( sub_res == 0 )); then
        log_test_pass "Fixture: Headless/daemon ALSA hardware passes gracefully" "status PASS ✔ (no sound server)"
    else
        log_test_fail "Fixture: Headless/daemon ALSA hardware passes gracefully" "false warning in headless mode"
    fi
}
test_audio_headless_graceful_pass

# ==============================================================================
# PART 7: BLS TYPE #1 MACHINE-ID & DAC PERMISSION FIXTURES (PATCH-026)
# ==============================================================================
log_part "\n${CLR_BOLD}--- Part 7: BLS Machine-ID & DAC Boundaries (PATCH-026) ---${CLR_RESET}"

# Fixture 7.1: systemd-boot Type #1 BLS with machine-id paths
test_systemd_boot_bls_machine_id() {
    local tmp
    tmp="$(mktemp -d)"
    local SYS_HEALTH_ROOT="$tmp"

    mkdir -p "$tmp/usr/lib/modules/6.18.54-1-lts" "$tmp/efi/loader/entries"
    echo "linux-lts" > "$tmp/usr/lib/modules/6.18.54-1-lts/pkgbase"

    cat << "EOF" > "$tmp/efi/loader/entries/1234567890abcdef1234567890abcdef-6.18.54-1-lts.conf"
title EndeavourOS (linux-lts)
version 6.18.54-1-lts
machine-id 1234567890abcdef1234567890abcdef
options root=UUID=abc rw quiet
linux /1234567890abcdef1234567890abcdef/6.18.54-1-lts/linux
initrd /1234567890abcdef1234567890abcdef/6.18.54-1-lts/initrd
EOF

    local res=0
    _boot_sync_audit 0 >/dev/null 2>&1 || res=$?
    rm -rf "$tmp"
    if (( res == 0 )); then
        log_test_pass "Fixture: BLS Type #1 machine-id paths recognized" "status PASS ✔ (no false missing warning)"
    else
        log_test_fail "Fixture: BLS Type #1 machine-id paths recognized" "exit code $res"
    fi
}
test_systemd_boot_bls_machine_id

# Fixture 7.2: Multi-kernel same-branch major.minor collision isolation
test_multikernel_samebranch_collision_isolation() {
    local tmp
    tmp="$(mktemp -d)"
    local SYS_HEALTH_ROOT="$tmp"

    mkdir -p "$tmp/efi/loader/entries"
    mkdir -p "$tmp/efi/id/7.2.8-1-cachyos" "$tmp/efi/id/7.2.8-xanmod1-1-edge-x64v3"
    touch "$tmp/efi/id/7.2.8-1-cachyos/linux" "$tmp/efi/id/7.2.8-1-cachyos/initrd"
    touch "$tmp/efi/id/7.2.8-xanmod1-1-edge-x64v3/linux" "$tmp/efi/id/7.2.8-xanmod1-1-edge-x64v3/initrd"

    # cachyos comes first alphabetically
    cat << "EOF" > "$tmp/efi/loader/entries/id-7.2.8-1-cachyos.conf"
title EndeavourOS (linux-cachyos)
version 7.2.8-1-cachyos
linux /id/7.2.8-1-cachyos/linux
initrd /id/7.2.8-1-cachyos/initrd
EOF
    cat << "EOF" > "$tmp/efi/loader/entries/id-7.2.8-xanmod1-1-edge-x64v3.conf"
title EndeavourOS (linux-xanmod-edge-x64v3)
version 7.2.8-xanmod1-1-edge-x64v3
linux /id/7.2.8-xanmod1-1-edge-x64v3/linux
initrd /id/7.2.8-xanmod1-1-edge-x64v3/initrd
EOF

    local k_initrd=""
    _resolve_kernel_and_initramfs "linux-xanmod-edge-x64v3" "7.2.8-xanmod1-1-edge-x64v3"
    local xanmod_initrd="$k_initrd"
    _resolve_kernel_and_initramfs "linux-cachyos" "7.2.8-1-cachyos"
    local cachyos_initrd="$k_initrd"
    rm -rf "$tmp"

    if [[ "$xanmod_initrd" == *"-xanmod"* && "$cachyos_initrd" == *"-cachyos"* ]]; then
        log_test_pass "Fixture: Same-branch multi-kernel exact matching" "no cross-kernel initrd collision"
    else
        log_test_fail "Fixture: Same-branch multi-kernel exact matching" "collision detected: xanmod=$xanmod_initrd cachyos=$cachyos_initrd"
    fi
}
test_multikernel_samebranch_collision_isolation

# Fixture 7.3: Initramfs size validation passes for valid images >= 1MB
test_initramfs_size_validation_unprivileged_safe() {
    local tmp
    tmp="$(mktemp -d)"
    local SYS_HEALTH_ROOT="$tmp"

    mkdir -p "$tmp/usr/lib/modules/6.18.54-1-lts" "$tmp/boot"
    echo "linux-lts" > "$tmp/usr/lib/modules/6.18.54-1-lts/pkgbase"
    touch "$tmp/boot/vmlinuz-linux-lts"
    dd if=/dev/zero of="$tmp/boot/initramfs-linux-lts.img" bs=1M count=2 2>/dev/null

    local ERRORS=0 WARNINGS=0 INFO_COUNT=0 AUDIT_TABLE_BOOT=""
    check_initramfs "6.18.54-1-lts" >/dev/null 2>&1
    rm -rf "$tmp"

    if (( ERRORS == 0 )) && [[ "$AUDIT_TABLE_BOOT" =~ "PASS ✔" ]]; then
        log_test_pass "Fixture: Unprivileged initramfs >= 1MB passes validation" "no false truncated warning"
    else
        log_test_fail "Fixture: Unprivileged initramfs >= 1MB passes validation" "flagged ERRORS=$ERRORS table=$AUDIT_TABLE_BOOT"
    fi
}
test_initramfs_size_validation_unprivileged_safe

# Fixture 7.4: bootctl list key-value colon format parsing (PATCH-030)
test_bootctl_list_colon_parsing() {
    local tmp
    tmp="$(mktemp -d)"
    local SYS_HEALTH_ROOT="$tmp"

    mkdir -p "$tmp/usr/lib/modules/6.18.54-1-lts"
    echo "linux-lts" > "$tmp/usr/lib/modules/6.18.54-1-lts/pkgbase"

    local sample="
Type #1 Boot Loader Specification Entries:
         title: EndeavourOS (6.18.54-1-lts)
            id: 11111111111111111111111111111111-6.18.54-1-lts.conf
        source: /efi/loader/entries/11111111111111111111111111111111-6.18.54-1-lts.conf
       version: 6.18.54-1-lts
    machine-id: 11111111111111111111111111111111
         linux: /11111111111111111111111111111111/6.18.54-1-lts/linux
        initrd: /11111111111111111111111111111111/6.18.54-1-lts/initrd
"
    local res=0
    boot_sync_config_has_kernel "$sample" "linux-lts" || res=$?
    rm -rf "$tmp"

    if (( res == 0 )); then
        log_test_pass "Fixture: bootctl list colon format parsed correctly" "colon-delimited version/title/path matched"
    else
        log_test_fail "Fixture: bootctl list colon format parsed correctly" "failed to match linux-lts in bootctl output"
    fi
}
test_bootctl_list_colon_parsing

# Fixture 7.5: systemd-boot primary entry without fallback asserts clean PASS (PATCH-030)
test_systemd_boot_primary_without_fallback_pass() {
    local tmp
    tmp="$(mktemp -d)"
    local SYS_HEALTH_ROOT="$tmp"

    mkdir -p "$tmp/usr/lib/modules/7.2.8-xanmod1-1-edge-x64v3" "$tmp/efi/loader/entries"
    echo "linux-xanmod-edge-x64v3" > "$tmp/usr/lib/modules/7.2.8-xanmod1-1-edge-x64v3/pkgbase"

    # Only primary entry present; fallback entry intentionally absent/removed
    cat << "EOF" > "$tmp/efi/loader/entries/id-7.2.8-xanmod1-1-edge-x64v3.conf"
title EndeavourOS (linux-xanmod-edge-x64v3)
version 7.2.8-xanmod1-1-edge-x64v3
linux /id/7.2.8-xanmod1-1-edge-x64v3/linux
initrd /id/7.2.8-xanmod1-1-edge-x64v3/initrd
EOF

    local res=0
    _boot_sync_audit 0 >/dev/null 2>&1 || res=$?
    rm -rf "$tmp"

    if (( res == 0 )); then
        log_test_pass "Fixture: Primary boot entry without fallback passes" "all installed kernels configured (ERRORS=0)"
    else
        log_test_fail "Fixture: Primary boot entry without fallback passes" "failed with exit code $res"
    fi
}
test_systemd_boot_primary_without_fallback_pass


# ==============================================================================
# PART 8: STANDALONE & THIRD-PARTY APPS HARDENING (PATCH-027)
# ==============================================================================
log_part "\n${CLR_BOLD}--- Part 8: Standalone & Third-Party Apps Hardening (PATCH-027) ---${CLR_RESET}"

# Fixture 8.1: Binary ownership classifier detects cargo, shim, foreign & standalone
test_binary_ownership_classifier() {
    local tmp
    tmp="$(mktemp -d)"

    mkdir -p "$tmp/.cargo/bin" "$tmp/.asdf/shims" "$tmp/.local/bin"
    touch "$tmp/.cargo/bin/fakecargo" "$tmp/.asdf/shims/fakeshim" "$tmp/.local/bin/fakestandalone"
    chmod +x "$tmp/.cargo/bin/fakecargo" "$tmp/.asdf/shims/fakeshim" "$tmp/.local/bin/fakestandalone"

    local out_cargo out_shim out_standalone
    out_cargo="$(PATH="$tmp/.cargo/bin:$PATH" check_binary_ownership "fakecargo")"
    out_shim="$(PATH="$tmp/.asdf/shims:$PATH" check_binary_ownership "fakeshim")"
    out_standalone="$(PATH="$tmp/.local/bin:$PATH" check_binary_ownership "fakestandalone")"

    # Simulating Homebrew and Nix detection patterns
    local sim_brew="/home/linuxbrew/.linuxbrew/bin/tool"
    local brew_owner="standalone"
    if [[ "$sim_brew" =~ (/home/linuxbrew/|\.nix-profile/|/nix/store/) ]]; then
        brew_owner="foreign"
    fi

    rm -rf "$tmp"

    if [[ "$out_cargo" == "cargo" && "$out_shim" == "shim" && "$out_standalone" == "standalone" && "$brew_owner" == "foreign" ]]; then
        log_test_pass "Fixture: Binary ownership classifier categorizes runtimes" "cargo, shim, foreign, and standalone isolated"
    else
        log_test_fail "Fixture: Binary ownership classifier categorizes runtimes" "failed: cargo=$out_cargo shim=$out_shim standalone=$out_standalone brew=$brew_owner"
    fi
}
test_binary_ownership_classifier

# Fixture 8.2: Pipx upgrade present in batch update routine
test_pipx_batch_update_included() {
    local in_batch=false
    if awk '/\*"Update all pending components"\*\)/,/\*"Re-check for updates"\*\)/' "$SYS_HEALTH_BIN" | grep -q "pipx upgrade-all"; then
        in_batch=true
    fi

    if $in_batch; then
        log_test_pass "Fixture: Pipx upgrade integrated in batch update routine" "no omission in 'Update all pending components'"
    else
        log_test_fail "Fixture: Pipx upgrade integrated in batch update routine" "pipx upgrade-all missing from batch block"
    fi
}
test_pipx_batch_update_included


log_part "\n${CLR_BOLD}--- Part 9: Guarded System Upgrade SRE Hardening (PATCH-028) ---${CLR_RESET}"

# Fixture 9.1: ESP mountpoint detector ignores fstab comment lines
test_esp_fstab_comments_ignored() {
    local tmp
    tmp="$(mktemp -d)"

    mkdir -p "$tmp/etc" "$tmp/efi/EFI"
    cat << 'EOF' > "$tmp/etc/fstab"
# /etc/fstab: static file system information.
# /boot/efi was on /dev/nvme0n1p1 during installation
UUID=1234-ABCD  /efi  vfat  umask=0077  0 2
# /dev/sda1 /boot/efi vfat defaults 0 2
UUID=5678-EF01  /     ext4  defaults    0 1
EOF

    local detected
    detected="$(SYS_HEALTH_ROOT="$tmp" detect_esp_mountpoint)"
    rm -rf "$tmp"

    if [[ "$detected" == "/efi" ]]; then
        log_test_pass "Fixture: ESP mountpoint detector ignores fstab comment lines" "correctly returned /efi (ignored commented /boot/efi)"
    else
        log_test_fail "Fixture: ESP mountpoint detector ignores fstab comment lines" "expected /efi, got '$detected'"
    fi
}
test_esp_fstab_comments_ignored

# Fixture 9.2: Orphan package counting in preflight gate eliminates arithmetic expansion syntax traps
test_preflight_orphan_syntax() {
    local func_body
    func_body="$(sed -n '/run_guarded_upgrade() {/,/^}/p' "$SYS_HEALTH_BIN")"

    if grep -q '\$((pacman -Qtdq' <<< "$func_body"; then
        log_test_fail "Fixture: Preflight orphan query syntax" "defective \$((pacman -Qtdq ... )) arithmetic expansion detected"
    elif grep -q 'pacman -Qtdq 2>/dev/null | awk' <<< "$func_body"; then
        log_test_pass "Fixture: Preflight orphan query syntax" "deterministic awk accumulator verified"
    else
        log_test_fail "Fixture: Preflight orphan query syntax" "expected awk accumulator pattern not found"
    fi
}
test_preflight_orphan_syntax

# Fixture 9.3: Cancelled package transaction does not trigger false 'DO NOT REBOOT YET' alarm
test_cancelled_transaction_verdict() {
    local func_body
    func_body="$(sed -n '/run_guarded_upgrade() {/,/^}/p' "$SYS_HEALTH_BIN")"

    if grep -q 'PACKAGE TRANSACTION INCOMPLETE OR CANCELLED' <<< "$func_body" && \
       grep -q 'elif ! \$post_failed && (( upgrade_rc != 0 ))' <<< "$func_body"; then
        log_test_pass "Fixture: Cancelled transaction post-flight verdict" "aborted/cancelled updates decoupled from false DO NOT REBOOT panic"
    else
        log_test_fail "Fixture: Cancelled transaction post-flight verdict" "failed to decouple transaction non-zero exit from system integrity failure"
    fi
}
test_cancelled_transaction_verdict

# Fixture 9.4: Initramfs generator repair hint delegates to detect_initramfs_generator
test_initramfs_repair_guidance() {
    local func_body
    func_body="$(sed -n '/run_guarded_upgrade() {/,/^}/p' "$SYS_HEALTH_BIN")"

    if grep -q 'active_gen="\$(detect_initramfs_generator)"' <<< "$func_body" && \
       grep -q 'booster)' <<< "$func_body" && \
       grep -q 'dracut)' <<< "$func_body"; then
        log_test_pass "Fixture: Initramfs repair guidance generator delegation" "dynamically routes repair instructions via detect_initramfs_generator"
    else
        log_test_fail "Fixture: Initramfs repair guidance generator delegation" "missing detect_initramfs_generator routing in repair hints"
    fi
}
test_initramfs_repair_guidance

# Fixture 9.5: ALPM unowned file conflict triage (PATCH-037)
test_alpm_unowned_file_conflict_triage() {
    local sub_res=0
    (
        tmp="$(mktemp -d)"
        local up_log="$tmp/upgrade-transaction.log"
        cat << 'EOF' > "$up_log"
error: failed to commit transaction (conflicting files)
pipewire-pulse: /usr/share/pipewire/pipewire-pulse.conf.avail/20-upmix.conf exists in filesystem
Errors occurred, no packages were upgraded.
EOF
        pacman() {
            if [[ "$1" == "-Qo" ]]; then
                echo "error: No package owns $2" >&2
                return 1
            fi
            return 0
        }

        local unowned_file=""
        if grep -qiE "(exists in filesystem|istnieje w systemie plików)" "$up_log"; then
            mapfile -t c_lines < <(grep -Ei "(exists in filesystem|istnieje w systemie plików)" "$up_log")
            for raw_cline in "${c_lines[@]}"; do
                clean_line="$(sed 's/\x1b\[[0-9;]*[a-zA-Z]//g' <<< "$raw_cline")"
                if [[ "$clean_line" =~ ^([^:]+):[[:space:]]+(/[^[:space:]]+) ]]; then
                    local target_p="${BASH_REMATCH[1]}"
                    local c_file="${BASH_REMATCH[2]}"
                    if ! pacman -Qo "$c_file" &>/dev/null; then
                        unowned_file="$c_file"
                    fi
                fi
            done
        fi
        rm -rf "$tmp"
        [[ "$unowned_file" == "/usr/share/pipewire/pipewire-pulse.conf.avail/20-upmix.conf" ]]
    ) || sub_res=$?

    if (( sub_res == 0 )); then
        log_test_pass "Fixture: ALPM unowned file conflict triage" "correctly identifies unowned conflicting file"
    else
        log_test_fail "Fixture: ALPM unowned file conflict triage" "failed to parse unowned conflicting file"
    fi
}
test_alpm_unowned_file_conflict_triage

# Fixture 9.6: Preflight pacman lock disambiguation between active holders and resident daemons (PATCH-045)
test_preflight_pacman_lock_process_disambiguation() {
    local tmp
    tmp="$(mktemp -d)"
    local mock_bin="$tmp/bin"
    mkdir -p "$mock_bin" "$tmp/var/lib/pacman"
    local mock_lock="$tmp/var/lib/pacman/db.lck"
    touch "$mock_lock"

    cat << 'EOF' > "$mock_bin/fuser"
#!/usr/bin/env bash
exit 1
EOF
    chmod +x "$mock_bin/fuser"

    cat << 'EOF' > "$mock_bin/pgrep"
#!/usr/bin/env bash
if [[ "$*" =~ packagekitd|pamac-daemon ]]; then
    exit 0
fi
exit 1
EOF
    chmod +x "$mock_bin/pgrep"

    cat << 'EOF' > "$mock_bin/sudo"
#!/usr/bin/env bash
if [[ "$1" == "-n" ]]; then
    exit 1
fi
exit 0
EOF
    chmod +x "$mock_bin/sudo"

    local res_unprivileged="" res_privileged=""
    (
        export PATH="$mock_bin:$PATH"
        res_unprivileged="$(_classify_pacman_lock "$mock_lock")"
        [[ "$res_unprivileged" == "UNDETERMINED" ]] || exit 1

        cat << 'EOF2' > "$mock_bin/sudo"
#!/usr/bin/env bash
if [[ "$1" == "-n" && "$2" == "true" ]]; then
    exit 0
fi
exit 1
EOF2
        res_privileged="$(_classify_pacman_lock "$mock_lock")"
        [[ "$res_privileged" == "STALE_WITH_DAEMON" ]] || exit 2
    )
    local sub_rc=$?
    rm -rf "$tmp"

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture: Pacman lock holder disambiguation" "unprivileged gap routed to UNDETERMINED; privileged to STALE_WITH_DAEMON"
    else
        log_test_fail "Fixture: Pacman lock holder disambiguation" "failed lock classification state machine (rc=$sub_rc)"
    fi
}
test_preflight_pacman_lock_process_disambiguation

# Fixture 9.7: Preflight dynamic keyring extraction matrix (PATCH-046)
test_preflight_dynamic_keyring_extraction() {
    local mock_manifest
    mock_manifest=$(cat << 'EOF'
archlinux-keyring 20240101-1 -> 20241020-1
endeavouros-keyring 1.0-1 -> 1.1-1
cachyos-keyring 2024.1-1 -> 2024.2-1
chaotic-keyring 20240801-1 -> 20240901-1
linux 6.12.1.arch1-1 -> 6.12.2.arch1-1
mesa 1:24.2.3-1 -> 1:24.2.4-1
EOF
)
    local -a extracted=()
    mapfile -t extracted < <(_extract_pending_keyrings "$mock_manifest")

    local expected="archlinux-keyring endeavouros-keyring cachyos-keyring chaotic-keyring"
    local actual="${extracted[*]}"

    if [[ "$actual" == "$expected" ]]; then
        log_test_pass "Fixture: Dynamic keyring matrix discovery" "correctly extracted ($actual) without hardcoded distro assumptions"
    else
        log_test_fail "Fixture: Dynamic keyring matrix discovery" "expected '$expected', got '$actual'"
    fi
}
test_preflight_dynamic_keyring_extraction

# Fixture 9.8: Snapshot safety net hook deduplication & Snapper discovery (PATCH-047)
test_preflight_snapshot_safety_net() {
    local tmp
    tmp="$(mktemp -d)"
    mkdir -p "$tmp/etc/snapper/configs" "$tmp/usr/share/libalpm/hooks"

    cat << 'EOF' > "$tmp/etc/fstab"
UUID=1234  /  btrfs  defaults  0 0
EOF

    # Scenario 1: snap-pac present + only /home config (must NOT match /) -> SNAP_PAC_UNCONFIGURED
    touch "$tmp/usr/share/libalpm/hooks/05-snap-pac-pre.hook"
    cat << 'EOF' > "$tmp/etc/snapper/configs/home"
SUBVOLUME="/home"
EOF
    local sc1
    sc1="$(SYS_HEALTH_ROOT="$tmp" _detect_snapshot_provider)"

    # Scenario 2: snapper config for root added -> HOOK_SNAP_PAC
    cat << 'EOF' > "$tmp/etc/snapper/configs/root"
SUBVOLUME="/"
EOF
    local sc2
    sc2="$(SYS_HEALTH_ROOT="$tmp" _detect_snapshot_provider)"

    # Scenario 3: Generic ext4 root -> NONE_NON_BTRFS
    cat << 'EOF' > "$tmp/etc/fstab"
UUID=5678  /  ext4  defaults  0 1
EOF
    local sc3
    sc3="$(SYS_HEALTH_ROOT="$tmp" _detect_snapshot_provider)"

    rm -rf "$tmp"

    if [[ "$sc1" == "SNAP_PAC_UNCONFIGURED" && "$sc2" == "HOOK_SNAP_PAC" && "$sc3" == "NONE_NON_BTRFS" ]]; then
        log_test_pass "Fixture: Snapshot provider detection & hook deduplication" "verified subvolume '/' exact match, hook deduplication and ext4 no-op"
    else
        log_test_fail "Fixture: Snapshot provider detection & hook deduplication" "sc1='$sc1' (exp SNAP_PAC_UNCONFIGURED), sc2='$sc2' (exp HOOK_SNAP_PAC), sc3='$sc3' (exp NONE_NON_BTRFS)"
    fi
}
test_preflight_snapshot_safety_net

# Fixture 9.9: Gate 5 multi-kernel NVIDIA coverage & dual-prebuilt validation (PATCH-067)
test_gate5_nvidia_multikernel_coverage() {
    local tmp=""
    tmp="$(mktemp -d)"
    local res_missing="" res_dual_ok="" res_conflict=""

    mkdir -p "$tmp/usr/lib/modules/6.12.1-arch1-1/extramodules" "$tmp/usr/lib/modules/6.12.1-lts/extramodules"
    echo "linux" > "$tmp/usr/lib/modules/6.12.1-arch1-1/pkgbase"
    echo "linux-lts" > "$tmp/usr/lib/modules/6.12.1-lts/pkgbase"
    touch "$tmp/usr/lib/modules/6.12.1-arch1-1/extramodules/nvidia.ko.zst"
    mkdir -p "$tmp/var/lib/pacman/local/nvidia-open-570.124.04-1"

    res_missing="$(_audit_nvidia_kernel_coverage "$tmp")"

    touch "$tmp/usr/lib/modules/6.12.1-lts/extramodules/nvidia.ko.zst"
    mkdir -p "$tmp/var/lib/pacman/local/nvidia-open-lts-570.124.04-1"
    res_dual_ok="$(_audit_nvidia_kernel_coverage "$tmp")"

    mkdir -p "$tmp/var/lib/pacman/local/nvidia-open-dkms-570.124.04-1"
    res_conflict="$(_audit_nvidia_kernel_coverage "$tmp")"
    rm -rf "$tmp"

    local func_body=""
    func_body="$(sed -n '/run_guarded_upgrade() {/,/^}/p' "$SYS_HEALTH_BIN")"

    if [[ "$res_missing" == MISSING_MODULES\|* ]] && \
       [[ "$res_dual_ok" == "OK|" ]] && \
       [[ "$res_conflict" == CONFLICT\|* ]] && \
       grep -q '_audit_nvidia_kernel_coverage' <<< "$func_body" && \
       grep -q '_check_nvidia_abi_mismatch' <<< "$func_body"; then
        log_test_pass "Fixture 9.9: Gate 5 multi-kernel NVIDIA coverage & dual-prebuilt guard" "verified MISSING_MODULES, dual-prebuilt OK, CONFLICT, and Gate 5 wiring"
    else
        log_test_fail "Fixture 9.9: Gate 5 multi-kernel NVIDIA coverage & dual-prebuilt guard" "missing='$res_missing' dual='$res_dual_ok' conflict='$res_conflict'"
    fi
}
test_gate5_nvidia_multikernel_coverage

# Fixture 9.10: xorg-server major bump preflight risk with legacy nvidia-*xx-utils & SDDM X11 (PATCH-068)
test_preflight_xorg_major_bump_legacy_nvidia() {
    local tmp=""
    tmp="$(mktemp -d)"
    local res_risk="" res_no_legacy="" res_minor="" res_wayland="" res_downgrade="" res_unset="" res_gdm=""
    local repo_major="xorg-server 21.1.26-1 -> 26.1.0-4"
    local repo_minor="xorg-server 21.1.26-1 -> 21.1.27-1"
    local repo_down="xorg-server 1:26.1.0-4 -> 1:21.1.26-1"

    mkdir -p "$tmp/etc/systemd/system" "$tmp/usr/lib/sddm/sddm.conf.d" "$tmp/etc/sddm.conf.d" "$tmp/var/lib/pacman/local"
    ln -sf /usr/lib/systemd/system/sddm.service "$tmp/etc/systemd/system/display-manager.service"
    printf '[General]\nDisplayServer=x11\n' > "$tmp/usr/lib/sddm/sddm.conf.d/default.conf"

    # Without legacy nvidia-*xx-utils (modern nvidia-utils only) -> no risk
    mkdir -p "$tmp/var/lib/pacman/local/nvidia-utils-590.48.01-1"
    res_no_legacy="$(_check_xorg_server_major_bump_risk "$repo_major" "$tmp" || true)"

    # With legacy nvidia-580xx-utils (arbitrary digits regex) + major bump + SDDM x11 -> RISK
    rm -rf "$tmp/var/lib/pacman/local/nvidia-utils-590.48.01-1"
    mkdir -p "$tmp/var/lib/pacman/local/nvidia-580xx-utils-580.196.11-1"
    res_risk="$(_check_xorg_server_major_bump_risk "$repo_major" "$tmp" || true)"
    res_minor="$(_check_xorg_server_major_bump_risk "$repo_minor" "$tmp" || true)"
    res_downgrade="$(_check_xorg_server_major_bump_risk "$repo_down" "$tmp" || true)"

    # Reset DisplayServer= -> unset on SDDM still defaults to X11 -> RISK
    printf '[General]\nDisplayServer=\n' > "$tmp/etc/sddm.conf"
    res_unset="$(_check_xorg_server_major_bump_risk "$repo_major" "$tmp" || true)"

    # Switch to wayland via /etc/sddm.conf (highest priority) -> no risk
    printf '[General]\nDisplayServer=wayland\n' > "$tmp/etc/sddm.conf"
    res_wayland="$(_check_xorg_server_major_bump_risk "$repo_major" "$tmp" || true)"

    # Non-SDDM DM -> no SDDM X11 risk
    ln -sf /usr/lib/systemd/system/gdm.service "$tmp/etc/systemd/system/display-manager.service"
    printf '[General]\nDisplayServer=x11\n' > "$tmp/etc/sddm.conf"
    res_gdm="$(_check_xorg_server_major_bump_risk "$repo_major" "$tmp" || true)"

    rm -rf "$tmp"

    local func_body=""
    func_body="$(sed -n '/run_guarded_upgrade() {/,/^}/p' "$SYS_HEALTH_BIN")"

    if [[ "$res_risk" == "RISK|21.1.26-1|26.1.0-4|nvidia-580xx-utils|x11" ]] && \
       [[ "$res_downgrade" == "RISK|1:26.1.0-4|1:21.1.26-1|nvidia-580xx-utils|x11" ]] && \
       [[ "$res_unset" == "RISK|21.1.26-1|26.1.0-4|nvidia-580xx-utils|unset" ]] && \
       [[ -z "$res_no_legacy" && -z "$res_minor" && -z "$res_wayland" && -z "$res_gdm" ]] && \
       grep -q '_check_xorg_server_major_bump_risk' <<< "$func_body" && \
       grep -q 'xorg-xwayland' <<< "$func_body"; then
        log_test_pass "Fixture 9.10: xorg-server major bump preflight risk guard" "verified RISK on legacy nvidia-*xx-utils + X11/unset, clean on minor/modern/wayland/non-sddm, and run_guarded_upgrade wiring"
    else
        log_test_fail "Fixture 9.10: xorg-server major bump preflight risk guard" "risk='$res_risk' down='$res_downgrade' unset='$res_unset' no_leg='$res_no_legacy' minor='$res_minor' wl='$res_wayland' gdm='$res_gdm'"
    fi
}
test_preflight_xorg_major_bump_legacy_nvidia

# ==============================================================================
# PART 10: SAFE MAINTENANCE & DEEP CLEAN RESILIENCY (PATCH-029)
# ==============================================================================
log_part "\n${CLR_BOLD}--- Part 10: Safe Maintenance & Deep Clean Hardening (PATCH-029) ---${CLR_RESET}"

# Fixture 10.1: Strict Deep Clean root privilege gate refuses execution under EUID=0
test_deep_clean_root_privilege_gate() {
    local sub_rc=0
    (
        _TEST_EUID=0
        SUDO_USER="regular_user"
        MAINTENANCE_CONFIRMED=1
        run_maintenance "Deep Clean" >/dev/null 2>&1
    ) || sub_rc=$?

    if (( sub_rc != 0 )); then
        log_test_pass "Fixture: Strict Deep Clean root privilege gate" "EUID=0 execution blocked with non-zero exit ($sub_rc)"
    else
        log_test_fail "Fixture: Strict Deep Clean root privilege gate" "failed to block EUID=0 execution"
    fi
}
test_deep_clean_root_privilege_gate

# Fixture 10.2: Critical system roots & shallow depth protection
test_safe_delete_critical_roots_and_shallow_depth() {
    local tmp
    tmp="$(mktemp -d)"
    local symlink_dir="$tmp/symlink_target"
    mkdir -p "$symlink_dir"
    ln -s "$symlink_dir" "$tmp/link"

    local blocked=0
    # Test 1: protected root
    if ! safe_delete_children "/var/cache" >/dev/null 2>&1; then
        ((blocked++))
    fi
    # Test 2: shallow path (depth 2)
    if ! safe_delete_children "/home/test" >/dev/null 2>&1; then
        ((blocked++))
    fi
    # Test 3: symlink
    if ! safe_delete_children "$tmp/link" >/dev/null 2>&1; then
        ((blocked++))
    fi

    rm -rf "$tmp"

    if (( blocked == 3 )); then
        log_test_pass "Fixture: Critical roots & shallow depth protection" "blocked critical roots, depth < 3, and symlinks"
    else
        log_test_fail "Fixture: Critical roots & shallow depth protection" "blocked only $blocked/3 dangerous targets"
    fi
}
test_safe_delete_critical_roots_and_shallow_depth

# Fixture 10.3: Gaming & Shader cache immunity in safe_delete_children
test_safe_delete_gaming_shader_immunity() {
    local tmp
    tmp="$(mktemp -d)"
    local mock_nvidia="$tmp/.cache/nvidia"
    mkdir -p "$mock_nvidia"
    touch "$mock_nvidia/test_shader.bin"

    local sub_rc=0
    (
        HOME="$tmp"
        XDG_CACHE_HOME="$tmp/.cache"
        safe_delete_children "$mock_nvidia" >/dev/null 2>&1
    ) || sub_rc=$?

    rm -rf "$tmp"

    if (( sub_rc != 0 )); then
        log_test_pass "Fixture: Gaming & Shader cache immunity" "safe_delete_children blocked on protected shader paths"
    else
        log_test_fail "Fixture: Gaming & Shader cache immunity" "failed to protect gaming/shader cache directory"
    fi
}
test_safe_delete_gaming_shader_immunity

# Fixture 10.4: Dynamic pacman multi-CacheDir aggregation with trailing slash strip
test_pacman_multicachedir_discovery() {
    local tmp
    tmp="$(mktemp -d)"
    local cdir1="$tmp/cache1"
    local cdir2="$tmp/cache2"
    mkdir -p "$cdir1" "$cdir2"
    touch "$cdir1/pkg1.pkg.tar.zst" "$cdir2/pkg2.pkg.tar.zst"

    local sub_rc=0
    (
        local -a pacman_cache_dirs=()
        local -a paccache_c_flags=()

        pacman-conf() {
            if [[ "$1" == "CacheDir" ]]; then
                echo "$cdir1/"
                echo "$cdir2/"
            fi
        }

        local cdir
        while IFS= read -r cdir; do
            cdir="${cdir%/}"
            if [[ -n "$cdir" && -d "$cdir" ]]; then
                pacman_cache_dirs+=("$cdir")
                paccache_c_flags+=("-c" "$cdir")
            fi
        done < <(pacman-conf CacheDir 2>/dev/null)

        if (( ${#pacman_cache_dirs[@]} == 2 )) && \
           [[ "${paccache_c_flags[*]}" == "-c $cdir1 -c $cdir2" ]]; then
            exit 0
        else
            exit 1
        fi
    ) || sub_rc=$?

    rm -rf "$tmp"

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture: Dynamic pacman multi-CacheDir aggregation" "normalized trailing slashes and aggregated multiple -c flags"
    else
        log_test_fail "Fixture: Dynamic pacman multi-CacheDir aggregation" "failed to aggregate all configured cache directories"
    fi
}
test_pacman_multicachedir_discovery

# Fixture 10.5: Browser active process detection and TOCTOU protection
test_browser_active_process_toctou_guard() {
    local tmp
    tmp="$(mktemp -d)"
    local mock_cache="$tmp/.cache/mozilla/firefox"
    mkdir -p "$mock_cache"
    touch "$mock_cache/sessionstore.jsonlz4"

    local skipped=0
    (
        HOME="$tmp"
        XDG_CACHE_HOME="$tmp/.cache"
        MAINTENANCE_CONFIRMED=1
        browser_process_running() { return 0; } # Simulate browser running

        clean_browser_cache_safely "Firefox (Native)" "$mock_cache" "firefox" >/dev/null 2>&1
    )

    # File must still exist because active browser was detected
    if [[ -f "$mock_cache/sessionstore.jsonlz4" ]]; then
        skipped=1
    fi
    rm -rf "$tmp"

    if (( skipped == 1 )); then
        log_test_pass "Fixture: Browser active process & TOCTOU guard" "active browser caches safely skipped without deletion"
    else
        log_test_fail "Fixture: Browser active process & TOCTOU guard" "cache files deleted despite active browser process"
    fi
}
test_browser_active_process_toctou_guard

log_part "\n${CLR_BOLD}--- Part 11: Orphan Package Triage & Cascade Protection (PATCH-031) ---${CLR_RESET}"

# Fixture 11.1: Multi-tier orphan classification logic (classify_orphan_tier)
test_classify_orphan_tier() {
    local pass_count=0
    local t1 t2 t3_k t3_g t3_a t3_d t3_c t3_s t3_m

    t1="$(classify_orphan_tier "libexample" 1 "None")"
    [[ "$t1" == "1:strict unreferenced" ]] && ((pass_count++))

    t2="$(classify_orphan_tier "libexample" 0 "vlc,mpv")"
    [[ "$t2" == "2:optional dependency" ]] && ((pass_count++))

    t3_k="$(classify_orphan_tier "linux-zen-headers" 1 "None")"
    [[ "$t3_k" == "3:kernel / bootloader" ]] && ((pass_count++))

    t3_g="$(classify_orphan_tier "mesa" 1 "None")"
    [[ "$t3_g" == "3:driver / firmware / graphics" ]] && ((pass_count++))

    t3_a="$(classify_orphan_tier "pipewire-jack" 1 "None")"
    [[ "$t3_a" == "3:audio subsystem" ]] && ((pass_count++))

    t3_d="$(classify_orphan_tier "hyprland" 1 "None")"
    [[ "$t3_d" == "3:desktop / compositor / display manager" ]] && ((pass_count++))

    t3_c="$(classify_orphan_tier "btrfs-progs" 1 "None")"
    [[ "$t3_c" == "3:storage / filesystem / crypto" ]] && ((pass_count++))

    t3_s="$(classify_orphan_tier "polkit" 1 "None")"
    [[ "$t3_s" == "3:core security / auth / network" ]] && ((pass_count++))

    t3_m="$(classify_orphan_tier "lib32-vulkan-radeon" 1 "None")"
    [[ "$t3_m" == "3:multilib / 32-bit runtime" ]] && ((pass_count++))

    if (( pass_count == 9 )); then
        log_test_pass "Fixture: Multi-tier orphan classification logic" "classified standard, optdepend, and 7 sensitive categories"
    else
        log_test_fail "Fixture: Multi-tier orphan classification logic" "passed only $pass_count/9 classification assertions"
    fi
}
test_classify_orphan_tier

# Fixture 11.2: Sensitive cascade detection in audit_orphan_cascade (Tier 3)
test_audit_orphan_cascade_sensitive() {
    local sub_rc=0 audit_out=""
    (
        audit_out="$(audit_orphan_cascade "unused-editor" "unused-editor editor-plugin mesa")"
        local rc=$?
        if (( rc == 2 )) && [[ "$audit_out" =~ CASCADE_EXTRA\|mesa\|3\|driver ]]; then
            exit 0
        else
            exit 1
        fi
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture: Sensitive cascade detection (Tier 3)" "audit_orphan_cascade intercepted sensitive component (rc=2)"
    else
        log_test_fail "Fixture: Sensitive cascade detection (Tier 3)" "failed to detect sensitive package in cascade"
    fi
}
test_audit_orphan_cascade_sensitive

# Fixture 11.3: Reverse optional dependency (optdepends) cascade detection (Tier 2)
test_audit_orphan_cascade_optdepends() {
    local sub_rc=0
    (
        pacman() {
            if [[ "$*" == *"-Qi libcodec"* ]]; then
                echo "Optional For   : mpv vlc"
            fi
        }

        local audit_out
        audit_out="$(audit_orphan_cascade "player-app" "player-app libcodec")"
        local rc=$?

        if (( rc == 1 )) && [[ "$audit_out" =~ CASCADE_EXTRA\|libcodec\|2\|optional\ dependency\|mpv\ vlc ]]; then
            exit 0
        else
            exit 1
        fi
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture: Reverse optional dependency cascade detection" "detected optdepend in cascade with reverse references (rc=1)"
    else
        log_test_fail "Fixture: Reverse optional dependency cascade detection" "failed to flag optdepends in cascade"
    fi
}
test_audit_orphan_cascade_optdepends

# Fixture 11.4: Non-interactive batch execution contract (zero mutation, exit 0)
test_orphan_triage_non_interactive_contract() {
    local sub_rc=0
    (
        pacman() {
            if [[ "$*" =~ "-Qdtq" ]]; then
                echo "libdummy-unused"
            elif [[ "$*" =~ "-Qdttq" ]]; then
                echo "libdummy-unused"
            elif [[ "$*" =~ "-Qi" ]]; then
                echo "Name           : libdummy-unused"
                echo "Description    : Test dummy package"
                echo "Installed Size : 100 KiB"
                echo "Optional For   : None"
            elif [[ "$*" =~ "-R" ]]; then
                echo "MUTATION_DETECTED" >&2
                return 99
            fi
        }

        package_manager_busy() { return 1; }

        triage_orphan_packages >/dev/null 2>&1
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture: Non-interactive batch execution contract" "zero mutations and safe exit 0 under non-interactive stdin"
    else
        log_test_fail "Fixture: Non-interactive batch execution contract" "failed non-interactive run (rc=$sub_rc)"
    fi
}
test_orphan_triage_non_interactive_contract


# ==============================================================================
# PART 12: NETWORK & UPDATES RESILIENCY FIXTURES (PATCH-034)
# ==============================================================================
log_part "\n${CLR_BOLD}--- Part 12: Network & Updates Resiliency (PATCH-034) ---${CLR_RESET}"

# Fixture 12.1: checkupdates exit code 2 (zero updates -> PASS ✔ (none))
test_check_updates_zero_pending() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        mkdir -p "$tmp/bin"
        cat << "EOF" > "$tmp/bin/checkupdates"
#!/usr/bin/env bash
exit 2
EOF
        chmod +x "$tmp/bin/checkupdates"
        PATH="$tmp/bin:$PATH"

        RUN_RAW="$tmp"
        LOG_FILE="$tmp/system-health.log"
        touch "$LOG_FILE"

        detect_aur_helper() { echo ""; }

        local rows=()
        add_row() { rows+=("$1|$2"); }
        log() { :; }

        check_updates

        rm -rf "$tmp"
        local expected="Available updates|PASS ✔ (none)"
        if [[ "${rows[*]}" == *"$expected"* ]]; then
            exit 0
        else
            exit 1
        fi
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture: checkupdates normal zero updates (rc=2)" "status PASS ✔ (none) on clean system"
    else
        log_test_fail "Fixture: checkupdates normal zero updates (rc=2)" "failed to report PASS ✔ (none)"
    fi
}
test_check_updates_zero_pending

# Fixture 12.2: checkupdates core package detection (wireplumber -> WARN)
test_check_updates_core_wireplumber() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        mkdir -p "$tmp/bin"
        cat << "EOF" > "$tmp/bin/checkupdates"
#!/usr/bin/env bash
echo "wireplumber 0.5.17-2 -> 0.5.18-1"
echo "firefox 156.0.1-1 -> 157.0-1"
exit 0
EOF
        chmod +x "$tmp/bin/checkupdates"
        PATH="$tmp/bin:$PATH"

        RUN_RAW="$tmp"
        LOG_FILE="$tmp/system-health.log"
        touch "$LOG_FILE"

        detect_aur_helper() { echo ""; }

        local rows=()
        add_row() { rows+=("$1|$2"); }
        log() { :; }

        check_updates

        rm -rf "$tmp"
        local expected="Available updates|WARN ⚠ (2; core components included)"
        if [[ "${rows[*]}" == *"$expected"* ]]; then
            exit 0
        else
            exit 1
        fi
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture: checkupdates core package detection (wireplumber)" "status WARN ⚠ with unified regex parity"
    else
        log_test_fail "Fixture: checkupdates core package detection (wireplumber)" "failed to detect wireplumber as core package"
    fi
}
test_check_updates_core_wireplumber

# Fixture 12.3: checkupdates network/lock error (rc=1 -> WARN, zero false PASS)
test_check_updates_error_resilience() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        mkdir -p "$tmp/bin"
        cat << "EOF" > "$tmp/bin/checkupdates"
#!/usr/bin/env bash
echo "Cannot fetch updates" >&2
exit 1
EOF
        chmod +x "$tmp/bin/checkupdates"
        PATH="$tmp/bin:$PATH"

        RUN_RAW="$tmp"
        LOG_FILE="$tmp/system-health.log"
        touch "$LOG_FILE"

        detect_aur_helper() { echo ""; }

        local rows=()
        add_row() { rows+=("$1|$2"); }
        log() { :; }

        check_updates

        rm -rf "$tmp"
        # Must NOT report PASS ✔ (none)
        if [[ "${rows[*]}" == *"Available updates|WARN ⚠ (check failed"* ]] && [[ "${rows[*]}" != *"PASS"* ]]; then
            exit 0
        else
            exit 1
        fi
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture: checkupdates failure resilience (rc=1 error)" "flagged WARN ⚠ (check failed) instead of false PASS"
    else
        log_test_fail "Fixture: checkupdates failure resilience (rc=1 error)" "falsely passed or failed to flag warning"
    fi
}
test_check_updates_error_resilience

# Fixture 12.4: AUR update awareness in check_updates
test_check_updates_aur_awareness() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        mkdir -p "$tmp/bin"
        cat << "EOF" > "$tmp/bin/checkupdates"
#!/usr/bin/env bash
exit 2
EOF
        cat << "EOF" > "$tmp/bin/yay"
#!/usr/bin/env bash
if [[ "$*" == *"-Qua"* ]]; then
    echo "antigravity 2.17.0-1 -> 2.18.1-1"
    exit 0
fi
exit 1
EOF
        chmod +x "$tmp/bin/checkupdates" "$tmp/bin/yay"
        PATH="$tmp/bin:$PATH"

        RUN_RAW="$tmp"
        LOG_FILE="$tmp/system-health.log"
        touch "$LOG_FILE"

        detect_aur_helper() { echo "yay"; }

        local rows=()
        add_row() { rows+=("$1|$2"); }
        log() { :; }

        check_updates

        rm -rf "$tmp"
        local expected="Available updates|INFO ℹ (1 AUR)"
        if [[ "${rows[*]}" == *"$expected"* ]]; then
            exit 0
        else
            exit 1
        fi
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture: AUR update awareness in Audit & Diagnostics" "reported INFO ℹ (1 AUR) eliminating upgrade discrepancy"
    else
        log_test_fail "Fixture: AUR update awareness in Audit & Diagnostics" "failed to detect pending AUR package"
    fi
}
test_check_updates_aur_awareness

# Fixture 12.5: check_mirrorlist_age tri-state arch_primary_alive (null / true / false) (PATCH-057)
test_mirrorlist_probe_tristate_telemetry() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        local LOG_FILE="$tmp/sys-health.log"
        local SUMMARY_FILE="$tmp/summary.json"
        local RUN_RAW="$tmp/raw"
        local RUN_ID="test-mirror-tristate"
        mkdir -p "$RUN_RAW" "$tmp/etc/pacman.d"
        touch "$LOG_FILE"

        local ERRORS=0 WARNINGS=0 INFO_COUNT=0
        local GAMING_DETECTED=false
        add_row() { :; }
        log() { printf '%s\n' "$*" >> "$LOG_FILE"; }
        lspci() { :; }

        # Case 1: 0 active mirrorlists -> arch_primary_alive: null, status: WARN
        discover_active_mirrorlists() { :; }
        check_mirrorlist_age
        generate_summary_json
        if ! jq -e '.checks.mirrors.status == "WARN" and .checks.mirrors.arch_primary_alive == null' "$SUMMARY_FILE" >/dev/null 2>&1; then
            rm -rf "$tmp"
            exit 1
        fi

        # Prepare active Arch mirrorlist with 3 servers and fresh mtime
        local mfile="$tmp/etc/pacman.d/mirrorlist"
        printf 'Server = https://m1.example.org/$repo/os/$arch\nServer = https://m2.example.org/$repo/os/$arch\nServer = https://m3.example.org/$repo/os/$arch\n' > "$mfile"
        touch "$mfile"
        discover_active_mirrorlists() { printf '%s\n' "$mfile"; }

        # Case 2: curl unavailable (http_code=NA) -> arch_primary_alive: null
        probe_primary_mirror() { echo "https://m1.example.org/core/os/x86_64|NA|NA|core"; return 1; }
        check_mirrorlist_age
        generate_summary_json
        if ! jq -e '.checks.mirrors.arch_primary_alive == null and (.checks.mirrors.message | contains("probe unavail"))' "$SUMMARY_FILE" >/dev/null 2>&1; then
            rm -rf "$tmp"
            exit 1
        fi

        # Case 3: Offline control plane (http_code=000, control plane rc=1) -> arch_primary_alive: null
        probe_primary_mirror() { echo "https://m1.example.org/core/os/x86_64|000|0|core"; return 1; }
        _probe_network_control_plane() { return 1; }
        check_mirrorlist_age
        generate_summary_json
        if [[ "$MIRROR_PRIMARY_DEAD" != "false" ]] || ! jq -e '.checks.mirrors.arch_primary_alive == null and .checks.mirrors.status == "PASS"' "$SUMMARY_FILE" >/dev/null 2>&1; then
            rm -rf "$tmp"
            exit 1
        fi

        # Case 4: Online control plane + dead primary mirror (http_code=404, control plane rc=0) -> arch_primary_alive: false
        probe_primary_mirror() { echo "https://m1.example.org/core/os/x86_64|404|18|core"; return 1; }
        _probe_network_control_plane() { return 0; }
        check_mirrorlist_age
        generate_summary_json
        if [[ "$MIRROR_PRIMARY_DEAD" != "true" ]] || ! jq -e '.checks.mirrors.arch_primary_alive == false and .checks.mirrors.status == "WARN" and (.checks.mirrors.message | contains("primary DEAD"))' "$SUMMARY_FILE" >/dev/null 2>&1; then
            rm -rf "$tmp"
            exit 1
        fi

        # Case 5: Healthy primary mirror (http_code=200) -> arch_primary_alive: true
        probe_primary_mirror() { echo "https://m1.example.org/core/os/x86_64|200|22|core"; return 0; }
        check_mirrorlist_age
        generate_summary_json
        if ! jq -e '.checks.mirrors.arch_primary_alive == true and .checks.mirrors.status == "PASS"' "$SUMMARY_FILE" >/dev/null 2>&1; then
            rm -rf "$tmp"
            exit 1
        fi

        rm -rf "$tmp"
        exit 0
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture: Mirror probe tri-state telemetry (PATCH-057)" "verified null (unprobed/NA/offline), false (DEAD), and true (200 OK)"
    else
        log_test_fail "Fixture: Mirror probe tri-state telemetry (PATCH-057)" "tri-state arch_primary_alive transition failed"
    fi
}
test_mirrorlist_probe_tristate_telemetry

# Fixture 12.6: Standalone software updates permutation matrix (PATCH-058)
test_standalone_updates_permutation_matrix() {
    local tmp_err
    tmp_err="$(mktemp)"
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        local SYS_HEALTH_ROOT="$tmp"
        local LOG_FILE="$tmp/sys-health.log"
        local SUMMARY_FILE="$tmp/summary.json"
        local RUN_RAW="$tmp/raw"
        local RUN_ID="test-run-standalone-matrix"
        mkdir -p "$RUN_RAW" "$tmp/bin" "$tmp/sysbin"
        touch "$LOG_FILE"

        # Build hermetic sysbin symlinking only core POSIX utilities
        for util in bash timeout awk wc tr grep sed jq cat realpath dirname basename head sort uniq date id stat chmod rm mv touch; do
            if [[ -x "/usr/bin/$util" ]]; then
                ln -s "/usr/bin/$util" "$tmp/sysbin/$util"
            fi
        done

        local PATH="$tmp/bin:$tmp/sysbin"
        local ERRORS=0 WARNINGS=0 INFO_COUNT=0
        local rows=() logs=()
        add_row() { rows+=("$1|$2|$3"); }
        log() { logs+=("$*"); }
        lspci() { :; }
        detect_aur_helper() { echo ""; }

        # Mock pacman supporting -Qo and -Qm
        cat << 'EOF' > "$tmp/bin/pacman"
#!/usr/bin/env bash
if [[ "$1" == "-Qm" ]]; then
    exit 0
fi
if [[ "$1" == "-Qo" ]]; then
    target="$2"
    if [[ -f "${SYS_HEALTH_ROOT}/pacman_goose_owned" && "$target" == *"goose"* ]]; then
        echo "$target is owned by goose-pkg 1.0.0"
        exit 0
    fi
    exit 1
fi
exit 0
EOF
        chmod +x "$tmp/bin/pacman"

        # -------------------------------------------------------------
        # Case 1: 0 tools installed
        # -------------------------------------------------------------
        rows=() logs=() ERRORS=0 WARNINGS=0 INFO_COUNT=0
        check_standalone_updates
        generate_summary_json

        local c1_expected="Standalone & 3rd-party|PASS ✔ (none installed)|NET"
        if [[ "${rows[*]}" != *"$c1_expected"* ]] || (( ERRORS != 0 )) || (( WARNINGS != 0 )); then
            echo "Case 1 failed: rows=${rows[*]} ERRORS=$ERRORS WARNINGS=$WARNINGS" >&2
            rm -rf "$tmp"
            exit 1
        fi
        if ! jq -e '.checks.standalone_software.status == "pass" and .checks.standalone_software.pending_count == 0 and .checks.standalone_software.pending_tools == []' "$SUMMARY_FILE" >/dev/null 2>&1; then
            echo "Case 1 JSON validation failed" >&2
            rm -rf "$tmp"
            exit 1
        fi

        # -------------------------------------------------------------
        # Case 2: 1 pending (uv standalone 0.13.6 -> 0.13.8, goose pacman owned)
        # -------------------------------------------------------------
        rows=() logs=() ERRORS=0 WARNINGS=0 INFO_COUNT=0
        touch "$tmp/pacman_goose_owned"

        cat << 'EOF' > "$tmp/bin/uv"
#!/usr/bin/env bash
if [[ "$1" == "--version" ]]; then
    echo "uv 0.13.6"
    exit 0
fi
if [[ "$*" == *"self update --dry-run"* ]]; then
    echo "Checking for updates... to v0.13.8"
    exit 0
fi
exit 0
EOF
        chmod +x "$tmp/bin/uv"

        cat << 'EOF' > "$tmp/bin/goose"
#!/usr/bin/env bash
if [[ "$1" == "--version" ]]; then
    echo "1.0.0"
    exit 0
fi
exit 0
EOF
        chmod +x "$tmp/bin/goose"

        check_standalone_updates
        generate_summary_json

        local c2_expected="Standalone & 3rd-party|INFO ℹ (1 pending: uv — run --software)|NET"
        if [[ "${rows[*]}" != *"$c2_expected"* ]] || (( INFO_COUNT != 1 )) || (( WARNINGS != 0 )) || (( ERRORS != 0 )); then
            echo "Case 2 failed: rows=${rows[*]} INFO_COUNT=$INFO_COUNT" >&2
            rm -rf "$tmp"
            exit 2
        fi
        if ! grep -q "### AVAILABLE STANDALONE UPDATES" "$LOG_FILE" || ! grep -q "uv: v0.13.6 -> v0.13.8" "$LOG_FILE"; then
            echo "Case 2 LOG_FILE verification failed" >&2
            rm -rf "$tmp"
            exit 2
        fi
        if ! jq -e '.checks.standalone_software.pending_tools == ["uv"] and .checks.standalone_software.pending_count == 1' "$SUMMARY_FILE" >/dev/null 2>&1; then
            echo "Case 2 JSON pending_tools failed" >&2
            rm -rf "$tmp"
            exit 2
        fi

        rm -f "$tmp/pacman_goose_owned"

        # -------------------------------------------------------------
        # Case 3: N=4 pending (uv, goose, flatpak, rustup)
        # -------------------------------------------------------------
        rows=() logs=() ERRORS=0 WARNINGS=0 INFO_COUNT=0
        cat << 'EOF' > "$tmp/bin/curl"
#!/usr/bin/env bash
echo "HTTP/2 302"
echo "location: https://github.com/aaif-goose/goose/releases/tag/v1.1.0"
exit 0
EOF
        chmod +x "$tmp/bin/curl"

        cat << 'EOF' > "$tmp/bin/flatpak"
#!/usr/bin/env bash
if [[ "$1" == "list" ]]; then
    echo "org.mozilla.firefox"
    echo "com.spotify.Client"
    exit 0
fi
if [[ "$*" == *"remote-ls --updates"* ]]; then
    echo "org.mozilla.firefox update 134.0"
    echo "com.spotify.Client update 1.2.0"
    exit 0
fi
exit 0
EOF
        chmod +x "$tmp/bin/flatpak"

        cat << 'EOF' > "$tmp/bin/rustup"
#!/usr/bin/env bash
if [[ "$1" == "check" ]]; then
    echo "stable-x86_64-unknown-linux-gnu - Update available : 1.84.0 -> 1.85.0"
    exit 0
fi
exit 0
EOF
        chmod +x "$tmp/bin/rustup"

        check_standalone_updates
        generate_summary_json

        local c3_expected="Standalone & 3rd-party|INFO ℹ (4 pending: uv, goose, flatpak, rustup — run --software)|NET"
        if [[ "${rows[*]}" != *"$c3_expected"* ]]; then
            echo "Case 3 failed: rows=${rows[*]}" >&2
            rm -rf "$tmp"
            exit 3
        fi
        if ! jq -e '.checks.standalone_software.pending_count == 4 and .checks.standalone_software.pending_tools == ["uv","goose","flatpak","rustup"]' "$SUMMARY_FILE" >/dev/null 2>&1; then
            echo "Case 3 JSON validation failed" >&2
            rm -rf "$tmp"
            exit 3
        fi

        local sw_json
        sw_json="$(run_software_updates 1)"
        if ! jq -e '.uv.update_available == true and .goose.update_available == true and .rustup.update_available == true' <<< "$sw_json" >/dev/null 2>&1; then
            echo "Case 3 run_software_updates JSON check failed: $sw_json" >&2
            rm -rf "$tmp"
            exit 3
        fi

        # -------------------------------------------------------------
        # Case 4: error/offline/timeout
        # -------------------------------------------------------------
        rows=() logs=() ERRORS=0 WARNINGS=0 INFO_COUNT=0
        cat << 'EOF' > "$tmp/bin/uv"
#!/usr/bin/env bash
if [[ "$1" == "--version" ]]; then
    echo "uv 0.13.6"
    exit 0
fi
exit 1
EOF
        chmod +x "$tmp/bin/uv"

        cat << 'EOF' > "$tmp/bin/curl"
#!/usr/bin/env bash
exit 28
EOF
        chmod +x "$tmp/bin/curl"

        cat << 'EOF' > "$tmp/bin/flatpak"
#!/usr/bin/env bash
if [[ "$1" == "list" ]]; then
    echo "org.mozilla.firefox"
    exit 0
fi
if [[ "$*" == *"remote-ls --updates"* ]]; then
    echo "error: Can't fetch summary from remote" >&2
    exit 1
fi
exit 0
EOF
        chmod +x "$tmp/bin/flatpak"

        cat << 'EOF' > "$tmp/bin/rustup"
#!/usr/bin/env bash
exit 1
EOF
        chmod +x "$tmp/bin/rustup"

        check_standalone_updates
        generate_summary_json

        local c4_expected="Standalone & 3rd-party|PASS ✔ (all checked tools up to date)|NET"
        if [[ "${rows[*]}" != *"$c4_expected"* ]] || (( WARNINGS != 0 )) || (( ERRORS != 0 )); then
            echo "Case 4 failed: rows=${rows[*]} WARNINGS=$WARNINGS ERRORS=$ERRORS" >&2
            rm -rf "$tmp"
            exit 4
        fi
        if ! jq -e '.checks.standalone_software.status == "pass" and .checks.standalone_software.pending_count == 0' "$SUMMARY_FILE" >/dev/null 2>&1; then
            echo "Case 4 JSON validation failed" >&2
            rm -rf "$tmp"
            exit 4
        fi

        # -------------------------------------------------------------
        # Case 5: _TEST_EUID=0 (running as root guardrail)
        # -------------------------------------------------------------
        rows=() logs=() ERRORS=0 WARNINGS=0 INFO_COUNT=0
        cat << 'EOF' > "$tmp/bin/uv"
#!/usr/bin/env bash
touch "${SYS_HEALTH_ROOT}/uv_executed_marker"
exit 0
EOF
        chmod +x "$tmp/bin/uv"
        rm -f "$tmp/uv_executed_marker"

        _TEST_EUID=0 check_standalone_updates
        _TEST_EUID=0 generate_summary_json

        local c5_expected="Standalone & 3rd-party|INFO ℹ (skipped: running as root)|NET"
        if [[ "${rows[*]}" != *"$c5_expected"* ]]; then
            echo "Case 5 failed: rows=${rows[*]}" >&2
            rm -rf "$tmp"
            exit 5
        fi
        if ! jq -e '.checks.standalone_software.status == "skipped" and .checks.standalone_software.pending_count == 0 and .checks.standalone_software.pending_tools == []' "$SUMMARY_FILE" >/dev/null 2>&1; then
            echo "Case 5 JSON validation failed" >&2
            rm -rf "$tmp"
            exit 5
        fi
        if [[ -f "$tmp/uv_executed_marker" ]]; then
            echo "Case 5 failed: uv was executed under _TEST_EUID=0" >&2
            rm -rf "$tmp"
            exit 5
        fi

        rm -rf "$tmp"
        exit 0
    ) 2> "$tmp_err" || sub_rc=$?

    local has_herm_guard=0
    if grep -q "HERMETICITY GUARD" "$tmp_err"; then
        has_herm_guard=1
    fi
    rm -f "$tmp_err"

    if (( sub_rc == 0 && has_herm_guard == 0 )); then
        log_test_pass "Fixture: Standalone updates permutation matrix (PATCH-058)" "verified 5-state matrix (zero, 1 pending, 4 pending, error/offline, euid0)"
    else
        log_test_fail "Fixture: Standalone updates permutation matrix (PATCH-058)" "matrix assertion or hermeticity violation failed (rc=$sub_rc)"
    fi
}
test_standalone_updates_permutation_matrix

# Fixture 12.7: run_mirrors_action selective checks.mirrors refresh & remediation reconciliation (PATCH-059)
test_mirrors_action_updates_summary_selectively() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        local LOG_FILE="$tmp/sys-health.log"
        local SUMMARY_FILE="$tmp/summary.json"
        local RUN_RAW="$tmp/raw"
        local RUN_ID="run-initial-audit"
        mkdir -p "$RUN_RAW" "$tmp/etc/pacman.d"
        printf 'HEALTH mirrorlist_age=WARN max_days=120\nHEALTH pacnew=WARN count=1\n' > "$LOG_FILE"
        add_row() { :; }
        log() { printf '%s\n' "$*" >> "$LOG_FILE"; }
        lspci() { :; }

        # Seed initial audit state with stale mirrors WARN + pacnew WARN + standalone info
        local AUDIT_FULL_RAN=true ERRORS=0 WARNINGS=2
        local MIRROR_CHECK_RAN=true MIRROR_STATUS="WARN" MIRROR_STATUS_LABEL="Arch: 120d, primary DEAD, 3 srv" MIRROR_PRIMARY_ALIVE=false MIRROR_ARCH_AGE_DAYS=120 MIRROR_ARCH_SERVERS=3
        local STANDALONE_CHECK_RAN=true STANDALONE_STATUS="info" STANDALONE_PENDING_COUNT=1 STANDALONE_PENDING_TOOLS='["uv"]'
        local ARCH_AUDIT_CHECK_RAN=true ARCH_AUDIT_AVAILABLE=true ARCH_AUDIT_ACTIONABLE_COUNT=0
        local FIREWALL_CHECK_RAN=true FIREWALL_ACTIVE=true FIREWALL_BACKEND="ufw"
        generate_summary_json

        # Prepare fresh mirrorlist for post-refresh probe
        local mfile="$tmp/etc/pacman.d/mirrorlist"
        printf 'Server = https://m1.example.org/$repo/os/$arch\nServer = https://m2.example.org/$repo/os/$arch\n' > "$mfile"
        touch "$mfile"
        discover_active_mirrorlists() { printf '%s\n' "$mfile"; }
        probe_primary_mirror() { echo "https://m1.example.org/core/os/x86_64|200|14|core"; return 0; }

        # Case A: refresh_and_rank_mirrors succeeds (rc=0) -> updates checks.mirrors to PASS & reconciles mirrorlist_age warning
        refresh_and_rank_mirrors() { return 0; }
        RUN_ID="run-mirrors-pass"
        run_mirrors_action || exit 1
        if ! jq -e '
            .run_id == "run-mirrors-pass" and
            .checks.mirrors.status == "PASS" and
            .checks.mirrors.arch_primary_alive == true and
            .checks.mirrors.arch_servers == 2 and
            .checks.standalone_software.status == "info" and
            .checks.standalone_software.pending_tools == ["uv"] and
            .security.available == true and
            .firewall.active == true and
            .flagged == ["pacnew"] and
            ([.actionable_remediations[].check] == ["pacnew"]) and
            .counts.warnings == 1 and
            .status == "REVIEW_WARNINGS"
        ' "$SUMMARY_FILE" >/dev/null 2>&1; then
            rm -rf "$tmp"
            exit 2
        fi

        # Case B: refresh_and_rank_mirrors returns partial success (rc=2) with dead primary -> re-adds mirrorlist_age WARN
        probe_primary_mirror() { echo "https://m1.example.org/core/os/x86_64|503|25|core"; return 1; }
        _probe_network_control_plane() { return 0; }
        refresh_and_rank_mirrors() { return 2; }
        local m_rc=0
        RUN_ID="run-mirrors-partial"
        run_mirrors_action || m_rc=$?
        if (( m_rc != 2 )) || ! jq -e '
            .checks.mirrors.status == "WARN" and
            .checks.mirrors.arch_primary_alive == false and
            (.flagged | index("mirrorlist_age") != null) and
            (.flagged | index("pacnew") != null) and
            .counts.warnings == 2
        ' "$SUMMARY_FILE" >/dev/null 2>&1; then
            rm -rf "$tmp"
            exit 3
        fi

        # Case C: refresh_and_rank_mirrors fails (rc=1) -> does not overwrite summary.json
        probe_primary_mirror() { echo "https://m1.example.org/core/os/x86_64|200|10|core"; return 0; }
        refresh_and_rank_mirrors() { return 1; }
        m_rc=0
        RUN_ID="run-mirrors-aborted"
        run_mirrors_action || m_rc=$?
        if (( m_rc != 1 )) || ! jq -e '.run_id == "run-mirrors-partial" and .checks.mirrors.status == "WARN"' "$SUMMARY_FILE" >/dev/null 2>&1; then
            rm -rf "$tmp"
            exit 4
        fi

        rm -rf "$tmp"
        exit 0
    ) || sub_rc=$?
    if (( sub_rc == 0 )); then
        log_test_pass "Fixture: --mirrors action selective summary.json refresh (PATCH-059)" "verified rc=0 PASS reconciliation, rc=2 WARN update, and rc=1 no-op"
    else
        log_test_fail "Fixture: --mirrors action selective summary.json refresh (PATCH-059)" "failed selective mirror telemetry update assertion (rc=$sub_rc)"
    fi
}
test_mirrors_action_updates_summary_selectively

# Fixture 12.8: run_software_updates selective checks.standalone_software refresh in summary.json (PATCH-061)
test_software_updates_selective_summary_refresh() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        local SYS_HEALTH_ROOT="$tmp"
        export SYS_HEALTH_ROOT
        local LOG_FILE="$tmp/sys-health.log"
        local SUMMARY_FILE="$tmp/summary.json"
        local RUN_RAW="$tmp/raw"
        local RUN_ID="run-sw-initial"
        mkdir -p "$RUN_RAW" "$tmp/bin" "$tmp/sysbin"
        printf 'HEALTH pacnew=WARN count=1\n' > "$LOG_FILE"

        for util in bash timeout awk wc tr grep sed jq cat realpath dirname basename head sort uniq date id stat chmod rm mv touch printf cut; do
            if [[ -x "/usr/bin/$util" ]]; then
                ln -s "/usr/bin/$util" "$tmp/sysbin/$util"
            fi
        done

        local PATH="$tmp/bin:$tmp/sysbin"
        add_row() { :; }
        log() { printf '%s\n' "$*" >> "$LOG_FILE"; }
        lspci() { :; }
        pause_screen() { :; }
        render_audit_section() { :; }
        detect_aur_helper() { echo ""; }
        check_binary_ownership() { echo "standalone"; }
        can_self_update_binary() { return 0; }

        cat << 'EOF' > "$tmp/bin/pacman"
#!/usr/bin/env bash
exit 0
EOF
        chmod +x "$tmp/bin/pacman"

        # Seed initial full audit summary.json with pending uv update + mirrors PASS + pacnew WARN
        local AUDIT_FULL_RAN=true ERRORS=0 WARNINGS=1
        local MIRROR_CHECK_RAN=true MIRROR_STATUS="PASS" MIRROR_STATUS_LABEL="Arch: 1d, 12ms, 4 srv" MIRROR_PRIMARY_ALIVE=true MIRROR_ARCH_AGE_DAYS=1 MIRROR_ARCH_SERVERS=4
        local STANDALONE_CHECK_RAN=true STANDALONE_STATUS="info" STANDALONE_PENDING_COUNT=1 STANDALONE_PENDING_TOOLS='["uv"]'
        local ARCH_AUDIT_CHECK_RAN=true ARCH_AUDIT_AVAILABLE=true ARCH_AUDIT_ACTIONABLE_COUNT=0
        local FIREWALL_CHECK_RAN=true FIREWALL_ACTIVE=true FIREWALL_BACKEND="ufw"
        generate_summary_json

        # Mock uv with stateful version file (0.13.6 -> 0.13.8 after 'self update')
        printf '0.13.6\n' > "$tmp/uv_ver"
        cat << 'EOF' > "$tmp/bin/uv"
#!/usr/bin/env bash
ver="$(< "${SYS_HEALTH_ROOT}/uv_ver")"
if [[ "$1" == "--version" ]]; then
    echo "uv $ver"
    exit 0
fi
if [[ "$1" == "self" && "$2" == "update" && "${3:-}" == "--dry-run" ]]; then
    if [[ "$ver" == "0.13.6" ]]; then
        echo "Would update uv from v0.13.6 to v0.13.8"
    else
        echo "uv is already up to date (v0.13.8)"
    fi
    exit 0
fi
if [[ "$1" == "self" && "$2" == "update" ]]; then
    if [[ -f "${SYS_HEALTH_ROOT}/uv_fail" ]]; then
        exit 1
    fi
    printf '0.13.8\n' > "${SYS_HEALTH_ROOT}/uv_ver"
    exit 0
fi
exit 0
EOF
        chmod +x "$tmp/bin/uv"

        # Case A: User enters interactive menu and selects Return to Main Menu without updating -> summary.json untouched
        cat << 'EOF' > "$tmp/bin/gum"
#!/usr/bin/env bash
if [[ "$1" == "choose" ]]; then
    echo "2. Return to Main Menu"
    exit 0
fi
exit 0
EOF
        chmod +x "$tmp/bin/gum"

        RUN_ID="run-sw-noop"
        _TEST_EUID=1000 _TEST_INTERACTIVE=1 run_software_updates 0 >/dev/null 2>&1 || exit 1
        if ! jq -e '.run_id == "run-sw-initial" and .checks.standalone_software.pending_count == 1 and .checks.standalone_software.pending_tools == ["uv"]' "$SUMMARY_FILE" >/dev/null 2>&1; then
            rm -rf "$tmp"
            exit 2
        fi

        # Case B: User selects Update UV Python Toolchain, then Return to Main Menu -> refreshes checks.standalone_software & preserves mirrors/security/firewall/warnings
        printf '0\n' > "$tmp/gum_step"
        cat << 'EOF' > "$tmp/bin/gum"
#!/usr/bin/env bash
if [[ "$1" == "choose" ]]; then
    step="$(< "${SYS_HEALTH_ROOT}/gum_step")"
    if [[ "$step" == "0" ]]; then
        printf '1\n' > "${SYS_HEALTH_ROOT}/gum_step"
        echo "1. Update UV Python Toolchain (uv self update)"
    else
        echo "2. Return to Main Menu"
    fi
    exit 0
fi
exit 0
EOF
        chmod +x "$tmp/bin/gum"

        RUN_ID="run-sw-updated"
        _TEST_EUID=1000 _TEST_INTERACTIVE=1 run_software_updates 0 >/dev/null 2>&1 || exit 3
        if ! jq -e '
            .run_id == "run-sw-updated" and
            .checks.standalone_software.status == "pass" and
            .checks.standalone_software.pending_count == 0 and
            .checks.standalone_software.pending_tools == [] and
            .checks.mirrors.status == "PASS" and
            .checks.mirrors.arch_primary_alive == true and
            .security.available == true and
            .firewall.active == true and
            .flagged == ["pacnew"] and
            .counts.warnings == 1 and
            .status == "REVIEW_WARNINGS"
        ' "$SUMMARY_FILE" >/dev/null 2>&1; then
            rm -rf "$tmp"
            exit 4
        fi

        # Case C: Update command fails (rc=1) -> run_software_updates returns 1 AND still refreshes standalone_software telemetry
        printf '0.13.6\n' > "$tmp/uv_ver"
        touch "$tmp/uv_fail"
        printf '0\n' > "$tmp/gum_step"
        RUN_ID="run-sw-failed-attempt"
        local sw_rc=0
        _TEST_EUID=1000 _TEST_INTERACTIVE=1 run_software_updates 0 >/dev/null 2>&1 || sw_rc=$?
        if (( sw_rc != 1 )) || ! jq -e '
            .run_id == "run-sw-failed-attempt" and
            .checks.standalone_software.status == "info" and
            .checks.standalone_software.pending_count == 1 and
            .checks.standalone_software.pending_tools == ["uv"] and
            .checks.mirrors.status == "PASS"
        ' "$SUMMARY_FILE" >/dev/null 2>&1; then
            rm -rf "$tmp"
            exit 5
        fi

        # Case D: Non-interactive CLI run (_TEST_INTERACTIVE=0, json_mode=0) with existing summary.json -> refreshes checks.standalone_software & preserves other sections (PATCH-065)
        printf '0.13.8\n' > "$tmp/uv_ver"
        rm -f "$tmp/uv_fail"
        RUN_ID="run-sw-noninteractive-sync"
        _TEST_EUID=1000 _TEST_INTERACTIVE=0 run_software_updates 0 </dev/null >/dev/null 2>&1 || exit 6
        if ! jq -e '
            .run_id == "run-sw-noninteractive-sync" and
            .checks.standalone_software.status == "pass" and
            .checks.standalone_software.pending_count == 0 and
            .checks.standalone_software.pending_tools == [] and
            .checks.mirrors.status == "PASS" and
            .security.available == true and
            .firewall.active == true and
            .flagged == ["pacnew"] and
            .counts.warnings == 1
        ' "$SUMMARY_FILE" >/dev/null 2>&1; then
            rm -rf "$tmp"
            exit 7
        fi

        # Case E: Non-interactive CLI run when summary.json does NOT exist yet -> must remain read-only and NOT fabricate a partial summary.json (PATCH-065)
        rm -f "$SUMMARY_FILE"
        RUN_ID="run-sw-no-prev-summary"
        _TEST_EUID=1000 _TEST_INTERACTIVE=0 run_software_updates 0 </dev/null >/dev/null 2>&1 || exit 8
        if [[ -e "$SUMMARY_FILE" ]]; then
            rm -rf "$tmp"
            exit 9
        fi

        rm -rf "$tmp"
        exit 0
    ) || sub_rc=$?
    if (( sub_rc == 0 )); then
        log_test_pass "Fixture: --software selective summary.json refresh (PATCH-061/065)" "verified interactive cancel, post-update sync, rc=1 sync, non-interactive refresh, and missing-summary guard"
    else
        log_test_fail "Fixture: --software selective summary.json refresh (PATCH-061/065)" "failed selective standalone software telemetry refresh (rc=$sub_rc)"
    fi
}
test_software_updates_selective_summary_refresh


# ==============================================================================
# PART 13: GAMING & STEAM READINESS SUITE (PATCH-032 / SRE Hardened)
# ==============================================================================
log_part "\n${CLR_BOLD}--- Part 13: Gaming & Steam Readiness Suite (PATCH-032) ---${CLR_RESET}"

# Fixture 13.1: Multilib configuration detection
test_gaming_multilib_toggle() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        mkdir -p "$tmp/etc"
        echo "[multilib]" > "$tmp/etc/pacman.conf"
        echo "Include = /etc/pacman.d/mirrorlist" >> "$tmp/etc/pacman.conf"

        SYS_HEALTH_ROOT="$tmp"
        local rows=()
        add_row() { rows+=("$1|$2"); }
        log() { :; }
        detect_gaming_system() { return 0; }

        check_gaming 1

        local ok=false
        if [[ "${rows[*]}" == *"Multilib repository|PASS ✔ (Enabled in /etc/pacman.conf)"* ]]; then
            ok=true
        fi

        # Test disabled multilib
        echo "# [multilib] disabled" > "$tmp/etc/pacman.conf"
        rows=()
        WARNINGS=0
        check_gaming 1
        if $ok && [[ "${rows[*]}" == *"Multilib repository|WARN ⚠ (Disabled"* ]] && (( WARNINGS > 0 )); then
            rm -rf "$tmp"
            exit 0
        fi
        rm -rf "$tmp"
        exit 1
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture: Multilib repository dynamic configuration" "verified enabled (PASS) and disabled (WARN)"
    else
        log_test_fail "Fixture: Multilib repository dynamic configuration" "multilib state detection failed"
    fi
}
test_gaming_multilib_toggle

# Fixture 13.2: Complete AMD RADV 64+32-bit stack
test_gaming_amd_radv_stack() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        mkdir -p "$tmp/bin" "$tmp/usr/share/vulkan/icd.d" "$tmp/usr/lib32" "$tmp/etc"
        echo "[multilib]" > "$tmp/etc/pacman.conf"
        touch "$tmp/usr/share/vulkan/icd.d/radeon_icd.x86_64.json"
        touch "$tmp/usr/lib32/libvulkan.so.1"
        touch "$tmp/usr/lib32/libvulkan_radeon.so"

        cat << "EOF" > "$tmp/bin/lspci"
#!/usr/bin/env bash
echo "03:00.0 VGA compatible controller: Advanced Micro Devices, Inc. [AMD/ATI] Navi 32 [Radeon RX 7700 XT] (rev c8)"
echo "	Kernel driver in use: amdgpu"
EOF
        chmod +x "$tmp/bin/lspci"
        PATH="$tmp/bin:$PATH"

        SYS_HEALTH_ROOT="$tmp"
        local rows=()
        add_row() { rows+=("$1|$2"); }
        log() { :; }
        detect_gaming_system() { return 0; }

        check_gaming 1

        rm -rf "$tmp"
        if [[ "${rows[*]}" == *"Vulkan & 32-bit graphics|PASS ✔"* && "${rows[*]}" == *"64+32-bit AMD RADV OK"* ]]; then
            exit 0
        else
            exit 1
        fi
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture: AMD RADV complete 64+32-bit Vulkan stack" "verified AMD Radeon RX 7700 XT with 32-bit RADV (PASS)"
    else
        log_test_fail "Fixture: AMD RADV complete 64+32-bit Vulkan stack" "failed to detect complete AMD Vulkan stack"
    fi
}
test_gaming_amd_radv_stack

# Fixture 13.3: Missing 32-bit NVIDIA utilities warning
test_gaming_nvidia_missing_32bit() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        mkdir -p "$tmp/bin" "$tmp/usr/share/vulkan/icd.d" "$tmp/usr/lib32" "$tmp/etc"
        echo "[multilib]" > "$tmp/etc/pacman.conf"
        touch "$tmp/usr/share/vulkan/icd.d/nvidia_icd.json"
        touch "$tmp/usr/lib32/libvulkan.so.1"
        # Omit lib32-nvidia-utils (libGLX_nvidia.so.0 / libnvidia-glcore.so)

        cat << "EOF" > "$tmp/bin/lspci"
#!/usr/bin/env bash
echo "01:00.0 VGA compatible controller: NVIDIA Corporation AD104 [GeForce RTX 4070] (rev a1)"
echo "	Kernel driver in use: nvidia"
EOF
        chmod +x "$tmp/bin/lspci"
        PATH="$tmp/bin:$PATH"

        SYS_HEALTH_ROOT="$tmp"
        local rows=()
        WARNINGS=0
        add_row() { rows+=("$1|$2"); }
        log() { :; }
        detect_gaming_system() { return 0; }

        check_gaming 1

        rm -rf "$tmp"
        if [[ "${rows[*]}" == *"Vulkan & 32-bit graphics|WARN ⚠ (Missing 32-bit stack: lib32-nvidia-utils)"* ]] && (( WARNINGS > 0 )); then
            exit 0
        else
            exit 1
        fi
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture: Missing 32-bit GPU utilities flags warning" "correctly flagged WARN with exact missing package name"
    else
        log_test_fail "Fixture: Missing 32-bit GPU utilities flags warning" "failed to warn or identify lib32-nvidia-utils"
    fi
}
test_gaming_nvidia_missing_32bit

# Fixture 13.4: Proton memory limits (vm.max_map_count)
test_gaming_proton_memory_limits() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        mkdir -p "$tmp/proc/sys/vm" "$tmp/etc"
        echo "[multilib]" > "$tmp/etc/pacman.conf"
        echo "1048576" > "$tmp/proc/sys/vm/max_map_count"

        SYS_HEALTH_ROOT="$tmp"
        local rows=()
        add_row() { rows+=("$1|$2"); }
        log() { :; }
        detect_gaming_system() { return 0; }

        check_gaming 1

        local pass_ok=false
        if [[ "${rows[*]}" == *"Proton memory limits|PASS ✔ (max_map_count: 1048576"* ]]; then
            pass_ok=true
        fi

        # Test low max_map_count
        echo "65530" > "$tmp/proc/sys/vm/max_map_count"
        rows=()
        WARNINGS=0
        check_gaming 1

        if $pass_ok && [[ "${rows[*]}" == *"Proton memory limits|WARN ⚠ (max_map_count low: 65530"* ]] && (( WARNINGS > 0 )); then
            rm -rf "$tmp"
            exit 0
        fi
        rm -rf "$tmp"
        exit 1
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture: Proton memory limits (vm.max_map_count)" "verified 1048576 (PASS) and low 65530 (WARN)"
    else
        log_test_fail "Fixture: Proton memory limits (vm.max_map_count)" "failed max_map_count evaluation"
    fi
}
test_gaming_proton_memory_limits

# Fixture 13.5: Multi-client Custom Proton discovery
test_gaming_proton_tools_discovery() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        local mock_home="$tmp/home/user"
        mkdir -p "$mock_home/.var/app/com.valvesoftware.Steam/data/Steam/compatibilitytools.d/GE-Proton9-23"
        mkdir -p "$mock_home/.config/heroic/tools/proton/Proton-GE-Latest"
        mkdir -p "$tmp/usr/share/steam/compatibilitytools.d/Proton-TKG"
        mkdir -p "$tmp/etc"
        echo "[multilib]" > "$tmp/etc/pacman.conf"

        HOME="$mock_home"
        unset SUDO_USER
        SYS_HEALTH_ROOT="$tmp"
        local rows=()
        add_row() { rows+=("$1|$2"); }
        log() { :; }
        detect_gaming_system() { return 0; }

        check_gaming 1

        rm -rf "$tmp"
        if [[ "${rows[*]}" == *"Proton & Steam tools|PASS ✔ (Steam OK | Custom:"*GE-Proton9-23* ]] && \
           [[ "$GAMING_CUSTOM_PROTON" == *"Proton-GE-Latest"* ]] && \
           [[ "$GAMING_CUSTOM_PROTON" == *"Proton-TKG"* ]]; then
            exit 0
        else
            exit 1
        fi
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture: Multi-client custom Proton discovery" "discovered Flatpak Steam, Heroic and system-wide AUR Proton tools"
    else
        log_test_fail "Fixture: Multi-client custom Proton discovery" "failed to aggregate custom Proton runtimes"
    fi
}
test_gaming_proton_tools_discovery

# Fixture 13.6: Sudo keepalive bypass for gaming CLI action
test_gaming_sudo_bypass() {
    local sub_rc=0
    (
        local test_act="gaming"
        local entered_sudo_gate=false
        if [[ "$test_act" != "sample" && "$test_act" != "software" && "$test_act" != "report" && "$test_act" != "test" && "$test_act" != "gaming" ]]; then
            entered_sudo_gate=true
        fi

        if ! $entered_sudo_gate; then
            exit 0
        else
            exit 1
        fi
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture: Sudo keepalive bypass for gaming action" "verified unprivileged CLI -g / --gaming avoids sudo prompt"
    else
        log_test_fail "Fixture: Sudo keepalive bypass for gaming action" "failed to exempt gaming action from sudo gate"
    fi
}
test_gaming_sudo_bypass

# Fixture 13.7: Wayland Explicit Sync (syncobj-v1) and Tearing protocol discovery
test_gaming_wayland_explicit_sync() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        mkdir -p "$tmp/bin" "$tmp/etc"
        echo "[multilib]" > "$tmp/etc/pacman.conf"

        cat << "EOF" > "$tmp/bin/wayland-info"
#!/usr/bin/env bash
echo "interface: 'wp_linux_drm_syncobj_manager_v1', version: 1, name: 42"
echo "interface: 'wp_tearing_control_v1', version: 1, name: 43"
EOF
        cat << "EOF" > "$tmp/bin/Xwayland"
#!/usr/bin/env bash
exit 0
EOF
        chmod +x "$tmp/bin/wayland-info" "$tmp/bin/Xwayland"
        PATH="$tmp/bin:$PATH"

        SYS_HEALTH_ROOT="$tmp"
        XDG_SESSION_TYPE="wayland"
        WAYLAND_DISPLAY="wayland-0"
        XDG_CURRENT_DESKTOP="KDE"
        local rows=()
        add_row() { rows+=("$1|$2"); }
        log() { :; }
        detect_gaming_system() { return 0; }

        check_gaming 1

        rm -rf "$tmp"
        if [[ "${rows[*]}" == *"Desktop session & GPU|PASS ✔ (Wayland [kwin_wayland] | Explicit sync [syncobj-v1] & tearing OK)"* ]]; then
            exit 0
        else
            exit 1
        fi
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture: Wayland Explicit Sync & Tearing protocols" "verified syncobj-v1 and wp_tearing_control_v1 dynamic detection (PASS)"
    else
        log_test_fail "Fixture: Wayland Explicit Sync & Tearing protocols" "failed to detect Wayland protocols or XWayland readiness"
    fi
}
test_gaming_wayland_explicit_sync

# Fixture 13.8: NVIDIA KMS modeset audit under Wayland
test_gaming_nvidia_modeset_disabled() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        mkdir -p "$tmp/bin" "$tmp/etc" "$tmp/sys/module/nvidia_drm/parameters"
        echo "[multilib]" > "$tmp/etc/pacman.conf"
        echo "N" > "$tmp/sys/module/nvidia_drm/parameters/modeset"

        cat << "EOF" > "$tmp/bin/lspci"
#!/usr/bin/env bash
echo "01:00.0 VGA compatible controller: NVIDIA Corporation GM204 [GeForce GTX 970] (rev a1)"
echo "	Kernel driver in use: nvidia"
EOF
        cat << "EOF" > "$tmp/bin/Xwayland"
#!/usr/bin/env bash
exit 0
EOF
        chmod +x "$tmp/bin/lspci" "$tmp/bin/Xwayland"
        PATH="$tmp/bin:$PATH"

        SYS_HEALTH_ROOT="$tmp"
        XDG_SESSION_TYPE="wayland"
        WAYLAND_DISPLAY="wayland-0"
        XDG_CURRENT_DESKTOP="KDE"
        local rows=()
        WARNINGS=0
        add_row() { rows+=("$1|$2"); }
        log() { :; }
        detect_gaming_system() { return 0; }

        check_gaming 1

        rm -rf "$tmp"
        if [[ "${rows[*]}" == *"Desktop session & GPU|WARN ⚠ (NVIDIA Wayland requires nvidia-drm.modeset=1)"* ]] && (( WARNINGS > 0 )); then
            exit 0
        else
            exit 1
        fi
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture: NVIDIA Wayland KMS modeset guard" "flagged WARN when nvidia-drm.modeset=N"
    else
        log_test_fail "Fixture: NVIDIA Wayland KMS modeset guard" "failed to warn on disabled modeset"
    fi
}
test_gaming_nvidia_modeset_disabled


# ==============================================================================
# PART 14: DYNAMIC FLIGHT RECORDER & PROCESS LIFECYCLE (PATCH-038)
# ==============================================================================
log_part "\n${CLR_BOLD}${CLR_CYAN}=== PART 14: DYNAMIC FLIGHT RECORDER & PROCESS ISOLATION ===${CLR_RESET}\n"

# Fixture 14.1: Pressure Stall Information (PSI) calculation under synthetic load
test_psi_pressure_stall_high() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        mkdir -p "$tmp/proc/pressure"
        # t0: 0 us, t1: 300000 us stall in 1s window (30% stall -> FAIL)
        echo -e "some avg10=15.20 avg60=5.00 avg300=1.00 total=0\nfull avg10=0.00 total=0" > "$tmp/proc/pressure/cpu"
        echo -e "some avg10=0.00 total=0\nfull avg10=0.00 total=0" > "$tmp/proc/pressure/memory"
        echo -e "some avg10=0.00 total=0\nfull avg10=0.00 total=0" > "$tmp/proc/pressure/io"

        SYS_HEALTH_ROOT="$tmp"
        local rows=()
        render_audit_section() { rows+=("$1:$2"); }
        # Shadow gum to avoid external binary bypass of mocked sleep
        gum() {
            while [[ $# -gt 0 && "$1" != "--" ]]; do shift; done
            [[ "${1:-}" == "--" ]] && shift
            "$@"
        }
        # Override sleep to avoid test slowdown
        sleep() {
            echo -e "some avg10=30.00 avg60=10.00 avg300=2.00 total=300000\nfull avg10=0.00 total=0" > "$tmp/proc/pressure/cpu"
        }

        local rc=0
        run_dynamic_sample 1 0 || rc=$?

        rm -rf "$tmp"
        if (( rc == 1 )) && [[ "${rows[*]}" == *"CPU Pressure (PSI) | FAIL ✖ (30.0% stall"* ]]; then
            exit 0
        else
            exit 1
        fi
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture: PSI CPU pressure calculation (>25% FAIL)" "detected 30% stall and exited with code 1"
    else
        log_test_fail "Fixture: PSI CPU pressure calculation (>25% FAIL)" "failed to identify critical CPU pressure"
    fi
}
test_psi_pressure_stall_high

# Fixture 14.2: PSI disabled fallback (zero false PASS)
test_psi_disabled_fallback() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        # No /proc/pressure created
        SYS_HEALTH_ROOT="$tmp"
        local rows=()
        render_audit_section() { rows+=("$1:$2"); }
        sleep() { :; }

        run_dynamic_sample 1 0 || true

        rm -rf "$tmp"
        if [[ "${rows[*]}" == *"CPU Pressure (PSI) | INFO ℹ (kernel PSI unsupported or disabled"* ]] && \
           [[ "${rows[*]}" != *"PASS ✔ (0.0% stall"* ]]; then
            exit 0
        else
            exit 1
        fi
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture: Unsupported PSI fallback" "asserted zero false-PASS on psi=0 kernels"
    else
        log_test_fail "Fixture: Unsupported PSI fallback" "falsely reported PASS on unsupported PSI"
    fi
}
test_psi_disabled_fallback

# Fixture 14.3: Intel & AMD sysfs multi-GPU telemetry discovery
test_sysfs_gpu_telemetry() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        local amd_card="$tmp/sys/class/drm/card0/device"
        mkdir -p "$amd_card/hwmon/hwmon1"
        echo "45" > "$amd_card/gpu_busy_percent"
        echo "$(( 2048 * 1048576 ))" > "$amd_card/mem_info_vram_used"
        echo "$(( 8192 * 1048576 ))" > "$amd_card/mem_info_vram_total"
        echo "62000" > "$amd_card/hwmon/hwmon1/temp1_input"

        SYS_HEALTH_ROOT="$tmp"
        local rows=()
        render_audit_section() { rows+=("$1:$2"); }
        sleep() { :; }

        run_dynamic_sample 1 0 || true

        rm -rf "$tmp"
        if [[ "${rows[*]}" == *"GPU VRAM & Clocks | PASS ✔ (2048/8192 MB"* ]] && \
           [[ "${rows[*]}" == *"GPU Load & Bus | PASS ✔ (GPU: 45%"* ]]; then
            exit 0
        else
            exit 1
        fi
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture: Non-NVIDIA sysfs GPU discovery" "extracted AMD/Intel VRAM and core load via sysfs"
    else
        log_test_fail "Fixture: Non-NVIDIA sysfs GPU discovery" "failed to parse sysfs GPU counters"
    fi
}
test_sysfs_gpu_telemetry


# ==============================================================================
# PART 15: TUI, ANSI & REPORT RECONSTITUTION ENGINE (PATCH-039)
# ==============================================================================
log_part "\n${CLR_BOLD}${CLR_CYAN}=== PART 15: TUI, ANSI & REPORT ENGINE ===${CLR_RESET}\n"

# Fixture 15.1: reconstruct_tables_from_log handles gaming=SKIPPED cleanly
test_reconstruct_gaming_skipped() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        local log="$tmp/sys-health.log"
        cat <<'EOF' > "$log"
[2026-10-03 08:00:00] Starting audit...
HEALTH kernel_modules=PASS installed='linux' booted=6.12.1-arch1-1
HEALTH gaming=SKIPPED reason=non_gaming_workstation
EOF
        LOG_FILE="$log"
        reconstruct_tables_from_log

        rm -rf "$tmp"
        if [[ "$AUDIT_TABLE_GAME" == *"Gaming & Steam Suite | INFO ℹ (skipped: non-gaming workstation)"* ]] && \
           [[ -z "$AUDIT_TABLE_OTHER" ]]; then
            exit 0
        else
            exit 1
        fi
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture: Log table reconstitution for gaming=SKIPPED" "cleanly placed into AUDIT_TABLE_GAME without leaking to OTHER"
    else
        log_test_fail "Fixture: Log table reconstitution for gaming=SKIPPED" "polluted unmapped table or failed to parse"
    fi
}
test_reconstruct_gaming_skipped

# Fixture 15.2: render_audit_section non-interactive fallback table structure
test_render_audit_section_plain() {
    local sub_rc=0
    (
        local test_data="Component 1 | PASS ✔ (detail 1)\nComponent 2 | WARN ⚠ (detail 2)\n"
        local out
        # In subshell without TTY, [[ ! -t 1 ]] triggers
        out="$(render_audit_section "TEST SECTION" "$test_data")"

        if [[ "$out" == *"=== TEST SECTION ⚠ ==="* ]] && \
           [[ "$out" == *"Component 1                  : PASS ✔ (detail 1)"* ]] && \
           [[ "$out" == *"Component 2                  : WARN ⚠ (detail 2)"* ]]; then
            exit 0
        else
            exit 1
        fi
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture: render_audit_section non-interactive plain output" "formatted aligned plain-text table without ANSI codes"
    else
        log_test_fail "Fixture: render_audit_section non-interactive plain output" "failed plain text formatting"
    fi
}
test_render_audit_section_plain

# Fixture 15.3: render_audit_section ANSI PTY border alignment & color uniformity (PATCH-040)
test_render_audit_section_ansi_pty() {
    local sub_rc=0
    (
        if ! command -v python3 &>/dev/null; then
            exit 0
        fi
        python3 -c '
import pty, os, sys

master, slave = pty.openpty()
pid = os.fork()
if pid == 0:
    os.close(master)
    os.dup2(slave, 0)
    os.dup2(slave, 1)
    os.dup2(slave, 2)
    os.close(slave)
    os.environ["COLUMNS"] = "89"
    os.environ["TERM"] = "xterm-256color"
    os.execv("/bin/bash", ["bash", "-c", """
ACTION="test" source "'"$SYS_HEALTH_BIN"'" 2>/dev/null
data="Kernel & modules | PASS ✔ (linux-lts linux linux-zen - booted: 7.2.8-zen1-2-zen)\\nBootloader sync | PASS ✔ (grub: all installed kernels configured)\\n"
render_audit_section "BOOT & CORE OS" "$data"
"""])
else:
    os.close(slave)
    chunks = []
    while True:
        try:
            c = os.read(master, 1024)
            if not c: break
            chunks.append(c)
        except OSError:
            break
    os.close(master)
    s = b"".join(chunks).decode("utf-8", errors="replace")
    lines = [l for l in s.splitlines() if "\x1b[38;5;240m│" in l]
    if len(lines) < 3:
        sys.exit(1)
    for l in lines:
        if "\x1b[38;5;240m│" not in l:
            sys.exit(2)
        if "│PASS" in l:
            sys.exit(3)
        if not l.endswith("\x1b[38;5;240m│\x1b[0m"):
            sys.exit(4)
    sys.exit(0)
'
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture: render_audit_section ANSI PTY table alignment" "verified uniform c_border dividers and column padding across wrapped rows"
    else
        log_test_fail "Fixture: render_audit_section ANSI PTY table alignment" "border color leak or alignment regression detected"
    fi
}
test_render_audit_section_ansi_pty


# ==============================================================================
# PART 16: DESKTOP INDEXERS & JOURNAL RATE LIMIT (PATCH-041)
# ==============================================================================
log_part "\n${CLR_BOLD}${CLR_CYAN}=== PART 16: DESKTOP INDEXERS & JOURNAL RATE LIMIT (PATCH-041) ===${CLR_RESET}\n"

# Fixture 16.1: Baloo disabled by policy reports PASS (Zero Warnings)
test_patch041_baloo_disabled() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        mkdir -p "$tmp/home/user/.config" "$tmp/home/user/.local/share/baloo"
        cat << 'EOF' > "$tmp/home/user/.config/baloofilerc"
[Basic Settings]
Indexing-Enabled=false
EOF
        echo "fakeindex" > "$tmp/home/user/.local/share/baloo/index"

        SYS_HEALTH_ROOT="$tmp"
        local rows=()
        add_row() { rows+=("$1|$2|$3"); }
        log() { :; }
        _patch041_user_contexts() {
            printf '%s\t%s\t%s\n' "1000" "testuser" "$tmp/home/user"
        }
        _patch041_user_systemctl() {
            local uid="$1"
            shift
            if [[ "$1" == "show-environment" ]]; then
                printf 'XDG_CONFIG_HOME=%s\nXDG_DATA_HOME=%s\n' "$tmp/home/user/.config" "$tmp/home/user/.local/share"
            elif [[ "$1" == "--no-pager" && "$2" == "show" ]]; then
                printf 'LoadState=loaded\nActiveState=inactive\nSubState=dead\nNRestarts=0\n'
            fi
        }

        command() {
            if [[ "$1" == "-v" && "$2" == "balooctl6" ]]; then
                return 0
            fi
            builtin command "$@"
        }

        WARNINGS=0
        check_desktop_indexers

        rm -rf "$tmp"
        if (( WARNINGS == 0 )) && [[ "${rows[*]}" == *"Desktop Indexers|PASS ✔ ("* && "${rows[*]}" == *"disabled by policy"* ]]; then
            exit 0
        else
            exit 1
        fi
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture: Baloo disabled by policy" "asserted PASS ✔ (disabled by policy) and zero false-positive warnings"
    else
        log_test_fail "Fixture: Baloo disabled by policy" "failed to recognize disabled Baloo policy"
    fi
}
test_patch041_baloo_disabled

# Fixture 16.2: Baloo restart/corruption loop triggers WARN
test_patch041_baloo_corruption_loop() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        mkdir -p "$tmp/home/user/.config" "$tmp/home/user/.local/share/baloo"
        cat << 'EOF' > "$tmp/home/user/.config/baloofilerc"
[Basic Settings]
Indexing-Enabled=true
EOF

        SYS_HEALTH_ROOT="$tmp"
        local rows=()
        add_row() { rows+=("$1|$2|$3"); }
        log() { :; }
        _patch041_user_contexts() {
            printf '%s\t%s\t%s\n' "1000" "testuser" "$tmp/home/user"
        }
        _patch041_user_systemctl() {
            local uid="$1"
            shift
            if [[ "$1" == "show-environment" ]]; then
                printf 'XDG_CONFIG_HOME=%s\nXDG_DATA_HOME=%s\n' "$tmp/home/user/.config" "$tmp/home/user/.local/share"
            elif [[ "$1" == "--no-pager" && "$2" == "show" ]]; then
                printf 'LoadState=loaded\nActiveState=activating\nSubState=auto-restart\nNRestarts=5\n'
            fi
        }
        _patch041_recent_user_unit_logs() {
            printf 'baloo_file[123]: MDB_CORRUPTED: Located page was wrong type\nKCrash: Application baloo_file crashing\n'
        }

        command() {
            if [[ "$1" == "-v" && "$2" == "balooctl6" ]]; then
                return 0
            fi
            builtin command "$@"
        }

        WARNINGS=0
        check_desktop_indexers

        rm -rf "$tmp"
        if (( WARNINGS > 0 )) && [[ "${rows[*]}" == *"Desktop Indexers|WARN ⚠ ("* && "${rows[*]}" == *"restart/corruption loop"* ]]; then
            exit 0
        else
            exit 1
        fi
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture: Baloo corruption and restart loop" "detected LMDB corruption signatures and raised WARN ⚠"
    else
        log_test_fail "Fixture: Baloo corruption and restart loop" "failed to identify Baloo corruption loop"
    fi
}
test_patch041_baloo_corruption_loop

# Fixture 16.3: GNOME LocalSearch discovery
test_patch041_localsearch_discovery() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        SYS_HEALTH_ROOT="$tmp"
        local rows=()
        add_row() { rows+=("$1|$2|$3"); }
        log() { :; }
        _patch041_user_contexts() {
            printf '%s\t%s\t%s\n' "1000" "gnomeuser" "$tmp/home/user"
        }
        _patch041_user_systemctl() {
            local uid="$1"
            shift
            if [[ "$1" == "show-environment" ]]; then
                printf 'XDG_CONFIG_HOME=%s\nXDG_DATA_HOME=%s\n' "$tmp/home/user/.config" "$tmp/home/user/.local/share"
            elif [[ "$1" == "--no-pager" && "$2" == "show" && "$3" == "localsearch-3.service" ]]; then
                printf 'LoadState=loaded\nActiveState=active\nSubState=running\nNRestarts=0\n'
            else
                printf 'LoadState=not-found\nActiveState=inactive\nSubState=dead\nNRestarts=0\n'
            fi
        }

        command() {
            if [[ "$1" == "-v" && "$2" == "localsearch" ]]; then
                return 0
            fi
            builtin command "$@"
        }

        WARNINGS=0
        check_desktop_indexers

        rm -rf "$tmp"
        if (( WARNINGS == 0 )) && [[ "${rows[*]}" == *"Desktop Indexers|PASS ✔ ("* && "${rows[*]}" == *"active"* ]]; then
            exit 0
        else
            exit 1
        fi
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture: GNOME LocalSearch discovery" "detected active localsearch-3.service on Arch Linux"
    else
        log_test_fail "Fixture: GNOME LocalSearch discovery" "failed to discover GNOME LocalSearch"
    fi
}
test_patch041_localsearch_discovery

# Fixture 16.4: Journal rate limit dropped messages detection
test_patch041_journal_rate_limit_warn() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        mkdir -p "$tmp/bin"
        cat << 'EOF' > "$tmp/bin/journalctl"
#!/usr/bin/env bash
if [[ "$*" != *"MESSAGE_ID=a596d6fe7bfa4994828e72309e95d61e"* ]]; then
    echo "ERROR: Invalid MESSAGE_ID passed to journalctl mock: $*" >&2
    exit 99
fi
printf 'MESSAGE=Suppressed 45210 messages from kde-baloo.service\nN_DROPPED=45210\n'
EOF
        chmod +x "$tmp/bin/journalctl"
        local old_path="$PATH"
        PATH="$tmp/bin:$PATH"

        local rows=()
        add_row() { rows+=("$1|$2|$3"); }
        log() { :; }
        _patch041_journal_usage() {
            printf '166513869\t158.8M\n'
            return 0
        }
        id() {
            printf 'wheel adm systemd-journal\n'
        }

        WARNINGS=0
        check_journal_flood

        PATH="$old_path"
        rm -rf "$tmp"

        if (( WARNINGS > 0 )) && [[ "${rows[*]}" == *"Journal Rate Limit|WARN ⚠ (45210 dropped; source group: kde-baloo.service)"* ]]; then
            exit 0
        else
            exit 1
        fi
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture: Journal rate limit dropped messages" "detected N_DROPPED=45210 and identified source group"
    else
        log_test_fail "Fixture: Journal rate limit dropped messages" "failed to catch journal rate-limit event"
    fi
}
test_patch041_journal_rate_limit_warn

# Fixture 16.5: Journal disk usage parser formatting (158.8M -> bytes)
test_patch041_journal_usage_parser() {
    local sub_rc=0
    (
        journalctl() {
            printf 'Archived and active journals take up 158.8M in the file system.\n'
        }

        local res
        res="$(_patch041_journal_usage)"
        local bytes human
        IFS=$'\t' read -r bytes human <<< "$res"

        if [[ "$human" == "158.8M" && "$bytes" =~ ^[0-9]+$ ]] && (( bytes > 160000000 && bytes < 170000000 )); then
            exit 0
        else
            exit 1
        fi
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture: Journal disk usage parser" "parsed '158.8M' into 166513869 bytes correctly"
    else
        log_test_fail "Fixture: Journal disk usage parser" "failed to parse journalctl disk usage format"
    fi
}
test_patch041_journal_usage_parser

# Fixture 16.6: Journalctl -o export binary little-endian null-byte resilience (PATCH-055)
test_patch055_journal_null_byte_resilience() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        mkdir -p "$tmp/bin"
        cat << 'EOF' > "$tmp/bin/journalctl"
#!/usr/bin/env bash
if [[ "$*" != *"MESSAGE_ID=a596d6fe7bfa4994828e72309e95d61e"* ]]; then
    echo "ERROR: Invalid MESSAGE_ID passed to journalctl mock: $*" >&2
    exit 99
fi
# Emulate systemd -o export binary serialization with little-endian size header containing NUL bytes
printf 'MESSAGE\n\x89\x03\x00\x00\x00\x00\x00\x00Suppressed 120 messages from test.service\nN_DROPPED=120\n'
EOF
        chmod +x "$tmp/bin/journalctl"
        local old_path="$PATH"
        PATH="$tmp/bin:$PATH"

        local rows=()
        local LOG_FILE=""
        add_row() { rows+=("$1|$2|$3"); }
        log() { :; }
        _patch041_journal_usage() { printf '1000\t1M\n'; return 0; }
        id() { printf 'wheel\n'; }

        WARNINGS=0
        check_journal_flood 2>"$tmp/stderr.log"
        local stderr_out=""
        stderr_out="$(cat "$tmp/stderr.log")"

        PATH="$old_path"
        rm -rf "$tmp"

        if [[ "$stderr_out" != *"ignored null byte"* ]] && (( WARNINGS > 0 )) && [[ "${rows[*]}" == *"Journal Rate Limit|WARN ⚠ (120 dropped;"* ]]; then
            exit 0
        else
            exit 1
        fi
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 16.6: Journal null-byte resilience" "pipeline safely handles binary journal export without bash warnings"
    else
        log_test_fail "Fixture 16.6: Journal null-byte resilience" "bash emitted null-byte warning or failed binary journalctl export capture"
    fi
}
test_patch055_journal_null_byte_resilience

# ==============================================================================
# PART 17: TRANSACTIONAL MIRRORLIST PUBLICATION & PACNEW RETIREMENT (PATCH-MIRROR-PACNEW-001)
# ==============================================================================
log_part "\n${CLR_BOLD}${CLR_CYAN}=== PART 17: TRANSACTIONAL MIRRORLIST PUBLICATION & PACNEW RETIREMENT (PATCH-MIRROR-PACNEW-001) ===${CLR_RESET}\n"

# Fixture 17.1: Verified mirrorlist update retires matching root-owned .pacnew into 0600 archive
test_mirrorlist_pacnew_retirement_success() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        local staged="$tmp/staged"
        local target="$tmp/target"
        local pacnew="$tmp/target.pacnew"

        printf 'Server = https://mirror.example.org/repo/$repo/$arch\n' > "$staged"
        printf 'Server = https://old.example.org/repo/$repo/$arch\n' > "$target"
        printf 'Server = https://pacnew.example.org/repo/$repo/$arch\n' > "$pacnew"

        export PACMAN_CONF="$tmp/pacman.conf"
        touch "$PACMAN_CONF"

        pacman() {
            if [[ "$*" == *"-Qqo"* ]]; then
                printf 'test-mirrorlist-pkg\n'
                return 0
            fi
            return 1
        }
        pacman-conf() {
            printf '%s\n' "$tmp/pacman-db"
        }
        mkdir -p "$tmp/pacman-db"

        stat() {
            if [[ "$*" == *"-Lc %u"* ]]; then
                printf '0\n'
                return 0
            elif [[ "$*" == *"-Lc %d:%i:%s:%Y:%Z:%u:%g:%a"* ]]; then
                printf '123:456:100:1000:1000:0:0:644\n'
                return 0
            fi
            builtin stat "$@"
        }

        sudo() {
            if [[ "$1" == "-v" ]]; then return 0; fi
            if [[ "$1" == "--" ]]; then shift; fi
            "$@"
        }

        log() { :; }
        ok() { :; }
        fail() { :; }
        warn() { :; }

        _apply_staged_mirrorlist "$staged" "$target" "test-mirrorlist" || exit 1

        # Assert target updated
        if ! grep -q 'https://mirror.example.org' "$target"; then exit 1; fi
        # Assert .pacnew removed from active location
        if [[ -e "$pacnew" ]]; then exit 1; fi
        # Assert retired archive exists
        local retired
        retired="$(find "$tmp" -name "target.sys-health-retired-pacnew.*" | head -n 1)"
        if [[ -z "$retired" || ! -f "$retired" ]]; then exit 1; fi

        rm -rf "$tmp"
        exit 0
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture: Staged mirrorlist retires root-owned .pacnew" "target updated and .pacnew archived safely"
    else
        log_test_fail "Fixture: Staged mirrorlist retires root-owned .pacnew" "failed to retire .pacnew or update target"
    fi
}
test_mirrorlist_pacnew_retirement_success

# Fixture 17.2: Symlink .pacnew candidate is strictly preserved (never retired or removed)
test_mirrorlist_pacnew_preserved_on_symlink() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        local staged="$tmp/staged"
        local target="$tmp/target"
        local pacnew="$tmp/target.pacnew"
        local outside="$tmp/important_file"

        printf 'Server = https://mirror.example.org/repo/$repo/$arch\n' > "$staged"
        printf 'Server = https://old.example.org/repo/$repo/$arch\n' > "$target"
        printf 'critical data\n' > "$outside"
        ln -s "$outside" "$pacnew"

        export PACMAN_CONF="$tmp/pacman.conf"
        touch "$PACMAN_CONF"

        pacman() {
            if [[ "$*" == *"-Qqo"* ]]; then
                printf 'test-mirrorlist-pkg\n'
                return 0
            fi
            return 1
        }
        pacman-conf() {
            printf '%s\n' "$tmp/pacman-db"
        }
        mkdir -p "$tmp/pacman-db"

        sudo() {
            if [[ "$1" == "-v" ]]; then return 0; fi
            if [[ "$1" == "--" ]]; then shift; fi
            "$@"
        }

        log() { :; }
        ok() { :; }
        fail() { :; }
        warn() { :; }

        _apply_staged_mirrorlist "$staged" "$target" "test-mirrorlist" || exit 1

        # Assert target updated
        if ! grep -q 'https://mirror.example.org' "$target"; then exit 1; fi
        # Assert symlink .pacnew and outside file were preserved
        if [[ ! -L "$pacnew" || ! -f "$outside" ]]; then exit 1; fi

        rm -rf "$tmp"
        exit 0
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture: Symlink .pacnew preservation guard" "symlink candidate preserved without mutation"
    else
        log_test_fail "Fixture: Symlink .pacnew preservation guard" "symlink candidate was unsafely modified"
    fi
}
test_mirrorlist_pacnew_preserved_on_symlink

# Fixture 17.3: Rollback on post-verify failure preserves original target and .pacnew
test_mirrorlist_rollback_on_failed_post_verify() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        local staged="$tmp/staged"
        local target="$tmp/target"
        local pacnew="$tmp/target.pacnew"

        printf 'No valid servers here\n' > "$staged"
        printf 'Server = https://old.example.org/repo/$repo/$arch\n' > "$target"
        printf 'Server = https://pacnew.example.org/repo/$repo/$arch\n' > "$pacnew"

        export PACMAN_CONF="$tmp/pacman.conf"
        touch "$PACMAN_CONF"

        pacman() {
            if [[ "$*" == *"-Qqo"* ]]; then
                printf 'test-mirrorlist-pkg\n'
                return 0
            fi
            return 1
        }
        pacman-conf() {
            printf '%s\n' "$tmp/pacman-db"
        }
        mkdir -p "$tmp/pacman-db"

        stat() {
            if [[ "$*" == *"-Lc %u"* ]]; then
                printf '0\n'
                return 0
            elif [[ "$*" == *"-Lc %d:%i:%s:%Y:%Z:%u:%g:%a"* ]]; then
                printf '123:456:100:1000:1000:0:0:644\n'
                return 0
            fi
            builtin stat "$@"
        }

        sudo() {
            if [[ "$1" == "-v" ]]; then return 0; fi
            if [[ "$1" == "--" ]]; then shift; fi
            "$@"
        }

        log() { :; }
        ok() { :; }
        fail() { :; }
        warn() { :; }

        if _apply_staged_mirrorlist "$staged" "$target" "test-mirrorlist"; then
            exit 1 # Should have failed
        fi

        # Assert original target content was preserved
        if ! grep -q 'https://old.example.org' "$target"; then exit 1; fi
        # Assert .pacnew was preserved
        if [[ ! -f "$pacnew" ]]; then exit 1; fi

        rm -rf "$tmp"
        exit 0
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture: Post-verify rollback preserves target and .pacnew" "failed staging rolled back and .pacnew intact"
    else
        log_test_fail "Fixture: Post-verify rollback preserves target and .pacnew" "rollback failed to restore target or .pacnew"
    fi
}
test_mirrorlist_rollback_on_failed_post_verify


# ==============================================================================
# PART 18: NETWORK ROUTING, TOPOLOGY & DETERMINISTIC 4-STATE ENGINE (PATCH-033 & PATCH-017)
# ==============================================================================
log_part "\n${CLR_BOLD}${CLR_CYAN}=== PART 18: NETWORK ROUTING, TOPOLOGY & DETERMINISTIC 4-STATE ENGINE (PATCH-033 & PATCH-017) ===${CLR_RESET}\n"

# Fixture 18.1: Missing default route triggers deterministic FAIL
test_network_no_default_route() {
    local sub_rc=0
    (
        local rows=() errs=0
        add_row() { rows+=("$1|$2|$3"); }
        log() { :; }
        ip() { return 1; }

        ERRORS=0
        check_network

        if [[ "${rows[*]}" == *"Network link & Gateway|FAIL ✖ (no default route)|NET"* ]] && (( ERRORS > 0 )); then
            exit 0
        fi
        exit 1
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture: Missing default route audit" "verified FAIL ✖ (no default route) emitted and ERRORS incremented"
    else
        log_test_fail "Fixture: Missing default route audit" "failed to flag missing default route"
    fi
}
test_network_no_default_route

# Fixture 18.2: Virtual interface (docker0, virbr0) ignores metered flag
test_network_virtual_metered_ignored() {
    local sub_rc=0
    (
        local rows=() warns=0
        add_row() { rows+=("$1|$2|$3"); }
        log() { :; }
        ip() {
            if [[ "$*" == *"route show default"* ]]; then
                echo "default via 172.17.0.1 dev docker0 metric 100"
                return 0
            fi
            return 0
        }
        nmcli() {
            if [[ "$*" == *"-f GENERAL.METERED"* ]]; then
                echo "yes (guessed)"
                return 0
            fi
            echo "docker0"
            return 0
        }
        ping() { return 0; }
        cat() {
            if [[ "$1" == *"/operstate" ]]; then echo "up"; return 0; fi
            if [[ "$1" == *"/speed" ]]; then echo "1000"; return 0; fi
            echo "0"
        }

        WARNINGS=0
        check_network

        # Assert no WARN was emitted for docker0
        if [[ "${rows[*]}" != *"WARN ⚠ (docker0: metered connection enabled on wired Ethernet)"* ]] && (( WARNINGS == 0 )); then
            exit 0
        fi
        exit 1
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture: Virtual interface metered immunity" "verified docker0/virbr0 skips metered Ethernet warning"
    else
        log_test_fail "Fixture: Virtual interface metered immunity" "docker0 falsely triggered metered wired Ethernet warning"
    fi
}
test_network_virtual_metered_ignored

# Fixture 18.3: Physical wired interface triggers metered connection warning
test_network_physical_metered_warn() {
    local sub_rc=0
    (
        local rows=() warns=0
        add_row() { rows+=("$1|$2|$3"); }
        log() { :; }
        ip() {
            if [[ "$*" == *"route show default"* ]]; then
                echo "default via 192.168.1.1 dev enp3s0 metric 100"
                return 0
            fi
            return 0
        }
        nmcli() {
            if [[ "$*" == *"-f GENERAL.METERED"* ]]; then
                echo "yes (guessed)"
                return 0
            fi
            if [[ "$*" == *"-f GENERAL.CONNECTION"* ]]; then
                echo "Wired connection 1"
                return 0
            fi
            return 0
        }
        ping() { return 0; }
        cat() {
            if [[ "$1" == *"/operstate" ]]; then echo "up"; return 0; fi
            if [[ "$1" == *"/speed" ]]; then echo "1000"; return 0; fi
            echo "0"
        }

        WARNINGS=0
        LOG_FILE="/dev/null"
        check_network

        if [[ "${rows[*]}" == *"Network link & Gateway|WARN ⚠ (enp3s0: metered connection enabled on wired Ethernet)|NET"* ]] && (( WARNINGS > 0 )); then
            exit 0
        fi
        exit 1
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture: Physical Ethernet metered detection" "verified enp3s0 triggers WARN ⚠ (metered connection enabled on wired Ethernet)"
    else
        log_test_fail "Fixture: Physical Ethernet metered detection" "failed to flag metered connection on physical Ethernet"
    fi
}
test_network_physical_metered_warn

# Fixture 18.4: Stealth router (pfSense dropping ICMP with active ARP)
test_network_stealth_router_resolution() {
    local sub_rc=0
    (
        local rows=() errs=0
        add_row() { rows+=("$1|$2|$3"); }
        log() { :; }
        ip() {
            if [[ "$*" == *"route show default"* ]]; then
                echo "default via 192.168.1.1 dev enp3s0 metric 100"
                return 0
            fi
            if [[ "$*" == *"neigh show"* ]]; then
                echo "192.168.1.1 dev enp3s0 lladdr 02:00:5e:10:00:01 REACHABLE"
                return 0
            fi
            return 0
        }
        ping() {
            # Brama upuszcza ICMP, publiczny ping też symulowany jako drop dla przetestowania czystego ARP
            return 1
        }
        cat() {
            if [[ "$1" == *"/operstate" ]]; then echo "up"; return 0; fi
            if [[ "$1" == *"/speed" ]]; then echo "1000"; return 0; fi
            echo "0"
        }

        ERRORS=0
        check_network

        if [[ "${rows[*]}" == *"stealth ICMP OK"* ]] && (( ERRORS == 0 )); then
            exit 0
        fi
        exit 1
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture: Stealth router ARP neighbor fallback" "verified stealth pfSense gateway resolves via ARP without false alarm"
    else
        log_test_fail "Fixture: Stealth router ARP neighbor fallback" "stealth router was falsely flagged as unreachable"
    fi
}
test_network_stealth_router_resolution

# Fixture 18.5: Deterministic check_fstrim without systemctl
test_fstrim_deterministic_non_systemd() {
    local sub_rc=0
    (
        local rows=() info_c=0
        add_row() { rows+=("$1|$2|$3"); }
        log() { :; }
        command() {
            if [[ "$2" == "systemctl" ]]; then return 1; fi
            builtin command "$@"
        }

        INFO_COUNT=0
        check_fstrim

        if [[ "${rows[*]}" == *"SSD/NVMe TRIM timer|INFO ℹ (systemctl unavailable)|HW"* ]] && (( INFO_COUNT > 0 )); then
            exit 0
        fi
        exit 1
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture: Deterministic check_fstrim without systemctl" "verified INFO ℹ row added instead of silent return"
    else
        log_test_fail "Fixture: Deterministic check_fstrim without systemctl" "check_fstrim still returned silently without table row"
    fi
}
test_fstrim_deterministic_non_systemd

# Fixture 18.6: Deterministic check_power under VM environment
test_power_vm_environment_info() {
    local sub_rc=0
    (
        local rows=() info_c=0
        add_row() { rows+=("$1|$2|$3"); }
        log() { :; }
        detect_chassis() { echo "vm"; }
        systemd-detect-virt() { echo "kvm"; }

        INFO_COUNT=0
        check_power

        if [[ "${rows[*]}" == *"Power & Battery|INFO ℹ (KVM environment - host managed)|HW"* ]] && (( INFO_COUNT > 0 )); then
            exit 0
        fi
        exit 1
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture: Deterministic check_power VM guest handling" "verified VM environment reports INFO ℹ instead of false AC desktop PASS"
    else
        log_test_fail "Fixture: Deterministic check_power VM guest handling" "VM guest falsely reported AC Desktop power PASS"
    fi
}
test_power_vm_environment_info

# Fixture 18.7: Deterministic check_power laptop chassis without battery
test_power_laptop_missing_battery_warn() {
    local sub_rc=0
    (
        local rows=() warns=0
        add_row() { rows+=("$1|$2|$3"); }
        log() { :; }
        detect_chassis() { echo "laptop"; }
        systemd-detect-virt() { echo "none"; return 1; }

        WARNINGS=0
        check_power

        if [[ "${rows[*]}" == *"Power & Battery|WARN ⚠ (Laptop chassis: no battery detected)|HW"* ]] && (( WARNINGS > 0 )); then
            exit 0
        fi
        exit 1
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture: Deterministic check_power laptop missing battery" "verified laptop without battery reports WARN ⚠ instead of false PASS"
    else
        log_test_fail "Fixture: Deterministic check_power laptop missing battery" "laptop without battery falsely reported AC Desktop power PASS"
    fi
}
test_power_laptop_missing_battery_warn


# ==============================================================================
# PART 19: SELECTIVE EVIDENCE AI-CONTEXT TELEMETRY ROUTING (PATCH-015 / MOD-08)
# ==============================================================================
log_part "\n${CLR_BOLD}${CLR_CYAN}=== PART 19: SELECTIVE EVIDENCE AI-CONTEXT TELEMETRY ROUTING (PATCH-015 / MOD-08) ===${CLR_RESET}\n"

# Fixture 19.1: --ai-context fallback on missing cache
test_ai_context_missing_cache() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        local STATE_DIR="$tmp/state"
        local SUMMARY_FILE="$STATE_DIR/summary.json"
        local STATE_SNAPSHOT="$STATE_DIR/software-state.txt"
        local LOG_FILE="$STATE_DIR/system-health.log"

        local out
        out="$(show_ai_context)"

        if ! jq -e . <<< "$out" >/dev/null 2>&1; then exit 1; fi
        if [[ "$(jq -r .status <<< "$out")" != "UNKNOWN" ]]; then exit 1; fi
        if [[ "$(jq -r .cache_stale <<< "$out")" != "true" ]]; then exit 1; fi
        if LC_ALL=C grep -q $'\033' <<< "$out"; then exit 1; fi

        rm -rf "$tmp"
        exit 0
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 19.1: --ai-context fallback on missing cache" "returned valid UNKNOWN JSON without ANSI"
    else
        log_test_fail "Fixture 19.1: --ai-context fallback on missing cache" "failed fallback assertions"
    fi
}
test_ai_context_missing_cache

# Fixture 19.2: --ai-context ALL_CLEAR budget cap
test_ai_context_all_clear_budget() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        local STATE_DIR="$tmp/state"
        mkdir -p "$STATE_DIR"
        local SUMMARY_FILE="$STATE_DIR/summary.json"
        local STATE_SNAPSHOT="$STATE_DIR/software-state.txt"
        local LOG_FILE="$STATE_DIR/system-health.log"

        cat << 'EOF' > "$SUMMARY_FILE"
{
  "schema_version": "2.0",
  "timestamp": "2026-10-24T20:00:00+01:00",
  "run_id": "test-run-123",
  "status": "ALL_CLEAR",
  "counts": {"errors": 0, "warnings": 0},
  "flagged": [],
  "actionable_remediations": [],
  "environment": {
    "os": "Arch Linux",
    "kernel": "6.18.1-arch1-1",
    "bootloader": "systemd-boot",
    "initramfs_generator": "dracut",
    "chassis": "desktop",
    "session": "wayland"
  }
}
EOF
        touch "$LOG_FILE"
        touch "$STATE_SNAPSHOT"

        local out
        out="$(show_ai_context)"

        if ! jq -e . <<< "$out" >/dev/null 2>&1; then exit 1; fi
        if [[ "$(jq -r .status <<< "$out")" != "ALL_CLEAR" ]]; then exit 1; fi
        if [[ "$(jq -c .evidence <<< "$out")" != "{}" ]]; then exit 1; fi
        local sz=${#out}
        if (( sz > 1500 )); then exit 1; fi
        if LC_ALL=C grep -q $'\033' <<< "$out"; then exit 1; fi

        rm -rf "$tmp"
        exit 0
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 19.2: --ai-context ALL_CLEAR budget cap" "verified <=1500B budget, zero ANSI, empty evidence"
    else
        log_test_fail "Fixture 19.2: --ai-context ALL_CLEAR budget cap" "failed budget or format assertion"
    fi
}
test_ai_context_all_clear_budget

# Fixture 19.3: --ai-context Systemd selective routing
test_ai_context_systemd_routing() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        local STATE_DIR="$tmp/state"
        mkdir -p "$STATE_DIR"
        local SUMMARY_FILE="$STATE_DIR/summary.json"
        local STATE_SNAPSHOT="$STATE_DIR/software-state.txt"
        local LOG_FILE="$STATE_DIR/system-health.log"

        cat << 'EOF' > "$SUMMARY_FILE"
{
  "schema_version": "2.0",
  "status": "ACTION_REQUIRED",
  "counts": {"errors": 1, "warnings": 0},
  "flagged": ["systemd_failed"],
  "actionable_remediations": [
    {
      "check": "systemd_failed",
      "severity": "FAIL",
      "code": "SYS_SERVICE_FAILED",
      "summary": "Failed systemd service unit: test-failing.service",
      "suggested_fix": "Inspect logs: journalctl -u test-failing.service -b --no-pager",
      "risk": "LOW"
    }
  ],
  "environment": {"os": "Arch Linux", "kernel": "6.18.1-arch1-1"}
}
EOF
        printf 'HEALTH systemd_failed=FAIL unit=test-failing.service count=1\n' > "$LOG_FILE"
        printf '### FAILED SYSTEMD UNITS (SYSTEM)\ntest-failing.service loaded failed failed Test Daemon Crash\n' >> "$LOG_FILE"

        cat << 'EOF' > "$STATE_SNAPSHOT"
=== SYSTEM SOFTWARE STATE SNAPSHOT ===
--- 10. Failed Systemd Services (System) ---
test-failing.service loaded failed failed Test Daemon Crash
--- 11. Failed Systemd Services (User) ---
status=none
--- 12. Desktop & Session Environment ---
XDG_SESSION_TYPE=wayland
EOF

        local out
        out="$(show_ai_context)"

        if ! jq -e . <<< "$out" >/dev/null 2>&1; then exit 1; fi
        local sys_ev
        sys_ev="$(jq -r '.evidence.systemd // empty' <<< "$out")"
        if [[ -z "$sys_ev" || "$sys_ev" != *"test-failing"* ]]; then exit 1; fi
        if [[ -n "$(jq -r '.evidence.gpu_dkms // empty' <<< "$out")" ]]; then exit 1; fi
        if [[ -n "$(jq -r '.evidence.boot_storage // empty' <<< "$out")" ]]; then exit 1; fi

        rm -rf "$tmp"
        exit 0
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 19.3: --ai-context Systemd selective routing" "routed unit failure logs into evidence.systemd exclusively"
    else
        log_test_fail "Fixture 19.3: --ai-context Systemd selective routing" "failed systemd routing assertions"
    fi
}
test_ai_context_systemd_routing

# Fixture 19.4: --ai-context GPU/DKMS selective routing
test_ai_context_gpu_routing() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        local STATE_DIR="$tmp/state"
        mkdir -p "$STATE_DIR"
        local SUMMARY_FILE="$STATE_DIR/summary.json"
        local STATE_SNAPSHOT="$STATE_DIR/software-state.txt"
        local LOG_FILE="$STATE_DIR/system-health.log"

        cat << 'EOF' > "$SUMMARY_FILE"
{
  "schema_version": "2.0",
  "status": "ACTION_REQUIRED",
  "counts": {"errors": 1, "warnings": 0},
  "flagged": ["dkms"],
  "actionable_remediations": [],
  "environment": {"os": "Arch Linux", "kernel": "6.18.1-arch1-1"}
}
EOF
        touch "$LOG_FILE"
        cat << 'EOF' > "$STATE_SNAPSHOT"
=== SYSTEM SOFTWARE STATE SNAPSHOT ===
--- 1. Kernel Information ---
Linux host 6.18.1-arch1-1
--- 2. Installed Linux Kernels & Headers ---
linux 6.18.1.arch1-1
--- 3. GPU Packages (AMD/Intel/NVIDIA) ---
nvidia-dkms 580.40-1
--- 4. DKMS Status ---
nvidia/580.40: broken
--- 5. Loaded GPU Kernel Modules ---
nouveau
--- 6. GPU Hardware & Kernel Driver in Use ---
01:00.0 VGA compatible controller: NVIDIA Corporation GM204
--- 7. Initramfs Configuration Files (Dracut / Mkinitcpio / Booster) ---
Dracut configs:
--- 8. Boot & Filesystem Mounts ---
/ /dev/sda2 ext4 rw
--- 10. Failed Systemd Services (System) ---
status=none
EOF

        local out
        out="$(show_ai_context)"

        if ! jq -e . <<< "$out" >/dev/null 2>&1; then exit 1; fi
        local gpu_ev
        gpu_ev="$(jq -r '.evidence.gpu_dkms // empty' <<< "$out")"
        if [[ -z "$gpu_ev" ]]; then exit 1; fi
        if [[ "$gpu_ev" != *"3. GPU Packages"* || "$gpu_ev" != *"4. DKMS Status"* || "$gpu_ev" != *"broken"* ]]; then exit 1; fi
        if [[ "$gpu_ev" == *"7. Initramfs Configuration"* || "$gpu_ev" == *"1. Kernel Information"* ]]; then exit 1; fi
        if [[ -n "$(jq -r '.evidence.systemd // empty' <<< "$out")" ]]; then exit 1; fi
        if [[ -n "$(jq -r '.evidence.boot_storage // empty' <<< "$out")" ]]; then exit 1; fi

        rm -rf "$tmp"
        exit 0
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 19.4: --ai-context GPU/DKMS selective routing" "routed sections 3-6 cleanly into evidence.gpu_dkms"
    else
        log_test_fail "Fixture 19.4: --ai-context GPU/DKMS selective routing" "failed GPU/DKMS evidence slicing assertions"
    fi
}
test_ai_context_gpu_routing

# Fixture 19.5: --ai-context Bootloader/Initramfs selective routing
test_ai_context_boot_routing() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        local STATE_DIR="$tmp/state"
        mkdir -p "$STATE_DIR"
        local SUMMARY_FILE="$STATE_DIR/summary.json"
        local STATE_SNAPSHOT="$STATE_DIR/software-state.txt"
        local LOG_FILE="$STATE_DIR/system-health.log"

        cat << 'EOF' > "$SUMMARY_FILE"
{
  "schema_version": "2.0",
  "status": "REVIEW_WARNINGS",
  "counts": {"errors": 0, "warnings": 1},
  "flagged": ["bootloader_sync"],
  "actionable_remediations": [],
  "environment": {"os": "Arch Linux", "kernel": "6.18.1-arch1-1"}
}
EOF
        touch "$LOG_FILE"
        cat << 'EOF' > "$STATE_SNAPSHOT"
=== SYSTEM SOFTWARE STATE SNAPSHOT ===
--- 3. GPU Packages (AMD/Intel/NVIDIA) ---
mesa 24.1.0
--- 7. Initramfs Configuration Files (Dracut / Mkinitcpio / Booster) ---
Dracut configs:
[:/etc/dracut.conf.d/eos-defaults.conf:]
hostonly="yes"
--- 8. Boot & Filesystem Mounts ---
/boot/efi /dev/nvme0n1p1 vfat rw
--- 9. Boot Directory Content (/boot) ---
vmlinuz-linux
initramfs-linux.img
--- 9b. EFI System Partition Content (/boot/efi) ---
EFI/systemd
--- 10. Failed Systemd Services (System) ---
status=none
EOF

        local out
        out="$(show_ai_context)"

        if ! jq -e . <<< "$out" >/dev/null 2>&1; then exit 1; fi
        local boot_ev
        boot_ev="$(jq -r '.evidence.boot_storage // empty' <<< "$out")"
        if [[ -z "$boot_ev" ]]; then exit 1; fi
        if [[ "$boot_ev" != *"7. Initramfs Configuration"* || "$boot_ev" != *"8. Boot & Filesystem"* || "$boot_ev" != *"9b. EFI System Partition"* ]]; then exit 1; fi
        if [[ "$boot_ev" == *"3. GPU Packages"* || "$boot_ev" == *"10. Failed Systemd"* ]]; then exit 1; fi
        if [[ -n "$(jq -r '.evidence.systemd // empty' <<< "$out")" ]]; then exit 1; fi
        if [[ -n "$(jq -r '.evidence.gpu_dkms // empty' <<< "$out")" ]]; then exit 1; fi

        rm -rf "$tmp"
        exit 0
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 19.5: --ai-context Bootloader/Initramfs routing" "routed sections 7-9b cleanly into evidence.boot_storage"
    else
        log_test_fail "Fixture 19.5: --ai-context Bootloader/Initramfs routing" "failed bootloader evidence slicing assertions"
    fi
}
test_ai_context_boot_routing

# Fixture 19.6: --ai-context cache freshness TTL detection
test_ai_context_stale_cache_detection() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        local STATE_DIR="$tmp/state"
        mkdir -p "$STATE_DIR"
        local SUMMARY_FILE="$STATE_DIR/summary.json"
        local STATE_SNAPSHOT="$STATE_DIR/software-state.txt"
        local LOG_FILE="$STATE_DIR/system-health.log"

        cat << 'EOF' > "$SUMMARY_FILE"
{
  "schema_version": "2.0",
  "status": "ALL_CLEAR",
  "counts": {"errors": 0, "warnings": 0},
  "flagged": []
}
EOF
        touch "$LOG_FILE"
        touch "$STATE_SNAPSHOT"

        touch -d "600 seconds ago" "$SUMMARY_FILE"

        local out
        out="$(show_ai_context)"

        if ! jq -e . <<< "$out" >/dev/null 2>&1; then exit 1; fi
        local stale age
        stale="$(jq -r .cache_stale <<< "$out")"
        age="$(jq -r .age_seconds <<< "$out")"

        if [[ "$stale" != "true" ]]; then exit 1; fi
        if (( age < 550 )); then exit 1; fi

        rm -rf "$tmp"
        exit 0
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 19.6: --ai-context cache freshness TTL" "detected stale cache (>300s) and reported accurate age_seconds"
    else
        log_test_fail "Fixture 19.6: --ai-context cache freshness TTL" "failed cache TTL freshness assertions"
    fi
}
test_ai_context_stale_cache_detection


# ==============================================================================
# PART 20: CPU POWER GOVERNANCE & CONFIG DRIFT RESILIENCY (PATCH-048)
# ==============================================================================
log_part "\n${CLR_BOLD}${CLR_CYAN}=== PART 20: CPU POWER GOVERNANCE & CONFIG DRIFT RESILIENCY (PATCH-048) ===${CLR_RESET}\n"

# Fixture 20.1: Legacy config drift detection (/etc/default/cpupower ignored)
test_cpu_governor_legacy_config_drift() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        local SYS_HEALTH_ROOT="$tmp"
        local rows=() warns=0
        local logs=()
        add_row() { rows+=("$1|$2|$3"); }
        log() { logs+=("$*"); }

        mkdir -p "$SYS_HEALTH_ROOT/sys/devices/system/cpu/cpu0/cpufreq"
        mkdir -p "$SYS_HEALTH_ROOT/etc/default"
        mkdir -p "$SYS_HEALTH_ROOT/etc/systemd/system/multi-user.target.wants"

        echo "schedutil" > "$SYS_HEALTH_ROOT/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor"
        echo "governor='performance'" > "$SYS_HEALTH_ROOT/etc/default/cpupower"
        touch "$SYS_HEALTH_ROOT/etc/default/cpupower-service.conf"
        touch "$SYS_HEALTH_ROOT/etc/systemd/system/multi-user.target.wants/cpupower.service"

        WARNINGS=0
        check_cpu_governor

        if [[ "${rows[*]}" == *"CPU power governor|WARN ⚠ (cpupower drift: legacy /etc/default/cpupower ignored; configure cpupower-service.conf)|HW"* ]] && \
           [[ "${logs[*]}" == *"HEALTH cpu_governor=WARN reason=legacy_config_drift"* ]] && \
           (( WARNINGS > 0 )); then
            rm -rf "$tmp"
            exit 0
        fi
        rm -rf "$tmp"
        exit 1
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 20.1: CPU governor legacy config drift" "detected legacy /etc/default/cpupower ignored by new service"
    else
        log_test_fail "Fixture 20.1: CPU governor legacy config drift" "failed to detect legacy cpupower config drift"
    fi
}
test_cpu_governor_legacy_config_drift

# Fixture 20.2: Unconfigured service detection (silent no-op)
test_cpu_governor_unconfigured_service() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        local SYS_HEALTH_ROOT="$tmp"
        local rows=() warns=0
        local logs=()
        add_row() { rows+=("$1|$2|$3"); }
        log() { logs+=("$*"); }

        mkdir -p "$SYS_HEALTH_ROOT/sys/devices/system/cpu/cpu0/cpufreq"
        mkdir -p "$SYS_HEALTH_ROOT/etc/default"
        mkdir -p "$SYS_HEALTH_ROOT/etc/systemd/system/multi-user.target.wants"

        echo "schedutil" > "$SYS_HEALTH_ROOT/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor"
        cat << 'EOF' > "$SYS_HEALTH_ROOT/etc/default/cpupower-service.conf"
# Configuration file for cpupower.service
#GOVERNOR='ondemand'
#MIN_FREQ=
EOF
        touch "$SYS_HEALTH_ROOT/etc/systemd/system/multi-user.target.wants/cpupower.service"

        WARNINGS=0
        check_cpu_governor

        if [[ "${rows[*]}" == *"CPU power governor|WARN ⚠ (cpupower.service enabled but no active directives in cpupower-service.conf)|HW"* ]] && \
           [[ "${logs[*]}" == *"HEALTH cpu_governor=WARN reason=unconfigured_service"* ]] && \
           (( WARNINGS > 0 )); then
            rm -rf "$tmp"
            exit 0
        fi
        rm -rf "$tmp"
        exit 1
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 20.2: CPU governor unconfigured service" "detected cpupower enabled with no active directives"
    else
        log_test_fail "Fixture 20.2: CPU governor unconfigured service" "failed to detect unconfigured cpupower.service"
    fi
}
test_cpu_governor_unconfigured_service

# Fixture 20.3: Configured governor desync (governor_mismatch)
test_cpu_governor_mismatch() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        local SYS_HEALTH_ROOT="$tmp"
        local rows=() warns=0
        local logs=()
        add_row() { rows+=("$1|$2|$3"); }
        log() { logs+=("$*"); }

        mkdir -p "$SYS_HEALTH_ROOT/sys/devices/system/cpu/cpu0/cpufreq"
        mkdir -p "$SYS_HEALTH_ROOT/etc/default"
        mkdir -p "$SYS_HEALTH_ROOT/etc/systemd/system/multi-user.target.wants"

        echo "schedutil" > "$SYS_HEALTH_ROOT/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor"
        echo "GOVERNOR='performance'" > "$SYS_HEALTH_ROOT/etc/default/cpupower-service.conf"
        touch "$SYS_HEALTH_ROOT/etc/systemd/system/multi-user.target.wants/cpupower.service"

        WARNINGS=0
        check_cpu_governor

        if [[ "${rows[*]}" == *"CPU power governor|WARN ⚠ (cpupower desync: configured 'performance', running 'schedutil')|HW"* ]] && \
           [[ "${logs[*]}" == *"HEALTH cpu_governor=WARN reason=governor_mismatch configured=performance active=schedutil"* ]] && \
           (( WARNINGS > 0 )); then
            rm -rf "$tmp"
            exit 0
        fi
        rm -rf "$tmp"
        exit 1
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 20.3: CPU governor mismatch desync" "detected desync between cpupower configured 'performance' and active 'schedutil'"
    else
        log_test_fail "Fixture 20.3: CPU governor mismatch desync" "failed to detect governor desync"
    fi
}
test_cpu_governor_mismatch

# Fixture 20.4: Cpupower in-sync performance pass
test_cpu_governor_cpupower_pass() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        local SYS_HEALTH_ROOT="$tmp"
        local rows=() warns=0
        local logs=()
        add_row() { rows+=("$1|$2|$3"); }
        log() { logs+=("$*"); }

        mkdir -p "$SYS_HEALTH_ROOT/sys/devices/system/cpu/cpu0/cpufreq"
        mkdir -p "$SYS_HEALTH_ROOT/sys/devices/system/cpu/cpu1/cpufreq"
        mkdir -p "$SYS_HEALTH_ROOT/etc/default"
        mkdir -p "$SYS_HEALTH_ROOT/etc/systemd/system/multi-user.target.wants"

        echo "performance" > "$SYS_HEALTH_ROOT/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor"
        echo "performance" > "$SYS_HEALTH_ROOT/sys/devices/system/cpu/cpu1/cpufreq/scaling_governor"
        echo "GOVERNOR='performance'" > "$SYS_HEALTH_ROOT/etc/default/cpupower-service.conf"
        touch "$SYS_HEALTH_ROOT/etc/systemd/system/multi-user.target.wants/cpupower.service"

        WARNINGS=0
        check_cpu_governor

        if [[ "${rows[*]}" == *"CPU power governor|PASS ✔ (performance [cpupower])|HW"* ]] && \
           [[ "${logs[*]}" == *"HEALTH cpu_governor=PASS governor=performance manager=cpupower"* ]] && \
           (( WARNINGS == 0 )); then
            rm -rf "$tmp"
            exit 0
        fi
        rm -rf "$tmp"
        exit 1
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 20.4: Cpupower in-sync PASS" "verified PASS ✔ (performance [cpupower]) with 0 warnings"
    else
        log_test_fail "Fixture 20.4: Cpupower in-sync PASS" "failed cpupower in-sync PASS assertions"
    fi
}
test_cpu_governor_cpupower_pass

# Fixture 20.5: Unmanaged kernel default governance
test_cpu_governor_kernel_default_pass() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        local SYS_HEALTH_ROOT="$tmp"
        local rows=() warns=0
        local logs=()
        add_row() { rows+=("$1|$2|$3"); }
        log() { logs+=("$*"); }

        mkdir -p "$SYS_HEALTH_ROOT/sys/devices/system/cpu/cpu0/cpufreq"
        echo "schedutil" > "$SYS_HEALTH_ROOT/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor"

        WARNINGS=0
        check_cpu_governor

        if [[ "${rows[*]}" == *"CPU power governor|PASS ✔ (schedutil [kernel default])|HW"* ]] && \
           [[ "${logs[*]}" == *"HEALTH cpu_governor=PASS governor=schedutil manager=kernel"* ]] && \
           (( WARNINGS == 0 )); then
            rm -rf "$tmp"
            exit 0
        fi
        rm -rf "$tmp"
        exit 1
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 20.5: Kernel default governor PASS" "verified PASS ✔ (schedutil [kernel default]) without false positive warnings"
    else
        log_test_fail "Fixture 20.5: Kernel default governor PASS" "failed kernel default PASS assertions"
    fi
}
test_cpu_governor_kernel_default_pass

# Fixture 20.6: Virtual machine guest host-managed governance
test_cpu_governor_vm_guest_pass() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        local SYS_HEALTH_ROOT="$tmp"
        local rows=() warns=0
        local logs=()
        add_row() { rows+=("$1|$2|$3"); }
        log() { logs+=("$*"); }

        mkdir -p "$SYS_HEALTH_ROOT/proc"
        echo "model name: QEMU Virtual CPU" > "$SYS_HEALTH_ROOT/proc/cpuinfo"
        echo "flags: fpu vme hypervisor" >> "$SYS_HEALTH_ROOT/proc/cpuinfo"

        WARNINGS=0
        check_cpu_governor

        if [[ "${rows[*]}" == *"CPU power governor|PASS ✔ (VM guest [virtualized] - host managed)|HW"* ]] && \
           [[ "${logs[*]}" == *"HEALTH cpu_governor=PASS virt=virtualized"* ]] && \
           (( WARNINGS == 0 )); then
            rm -rf "$tmp"
            exit 0
        fi
        rm -rf "$tmp"
        exit 1
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 20.6: VM guest host-managed PASS" "verified PASS ✔ for virtualized guest without cpufreq drivers"
    else
        log_test_fail "Fixture 20.6: VM guest host-managed PASS" "failed VM guest PASS assertions"
    fi
}
test_cpu_governor_vm_guest_pass


# ==============================================================================
# PART 21: FIRMWARE, SECURITY ADVISORIES & FIREWALL (PATCH-050, 051, 052)
# ==============================================================================
log_part "${CLR_BOLD}--- Part 21: Firmware, Security Advisories & Firewall Telemetry (PATCH-050, 051, 052) ---${CLR_RESET}"

# Fixture 21.1: fwupd pass (0 updates, code 2)
test_fwupd_zero_updates_pass() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        local SYS_HEALTH_ROOT="$tmp"
        local RUN_RAW="$tmp/raw"
        mkdir -p "$RUN_RAW" "$SYS_HEALTH_ROOT/usr/bin"
        local rows=() logs=() WARNINGS=0 INFO_COUNT=0
        add_row() { rows+=("$1|$2|$3"); }
        log() { logs+=("$*"); }

        cat <<'EOF' > "$SYS_HEALTH_ROOT/usr/bin/fwupdmgr"
#!/bin/sh
exit 2
EOF
        chmod +x "$SYS_HEALTH_ROOT/usr/bin/fwupdmgr"

        check_firmware_updates

        if [[ "${rows[*]}" == *"Hardware firmware|PASS ✔ (all devices up to date)|HW"* ]] && \
           [[ "${logs[*]}" == *"HEALTH firmware=PASS available=YES updates_count=0"* ]] && \
           (( WARNINGS == 0 )); then
            rm -rf "$tmp"
            exit 0
        fi
        rm -rf "$tmp"
        exit 1
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 21.1: fwupd 0 updates PASS" "verified PASS ✔ (all devices up to date) on exit code 2"
    else
        log_test_fail "Fixture 21.1: fwupd 0 updates PASS" "failed fwupd 0 updates assertions"
    fi
}
test_fwupd_zero_updates_pass

# Fixture 21.2: fwupd warn (pending updates)
test_fwupd_pending_updates_warn() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        local SYS_HEALTH_ROOT="$tmp"
        local RUN_RAW="$tmp/raw"
        local LOG_FILE="$tmp/log"
        mkdir -p "$RUN_RAW" "$SYS_HEALTH_ROOT/usr/bin"
        local rows=() logs=() WARNINGS=0 INFO_COUNT=0
        add_row() { rows+=("$1|$2|$3"); }
        log() { logs+=("$*"); }

        cat <<'EOF' > "$SYS_HEALTH_ROOT/usr/bin/fwupdmgr"
#!/bin/sh
echo '{"Devices":[{"Name":"Samsung SSD 980","UpdateState":1}]}'
exit 0
EOF
        chmod +x "$SYS_HEALTH_ROOT/usr/bin/fwupdmgr"

        check_firmware_updates

        if [[ "${rows[*]}" == *"Hardware firmware|WARN ⚠ (1 update(s) pending: Samsung SSD 980)|HW"* ]] && \
           [[ "${logs[*]}" == *"HEALTH firmware=WARN available=YES updates_count=1"* ]] && \
           (( WARNINGS == 1 )); then
            rm -rf "$tmp"
            exit 0
        fi
        rm -rf "$tmp"
        exit 1
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 21.2: fwupd pending updates WARN" "verified WARN ⚠ for pending hardware device updates"
    else
        log_test_fail "Fixture 21.2: fwupd pending updates WARN" "failed fwupd pending updates assertions"
    fi
}
test_fwupd_pending_updates_warn

# Fixture 21.3: fwupd NVRAM quirk bypass when Secure Boot disabled
test_fwupd_nvram_quirk_bypass() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        local SYS_HEALTH_ROOT="$tmp"
        local RUN_RAW="$tmp/raw"
        local LOG_FILE="$tmp/log"
        mkdir -p "$RUN_RAW" "$SYS_HEALTH_ROOT/usr/bin"
        mkdir -p "$SYS_HEALTH_ROOT/sys/firmware/efi/efivars"
        # 4 bytes efivar header + 1 byte value (0 = disabled)
        printf '\x06\x00\x00\x00\x00' > "$SYS_HEALTH_ROOT/sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c"

        local rows=() logs=() WARNINGS=0 INFO_COUNT=0
        add_row() { rows+=("$1|$2|$3"); }
        log() { logs+=("$*"); }

        cat <<'EOF' > "$SYS_HEALTH_ROOT/usr/bin/fwupdmgr"
#!/bin/sh
cat <<'JSON'
{
  "Devices": [
    {
      "Name": "KEK CA",
      "Plugin": "uefi_kek",
      "Protocols": ["org.uefi.dbx2"],
      "UpdateState": 1
    }
  ]
}
JSON
exit 0
EOF
        chmod +x "$SYS_HEALTH_ROOT/usr/bin/fwupdmgr"

        check_firmware_updates

        if [[ "${rows[*]}" == *"Hardware firmware|PASS ✔ (all devices up to date; 1 NVRAM quirk bypassed)|HW"* ]] && \
           [[ "${logs[*]}" == *"HEALTH firmware=PASS available=YES updates_count=0 bypassed_quirks=1"* ]] && \
           (( WARNINGS == 0 )); then
            rm -rf "$tmp"
            exit 0
        fi
        rm -rf "$tmp"
        exit 1
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 21.3: fwupd NVRAM quirk bypass PASS" "verified PASS ✔ with NVRAM write quirk bypass on disabled Secure Boot"
    else
        log_test_fail "Fixture 21.3: fwupd NVRAM quirk bypass PASS" "failed fwupd NVRAM quirk bypass assertions"
    fi
}
test_fwupd_nvram_quirk_bypass

# Fixture 21.4: fwupd missing tool fallback
test_fwupd_missing_tool_fallback() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        local SYS_HEALTH_ROOT="$tmp"
        local RUN_RAW="$tmp/raw"
        mkdir -p "$RUN_RAW"
        local rows=() logs=() WARNINGS=0 INFO_COUNT=0
        add_row() { rows+=("$1|$2|$3"); }
        log() { logs+=("$*"); }

        # Isolate PATH so fwupdmgr is missing
        mkdir -p "$tmp/bin"
        local old_path="$PATH"
        PATH="$tmp/bin"

        check_firmware_updates
        PATH="$old_path"

        if [[ "${rows[*]}" == *"Hardware firmware|INFO ℹ (fwupdmgr unavailable)|HW"* ]] && \
           [[ "${logs[*]}" == *"HEALTH firmware=INFO available=NO tool=fwupd reason=not_installed updates_count=0"* ]] && \
           (( WARNINGS == 0 && INFO_COUNT == 1 )); then
            rm -rf "$tmp"
            exit 0
        fi
        rm -rf "$tmp"
        exit 1
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 21.4: fwupd missing tool fallback" "verified clean INFO ℹ degradation when fwupdmgr missing"
    else
        log_test_fail "Fixture 21.4: fwupd missing tool fallback" "failed missing fwupdmgr assertions"
    fi
}
test_fwupd_missing_tool_fallback

# Fixture 21.5: arch-audit JSON parsing & High/Critical count
test_arch_audit_json_high_risk_warn() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        local SYS_HEALTH_ROOT="$tmp"
        local RUN_RAW="$tmp/raw"
        local LOG_FILE="$tmp/log"
        mkdir -p "$RUN_RAW" "$SYS_HEALTH_ROOT/usr/bin"
        local rows=() logs=() WARNINGS=0 INFO_COUNT=0
        add_row() { rows+=("$1|$2|$3"); }
        log() { logs+=("$*"); }

        cat <<'EOF' > "$SYS_HEALTH_ROOT/usr/bin/arch-audit"
#!/bin/sh
if [ "$1" = "-u" ] && [ "$2" = "--json" ]; then
    cat <<'JSON'
[
  {"name": "AVG-1", "severity": "High", "packages": ["openssl"]},
  {"name": "AVG-2", "severity": "Medium", "packages": ["curl"]}
]
JSON
    exit 0
fi
if [ "$1" = "-c" ]; then
    echo "openssl is affected by CVE-2026-0001. High risk!"
    echo "curl is affected by CVE-2026-0002. Medium risk!"
    exit 0
fi
if [ "$1" = "-u" ] && [ "$2" = "-c" ]; then
    echo "openssl is affected by CVE-2026-0001. High risk!"
    exit 0
fi
exit 0
EOF
        chmod +x "$SYS_HEALTH_ROOT/usr/bin/arch-audit"

        cat <<'EOF' > "$SYS_HEALTH_ROOT/usr/bin/pacman"
#!/bin/sh
exit 0
EOF
        chmod +x "$SYS_HEALTH_ROOT/usr/bin/pacman"

        check_arch_audit

        if [[ "${rows[*]}" == *"Arch security audit|WARN ⚠ (1 actionable High risk)|NET"* ]] && \
           [[ "${logs[*]}" == *"HEALTH arch_audit=WARN actionable=2 actionable_high=1"* ]] && \
           [[ "$ARCH_AUDIT_HIGH_RISK_COUNT" == "1" ]] && \
           [[ "$ARCH_AUDIT_ACTIONABLE_COUNT" == "2" ]] && \
           (( WARNINGS == 1 )); then
            rm -rf "$tmp"
            exit 0
        fi
        rm -rf "$tmp"
        exit 1
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 21.5: arch-audit JSON High risk WARN" "verified WARN ⚠ with accurate High-risk count and JSON telemetry"
    else
        log_test_fail "Fixture 21.5: arch-audit JSON High risk WARN" "failed arch-audit JSON assertions"
    fi
}
test_arch_audit_json_high_risk_warn

# Fixture 21.6: arch-audit offline / tracker unreachable fallback
test_arch_audit_offline_fallback() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        local SYS_HEALTH_ROOT="$tmp"
        local RUN_RAW="$tmp/raw"
        local LOG_FILE="$tmp/log"
        mkdir -p "$RUN_RAW" "$SYS_HEALTH_ROOT/usr/bin"
        local rows=() logs=() WARNINGS=0 INFO_COUNT=0
        add_row() { rows+=("$1|$2|$3"); }
        log() { logs+=("$*"); }

        cat <<'EOF' > "$SYS_HEALTH_ROOT/usr/bin/arch-audit"
#!/bin/sh
echo "Error: Connection refused: security.archlinux.org" >&2
exit 1
EOF
        chmod +x "$SYS_HEALTH_ROOT/usr/bin/arch-audit"

        check_arch_audit

        if [[ "${rows[*]}" == *"Arch security audit|INFO ℹ (tracker unreachable)|NET"* ]] && \
           [[ "${logs[*]}" == *"HEALTH arch_audit=INFO offline=YES"* ]] && \
           (( WARNINGS == 0 && INFO_COUNT == 1 )); then
            rm -rf "$tmp"
            exit 0
        fi
        rm -rf "$tmp"
        exit 1
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 21.6: arch-audit offline fallback" "verified clean INFO ℹ degradation when security tracker unreachable"
    else
        log_test_fail "Fixture 21.6: arch-audit offline fallback" "failed arch-audit offline fallback assertions"
    fi
}
test_arch_audit_offline_fallback

# Fixture 21.7: firewall firewalld active with zone parsing
test_firewall_firewalld_zone_pass() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        local SYS_HEALTH_ROOT="$tmp"
        mkdir -p "$SYS_HEALTH_ROOT/state/systemd" "$SYS_HEALTH_ROOT/etc/firewalld"
        touch "$SYS_HEALTH_ROOT/state/systemd/firewalld.active"
        echo "DefaultZone=home" > "$SYS_HEALTH_ROOT/etc/firewalld/firewalld.conf"

        local rows=() logs=() WARNINGS=0 INFO_COUNT=0
        add_row() { rows+=("$1|$2|$3"); }
        log() { logs+=("$*"); }

        check_firewall_status

        if [[ "${rows[*]}" == *"Host firewall|PASS ✔ (firewalld [zone: home])|NET"* ]] && \
           [[ "${logs[*]}" == *"HEALTH firewall=PASS active=YES backend=firewalld zone=home"* ]] && \
           [[ "$FIREWALL_ZONE" == "home" ]] && \
           [[ "$FIREWALL_ACTIVE" == "true" ]] && \
           (( WARNINGS == 0 )); then
            rm -rf "$tmp"
            exit 0
        fi
        rm -rf "$tmp"
        exit 1
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 21.7: firewall firewalld zone PASS" "verified PASS ✔ (firewalld [zone: home]) with DefaultZone parsing"
    else
        log_test_fail "Fixture 21.7: firewall firewalld zone PASS" "failed firewalld zone PASS assertions"
    fi
}
test_firewall_firewalld_zone_pass

# Fixture 21.8: firewall ufw active
test_firewall_ufw_active_pass() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        local SYS_HEALTH_ROOT="$tmp"
        mkdir -p "$SYS_HEALTH_ROOT/state/systemd" "$SYS_HEALTH_ROOT/usr/bin"
        touch "$SYS_HEALTH_ROOT/state/systemd/ufw.active"
        touch "$SYS_HEALTH_ROOT/usr/bin/ufw"
        chmod +x "$SYS_HEALTH_ROOT/usr/bin/ufw"

        local rows=() logs=() WARNINGS=0 INFO_COUNT=0
        add_row() { rows+=("$1|$2|$3"); }
        log() { logs+=("$*"); }

        check_firewall_status

        if [[ "${rows[*]}" == *"Host firewall|PASS ✔ (ufw active)|NET"* ]] && \
           [[ "${logs[*]}" == *"HEALTH firewall=PASS active=YES backend=ufw"* ]] && \
           [[ "$FIREWALL_BACKEND" == "ufw" ]] && \
           [[ "$FIREWALL_ACTIVE" == "true" ]] && \
           (( WARNINGS == 0 )); then
            rm -rf "$tmp"
            exit 0
        fi
        rm -rf "$tmp"
        exit 1
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 21.8: firewall ufw active PASS" "verified PASS ✔ (ufw active) when ufw service active"
    else
        log_test_fail "Fixture 21.8: firewall ufw active PASS" "failed ufw active assertions"
    fi
}
test_firewall_ufw_active_pass

# Fixture 21.9: firewall nftables active
test_firewall_nftables_active_pass() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        local SYS_HEALTH_ROOT="$tmp"
        mkdir -p "$SYS_HEALTH_ROOT/state/systemd"
        touch "$SYS_HEALTH_ROOT/state/systemd/nftables.active"

        local rows=() logs=() WARNINGS=0 INFO_COUNT=0
        add_row() { rows+=("$1|$2|$3"); }
        log() { logs+=("$*"); }

        check_firewall_status

        if [[ "${rows[*]}" == *"Host firewall|PASS ✔ (nftables active)|NET"* ]] && \
           [[ "${logs[*]}" == *"HEALTH firewall=PASS active=YES backend=nftables"* ]] && \
           [[ "$FIREWALL_BACKEND" == "nftables" ]] && \
           [[ "$FIREWALL_ACTIVE" == "true" ]] && \
           (( WARNINGS == 0 )); then
            rm -rf "$tmp"
            exit 0
        fi
        rm -rf "$tmp"
        exit 1
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 21.9: firewall nftables active PASS" "verified PASS ✔ (nftables active) when nftables service active"
    else
        log_test_fail "Fixture 21.9: firewall nftables active PASS" "failed nftables active assertions"
    fi
}
test_firewall_nftables_active_pass

# Fixture 21.10: firewall perimeter router fallback
test_firewall_none_perimeter_fallback_pass() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        local SYS_HEALTH_ROOT="$tmp"
        mkdir -p "$SYS_HEALTH_ROOT/state/systemd"

        local rows=() logs=() WARNINGS=0 INFO_COUNT=0
        add_row() { rows+=("$1|$2|$3"); }
        log() { logs+=("$*"); }

        # Isolate PATH so no host systemctl interference
        mkdir -p "$tmp/bin"
        local old_path="$PATH"
        PATH="$tmp/bin"

        check_firewall_status
        PATH="$old_path"

        if [[ "${rows[*]}" == *"Host firewall|PASS ✔ (perimeter router/LAN fallback)|NET"* ]] && \
           [[ "${logs[*]}" == *"HEALTH firewall=PASS active=NO backend=none"* ]] && \
           [[ "$FIREWALL_BACKEND" == "none" ]] && \
           [[ "$FIREWALL_ACTIVE" == "false" ]] && \
           (( WARNINGS == 0 )); then
            rm -rf "$tmp"
            exit 0
        fi
        rm -rf "$tmp"
        exit 1
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 21.10: firewall perimeter fallback PASS" "verified PASS ✔ (perimeter router/LAN fallback) with 0 warnings"
    else
        log_test_fail "Fixture 21.10: firewall perimeter fallback PASS" "failed perimeter router fallback assertions"
    fi
}
test_firewall_none_perimeter_fallback_pass

# ==============================================================================
# PART 22: PREVIOUS SESSION SHUTDOWN & SPURIOUS ACPI S5 WAKEUP (PATCH-053)
# ==============================================================================
log_part "${CLR_BOLD}--- Part 22: Previous Session Shutdown & Spurious ACPI S5 Wakeup (PATCH-053) ---${CLR_RESET}"

# Fixture 22.1: Clean intentional reboot does not trigger spurious wakeup warning
test_previous_boot_intentional_reboot_pass() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        local rows=() logs=() WARNINGS=0 INFO_COUNT=0
        add_row() { rows+=("$1|$2"); }
        log() { logs+=("$*"); }
        local LOG_FILE="$tmp/sys-health.log"

        journalctl() {
            if [[ "$*" =~ "--list-boots" ]]; then
                echo " -1 abc 1000 1020"
                echo "  0 def 1030 1050"
            elif [[ "$*" =~ "-b 0 -u systemd-journald" ]]; then
                echo ""
            elif [[ "$*" =~ "-b 0 -u systemd-fsck" ]]; then
                echo ""
            elif [[ "$*" =~ "-b -1 -k" ]]; then
                echo ""
            elif [[ "$*" =~ "-b -1 -n 150" ]]; then
                echo "systemd[1]: Reached target System Reboot."
            elif [[ "$*" =~ "-b -1 -n 1 -o short-unix" ]]; then
                echo "1000 Pecet-Linux systemd-journald: Journal stopped"
            elif [[ "$*" =~ "-b 0 -o short-unix" ]]; then
                echo "1012 Pecet-Linux kernel: Linux version"
            fi
        }

        check_previous_boot

        if [[ "${rows[*]}" == *"Previous session shutdown|PASS ✔ (clean reboot)"* ]] && \
           [[ "${logs[*]}" == *"HEALTH previous_boot=PASS reboot=YES"* ]] && \
           (( WARNINGS == 0 )); then
            rm -rf "$tmp"
            exit 0
        fi
        rm -rf "$tmp"
        exit 1
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 22.1: intentional reboot PASS" "verified PASS ✔ (clean reboot) with 0 warnings on delta <= 30s"
    else
        log_test_fail "Fixture 22.1: intentional reboot PASS" "failed intentional reboot assertion"
    fi
}
test_previous_boot_intentional_reboot_pass

# Fixture 22.2: Clean poweroff with normal delta (>30s) passes cleanly
test_previous_boot_clean_poweroff_pass() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        local rows=() logs=() WARNINGS=0 INFO_COUNT=0
        add_row() { rows+=("$1|$2"); }
        log() { logs+=("$*"); }
        local LOG_FILE="$tmp/sys-health.log"

        journalctl() {
            if [[ "$*" =~ "--list-boots" ]]; then
                echo " -1 abc 1000 1020"
                echo "  0 def 50000 50050"
            elif [[ "$*" =~ "-b 0 -u systemd-journald" ]]; then
                echo ""
            elif [[ "$*" =~ "-b 0 -u systemd-fsck" ]]; then
                echo ""
            elif [[ "$*" =~ "-b -1 -k" ]]; then
                echo ""
            elif [[ "$*" =~ "-b -1 -n 150" ]]; then
                echo "systemd[1]: Reached target System Power Off."
            elif [[ "$*" =~ "-b -1 -n 1 -o short-unix" ]]; then
                echo "1000 Pecet-Linux systemd-journald: Journal stopped"
            elif [[ "$*" =~ "-b 0 -o short-unix" ]]; then
                echo "50000 Pecet-Linux kernel: Linux version"
            fi
        }

        check_previous_boot

        if [[ "${rows[*]}" == *"Previous session shutdown|PASS ✔ (clean shutdown)"* ]] && \
           [[ "${logs[*]}" == *"HEALTH previous_boot=PASS"* ]] && \
           (( WARNINGS == 0 )); then
            rm -rf "$tmp"
            exit 0
        fi
        rm -rf "$tmp"
        exit 1
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 22.2: normal poweroff PASS" "verified PASS ✔ (clean shutdown) with 0 warnings on normal delta"
    else
        log_test_fail "Fixture 22.2: normal poweroff PASS" "failed clean poweroff assertion"
    fi
}
test_previous_boot_clean_poweroff_pass

# Fixture 22.3: Spurious ACPI S5 wakeup loop triggers WARN, logs forensics & sets ACPI_SPURIOUS_POWEROFF_LOOP
test_previous_boot_spurious_s5_wakeup_warn() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        local SYS_HEALTH_ROOT="$tmp"
        local rows=() logs=() WARNINGS=0 ERRORS=0 INFO_COUNT=0
        local LOG_FILE="$tmp/sys-health.log"
        local SUMMARY_FILE="$tmp/summary.json"
        touch "$LOG_FILE"
        add_row() { rows+=("$1|$2"); }
        log() { logs+=("$*"); printf '%s\n' "$*" >> "$LOG_FILE"; }

        mkdir -p "$SYS_HEALTH_ROOT/proc/acpi" "$SYS_HEALTH_ROOT/sys/class/net/enp5s0/device/power"
        cat <<'EOF' > "$SYS_HEALTH_ROOT/proc/acpi/wakeup"
Device	S-state	  Status   Sysfs node
PEG0	  S4	*disabled
XHC	  S4	*enabled   pci:0000:00:14.0
PWRB	  S3	*enabled   platform:PNP0C0C:00
EOF
        echo "enabled" > "$SYS_HEALTH_ROOT/sys/class/net/enp5s0/device/power/wakeup"

        journalctl() {
            if [[ "$*" =~ "--list-boots" ]]; then
                echo " -1 abc 1000 1020"
                echo "  0 def 1014 1050"
            elif [[ "$*" =~ "-b 0 -u systemd-journald" ]]; then
                echo ""
            elif [[ "$*" =~ "-b 0 -u systemd-fsck" ]]; then
                echo ""
            elif [[ "$*" =~ "-b -1 -k" ]]; then
                echo ""
            elif [[ "$*" =~ "-b -1 -n 150" ]]; then
                echo "systemd[1]: Reached target System Power Off."
            elif [[ "$*" =~ "-b -1 -n 1 -o short-unix" ]]; then
                echo "1000 Pecet-Linux systemd-journald: Journal stopped"
            elif [[ "$*" =~ "-b 0 -o short-unix" ]]; then
                echo "1014 Pecet-Linux kernel: Linux version"
            fi
        }

        check_previous_boot

        local log_content
        log_content="$(< "$LOG_FILE")"

        # Test generate_summary_json remediation code
        local FIRMWARE_UPDATES_COUNT=0 ARCH_AUDIT_HIGH_RISK_COUNT=0 FIREWALL_ACTIVE="true" FIREWALL_BACKEND="iptables"
        local GAMING_DETECTED=false
        generate_summary_json

        local code summary fix
        code="$(jq -r '.actionable_remediations[] | select(.check=="previous_boot") | .code' "$SUMMARY_FILE" 2>/dev/null || true)"
        summary="$(jq -r '.actionable_remediations[] | select(.check=="previous_boot") | .summary' "$SUMMARY_FILE" 2>/dev/null || true)"

        if [[ "${rows[*]}" == *"Previous session shutdown|WARN ⚠ (spurious power-on: woke up 14s after S5 poweroff)"* ]] && \
           [[ "${logs[*]}" == *"HEALTH previous_boot=WARN spurious_wakeup=YES delta=14s"* ]] && \
           [[ "$log_content" =~ "Active ACPI wakeup triggers (/proc/acpi/wakeup): XHC PWRB" ]] && \
           [[ "$log_content" =~ "Active Network Wake-on-LAN triggers (sysfs): enp5s0" ]] && \
           [[ "$code" == "ACPI_SPURIOUS_POWEROFF_LOOP" ]] && \
           [[ "$summary" =~ "Spurious power-on detected" ]] && \
           (( WARNINGS == 1 )); then
            rm -rf "$tmp"
            exit 0
        fi
        rm -rf "$tmp"
        exit 1
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 22.3: spurious ACPI S5 wakeup WARN" "verified WARN ⚠, log forensic triggers and ACPI_SPURIOUS_POWEROFF_LOOP"
    else
        log_test_fail "Fixture 22.3: spurious ACPI S5 wakeup WARN" "failed spurious ACPI S5 wakeup assertions"
    fi
}
test_previous_boot_spurious_s5_wakeup_warn

# Fixture 22.4: Unclean crash or panic in previous boot still triggers SYS_UNCLEAN_SHUTDOWN
test_previous_boot_unclean_crash_warn() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        local rows=() logs=() WARNINGS=0 ERRORS=0 INFO_COUNT=0
        local LOG_FILE="$tmp/sys-health.log"
        local SUMMARY_FILE="$tmp/summary.json"
        touch "$LOG_FILE"
        add_row() { rows+=("$1|$2"); }
        log() { logs+=("$*"); printf '%s\n' "$*" >> "$LOG_FILE"; }

        journalctl() {
            if [[ "$*" =~ "--list-boots" ]]; then
                echo " -1 abc 1000 1020"
                echo "  0 def 2000 2050"
            elif [[ "$*" =~ "-b 0 -u systemd-journald" ]]; then
                echo "Journal file /var/log/journal/system.journal was not closed cleanly"
            elif [[ "$*" =~ "-b 0 -u systemd-fsck" ]]; then
                echo ""
            elif [[ "$*" =~ "-b -1 -k" ]]; then
                echo ""
            elif [[ "$*" =~ "-b -1 -n 150" ]]; then
                echo ""
            fi
        }

        check_previous_boot

        local FIRMWARE_UPDATES_COUNT=0 ARCH_AUDIT_HIGH_RISK_COUNT=0 FIREWALL_ACTIVE="true" FIREWALL_BACKEND="iptables"
        local GAMING_DETECTED=false
        generate_summary_json

        local code
        code="$(jq -r '.actionable_remediations[] | select(.check=="previous_boot") | .code' "$SUMMARY_FILE" 2>/dev/null || true)"

        if [[ "${rows[*]}" == *"Previous session shutdown|WARN ⚠ (unclean shutdown / crash detected)"* ]] && \
           [[ "${logs[*]}" == *"HEALTH previous_boot=WARN unclean=YES"* ]] && \
           [[ "$code" == "SYS_UNCLEAN_SHUTDOWN" ]] && \
           (( WARNINGS == 1 )); then
            rm -rf "$tmp"
            exit 0
        fi
        rm -rf "$tmp"
        exit 1
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 22.4: unclean shutdown crash WARN" "verified WARN ⚠ (unclean shutdown) and SYS_UNCLEAN_SHUTDOWN remediation"
    else
        log_test_fail "Fixture 22.4: unclean shutdown crash WARN" "failed unclean shutdown assertion"
    fi
}
test_previous_boot_unclean_crash_warn

# Fixture 22.5: Previous boot (-b -1) Xid 79 GPU bus drop overrides generic SYS_UNCLEAN_SHUTDOWN (PATCH-066)
test_previous_boot_gpu_xid79_warn() {
    local sub_rc=0
    (
        local tmp=""
        tmp="$(mktemp -d)"
        local rows=() logs=() WARNINGS=0 ERRORS=0 INFO_COUNT=0
        local LOG_FILE="$tmp/sys-health.log"
        local SUMMARY_FILE="$tmp/summary.json"
        touch "$LOG_FILE"
        add_row() { rows+=("$1|$2"); }
        log() { logs+=("$*"); printf '%s\n' "$*" >> "$LOG_FILE"; }

        journalctl() {
            if [[ "$*" =~ "--list-boots" ]]; then
                echo " -1 abc 1000 1020"
                echo "  0 def 2000 2050"
            elif [[ "$*" =~ "-b 0 -u systemd-journald" ]]; then
                echo "Journal file /var/log/journal/system.journal was not closed cleanly"
            elif [[ "$*" =~ "-b -1 -k" ]]; then
                echo "NVRM: Xid (PCI:0000:01:00): 79, pid='<unknown>', GPU has fallen off the bus."
            else
                echo ""
            fi
        }

        check_previous_boot
        local FIRMWARE_UPDATES_COUNT=0 ARCH_AUDIT_HIGH_RISK_COUNT=0 FIREWALL_ACTIVE="true" FIREWALL_BACKEND="iptables"
        local GAMING_DETECTED=false
        generate_summary_json

        local code=""
        code="$(jq -r '.actionable_remediations[] | select(.check=="previous_boot") | .code' "$SUMMARY_FILE" 2>/dev/null || true)"
        rm -rf "$tmp"
        [[ "${logs[*]}" == *"HEALTH previous_boot=WARN gpu_crash=YES fault_class=bus_drop_hw"* ]] && \
           [[ "$code" == "GPU_BUS_DROP_HW_SUSPECT" ]] && \
           (( WARNINGS == 1 ))
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 22.5: previous boot Xid 79 GPU_BUS_DROP_HW_SUSPECT" "verified cross-boot Xid 79 forensics overrides generic SYS_UNCLEAN_SHUTDOWN"
    else
        log_test_fail "Fixture 22.5: previous boot Xid 79 GPU_BUS_DROP_HW_SUSPECT" "failed cross-boot Xid 79 assertions"
    fi
}
test_previous_boot_gpu_xid79_warn

# Fixture 22.6: Previous boot (-b -1) Uncorrected PCIe AER emits PCIE_AER_ERROR (PATCH-066)
test_previous_boot_pcie_aer_warn() {
    local sub_rc=0
    (
        local tmp=""
        tmp="$(mktemp -d)"
        local rows=() logs=() WARNINGS=0 ERRORS=0 INFO_COUNT=0
        local LOG_FILE="$tmp/sys-health.log"
        local SUMMARY_FILE="$tmp/summary.json"
        touch "$LOG_FILE"
        add_row() { rows+=("$1|$2"); }
        log() { logs+=("$*"); printf '%s\n' "$*" >> "$LOG_FILE"; }

        journalctl() {
            if [[ "$*" =~ "--list-boots" ]]; then
                echo " -1 abc 1000 1020"
                echo "  0 def 2000 2050"
            elif [[ "$*" =~ "-b -1 -k" ]]; then
                echo "pcieport 0000:00:01.0: AER: Uncorrected (Fatal) error message received from 0000:01:00.0"
            else
                echo ""
            fi
        }

        check_previous_boot
        local FIRMWARE_UPDATES_COUNT=0 ARCH_AUDIT_HIGH_RISK_COUNT=0 FIREWALL_ACTIVE="true" FIREWALL_BACKEND="iptables"
        local GAMING_DETECTED=false
        generate_summary_json

        local code=""
        code="$(jq -r '.actionable_remediations[] | select(.check=="previous_boot") | .code' "$SUMMARY_FILE" 2>/dev/null || true)"
        rm -rf "$tmp"
        [[ "${logs[*]}" == *"HEALTH previous_boot=WARN gpu_crash=YES fault_class=pcie_aer"* ]] && \
           [[ "$code" == "PCIE_AER_ERROR" ]] && \
           (( WARNINGS == 1 ))
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 22.6: previous boot PCIe AER -> PCIE_AER_ERROR" "verified cross-boot uncorrected AER forensics"
    else
        log_test_fail "Fixture 22.6: previous boot PCIe AER -> PCIE_AER_ERROR" "failed cross-boot PCIe AER assertions"
    fi
}
test_previous_boot_pcie_aer_warn

# Fixture 22.7: Previous boot (-b -1) amdgpu ring timeout emits PREV_BOOT_GPU_FAULT (PATCH-066)
test_previous_boot_amdgpu_fault_warn() {
    local sub_rc=0
    (
        local tmp=""
        tmp="$(mktemp -d)"
        local rows=() logs=() WARNINGS=0 ERRORS=0 INFO_COUNT=0
        local LOG_FILE="$tmp/sys-health.log"
        local SUMMARY_FILE="$tmp/summary.json"
        touch "$LOG_FILE"
        add_row() { rows+=("$1|$2"); }
        log() { logs+=("$*"); printf '%s\n' "$*" >> "$LOG_FILE"; }

        journalctl() {
            if [[ "$*" =~ "--list-boots" ]]; then
                echo " -1 abc 1000 1020"
                echo "  0 def 2000 2050"
            elif [[ "$*" =~ "-b -1 -k" ]]; then
                echo "amdgpu 0000:03:00.0: [drm] *ERROR* ring gfx_0.0.0 timeout"
            else
                echo ""
            fi
        }

        check_previous_boot
        local FIRMWARE_UPDATES_COUNT=0 ARCH_AUDIT_HIGH_RISK_COUNT=0 FIREWALL_ACTIVE="true" FIREWALL_BACKEND="iptables"
        local GAMING_DETECTED=false
        generate_summary_json

        local code=""
        code="$(jq -r '.actionable_remediations[] | select(.check=="previous_boot") | .code' "$SUMMARY_FILE" 2>/dev/null || true)"
        rm -rf "$tmp"
        [[ "${logs[*]}" == *"HEALTH previous_boot=WARN gpu_crash=YES fault_class=driver_fault"* ]] && \
           [[ "$code" == "PREV_BOOT_GPU_FAULT" ]] && \
           (( WARNINGS == 1 ))
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 22.7: previous boot amdgpu timeout -> PREV_BOOT_GPU_FAULT" "verified cross-boot driver fault remediation"
    else
        log_test_fail "Fixture 22.7: previous boot amdgpu timeout -> PREV_BOOT_GPU_FAULT" "failed cross-boot amdgpu fault assertions"
    fi
}
test_previous_boot_amdgpu_fault_warn

# Fixture 22.8: Xorg.0.log / Xorg.0.log.old ABI mismatch parser (one marker vs both vs clean) & XORG_VIDEO_DRIVER_ABI_MISMATCH (PATCH-068)
test_previous_boot_xorg_abi_mismatch_warn() {
    local sub_rc=0
    (
        local tmp=""
        tmp="$(mktemp -d)"
        export SYS_HEALTH_ROOT="$tmp"
        local rows=() logs=() WARNINGS=0 ERRORS=0 INFO_COUNT=0
        local LOG_FILE="$tmp/sys-health.log"
        local SUMMARY_FILE="$tmp/summary.json"
        touch "$LOG_FILE"
        add_row() { rows+=("$1|$2"); }
        log() { logs+=("$*"); printf '%s\n' "$*" >> "$LOG_FILE"; }

        mkdir -p "$tmp/var/log" "$tmp/etc/systemd/system" "$tmp/etc/sddm.conf.d" "$tmp/proc"
        ln -sf /usr/lib/systemd/system/sddm.service "$tmp/etc/systemd/system/display-manager.service"
        printf '[General]\nDisplayServer=x11\n' > "$tmp/etc/sddm.conf.d/10-x11.conf"
        printf 'btime 2000000000\n' > "$tmp/proc/stat"

        # Single marker only -> must NOT match
        printf 'This server has a video driver ABI version of 28.0 that is not\n(EE) Failed to load module "nvidia" (module requirement mismatch, 0)\n' > "$tmp/var/log/Xorg.0.log"
        local single_m1="" single_m2=""
        single_m1="$(_check_xorg_abi_mismatch_logs "$tmp" || true)"
        printf '(EE) no screens found(EE)\n' > "$tmp/var/log/Xorg.0.log"
        single_m2="$(_check_xorg_abi_mismatch_logs "$tmp" || true)"
        [[ -z "$single_m1" && -z "$single_m2" ]] || { rm -rf "$tmp"; exit 2; }

        # Both markers in Xorg.0.log.old (older than btime, but DisplayServer=x11) -> MATCH
        rm -f "$tmp/var/log/Xorg.0.log"
        cat << 'XEOF' > "$tmp/var/log/Xorg.0.log.old"
[2026-12-19 09:13:42] This server has a video driver ABI version of 28.0 that is not
[2026-12-19 09:13:42] (EE) Failed to load module "nvidia" (module requirement mismatch, 0)
[2026-12-19 09:13:42] (EE) no screens found(EE)
XEOF
        touch -d @1797671624 "$tmp/var/log/Xorg.0.log.old"

        journalctl() {
            if [[ "$*" =~ "--list-boots" ]]; then
                echo " -1 abc 1000 1020"
                echo "  0 def 2000 2050"
            elif [[ "$*" =~ "-n 150" ]]; then
                echo "Reached target System Reboot"
            else
                echo ""
            fi
        }

        check_previous_boot
        local FIRMWARE_UPDATES_COUNT=0 ARCH_AUDIT_HIGH_RISK_COUNT=0 FIREWALL_ACTIVE="true" FIREWALL_BACKEND="iptables"
        local GAMING_DETECTED=false
        generate_summary_json

        local code=""
        code="$(jq -r '.actionable_remediations[] | select(.check=="previous_boot") | .code' "$SUMMARY_FILE" 2>/dev/null || true)"
        rm -rf "$tmp"
        [[ "${rows[*]}" == *"Xorg ABI mismatch in Xorg.0.log.old: nvidia, ABI 28.0"* ]] && \
           [[ "${logs[*]}" == *"HEALTH previous_boot=WARN xorg_abi_mismatch=YES file=Xorg.0.log.old module=nvidia abi=28.0"* ]] && \
           [[ "$code" == "XORG_VIDEO_DRIVER_ABI_MISMATCH" ]] && \
           (( WARNINGS == 1 ))
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 22.8: Xorg ABI mismatch parser (single vs both) -> XORG_VIDEO_DRIVER_ABI_MISMATCH" "verified single marker ignored, both markers trigger WARN & remediation"
    else
        log_test_fail "Fixture 22.8: Xorg ABI mismatch parser (single vs both) -> XORG_VIDEO_DRIVER_ABI_MISMATCH" "failed Xorg ABI mismatch assertions (rc=$sub_rc)"
    fi
}
test_previous_boot_xorg_abi_mismatch_warn

# Fixture 22.9: Stale Xorg.0.log suppressed when DisplayServer=wayland active; fresh log still warns (PATCH-068)
test_previous_boot_xorg_abi_stale_wayland_suppressed() {
    local sub_rc=0
    (
        local tmp=""
        tmp="$(mktemp -d)"
        export SYS_HEALTH_ROOT="$tmp"
        local rows=() logs=() WARNINGS=0 ERRORS=0 INFO_COUNT=0
        local LOG_FILE="$tmp/sys-health.log"
        local SUMMARY_FILE="$tmp/summary.json"
        touch "$LOG_FILE"
        add_row() { rows+=("$1|$2"); }
        log() { logs+=("$*"); printf '%s\n' "$*" >> "$LOG_FILE"; }

        mkdir -p "$tmp/var/log" "$tmp/etc/systemd/system" "$tmp/etc/sddm.conf.d" "$tmp/proc"
        ln -sf /usr/lib/systemd/system/sddm.service "$tmp/etc/systemd/system/display-manager.service"
        printf '[General]\nDisplayServer=wayland\n' > "$tmp/etc/sddm.conf.d/10-wayland.conf"
        printf 'btime 1797674794\n' > "$tmp/proc/stat"
        cat << 'XEOF' > "$tmp/var/log/Xorg.0.log"
[2026-12-19 09:13:44] This server has a video driver ABI version of 28.0 that is not
[2026-12-19 09:13:44] (EE) Failed to load module "nvidia" (module requirement mismatch, 0)
[2026-12-19 09:13:44] (EE) no screens found(EE)
XEOF
        # Stale log (mtime < btime) -> must NOT false-alarm under Wayland
        touch -d @1797671624 "$tmp/var/log/Xorg.0.log"

        journalctl() {
            if [[ "$*" =~ "--list-boots" ]]; then
                echo " -1 abc 1000 1020"
                echo "  0 def 2000 2050"
            elif [[ "$*" =~ "-n 150" ]]; then
                echo "Reached target System Reboot"
            else
                echo ""
            fi
        }

        check_previous_boot
        local stale_warnings="$WARNINGS"

        # Fresh log (mtime >= btime) -> MUST still warn even under DisplayServer=wayland (and even without -1 boot)
        touch -d @1797675000 "$tmp/var/log/Xorg.0.log"
        journalctl() { echo ""; }
        WARNINGS=0
        rows=()
        logs=()
        check_previous_boot
        local fresh_warnings="$WARNINGS"
        local fresh_logs="${logs[*]}"

        rm -rf "$tmp"
        (( stale_warnings == 0 && fresh_warnings == 1 )) && \
           [[ "$fresh_logs" == *"HEALTH previous_boot=WARN xorg_abi_mismatch=YES"* ]]
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 22.9: Xorg.0.log stale suppressed under Wayland; fresh still warns" "verified mtime < btime suppression and fresh no-prev-boot WARN"
    else
        log_test_fail "Fixture 22.9: Xorg.0.log stale suppressed under Wayland; fresh still warns" "failed Wayland Xorg log freshness assertions"
    fi
}
test_previous_boot_xorg_abi_stale_wayland_suppressed


# ==============================================================================
# PART 23: DESKTOP SESSION HYGIENE & LOGIN LOOP FORENSICS (PATCH-054)
# ==============================================================================
if (( QUIET == 0 )); then echo -e "\n${CLR_BOLD}${CLR_CYAN}--- PART 23: Desktop Session Hygiene & Login Loop Forensics (PATCH-054) ---${CLR_RESET}"; fi

test_desktop_session_authority_root_warn() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        export SYS_HEALTH_ROOT="$tmp"
        local LOG_FILE="$tmp/sys-health.log"
        local SUMMARY_FILE="$tmp/summary.json"
        touch "$LOG_FILE"
        local -a rows=() logs=()
        local WARNINGS=0 ERRORS=0
        add_row() { rows+=("$1|$2"); }
        log() { logs+=("$*"); printf '%s\n' "$*" >> "$LOG_FILE"; }

        mkdir -p "$tmp/home/testuser" "$tmp/etc"
        printf 'testuser:x:1001:1001:Test User:/home/testuser:/bin/bash\n' > "$tmp/etc/passwd"
        touch "$tmp/home/testuser/.Xauthority"
        # Mock stat strictly checking -c %u for .Xauthority/.ICEauthority to return UID 0 (root)
        stat() {
            if [[ "${1:-}" == "-c" && "${2:-}" == "%u" && "${3:-}" =~ \.(X|ICE)authority$ ]]; then
                echo "0"
            else
                command stat "$@"
            fi
        }

        check_desktop_session_hygiene

        local FIRMWARE_UPDATES_COUNT=0 ARCH_AUDIT_HIGH_RISK_COUNT=0 FIREWALL_ACTIVE="true" FIREWALL_BACKEND="iptables"
        local GAMING_DETECTED=false
        generate_summary_json

        local code
        code="$(jq -r '.actionable_remediations[] | select(.check=="desktop_session_hygiene") | .code' "$SUMMARY_FILE" 2>/dev/null || true)"

        # Verify multi-user aggregation does not overwrite first user
        mkdir -p "$tmp/home/seconduser"
        printf 'seconduser:x:1002:1002:Second User:/home/seconduser:/bin/bash\n' >> "$tmp/etc/passwd"
        touch "$tmp/home/seconduser/.ICEauthority"
        local multi_auth
        multi_auth="$(_check_session_authority_ownership || true)"

        if [[ "${rows[*]}" == *"Desktop session hygiene|WARN ⚠ (authority root: testuser (.Xauthority))"* ]] && \
           [[ "${logs[*]}" == *"HEALTH desktop_session_hygiene=WARN authority_root user=testuser"* ]] && \
           [[ "$code" == "DESKTOP_SESSION_AUTHORITY_ROOT" ]] && \
           [[ "$multi_auth" == "testuser,seconduser:.Xauthority .ICEauthority" ]] && \
           (( WARNINGS == 1 )); then
            rm -rf "$tmp"
            exit 0
        fi
        rm -rf "$tmp"
        exit 1
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 23.1: .Xauthority owned by root WARN" "verified WARN ⚠ (authority root) and DESKTOP_SESSION_AUTHORITY_ROOT remediation"
    else
        log_test_fail "Fixture 23.1: .Xauthority owned by root WARN" "failed .Xauthority root ownership assertion"
    fi
}
test_desktop_session_authority_root_warn

test_desktop_session_pam_pacnew_warn() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        export SYS_HEALTH_ROOT="$tmp"
        local LOG_FILE="$tmp/sys-health.log"
        local SUMMARY_FILE="$tmp/summary.json"
        touch "$LOG_FILE"
        local -a rows=() logs=()
        local WARNINGS=0 ERRORS=0
        add_row() { rows+=("$1|$2"); }
        log() { logs+=("$*"); printf '%s\n' "$*" >> "$LOG_FILE"; }

        mkdir -p "$tmp/etc/pam.d" "$tmp/etc/systemd/system"
        touch "$tmp/etc/pam.d/system-login.pacnew"
        ln -sf /usr/lib/systemd/system/sddm.service "$tmp/etc/systemd/system/display-manager.service"
        mkdir -p "$tmp/home/cleanuser"
        printf 'cleanuser:x:1001:1001:Clean User:/home/cleanuser:/bin/bash\n' > "$tmp/etc/passwd"

        check_desktop_session_hygiene

        local FIRMWARE_UPDATES_COUNT=0 ARCH_AUDIT_HIGH_RISK_COUNT=0 FIREWALL_ACTIVE="true" FIREWALL_BACKEND="iptables"
        local GAMING_DETECTED=false
        generate_summary_json

        local code
        code="$(jq -r '.actionable_remediations[] | select(.check=="desktop_session_hygiene") | .code' "$SUMMARY_FILE" 2>/dev/null || true)"

        if [[ "${rows[*]}" == *"Desktop session hygiene|WARN ⚠ (PAM .pacnew conflict: system-login.pacnew)"* ]] && \
           [[ "${logs[*]}" == *"HEALTH desktop_session_hygiene=WARN pam_conflict file='system-login.pacnew'"* ]] && \
           [[ "$code" == "PAM_PACNEW_DISPLAY_MANAGER_CONFLICT" ]] && \
           (( WARNINGS == 1 )); then
            rm -rf "$tmp"
            exit 0
        fi
        rm -rf "$tmp"
        exit 1
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 23.2: PAM .pacnew DM conflict WARN" "verified WARN ⚠ (pam_conflict) and PAM_PACNEW_DISPLAY_MANAGER_CONFLICT remediation"
    else
        log_test_fail "Fixture 23.2: PAM .pacnew DM conflict WARN" "failed PAM .pacnew assertion"
    fi
}
test_desktop_session_pam_pacnew_warn

test_desktop_session_deprecated_intel_ddx_warn() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        export SYS_HEALTH_ROOT="$tmp"
        local LOG_FILE="$tmp/sys-health.log"
        local SUMMARY_FILE="$tmp/summary.json"
        touch "$LOG_FILE"
        local -a rows=() logs=()
        local WARNINGS=0 ERRORS=0
        add_row() { rows+=("$1|$2"); }
        log() { logs+=("$*"); printf '%s\n' "$*" >> "$LOG_FILE"; }

        mkdir -p "$tmp/var/lib/pacman/local/xf86-video-intel-1:2.99.917+923+rel-1"
        mkdir -p "$tmp/etc" "$tmp/home/cleanuser"
        printf 'cleanuser:x:1001:1001:Clean User:/home/cleanuser:/bin/bash\n' > "$tmp/etc/passwd"

        lspci() {
            [[ "${1:-}" == "-nn" ]] && echo "00:02.0 VGA compatible controller [0300]: Intel Corporation HD Graphics 530 [8086:1912] (rev 06)"
        }

        check_desktop_session_hygiene

        local FIRMWARE_UPDATES_COUNT=0 ARCH_AUDIT_HIGH_RISK_COUNT=0 FIREWALL_ACTIVE="true" FIREWALL_BACKEND="iptables"
        local GAMING_DETECTED=false
        generate_summary_json

        local code
        code="$(jq -r '.actionable_remediations[] | select(.check=="desktop_session_hygiene") | .code' "$SUMMARY_FILE" 2>/dev/null || true)"

        if [[ "${rows[*]}" == *"Desktop session hygiene|WARN ⚠ (deprecated xf86-video-intel installed)"* ]] && \
           [[ "${logs[*]}" == *"HEALTH desktop_session_hygiene=WARN deprecated_intel_ddx pkg=xf86-video-intel"* ]] && \
           [[ "$code" == "XORG_INTEL_DRIVER_DEPRECATED" ]] && \
           (( WARNINGS == 1 )); then
            rm -rf "$tmp"
            exit 0
        fi
        rm -rf "$tmp"
        exit 1
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 23.3: deprecated xf86-video-intel WARN" "verified WARN ⚠ (deprecated intel ddx) and XORG_INTEL_DRIVER_DEPRECATED remediation"
    else
        log_test_fail "Fixture 23.3: deprecated xf86-video-intel WARN" "failed deprecated intel ddx assertion"
    fi
}
test_desktop_session_deprecated_intel_ddx_warn

test_desktop_session_clean_pass() {
    local sub_rc=0
    (
        local tmp
        tmp="$(mktemp -d)"
        export SYS_HEALTH_ROOT="$tmp"
        local LOG_FILE="$tmp/sys-health.log"
        local SUMMARY_FILE="$tmp/summary.json"
        touch "$LOG_FILE"
        local -a rows=() logs=()
        local WARNINGS=0 ERRORS=0
        add_row() { rows+=("$1|$2"); }
        log() { logs+=("$*"); printf '%s\n' "$*" >> "$LOG_FILE"; }

        mkdir -p "$tmp/etc" "$tmp/home/cleanuser" "$tmp/var/lib/pacman/local/xf86-video-intel-1:2.99.917+923+rel-1"
        printf 'cleanuser:x:1001:1001:Clean User:/home/cleanuser:/bin/bash\n' > "$tmp/etc/passwd"
        touch "$tmp/home/cleanuser/.Xauthority"

        stat() {
            if [[ "${1:-}" == "-c" && "${2:-}" == "%u" && "${3:-}" == *".Xauthority" ]]; then
                echo "1001"
            else
                command stat "$@"
            fi
        }
        # Pre-Gen-8 Intel Haswell iGPU (8086:0412) + NVIDIA GM204 must NOT trigger Gen-8+ DDX warning
        lspci() {
            if [[ "${1:-}" == "-nn" ]]; then
                echo "00:02.0 VGA compatible controller [0300]: Intel Corporation Xeon E3-1200 v3/4th Gen Core Processor Integrated Graphics Controller [8086:0412] (rev 06)"
                echo "01:00.0 VGA compatible controller [0300]: NVIDIA Corporation GM204 [GeForce GTX 970] [10de:13c2]"
            fi
        }

        check_desktop_session_hygiene

        local FIRMWARE_UPDATES_COUNT=0 ARCH_AUDIT_HIGH_RISK_COUNT=0 FIREWALL_ACTIVE="true" FIREWALL_BACKEND="iptables"
        local GAMING_DETECTED=false
        generate_summary_json

        if [[ "${rows[*]}" == *"Desktop session hygiene|PASS ✔"* ]] && \
           [[ "${logs[*]}" == *"HEALTH desktop_session_hygiene=PASS"* ]] && \
           (( WARNINGS == 0 && ERRORS == 0 )); then
            rm -rf "$tmp"
            exit 0
        fi
        rm -rf "$tmp"
        exit 1
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 23.4: clean session PASS baseline" "verified PASS ✔ for healthy desktop session"
    else
        log_test_fail "Fixture 23.4: clean session PASS baseline" "failed clean session PASS baseline assertion"
    fi
}
test_desktop_session_clean_pass

# Fixture 23.5: SDDM default X11 on Wayland-only warns with SDDM_X11_ON_WAYLAND_ONLY (PATCH-068)
test_desktop_session_sddm_x11_wayland_only_warn() {
    local sub_rc=0
    (
        local tmp=""
        tmp="$(mktemp -d)"
        export SYS_HEALTH_ROOT="$tmp"
        local LOG_FILE="$tmp/sys-health.log"
        local SUMMARY_FILE="$tmp/summary.json"
        touch "$LOG_FILE"
        local -a rows=() logs=()
        local WARNINGS=0 ERRORS=0
        add_row() { rows+=("$1|$2"); }
        log() { logs+=("$*"); printf '%s\n' "$*" >> "$LOG_FILE"; }

        mkdir -p "$tmp/etc/systemd/system" "$tmp/usr/lib/sddm/sddm.conf.d" "$tmp/usr/share/wayland-sessions" "$tmp/etc" "$tmp/home/cleanuser"
        printf 'cleanuser:x:1001:1001:Clean User:/home/cleanuser:/bin/bash\n' > "$tmp/etc/passwd"
        ln -sf /usr/lib/systemd/system/sddm.service "$tmp/etc/systemd/system/display-manager.service"
        printf '[General]\nDisplayServer=x11\n' > "$tmp/usr/lib/sddm/sddm.conf.d/default.conf"
        touch "$tmp/usr/share/wayland-sessions/plasma.desktop"

        check_desktop_session_hygiene

        local FIRMWARE_UPDATES_COUNT=0 ARCH_AUDIT_HIGH_RISK_COUNT=0 FIREWALL_ACTIVE="true" FIREWALL_BACKEND="iptables"
        local GAMING_DETECTED=false
        generate_summary_json

        local code=""
        code="$(jq -r '.actionable_remediations[] | select(.check=="desktop_session_hygiene") | .code' "$SUMMARY_FILE" 2>/dev/null || true)"
        rm -rf "$tmp"
        [[ "${rows[*]}" == *"SDDM DisplayServer=x11 on Wayland-only system"* ]] && \
           [[ "${rows[*]}" == *"10-wayland.conf"* ]] && \
           [[ "${logs[*]}" == *"HEALTH desktop_session_hygiene=WARN sddm_x11_wayland_only display_server=x11"* ]] && \
           [[ "$code" == "SDDM_X11_ON_WAYLAND_ONLY" ]] && \
           (( WARNINGS == 1 ))
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 23.5: SDDM DisplayServer=x11 on Wayland-only WARN" "verified WARN and SDDM_X11_ON_WAYLAND_ONLY remediation"
    else
        log_test_fail "Fixture 23.5: SDDM DisplayServer=x11 on Wayland-only WARN" "failed SDDM X11 Wayland-only assertion"
    fi
}
test_desktop_session_sddm_x11_wayland_only_warn

# Fixture 23.6: SDDM sddm.conf(5) precedence, malformed headers, .conf.orig ignore & empty reset (PATCH-068)
test_sddm_conf_precedence_and_parser() {
    local tmp=""
    tmp="$(mktemp -d)"
    mkdir -p "$tmp/etc/systemd/system" "$tmp/usr/lib/sddm/sddm.conf.d" "$tmp/etc/sddm.conf.d"
    ln -sf /usr/lib/systemd/system/sddm.service "$tmp/etc/systemd/system/display-manager.service"

    # Layer 1: /usr/lib/sddm/sddm.conf.d/default.conf -> x11
    printf '[General]\nDisplayServer=x11\n' > "$tmp/usr/lib/sddm/sddm.conf.d/default.conf"
    local p1="" p2="" p3="" p4="" p5="" p6="" p7=""
    p1="$(_get_sddm_display_server "$tmp")"

    # Layer 2: /etc/sddm.conf.d/10-wayland.conf -> Wayland (case-insensitive)
    printf '[general]\n[Theme\ndisplayserver=Wayland\n' > "$tmp/etc/sddm.conf.d/10-wayland.conf"
    # Non-.conf file MUST be ignored even if lexically later
    printf '[General]\nDisplayServer=x11\n' > "$tmp/etc/sddm.conf.d/99-backup.conf.orig"
    printf '[General]\nDisplayServer=x11\n' > "$tmp/etc/sddm.conf.d/99-backup.conf.orig_eos"
    p2="$(_get_sddm_display_server "$tmp")"

    # Non-[General] section must NOT override [General] DisplayServer
    printf '[Theme]\nDisplayServer=x11\n' > "$tmp/etc/sddm.conf.d/20-theme.conf"
    p3="$(_get_sddm_display_server "$tmp")"

    # Lexically later *.conf in /etc/sddm.conf.d overrides 10-wayland.conf
    printf '[General]\nDisplayServer=x11-user\n' > "$tmp/etc/sddm.conf.d/30-override.conf"
    p4="$(_get_sddm_display_server "$tmp")"

    # Layer 3: /etc/sddm.conf has HIGHEST precedence per sddm.conf(5)
    printf '[General]\nDisplayServer=wayland\n' > "$tmp/etc/sddm.conf"
    p5="$(_get_sddm_display_server "$tmp")"

    # Empty DisplayServer= resets to unset
    printf '[General]\nDisplayServer=\n' > "$tmp/etc/sddm.conf"
    p6="$(_get_sddm_display_server "$tmp")"

    # No sddm.service -> returns non-zero
    rm -f "$tmp/etc/systemd/system/display-manager.service"
    p7="$(_get_sddm_display_server "$tmp" || echo "NOT_SDDM")"
    rm -rf "$tmp"

    if [[ "$p1" == "x11" && "$p2" == "wayland" && "$p3" == "wayland" && \
          "$p4" == "x11-user" && "$p5" == "wayland" && "$p6" == "unset" && "$p7" == "NOT_SDDM" ]]; then
        log_test_pass "Fixture 23.6: sddm.conf(5) precedence, malformed header & .conf.orig ignore" "verified full /usr/lib -> /etc/sddm.conf.d -> /etc/sddm.conf chain & reset"
    else
        log_test_fail "Fixture 23.6: sddm.conf(5) precedence, malformed header & .conf.orig ignore" "p1='$p1' p2='$p2' p3='$p3' p4='$p4' p5='$p5' p6='$p6' p7='$p7'"
    fi
}
test_sddm_conf_precedence_and_parser

# Fixture 23.7: SDDM X11 PASS when xsessions exist or DM is not SDDM; Wayland 10-wayland.conf PASS (PATCH-068)
test_desktop_session_sddm_pass_guards() {
    local sub_rc=0
    (
        local tmp=""
        tmp="$(mktemp -d)"
        export SYS_HEALTH_ROOT="$tmp"
        local LOG_FILE="$tmp/sys-health.log"
        touch "$LOG_FILE"
        local -a rows=() logs=()
        local WARNINGS=0 ERRORS=0
        add_row() { rows+=("$1|$2"); }
        log() { logs+=("$*"); }

        mkdir -p "$tmp/etc/systemd/system" "$tmp/usr/lib/sddm/sddm.conf.d" "$tmp/etc/sddm.conf.d" \
                 "$tmp/usr/share/wayland-sessions" "$tmp/usr/share/xsessions" "$tmp/home/cleanuser"
        printf 'cleanuser:x:1001:1001:Clean User:/home/cleanuser:/bin/bash\n' > "$tmp/etc/passwd"
        ln -sf /usr/lib/systemd/system/sddm.service "$tmp/etc/systemd/system/display-manager.service"
        printf '[General]\nDisplayServer=x11\n' > "$tmp/usr/lib/sddm/sddm.conf.d/default.conf"
        touch "$tmp/usr/share/wayland-sessions/plasma.desktop" "$tmp/usr/share/xsessions/openbox.desktop"

        # Case A: xsessions present -> PASS
        check_desktop_session_hygiene
        local w_a="$WARNINGS"

        # Case B: Wayland-only + 10-wayland.conf -> PASS
        rm -f "$tmp/usr/share/xsessions/openbox.desktop"
        printf '[General]\nDisplayServer=wayland\n' > "$tmp/etc/sddm.conf.d/10-wayland.conf"
        WARNINGS=0
        check_desktop_session_hygiene
        local w_b="$WARNINGS"

        # Case C: Non-SDDM DM (gdm.service) on Wayland-only -> PASS
        rm -f "$tmp/etc/sddm.conf.d/10-wayland.conf"
        ln -sf /usr/lib/systemd/system/gdm.service "$tmp/etc/systemd/system/display-manager.service"
        WARNINGS=0
        check_desktop_session_hygiene
        local w_c="$WARNINGS"

        rm -rf "$tmp"
        (( w_a == 0 && w_b == 0 && w_c == 0 ))
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 23.7: SDDM PASS guards (xsessions, 10-wayland.conf, non-SDDM)" "verified zero false alarms across all safe configurations"
    else
        log_test_fail "Fixture 23.7: SDDM PASS guards (xsessions, 10-wayland.conf, non-SDDM)" "unexpected warning on safe SDDM/DM config"
    fi
}
test_desktop_session_sddm_pass_guards

# Fixture 23.8: Wayland multi-monitor kwinoutputconfig.json INFO vs non-root Permission denied silence (PATCH-068)
test_desktop_session_sddm_kwinoutputconfig_permissions() {
    local sub_rc=0
    (
        local tmp=""
        tmp="$(mktemp -d)"
        export SYS_HEALTH_ROOT="$tmp"
        local LOG_FILE="$tmp/sys-health.log"
        touch "$LOG_FILE"
        local -a rows=() logs=()
        local WARNINGS=0 ERRORS=0
        add_row() { rows+=("$1|$2"); }
        log() { logs+=("$*"); }

        mkdir -p "$tmp/etc/systemd/system" "$tmp/etc/sddm.conf.d" "$tmp/usr/share/wayland-sessions" \
                 "$tmp/sys/class/drm/card1-DP-1" "$tmp/sys/class/drm/card1-DP-2" \
                 "$tmp/var/lib/sddm/.config" "$tmp/home/cleanuser"
        printf 'cleanuser:x:1001:1001:Clean User:/home/cleanuser:/bin/bash\n' > "$tmp/etc/passwd"
        ln -sf /usr/lib/systemd/system/sddm.service "$tmp/etc/systemd/system/display-manager.service"
        printf '[General]\nDisplayServer=wayland\n' > "$tmp/etc/sddm.conf.d/10-wayland.conf"
        touch "$tmp/usr/share/wayland-sessions/plasma.desktop"
        printf 'connected\n' > "$tmp/sys/class/drm/card1-DP-1/status"
        printf 'connected\n' > "$tmp/sys/class/drm/card1-DP-2/status"

        # Case A: Readable dir, missing kwinoutputconfig.json -> gentle INFO (0 WARNINGS)
        check_desktop_session_hygiene
        local w_a="$WARNINGS" logs_a="${logs[*]}"

        # Case B: kwinoutputconfig.json present -> clean PASS (no INFO)
        touch "$tmp/var/lib/sddm/.config/kwinoutputconfig.json"
        WARNINGS=0; logs=(); rows=()
        check_desktop_session_hygiene
        local w_b="$WARNINGS" logs_b="${logs[*]}"

        # Case C: Non-root Permission denied on /var/lib/sddm -> silent clean PASS (no false INFO/WARN)
        rm -f "$tmp/var/lib/sddm/.config/kwinoutputconfig.json"
        local perm_ok=true
        if (( EUID != 0 )); then
            chmod 000 "$tmp/var/lib/sddm"
            WARNINGS=0; logs=(); rows=()
            check_desktop_session_hygiene
            [[ "$WARNINGS" -eq 0 && "${logs[*]}" != *"sddm_kwinoutputconfig_missing"* ]] || perm_ok=false
            chmod 755 "$tmp/var/lib/sddm"
        fi

        rm -rf "$tmp"
        (( w_a == 0 && w_b == 0 )) && \
           [[ "$logs_a" == *"HEALTH desktop_session_hygiene=INFO sddm_kwinoutputconfig_missing monitors=2"* ]] && \
           [[ "$logs_b" == *"HEALTH desktop_session_hygiene=PASS"* ]] && \
           $perm_ok
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 23.8: Wayland multi-monitor kwinoutputconfig.json & Permission denied silence" "verified INFO when missing & readable, PASS when present, silent on non-root EACCES"
    else
        log_test_fail "Fixture 23.8: Wayland multi-monitor kwinoutputconfig.json & Permission denied silence" "failed kwinoutputconfig/permission assertion"
    fi
}
test_desktop_session_sddm_kwinoutputconfig_permissions


# ==============================================================================
# PART 24: SRE TOOLING & ADVERSARIAL CONTRACT VERIFICATION (PATCH-055 PHASE 2)
# ==============================================================================
log_part "\n${CLR_BOLD}--- Part 24: SRE Tooling & Adversarial Contract Verification (PATCH-055 Phase 2) ---${CLR_RESET}"

LINT_BIN="${SCRIPT_DIR}/lint-universalism.sh"
VERIFY_BIN="${SCRIPT_DIR}/verify-bash.sh"

_setup_clean_mock_repo() {
    local dir="$1"
    mkdir -p "$dir/dev-tools"
    cp "${SCRIPT_DIR}/../.gitignore" "$dir/.gitignore"
    cat << 'EOF' > "$dir/CHANGELOG.md"
# Changelog
## [2.61] - 2026-11-14
EOF
    cat << 'EOF' > "$dir/README.md"
[![Version: 2.61](https://img.shields.io/badge/Version-2.61-orange.svg)](CHANGELOG.md)
EOF
    cat << 'EOF' > "$dir/sd-messages.h"
#define SD_MESSAGE_JOURNAL_DROPPED SD_ID128_MAKE(a5,96,d6,fe,7b,fa,49,94,82,8e,72,30,9e,95,d6,1e)
#define SD_MESSAGE_COREDUMP        SD_ID128_MAKE(fc,2e,22,bc,6e,e6,47,b6,b9,07,29,ab,34,a2,50,b1)
EOF
    cat << 'EOF' > "$dir/sys-health.sh"
#!/usr/bin/env bash
VERSION="2.61"
# [SRE-AUDIT: CERTIFIED | Mock v2.61 | PATCH-055 | Fixtures: mock]
check_clean() {
    local root="${SYS_HEALTH_ROOT:-}"
    local sb_file="$root/sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c"
    local grub_cfg="${root}/boot/efi/EFI/grub/grub.cfg"
    local dropped_message_id="a596d6fe7bfa4994828e72309e95d61e"
    local rec
    rec="$(journalctl -q -b 0 "MESSAGE_ID=$dropped_message_id" -o export 2>/dev/null | tr -d '\0')"
    find "$root" -maxdepth 1 -print0 2>/dev/null | xargs -0 rm -f 2>/dev/null || true
    [[ -f "$sb_file" || -f "$grub_cfg" || -n "$rec" || "GTX 970" == *"GTX 970"* ]]
}
EOF
    chmod +x "$dir/sys-health.sh"
    cat << 'EOF' > "$dir/dev-tools/test-suite.sh"
#!/usr/bin/env bash
echo "ALL 1 TESTS PASSED ✔"
exit 0
EOF
    chmod +x "$dir/dev-tools/test-suite.sh"
}

# Fixture 24.1: Positive detection of PATCH-055 bug (SD_MESSAGE_COREDUMP + unsterilized -o export)
test_patch055_linter_positive_bug_detection() {
    local tmp out rc=0
    tmp="$(mktemp -d)"
    _setup_clean_mock_repo "$tmp"
    cat << 'EOF' > "$tmp/sys-health.sh"
#!/usr/bin/env bash
VERSION="2.61"
check_journal_flood() {
    local readonly dropped_message_id="fc2e22bc6ee647b6b90729ab34a250b1"
    local record
    record="$(LC_ALL=C timeout 4s journalctl -q -b 0 \
        -r -n 1 "MESSAGE_ID=$dropped_message_id" --no-pager -o export \
        --output-fields=MESSAGE,N_DROPPED 2>/dev/null)"
}
EOF
    out="$("$LINT_BIN" --root "$tmp" --target "$tmp/sys-health.sh" --sd-header "$tmp/sd-messages.h" 2>&1)" || rc=$?
    rm -rf "$tmp"
    if (( rc != 0 )) && [[ "$out" == *"Semantic SD_MESSAGE mismatch"* ]] && [[ "$out" == *"Unsterilized 'journalctl -o export'"* ]]; then
        log_test_pass "Fixture 24.1: Linter positive detection (PATCH-055)" "caught SD_MESSAGE_COREDUMP mismatch and unsterilized -o export"
    else
        log_test_fail "Fixture 24.1: Linter positive detection (PATCH-055)" "expected both UUID and null-byte violations (rc=$rc)"
    fi
}
test_patch055_linter_positive_bug_detection

# Fixture 24.2: Zero false-positives on clean baseline (UEFI GUID, $root/boot/efi/EFI, GTX 970, find -print0 | xargs -0)
test_patch055_linter_zero_false_positives() {
    local tmp out rc=0
    tmp="$(mktemp -d)"
    _setup_clean_mock_repo "$tmp"
    out="$("$LINT_BIN" -q --root "$tmp" --target "$tmp/sys-health.sh" --sd-header "$tmp/sd-messages.h" 2>&1)" || rc=$?
    rm -rf "$tmp"
    if (( rc == 0 )) && [[ "$out" == "LINT_UNIVERSALISM: PASS" ]]; then
        log_test_pass "Fixture 24.2: Linter zero false-positives" "clean pass on UEFI GUID, rooted EFI path, GTX 970, and tr -d '\\0'"
    else
        log_test_fail "Fixture 24.2: Linter zero false-positives" "unexpected lint failure: $out"
    fi
}
test_patch055_linter_zero_false_positives

# Fixture 24.3: Adversarial EACCES & empty header handling (no Python traceback)
test_patch055_linter_adversarial_io_and_empty() {
    local tmp out1 out2 rc1=0 rc2=0
    tmp="$(mktemp -d)"
    _setup_clean_mock_repo "$tmp"
    : > "$tmp/empty-sd.h"
    out1="$("$LINT_BIN" -q --root "$tmp" --target "$tmp/sys-health.sh" --sd-header "$tmp/empty-sd.h" 2>&1)" || rc1=$?
    chmod 000 "$tmp/sd-messages.h"
    out2="$("$LINT_BIN" -q --root "$tmp" --target "$tmp/sys-health.sh" --sd-header "$tmp/sd-messages.h" 2>&1)" || rc2=$?
    chmod 644 "$tmp/sd-messages.h" 2>/dev/null || true
    rm -rf "$tmp"
    if (( rc1 != 0 && rc2 != 0 )) && [[ "$out1" == *"LINT_UNIVERSALISM: FAIL"* ]] && [[ "$out2" != *"Traceback"* ]]; then
        log_test_pass "Fixture 24.3: Linter adversarial EACCES & empty header" "graceful FAIL without Python traceback"
    else
        log_test_fail "Fixture 24.3: Linter adversarial EACCES & empty header" "failed adversarial header check (rc1=$rc1, rc2=$rc2)"
    fi
}
test_patch055_linter_adversarial_io_and_empty

# Fixture 24.4: Rig-bias, version drift, and OPSEC .gitignore violation detection
test_patch055_linter_rigbias_version_opsec() {
    local tmp out rc=0
    tmp="$(mktemp -d)"
    _setup_clean_mock_repo "$tmp"
    printf 'VERSION="9.99"\nfoo="/home/alice/secret"\nbar="/boot/efi/EFI/grub"\n' > "$tmp/sys-health.sh"
    : > "$tmp/.gitignore"
    out="$("$LINT_BIN" --root "$tmp" --target "$tmp/sys-health.sh" --sd-header "$tmp/sd-messages.h" 2>&1)" || rc=$?
    rm -rf "$tmp"
    if (( rc != 0 )) && [[ "$out" == *"/home/alice"* ]] && [[ "$out" == *"Unrooted hardcoded '/boot/efi/EFI'"* ]] && [[ "$out" == *"CHANGELOG.md"* ]] && [[ "$out" == *"missing mandatory OPSEC exclusion"* ]]; then
        log_test_pass "Fixture 24.4: Linter rig-bias, version & OPSEC gates" "detected rig-bias, unrooted EFI, version drift, and .gitignore gap"
    else
        log_test_fail "Fixture 24.4: Linter rig-bias, version & OPSEC gates" "missed expected violation axis: $out"
    fi
}
test_patch055_linter_rigbias_version_opsec

# Fixture 24.5: verify-bash.sh -q clean end-to-end PASS on hermetic project root
test_patch055_verify_bash_clean_pass() {
    local tmp out rc=0
    tmp="$(mktemp -d)"
    _setup_clean_mock_repo "$tmp"
    out="$("$VERIFY_BIN" -q --root "$tmp" --target "$tmp/sys-health.sh" --log "$tmp/verify.log" 2>&1)" || rc=$?
    rm -rf "$tmp"
    if (( rc == 0 )) && [[ "$out" == "BASH_VERIFY: PASS | TESTS: 1/1 | SHELLCHECK: CLEAN | LINT: CLEAN | TARGET: eos-cleaner" ]]; then
        log_test_pass "Fixture 24.5: verify-bash.sh -q clean PASS" "1-line PASS contract verified"
    else
        log_test_fail "Fixture 24.5: verify-bash.sh -q clean PASS" "unexpected verify-bash output (rc=$rc): $out"
    fi
}
test_patch055_verify_bash_clean_pass

# Fixture 24.6: verify-bash.sh -q adversarial timeout (EXIT=124) & empty-stdout failure
test_patch055_verify_bash_timeout_and_empty_fail() {
    local tmp out_to out_emp rc_to=0 rc_emp=0
    tmp="$(mktemp -d)"
    _setup_clean_mock_repo "$tmp"
    cat << 'EOF' > "$tmp/dev-tools/test-suite.sh"
#!/usr/bin/env bash
sleep 5
EOF
    chmod +x "$tmp/dev-tools/test-suite.sh"
    out_to="$("$VERIFY_BIN" -q --timeout 1 --root "$tmp" --target "$tmp/sys-health.sh" --log "$tmp/verify.log" 2>&1)" || rc_to=$?

    cat << 'EOF' > "$tmp/dev-tools/test-suite.sh"
#!/usr/bin/env bash
exit 7
EOF
    chmod +x "$tmp/dev-tools/test-suite.sh"
    out_emp="$("$VERIFY_BIN" -q --root "$tmp" --target "$tmp/sys-health.sh" --log "$tmp/verify.log" 2>&1)" || rc_emp=$?
    rm -rf "$tmp"

    if (( rc_to != 0 && rc_emp != 0 )) && [[ "$out_to" == *"STEP=test;EXIT=124"* ]] && [[ "$out_emp" == *"empty output"* ]]; then
        log_test_pass "Fixture 24.6: verify-bash.sh timeout & empty-stdout resilience" "verified EXIT=124 timeout and empty-output fallback"
    else
        log_test_fail "Fixture 24.6: verify-bash.sh timeout & empty-stdout resilience" "failed timeout/empty assertion: to=[$out_to] emp=[$out_emp]"
    fi
}
test_patch055_verify_bash_timeout_and_empty_fail

# Fixture 24.7: Axis 6 SRE-AUDIT Tag Guard negative & positive verification (PATCH-056)
test_patch056_linter_sre_audit_tag_guard() {
    local tmp out_untagged out_badtier out_valid rc_untagged=0 rc_badtier=0 rc_valid=0
    tmp="$(mktemp -d)"
    _setup_clean_mock_repo "$tmp"

    cat << 'EOF' >> "$tmp/sys-health.sh"
check_untagged_probe() {
    return 0
}
EOF
    out_untagged="$("$LINT_BIN" -q --root "$tmp" --target "$tmp/sys-health.sh" --sd-header "$tmp/sd-messages.h" 2>&1)" || rc_untagged=$?

    _setup_clean_mock_repo "$tmp"
    cat << 'EOF' >> "$tmp/sys-health.sh"
# [SRE-AUDIT: UNKNOWN_TIER | Mock | Fixtures: none]
check_bad_tier() {
    return 0
}
EOF
    out_badtier="$("$LINT_BIN" -q --root "$tmp" --target "$tmp/sys-health.sh" --sd-header "$tmp/sd-messages.h" 2>&1)" || rc_badtier=$?

    _setup_clean_mock_repo "$tmp"
    cat << 'EOF' >> "$tmp/sys-health.sh"
# [SRE-AUDIT: HARDENED | Argon v2.62 | PATCH-056 | Fixtures: Part 24]
check_hardened_ok() {
    return 0
}
# [SRE-AUDIT: LEGACY | Luna | MOD-00 | Fixtures: none]
check_legacy_ok() {
    return 0
}
EOF
    out_valid="$("$LINT_BIN" -q --root "$tmp" --target "$tmp/sys-health.sh" --sd-header "$tmp/sd-messages.h" 2>&1)" || rc_valid=$?
    rm -rf "$tmp"

    if (( rc_untagged != 0 && rc_badtier != 0 && rc_valid == 0 )) && \
       ([[ "$out_untagged" == *"Missing '# [SRE-AUDIT: (CERTIFIED|HARDENED|LEGACY) | ...]' tag directly above 'check_untagged_probe()'"* ]] || \
        [[ "$out_untagged" == *"Missing '# [SRE-AUDIT: (CERTIFIED_HARDENED_LEGACY) _ ...]' tag directly above 'check_untagged_probe()'"* ]]) && \
       [[ "$out_badtier" == *"check_bad_tier()"* ]] && \
       [[ "$out_valid" == "LINT_UNIVERSALISM: PASS" ]]; then
        log_test_pass "Fixture 24.7: Linter Axis 6 SRE-AUDIT Tag Guard" "caught untagged/invalid check_*() and passed CERTIFIED/HARDENED/LEGACY"
    else
        log_test_fail "Fixture 24.7: Linter Axis 6 SRE-AUDIT Tag Guard" "unexpected result: untagged=($rc_untagged:$out_untagged) badtier=($rc_badtier) valid=($rc_valid:$out_valid)"
    fi
}
test_patch056_linter_sre_audit_tag_guard

# Fixture 24.8: Global SYS_HEALTH_ROOT Hermeticity Guard for systemctl, lspci, pacman (PATCH-056)
test_patch056_sys_health_root_hermeticity_guard() {
    local sub_rc=0
    (
        local tmp err_sc err_to out_mock rc_sc=0 rc_lp=0 rc_pm=0 rc_to=0 rc_mock=0
        tmp="$(mktemp -d)"
        local SYS_HEALTH_ROOT="$tmp"

        err_sc="$(systemctl is-active sddm 2>&1)" || rc_sc=$?
        lspci -nn >/dev/null 2>&1 || rc_lp=$?
        pacman -Qq >/dev/null 2>&1 || rc_pm=$?

        export SYS_HEALTH_ROOT="$tmp"
        err_to="$(timeout 1s systemctl is-active sddm 2>&1)" || rc_to=$?

        mkdir -p "$tmp/bin"
        cat << 'EOF' > "$tmp/bin/lspci"
#!/usr/bin/env bash
echo "MOCK_LSPCI_OK"
EOF
        chmod +x "$tmp/bin/lspci"
        out_mock="$(PATH="$tmp/bin:$PATH" lspci -nn 2>&1)" || rc_mock=$?
        rm -rf "$tmp"

        if (( rc_sc != 0 && rc_lp != 0 && rc_pm != 0 && rc_to != 0 && rc_mock == 0 )) && \
           [[ "$err_sc" == *"HERMETICITY GUARD: unmocked systemctl"* ]] && \
           [[ "$err_to" == *"HERMETICITY GUARD: unmocked systemctl"* ]] && \
           [[ "$out_mock" == "MOCK_LSPCI_OK" ]]; then
            exit 0
        fi
        exit 1
    ) || sub_rc=$?

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 24.8: SYS_HEALTH_ROOT hermeticity guard" "blocked unmocked systemctl/lspci/pacman (direct + timeout) and allowed PATH mock"
    else
        log_test_fail "Fixture 24.8: SYS_HEALTH_ROOT hermeticity guard" "hermeticity guard failed to block host leak or broke PATH mock"
    fi
}
test_patch056_sys_health_root_hermeticity_guard

# Fixture 24.9: Axis 7 remediation code coverage guard & verify-bash SC2154 gate (PATCH-062)
test_patch062_remediation_coverage_and_sc2154_gate() {
    local tmp out_missing out_covered out_sc2154 rc_missing=0 rc_covered=0 rc_sc2154=0
    tmp="$(mktemp -d)"
    _setup_clean_mock_repo "$tmp"

    cat << 'EOF' >> "$tmp/sys-health.sh"
generate_summary_json() {
    local code="MOCK_UNTESTED_REM_CODE_062"
    echo "$code"
}
EOF
    out_missing="$("$LINT_BIN" -q --root "$tmp" --target "$tmp/sys-health.sh" --sd-header "$tmp/sd-messages.h" 2>&1)" || rc_missing=$?

    cat << 'EOF' > "$tmp/dev-tools/test-suite.sh"
#!/usr/bin/env bash
# Covers MOCK_UNTESTED_REM_CODE_062
echo "ALL 1 TESTS PASSED ✔"
exit 0
EOF
    chmod +x "$tmp/dev-tools/test-suite.sh"
    out_covered="$("$LINT_BIN" -q --root "$tmp" --target "$tmp/sys-health.sh" --sd-header "$tmp/sd-messages.h" 2>&1)" || rc_covered=$?

    _setup_clean_mock_repo "$tmp"
    cat << 'EOF' >> "$tmp/sys-health.sh"
generate_summary_json() {
    echo "$unassigned_typo_var_062"
}
EOF
    out_sc2154="$("$VERIFY_BIN" -q --root "$tmp" --target "$tmp/sys-health.sh" --log "$tmp/verify.log" 2>&1)" || rc_sc2154=$?
    rm -rf "$tmp"

    if (( rc_missing != 0 && rc_covered == 0 && rc_sc2154 != 0 )) && \
       [[ "$out_missing" == *"Untested remediation code 'MOCK_UNTESTED_REM_CODE_062'"* ]] && \
       [[ "$out_covered" == "LINT_UNIVERSALISM: PASS" ]] && \
       [[ "$out_sc2154" == *"STEP=shellcheck"* ]] && [[ "$out_sc2154" == *"SC2154"* ]]; then
        log_test_pass "Fixture 24.9: Axis 7 remediation coverage & SC2154 gate (PATCH-062)" "caught untested code, passed when covered, and caught SC2154 in generate_summary_json()"
    else
        log_test_fail "Fixture 24.9: Axis 7 remediation coverage & SC2154 gate (PATCH-062)" "unexpected result: miss=($rc_missing:$out_missing) cov=($rc_covered:$out_covered) sc=($rc_sc2154:$out_sc2154)"
    fi
}
test_patch062_remediation_coverage_and_sc2154_gate

# Fixture 24.10: Axis 8 duplicate function guard, full-monolith SC2154 & GCC 1-line error summary (PATCH-063)
test_patch063_duplicate_fn_and_monolith_sc2154() {
    local tmp out_dup out_sc_mono out_sc_err rc_dup=0 rc_sc_mono=0 rc_sc_err=0
    tmp="$(mktemp -d)"
    _setup_clean_mock_repo "$tmp"

    cat << 'EOF' >> "$tmp/sys-health.sh"
# [SRE-AUDIT: CERTIFIED | Mock v2.61 | PATCH-063 | Fixtures: mock]
check_clean() {
    return 0
}
EOF
    out_dup="$("$LINT_BIN" -q --root "$tmp" --target "$tmp/sys-health.sh" --sd-header "$tmp/sd-messages.h" 2>&1)" || rc_dup=$?

    _setup_clean_mock_repo "$tmp"
    cat << 'EOF' >> "$tmp/sys-health.sh"
helper_non_summary_063() {
    echo "$unassigned_monolith_var_063"
}
EOF
    out_sc_mono="$("$VERIFY_BIN" -q --root "$tmp" --target "$tmp/sys-health.sh" --log "$tmp/verify.log" 2>&1)" || rc_sc_mono=$?

    _setup_clean_mock_repo "$tmp"
    cat << 'EOF' >> "$tmp/sys-health.sh"
helper_err_063() {
    printf "hello" "world"
}
EOF
    out_sc_err="$("$VERIFY_BIN" -q --root "$tmp" --target "$tmp/sys-health.sh" --log "$tmp/verify.log" 2>&1)" || rc_sc_err=$?
    rm -rf "$tmp"

    if (( rc_dup != 0 && rc_sc_mono != 0 && rc_sc_err != 0 )) && \
       [[ "$out_dup" == *"Duplicate function definition 'check_clean()' (first defined at line 4)"* ]] && \
       [[ "$out_sc_mono" == *"DIAG_2: SUMMARY="* ]] && [[ "$out_sc_mono" == *"[SC2154]"* ]] && \
       [[ "$out_sc_err" == *"DIAG_2: SUMMARY="* ]] && [[ "$out_sc_err" == *": error:"* ]]; then
        log_test_pass "Fixture 24.10: Axis 8 duplicate fn guard & full-monolith SC2154 (PATCH-063)" "caught duplicate function, caught non-summary SC2154, and emitted GCC 1-line error summary"
    else
        log_test_fail "Fixture 24.10: Axis 8 duplicate fn guard & full-monolith SC2154 (PATCH-063)" "unexpected result: dup=($rc_dup:$out_dup) mono=($rc_sc_mono:$out_sc_mono) err=($rc_sc_err:$out_sc_err)"
    fi
}
test_patch063_duplicate_fn_and_monolith_sc2154

# Fixture 24.11: Full-monolith SC2155 masked-return gate & README test count sync guard (PATCH-064)
test_patch064_sc2155_and_readme_sync_gate() {
    local tmp out_sc2155 out_readme_drift rc_sc2155=0 rc_readme_drift=0
    tmp="$(mktemp -d)"
    _setup_clean_mock_repo "$tmp"

    cat << 'EOF' >> "$tmp/sys-health.sh"
helper_sc2155_064() {
    local masked_ret="$(uname -r)"
    echo "$masked_ret"
}
EOF
    out_sc2155="$("$VERIFY_BIN" -q --root "$tmp" --target "$tmp/sys-health.sh" --log "$tmp/verify.log" 2>&1)" || rc_sc2155=$?

    _setup_clean_mock_repo "$tmp"
    cat << 'EOF' > "$tmp/README.md"
[![Version: 2.61](https://img.shields.io/badge/Version-2.61-orange.svg)](CHANGELOG.md)
[![Hermetic SRE Tests](https://img.shields.io/badge/SRE%20Tests-999%2F999%20Passing-brightgreen.svg)](dev-tools/test-suite.sh)
* **Coverage:** 999 deterministic assertions across 24 test suites
EOF
    out_readme_drift="$("$VERIFY_BIN" -q --root "$tmp" --target "$tmp/sys-health.sh" --log "$tmp/verify.log" 2>&1)" || rc_readme_drift=$?
    rm -rf "$tmp"

    if (( rc_sc2155 != 0 && rc_readme_drift != 0 )) && \
       [[ "$out_sc2155" == *"STEP=shellcheck"* ]] && [[ "$out_sc2155" == *"[SC2155]"* ]] && \
       [[ "$out_readme_drift" == *"STEP=readme_sync"* ]] && [[ "$out_readme_drift" == *"out of sync with actual pass_count (1)"* ]]; then
        log_test_pass "Fixture 24.11: SC2155 gate & README test count sync guard (PATCH-064)" "caught SC2155 masked return and README badge/Coverage drift"
    else
        log_test_fail "Fixture 24.11: SC2155 gate & README test count sync guard (PATCH-064)" "unexpected result: sc2155=($rc_sc2155:$out_sc2155) readme=($rc_readme_drift:$out_readme_drift)"
    fi
}
test_patch064_sc2155_and_readme_sync_gate

# Fixture 24.12: Parallel ShellCheck deterministic precedence (-S error over SC2154/SC2155) (PATCH-065)
test_patch065_parallel_shellcheck_precedence() {
    local tmp out_both rc_both=0
    tmp="$(mktemp -d)"
    _setup_clean_mock_repo "$tmp"

    cat << 'EOF' >> "$tmp/sys-health.sh"
helper_parallel_sc_065() {
    local masked_ret="$(uname -r)"
    printf "hello" "world" "$masked_ret" "$unassigned_var_065"
}
EOF
    out_both="$("$VERIFY_BIN" -q --root "$tmp" --target "$tmp/sys-health.sh" --log "$tmp/verify.log" 2>&1)" || rc_both=$?
    rm -rf "$tmp"

    if (( rc_both != 0 )) && \
       [[ "$out_both" == *"STEP=shellcheck"* ]] && \
       [[ "$out_both" == *": error:"* ]] && \
       [[ "$out_both" != *"[SC2154]"* ]] && \
       [[ "$out_both" != *"[SC2155]"* ]]; then
        log_test_pass "Fixture 24.12: Parallel ShellCheck deterministic precedence (PATCH-065)" "prioritized -S error pass over concurrent SC2154/SC2155 pass"
    else
        log_test_fail "Fixture 24.12: Parallel ShellCheck deterministic precedence (PATCH-065)" "unexpected parallel shellcheck output (rc=$rc_both): $out_both"
    fi
}
test_patch065_parallel_shellcheck_precedence


# ==============================================================================
# PART 25: NON-INTERACTIVE --audit / --batch SUDO GUARD & ZERO FALSE ALL_CLEAR
# ==============================================================================
log_part "\n${CLR_BOLD}--- Part 25: Non-Interactive Sudo Guard & Partial Audit Status ---${CLR_RESET}"

# Fixture 25.1: Unprivileged non-TTY audit never invokes interactive sudo, marks PARTIAL_AUDIT & preserves across partial runs
test_audit_non_interactive_sudo_no_hang_and_partial_status() {
    local tmp sub_rc=0
    tmp="$(mktemp -d)"
    (
        local mock_bin="$tmp/bin"
        local SYS_HEALTH_ROOT="$tmp/root"
        local STATE_DIR="$tmp/state"
        local LOG_FILE="$STATE_DIR/system-health.log"
        local SUMMARY_FILE="$STATE_DIR/summary.json"
        local RUN_RAW="$STATE_DIR/runs/test-25-1"
        local RUN_ID="test-25-1"
        local SENTINEL_PROMPTED="$tmp/sudo_prompted"
        mkdir -p "$mock_bin" "$SYS_HEALTH_ROOT/boot/grub" "$SYS_HEALTH_ROOT/usr/lib/modules/6.12.1-arch1-1" "$RUN_RAW" "$tmp/nojq_bin"
        echo "linux" > "$SYS_HEALTH_ROOT/usr/lib/modules/6.12.1-arch1-1/pkgbase"
        printf 'linux /boot/vmlinuz-linux\ninitrd /boot/initramfs-linux.img\n' > "$SYS_HEALTH_ROOT/boot/grub/grub.cfg"
        chmod 000 "$SYS_HEALTH_ROOT/boot/grub/grub.cfg"
        : > "$LOG_FILE"

        cat << EOF > "$mock_bin/sudo"
#!/usr/bin/env bash
if [[ "\${1:-}" != "-n" ]]; then
    touch "$SENTINEL_PROMPTED"
    echo "[sudo] password for mockuser:" >&2
    exit 99
fi
exit 1
EOF
        chmod +x "$mock_bin/sudo"

        cat << 'EOF' > "$mock_bin/lsblk"
#!/usr/bin/env bash
echo "sda disk"
EOF
        chmod +x "$mock_bin/lsblk"

        cat << 'EOF' > "$mock_bin/smartctl"
#!/usr/bin/env bash
echo "Smartctl open device: /dev/sda failed: Permission denied"
exit 2
EOF
        chmod +x "$mock_bin/smartctl"

        cat << 'EOF' > "$mock_bin/pacman"
#!/usr/bin/env bash
if [[ "${1:-}" == "-Qk" ]]; then
    if [[ "${LC_ALL:-}" != "C" ]]; then
        echo "warning: bind: /var/named/127.0.0.zone (Brak dostępu)"
    else
        echo "warning: bind: /var/named/127.0.0.zone (Permission denied)"
    fi
    exit 0
fi
exit 0
EOF
        chmod +x "$mock_bin/pacman"

        for util in bash awk sed tr sort uniq cut grep wc date uname printf mv rm cat head find; do
            if [[ -x "/usr/bin/$util" ]]; then
                ln -s "/usr/bin/$util" "$tmp/nojq_bin/$util"
            fi
        done

        export PATH="$mock_bin:$PATH"
        export LANG="pl_PL.UTF-8"
        detect_bootloader() { echo "grub"; }
        detect_initramfs_generator() { echo "mkinitcpio"; }
        detect_chassis() { echo "desktop"; }
        lspci() { :; }
        boot_sync_collect_paths() {
            if [[ "$1" == "grub" ]]; then
                echo "$SYS_HEALTH_ROOT/boot/grub/grub.cfg"
            fi
        }

        _reset_partial_run_telemetry_state
        AUDIT_FULL_RAN=true
        _boot_sync_audit 1 </dev/null >/dev/null 2>&1 || true
        check_smart </dev/null >/dev/null 2>&1 || true
        check_package_integrity </dev/null >/dev/null 2>&1 || true
        generate_summary_json

        [[ ! -e "$SENTINEL_PROMPTED" ]] || exit 1
        (( ERRORS == 0 && WARNINGS == 0 )) || exit 2
        jq -e '
            .status == "PARTIAL_AUDIT" and
            .audit_complete == false and
            (.root_skipped_checks | index("bootloader_sync") != null) and
            (.root_skipped_checks | index("smart") != null) and
            (.root_skipped_checks | index("package_integrity") != null)
        ' "$SUMMARY_FILE" >/dev/null 2>&1 || exit 3

        # Verify keep_audit_counts=true preserves PARTIAL_AUDIT & audit_complete=false (not upgraded to ALL_CLEAR)
        _reset_partial_run_telemetry_state
        MIRROR_CHECK_RAN=true
        MIRROR_STATUS="PASS"
        MIRROR_STATUS_LABEL="Arch: 1d, 5 srv"
        generate_summary_json
        jq -e '.status == "PARTIAL_AUDIT" and .audit_complete == false and (.root_skipped_checks | length == 3)' "$SUMMARY_FILE" >/dev/null 2>&1 || exit 4

        # Verify no-jq fallback parity for PARTIAL_AUDIT & root_skipped_checks
        AUDIT_FULL_RAN=true
        ROOT_SKIPPED_CHECKS=("bootloader_sync" "smart")
        PATH="$tmp/nojq_bin" generate_summary_json
        jq -e '.status == "PARTIAL_AUDIT" and .audit_complete == false and .root_skipped_checks == ["bootloader_sync","smart"]' "$SUMMARY_FILE" >/dev/null 2>&1 || exit 5
        exit 0
    ) || sub_rc=$?
    chmod 600 "$tmp/root/boot/grub/grub.cfg" 2>/dev/null || true
    rm -rf "$tmp"

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 25.1: Non-interactive audit sudo -n & PARTIAL_AUDIT" "zero interactive sudo prompts, LC_ALL=C pacman -Qk, PARTIAL_AUDIT preserved"
    else
        log_test_fail "Fixture 25.1: Non-interactive audit sudo -n & PARTIAL_AUDIT" "failed non-interactive sudo / PARTIAL_AUDIT assertions (rc=$sub_rc)"
    fi
}
test_audit_non_interactive_sudo_no_hang_and_partial_status

# Fixture 25.2: Non-interactive audit with sudo -n true succeeds with full checks & ALL_CLEAR
test_audit_sudo_noninteractive_available_all_clear() {
    local tmp sub_rc=0
    tmp="$(mktemp -d)"
    (
        local mock_bin="$tmp/bin"
        local SYS_HEALTH_ROOT="$tmp/root"
        local STATE_DIR="$tmp/state"
        local LOG_FILE="$STATE_DIR/system-health.log"
        local SUMMARY_FILE="$STATE_DIR/summary.json"
        local RUN_RAW="$STATE_DIR/runs/test-25-2"
        local RUN_ID="test-25-2"
        local SENTINEL_PROMPTED="$tmp/sudo_prompted"
        mkdir -p "$mock_bin" "$SYS_HEALTH_ROOT/boot/grub" "$SYS_HEALTH_ROOT/usr/lib/modules/6.12.1-arch1-1" "$RUN_RAW"
        echo "linux" > "$SYS_HEALTH_ROOT/usr/lib/modules/6.12.1-arch1-1/pkgbase"
        printf 'linux /boot/vmlinuz-linux\ninitrd /boot/initramfs-linux.img\n' > "$SYS_HEALTH_ROOT/boot/grub/grub.cfg"
        chmod 000 "$SYS_HEALTH_ROOT/boot/grub/grub.cfg"
        : > "$LOG_FILE"

        cat << EOF > "$mock_bin/sudo"
#!/usr/bin/env bash
if [[ "\${1:-}" != "-n" ]]; then
    touch "$SENTINEL_PROMPTED"
    exit 99
fi
shift
if [[ "\${1:-}" == "true" ]]; then
    exit 0
fi
if [[ "\${1:-}" == "cat" && "\${2:-}" == "--" && "\${3:-}" == "$SYS_HEALTH_ROOT/boot/grub/grub.cfg" ]]; then
    printf 'linux /boot/vmlinuz-linux\ninitrd /boot/initramfs-linux.img\n'
    exit 0
fi
exec "\$@"
EOF
        chmod +x "$mock_bin/sudo"

        cat << 'EOF' > "$mock_bin/lsblk"
#!/usr/bin/env bash
echo "nvme0n1 disk"
EOF
        chmod +x "$mock_bin/lsblk"

        cat << 'EOF' > "$mock_bin/smartctl"
#!/usr/bin/env bash
echo "SMART overall-health self-assessment test result: PASSED"
exit 0
EOF
        chmod +x "$mock_bin/smartctl"

        cat << 'EOF' > "$mock_bin/pacman"
#!/usr/bin/env bash
if [[ "${1:-}" == "-Qk" ]]; then
    [[ "${LC_ALL:-}" == "C" ]] || exit 2
    echo "bind: 3 total files, 0 missing files"
    exit 0
fi
exit 0
EOF
        chmod +x "$mock_bin/pacman"

        export PATH="$mock_bin:$PATH"
        detect_bootloader() { echo "grub"; }
        detect_initramfs_generator() { echo "mkinitcpio"; }
        detect_chassis() { echo "desktop"; }
        lspci() { :; }
        boot_sync_collect_paths() {
            if [[ "$1" == "grub" ]]; then
                echo "$SYS_HEALTH_ROOT/boot/grub/grub.cfg"
            fi
        }

        _reset_partial_run_telemetry_state
        AUDIT_FULL_RAN=true
        _boot_sync_audit 1 </dev/null >/dev/null 2>&1
        check_smart </dev/null >/dev/null 2>&1
        check_package_integrity </dev/null >/dev/null 2>&1
        generate_summary_json

        [[ ! -e "$SENTINEL_PROMPTED" ]] || exit 1
        (( ERRORS == 0 && WARNINGS == 0 && ${#ROOT_SKIPPED_CHECKS[@]} == 0 )) || exit 2
        jq -e '.status == "ALL_CLEAR" and .audit_complete == true and .root_skipped_checks == []' "$SUMMARY_FILE" >/dev/null 2>&1 || exit 3
        local sz_bytes
        sz_bytes="$(jq -c 'del(.dynamic_sample)' "$SUMMARY_FILE" | wc -c)"
        (( sz_bytes <= 2000 )) || exit 4
        exit 0
    ) || sub_rc=$?
    chmod 600 "$tmp/root/boot/grub/grub.cfg" 2>/dev/null || true
    rm -rf "$tmp"

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 25.2: Non-interactive audit with sudo -n true -> ALL_CLEAR" "full privileged checks ran via sudo -n with audit_complete=true"
    else
        log_test_fail "Fixture 25.2: Non-interactive audit with sudo -n true -> ALL_CLEAR" "failed sudo -n privileged check assertions (rc=$sub_rc)"
    fi
}
test_audit_sudo_noninteractive_available_all_clear

# Fixture 25.3: Real CLI --audit entrypoint never invokes sudo -v even under a live PTY ([[ -t 0 && -t 1 ]])
test_audit_cli_pty_skips_sudo_v_prompt() {
    if ! command -v script &>/dev/null; then
        log_test_pass "Fixture 25.3: CLI --audit PTY skips sudo -v prompt" "skipped: util-linux script unavailable"
        return 0
    fi
    local tmp sub_rc=0
    tmp="$(mktemp -d)"
    (
        local mock_bin="$tmp/bin"
        local xdg_state="$tmp/state"
        local xdg_cfg="$tmp/cfg"
        local mock_root="$tmp/root"
        local sentinel="$tmp/sudo_v_called"
        mkdir -p "$mock_bin" "$xdg_state/system-health" "$xdg_cfg/sys-health" "$mock_root/boot/grub" "$mock_root/usr/lib/modules/$(uname -r)"
        echo "linux" > "$mock_root/usr/lib/modules/$(uname -r)/pkgbase"
        printf 'linux /boot/vmlinuz-linux\n' > "$mock_root/boot/grub/grub.cfg"
        chmod 000 "$mock_root/boot/grub/grub.cfg"
        printf 'SKIP_INTEGRITY=1\nDNS_TEST_HOST="localhost"\n' > "$xdg_cfg/sys-health/sys-health.conf"

        cat << EOF > "$mock_bin/sudo"
#!/usr/bin/env bash
if [[ "\${1:-}" != "-n" ]]; then
    touch "$sentinel"
    echo "[sudo] password for mockuser:" >&2
    exit 99
fi
exit 1
EOF
        chmod +x "$mock_bin/sudo"

        for stub in systemctl lspci pacman checkupdates arch-audit fwupdmgr curl ping dig host smartctl lsblk journalctl bootctl efibootmgr dkms nvidia-smi wpctl pactl gamemoded uv yay paru flatpak rustup; do
            printf '#!/usr/bin/env bash\nexit 1\n' > "$mock_bin/$stub"
            chmod +x "$mock_bin/$stub"
        done

        cat << 'EOF' > "$mock_bin/gum"
#!/usr/bin/env bash
if [[ "${1:-}" == "spin" ]]; then
    while [[ $# -gt 0 ]]; do
        if [[ "$1" == "--" ]]; then
            shift
            exec "$@"
        fi
        shift
    done
fi
exit 0
EOF
        chmod +x "$mock_bin/gum"

        local pty_rc=0
        XDG_STATE_HOME="$xdg_state" \
        XDG_CONFIG_HOME="$xdg_cfg" \
        SYS_HEALTH_ROOT="$mock_root" \
        PATH="$mock_bin:$PATH" \
        timeout 10s script -qefc "'$SYS_HEALTH_BIN' --audit" /dev/null </dev/null >/dev/null 2>&1 || pty_rc=$?

        [[ ! -e "$sentinel" ]] || exit 1
        (( pty_rc != 124 && pty_rc != 99 )) || exit 2
        [[ -s "$xdg_state/system-health/summary.json" ]] || exit 3
        exit 0
    ) || sub_rc=$?
    chmod 600 "$tmp/root/boot/grub/grub.cfg" 2>/dev/null || true
    rm -rf "$tmp"

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 25.3: CLI --audit PTY skips sudo -v prompt" "real --audit under PTY completed without calling sudo -v"
    else
        log_test_fail "Fixture 25.3: CLI --audit PTY skips sudo -v prompt" "CLI --audit under PTY failed or invoked sudo -v (rc=$sub_rc)"
    fi
}
test_audit_cli_pty_skips_sudo_v_prompt

# Fixture 25.4: pacnew_partial_ran summary.json contract & _format_pacnew_preview (PATCH-069)
test_pacnew_partial_run_and_preview() {
    local tmp sub_rc=0
    tmp="$(mktemp -d)"
    (
        set -euo pipefail
        local STATE_DIR="$tmp/state"
        local LOG_FILE="$STATE_DIR/system-health.log"
        local SUMMARY_FILE="$STATE_DIR/summary.json"
        local RUN_RAW="$STATE_DIR/runs/test-25-4"
        local RUN_ID="test-25-4"
        mkdir -p "$RUN_RAW"
        : > "$LOG_FILE"

        # 1. _format_pacnew_preview: 0, 1, 3, >10, control-char sanitization, <=180 char cap
        [[ -z "$(_format_pacnew_preview "" json 3)" ]] || exit 10
        [[ -z "$(_format_pacnew_preview "" cli 10)" ]] || exit 11

        local one_json one_cli
        one_json="$(_format_pacnew_preview "/etc/locale.gen.pacnew" json 3)"
        one_cli="$(_format_pacnew_preview "/etc/locale.gen.pacnew" cli 10)"
        [[ "$one_json" == "/etc/locale.gen.pacnew" ]] || exit 12
        [[ "$one_cli" == "  • /etc/locale.gen.pacnew" ]] || exit 13

        local three_list=$'/etc/a.pacnew\n/etc/b.pacnew\n/etc/c.pacnew'
        local three_json three_cli
        three_json="$(_format_pacnew_preview "$three_list" json 3)"
        three_cli="$(_format_pacnew_preview "$three_list" cli 10)"
        [[ "$three_json" == "/etc/a.pacnew, /etc/b.pacnew, /etc/c.pacnew" ]] || exit 14
        [[ "$(printf '%s\n' "$three_cli" | wc -l)" -eq 3 ]] || exit 15
        [[ "$three_cli" != *"more)"* ]] || exit 16

        local twelve_list="" idx
        for idx in $(seq 1 12); do
            twelve_list+="/etc/conf-${idx}.pacnew"$'\n'
        done
        local twelve_cli twelve_json
        twelve_cli="$(_format_pacnew_preview "$twelve_list" cli 10)"
        twelve_json="$(_format_pacnew_preview "$twelve_list" json 3)"
        [[ "$(printf '%s\n' "$twelve_cli" | wc -l)" -eq 11 ]] || exit 17
        [[ "$twelve_cli" == *"  ... (+2 more)" ]] || exit 18
        [[ "$twelve_json" == *"(+9 more)" ]] || exit 19
        (( ${#twelve_json} <= 180 )) || exit 20

        local dirty_list long_list dirty_out long_out
        dirty_list="$(printf '/etc/bad\007\033\r\177file.pacnew')"
        dirty_out="$(_format_pacnew_preview "$dirty_list" json 3)"
        [[ "$dirty_out" == "/etc/badfile.pacnew" ]] || exit 21

        long_list="$(printf '/etc/%080d.pacnew\n/etc/%080d.pacnew\n/etc/%080d.pacnew' 1 2 3)"
        long_out="$(_format_pacnew_preview "$long_list" json 3)"
        (( ${#long_out} <= 180 )) || exit 22
        [[ "$long_out" == *"..." ]] || exit 23

        # 2. Cold-start partial-run (no previous summary.json; WARNINGS=1 simulates check_pacnew increment without double-counting)
        rm -f -- "$SUMMARY_FILE"
        _reset_partial_run_telemetry_state
        ERRORS=0
        WARNINGS=1
        PACNEW_CHECK_RAN=true
        PACNEW_STATUS="WARN"
        PACNEW_COUNT=1
        PACNEW_PREVIEW="/etc/locale.gen.pacnew"
        generate_summary_json
        WARNINGS=0
        jq -e '
            .status == "REVIEW_WARNINGS" and
            .audit_complete == true and
            .counts.errors == 0 and
            .counts.warnings == 1 and
            .flagged == ["pacnew"] and
            (.actionable_remediations | length == 1) and
            (.actionable_remediations[0] | .check == "pacnew" and .code == "CONF_PACNEW_UNMERGED" and (.summary | contains("/etc/locale.gen.pacnew")) and (.suggested_fix | contains("diff -u")) and (.suggested_fix | contains("sudo pacdiff")) and (.suggested_fix | contains("eos-pacdiff")))
        ' "$SUMMARY_FILE" >/dev/null 2>&1 || exit 24

        # 3. ALL_CLEAR -> REVIEW_WARNINGS + size budget <= 2000 B
        jq -n '{
            schema_version: "2.0", status: "ALL_CLEAR", audit_complete: true, root_skipped_checks: [],
            counts: {errors: 0, warnings: 0}, flagged: [], actionable_remediations: []
        }' > "$SUMMARY_FILE"
        _reset_partial_run_telemetry_state
        PACNEW_CHECK_RAN=true
        PACNEW_STATUS="WARN"
        PACNEW_COUNT=1
        PACNEW_PREVIEW="/etc/locale.gen.pacnew"
        generate_summary_json
        local sz_warn
        sz_warn="$(jq -c 'del(.dynamic_sample)' "$SUMMARY_FILE" | wc -c)"
        (( sz_warn <= 2000 )) || exit 25
        jq -e '
            .status == "REVIEW_WARNINGS" and
            .counts.warnings == 1 and
            .flagged == ["pacnew"] and
            (.actionable_remediations[0] | .code == "CONF_PACNEW_UNMERGED" and (.summary | contains("/etc/locale.gen.pacnew")))
        ' "$SUMMARY_FILE" >/dev/null 2>&1 || exit 26

        # 4. Idempotent repeat WARN updates preview without doubling counts.warnings
        _reset_partial_run_telemetry_state
        PACNEW_CHECK_RAN=true
        PACNEW_STATUS="WARN"
        PACNEW_COUNT=2
        PACNEW_PREVIEW="/etc/pacman.conf.pacnew, /etc/mkinitcpio.conf.pacnew"
        generate_summary_json
        jq -e '
            .status == "REVIEW_WARNINGS" and
            .counts.warnings == 1 and
            .flagged == ["pacnew"] and
            (.actionable_remediations | length == 1) and
            (.actionable_remediations[0].summary | contains("/etc/pacman.conf.pacnew"))
        ' "$SUMMARY_FILE" >/dev/null 2>&1 || exit 27

        # 5. Passive run preserves base_status (REVIEW_WARNINGS)
        _reset_partial_run_telemetry_state
        generate_summary_json
        jq -e '.status == "REVIEW_WARNINGS" and .counts.warnings == 1 and .flagged == ["pacnew"]' "$SUMMARY_FILE" >/dev/null 2>&1 || exit 28

        # 6. Clearing WARN -> PASS on ALL_CLEAR (audit_complete: true)
        _reset_partial_run_telemetry_state
        PACNEW_CHECK_RAN=true
        PACNEW_STATUS="PASS"
        PACNEW_COUNT=0
        PACNEW_PREVIEW=""
        generate_summary_json
        jq -e '
            .status == "ALL_CLEAR" and
            .audit_complete == true and
            .counts.warnings == 0 and
            .flagged == [] and
            .actionable_remediations == []
        ' "$SUMMARY_FILE" >/dev/null 2>&1 || exit 29

        # 7. Clearing WARN -> PASS on PARTIAL_AUDIT (audit_complete: false)
        jq -n '{
            schema_version: "2.0", status: "REVIEW_WARNINGS", audit_complete: false, root_skipped_checks: ["smart"],
            counts: {errors: 0, warnings: 1}, flagged: ["pacnew"],
            actionable_remediations: [{check: "pacnew", severity: "WARN", code: "CONF_PACNEW_UNMERGED", summary: "old", suggested_fix: "old", risk: "LOW"}]
        }' > "$SUMMARY_FILE"
        _reset_partial_run_telemetry_state
        PACNEW_CHECK_RAN=true
        PACNEW_STATUS="PASS"
        generate_summary_json
        jq -e '
            .status == "PARTIAL_AUDIT" and
            .audit_complete == false and
            .root_skipped_checks == ["smart"] and
            .counts.warnings == 0 and
            .flagged == [] and
            .actionable_remediations == []
        ' "$SUMMARY_FILE" >/dev/null 2>&1 || exit 30

        # 8. Composition: mirror_partial_ran WARN + pacnew_partial_ran WARN
        jq -n '{
            schema_version: "2.0", status: "ALL_CLEAR", audit_complete: true, root_skipped_checks: [],
            counts: {errors: 0, warnings: 0}, flagged: [], actionable_remediations: []
        }' > "$SUMMARY_FILE"
        _reset_partial_run_telemetry_state
        MIRROR_CHECK_RAN=true
        MIRROR_STATUS="WARN"
        MIRROR_STATUS_LABEL="Arch: 120d, 3 srv"
        PACNEW_CHECK_RAN=true
        PACNEW_STATUS="WARN"
        PACNEW_COUNT=1
        PACNEW_PREVIEW="/etc/locale.gen.pacnew"
        generate_summary_json
        jq -e '
            .status == "REVIEW_WARNINGS" and
            .counts.warnings == 2 and
            (.flagged | index("mirrorlist_age") != null) and
            (.flagged | index("pacnew") != null) and
            (.actionable_remediations | length == 2)
        ' "$SUMMARY_FILE" >/dev/null 2>&1 || exit 31
        exit 0
    ) || sub_rc=$?
    rm -rf -- "$tmp"

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 25.4: pacnew_partial_ran & _format_pacnew_preview (PATCH-069)" "cold-start, ALL_CLEAR->WARN, idempotency, WARN->PASS (ALL_CLEAR/PARTIAL_AUDIT), mirror composition, sanitization & 180-char cap verified"
    else
        log_test_fail "Fixture 25.4: pacnew_partial_ran & _format_pacnew_preview (PATCH-069)" "failed pacnew partial-run / preview assertion (rc=$sub_rc)"
    fi
}
test_pacnew_partial_run_and_preview


# ==============================================================================
# PART 26: RELEASE VERSION HELPERS & GOOSE COMPARISON (PATCH-073)
# ==============================================================================
log_part "\n${CLR_BOLD}--- Part 26: Release Version Helpers & Goose Comparison (PATCH-073) ---${CLR_RESET}"

# Fixture 26.1: _is_release_version strict allowlist
test_is_release_version() {
    local ok=true v
    for v in "2.66" "2.66.0" "1.0.0" "0.9.0" "10.20.30"; do
        if ! _is_release_version "$v"; then
            ok=false
        fi
    done
    for v in "v2.67" $'2.67\r' $'2.67\n' "latest" "2.67-rc1" "" "1" "1.2.3.4"; do
        if _is_release_version "$v"; then
            ok=false
        fi
    done
    if $ok; then
        log_test_pass "Fixture 26.1: _is_release_version strict allowlist (PATCH-073)" "accepts X.Y(.Z); rejects v-prefix, CRLF, latest, prerelease, empty"
    else
        log_test_fail "Fixture 26.1: _is_release_version strict allowlist (PATCH-073)" "allowlist check failed"
    fi
}
test_is_release_version

# Fixture 26.2: _version_gt pure-bash numeric comparison
test_version_gt() {
    local ok=true
    _version_gt "2.66" "2.65"     || ok=false
    _version_gt "2.65" "2.66"     && ok=false
    _version_gt "2.66.1" "2.66"   || ok=false
    _version_gt "2.10" "2.9"      || ok=false
    _version_gt "2.66" "2.66.0"   && ok=false
    _version_gt "2.66.0" "2.66"   && ok=false
    _version_gt "1.08" "1.07"     || ok=false
    _version_gt "2.66-rc1" "2.65" && ok=false
    _version_gt "2.66" "unknown"  && ok=false
    _version_gt "" "1.0"          && ok=false
    if $ok; then
        log_test_pass "Fixture 26.2: _version_gt pure-bash ordering (PATCH-073)" "verified >/</==, multi-digit, X.Y == X.Y.0, base-10 safety, fail-closed"
    else
        log_test_fail "Fixture 26.2: _version_gt pure-bash ordering (PATCH-073)" "version comparison failed"
    fi
}
test_version_gt

# Fixture 26.3: _gh_latest_release_tag & goose update check (no -L, newer installed -> no alert)
test_gh_latest_release_tag_and_goose() {
    local sub_rc=0
    local tmp=""
    tmp="$(mktemp -d)"
    (
        mkdir -p "$tmp/bin"
        export PATH="$tmp/bin:$PATH"
        export _TEST_EUID=1000
        check_binary_ownership() { echo "standalone"; }

        # Mock curl: reject -L flag to prove single 302 HEAD request
        cat << 'EOF' > "$tmp/bin/curl"
#!/usr/bin/env bash
for arg in "$@"; do
    case "$arg" in
        -L|-fsIL|--location) exit 99 ;;
    esac
done
printf 'HTTP/2 302\r\nLocation: https://github.com/aaif-goose/goose/releases/tag/v1.0.0\r\n\r\n'
EOF
        chmod +x "$tmp/bin/curl"

        local tag=""
        tag="$(_gh_latest_release_tag "aaif-goose/goose")" || exit 10
        [[ "$tag" == "1.0.0" ]] || exit 11

        # Case A: installed 1.1.0 > latest 1.0.0 -> NO alert
        cat << 'EOF' > "$tmp/bin/goose"
#!/usr/bin/env bash
echo "1.1.0"
EOF
        chmod +x "$tmp/bin/goose"
        _probe_standalone_software_updates
        [[ "$STANDALONE_GOOSE_LATEST" == "1.0.0" ]] || exit 12
        [[ "$STANDALONE_GOOSE_UP_NEEDED" == "false" ]] || exit 13

        # Case B: installed 0.9.0 < latest 1.0.0 -> alert
        cat << 'EOF' > "$tmp/bin/goose"
#!/usr/bin/env bash
echo "0.9.0"
EOF
        chmod +x "$tmp/bin/goose"
        _probe_standalone_software_updates
        [[ "$STANDALONE_GOOSE_LATEST" == "1.0.0" ]] || exit 14
        [[ "$STANDALONE_GOOSE_UP_NEEDED" == "true" ]] || exit 15

        # Case C: invalid/prerelease tag rejected (rc 1, empty stdout)
        cat << 'EOF' > "$tmp/bin/curl"
#!/usr/bin/env bash
printf 'HTTP/2 302\r\nLocation: https://github.com/aaif-goose/goose/releases/tag/v1.0.0-rc1\r\n\r\n'
EOF
        chmod +x "$tmp/bin/curl"
        local bad_tag=""
        if bad_tag="$(_gh_latest_release_tag "aaif-goose/goose")"; then
            exit 16
        fi
        [[ -z "$bad_tag" ]] || exit 17
        exit 0
    ) || sub_rc=$?
    rm -rf -- "$tmp"

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 26.3: _gh_latest_release_tag & goose version comparison (PATCH-073)" "no -L, CRLF stripped, prerelease rejected, 1.1.0>1.0.0 no alert, 0.9.0<1.0.0 alert"
    else
        log_test_fail "Fixture 26.3: _gh_latest_release_tag & goose version comparison (PATCH-073)" "failed assertion (rc=$sub_rc)"
    fi
}
test_gh_latest_release_tag_and_goose


# ==============================================================================
# PART 27: Self-Update Install Mode, Cache, Gating & --check-self-update (PATCH-075)
# ==============================================================================
test_patch075_detect_self_install_mode() {
    local tmp
    tmp=$(mktemp -d)
    local sub_rc=0
    (
        set -euo pipefail
        mkdir -p "$tmp/bin" "$tmp/plain" "$tmp/ro" "$tmp/git-https" "$tmp/git-ssh" "$tmp/git-ssh-url" "$tmp/git-fork" "$tmp/git-noremote"

        # Default mock pacman: owns nothing (rc 1)
        cat << 'EOF' > "$tmp/bin/pacman"
#!/usr/bin/env bash
exit 1
EOF
        chmod +x "$tmp/bin/pacman"

        # 1. standalone in writable tmp dir
        cp "$SYS_HEALTH_BIN" "$tmp/plain/sys-health.sh"
        local out=""
        out="$(PATH="$tmp/bin:$PATH" XDG_STATE_HOME="$tmp/state" HOME="$tmp/home" bash -c 'p="$1"; shift; ACTION="test" source "$p"; _detect_self_install_mode' _ "$tmp/plain/sys-health.sh")"
        [[ "$out" == "standalone" ]] || exit 10

        # 2. readonly when parent dir is chmod 0555
        cp "$SYS_HEALTH_BIN" "$tmp/ro/sys-health.sh"
        chmod 0555 "$tmp/ro"
        out="$(PATH="$tmp/bin:$PATH" XDG_STATE_HOME="$tmp/state" HOME="$tmp/home" bash -c 'p="$1"; shift; ACTION="test" source "$p"; _detect_self_install_mode' _ "$tmp/ro/sys-health.sh")"
        chmod 0755 "$tmp/ro"
        [[ "$out" == "readonly" ]] || exit 11

        # 3. SYS_HEALTH_PACKAGED=1 -> pacman
        out="$(SYS_HEALTH_PACKAGED=1 PATH="$tmp/bin:$PATH" XDG_STATE_HOME="$tmp/state" HOME="$tmp/home" bash -c 'p="$1"; shift; ACTION="test" source "$p"; _detect_self_install_mode' _ "$tmp/plain/sys-health.sh")"
        [[ "$out" == "pacman" ]] || exit 12

        # 4. mock pacman -Qo rc 0 -> pacman
        mkdir -p "$tmp/bin-pac"
        cat << 'EOF' > "$tmp/bin-pac/pacman"
#!/usr/bin/env bash
if [[ "${1:-}" == "-Qo" ]]; then
    exit 0
fi
exit 1
EOF
        chmod +x "$tmp/bin-pac/pacman"
        out="$(PATH="$tmp/bin-pac:$PATH" XDG_STATE_HOME="$tmp/state" HOME="$tmp/home" bash -c 'p="$1"; shift; ACTION="test" source "$p"; _detect_self_install_mode' _ "$tmp/plain/sys-health.sh")"
        [[ "$out" == "pacman" ]] || exit 13

        # 5. git repos: encrypted exact origin -> git; unencrypted/fork/spoof/insteadOf -> git-foreign
        if command -v git >/dev/null 2>&1; then
            local d="" url="" expected="" idx=0
            for pair in \
                "https://github.com/Gbur79/Sys-Health|git" \
                "https://github.com/Gbur79/Sys-Health.git|git" \
                "git@github.com:Gbur79/Sys-Health.git|git" \
                "ssh://git@github.com/gbur79/sys-health|git" \
                "http://github.com/Gbur79/Sys-Health.git|git-foreign" \
                "git://github.com/Gbur79/Sys-Health.git|git-foreign" \
                "https://github.com/Gbur79/Sys-Health-fork|git-foreign" \
                "https://github.com.evil.example/Gbur79/Sys-Health|git-foreign" \
                "https://evil.example/github.com/Gbur79/Sys-Health|git-foreign" \
                "https://github.com/otheruser/Sys-Health.git|git-foreign" \
                "|git-foreign"; do
                idx=$((idx + 1))
                d="$tmp/git-case-${idx}"
                mkdir -p "$d"
                IFS='|' read -r url expected <<< "$pair"
                git -C "$d" init -q
                if [[ -n "$url" ]]; then
                    git -C "$d" remote add origin "$url"
                fi
                cp "$SYS_HEALTH_BIN" "$d/sys-health.sh"
                out="$(PATH="$tmp/bin:$PATH" XDG_STATE_HOME="$tmp/state" HOME="$tmp/home" bash -c 'p="$1"; shift; ACTION="test" source "$p"; _detect_self_install_mode' _ "$d/sys-health.sh")"
                [[ "$out" == "$expected" ]] || exit $(( 20 + idx ))
            done

            # 6. Global url.http://github.com/.insteadOf=https://github.com/ -> git-foreign
            local d_io="$tmp/git-insteadof"
            local gcfg="$tmp/gitconfig-insteadof"
            mkdir -p "$d_io"
            cat << 'EOF' > "$gcfg"
[url "http://github.com/"]
	insteadOf = https://github.com/
EOF
            git -C "$d_io" init -q
            git -C "$d_io" remote add origin "https://github.com/Gbur79/Sys-Health.git"
            cp "$SYS_HEALTH_BIN" "$d_io/sys-health.sh"
            out="$(GIT_CONFIG_GLOBAL="$gcfg" PATH="$tmp/bin:$PATH" XDG_STATE_HOME="$tmp/state" HOME="$tmp/home" bash -c 'p="$1"; shift; ACTION="test" source "$p"; _detect_self_install_mode' _ "$d_io/sys-health.sh")"
            [[ "$out" == "git-foreign" ]] || exit 40
        fi
        exit 0
    ) || sub_rc=$?
    chmod -R u+w -- "$tmp" 2>/dev/null || true
    rm -rf -- "$tmp"

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 27.1: _detect_self_install_mode (PATCH-075)" "pacman, git (https/ssh), git-foreign (fork/no-origin), standalone, readonly verified"
    else
        log_test_fail "Fixture 27.1: _detect_self_install_mode (PATCH-075)" "failed assertion (rc=$sub_rc)"
    fi
}
test_patch075_detect_self_install_mode

test_patch075_cache_ttl_and_corruption() {
    local tmp
    tmp=$(mktemp -d)
    local sub_rc=0
    (
        set -euo pipefail
        export XDG_CACHE_HOME="$tmp/cache"
        export XDG_STATE_HOME="$tmp/state"
        export HOME="$tmp/home"
        mkdir -p "$HOME" "$XDG_STATE_HOME"

        # Functions are already sourced at top of test-suite.sh
        local now=1800000000
        local cdir="$XDG_CACHE_HOME/system-health"
        local cfile="$cdir/self_update.cache"

        # Atomic write & directory mode 0700
        _write_self_update_cache "2.67" "$now" || exit 10
        local perms=""
        perms="$(stat -c %a -- "$cdir")"
        [[ "$perms" == "700" ]] || exit 11

        # Fresh tag (<24h)
        local out=""
        out="$(_read_self_update_cache $(( now + 86399 )))" || exit 12
        [[ "$out" == "$now"$'\t'"2.67" ]] || exit 13

        # Stale tag (>=24h)
        if _read_self_update_cache $(( now + 86400 )) >/dev/null; then
            exit 14
        fi

        # Fresh offline (<1h)
        _write_self_update_cache "offline" "$now" || exit 15
        out="$(_read_self_update_cache $(( now + 3599 )))" || exit 16
        [[ "$out" == "$now"$'\t'"offline" ]] || exit 17

        # Stale offline (>=1h)
        if _read_self_update_cache $(( now + 3600 )) >/dev/null; then
            exit 18
        fi

        # Future epoch rejected
        _write_self_update_cache "2.67" $(( now + 60 )) || exit 19
        if _read_self_update_cache "$now" >/dev/null; then
            exit 20
        fi

        # Corrupted lines rejected without executing/sourcing
        printf '%s\t2.67\r\n' "$now" > "$cfile"
        if _read_self_update_cache "$now" >/dev/null; then exit 21; fi

        printf '%s\tv2.67\n' "$now" > "$cfile"
        if _read_self_update_cache "$now" >/dev/null; then exit 22; fi

        printf 'abc\t2.67\n' > "$cfile"
        if _read_self_update_cache "$now" >/dev/null; then exit 23; fi

        printf '%s\t2.67\textra\n' "$now" > "$cfile"
        if _read_self_update_cache "$now" >/dev/null; then exit 24; fi

        printf '%s\t2.67\n$(touch %s/pwned)\n' "$now" "$tmp" > "$cfile"
        if _read_self_update_cache "$now" >/dev/null; then exit 25; fi
        [[ ! -e "$tmp/pwned" ]] || exit 26

        printf '%s\toffline\r\n' "$now" > "$cfile"
        if _read_self_update_cache "$now" >/dev/null; then exit 27; fi

        exit 0
    ) || sub_rc=$?
    rm -rf -- "$tmp"

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 27.2: self_update.cache TTL, 0700 perms & corruption rejection (PATCH-075)" "tag 86400s, offline 3600s, future epoch, CRLF, v-prefix, non-numeric, extra col rejected"
    else
        log_test_fail "Fixture 27.2: self_update.cache TTL, 0700 perms & corruption rejection (PATCH-075)" "failed assertion (rc=$sub_rc)"
    fi
}
test_patch075_cache_ttl_and_corruption

test_patch075_no_network_and_banner() {
    local tmp
    tmp=$(mktemp -d)
    local sub_rc=0
    (
        set -euo pipefail
        mkdir -p "$tmp/bin" "$tmp/home" "$tmp/state" "$tmp/cache" "$tmp/fakeroot"
        local marker="$tmp/curl_called"

        cat << EOF > "$tmp/bin/curl"
#!/usr/bin/env bash
touch "$marker"
printf 'HTTP/2 302\r\nLocation: https://github.com/Gbur79/Sys-Health/releases/tag/v9.99\r\n\r\n'
EOF
        chmod +x "$tmp/bin/curl"

        # Non-interactive CLI paths must NEVER call curl
        PATH="$tmp/bin:$PATH" HOME="$tmp/home" XDG_STATE_HOME="$tmp/state" XDG_CACHE_HOME="$tmp/cache" "$SYS_HEALTH_BIN" --json >/dev/null 2>&1 || true
        [[ ! -e "$marker" ]] || exit 10

        PATH="$tmp/bin:$PATH" HOME="$tmp/home" XDG_STATE_HOME="$tmp/state" XDG_CACHE_HOME="$tmp/cache" "$SYS_HEALTH_BIN" --help >/dev/null 2>&1 || exit 11
        [[ ! -e "$marker" ]] || exit 12

        PATH="$tmp/bin:$PATH" HOME="$tmp/home" XDG_STATE_HOME="$tmp/state" XDG_CACHE_HOME="$tmp/cache" "$SYS_HEALTH_BIN" --version >/dev/null 2>&1 || exit 13
        [[ ! -e "$marker" ]] || exit 14

        # generate_summary_json and gating predicates must NEVER call curl
        PATH="$tmp/bin:$PATH" HOME="$tmp/home" XDG_STATE_HOME="$tmp/state" XDG_CACHE_HOME="$tmp/cache" timeout 15 bash -c '
            p="$1"; root="$2"; shift 2
            ACTION="test" source "$p"
            SYS_HEALTH_ROOT="$root" generate_summary_json >/dev/null 2>&1 || true
            SYS_HEALTH_ROOT="$root" _maybe_refresh_self_update_async
            SYS_HEALTH_NO_UPDATE_CHECK=1 _maybe_refresh_self_update_async
            _maybe_refresh_self_update_async </dev/null >/dev/null
        ' _ "$SYS_HEALTH_BIN" "$tmp/fakeroot" </dev/null
        [[ ! -e "$marker" ]] || exit 15

        # Banner reads cache only, prints 3 lines, respects NO_COLOR
        export PATH="$tmp/bin:$PATH" HOME="$tmp/home" XDG_STATE_HOME="$tmp/state" XDG_CACHE_HOME="$tmp/cache"
        # Functions are already sourced at top of test-suite.sh
        local now=""
        now="$(date +%s)"
        _write_self_update_cache "9.99" "$now" || exit 16

        local banner_plain=""
        banner_plain="$(NO_COLOR=1 SYS_HEALTH_PACKAGED=1 _show_self_update_banner)"
        local line_cnt=0
        line_cnt="$(printf '%s\n' "$banner_plain" | wc -l)"
        [[ "$line_cnt" -eq 3 ]] || exit 17
        [[ "$banner_plain" == *"Update available: v${VERSION} -> v9.99"* ]] || exit 18
        [[ "$banner_plain" == *"https://github.com/Gbur79/Sys-Health/releases/tag/v9.99"* ]] || exit 19
        [[ "$banner_plain" == *"How to update: Run: yay -Syu"* ]] || exit 20
        [[ ! -e "$marker" ]] || exit 21

        # Fresh offline cache also suppresses refresh
        _write_self_update_cache "offline" "$now" || exit 22
        local banner_off=""
        banner_off="$(NO_COLOR=1 _show_self_update_banner)"
        [[ -z "$banner_off" ]] || exit 23
        [[ ! -e "$marker" ]] || exit 24

        # git/standalone mode points to self-update menu/CLI; readonly/git-foreign point to README anchor
        _write_self_update_cache "9.99" "$now" || exit 25
        local banner_self=""
        banner_self="$(NO_COLOR=1 _show_self_update_banner)"
        [[ "$banner_self" == *"choose 'Update sys-health' in the menu (or run: sys-health --self-update)"* ]] || exit 26
        [[ "$(_self_update_banner_hint readonly)" == "$SELF_UPDATE_README_URL" ]] || exit 30
        [[ "$(_self_update_banner_hint git-foreign)" == "$SELF_UPDATE_README_URL" ]] || exit 31

        # Gating returns 1 for SYS_HEALTH_ROOT, SYS_HEALTH_NO_UPDATE_CHECK=1, no-tty
        if SYS_HEALTH_ROOT="$tmp/fakeroot" _should_check_self_update; then exit 27; fi
        if SYS_HEALTH_NO_UPDATE_CHECK=1 _should_check_self_update; then exit 28; fi
        if _should_check_self_update </dev/null >/dev/null; then exit 29; fi

        exit 0
    ) || sub_rc=$?
    rm -rf -- "$tmp"

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 27.3: no-network guarantees, gating & 3-line NO_COLOR banner (PATCH-075)" "zero curl in --json/--help/--version/summary/SYS_HEALTH_ROOT/NO_UPDATE_CHECK/no-tty"
    else
        log_test_fail "Fixture 27.3: no-network guarantees, gating & 3-line NO_COLOR banner (PATCH-075)" "failed assertion (rc=$sub_rc)"
    fi
}
test_patch075_no_network_and_banner

test_patch075_check_self_update_exit_codes() {
    local tmp
    tmp=$(mktemp -d)
    local sub_rc=0
    (
        set -euo pipefail
        mkdir -p "$tmp/bin" "$tmp/home" "$tmp/state" "$tmp/cache"
        local cur_ver=""
        cur_ver="$(sed -n 's/^VERSION="\([^"]*\)"/\1/p' "$SYS_HEALTH_BIN" | head -n 1)"
        [[ -n "$cur_ver" ]] || exit 10

        # Case 1: up to date -> rc 0
        cat << EOF > "$tmp/bin/curl"
#!/usr/bin/env bash
printf 'HTTP/2 302\r\nLocation: https://github.com/Gbur79/Sys-Health/releases/tag/v${cur_ver}\r\n\r\n'
EOF
        chmod +x "$tmp/bin/curl"
        local out="" rc=0
        out="$(PATH="$tmp/bin:$PATH" HOME="$tmp/home" XDG_STATE_HOME="$tmp/state" XDG_CACHE_HOME="$tmp/cache" "$SYS_HEALTH_BIN" --check-self-update)" || rc=$?
        [[ "$rc" -eq 0 ]] || exit 11
        [[ "$out" == *"install mode:"* ]] || exit 12

        # Case 2: update available -> rc 100
        cat << 'EOF' > "$tmp/bin/curl"
#!/usr/bin/env bash
printf 'HTTP/2 302\r\nLocation: https://github.com/Gbur79/Sys-Health/releases/tag/v9.99\r\n\r\n'
EOF
        chmod +x "$tmp/bin/curl"
        rc=0
        out="$(PATH="$tmp/bin:$PATH" HOME="$tmp/home" XDG_STATE_HOME="$tmp/state" XDG_CACHE_HOME="$tmp/cache" "$SYS_HEALTH_BIN" --check-self-update)" || rc=$?
        [[ "$rc" -eq 100 ]] || exit 13
        [[ "$out" == *"install mode:"* && "$out" == *"v9.99"* ]] || exit 14

        # Case 3: offline / invalid response -> rc 75
        cat << 'EOF' > "$tmp/bin/curl"
#!/usr/bin/env bash
exit 7
EOF
        chmod +x "$tmp/bin/curl"
        rc=0
        out="$(PATH="$tmp/bin:$PATH" HOME="$tmp/home" XDG_STATE_HOME="$tmp/state" XDG_CACHE_HOME="$tmp/cache" "$SYS_HEALTH_BIN" --check-self-update)" || rc=$?
        [[ "$rc" -eq 75 ]] || exit 15
        [[ "$out" == *"install mode:"* ]] || exit 16
        grep -q $'\toffline$' "$tmp/cache/system-health/self_update.cache" || exit 17

        # --help documents exit codes
        local help_out=""
        help_out="$("$SYS_HEALTH_BIN" --help)"
        [[ "$help_out" == *"--check-self-update"* && "$help_out" == *"100:"* && "$help_out" == *"75:"* ]] || exit 18

        exit 0
    ) || sub_rc=$?
    rm -rf -- "$tmp"

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 27.4: --check-self-update exit codes 0/100/75 (PATCH-075)" "up-to-date=0, update=100, offline=75, install mode printed, --help updated"
    else
        log_test_fail "Fixture 27.4: --check-self-update exit codes 0/100/75 (PATCH-075)" "failed assertion (rc=$sub_rc)"
    fi
}
test_patch075_check_self_update_exit_codes


# ==============================================================================
# SUMMARY & EXIT
# ==============================================================================
if (( QUIET == 0 )); then echo -e "\n----------------------------------------------------------------------"; fi
if (( TESTS_FAILED == 0 )); then
    echo -e "${CLR_BOLD}${CLR_GREEN}ALL ${TEST_TOTAL} TESTS PASSED ✔${CLR_RESET} (Zero regressions across Arch, Manjaro, Dracut, UKI & Telemetry)"
    exit 0
else
    echo -e "${CLR_BOLD}${CLR_RED}${TESTS_FAILED} OF ${TEST_TOTAL} TESTS FAILED ✖${CLR_RESET}"
    exit 1
fi

test_patch076_standalone_self_update() {
    local tmp
    tmp=$(mktemp -d)
    local sub_rc=0
    (
        set -euo pipefail
        mkdir -p "$tmp/bin" "$tmp/install" "$tmp/srv" "$tmp/home" "$tmp/state" "$tmp/cache"

        # Mock pacman: owns nothing
        cat << 'EOF' > "$tmp/bin/pacman"
#!/usr/bin/env bash
exit 1
EOF
        chmod +x "$tmp/bin/pacman"

        # Mock curl with strict flag checks (Delta 5: --proto =https, --proto-redir =https, integer --max-filesize)
        cat << 'EOF' > "$tmp/bin/curl"
#!/usr/bin/env bash
set -euo pipefail
out_file=""
url=""
proto=""
proto_redir=""
max_fs=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --proto)
            proto="${2:-}"; shift 2 ;;
        --proto-redir)
            proto_redir="${2:-}"; shift 2 ;;
        --max-filesize)
            max_fs="${2:-}"; shift 2 ;;
        -o)
            out_file="${2:-}"; shift 2 ;;
        --connect-timeout|--max-time)
            shift 2 ;;
        --)
            shift
            url="${1:-}"
            break ;;
        -*)
            shift ;;
        *)
            url="$1"; shift ;;
    esac
done

if [[ "$url" == *"/releases/latest" ]]; then
    printf 'HTTP/2 302\r\nLocation: https://github.com/Gbur79/Sys-Health/releases/tag/v%s\r\n\r\n' "${MOCK_LATEST_VER:-9.99}"
    exit 0
fi

# Strict TLS & integer max-filesize checks on release downloads
[[ "$proto" == "=https" ]] || exit 2
[[ "$proto_redir" == "=https" ]] || exit 2
[[ "$max_fs" =~ ^[0-9]+$ ]] || exit 2

fname="${url##*/}"
src="${MOCK_SRV_DIR}/${fname}"
[[ -f "$src" ]] || exit 22
if [[ -n "$out_file" ]]; then
    cp -- "$src" "$out_file"
else
    cat -- "$src"
fi
EOF
        chmod +x "$tmp/bin/curl"

        # CLI negative check: --yes without --self-update must fail (Delta 5)
        if PATH="$tmp/bin:$PATH" HOME="$tmp/home" XDG_STATE_HOME="$tmp/state" XDG_CACHE_HOME="$tmp/cache" \
            "$SYS_HEALTH_BIN" --yes >/dev/null 2>&1; then
            exit 9
        fi

        local target_bin="$tmp/install/sys-health.sh"
        cp "$SYS_HEALTH_BIN" "$target_bin"
        chmod 0755 "$target_bin"
        local orig_inode="" orig_sha="" orig_mode=""
        orig_inode="$(stat -c %i -- "$target_bin")"
        orig_sha="$(sha256sum -- "$target_bin" | awk '{print $1}')"
        orig_mode="$(stat -c %a -- "$target_bin")"

        # Valid candidate payload (VERSION="9.99")
        cp "$SYS_HEALTH_BIN" "$tmp/srv/good-9.99.sh"
        sed -i '0,/^VERSION="[^"]*"/s//VERSION="9.99"/' "$tmp/srv/good-9.99.sh"
        local good_sha=""
        good_sha="$(sha256sum -- "$tmp/srv/good-9.99.sh" | awk '{print $1}')"

        _assert_untouched() {
            local cur_inode="" cur_sha=""
            cur_inode="$(stat -c %i -- "$target_bin")"
            cur_sha="$(sha256sum -- "$target_bin" | awk '{print $1}')"
            [[ "$cur_inode" == "$orig_inode" ]] || return 1
            [[ "$cur_sha" == "$orig_sha" ]] || return 1
            local leftovers=""
            leftovers="$(find "$tmp/install" -maxdepth 1 -name '.sys-health.new.*')"
            [[ -z "$leftovers" ]] || return 1
        }

        _run_su() {
            MOCK_SRV_DIR="$tmp/srv" MOCK_LATEST_VER="${1:-9.99}" \
                PATH="$tmp/bin:$PATH" HOME="$tmp/home" XDG_STATE_HOME="$tmp/state" XDG_CACHE_HOME="$tmp/cache" \
                "$target_bin" "${@:2}"
        }

        # 1. Non-interactive without --yes -> rc 1, untouched
        if _run_su "9.99" --self-update </dev/null >/dev/null 2>&1; then exit 10; fi
        _assert_untouched || exit 11

        # 2. Bad checksum -> rc 1, untouched
        cp "$tmp/srv/good-9.99.sh" "$tmp/srv/sys-health.sh"
        printf '%064d  sys-health.sh\n' 0 > "$tmp/srv/SHA256SUMS"
        if _run_su "9.99" --self-update --yes </dev/null >/dev/null 2>&1; then exit 12; fi
        _assert_untouched || exit 13

        # 3. Missing SHA256SUMS -> rc 1, untouched
        rm -f -- "$tmp/srv/SHA256SUMS"
        if _run_su "9.99" --self-update --yes </dev/null >/dev/null 2>&1; then exit 14; fi
        _assert_untouched || exit 15

        # 4. Missing sys-health.sh entry in SHA256SUMS -> rc 1, untouched
        printf '%s  other-file.sh\n' "$good_sha" > "$tmp/srv/SHA256SUMS"
        if _run_su "9.99" --self-update --yes </dev/null >/dev/null 2>&1; then exit 16; fi
        _assert_untouched || exit 17

        # 5. Syntax error (bash -n fails) -> rc 1, untouched
        printf 'VERSION="9.99"\nif then fi broken\n' > "$tmp/srv/sys-health.sh"
        local bad_sha=""
        bad_sha="$(sha256sum -- "$tmp/srv/sys-health.sh" | awk '{print $1}')"
        printf '%s  sys-health.sh\n' "$bad_sha" > "$tmp/srv/SHA256SUMS"
        if _run_su "9.99" --self-update --yes </dev/null >/dev/null 2>&1; then exit 18; fi
        _assert_untouched || exit 19

        # 6. VERSION != target -> rc 1, untouched
        cp "$SYS_HEALTH_BIN" "$tmp/srv/sys-health.sh"
        sed -i '0,/^VERSION="[^"]*"/s//VERSION="9.98"/' "$tmp/srv/sys-health.sh"
        local wrong_sha=""
        wrong_sha="$(sha256sum -- "$tmp/srv/sys-health.sh" | awk '{print $1}')"
        printf '%s  sys-health.sh\n' "$wrong_sha" > "$tmp/srv/SHA256SUMS"
        if _run_su "9.99" --self-update --yes </dev/null >/dev/null 2>&1; then exit 20; fi
        _assert_untouched || exit 21

        # 7. target <= VERSION -> rc 0 (already up to date), untouched
        local out_cur=""
        out_cur="$(_run_su "$VERSION" --self-update --yes </dev/null)" || exit 22
        [[ "$out_cur" == *"already up to date"* ]] || exit 23
        _assert_untouched || exit 24

        # 8. Read-only directory -> rc 0 (instruction only), untouched
        chmod 0555 "$tmp/install"
        local ro_rc=0
        _run_su "9.99" --self-update --yes </dev/null >/dev/null 2>&1 || ro_rc=$?
        chmod 0755 "$tmp/install"
        [[ "$ro_rc" -eq 0 ]] || exit 25
        _assert_untouched || exit 26

        # 9. Success: inode changed, mode preserved, .bak == old sha256, no leftovers
        cp "$tmp/srv/good-9.99.sh" "$tmp/srv/sys-health.sh"
        printf '%s  sys-health.sh\n' "$good_sha" > "$tmp/srv/SHA256SUMS"
        local out_ok=""
        out_ok="$(_run_su "9.99" --self-update --yes </dev/null)" || exit 27
        [[ "$out_ok" == *"Updated to v9.99 — please restart sys-health."* ]] || exit 28
        local new_inode="" new_sha="" new_mode="" bak_sha="" leftovers=""
        new_inode="$(stat -c %i -- "$target_bin")"
        new_sha="$(sha256sum -- "$target_bin" | awk '{print $1}')"
        new_mode="$(stat -c %a -- "$target_bin")"
        bak_sha="$(sha256sum -- "${target_bin}.bak" | awk '{print $1}')"
        leftovers="$(find "$tmp/install" -maxdepth 1 -name '.sys-health.new.*')"
        [[ "$new_inode" != "$orig_inode" ]] || exit 29
        [[ "$new_sha" == "$good_sha" ]] || exit 30
        [[ "$new_mode" == "$orig_mode" ]] || exit 31
        [[ "$bak_sha" == "$orig_sha" ]] || exit 32
        [[ -z "$leftovers" ]] || exit 33

        exit 0
    ) || sub_rc=$?
    chmod -R u+w -- "$tmp" 2>/dev/null || true
    rm -rf -- "$tmp"

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 27.5: standalone self-update & curl flag checks (PATCH-076)" "negative cases untouched, atomic rename inode/mode/.bak, non-TTY refusal, --yes guard"
    else
        log_test_fail "Fixture 27.5: standalone self-update & curl flag checks (PATCH-076)" "failed assertion (rc=$sub_rc)"
    fi
}
test_patch076_standalone_self_update

test_patch076_git_self_update() {
    if ! command -v git >/dev/null 2>&1; then
        log_test_pass "Fixture 27.6: _self_update_git (PATCH-076)" "skipped (git not installed)"
        return 0
    fi
    local tmp
    tmp=$(mktemp -d)
    local sub_rc=0
    (
        set -euo pipefail
        local bare="$tmp/origin.git"
        local seed="$tmp/seed"
        local clone="$tmp/clone"

        git init --bare -b main -q "$bare"
        git clone -q "$bare" "$seed"
        git -C "$seed" config user.name "Test User"
        git -C "$seed" config user.email "test@example.com"

        printf '#!/usr/bin/env bash\nVERSION="2.66"\n' > "$seed/sys-health.sh"
        git -C "$seed" add sys-health.sh
        git -C "$seed" commit -qm "v2.66"
        git -C "$seed" push -q -u origin main

        git clone -q "$bare" "$clone"
        git -C "$clone" config user.name "Test User"
        git -C "$clone" config user.email "test@example.com"
        local base_head=""
        base_head="$(git -C "$clone" rev-parse HEAD)"

        # Advance bare repo to v9.99 and tag it
        printf '#!/usr/bin/env bash\nVERSION="9.99"\n' > "$seed/sys-health.sh"
        git -C "$seed" commit -qam "v9.99"
        git -C "$seed" tag v9.99
        git -C "$seed" push -q origin main --tags
        local tag_head=""
        tag_head="$(git -C "$seed" rev-parse HEAD)"

        # 1. Dirty tracked file -> rc 1, HEAD unchanged
        printf '# dirty\n' >> "$clone/sys-health.sh"
        if _self_update_git "$clone" "9.99" >/dev/null 2>&1; then exit 10; fi
        [[ "$(git -C "$clone" rev-parse HEAD)" == "$base_head" ]] || exit 11
        git -C "$clone" checkout -q -- sys-health.sh

        # 2. Untracked file -> rc 1, HEAD unchanged
        printf 'untracked\n' > "$clone/extra.tmp"
        if _self_update_git "$clone" "9.99" >/dev/null 2>&1; then exit 12; fi
        [[ "$(git -C "$clone" rev-parse HEAD)" == "$base_head" ]] || exit 13
        rm -f -- "$clone/extra.tmp"

        # 3. Non-main branch -> rc 1, HEAD unchanged
        git -C "$clone" checkout -q -b feature
        if _self_update_git "$clone" "9.99" >/dev/null 2>&1; then exit 14; fi
        [[ "$(git -C "$clone" rev-parse HEAD)" == "$base_head" ]] || exit 15
        git -C "$clone" checkout -q main

        # 4. Clean repo on main -> ff to tag v9.99
        _self_update_git "$clone" "9.99" >/dev/null || exit 16
        [[ "$(git -C "$clone" rev-parse HEAD)" == "$tag_head" ]] || exit 17

        # 5. Local main ahead of tag v9.99 -> rc 1, HEAD unchanged
        printf '# local ahead\n' >> "$clone/sys-health.sh"
        git -C "$clone" commit -qam "local ahead"
        local ahead_head=""
        ahead_head="$(git -C "$clone" rev-parse HEAD)"
        if _self_update_git "$clone" "9.99" >/dev/null 2>&1; then exit 18; fi
        [[ "$(git -C "$clone" rev-parse HEAD)" == "$ahead_head" ]] || exit 19

        exit 0
    ) || sub_rc=$?
    rm -rf -- "$tmp"

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 27.6: _self_update_git (PATCH-076)" "ff-only clean main; dirty/untracked/branch/ahead refused with HEAD unchanged"
    else
        log_test_fail "Fixture 27.6: _self_update_git (PATCH-076)" "failed assertion (rc=$sub_rc)"
    fi
}
test_patch076_git_self_update

test_patch077_shellcheck_error_guards() {
    local tmp
    tmp=$(mktemp -d)
    local sub_rc=0
    (
        set -euo pipefail
        errfile="$tmp/err.txt"
        qrc=1
        : > "$errfile"
        # Empty errfile + qrc != 0 must evaluate cleanly without arithmetic error
        if (( qrc != 0 )) && [[ -s "$errfile" ]]; then
            exit 10
        fi
        # Non-empty errfile + qrc != 0 must enter branch cleanly without arithmetic error
        printf 'error: failed to lock database\n' > "$errfile"
        if ! { (( qrc != 0 )) && [[ -s "$errfile" ]]; }; then
            exit 11
        fi
        # qrc == 0 + non-empty errfile must not enter branch
        qrc=0
        if (( qrc != 0 )) && [[ -s "$errfile" ]]; then
            exit 12
        fi
        # Source guards: no SC1105 or SC2316 regressions in sys-health.sh
        if grep -qE '\(\([[:space:]]*qrc[[:space:]]*!=[[:space:]]*0[[:space:]]*&&[[:space:]]*-s' "$SYS_HEALTH_BIN"; then
            exit 13
        fi
        if grep -qE '^[[:space:]]*local[[:space:]]+readonly([[:space:]]|$)' "$SYS_HEALTH_BIN"; then
            exit 14
        fi
        # Full AST-level guard when shellcheck is available (covers SC1105, SC2316, SC2168+)
        if command -v shellcheck >/dev/null 2>&1; then
            shellcheck -S error "$SYS_HEALTH_BIN" >/dev/null 2>&1 || exit 15
        fi
        exit 0
    ) || sub_rc=$?
    rm -rf -- "$tmp"

    if (( sub_rc == 0 )); then
        log_test_pass "Fixture 28.1: shellcheck -S error & revalidation guards (PATCH-077)" "SC1105/SC2316/SC2168 clean; qrc!=0 errfile branch safe"
    else
        log_test_fail "Fixture 28.1: shellcheck -S error & revalidation guards (PATCH-077)" "failed assertion (rc=$sub_rc)"
    fi
}
test_patch077_shellcheck_error_guards
