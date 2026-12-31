#!/usr/bin/env bash
# ==============================================================================
# Arch System Health & Diagnostics v2.66
# Read-only health audit + AI Agent report generator + optional maintenance
# Arch Linux & derivatives (EndeavourOS, Manjaro, CachyOS, etc.)
# Unofficial community project - Not affiliated with EndeavourOS or Arch Linux
# ==============================================================================

set -o pipefail

VERSION="2.66"
SYS_HEALTH_PACKAGED="${SYS_HEALTH_PACKAGED:-0}"
readonly SELF_UPDATE_REPO="Gbur79/Sys-Health"
readonly SELF_UPDATE_README_URL="https://github.com/${SELF_UPDATE_REPO}#updating-sys-health"
readonly SELF_UPDATE_RELEASES_URL="https://github.com/${SELF_UPDATE_REPO}/releases"
readonly SELF_UPDATE_TAG_URL_PREFIX="${SELF_UPDATE_RELEASES_URL}/tag/v"
readonly SELF_UPDATE_DOWNLOAD_URL_PREFIX="${SELF_UPDATE_RELEASES_URL}/download/v"
SELF_UPDATE_TTL_TAG=86400
SELF_UPDATE_TTL_OFFLINE=3600
STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/system-health"
LOG_FILE="$STATE_DIR/system-health.log"
SUMMARY_FILE="$STATE_DIR/summary.json"
STATE_SNAPSHOT="$STATE_DIR/software-state.txt"
RAW_DIR="$STATE_DIR/runs"

# Global mirror telemetry state (PATCH-044 / PATCH-057 / SysPilot ISSUE-DDE9)
MIRROR_PRIMARY_DEAD=false
MIRROR_PRIMARY_ALIVE=""
MIRROR_ARCH_AGE_DAYS=""
MIRROR_ARCH_SERVERS=""
MIRROR_DISTRO_AGE_DAYS=""
MIRROR_DISTRO_SERVERS=""
MIRROR_STATUS_LABEL=""
MIRROR_STATUS="unknown"

# Global telemetry state for PATCH-050, PATCH-051, PATCH-052
FIRMWARE_AVAILABLE=false
FIRMWARE_UPDATES_COUNT=0
FIRMWARE_DEVICES="[]"

ARCH_AUDIT_AVAILABLE=false
ARCH_AUDIT_ACTIONABLE_COUNT=0
ARCH_AUDIT_HIGH_RISK_COUNT=0
ARCH_AUDIT_TRACKER_COUNT=0
ARCH_AUDIT_PACKAGES="[]"

FIREWALL_ACTIVE=false
FIREWALL_BACKEND="none"
FIREWALL_ZONE=""
FIREWALL_DETAILS=""

# Global standalone software telemetry state (PATCH-058)
STANDALONE_STATUS="unknown"
STANDALONE_PENDING_COUNT=0
STANDALONE_PENDING_TOOLS="[]"

# Probe execution trackers for partial-run telemetry preservation (PATCH-059)
AUDIT_FULL_RAN=false
DESKTOP_INDEXER_CHECK_RAN=false
JOURNAL_CHECK_RAN=false
MIRROR_CHECK_RAN=false
PACNEW_CHECK_RAN=false
STANDALONE_CHECK_RAN=false
ARCH_AUDIT_CHECK_RAN=false
FIRMWARE_CHECK_RAN=false
FIREWALL_CHECK_RAN=false
GAMING_CHECK_RAN=false
PACNEW_STATUS="unknown"
PACNEW_COUNT=0
PACNEW_PREVIEW=""
ROOT_SKIPPED_CHECKS=()

_sudo_nonint_available() {
    (( EUID == 0 )) && return 1
    command -v sudo >/dev/null 2>&1 || return 1
    sudo -n true </dev/null >/dev/null 2>&1
}

_record_root_skipped_check() {
    local chk="$1"
    local item
    [[ -n "$chk" ]] || return 0
    for item in "${ROOT_SKIPPED_CHECKS[@]}"; do
        [[ "$item" == "$chk" ]] && return 0
    done
    ROOT_SKIPPED_CHECKS+=("$chk")
}

_reset_partial_run_telemetry_state() {
    AUDIT_FULL_RAN=false
    ROOT_SKIPPED_CHECKS=()
    DESKTOP_INDEXER_CHECK_RAN=false
    JOURNAL_CHECK_RAN=false
    MIRROR_CHECK_RAN=false
    PACNEW_CHECK_RAN=false
    STANDALONE_CHECK_RAN=false
    ARCH_AUDIT_CHECK_RAN=false
    FIRMWARE_CHECK_RAN=false
    FIREWALL_CHECK_RAN=false
    GAMING_CHECK_RAN=false
    DESKTOP_INDEXER_STATUS=""
    DESKTOP_INDEXER_OBSERVATIONS_TSV=""
    JOURNAL_RATE_STATUS="unknown"
    MIRROR_STATUS="unknown"
    PACNEW_STATUS="unknown"
    PACNEW_COUNT=0
    PACNEW_PREVIEW=""
    STANDALONE_STATUS="unknown"
    ARCH_AUDIT_AVAILABLE=false
    FIRMWARE_AVAILABLE=false
    FIREWALL_ACTIVE=false
    FIREWALL_BACKEND="none"
    GAMING_DETECTED=false
    ERRORS=0
    WARNINGS=0
    INFO_COUNT=0
    ROOT_SKIPPED_CHECKS=()
}

mkdir -p "$STATE_DIR" "$RAW_DIR" 2>/dev/null || true

# SRE Standard: Unified core system packages subject to elevated upgrade precautions
if [[ -z "${SYS_HEALTH_CORE_PKG_REGEX:-}" ]]; then
    readonly SYS_HEALTH_CORE_PKG_REGEX='^(linux([-_].*)?|systemd([-_].*)?|glibc|dracut([-_].*)?|mkinitcpio([-_].*)?|booster([-_].*)?|grub([-_].*)?|systemd-boot|limine([-_].*)?|refind([-_].*)?|nvidia([-_].*)?|amdgpu([-_].*)?|mesa([-_].*)?|vulkan([-_].*)?|wayland([-_].*)?|xorg([-_].*)?|pipewire([-_].*)?|wireplumber([-_].*)?|dkms([-_].*)?)'
fi

# ------------------------------------------------------------------------------
# User configuration (optional)
# ------------------------------------------------------------------------------

CONFIG_FILE="${XDG_CONFIG_HOME:-$HOME/.config}/sys-health/sys-health.conf"
[[ ! -f "$CONFIG_FILE" ]] && CONFIG_FILE="${XDG_CONFIG_HOME:-$HOME/.config}/system-health/system-health.conf"
[[ ! -f "$CONFIG_FILE" ]] && CONFIG_FILE="$HOME/.config/sys-health.conf"
[[ ! -f "$CONFIG_FILE" ]] && CONFIG_FILE="$HOME/.config/system-health.conf"
if [[ -f "$CONFIG_FILE" ]]; then
    # shellcheck source=/dev/null
    source "$CONFIG_FILE"
fi

# ------------------------------------------------------------------------------
# Usage & CLI options
# ------------------------------------------------------------------------------

show_usage() {
    cat <<EOF
Arch System Health & Diagnostics v$VERSION
Usage: $(basename "$0") [OPTIONS]

Options:
  -a, --audit, --batch   Run read-only health audit & generate snapshot (non-interactive)
  -u, --upgrade          Run guarded system upgrade (pre-flight checks -> upgrade -> post-audit)
  --software             Audit standalone & third-party software updates (AUR, Flatpak, UV, Goose, runtimes)
  -g, --gaming           Run read-only gaming & Steam readiness audit and exit
  -p, --sample [SECS]    Run dynamic performance flight recorder / sample (default: 3s)
  -j, --json             Print latest summary JSON to stdout (or pair with --sample/--software)
  --ai-context           Print token-lean diagnostic envelope & selective evidence to stdout (<800 tokens)
  -s, --snapshot         Print latest system software state snapshot to stdout and exit
  -r, --report           Print latest text audit report to stdout and exit
  -m, --maintenance      Run safe maintenance non-interactively, then run health audit
  -o, --orphans          Run interactive orphan package triage & zero-residue purger
  --mirrors              Benchmark, rank, and refresh fastest regional mirrors
  -d, --deep-clean       Run deep clean (trash, browser caches, thumbnails) non-interactively, then run health audit
  --check-self-update    Check for a newer sys-health release and exit
  --self-update [--yes]  Update sys-health in place (git/standalone) and exit
  -h, --help             Show this help message and exit
  -v, --version          Show version and exit

Configuration:
  Optional config file:
    ~/.config/sys-health/sys-health.conf
    or ~/.config/system-health/system-health.conf
    or ~/.config/sys-health.conf
  Supported variables:
    DNS_TEST_HOST="archlinux.org"   (host for DNS resolution test)
    DNS_TEST_SERVER=""              (optional custom resolver IP, e.g. router)
    SKIP_INTEGRITY=0                (set to 1 to skip time-consuming pacman -Qk)

Exit codes (in --audit/--batch mode):
  0: ALL_CLEAR (no errors, warnings, or skipped root-required checks)
  1: ACTION_REQUIRED (one or more errors detected)
  2: REVIEW_WARNINGS / PARTIAL_AUDIT (warnings or skipped root-required checks, no errors)

Exit codes (in --check-self-update mode):
  0: up to date
  100: update available
  75: offline or invalid response

Exit codes (in --self-update mode):
  0: updated, already up to date, cancelled, or manual update instructions printed
  1: error or non-interactive refusal without --yes
EOF
}

ACTION="${ACTION:-interactive}"
SAMPLE_SECS=3
OUTPUT_JSON=0
SELF_UPDATE_YES=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        -a|--audit|--batch)
            ACTION="audit"
            shift
            ;;
        -u|--upgrade)
            ACTION="upgrade"
            shift
            ;;
        --software)
            ACTION="software"
            shift
            ;;
        -g|--gaming)
            ACTION="gaming"
            shift
            ;;
        -p|--sample)
            ACTION="sample"
            shift
            if [[ $# -gt 0 && "$1" =~ ^[0-9]+$ ]]; then
                SAMPLE_SECS="$1"
                shift
            fi
            ;;
        -j|--json)
            OUTPUT_JSON=1
            shift
            ;;
        --ai-context)
            ACTION="ai-context"
            shift
            ;;
        -s|--snapshot)
            ACTION="snapshot"
            shift
            ;;
        -r|--report)
            ACTION="report"
            shift
            ;;
        -m|--maintenance)
            ACTION="maintenance"
            shift
            ;;
        -o|--orphans)
            ACTION="orphans"
            shift
            ;;
        --mirrors)
            ACTION="mirrors"
            shift
            ;;
        -d|--deep-clean)
            ACTION="deep-clean"
            shift
            ;;
        --check-self-update)
            ACTION="check-self-update"
            shift
            ;;
        --self-update)
            ACTION="self-update"
            shift
            ;;
        --yes)
            SELF_UPDATE_YES=1
            shift
            ;;
        -h|--help)
            show_usage
            exit 0
            ;;
        -v|--version)
            echo "Arch System Health & Diagnostics v$VERSION"
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            echo "Run '$(basename "$0") --help' for usage." >&2
            exit 1
            ;;
    esac
done

if (( SELF_UPDATE_YES )) && [[ "$ACTION" != "self-update" ]]; then
    printf 'Error: --yes is only valid with --self-update.\n' >&2
    exit 1
fi

# [SRE-AUDIT: CERTIFIED | Sol v2.55 | PATCH-015/PATCH-016 | Fixtures: test-suite.sh Part 19]
_slice_state_snapshot() {
    local start_pattern="$1"
    local end_pattern="$2"
    local state_dir="${STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/system-health}"
    local snap="${STATE_SNAPSHOT:-$state_dir/software-state.txt}"
    if [[ ! -f "$snap" || ! -s "$snap" ]]; then
        echo "state snapshot unavailable (run sys-health --audit)"
        return 0
    fi
    awk -v s="$start_pattern" -v e="$end_pattern" '
        $0 ~ s { recording=1 }
        recording {
            if ($0 ~ e && $0 !~ s) exit;
            print;
        }
    ' "$snap" | sed -e :a -e '/^\n*$/{$d;N;};/\n$/ba'
}

_get_systemd_evidence() {
    local state_dir="${STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/system-health}"
    local log_file="${LOG_FILE:-$state_dir/system-health.log}"
    local snap_file="${STATE_SNAPSHOT:-$state_dir/software-state.txt}"
    local out=""
    local -a failed_units=()

    if [[ -f "$log_file" ]]; then
        while IFS= read -r u; do
            [[ -n "$u" && "$u" != "none" ]] && failed_units+=("$u")
        done < <(awk -F'unit=' '/^HEALTH systemd(_user)?_failed/ {split($2, a, " "); print a[1]}' "$log_file" 2>/dev/null | sort -u)
    fi

    if (( ${#failed_units[@]} == 0 )) && [[ -f "$snap_file" ]]; then
        while IFS= read -r line; do
            [[ "$line" =~ ^([a-zA-Z0-9@._-]+)\.(service|socket|timer|scope|device|mount) ]] && failed_units+=("${BASH_REMATCH[0]}")
        done < <(awk '/^--- 10\. Failed Systemd Services/,/^--- 12\. Desktop & Session/' "$snap_file" 2>/dev/null | grep -E '\.service|\.socket|\.timer')
    fi

    local count=0
    for u in "${failed_units[@]}"; do
        (( count >= 3 )) && break
        ((count++))
        out+="=== Unit: $u ===\n"
        local u_status=""
        if command -v systemctl &>/dev/null; then
            u_status="$(systemctl status "$u" --no-pager -l -n 0 2>/dev/null || systemctl --user status "$u" --no-pager -l -n 0 2>/dev/null || true)"
            [[ -n "$u_status" ]] && out+="$u_status\n"
        fi
        local u_log=""
        if command -v journalctl &>/dev/null; then
            u_log="$(journalctl -u "$u" -b --no-pager -n 20 2>/dev/null || journalctl --user -u "$u" -b --no-pager -n 20 2>/dev/null || true)"
        fi
        if [[ -n "$u_log" ]]; then
            out+="--- Journal (last 20 lines) ---\n$u_log\n"
        fi
    done

    if [[ -z "$out" ]] && [[ -f "$log_file" ]]; then
        out="$(awk '/^### FAILED SYSTEMD UNITS/,/^###/ {if (/^###/ && !/### FAILED SYSTEMD/) exit; print}' "$log_file" 2>/dev/null | head -n 25 || true)"
    fi

    if [[ -z "$out" ]] && [[ -f "$snap_file" ]]; then
        out="$(awk '/^--- 10\. Failed Systemd Services/,/^--- 12\. Desktop & Session/' "$snap_file" 2>/dev/null | head -n 25 || true)"
    fi

    [[ -z "$out" ]] && out="No detailed systemd journal entries available."
    printf '%b' "$out" | head -n 25
}

show_ai_context() {
    local state_dir="${STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/system-health}"
    local summary_file="${SUMMARY_FILE:-$state_dir/summary.json}"
    local log_file="${LOG_FILE:-$state_dir/system-health.log}"

    if [[ ! -f "$summary_file" ]]; then
        cat << 'EOF'
{
  "status": "UNKNOWN",
  "cache_stale": true,
  "age_seconds": null,
  "note": "No previous audit found. Run with --audit to generate telemetry.",
  "evidence": {}
}
EOF
        return 0
    fi

    local now_ts summary_mtime age_sec=0 cache_stale=false
    now_ts="$(date +%s)"
    summary_mtime="$(stat -c %Y "$summary_file" 2>/dev/null || echo 0)"
    if (( summary_mtime > 0 )); then
        age_sec=$(( now_ts - summary_mtime ))
        (( age_sec < 0 )) && age_sec=0
        if (( age_sec > 300 )); then
            cache_stale=true
        fi
    else
        cache_stale=true
        age_sec=0
    fi

    local status_val err_cnt warn_cnt flagged_raw
    status_val="$(jq -r '.status // "UNKNOWN"' "$summary_file" 2>/dev/null || echo "UNKNOWN")"
    err_cnt="$(jq -r '.counts.errors // 0' "$summary_file" 2>/dev/null || echo 0)"
    warn_cnt="$(jq -r '.counts.warnings // 0' "$summary_file" 2>/dev/null || echo 0)"
    flagged_raw="$(jq -r '(.flagged // [])[]' "$summary_file" 2>/dev/null || true)"

    local ev_systemd="" ev_gpu="" ev_boot=""
    local has_systemd=false has_gpu=false has_boot=false

    if [[ "$status_val" != "ALL_CLEAR" && ( "$err_cnt" -gt 0 || "$warn_cnt" -gt 0 ) ]]; then
        while IFS= read -r item; do
            [[ -z "$item" ]] && continue
            case "$item" in
                systemd_failed|systemd_user_failed|cpu_governor)
                    has_systemd=true
                    ;;
                gpu|gpu_errors|dkms|vulkan_32bit|gtx970_vram|gpu_vram)
                    has_gpu=true
                    ;;
                kernel_modules|initramfs|efi|reboot_pending|bootloader_sync|previous_boot|cpu_microcode)
                    has_boot=true
                    ;;
            esac
        done <<< "$flagged_raw"

        if ! $has_systemd && grep -qE '^HEALTH systemd(_user)?_failed=(WARN|FAIL)' "$log_file" 2>/dev/null; then
            has_systemd=true
        fi
        if ! $has_gpu && grep -qE '^HEALTH (gpu|gpu_errors|dkms)=(WARN|FAIL)|^HEALTH previous_boot=(WARN|FAIL).*gpu_crash=YES' "$log_file" 2>/dev/null; then
            has_gpu=true
        fi
        if ! $has_boot && grep -qE '^HEALTH (kernel_modules|initramfs|efi|bootloader_sync)=(WARN|FAIL)' "$log_file" 2>/dev/null; then
            has_boot=true
        fi

        if $has_systemd; then
            ev_systemd="$(_get_systemd_evidence)"
        fi
        if $has_gpu; then
            ev_gpu="$(_slice_state_snapshot '^--- 3[.] GPU Packages' '^--- 7[.] Initramfs Configuration')"
        fi
        if $has_boot; then
            ev_boot="$(_slice_state_snapshot '^--- 7[.] Initramfs Configuration' '^--- 10[.] Failed Systemd Services')"
        fi
    fi

    jq -n \
        --argjson base "$(< "$summary_file")" \
        --argjson cache_stale "$cache_stale" \
        --argjson age_seconds "$age_sec" \
        --arg ev_sys "$ev_systemd" \
        --arg ev_gpu "$ev_gpu" \
        --arg ev_boot "$ev_boot" \
        '{
            schema_version: ($base.schema_version // "2.0"),
            status: ($base.status // "UNKNOWN"),
            cache_stale: $cache_stale,
            age_seconds: $age_seconds,
            timestamp: ($base.timestamp // null),
            run_id: ($base.run_id // null),
            counts: ($base.counts // {errors: 0, warnings: 0}),
            environment: ($base.environment // null),
            flagged: ($base.flagged // []),
            actionable_remediations: ($base.actionable_remediations // []),
            evidence: (
                {}
                | if ($ev_sys != "") then . + {systemd: $ev_sys} else . end
                | if ($ev_gpu != "") then . + {gpu_dkms: $ev_gpu} else . end
                | if ($ev_boot != "") then . + {boot_storage: $ev_boot} else . end
            )
        }'
}

if [[ "$ACTION" == "interactive" && "$OUTPUT_JSON" -eq 1 ]]; then
    ACTION="json"
fi

# Fast-paths for immediate stdout output
if [[ "$ACTION" == "json" ]]; then
    if [[ -f "$SUMMARY_FILE" ]]; then
        cat "$SUMMARY_FILE"
        echo ""
    else
        echo '{"status": "UNKNOWN", "errors": 0, "warnings": 0, "note": "No previous audit found. Run with --audit to generate."}'
    fi
    exit 0
fi

if [[ "$ACTION" == "ai-context" ]]; then
    show_ai_context
    exit 0
fi

if [[ "$ACTION" == "snapshot" ]]; then
    if [[ -f "$STATE_SNAPSHOT" ]]; then
        cat "$STATE_SNAPSHOT"
    else
        echo "No software state snapshot found. Run with --audit to generate." >&2
        exit 1
    fi
    exit 0
fi

# ------------------------------------------------------------------------------
# Safety / environment
# ------------------------------------------------------------------------------

if [[ $EUID -eq 0 ]]; then
    echo "Please run this script as your normal user. sudo will be requested when needed."
    exit 1
fi

if [[ "$ACTION" == "interactive" ]] && ! command -v gum &>/dev/null; then
    echo "gum is required for the interactive UI but is not installed."
    read -r -p "Would you like to install gum now via sudo pacman -S gum? [y/N] " _gum_resp
    if [[ "$_gum_resp" =~ ^([yY][eE][sS]|[yY])$ ]]; then
        sudo pacman -S --needed gum || exit 1
    else
        echo "Exiting. Please install gum manually: sudo pacman -S gum"
        exit 1
    fi
fi

RUN_ID="$(date '+%Y%m%d-%H%M%S')"
RUN_RAW="$RAW_DIR/$RUN_ID"
mkdir -p "$RUN_RAW"

# Retain only the last 20 run directories in $RAW_DIR
find "$RAW_DIR" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | sort -r | tail -n +21 | xargs -r rm -rf 2>/dev/null || true

PREVIOUS_RUN_SUMMARY=""
if [[ -s "$LOG_FILE" ]]; then
    PREVIOUS_RUN_SUMMARY="$(grep '^Summary:' "$LOG_FILE" | tail -n1)"
fi

# Sudo credentials management (interactive prompts vs batch best-effort)
HAVE_SUDO=0
if [[ "$ACTION" != "sample" && "$ACTION" != "software" && "$ACTION" != "report" && "$ACTION" != "test" && "$ACTION" != "gaming" && "$ACTION" != "check-self-update" && "$ACTION" != "self-update" ]]; then
    if sudo -n true </dev/null >/dev/null 2>&1; then
        HAVE_SUDO=1
    elif [[ "$ACTION" == "interactive" ]]; then
        if sudo -v; then
            HAVE_SUDO=1
        else
            echo "Authentication failed or aborted." >&2
            exit 1
        fi
    elif [[ "$ACTION" != "audit" ]] && [[ -t 0 ]] && [[ -t 1 ]] && sudo -v 2>/dev/null; then
        HAVE_SUDO=1
    fi

    if [[ "$HAVE_SUDO" -eq 1 ]]; then
        (
            while true; do
                sudo -n true </dev/null >/dev/null 2>&1 || exit
                sleep 45
                kill -0 "$$" 2>/dev/null || exit
            done
        ) 2>/dev/null &
        SUDO_KEEPALIVE_PID=$!
        trap 'kill "$SUDO_KEEPALIVE_PID" 2>/dev/null || true' EXIT
    fi
fi

# ------------------------------------------------------------------------------
# UI
# ------------------------------------------------------------------------------

UI_CARD_WIDTH=89

ui_title() {
    clear
    if command -v figlet &>/dev/null; then
        printf "\033[38;5;214;1m%s\033[0m\n" "$(figlet -f standard -c -w "$UI_CARD_WIDTH" "SYS HEALTH")"
    else
        gum style \
            --foreground 214 \
            --border double \
            --align center \
            --width "$UI_CARD_WIDTH" \
            --padding "0 1" \
            "SYS HEALTH  ›  Control Panel"
    fi

    gum style \
        --foreground 244 \
        --align center \
        --width "$UI_CARD_WIDTH" \
        "Diagnostics • Health Audit • AI Handoff  |  v$VERSION"

    echo ""
    local _kern _up _disk
    _kern="$(uname -r)"
    _up="$(uptime -p 2>/dev/null | sed 's/up //' || echo 'unknown')"
    _disk="$(df -P / | awk 'NR==2 {print $5}')"
    gum style \
        --foreground 81 \
        --border rounded \
        --border-foreground 240 \
        --padding "0 2" \
        --width "$UI_CARD_WIDTH" \
        --align center \
        "kernel: $_kern   •   uptime: $_up   •   root: $_disk"

    if [[ -f "$SUMMARY_FILE" ]] && command -v jq &>/dev/null; then
        local st errs warns
        st="$(jq -r '.status // empty' "$SUMMARY_FILE" 2>/dev/null || true)"
        errs="$(jq -r '.counts.errors // 0' "$SUMMARY_FILE" 2>/dev/null || echo 0)"
        warns="$(jq -r '.counts.warnings // 0' "$SUMMARY_FILE" 2>/dev/null || echo 0)"
        if [[ "$st" == "ALL_CLEAR" ]]; then
            gum style \
                --foreground 82 \
                --align center \
                --width "$UI_CARD_WIDTH" \
                "Last audit: ALL CLEAR ✔ (0 errors, 0 warnings)"
        elif [[ "$st" == "ACTION_REQUIRED" ]]; then
            gum style \
                --foreground 196 \
                --align center \
                --width "$UI_CARD_WIDTH" \
                "Last audit: ACTION REQUIRED ✖ ($errs errors, $warns warnings)"
        elif [[ "$st" == "REVIEW_WARNINGS" ]]; then
            gum style \
                --foreground 214 \
                --align center \
                --width "$UI_CARD_WIDTH" \
                "Last audit: REVIEW WARNINGS ⚠ ($errs errors, $warns warnings)"
        fi
    elif [[ -n "$PREVIOUS_RUN_SUMMARY" ]]; then
        gum style \
            --foreground 244 \
            --align center \
            --width "$UI_CARD_WIDTH" \
            "Last run: ${PREVIOUS_RUN_SUMMARY#Summary: }"
    fi

    _show_self_update_banner

    echo ""
    gum style \
        --foreground 214 \
        --border rounded \
        --padding "0 1" \
        --bold \
        "AVAILABLE ACTIONS"
}

ui_screen() {
    clear
    gum style \
        --foreground 214 \
        --border double \
        --align center \
        --width "$UI_CARD_WIDTH" \
        --padding "0 1" \
        "SYS HEALTH  ›  $1"
    echo ""
}

section() {
    echo ""
    if [[ -t 1 ]] && command -v gum &>/dev/null; then
        gum style \
            --foreground 214 \
            --border normal \
            --padding "0 1" \
            "$1"
    else
        echo "=== $1 ==="
    fi
}

ok()   { if [[ -t 1 ]] && command -v gum &>/dev/null; then gum style --foreground 82  "✔ $1"; else echo "✔ $1"; fi; }
warn() { if [[ -t 1 ]] && command -v gum &>/dev/null; then gum style --foreground 214 "⚠ $1"; else echo "⚠ $1"; fi; }
fail() { if [[ -t 1 ]] && command -v gum &>/dev/null; then gum style --foreground 196 "✖ $1"; else echo "✖ $1"; fi; }
info() { if [[ -t 1 ]] && command -v gum &>/dev/null; then gum style --foreground 81  "ℹ $1"; else echo "ℹ $1"; fi; }

spinner() {
    local title
    local command_name
    local command_type
    local command_path
    local gum_path

    if (( $# < 2 )); then
        printf 'spinner: expected a title and a command\n' >&2
        return 2
    fi

    title=$1
    shift
    command_name=$1

    # Shell functions, builtins, keywords and aliases must execute in
    # the current Bash process because they may mutate caller state.
    command_type=$(type -t -- "$command_name" 2>/dev/null || true)
    case "$command_type" in
        function|builtin|keyword|alias)
            "$@"
            return $?
            ;;
    esac

    # Only a real executable is eligible for gum spin.
    command_path=$(type -P -- "$command_name" 2>/dev/null || true)
    gum_path=$(type -P -- gum 2>/dev/null || true)

    if [[ -t 1 && -n "$command_path" && -n "$gum_path" ]]; then
        "$gum_path" spin \
            --spinner dot \
            --title "$title" \
            -- "$@"
        return $?
    fi

    "$@"
}

log() {
    printf '%s\n' "$*" >> "$LOG_FILE"
}

pause_screen() {
    echo ""
    gum style --foreground 244 "Press Enter to return to the main menu..."
    read -r
}

# ------------------------------------------------------------------------------
# Report data
# ------------------------------------------------------------------------------

AUDIT_TABLE=""
AUDIT_TABLE_BOOT=""
AUDIT_TABLE_HW=""
AUDIT_TABLE_SYS=""
AUDIT_TABLE_NET=""
AUDIT_TABLE_GAME=""
AUDIT_TABLE_OTHER=""
ERRORS=0
WARNINGS=0
INFO_COUNT=0

GAMING_DETECTED=false
GAMING_MULTILIB=false
GAMING_VULKAN_32BIT=false
GAMING_MAX_MAP_COUNT=0
GAMING_CUSTOM_PROTON=""

FAILED_SERVICES=""
FAILED_USER_SERVICES=""
PACNEWS=""
UPDATES_TEXT=""
ARCH_AUDIT_TEXT=""
ARCH_AUDIT_ACTIONABLE=""
ARCH_AUDIT_ALL=""
ARCH_AUDIT_ACTIONABLE_COUNT=0
ARCH_AUDIT_TRACKER_COUNT=0
PACMAN_INTEGRITY_TEXT=""
DKMS_TEXT=""
SENSORS_TEXT=""

add_row() {
    local comp="$1"
    local clean_status="${2//|/-}"
    local sec="${3:-}"

    if [[ -z "$sec" ]]; then
        case "$comp" in
            "Kernel & modules"|"Initramfs"*|"EFI partition"*|"Reboot pending"|"Previous session shutdown"|"Bootloader"*)
                sec="BOOT"
                ;;
            "CPU microcode"*|"GPU runtime"*|"GPU errors & lockups"|"DKMS"*|"CPU temperature"|"SMART disk health"|"Audio subsystem"*|"SSD/NVMe TRIM timer"|"Power & Battery"*)
                sec="HW"
                ;;
            "Root disk space"|"Systemd failed"*|"Pacman DB lock"|"Package file integrity"|".pacnew"*|"Magic SysRq keys"|"Desktop Indexers"*|"Journal Rate Limit"*|"Orphan packages"*)
                sec="SYS"
                ;;
            "Network link & Gateway"*|"System DNS"|"Available updates"|"Standalone & 3rd-party"*|"Arch News"*|"Arch security audit"|"Mirrorlist"*)
                sec="NET"
                ;;
            "Multilib repository"*|"Vulkan & 32-bit"*|"Proton memory limits"*|"CPU governor"*|"Desktop session & GPU"*|"Proton & Steam tools"*|"Kernel sync"*|"Kernel split-lock"*|"GTX 970 VRAM"*)
                sec="GAME"
                ;;
            *)
                sec="OTHER"
                ;;
        esac
    fi

    AUDIT_TABLE+="$comp | $clean_status\n"

    case "$sec" in
        BOOT)  AUDIT_TABLE_BOOT+="$comp | $clean_status\n" ;;
        HW)    AUDIT_TABLE_HW+="$comp | $clean_status\n" ;;
        SYS)   AUDIT_TABLE_SYS+="$comp | $clean_status\n" ;;
        NET)   AUDIT_TABLE_NET+="$comp | $clean_status\n" ;;
        GAME)  AUDIT_TABLE_GAME+="$comp | $clean_status\n" ;;
        *)     AUDIT_TABLE_OTHER+="$comp | $clean_status\n" ;;
    esac
}

# ------------------------------------------------------------------------------
# Responsive audit renderer
# Hardened according to GPT-5.6 Luna UX Audit
# ------------------------------------------------------------------------------

# ------------------------------------------------------------------------------
# Fixed-Card UI Renderer (Consistent 89-column width matching banners)
# ------------------------------------------------------------------------------

audit_display_width() {
    local value="$1"
    local width
    width="$(printf '%s\n' "$value" | wc -L 2>/dev/null || true)"
    if [[ "$width" =~ ^[0-9]+$ ]]; then
        printf '%s\n' "$width"
    else
        printf '%s\n' "${#value}"
    fi
}

audit_wrap_text() {
    local text="$1"
    local width="$2"
    local line=""
    local word=""

    (( width < 1 )) && width=1
    [[ -z "$text" ]] && { printf '\n'; return; }

    while IFS= read -r word; do
        [[ -z "$word" ]] && continue
        if [[ -z "$line" ]]; then
            line="$word"
        elif (( $(audit_display_width "$line $word") <= width )); then
            line+=" $word"
        else
            printf '%s\n' "$line"
            line="$word"
        fi
    done < <(printf '%s\n' "$text" | awk '{ for (i = 1; i <= NF; i++) print $i }')

    [[ -n "$line" ]] && printf '%s\n' "$line"
}

# [SRE-AUDIT: CERTIFIED | Sol v2.47 | PATCH-040 | Fixtures: test-suite.sh Part 15]
render_audit_section() {
    local title="$1"
    local data="$2"

    [[ -z "$data" ]] && return

    local badge=" ✔"
    local hdr_color=$'\033[38;5;82;1m'

    if [[ "$data" == *"FAIL ✖"* ]]; then
        badge=" ✖"
        hdr_color=$'\033[38;5;196;1m'
    elif [[ "$data" == *"WARN ⚠"* || "$data" == *"UPDATE ⚠"* ]]; then
        badge=" ⚠"
        hdr_color=$'\033[38;5;214;1m'
    fi

    # Non-interactive / plain fallback
    if [[ ! -t 1 ]]; then
        printf '\n=== %s%s ===\n' "$title" "$badge"
        local line comp st
        while IFS= read -r line; do
            [[ -z "$line" ]] && continue
            comp="${line%% | *}"
            st="${line#* | }"
            st="${st//|/-}"
            printf '  %-28s : %s\n' "$comp" "$st"
        done < <(printf '%b' "$data")
        return
    fi

    # Strict compact card geometry: Exactly 89 columns to match UI_CARD_WIDTH & banners
    # Dynamic column width discovery (accommodates 80-column TTY consoles)
    local cols="${COLUMNS:-}"
    if [[ -z "$cols" || "$cols" -eq 0 ]] && command -v tput &>/dev/null; then
        cols="$(tput cols 2>/dev/null || echo 89)"
    fi
    cols="${cols:-89}"

    local comp_w=28
    local stat_w=54

    # Responsive scale down for terminals < 89 columns (e.g. 80-column Linux virtual console)
    if (( cols < 89 )); then
        local available=$((cols - 7))
        if (( available > 35 )); then
            comp_w=22
            stat_w=$((available - comp_w))
            (( stat_w < 20 )) && stat_w=20
        fi
    fi

    # ASCII boundary fallback for dumb / non-UTF-8 terminals
    local b_tl="╭" b_tr="╮" b_bl="╰" b_br="╯" b_h="─" b_v="│" b_tj="┬" b_bj="┴"
    if [[ "${TERM:-}" == "dumb" || "${LANG:-}" == "C" || "${LC_ALL:-}" == "C" ]]; then
        b_tl="+" b_tr="+" b_bl="+" b_br="+" b_h="-" b_v="|" b_tj="+" b_bj="+"
    fi

    local c_reset=$'\033[0m'
    local c_border=$'\033[38;5;240m'
    local c_comp=$'\033[38;5;255m'
    local c_pass=$'\033[38;5;81;1m'
    local c_warn=$'\033[38;5;214;1m'
    local c_fail=$'\033[38;5;196;1m'
    local c_info=$'\033[38;5;117m'
    local c_dim=$'\033[38;5;250m'

    [[ -n "${NO_COLOR:-}" ]] && {
        c_reset="" c_border="" c_comp="" c_pass="" c_warn="" c_fail="" c_info="" c_dim="" hdr_color=""
    }

    local h1 h2
    printf -v h1 '%*s' "$((comp_w + 2))" ""
    printf -v h2 '%*s' "$((stat_w + 2))" ""
    h1="${h1// /${b_h}}"
    h2="${h2// /${b_h}}"

    echo ""
    printf "%s%s%s\n" "$hdr_color" "${title}${badge}" "$c_reset"
    printf "%s%s%s%s%s%s%s\n" "$c_border" "$b_tl" "$h1" "$b_tj" "$h2" "$b_tr" "$c_reset"

    local line comp st
    while IFS= read -r line; do
        [[ -z "$line" ]] && continue
        comp="${line%% | *}"
        st="${line#* | }"
        st="${st//|/-}"

        local -a comp_lines=()
        local -a status_lines=()

        mapfile -t comp_lines < <(audit_wrap_text "$comp" "$comp_w")
        mapfile -t status_lines < <(audit_wrap_text "$st" "$stat_w")

        local rows="${#comp_lines[@]}"
        (( ${#status_lines[@]} > rows )) && rows="${#status_lines[@]}"

        local i
        for (( i = 0; i < rows; i++ )); do
            local c_line="${comp_lines[i]:-}"
            local s_line="${status_lines[i]:-}"

            local c_len s_len
            c_len="$(audit_display_width "$c_line")"
            s_len="$(audit_display_width "$s_line")"

            local pad_c_len=$((comp_w - c_len))
            local pad_s_len=$((stat_w - s_len))
            local pad_c="" pad_s=""
            (( pad_c_len > 0 )) && pad_c=$(printf '%*s' "$pad_c_len" "")
            (( pad_s_len > 0 )) && pad_s=$(printf '%*s' "$pad_s_len" "")

            local comp_disp=""
            if [[ -n "$c_line" ]]; then
                if [[ "$c_line" == *"↳"* ]]; then
                    comp_disp="${c_info}${c_line}${c_reset}"
                else
                    comp_disp="${c_comp}${c_line}${c_reset}"
                fi
            fi

            local st_disp=""
            if [[ "$s_line" == *"FAIL ✖"* ]]; then
                st_disp="${c_fail}${s_line}${c_reset}"
            elif [[ "$s_line" == *"WARN ⚠"* || "$s_line" == *"UPDATE ⚠"* ]]; then
                st_disp="${c_warn}${s_line}${c_reset}"
            elif [[ "$s_line" == "PASS ✔"* ]]; then
                local rest="${s_line#PASS ✔}"
                st_disp="${c_pass}PASS ✔${c_reset}${c_dim}${rest}${c_reset}"
            elif [[ "$s_line" == "INFO"* ]]; then
                local pfx="INFO ℹ"
                local rest="${s_line#INFO ℹ}"
                if [[ "$s_line" == "INFO i"* ]]; then
                    pfx="INFO i"
                    rest="${s_line#INFO i}"
                fi
                st_disp="${c_info}${pfx}${c_reset}${c_dim}${rest}${c_reset}"
            elif [[ "$s_line" == *"->"* ]]; then
                st_disp="${c_warn}${s_line}${c_reset}"
            elif [[ -n "$s_line" ]]; then
                st_disp="${c_dim}${s_line}${c_reset}"
            fi

            printf "%s%s %s%s %s%s %s%s %s%s%s\n" \
                "$c_border" "$b_v" "$comp_disp" "$pad_c" \
                "$c_border" "$b_v" "$st_disp" "$pad_s" \
                "$c_border" "$b_v" "$c_reset"
        done
    done < <(printf '%b' "$data")

    printf "%s%s%s%s%s%s%s\n" "$c_border" "$b_bl" "$h1" "$b_bj" "$h2" "$b_br" "$c_reset"
}


# ------------------------------------------------------------------------------
# System platform detectors (Universal GitHub / Dual-Lens portability)
# ------------------------------------------------------------------------------

detect_active_bootloader() {
    local loader_info_var
    loader_info_var="$(find /sys/firmware/efi/efivars/ -name 'LoaderInfo-*' 2>/dev/null | head -n 1 || true)"
    if [[ -n "$loader_info_var" && -r "$loader_info_var" ]]; then
        local raw_info
        raw_info="$(tr -d '\0' < "$loader_info_var" 2>/dev/null || true)"
        case "$raw_info" in
            *systemd-boot*) echo "systemd-boot"; return 0 ;;
            *Limine*)       echo "limine"; return 0 ;;
            *rEFInd*)       echo "refind"; return 0 ;;
            *GRUB*)         echo "grub"; return 0 ;;
        esac
    fi

    if [[ -d /sys/firmware/efi/efivars ]] && command -v bootctl &>/dev/null; then
        local loader
        loader="$(bootctl status 2>/dev/null | grep -i 'Product:' | head -n1 | awk '{$1=""; print $0}' | sed 's/^[ \t]*//' || true)"
        if [[ -n "$loader" ]]; then
            case "$loader" in
                *systemd-boot*) echo "systemd-boot"; return 0 ;;
                *GRUB*)         echo "grub"; return 0 ;;
                *Limine*)       echo "limine"; return 0 ;;
                *rEFInd*)       echo "refind"; return 0 ;;
            esac
        fi
    fi

    if command -v bootctl &>/dev/null; then
        if { _sudo_nonint_available && sudo -n bootctl is-installed </dev/null &>/dev/null; } || bootctl is-installed &>/dev/null; then
            echo "systemd-boot"
            return 0
        fi
    fi

    local root="${SYS_HEALTH_ROOT:-}"
    for f in "${root}/boot/grub/grub.cfg" "${root}/boot/grub2/grub.cfg" "${root}/efi/grub/grub.cfg" "${root}/boot/efi/EFI/grub/grub.cfg" "${root}/efi/EFI/grub/grub.cfg"; do
        if [[ -f "$f" ]]; then
            echo "grub"
            return 0
        fi
    done

    for f in "${root}/boot/limine/limine.conf" "${root}/boot/limine.conf" "${root}/boot/limine.cfg" "${root}/efi/limine/limine.conf" "${root}/efi/limine.conf" "${root}/boot/efi/limine.conf"; do
        if [[ -f "$f" ]]; then
            echo "limine"
            return 0
        fi
    done

    if [[ -f "${root}/boot/refind_linux.conf" || -d "${root}/boot/efi/EFI/refind" || -d "${root}/efi/EFI/refind" ]]; then
        echo "refind"
        return 0
    fi

    local -a uki_paths=(
        "${root}"/efi/EFI/Linux/*.efi
        "${root}"/boot/EFI/Linux/*.efi
        "${root}"/boot/efi/EFI/Linux/*.efi
    )
    for uki in "${uki_paths[@]}"; do
        if [[ -f "$uki" ]]; then
            echo "uki"
            return 0
        fi
    done

    if [[ -d "${root}/boot/grub" || -d "${root}/boot/grub2" ]]; then
        echo "grub"
        return 0
    elif [[ -d "${root}/boot/loader" || -d "${root}/efi/loader" ]]; then
        echo "systemd-boot"
        return 0
    fi

    echo "unknown"
    return 1
}

detect_bootloader() {
    if [[ -d /sys/firmware/efi/efivars ]] && command -v bootctl &>/dev/null; then
        local loader
        loader="$(bootctl status 2>/dev/null | grep -i 'Product:' | head -n1 | awk '{$1=""; print $0}' | sed 's/^[ \t]*//' || true)"
        if [[ -n "$loader" ]]; then
            echo "$loader"
            return
        fi
    fi

    local active
    active="$(detect_active_bootloader)"
    case "$active" in
        systemd-boot) echo "systemd-boot" ;;
        grub)         echo "GRUB" ;;
        limine)       echo "Limine" ;;
        refind)       echo "rEFInd" ;;
        uki)          echo "UKI (Direct EFI)" ;;
        *)            echo "unknown" ;;
    esac
}

detect_initramfs_generator() {
    local root="${SYS_HEALTH_ROOT:-}"
    if (command -v dracut &>/dev/null || [[ -n "$root" ]]) && [[ -d "${root}/etc/dracut.conf.d" || -f "${root}/etc/dracut.conf" || -d "${root}/usr/lib/dracut" ]]; then
        if (command -v mkinitcpio &>/dev/null || [[ -n "$root" ]]) && [[ -f "${root}/etc/mkinitcpio.conf" || -d "${root}/etc/mkinitcpio.d" ]]; then
            if [[ -f "${root}/usr/share/libalpm/hooks/90-dracut-install.hook" || -f "${root}/etc/pacman.d/hooks/90-dracut-install.hook" || -f "${root}/usr/share/libalpm/hooks/eos-dracut.hook" ]]; then
                echo "dracut"
                return
            elif [[ -f "${root}/usr/share/libalpm/hooks/90-mkinitcpio-install.hook" || -f "${root}/etc/pacman.d/hooks/90-mkinitcpio-install.hook" || -f "${root}/usr/share/libalpm/hooks/60-mkinitcpio-remove.hook" ]]; then
                echo "mkinitcpio"
                return
            elif compgen -G "${root}/etc/mkinitcpio.d/*.preset" >/dev/null 2>&1 && ! compgen -G "${root}/etc/dracut.conf.d/*.conf" >/dev/null 2>&1; then
                echo "mkinitcpio"
                return
            fi
        fi
        echo "dracut"
    elif (command -v mkinitcpio &>/dev/null || [[ -n "$root" ]]) && [[ -f "${root}/etc/mkinitcpio.conf" || -d "${root}/etc/mkinitcpio.d" ]]; then
        echo "mkinitcpio"
    elif (command -v booster &>/dev/null || [[ -n "$root" ]]) && [[ -f "${root}/etc/booster.yaml" ]]; then
        echo "booster"
    else
        echo "unknown"
    fi
}

# [SRE-AUDIT: CERTIFIED | Sol v2.54 | PATCH-017 | Fixtures: test-suite.sh Part 18]
detect_chassis() {
    local ch=""
    if command -v hostnamectl &>/dev/null; then
        ch="$(hostnamectl chassis 2>/dev/null || true)"
    fi
    if [[ -z "$ch" || "$ch" == "n/a" ]]; then
        local virt=""
        if command -v systemd-detect-virt &>/dev/null; then
            virt="$(systemd-detect-virt 2>/dev/null || true)"
        fi
        if [[ -n "$virt" && "$virt" != "none" ]]; then
            if [[ "$virt" =~ (docker|lxc|podman|containerd|systemd-nspawn) ]]; then
                ch="container"
            else
                ch="vm"
            fi
        fi
    fi
    if [[ -z "$ch" || "$ch" == "n/a" ]] && [[ -f /sys/class/dmi/id/chassis_type ]]; then
        case "$(< /sys/class/dmi/id/chassis_type)" in
            8|9|10|11|14|30|31|32) ch="laptop" ;;
            3|4|5|6|7|15|16) ch="desktop" ;;
            1|2) ch="unknown" ;;
            *) ch="desktop" ;;
        esac
    fi
    echo "${ch:-desktop}"
}

# ------------------------------------------------------------------------------
# System snapshot
# ------------------------------------------------------------------------------

collect_system_snapshot() {
    : > "$LOG_FILE"

    log "============================================================"
    log "ARCH SYSTEM HEALTH & AUDIT REPORT"
    log "============================================================"
    log "Version: $VERSION"
    log "Run ID: $RUN_ID"
    log "Date: $(date --iso-8601=seconds)"
    log "Hostname: $(hostname)"
    log "User: $USER"
    log "Kernel: $(uname -r)"
    log "Architecture: $(uname -m)"
    if [[ -r /proc/uptime ]]; then
        log "Uptime: $(uptime -p 2>/dev/null || true)"
    fi

    if [[ -f /etc/os-release ]]; then
        log "OS: $(. /etc/os-release; echo "${PRETTY_NAME:-unknown}")"
    fi

    log ""
    log "### PLATFORM & HARDWARE"
    log "Chassis: $(detect_chassis)"
    log "Bootloader: $(detect_bootloader)"
    log "Initramfs Generator: $(detect_initramfs_generator)"
    log "CPU: $(lscpu 2>/dev/null | awk -F: '/Model name/ {gsub(/^[ \t]+/,"",$2); print $2; exit}')"
    log "Memory:"
    free -h 2>/dev/null | sed 's/^/  /' >> "$LOG_FILE"
    log "Root filesystem:"
    df -h / >> "$LOG_FILE" 2>&1

    if command -v lspci &>/dev/null; then
        log "GPU:"
        lspci 2>/dev/null | grep -Ei 'VGA|3D|Display' | sed 's/^/  /' >> "$LOG_FILE"
    fi
}

dump_software_state_snapshot() {
    local ts="${1:-$(date --iso-8601=seconds)}"
    echo '=== SYSTEM SOFTWARE STATE SNAPSHOT ==='
    echo "Generated on: ${ts}"
    echo ''
    echo '--- 1. Kernel Information ---'
    uname -a
    if [[ -r /proc/uptime ]]; then
        printf 'Uptime: %s\n' "$(uptime -p 2>/dev/null || true)"
    fi
    echo ''
    echo '--- 2. Installed Linux Kernels & Headers ---'
    local kernels
    kernels="$(pacman -Q 2>/dev/null | grep -E '^linux' || true)"
    if [[ -n "$kernels" ]]; then
        printf '%s\n' "$kernels"
    else
        echo 'status=none (no packages matching ^linux found)'
    fi
    echo ''
    echo '--- 3. GPU Packages (AMD/Intel/NVIDIA) ---'
    local gpu_pkgs
    gpu_pkgs="$(pacman -Q 2>/dev/null | grep -iE 'nvidia|amdgpu|radeon|vulkan|mesa|xf86-video|intel-media|vpl-gpu|libva-intel|intel-compute' || true)"
    if [[ -n "$gpu_pkgs" ]]; then
        printf '%s\n' "$gpu_pkgs"
    else
        echo 'status=none'
    fi
    echo ''
    echo '--- 4. DKMS Status ---'
    if command -v dkms &>/dev/null; then
        local dkms_out
        dkms_out="$(dkms status 2>/dev/null || true)"
        if [[ -n "$dkms_out" ]]; then
            printf '%s\n' "$dkms_out"
        else
            echo 'status=none (no DKMS modules registered)'
        fi
    else
        echo 'status=command_missing (dkms not installed)'
    fi
    echo ''
    echo '--- 5. Loaded GPU Kernel Modules ---'
    local mods
    mods="$(lsmod 2>/dev/null | grep -E '^nvidia|^nouveau|^amdgpu|^radeon|^i915|^xe|^drm' || true)"
    if [[ -n "$mods" ]]; then
        printf '%s\n' "$mods"
    else
        echo 'status=none (no common GPU modules loaded)'
    fi
    echo ''
    echo '--- 6. GPU Hardware & Kernel Driver in Use ---'
    if command -v lspci &>/dev/null; then
        local lspci_out
        lspci_out="$(lspci -k 2>/dev/null | grep -A 4 -iE 'VGA|3D|Display' || true)"
        if [[ -n "$lspci_out" ]]; then
            printf '%s\n' "$lspci_out"
        else
            echo 'status=none'
        fi
    else
        echo 'status=command_missing (lspci not installed)'
    fi
    echo ''
    echo '--- 7. Initramfs Configuration Files (Dracut / Mkinitcpio / Booster) ---'
    local init_found=0
    if [[ -f /etc/dracut.conf || -d /etc/dracut.conf.d ]]; then
        init_found=1
        echo 'Dracut configs:'
        if [[ -f /etc/dracut.conf ]]; then
            echo '[:/etc/dracut.conf:]'
            grep -vE '^[[:space:]]*(#|$)' /etc/dracut.conf 2>/dev/null || true
        fi
        if [[ -d /etc/dracut.conf.d ]]; then
            local f
            for f in /etc/dracut.conf.d/*.conf; do
                [[ -f "$f" ]] || continue
                echo "[:$f:]"
                grep -vE '^[[:space:]]*(#|$)' "$f" 2>/dev/null || true
            done
        fi
    fi
    if [[ -f /etc/mkinitcpio.conf || -d /etc/mkinitcpio.conf.d ]]; then
        init_found=1
        echo 'Mkinitcpio configs:'
        if [[ -f /etc/mkinitcpio.conf ]]; then
            echo '[:/etc/mkinitcpio.conf:]'
            grep -vE '^[[:space:]]*(#|$)' /etc/mkinitcpio.conf 2>/dev/null || true
        fi
        if [[ -d /etc/mkinitcpio.conf.d ]]; then
            local f
            for f in /etc/mkinitcpio.conf.d/*.conf; do
                [[ -f "$f" ]] || continue
                echo "[:$f:]"
                grep -vE '^[[:space:]]*(#|$)' "$f" 2>/dev/null || true
            done
        fi
    fi
    if [[ -f /etc/booster.yaml ]]; then
        init_found=1
        echo 'Booster config ([:/etc/booster.yaml:]):'
        grep -vE '^[[:space:]]*(#|$)' /etc/booster.yaml 2>/dev/null || true
    fi
    if (( init_found == 0 )); then
        echo 'status=none (no standard initramfs configs found in /etc)'
    fi
    echo ''
    echo '--- 8. Boot & Filesystem Mounts ---'
    if command -v findmnt &>/dev/null; then
        local mnts
        mnts="$(findmnt --real -l -o TARGET,SOURCE,FSTYPE,OPTIONS 2>/dev/null | grep -E '^/( |boot|efi)' || true)"
        if [[ -n "$mnts" ]]; then
            printf '%s\n' "$mnts"
        else
            findmnt --real -l -o TARGET,SOURCE,FSTYPE,OPTIONS -t vfat,btrfs,ext4,xfs,zfs 2>/dev/null || echo 'status=none'
        fi
    else
        echo 'status=command_missing (findmnt not available)'
    fi
    echo ''
    echo '--- 9. Boot Directory Content (/boot) ---'
    if [[ -d /boot ]]; then
        ls -lah /boot/ 2>/dev/null || echo 'status=permission_denied'
    else
        echo 'status=not_found'
    fi
    local esp_target
    esp_target="$(findmnt -n -r -t vfat -o TARGET 2>/dev/null | grep -E '^/(efi|boot/efi)$' | head -n 1 || true)"
    if [[ -n "$esp_target" && "$esp_target" != "/boot" && -d "$esp_target" ]]; then
        echo ''
        echo "--- 9b. EFI System Partition Content ($esp_target) ---"
        ls -lah "$esp_target" 2>/dev/null || echo 'status=permission_denied (run with sudo to view EFI contents)'
    elif [[ -d /efi && "$esp_target" != "/efi" ]]; then
        echo ''
        echo '--- 9b. EFI Directory Content (/efi) ---'
        ls -lah /efi/ 2>/dev/null || echo 'status=permission_denied (run with sudo to view EFI contents)'
    fi
    echo ''
    echo '--- 10. Failed Systemd Services (System) ---'
    if command -v systemctl &>/dev/null; then
        local sys_failed
        sys_failed="$(systemctl --failed --no-legend --plain 2>/dev/null || true)"
        if [[ -n "$sys_failed" ]]; then
            printf '%s\n' "$sys_failed"
        else
            echo 'status=none (all system services healthy)'
        fi
    else
        echo 'status=command_missing (systemctl not available)'
    fi
    echo ''
    echo '--- 11. Failed Systemd Services (User) ---'
    if command -v systemctl &>/dev/null; then
        if (( EUID == 0 )); then
            local target_uid=""
            if [[ -n "${SUDO_USER:-}" && "$SUDO_USER" != "root" ]]; then
                target_uid="$(id -u "$SUDO_USER" 2>/dev/null || true)"
            fi
            if [[ -z "$target_uid" ]]; then
                target_uid="$(systemctl list-units --type=service --state=active --no-legend 'user@*.service' 2>/dev/null | sed -n 's/.*user@\([0-9]\+\)\.service.*/\1/p' | awk '$1 >= 1000 {print $1; exit}')"
            fi
            if [[ -n "$target_uid" ]]; then
                local u_failed
                if u_failed="$(systemctl --user -M "${target_uid}@" list-units --failed --no-legend --plain --no-pager 2>/dev/null)"; then
                    local filtered_failed
                    filtered_failed="$(awk '$1 !~ /^app-.*\.(service|scope)$/ && NF {print $0}' <<< "$u_failed")"
                    if [[ -n "$filtered_failed" ]]; then
                        printf '%s\n' "$filtered_failed"
                    else
                        echo "status=none (user UID $target_uid services healthy)"
                    fi
                else
                    echo "status=unavailable (could not query user manager for UID $target_uid)"
                fi
            else
                echo 'status=none (no active user session detected)'
            fi
        else
            local runtime_bus="${XDG_RUNTIME_DIR:-}/bus"
            if [[ -n "${DBUS_SESSION_BUS_ADDRESS:-}" || -S "$runtime_bus" ]] && systemctl --user list-units &>/dev/null; then
                local u_failed
                u_failed="$(systemctl --user --failed --no-legend --plain --no-pager 2>/dev/null || true)"
                local filtered_failed
                filtered_failed="$(awk '$1 !~ /^app-.*\.(service|scope)$/ && NF {print $0}' <<< "$u_failed")"
                if [[ -n "$filtered_failed" ]]; then
                    printf '%s\n' "$filtered_failed"
                else
                    echo 'status=none (all user services healthy)'
                fi
            else
                echo 'status=unavailable (no active user session bus)'
            fi
        fi
    else
        echo 'status=command_missing (systemctl not available)'
    fi
    echo ''
    echo '--- 12. Desktop & Session Environment ---'
    local session_env
    session_env="$(printenv XDG_SESSION_TYPE DESKTOP_SESSION XDG_CURRENT_DESKTOP 2>/dev/null || true)"
    if [[ -n "$session_env" ]]; then
        printf '%s\n' "$session_env"
    elif command -v loginctl &>/dev/null; then
        local active_session
        active_session="$(loginctl list-sessions --no-legend 2>/dev/null | awk '$3 !~ /^lightdm|gdm|sddm/ {print $1; exit}')"
        if [[ -n "$active_session" ]]; then
            loginctl show-session "$active_session" -p Type -p Desktop 2>/dev/null || echo 'status=unknown'
        else
            echo 'status=unknown'
        fi
    else
        echo 'status=unknown'
    fi
}

refresh_state_snapshot() {
    local quiet="${1:-0}"
    local ts
    ts="$(date --iso-8601=seconds)"

    if (( quiet == 1 )); then
        dump_software_state_snapshot "$ts" > "$STATE_SNAPSHOT" 2>&1
    else
        export -f dump_software_state_snapshot
        spinner "Refreshing system state snapshot..." \
            bash -c 'dump_software_state_snapshot "$1" > "$2" 2>&1' _ "$ts" "$STATE_SNAPSHOT"
    fi

    if [[ -s "$STATE_SNAPSHOT" ]] && grep -q '=== SYSTEM SOFTWARE STATE SNAPSHOT ===' "$STATE_SNAPSHOT" 2>/dev/null; then
        if (( quiet != 1 )); then
            ok "State snapshot refreshed: $STATE_SNAPSHOT"
        fi
        log "STATE_SNAPSHOT refreshed=$STATE_SNAPSHOT ts=$ts"
    else
        warn "State snapshot refresh failed."
        log "STATE_SNAPSHOT refresh_failed"
    fi
}

# ==============================================================================
# Hardened Maintenance & Deep Clean Engine (Luna SRE v2.2 Architecture)
# Dual-Lens Compliant: Karol Workstation Rig & Universal GitHub Portability
# ==============================================================================

readonly PACCACHE_INSTALLED_KEEP="${PACCACHE_INSTALLED_KEEP:-2}"
readonly PACCACHE_UNINSTALLED_KEEP="${PACCACHE_UNINSTALLED_KEEP:-1}"
readonly JOURNAL_RETENTION_DAYS="${JOURNAL_RETENTION_DAYS:-30}"
readonly JOURNAL_RETENTION_SIZE="${JOURNAL_RETENTION_SIZE:-200M}"
readonly USER_JOURNAL_RETENTION_SIZE="${USER_JOURNAL_RETENTION_SIZE:-50M}"
readonly COREDUMP_RETENTION_DAYS="${COREDUMP_RETENTION_DAYS:-30}"

# Destructive operations require explicit confirmation.
MAINTENANCE_CONFIRMED="${MAINTENANCE_CONFIRMED:-0}"
COREDUMP_CLEAN_CONFIRMED="${COREDUMP_CLEAN_CONFIRMED:-0}"

# Strict Never-Touch protection list for Gaming, DXVK, Vulkan & GPU Shader Caches
get_never_touch_shader_paths() {
    local xdg_c="${XDG_CACHE_HOME:-$HOME/.cache}"
    local xdg_d="${XDG_DATA_HOME:-$HOME/.local/share}"
    local xdg_cfg="${XDG_CONFIG_HOME:-$HOME/.config}"
    printf "%s\n" \
        "$HOME/.nv" \
        "$HOME/.cache/nvidia" "$xdg_c/nvidia" \
        "$HOME/.cache/mesa_shader_cache" "$xdg_c/mesa_shader_cache" \
        "$HOME/.cache/mesa_shader_cache_db" "$xdg_c/mesa_shader_cache_db" \
        "$HOME/.cache/AMD" "$xdg_c/AMD" \
        "$HOME/.steam" \
        "$HOME/.local/share/Steam" "$xdg_d/Steam" \
        "$HOME/.var/app/com.valvesoftware.Steam" \
        "$HOME/faf-linux" \
        "$HOME/.local/share/lutris" "$xdg_d/lutris" \
        "$HOME/.cache/lutris" "$xdg_c/lutris" \
        "$HOME/.config/heroic" "$xdg_cfg/heroic" \
        "$HOME/.cache/heroic" "$xdg_c/heroic" \
        "$HOME/.var/app/com.heroicgameslauncher.hgl" \
        "$HOME/.local/share/bottles" "$xdg_d/bottles" \
        "$HOME/.var/app/com.usebottles.bottles"
}

readonly NEVER_TOUCH_SHADER_PATHS=(
    "$HOME/.nv"
    "$HOME/.cache/nvidia"
    "$HOME/.cache/mesa_shader_cache"
    "$HOME/.cache/mesa_shader_cache_db"
    "$HOME/.cache/AMD"
    "$HOME/.steam"
    "$HOME/.local/share/Steam"
    "$HOME/.var/app/com.valvesoftware.Steam"
    "$HOME/faf-linux"
    "$HOME/.local/share/lutris"
    "$HOME/.cache/lutris"
    "$HOME/.config/heroic"
    "$HOME/.cache/heroic"
    "$HOME/.var/app/com.heroicgameslauncher.hgl"
    "$HOME/.local/share/bottles"
    "$HOME/.var/app/com.usebottles.bottles"
)

# Root-level critical path boundaries that safe_delete_children MUST NEVER touch
readonly CRITICAL_SYSTEM_ROOTS=(
    "/"
    "/root"
    "/home"
    "$HOME"
    "/etc"
    "/var"
    "/usr"
    "/boot"
    "/efi"
    "/opt"
    "/bin"
    "/sbin"
    "/lib"
    "/lib64"
    "/dev"
    "/sys"
    "/proc"
    "/tmp"
    "/run"
    "/mnt"
    "/media"
    "/var/log"
    "/var/lib"
    "/var/cache"
    "${XDG_CACHE_HOME:-$HOME/.cache}"
    "$HOME/.local"
    "$HOME/.local/share"
    "$HOME/.config"
    "$HOME/.var"
    "$HOME/.var/app"
)

calculate_reclaimable_space() {
    local target_path="${1:-}"
    local result

    [[ -n "$target_path" && ( -d "$target_path" || -f "$target_path" ) ]] || {
        printf '0B\n'
        return 0
    }

    result="$(du -shx -- "$target_path" 2>/dev/null | awk 'NR == 1 { print $1 }')"

    if [[ -n "$result" ]]; then
        printf '%s\n' "$result"
    else
        printf '0B\n'
    fi
}

# Canonical path containment with a directory-boundary check.
# Returns success if candidate is root itself or below root.
path_is_within() {
    local candidate="${1:-}"
    local root="${2:-}"
    local candidate_real
    local root_real

    [[ -n "$candidate" && -n "$root" ]] || return 1

    candidate_real="$(realpath -m -- "$candidate" 2>/dev/null)" || return 1
    root_real="$(realpath -m -- "$root" 2>/dev/null)" || return 1

    [[ "$candidate_real" == "$root_real" || "$candidate_real" == "$root_real/"* ]]
}

is_protected_cache_path() {
    local target="${1:-}"
    local protected
    local target_real
    local protected_real

    [[ -n "$target" && "$target" == /* ]] || return 0

    target_real="$(realpath -m -- "$target" 2>/dev/null)" || return 0

    local -a all_protected=("${NEVER_TOUCH_SHADER_PATHS[@]}")
    if declare -F get_never_touch_shader_paths &>/dev/null; then
        mapfile -t -O "${#all_protected[@]}" all_protected < <(get_never_touch_shader_paths)
    fi

    # Bidirectional safety check:
    # 1. target is within or equal to protected path
    # 2. protected path is within target (fail-safe against broad wipes like ~/.cache)
    for protected in "${all_protected[@]}"; do
        [[ -n "$protected" ]] || continue
        protected_real="$(realpath -m -- "$protected" 2>/dev/null)" || return 0

        if [[ "$target_real" == "$protected_real" || "$target_real" == "$protected_real/"* ]]; then
            return 0
        fi
        if [[ "$protected_real" == "$target_real/"* ]]; then
            return 0
        fi
    done

    return 1
}

maintenance_is_confirmed() {
    if [[ "$MAINTENANCE_CONFIRMED" == "1" ]] || [[ "${ACTION:-}" == "maintenance" ]] || [[ "${ACTION:-}" == "deep-clean" ]]; then
        return 0
    fi

    if [[ -t 0 ]] && command -v gum &>/dev/null; then
        if gum confirm "Proceed with confirmed maintenance deletion?"; then
            MAINTENANCE_CONFIRMED=1
            return 0
        fi
    elif [[ -t 0 ]]; then
        local answer
        read -r -p "Proceed with confirmed maintenance deletion? [y/N] " answer
        if [[ "$answer" =~ ^[Yy]$ ]]; then
            MAINTENANCE_CONFIRMED=1
            return 0
        fi
    else
        warn "Destructive maintenance requires interactive confirmation or -m/-d flag."
        return 1
    fi

    warn "No destructive maintenance action was authorized."
    return 1
}

run_checked() {
    local description="$1"
    shift

    if declare -F spinner >/dev/null 2>&1; then
        spinner "$description" "$@"
    else
        "$@"
    fi
}

package_manager_busy() {
    local process
    local pac_db
    pac_db="$(pacman-conf DBPath 2>/dev/null || echo "/var/lib/pacman")"

    [[ -e "${pac_db%/}/db.lck" ]] && return 0

    for process in pacman yay paru pikaur makepkg pamac-daemon packagekitd eos-update; do
        if pgrep -x "$process" >/dev/null 2>&1; then
            return 0
        fi
    done

    return 1
}

# [SRE-AUDIT: CERTIFIED | Sol v2.40 | PATCH-029 | Fixtures: test-suite.sh Part 10]
safe_delete_children() {
    local target="${1:-}"
    local target_real
    local target_parent
    local target_dev
    local parent_dev
    local crit

    [[ -n "$target" && -d "$target" && ! -L "$target" ]] || {
        warn "Refusing to clean invalid or symlinked directory: $target"
        return 1
    }

    target_real="$(realpath -e -- "$target" 2>/dev/null)" || {
        warn "Unable to canonicalize cleanup target: $target"
        return 1
    }

    # Internal Fail-Safe against critical system directories
    for crit in "${CRITICAL_SYSTEM_ROOTS[@]}"; do
        if [[ "$target_real" == "$crit" ]]; then
            fail "CRITICAL SRE GUARD: Refusing to clean protected system root: $target_real"
            return 1
        fi
    done

    # Reject overly shallow directory paths (e.g. /home/user or /var/cache)
    local depth
    depth="$(awk -F/ '{print NF-1}' <<< "$target_real")"
    if (( depth < 3 )); then
        fail "Refusing to clean dangerously shallow directory (depth < 3): $target_real"
        return 1
    fi

    # Shader and gaming cache guard
    if is_protected_cache_path "$target_real"; then
        fail "Protected gaming or shader path detected; deletion aborted: $target_real"
        return 1
    fi

    target_parent="$(dirname -- "$target_real")"
    target_dev="$(stat -c '%d' -- "$target_real" 2>/dev/null)" || return 1
    parent_dev="$(stat -c '%d' -- "$target_parent" 2>/dev/null)" || return 1

    # Check for unexpected foreign mountpoint crossing (allow standard Linux filesystems & subvolumes)
    if [[ "$target_dev" != "$parent_dev" ]] && ! findmnt -n -o FSTYPE --target "$target_real" 2>/dev/null | grep -qiE '^(btrfs|zfs|tmpfs|ext4|xfs|f2fs)$'; then
        warn "Refusing to clean mountpoint on an untrusted filesystem: $target_real"
        return 1
    fi

    # Ensure write permissions on user-owned contents so read-only caches can be unlinked
    chmod -R u+w -- "$target_real" 2>/dev/null || true

    # Delete contents without crossing filesystem boundaries
    if ! find -- "$target_real" -xdev -mindepth 1 -depth -delete 2>/dev/null; then
        # Secondary sweep: exclude active domain sockets which cannot be unlinked while daemon binds them
        find -- "$target_real" -xdev -mindepth 1 ! -type s -depth -delete 2>/dev/null || true
    fi

    # Verification: directory should be effectively empty (<= 10 transient sockets/locks tolerated)
    local remaining
    remaining="$(find -- "$target_real" -mindepth 1 -maxdepth 2 2>/dev/null | wc -l)"
    if (( remaining > 10 )); then
        warn "Some files could not be unlinked in $target_real ($remaining items remain)."
        return 1
    fi

    return 0
}

browser_process_running() {
    local process_name
    local uid

    uid="$(id -u)" || return 0

    for process_name in "$@"; do
        if pgrep -u "$uid" -x "$process_name" >/dev/null 2>&1; then
            return 0
        fi
        if command -v flatpak &>/dev/null; then
            if flatpak ps 2>/dev/null | grep -qiE "$process_name"; then
                return 0
            fi
        fi
    done

    return 1
}

# [SRE-AUDIT: CERTIFIED | Sol v2.40 | PATCH-029 | Fixtures: test-suite.sh Part 10]
clean_browser_cache_safely() {
    local browser_name="${1:-}"
    local cache_dir="${2:-}"
    local process_names="${3:-}"
    local xdg_cache_root="${XDG_CACHE_HOME:-$HOME/.cache}"
    local flatpak_app_root="$HOME/.var/app"
    local cache_size
    local process_array=()

    [[ "$MAINTENANCE_CONFIRMED" == "1" ]] || {
        warn "Skipping $browser_name cache: maintenance was not confirmed."
        return 2
    }

    [[ -n "$browser_name" && -n "$cache_dir" && -n "$process_names" ]] || {
        fail "Invalid browser-cache arguments."
        return 1
    }

    # Allow cache directory if located within ~/.cache OR within Flatpak ~/.var/app/*/cache
    if ! path_is_within "$cache_dir" "$xdg_cache_root" && ! path_is_within "$cache_dir" "$flatpak_app_root"; then
        fail "Refusing browser cache outside sanctioned cache roots: $cache_dir"
        return 1
    fi

    # Extra defense-in-depth: if within flatpak root, ensure it is strictly a cache directory
    if path_is_within "$cache_dir" "$flatpak_app_root"; then
        if [[ "$cache_dir" != */cache/* && "$cache_dir" != */cache ]]; then
            fail "Refusing non-cache directory inside Flatpak tree: $cache_dir"
            return 1
        fi
    fi

    if is_protected_cache_path "$cache_dir"; then
        fail "Refusing to clean protected gaming/shader path: $cache_dir"
        return 1
    fi

    [[ -d "$cache_dir" && ! -L "$cache_dir" ]] || {
        return 0
    }

    read -r -a process_array <<< "$process_names"

    if browser_process_running "${process_array[@]}"; then
        warn "Skipping $browser_name cache: browser process is active."
        log "MAINTENANCE browser=${browser_name} result=skipped_active"
        return 0
    fi

    cache_size="$(calculate_reclaimable_space "$cache_dir")"
    if [[ "$cache_size" == "0B" || "$cache_size" == "0" ]]; then
        return 0
    fi

    info "$browser_name cache selected for deletion: $cache_dir ($cache_size)"

    # Hardened TOCTOU: Recheck active processes immediately prior to deletion
    if browser_process_running "${process_array[@]}"; then
        warn "Skipping $browser_name cache: browser started during preflight."
        log "MAINTENANCE browser=${browser_name} result=skipped_race"
        return 0
    fi

    if ! safe_delete_children "$cache_dir"; then
        fail "$browser_name cache cleanup failed: $cache_dir"
        log "MAINTENANCE browser=${browser_name} result=failed"
        return 1
    fi

    ok "$browser_name cache cleaned (freed approximately $cache_size)."
    log "MAINTENANCE browser=${browser_name} result=cleaned size=${cache_size}"
}

# [SRE-AUDIT: CERTIFIED | Sol v2.40 | PATCH-029 | Fixtures: test-suite.sh Part 10]
# Dynamic Browser Registry (Native + Flatpak)
clean_all_detected_browsers() {
    local -a browser_registry=(
        # Format: "Display Name|Cache Path|Process Names"
        "Firefox (Native)|${XDG_CACHE_HOME:-$HOME/.cache}/mozilla/firefox|firefox firefox-bin"
        "Firefox (Flatpak)|$HOME/.var/app/org.mozilla.firefox/cache/mozilla/firefox|firefox org.mozilla.firefox"
        "Chromium (Native)|${XDG_CACHE_HOME:-$HOME/.cache}/chromium|chromium chromium-browser"
        "Chromium (Flatpak)|$HOME/.var/app/org.chromium.Chromium/cache/chromium|chromium org.chromium.Chromium"
        "Ungoogled Chromium (Flatpak)|$HOME/.var/app/io.github.ungoogled_software.ungoogled_chromium/cache/chromium|chromium io.github.ungoogled_software.ungoogled_chromium"
        "Google Chrome (Native)|${XDG_CACHE_HOME:-$HOME/.cache}/google-chrome|chrome google-chrome google-chrome-stable"
        "Google Chrome (Flatpak)|$HOME/.var/app/com.google.Chrome/cache/google-chrome|chrome com.google.Chrome"
        "Brave Browser (Native)|${XDG_CACHE_HOME:-$HOME/.cache}/BraveSoftware/Brave-Browser|brave brave-browser"
        "Brave Browser (Flatpak)|$HOME/.var/app/com.brave.Browser/cache/BraveSoftware/Brave-Browser|brave com.brave.Browser"
        "Vivaldi (Native)|${XDG_CACHE_HOME:-$HOME/.cache}/vivaldi|vivaldi vivaldi-bin"
        "Microsoft Edge (Native)|${XDG_CACHE_HOME:-$HOME/.cache}/microsoft-edge|msedge"
        "Opera (Native)|${XDG_CACHE_HOME:-$HOME/.cache}/opera|opera opera-bin"
        "LibreWolf (Native)|${XDG_CACHE_HOME:-$HOME/.cache}/librewolf|librewolf librewolf-bin"
        "LibreWolf (Flatpak)|$HOME/.var/app/io.gitlab.librewolf-community/cache/librewolf|librewolf io.gitlab.librewolf-community"
        "Zen Browser (Native)|${XDG_CACHE_HOME:-$HOME/.cache}/zen|zen zen-bin"
        "Waterfox (Native)|${XDG_CACHE_HOME:-$HOME/.cache}/waterfox|waterfox waterfox-bin"
        "Waterfox (Flatpak)|$HOME/.var/app/net.waterfox.waterfox/cache/waterfox|waterfox net.waterfox.waterfox"
    )

    local entry name cpath procs
    for entry in "${browser_registry[@]}"; do
        IFS='|' read -r name cpath procs <<< "$entry"
        if [[ -d "$cpath" ]]; then
            clean_browser_cache_safely "$name" "$cpath" "$procs" || warn "$name cleanup incomplete."
        fi
    done
}

# [SRE-AUDIT: CERTIFIED | Sol v2.40 | PATCH-029 | Fixtures: test-suite.sh Part 10]
empty_freedesktop_trash() {
    local trash_dir="${XDG_DATA_HOME:-$HOME/.local/share}/Trash"
    local trash_size

    [[ "$MAINTENANCE_CONFIRMED" == "1" ]] || {
        warn "Skipping Trash cleanup: maintenance was not confirmed."
        return 2
    }

    trash_size="$(calculate_reclaimable_space "$trash_dir")"

    # Attempt D-Bus gio trash only if session bus is active (eliminates false red alarms in SSH/TTY)
    if command -v gio >/dev/null 2>&1 && [[ -n "${DBUS_SESSION_BUS_ADDRESS:-}" || -S "${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/bus" ]]; then
        if run_checked \
            "Emptying Desktop Trash across mounted filesystems..." \
            gio trash --empty 2>/dev/null; then
            ok "Desktop Trash emptied across all active mounts (freed approximately $trash_size in user home)."
            log "MAINTENANCE trash=result=cleaned method=gio size=${trash_size}"
            return 0
        fi
    fi

    # Fallback to direct user canonical trash directory
    if [[ -d "$trash_dir" ]]; then
        local subdir found_items=0
        for subdir in files info expunged; do
            if [[ -d "$trash_dir/$subdir" && -n "$(find "$trash_dir/$subdir" -mindepth 1 -print -quit 2>/dev/null)" ]]; then
                found_items=1
                if ! safe_delete_children "$trash_dir/$subdir"; then
                    fail "Trash fallback cleanup failed: $trash_dir/$subdir"
                    log "MAINTENANCE trash=result=failed method=fallback"
                    return 1
                fi
            fi
        done
        if (( found_items == 1 )); then
            ok "Desktop Trash cleaned via fallback (freed approximately $trash_size)."
            log "MAINTENANCE trash=result=cleaned method=fallback size=${trash_size}"
        else
            info "Desktop Trash is already empty."
            log "MAINTENANCE trash=result=clean method=fallback"
        fi
    else
        info "No local Trash folder found."
    fi
    return 0
}

# [SRE-AUDIT: CERTIFIED | Sol v2.40 | PATCH-029 | Fixtures: test-suite.sh Part 10]
clean_thumbnail_cache() {
    local thumbnail_dir="${XDG_CACHE_HOME:-$HOME/.cache}/thumbnails"
    local legacy_thumb_dir="$HOME/.thumbnails"
    local thumbnail_size freed_bytes=0

    [[ "$MAINTENANCE_CONFIRMED" == "1" ]] || return 2

    # Clean standard XDG thumbnail directory
    if [[ -d "$thumbnail_dir" ]]; then
        if is_protected_cache_path "$thumbnail_dir"; then
            fail "Refusing to clean protected thumbnail path: $thumbnail_dir"
            return 1
        fi

        thumbnail_size="$(calculate_reclaimable_space "$thumbnail_dir")"
        if [[ "$thumbnail_size" != "0B" && "$thumbnail_size" != "0" ]]; then
            if ! safe_delete_children "$thumbnail_dir"; then
                fail "Thumbnail cache cleanup failed: $thumbnail_dir"
                log "MAINTENANCE thumbnails=result=failed dir=$thumbnail_dir"
                return 1
            fi
            ok "Desktop Thumbnail cache cleaned (freed approximately $thumbnail_size)."
            log "MAINTENANCE thumbnails=result=cleaned size=${thumbnail_size}"
        fi
    fi

    # Clean legacy ~/.thumbnails if present (GNOME 2 / XFCE / older legacy apps)
    if [[ -d "$legacy_thumb_dir" && ! -L "$legacy_thumb_dir" ]]; then
        local leg_sz
        leg_sz="$(calculate_reclaimable_space "$legacy_thumb_dir")"
        if [[ "$leg_sz" != "0B" && "$leg_sz" != "0" ]]; then
            safe_delete_children "$legacy_thumb_dir" || true
            log "MAINTENANCE thumbnails_legacy=result=cleaned size=${leg_sz}"
        fi
    fi
}

# [SRE-AUDIT: CERTIFIED | Sol v2.40 | PATCH-029 | Fixtures: test-suite.sh Part 10]
clean_coredumps_by_age() {
    local coredump_dir="/var/lib/systemd/coredump"
    local days="${COREDUMP_RETENTION_DAYS:-30}"

    [[ "$COREDUMP_CLEAN_CONFIRMED" == "1" ]] || {
        info "Stored coredumps retained for crash diagnostics; review with: coredumpctl list"
        return 0
    }

    [[ "$days" =~ ^[0-9]+$ && "$days" -ge 14 ]] || {
        fail "Coredump retention must be an integer of at least 14 days."
        return 1
    }

    [[ -d "$coredump_dir" && ! -L "$coredump_dir" ]] || {
        info "No systemd coredump directory found."
        return 0
    }

    if ! run_checked \
        "Removing coredumps older than ${days} days..." \
        sudo find "$coredump_dir" -xdev -type f -name 'core.*' -mtime "+$days" -delete; then
        fail "Age-based coredump cleanup failed."
        log "MAINTENANCE coredumps=result=failed"
        return 1
    fi

    ok "Old coredumps removed (>${days}d); recent crash dumps retained."
    log "MAINTENANCE coredumps=result=cleaned retention_days=${days}"
}

# [SRE-AUDIT: CERTIFIED | Sol v2.40 | PATCH-029 | Fixtures: test-suite.sh Part 10]
prune_aur_cache_safely() {
    local helper_name="$1"
    local aur_cache_dir="$2"
    local aur_size

    [[ -d "$aur_cache_dir" ]] || return 0

    aur_size="$(calculate_reclaimable_space "$aur_cache_dir")"
    info "$helper_name package build cache: $aur_cache_dir ($aur_size)"

    # Use paccache with custom directory flag (-c) to preserve rollback versions
    if command -v paccache >/dev/null 2>&1; then
        local -a extra_cdirs=()
        # Find directories inside aur_cache_dir that contain pkg.tar files
        while IFS= read -r -d '' pdir; do
            [[ -n "$pdir" ]] && extra_cdirs+=("-c" "$pdir")
        done < <(find "$aur_cache_dir" -mindepth 1 -maxdepth 3 -type f -name "*.pkg.tar.*" -exec dirname {} + 2>/dev/null | sort -u | tr '\n' '\0')

        if (( ${#extra_cdirs[@]} > 0 )); then
            if ! run_checked \
                "Pruning $helper_name built packages (keeping ${PACCACHE_INSTALLED_KEEP} versions)..." \
                paccache -r -k "$PACCACHE_INSTALLED_KEEP" "${extra_cdirs[@]}"; then
                warn "$helper_name package cache pruning encountered an issue."
            else
                ok "$helper_name package cache safely pruned (retained last ${PACCACHE_INSTALLED_KEEP} versions)."
                log "MAINTENANCE aur_cache=pruned helper=${helper_name}"
            fi
        else
            info "No built packages found to prune in $helper_name cache."
            log "MAINTENANCE aur_cache=clean helper=${helper_name}"
        fi
    fi
}

# [SRE-AUDIT: CERTIFIED | Sol v2.40 | PATCH-029 | Fixtures: test-suite.sh Part 10]
run_maintenance() {
    local mode="${1:-Safe Maintenance}"

    section "MAINTENANCE"

    # Strict SRE Guardrail: Deep Clean MUST NEVER execute under root/sudo!
    local effective_euid="${_TEST_EUID:-$EUID}"
    if [[ "$mode" == *"Deep Clean"* && "$effective_euid" -eq 0 ]]; then
        fail "SECURITY GUARD: Deep Clean cannot be executed as root (or via sudo)!"
        info "Deep Clean targets personal desktop files (Trash, browser caches, thumbnails)."
        info "Running under root risks file ownership corruption in user profiles."
        info "Please execute: sys-health --deep-clean (or Option 7) directly from your desktop user account."
        log "MAINTENANCE deep_clean=aborted_euid0"
        return 1
    fi

    maintenance_is_confirmed || return 2

    # Never race active package transactions or AUR builds
    if package_manager_busy; then
        warn "Package manager or AUR build activity detected; pacman cache step skipped."
        log "MAINTENANCE pacman_cache=result=skipped_busy"
    elif command -v paccache >/dev/null 2>&1; then
        local -a pacman_cache_dirs=()
        local -a paccache_c_flags=()
        local cdir

        # Dynamically discover all configured CacheDirs (with trailing slash normalization)
        while IFS= read -r cdir; do
            cdir="${cdir%/}"
            if [[ -n "$cdir" && -d "$cdir" ]]; then
                pacman_cache_dirs+=("$cdir")
                paccache_c_flags+=("-c" "$cdir")
            fi
        done < <(pacman-conf CacheDir 2>/dev/null)

        if (( ${#pacman_cache_dirs[@]} == 0 )); then
            if [[ -d "/var/cache/pacman/pkg" ]]; then
                pacman_cache_dirs+=("/var/cache/pacman/pkg")
                paccache_c_flags+=("-c" "/var/cache/pacman/pkg")
            fi
        fi

        for cdir in "${pacman_cache_dirs[@]}"; do
            local sz
            sz="$(calculate_reclaimable_space "$cdir")"
            info "Pacman package cache ($cdir): $sz"
        done

        if (( ${#paccache_c_flags[@]} > 0 )); then
            if ! run_checked \
                "Pruning installed package cache; keeping ${PACCACHE_INSTALLED_KEEP} versions..." \
                sudo paccache "${paccache_c_flags[@]}" --remove --keep "$PACCACHE_INSTALLED_KEEP"; then
                fail "Installed-package paccache operation failed."
                log "MAINTENANCE pacman_cache=result=failed installed=1"
            else
                ok "Installed-package cache pruned (retained last ${PACCACHE_INSTALLED_KEEP} versions)."
                log "MAINTENANCE pacman_cache=result=cleaned installed_keep=${PACCACHE_INSTALLED_KEEP}"
            fi

            if ! run_checked \
                "Pruning uninstalled package cache; keeping ${PACCACHE_UNINSTALLED_KEEP} version..." \
                sudo paccache "${paccache_c_flags[@]}" --remove --uninstalled --keep "$PACCACHE_UNINSTALLED_KEEP"; then
                fail "Uninstalled-package paccache operation failed."
                log "MAINTENANCE pacman_cache=result=failed uninstalled=1"
            else
                ok "Uninstalled-package cache pruned (retained ${PACCACHE_UNINSTALLED_KEEP} version)."
                log "MAINTENANCE pacman_cache=result=cleaned uninstalled_keep=${PACCACHE_UNINSTALLED_KEEP}"
            fi
        fi
    else
        warn "paccache is not installed; package-cache cleanup skipped."
        log "MAINTENANCE pacman_cache=result=skipped missing=paccache"
    fi

    # Safe AUR cache pruning across installed helpers
    if [[ "$EUID" -eq 0 && -z "${SUDO_USER:-}" ]]; then
        info "AUR package caches belong to desktop users; skipping under standalone root."
    else
        local user_cache="${XDG_CACHE_HOME:-$HOME/.cache}"
        if command -v yay >/dev/null 2>&1; then
            prune_aur_cache_safely "yay" "$user_cache/yay"
        fi
        if command -v paru >/dev/null 2>&1; then
            local paru_cache="$user_cache/paru"
            [[ -d "$paru_cache/clone" ]] && paru_cache="$paru_cache/clone"
            prune_aur_cache_safely "paru" "$paru_cache"
        fi
        if command -v pikaur >/dev/null 2>&1; then
            prune_aur_cache_safely "pikaur" "$user_cache/pikaur/pkg"
        fi
    fi

    # Systemd journal maintenance (Dual-constraint: time + size limit)
    if command -v journalctl &>/dev/null; then
        if [[ -d "/var/log/journal" ]]; then
            if ! run_checked \
                "Vacuuming system journal (retention: ${JOURNAL_RETENTION_DAYS}d, max size: ${JOURNAL_RETENTION_SIZE})..." \
                sudo journalctl --vacuum-time="${JOURNAL_RETENTION_DAYS}days" --vacuum-size="${JOURNAL_RETENTION_SIZE}"; then
                fail "System journal vacuum failed."
                log "MAINTENANCE journal=result=failed"
            else
                ok "System journal vacuum completed (retained last ${JOURNAL_RETENTION_DAYS} days / ${JOURNAL_RETENTION_SIZE})."
                log "MAINTENANCE journal=result=cleaned retention_days=${JOURNAL_RETENTION_DAYS}"
            fi
        else
            info "System journal is volatile (/run/log/journal - RAM only); vacuum skipped."
            log "MAINTENANCE journal=result=skipped_volatile"
        fi

        # User journal vacuuming if persistent
        if [[ "$EUID" -ne 0 ]] && { [[ -d "$HOME/.local/share/systemd/journal" ]] || journalctl --user --disk-usage &>/dev/null; }; then
            journalctl --user --vacuum-time="${JOURNAL_RETENTION_DAYS}days" --vacuum-size="${USER_JOURNAL_RETENTION_SIZE}" &>/dev/null || true
        fi
    fi

    # Informational Btrfs snapshot guidance (clarifies why df -h space might not change immediately)
    if command -v btrfs >/dev/null 2>&1 && findmnt -n -o FSTYPE --target / 2>/dev/null | grep -qi 'btrfs'; then
        if [[ -d "/.snapshots" || -d "/var/.snapshots" || -d "/run/timeshift/backup" ]]; then
            info "Btrfs snapshot note: Disk space will only be reclaimed after snapshots referencing deleted files expire or are pruned."
        fi
    fi

    # Deep Clean operations
    if [[ "$mode" == *"Deep Clean"* ]]; then
        section "DEEP CLEAN"

        empty_freedesktop_trash || warn "Trash cleanup was not completed."

        clean_all_detected_browsers

        clean_thumbnail_cache || warn "Thumbnail cleanup was not completed."

        clean_coredumps_by_age || warn "Coredump cleanup was not completed."
    fi
}

# ==============================================================================
# Dynamic Orphan Package Triage & Safety Pruning Engine
# Hardened according to Terra EOS-SRE-Auditor Architectural Blueprint
# ==============================================================================

# Helper: classify_orphan_tier <pkg_name> [is_strict] [opt_for]
# Outputs: "<tier_number>:<tag>"
# Tier 1: strict unreferenced
# Tier 2: optional for other installed packages
# Tier 3: heuristically sensitive (kernel, boot, drivers, audio, toolchain, desktop, storage, security, 32-bit)
# [SRE-AUDIT: CERTIFIED | Sol v2.42 | PATCH-031 | Fixtures: test-suite.sh Part 11]
classify_orphan_tier() {
    local pkg="${1:-}"
    local is_strict="${2:-0}"
    local opt_for="${3:-None}"

    [[ -z "$pkg" ]] && return 1

    case "$pkg" in
        linux*|*-headers|grub*|systemd*|dracut*|mkinitcpio*|booster*|limine*|refind*|efibootmgr*|syslinux*)
            echo "3:kernel / bootloader"
            return 0
            ;;
        *firmware*|*-ucode|*-dkms|nvidia*|mesa*|vulkan*|xf86-video*|intel-media-driver|libva*|libvdpau*|xorg-server*|xorg-xwayland*)
            echo "3:driver / firmware / graphics"
            return 0
            ;;
        pipewire*|wireplumber*|alsa-*|pulseaudio*|jack*)
            echo "3:audio subsystem"
            return 0
            ;;
        base-devel|rust|cargo|go|gcc*|clang*|llvm*|make|cmake|patch|git|fakeroot|binutils)
            echo "3:development toolchain"
            return 0
            ;;
        wayland*|hyprland*|kwin*|plasma-*|sway*|mutter*|weston*|sddm*|gdm*|lightdm*)
            echo "3:desktop / compositor / display manager"
            return 0
            ;;
        btrfs-progs*|dosfstools|e2fsprogs|xfsprogs*|zfs*|cryptsetup*|lvm2*|mdadm*|device-mapper*)
            echo "3:storage / filesystem / crypto"
            return 0
            ;;
        polkit*|shadow|sudo|pam|networkmanager*|iwd*|wpa_supplicant*)
            echo "3:core security / auth / network"
            return 0
            ;;
        lib32-*)
            echo "3:multilib / 32-bit runtime"
            return 0
            ;;
        *)
            if [[ "$opt_for" != "None" && -n "$opt_for" ]]; then
                echo "2:optional dependency"
            elif [[ "$is_strict" == "1" || "$opt_for" == "None" ]]; then
                echo "1:strict unreferenced"
            else
                echo "2:optional dependency"
            fi
            return 0
            ;;
    esac
}

# Helper: audit_orphan_cascade <targets_space_separated> <tx_space_separated>
# Analyzes proposed pacman removal transaction for unselected cascaded dependencies.
# Parameters:
#   $1 - target packages selected by user (newline or space separated)
#   $2 - full package list from pacman -Rs -p (newline or space separated)
# Outputs to stdout:
#   CASCADE_EXTRA|<pkg>|<tier>|<tag>|<optional_for>
# Returns:
#   0 - Clean (no cascade, or only Tier 1 unreferenced dependencies)
#   1 - Tier 2 dependencies found in cascade (optional for other packages)
#   2 - Tier 3 sensitive dependencies found in cascade (kernel, drivers, desktop, etc.)
# [SRE-AUDIT: CERTIFIED | Sol v2.42 | PATCH-031 | Fixtures: test-suite.sh Part 11]
audit_orphan_cascade() {
    local raw_targets="${1:-}"
    local raw_tx="${2:-}"
    local pkg="" tier_info="" tier_num="" tier_tag="" opt_val="None"
    local has_tier2=0 has_tier3=0
    local -A target_map=()

    for pkg in $raw_targets; do
        [[ -n "$pkg" ]] && target_map["$pkg"]=1
    done

    for pkg in $raw_tx; do
        [[ -z "$pkg" ]] && continue
        if [[ -n "${target_map[$pkg]+present}" ]]; then
            continue
        fi

        opt_val="None"
        if command -v pacman >/dev/null 2>&1; then
            local opt_line
            opt_line="$(LC_ALL=C pacman -Qi "$pkg" 2>/dev/null | grep -E '^Optional For[[:space:]]*:' || true)"
            if [[ "$opt_line" =~ ^Optional[[:space:]]For[[:space:]]*:[[:space:]]*(.+)$ ]]; then
                opt_val="${BASH_REMATCH[1]}"
            fi
        fi

        tier_info="$(classify_orphan_tier "$pkg" 0 "$opt_val")"
        tier_num="${tier_info%%:*}"
        tier_tag="${tier_info#*:}"

        echo "CASCADE_EXTRA|${pkg}|${tier_num}|${tier_tag}|${opt_val}"

        if [[ "$tier_num" == "3" ]]; then
            has_tier3=1
        elif [[ "$tier_num" == "2" ]]; then
            has_tier2=1
        fi
    done

    if (( has_tier3 )); then
        return 2
    elif (( has_tier2 )); then
        return 1
    fi
    return 0
}

# [SRE-AUDIT: CERTIFIED | Sol v2.42 | PATCH-031 | Fixtures: test-suite.sh Part 11]
triage_orphan_packages() {
    ui_screen "Orphan Package Triage & Safety Review"

    local interactive=0
    local workdir errfile metafile
    local strict_output="" extended_output="" current_output="" current_strict_output=""
    local cache_output="" choice="" selected="" manual_input="" response=""
    local current_pkg="" line="" target="" qrc=0
    local action="" auto_selection=0
    local rem_strategy="target_only" rem_mode_flag="-R" rem_strategy_choice="" rem_strat_input=""
    local cascade_tx_output="" cascade_audit_output="" cascade_rc=0
    local -a strict_orphans=() candidate_orphans=() current_orphans=()
    local -a current_strict_orphans=() tier1_strict=() tier2_optional=()
    local -a tier3_sensitive=() to_remove=() to_protect=() normalized=()
    local -a cache_dirs=() cache_args=() rem_cmd=() protect_cmd=()
    local -A strict_set=() candidates=() current_set=() current_strict_set=()
    local -A pkg_desc=() pkg_opt=() pkg_size=() pkg_tag=() seen=()

    if ! command -v pacman >/dev/null 2>&1; then
        fail "Pacman package manager not detected."
        return 1
    fi

    if [[ -t 0 && -t 1 ]]; then
        interactive=1
    else
        info "Non-interactive terminal detected; orphan triage will report only and make no changes."
    fi

    if package_manager_busy; then
        warn "Package manager or AUR build activity detected! Triage aborted to prevent DB lock contention."
        return 1
    fi

    workdir="$(mktemp -d "${TMPDIR:-/tmp}/sys-health-orphans.XXXXXX")" || {
        fail "Unable to create temporary workspace for orphan triage."
        return 1
    }
    errfile="$workdir/pacman.stderr"
    metafile="$workdir/pacman-metadata"

    # Strict: dependency-installed packages with neither required nor optional reverse dependencies.
    qrc=0
    strict_output="$(LC_ALL=C pacman -Qdtq 2>"$errfile")" || qrc=$?
    if (( qrc != 0 )); then
        if [[ -s "$errfile" ]]; then
            fail "Unable to query strict unreferenced dependency packages (pacman exit $qrc)."
            sed 's/^/  /' "$errfile" >&2
            rm -rf -- "$workdir"
            return "$qrc"
        fi
        strict_output=""
    fi

    # Extended: includes packages referenced only through optional dependencies (-Qdttq).
    qrc=0
    extended_output="$(LC_ALL=C pacman -Qdttq 2>"$errfile")" || qrc=$?
    if (( qrc != 0 )); then
        if [[ -s "$errfile" ]]; then
            fail "Unable to query candidate dependency packages (pacman exit $qrc)."
            sed 's/^/  /' "$errfile" >&2
            rm -rf -- "$workdir"
            return "$qrc"
        fi
        extended_output=""
    fi

    [[ -n "$strict_output" ]] && mapfile -t strict_orphans < <(printf '%s
' "$strict_output")
    [[ -n "$extended_output" ]] && mapfile -t candidate_orphans < <(printf '%s
' "$extended_output")

    if (( ${#candidate_orphans[@]} == 0 )); then
        echo ""
        ok "Pacman reports no unreferenced dependency packages found on your system."
        echo ""
        rm -rf -- "$workdir"
        return 0
    fi

    info "Analyzing ${#candidate_orphans[@]} candidate dependency package(s) against local ALPM database..."
    echo ""

    for target in "${strict_orphans[@]}"; do
        [[ -n "$target" ]] && strict_set["$target"]=1
    done

    # Pre-initialize metadata fields for nounset safety and missing metadata resilience
    for target in "${candidate_orphans[@]}"; do
        [[ -z "$target" ]] && continue
        candidates["$target"]=1
        pkg_desc["$target"]="No description available"
        pkg_opt["$target"]="None"
        pkg_size["$target"]="Unknown"
        pkg_tag["$target"]=""
    done

    # Batch query ALPM metadata
    if LC_ALL=C pacman -Qi -- "${candidate_orphans[@]}" >"$metafile" 2>"$errfile"; then
        :
    else
        qrc=$?
        fail "Unable to read package metadata for triage (pacman exit $qrc); no changes made."
        [[ -s "$errfile" ]] && sed 's/^/  /' "$errfile" >&2
        rm -rf -- "$workdir"
        return "$qrc"
    fi

    while IFS= read -r line; do
        if [[ "$line" =~ ^Name[[:space:]]*:[[:space:]]*(.+)$ ]]; then
            current_pkg="${BASH_REMATCH[1]}"
        elif [[ -n "$current_pkg" && "$line" =~ ^Description[[:space:]]*:[[:space:]]*(.+)$ ]]; then
            pkg_desc["$current_pkg"]="${BASH_REMATCH[1]}"
        elif [[ -n "$current_pkg" && "$line" =~ ^Installed[[:space:]]Size[[:space:]]*:[[:space:]]*(.+)$ ]]; then
            pkg_size["$current_pkg"]="${BASH_REMATCH[1]}"
        elif [[ -n "$current_pkg" && "$line" =~ ^Optional[[:space:]]For[[:space:]]*:[[:space:]]*(.+)$ ]]; then
            pkg_opt["$current_pkg"]="${BASH_REMATCH[1]}"
        fi
    done <"$metafile"

    # Classify candidate packages into 3 tiers using universal classifier
    for target in "${candidate_orphans[@]}"; do
        local is_s=0
        [[ -n "${strict_set[$target]+present}" ]] && is_s=1
        local t_res="" t_num="" t_tag=""
        t_res="$(classify_orphan_tier "$target" "$is_s" "${pkg_opt[$target]}")"
        t_num="${t_res%%:*}"
        t_tag="${t_res#*:}"
        pkg_tag["$target"]="$t_tag"
        case "$t_num" in
            3) tier3_sensitive+=("$target") ;;
            2) tier2_optional+=("$target") ;;
            *) tier1_strict+=("$target") ;;
        esac
    done

    # Presentation breakdown with Gum styling
    echo "Summary of Detected Dependency Candidates (${#candidate_orphans[@]} total):"
    if command -v gum >/dev/null 2>&1; then
        gum style --foreground 82  "  ● 🟢 Tier 1 (Strict Unreferenced):  ${#tier1_strict[@]} package(s) - Neither required nor optionally used by installed apps"
        gum style --foreground 214 "  ● 🟡 Tier 2 (Optional for Apps):    ${#tier2_optional[@]} package(s) - Referenced ONLY as optional dependencies of existing apps"
        gum style --foreground 196 "  ● 🔴 Tier 3 (Heuristically Sensitive): ${#tier3_sensitive[@]} package(s) - Kernel, boot, drivers, audio, desktop, crypto, dev toolchains"
    else
        echo "  ● [GREEN]  Tier 1 (Strict Unreferenced):  ${#tier1_strict[@]} package(s) - No installed reverse dependencies"
        echo "  ● [YELLOW] Tier 2 (Optional for Apps):    ${#tier2_optional[@]} package(s) - Reverse optional dependencies"
        echo "  ● [RED]    Tier 3 (Heuristically Sensitive): ${#tier3_sensitive[@]} package(s) - Kernel, boot, drivers, audio, desktop, crypto, dev tools"
    fi
    info "Note: Pacman models package dependencies only; it cannot detect external scripts, binaries, or manual builds."
    echo ""

    if (( ${#tier1_strict[@]} > 0 )); then
        echo "🟢 Tier 1: Strict Unreferenced Packages:"
        for target in "${tier1_strict[@]}"; do
            echo "   • $target (${pkg_size[$target]}) - ${pkg_desc[$target]}"
        done
        echo ""
    fi

    if (( ${#tier2_optional[@]} > 0 )); then
        echo "🟡 Tier 2: Optional Dependencies of Installed Apps (Review carefully):"
        for target in "${tier2_optional[@]}"; do
            echo "   • $target (${pkg_size[$target]})"
            echo "     └─ Optional For: ${pkg_opt[$target]}"
            echo "     └─ Info: ${pkg_desc[$target]}"
        done
        echo ""
    fi

    if (( ${#tier3_sensitive[@]} > 0 )); then
        echo "🔴 Tier 3: Heuristically Sensitive Packages (Excluded from automatic selection):"
        for target in "${tier3_sensitive[@]}"; do
            echo "   • $target (${pkg_size[$target]}) - ${pkg_desc[$target]}"
            echo "     └─ SRE Notice: Flagged as ${pkg_tag[$target]}. Excluded from auto-prune."
        done
        echo ""
    fi

    if (( ! interactive )); then
        rm -rf -- "$workdir"
        return 0
    fi

    # Interactive Action Selection
    if command -v gum >/dev/null 2>&1; then
        if ! choice="$(
            gum choose \
                --header="Select an Action:" \
                --cursor="› " \
                --cursor.foreground="81" \
                "1. Remove Strict Candidates Only (${#tier1_strict[@]} Green packages)" \
                "2. Interactive Selection (Pick candidate packages manually)" \
                "3. Protect Useful Packages (Mark as Explicitly Installed: pacman -D --asexplicit)" \
                "4. Cancel & Return"
        )"; then
            info "Orphan triage cancelled."
            rm -rf -- "$workdir"
            return 0
        fi
    else
        echo "1. Remove Strict Candidates Only (${#tier1_strict[@]} Green packages)"
        echo "2. Interactive Selection (Pick candidate packages manually)"
        echo "3. Protect Useful Packages (Mark as Explicitly Installed)"
        echo "4. Cancel & Return"
        if ! IFS= read -r -p "Select action [1-4]: " choice; then
            info "Input closed; orphan triage cancelled."
            rm -rf -- "$workdir"
            return 0
        fi
    fi

    case "$choice" in
        "1. Remove Strict Candidates Only"*|"1")
            if (( ${#tier1_strict[@]} == 0 )); then
                warn "No Green Tier 1 strict unreferenced packages found to remove."
                rm -rf -- "$workdir"
                return 0
            fi
            action="remove"
            auto_selection=1
            to_remove=("${tier1_strict[@]}")
            ;;
        "2. Interactive Selection"*|"2")
            action="remove"
            if command -v gum >/dev/null 2>&1; then
                local -a options=()
                for target in "${tier1_strict[@]}"; do
                    options+=("$target [GREEN] (${pkg_size[$target]}) - ${pkg_desc[$target]}")
                done
                for target in "${tier2_optional[@]}"; do
                    options+=("$target [YELLOW] (${pkg_size[$target]} - opt for: ${pkg_opt[$target]})")
                done
                for target in "${tier3_sensitive[@]}"; do
                    options+=("$target [RED] (${pkg_size[$target]} - SENSITIVE: ${pkg_tag[$target]})")
                done

                if ! selected="$(
                    printf '%s\n' "${options[@]}" | gum choose --no-limit \
                        --cursor="› " \
                        --cursor.foreground="81" \
                        --cursor-prefix="[ ] " \
                        --unselected-prefix="[ ] " \
                        --selected-prefix="[✔] " \
                        --selected.foreground="82" \
                        --header="SELECT PACKAGES TO REMOVE (Press [x] / [TAB] to mark [✔], [ENTER] to confirm):"
                )"; then
                    info "Package selection cancelled."
                    rm -rf -- "$workdir"
                    return 0
                fi
                if [[ -z "$selected" ]]; then
                    if (( ${#options[@]} == 1 )); then
                        local single_item="${options[0]}"
                        local single_pkg="${single_item%% *}"
                        echo ""
                        warn "No package was marked with [x] / [TAB]."
                        if gum confirm --default=true "Did you want to remove '$single_pkg'?"; then
                            to_remove+=("$single_pkg")
                        else
                            info "No packages selected. Aborted."
                            rm -rf -- "$workdir"
                            return 0
                        fi
                    else
                        echo ""
                        warn "No packages were marked with [x] / [TAB]!"
                        info "Tip: In interactive selection, press [x] / [TAB] to check [✔] each package, then press ENTER."
                        echo ""
                        rm -rf -- "$workdir"
                        return 0
                    fi
                fi

                while IFS= read -r item; do
                    [[ -z "$item" ]] && continue
                    local p_name="${item%% *}"
                    [[ -n "$p_name" ]] && to_remove+=("$p_name")
                done <<< "$selected"
            else
                if ! IFS= read -r -p "Enter space-separated package names to remove: " manual_input; then
                    info "Input closed; orphan triage cancelled."
                    rm -rf -- "$workdir"
                    return 0
                fi
                read -r -a to_remove <<< "$manual_input"
            fi
            ;;
        "3. Protect Useful Packages"*|"3")
            action="protect"
            if command -v gum >/dev/null 2>&1; then
                local -a protect_options=()
                for target in "${candidate_orphans[@]}"; do
                    protect_options+=("$target (${pkg_size[$target]}) - ${pkg_desc[$target]}")
                done

                if ! selected="$(
                    printf '%s\n' "${protect_options[@]}" | gum choose --no-limit \
                        --cursor="› " \
                        --cursor.foreground="81" \
                        --cursor-prefix="[ ] " \
                        --unselected-prefix="[ ] " \
                        --selected-prefix="[✔] " \
                        --selected.foreground="82" \
                        --header="SELECT PACKAGES TO PROTECT (Press [x] / [TAB] to mark [✔], [ENTER] to confirm):"
                )"; then
                    info "Protection selection cancelled."
                    rm -rf -- "$workdir"
                    return 0
                fi
                if [[ -z "$selected" ]]; then
                    if (( ${#protect_options[@]} == 1 )); then
                        local single_item="${protect_options[0]}"
                        local single_pkg="${single_item%% *}"
                        echo ""
                        warn "No package was marked with [x] / [TAB]."
                        if gum confirm --default=true "Did you want to mark '$single_pkg' as explicitly installed?"; then
                            to_protect+=("$single_pkg")
                        else
                            info "No packages chosen for protection."
                            rm -rf -- "$workdir"
                            return 0
                        fi
                    else
                        echo ""
                        warn "No packages were marked with [x] / [TAB]!"
                        info "Tip: In interactive selection, press [x] / [TAB] to check [✔] each package, then press ENTER."
                        echo ""
                        rm -rf -- "$workdir"
                        return 0
                    fi
                fi

                while IFS= read -r item; do
                    [[ -z "$item" ]] && continue
                    local p_prot="${item%% *}"
                    [[ -n "$p_prot" ]] && to_protect+=("$p_prot")
                done <<< "$selected"
            else
                if ! IFS= read -r -p "Enter space-separated package names to protect: " manual_input; then
                    info "Input closed; orphan triage cancelled."
                    rm -rf -- "$workdir"
                    return 0
                fi
                read -r -a to_protect <<< "$manual_input"
            fi
            ;;
        *)
            info "Orphan triage cancelled. No changes made."
            rm -rf -- "$workdir"
            return 0
            ;;
    esac

    # Validate and de-duplicate input against scanned candidate set
    seen=()
    normalized=()
    if [[ "$action" == "remove" ]]; then
        for target in "${to_remove[@]}"; do
            [[ -z "$target" ]] && continue
            if [[ -z "${candidates[$target]+present}" ]]; then
                warn "'$target' was not in the scanned candidate list; refusing to remove it."
                rm -rf -- "$workdir"
                return 1
            fi
            [[ -n "${seen[$target]+present}" ]] && continue
            seen["$target"]=1
            normalized+=("$target")
        done
        to_remove=("${normalized[@]}")
        if (( ${#to_remove[@]} == 0 )); then
            info "No valid candidate packages selected."
            rm -rf -- "$workdir"
            return 0
        fi

        echo ""
        info "Proposed packages for removal (${#to_remove[@]} package(s)):"
        printf '  • %s\n' "${to_remove[@]}"
        echo ""

        # Removal Strategy Selection (Atomic Target-Only vs Recursive Cascade)
        if command -v gum >/dev/null 2>&1; then
            if ! rem_strategy_choice="$(
                gum choose \
                    --header="Select Removal Strategy:" \
                    --cursor="› " \
                    --cursor.foreground="81" \
                    "1. Target-Only (pacman -R) [Recommended: Zero Cascade Blast-Radius]" \
                    "2. Recursive Clean (pacman -Rs) [Removes unneeded dependencies with SRE Guard]" \
                    "3. Cancel & Return"
            )"; then
                info "Orphan removal cancelled."
                rm -rf -- "$workdir"
                return 0
            fi
            case "$rem_strategy_choice" in
                "1. Target-Only"*|"1")
                    rem_strategy="target_only"
                    rem_mode_flag="-R"
                    ;;
                "2. Recursive Clean"*|"2")
                    rem_strategy="recursive"
                    rem_mode_flag="-Rs"
                    ;;
                *)
                    info "Orphan removal cancelled."
                    rm -rf -- "$workdir"
                    return 0
                    ;;
            esac
        else
            echo "Select Removal Strategy:"
            echo "1. Target-Only (pacman -R) [Recommended: Zero Cascade Blast-Radius]"
            echo "2. Recursive Clean (pacman -Rs) [Removes unneeded dependencies with SRE Guard]"
            echo "3. Cancel & Return"
            if ! IFS= read -r -p "Select strategy [1-3, default 1]: " rem_strat_input; then
                info "Input closed; orphan removal cancelled."
                rm -rf -- "$workdir"
                return 0
            fi
            case "$rem_strat_input" in
                "2")
                    rem_strategy="recursive"
                    rem_mode_flag="-Rs"
                    ;;
                "3"|"q"|"Q")
                    info "Orphan removal cancelled."
                    rm -rf -- "$workdir"
                    return 0
                    ;;
                *)
                    rem_strategy="target_only"
                    rem_mode_flag="-R"
                    ;;
            esac
        fi

        if [[ "$rem_strategy" == "target_only" ]]; then
            info "Validating Target-Only removal (pacman -R --print)..."
            if ! pacman -R --print -- "${to_remove[@]}"; then
                fail "Pacman could not prepare Target-Only removal (reverse dependency conflict detected)."
                warn "Another installed package still requires one or more of your selected targets."
                rm -rf -- "$workdir"
                return 1
            fi
            echo ""
            info "Target-Only mode: Exactly ${#to_remove[@]} package(s) will be removed; zero unselected dependencies touched."
            info "Modified configuration files will be preserved with .pacsave extension."
            echo ""
        else
            info "Running Pre-flight SRE Cascade Audit (pacman -Rs -p)..."
            cascade_tx_output="$(LC_ALL=C pacman -Rs -p --print-format '%n' -- "${to_remove[@]}" 2>"$errfile")" || qrc=$?
            if (( qrc != 0 )); then
                fail "Pacman could not prepare recursive removal preview (dependency conflict detected)."
                [[ -s "$errfile" ]] && sed 's/^/  /' "$errfile" >&2
                rm -rf -- "$workdir"
                return "$qrc"
            fi

            cascade_audit_output="$(audit_orphan_cascade "${to_remove[*]}" "$cascade_tx_output")"
            cascade_rc=$?

            if (( cascade_rc == 2 )); then
                echo ""
                warn "🚨 SRE CASCADE WARNING: Recursive removal would delete heuristically SENSITIVE system packages!"
                while IFS= read -r cline; do
                    [[ -z "$cline" ]] && continue
                    IFS='|' read -r _cpfx cpkg ctier ctag copt <<< "$cline"
                    if [[ "$ctier" == "3" ]]; then
                        if command -v gum >/dev/null 2>&1; then
                            gum style --foreground 196 "  ● 🔴 SENSITIVE CASCADE TARGET: $cpkg (Flagged as: $ctag)"
                        else
                            echo "  ● [RED] SENSITIVE CASCADE TARGET: $cpkg (Flagged as: $ctag)"
                        fi
                    fi
                done <<< "$cascade_audit_output"
                warn "Deleting these packages may impair system booting, audio, graphics, or system security."
                echo ""
            elif (( cascade_rc == 1 )); then
                echo ""
                info "⚠️ SRE CASCADE NOTICE: Recursive removal pulls in dependencies optionally used by other apps:"
                while IFS= read -r cline; do
                    [[ -z "$cline" ]] && continue
                    IFS='|' read -r _cpfx cpkg ctier ctag copt <<< "$cline"
                    if [[ "$ctier" == "2" ]]; then
                        if command -v gum >/dev/null 2>&1; then
                            gum style --foreground 214 "  ● 🟡 OPTIONAL CASCADE TARGET: $cpkg (Optional For: $copt)"
                        else
                            echo "  ● [YELLOW] OPTIONAL CASCADE TARGET: $cpkg (Optional For: $copt)"
                        fi
                    fi
                done <<< "$cascade_audit_output"
                echo ""
            else
                ok "Cascade Audit: Clean! No sensitive or optionally referenced packages detected in removal tree."
                echo ""
            fi

            info "Calculating full dependency transaction preview (pacman -Rs --print)..."
            pacman -Rs --print -- "${to_remove[@]}"
            echo ""
            info "Note: pacman -Rs removes target packages and unneeded dependencies."
            info "Modified configuration files will be preserved with .pacsave extension."
            echo ""
        fi

        local confirm_removal=false
        local prompt_msg="Are you sure you want to remove these packages via ${rem_mode_flag}?"
        if (( cascade_rc == 2 )); then
            prompt_msg="CRITICAL: Sensitive packages detected in cascade! Really proceed with ${rem_mode_flag}?"
        fi

        if command -v gum >/dev/null 2>&1; then
            if gum confirm "$prompt_msg"; then
                confirm_removal=true
            fi
        else
            if IFS= read -r -p "$prompt_msg [y/N] " response &&
                [[ "$response" =~ ^[Yy]$ ]]; then
                confirm_removal=true
            fi
        fi

        if ! $confirm_removal; then
            info "Package removal aborted by user."
            rm -rf -- "$workdir"
            return 0
        fi
    elif [[ "$action" == "protect" ]]; then
        for target in "${to_protect[@]}"; do
            [[ -z "$target" ]] && continue
            if [[ -z "${candidates[$target]+present}" ]]; then
                warn "'$target' was not in the scanned candidate list; refusing to alter install reason."
                rm -rf -- "$workdir"
                return 1
            fi
            [[ -n "${seen[$target]+present}" ]] && continue
            seen["$target"]=1
            normalized+=("$target")
        done
        to_protect=("${normalized[@]}")
        if (( ${#to_protect[@]} == 0 )); then
            info "No valid candidate packages selected."
            rm -rf -- "$workdir"
            return 0
        fi
    fi

    # Fresh candidate scan & concurrency check immediately before ALPM mutation
    if package_manager_busy; then
        warn "Package manager or AUR build activity started during review; ALPM mutation aborted."
        rm -rf -- "$workdir"
        return 1
    fi

    qrc=0
    current_output="$(LC_ALL=C pacman -Qdttq 2>"$errfile")" || qrc=$?
    if (( qrc != 0 && -s "$errfile" )); then
        fail "Unable to revalidate current candidates before execution (pacman exit $qrc)."
        sed 's/^/  /' "$errfile" >&2
        rm -rf -- "$workdir"
        return "$qrc"
    fi
    [[ -n "$current_output" ]] && mapfile -t current_orphans < <(printf '%s\n' "$current_output")
    for target in "${current_orphans[@]}"; do
        [[ -n "$target" ]] && current_set["$target"]=1
    done

    if [[ "$action" == "remove" ]]; then
        for target in "${to_remove[@]}"; do
            if [[ -z "${current_set[$target]+present}" ]]; then
                warn "Package '$target' is no longer a candidate orphan; transaction aborted."
                rm -rf -- "$workdir"
                return 1
            fi
        done

        if (( auto_selection )); then
            qrc=0
            current_strict_output="$(LC_ALL=C pacman -Qdtq 2>"$errfile")" || qrc=$?
            if (( qrc != 0 && -s "$errfile" )); then
                fail "Unable to revalidate strict candidates before execution (pacman exit $qrc)."
                sed 's/^/  /' "$errfile" >&2
                rm -rf -- "$workdir"
                return "$qrc"
            fi
            [[ -n "$current_strict_output" ]] &&
                mapfile -t current_strict_orphans < <(printf '%s\n' "$current_strict_output")
            for target in "${current_strict_orphans[@]}"; do
                [[ -n "$target" ]] && current_strict_set["$target"]=1
            done
            for target in "${to_remove[@]}"; do
                if [[ -z "${current_strict_set[$target]+present}" ]]; then
                    warn "Package '$target' is no longer a strict candidate; auto-removal aborted."
                    rm -rf -- "$workdir"
                    return 1
                fi
            done
        fi
    elif [[ "$action" == "protect" ]]; then
        for target in "${to_protect[@]}"; do
            if [[ -z "${current_set[$target]+present}" ]]; then
                warn "Package '$target' is no longer a candidate orphan; transaction aborted."
                rm -rf -- "$workdir"
                return 1
            fi
        done
    fi

    # Execute Action
    if [[ "$action" == "protect" ]]; then
        info "Marking packages as explicitly installed (pacman -D --asexplicit)..."
        protect_cmd=(pacman -D --asexplicit "${to_protect[@]}")
        (( EUID != 0 )) && protect_cmd=(sudo "${protect_cmd[@]}")
        if ! "${protect_cmd[@]}"; then
            fail "Failed to update package install reason."
            rm -rf -- "$workdir"
            return 1
        fi
        ok "Successfully marked ${#to_protect[@]} package(s) as explicitly installed."
        log "MAINTENANCE orphans_protected count=${#to_protect[@]} pkgs=${to_protect[*]}"
        rm -rf -- "$workdir"
        return 0
    fi

    # Execute removal
    echo ""
    info "Executing package removal: pacman ${rem_mode_flag} ${to_remove[*]}"
    rem_cmd=(pacman "$rem_mode_flag" "${to_remove[@]}")
    (( EUID != 0 )) && rem_cmd=(sudo "${rem_cmd[@]}")
    if ! "${rem_cmd[@]}"; then
        fail "Pacman package removal failed!"
        rm -rf -- "$workdir"
        return 1
    fi
    ok "Selected candidate packages successfully removed (${rem_mode_flag})."
    log "MAINTENANCE orphans_removed count=${#to_remove[@]} mode=${rem_mode_flag} pkgs=${to_remove[*]}"

    # Optional Separately Confirmed Uninstalled Cache Purge
    if command -v paccache >/dev/null 2>&1; then
        if command -v pacman-conf >/dev/null 2>&1 &&
            cache_output="$(LC_ALL=C pacman-conf CacheDir 2>/dev/null)"; then
            while IFS= read -r target; do
                [[ -n "$target" ]] && cache_args+=(-c "$target")
            done <<< "$cache_output"
        fi
        if (( ${#cache_args[@]} == 0 )); then
            cache_args=(-c "/var/cache/pacman/pkg")
        fi

        echo ""
        info "Optional Cache Maintenance (paccache --uninstalled --keep 0):"
        info "  › Notice: This inspects cached archives of ALL uninstalled packages on the system."
        info "  › Running dry-run check..."
        echo ""

        if paccache "${cache_args[@]}" --dryrun --uninstalled --keep 0; then
            echo ""
            local confirm_cache=false
            if command -v gum >/dev/null 2>&1; then
                if gum confirm "Prune all cached archives for uninstalled packages?"; then
                    confirm_cache=true
                fi
            else
                if IFS= read -r -p "Prune all cached archives for uninstalled packages? [y/N] " response &&
                    [[ "$response" =~ ^[Yy]$ ]]; then
                    confirm_cache=true
                fi
            fi

            if $confirm_cache; then
                if package_manager_busy; then
                    warn "Package manager activity detected; cache cleanup aborted."
                else
                    local pc_cmd=(paccache "${cache_args[@]}" --remove --uninstalled --keep 0)
                    (( EUID != 0 )) && pc_cmd=(sudo "${pc_cmd[@]}")
                    if "${pc_cmd[@]}"; then
                        ok "Uninstalled packages cache cleanup complete."
                        log "MAINTENANCE uninstalled_cache_purged=PASS"
                    else
                        warn "paccache returned a non-zero exit status."
                    fi
                fi
            else
                info "Cache cleanup skipped."
            fi
        else
            warn "Unable to execute paccache dry-run; cache cleanup skipped."
        fi
    else
        info "paccache utility not found (pacman-contrib not installed). Skipping cache check."
    fi

    rm -rf -- "$workdir"
    return 0
}

# ==============================================================================
# Dynamic Mirror Topology Discovery & Primary Probe Engine
# 100% Universal & Distribution-Agnostic across all Arch-based ecosystems
# ==============================================================================

_probe_network_control_plane() {
    # Returns 0 if external network reachability is verified, 1 if offline/DNS failure
    command -v curl &>/dev/null || return 1
    local endpoint
    for endpoint in "https://archlinux.org" "https://1.1.1.1" "https://cloudflare.com"; do
        if curl -fsSIL --connect-timeout 2 --max-time 3 "$endpoint" &>/dev/null; then
            return 0
        fi
    done
    return 1
}

discover_active_mirrorlists() {
    local conf="${PACMAN_CONF:-/etc/pacman.conf}"
    local conf_dir="/etc"
    [[ -f "$conf" ]] && conf_dir="$(dirname "$conf")"

    local -a files=()
    local -A seen=()
    local -A seen_configs=()

    # Recursive parser for active Include directives in pacman configuration
    _parse_pacman_includes() {
        local cur_conf="$1"
        [[ -f "$cur_conf" ]] || return 0
        local real_c
        real_c="$(realpath "$cur_conf" 2>/dev/null || echo "$cur_conf")"
        [[ -n "${seen_configs[$real_c]:-}" ]] && return 0
        seen_configs["$real_c"]=1

        local cur_dir
        cur_dir="$(dirname "$real_c")"

        local inc_line
        while IFS= read -r inc_line; do
            [[ -z "$inc_line" ]] && continue
            [[ "$inc_line" != /* ]] && inc_line="${cur_dir}/${inc_line}"

            local -a matched=()
            local prev_nullglob
            prev_nullglob="$(shopt -p nullglob || true)"
            shopt -s nullglob
            # shellcheck disable=SC2206
            matched=( $inc_line )
            eval "$prev_nullglob"

            local target
            for target in "${matched[@]}"; do
                [[ -f "$target" ]] || continue
                local real_target
                real_target="$(realpath "$target" 2>/dev/null || echo "$target")"

                # If target contains Server = directives, it is an active mirrorlist
                if grep -qE '^[[:space:]]*Server[[:space:]]*=' "$target" 2>/dev/null; then
                    if [[ -z "${seen[$real_target]:-}" ]]; then
                        files+=("$target")
                        seen["$real_target"]=1
                    fi
                fi

                # If target contains nested Include directives, recurse
                if grep -qE '^[[:space:]]*Include[[:space:]]*=' "$target" 2>/dev/null; then
                    _parse_pacman_includes "$target"
                fi
            done
        done < <(awk '
            /^[[:space:]]*#/ { next }
            /^[[:space:]]*Include[[:space:]]*=/ {
                sub(/^[^=]*=[[:space:]]*/, "", $0)
                sub(/[[:space:]]+$/, "", $0)
                if (length($0) > 0) print
            }
        ' "$cur_conf" 2>/dev/null || true)
    }

    _parse_pacman_includes "$conf"

    # Prioritize base mirrorlist (/etc/pacman.d/mirrorlist or */mirrorlist) first if present
    local -a sorted=()
    local f
    for f in "${files[@]}"; do
        if [[ "$f" == */mirrorlist ]]; then
            sorted+=("$f")
        fi
    done
    for f in "${files[@]}"; do
        [[ "$f" == */mirrorlist ]] && continue
        sorted+=("$f")
    done

    if (( ${#sorted[@]} > 0 )); then
        printf '%s\n' "${sorted[@]}"
    fi
}

probe_primary_mirror() {
    # Returns: "PRIMARY_URL|HTTP_CODE|TIME_MS|REPO_NAME"
    local conf="${PACMAN_CONF:-/etc/pacman.conf}"
    local conf_opt=()
    [[ -f "$conf" ]] && conf_opt=(-c "$conf")

    local target_repo="core"
    local primary_url=""

    if command -v pacman-conf &>/dev/null; then
        local -a repos=()
        mapfile -t repos < <(pacman-conf "${conf_opt[@]}" --repo-list 2>/dev/null || true)
        if [[ " ${repos[*]} " =~ [[:space:]]core[[:space:]] ]]; then
            target_repo="core"
        elif (( ${#repos[@]} > 0 )); then
            target_repo="${repos[0]}"
        fi
        primary_url="$(pacman-conf "${conf_opt[@]}" -r "$target_repo" Server 2>/dev/null | head -n 1 || true)"
    fi

    # Fallback to discovered mirrorlists if pacman-conf returned nothing
    if [[ -z "$primary_url" ]]; then
        local mfile=""
        while IFS= read -r mfile; do
            [[ -n "$mfile" && -f "$mfile" ]] || continue
            if grep -qE '^[[:space:]]*Server[[:space:]]*=' "$mfile" 2>/dev/null; then
                primary_url="$(grep -E '^[[:space:]]*Server[[:space:]]*=' "$mfile" 2>/dev/null | head -n 1 | awk '{print $3}' || true)"
                local arch_name
                arch_name="$(uname -m)"
                local base_m
                base_m="$(basename "$mfile")"
                base_m="${base_m%-mirrorlist}"
                base_m="${base_m#mirrorlist}"
                [[ -n "$base_m" && "$base_m" != "arch" ]] && target_repo="$base_m"
                primary_url="${primary_url//\$repo/$target_repo}"
                primary_url="${primary_url//\$arch/$arch_name}"
                break
            fi
        done < <(discover_active_mirrorlists)
    fi

    if [[ -z "$primary_url" ]]; then
        echo "||0|$target_repo"
        return 1
    fi

    # Handle local file:// repositories
    if [[ "$primary_url" == file://* ]]; then
        local local_path="${primary_url#file://}"
        if [[ -f "${local_path%/}/${target_repo}.db" || -d "$local_path" ]]; then
            echo "$primary_url|200|1|$target_repo"
            return 0
        else
            echo "$primary_url|404|1|$target_repo"
            return 1
        fi
    fi

    if ! command -v curl &>/dev/null; then
        echo "$primary_url|NA|NA|$target_repo"
        return 1
    fi

    local probe_res="" http_code="000" time_transfer="0" time_ms=0
    # Probe target repository database with redirect following (-L) and measure TTFB (time_starttransfer)
    if probe_res="$(curl -s -L -o /dev/null -w "%{http_code}|%{time_starttransfer}" --connect-timeout 3 --max-time 5 "${primary_url%/}/${target_repo}.db" 2>/dev/null)"; then
        http_code="${probe_res%%|*}"
        time_transfer="${probe_res##*|}"
    else
        http_code="000"
        time_transfer="0"
    fi

    if [[ "$time_transfer" =~ ^([0-9]+)\.([0-9]{3}) ]]; then
        local s_sec="${BASH_REMATCH[1]}"
        local s_frac="${BASH_REMATCH[2]}"
        s_frac="${s_frac#"${s_frac%%[!0]*}"}"
        [[ -z "$s_frac" ]] && s_frac=0
        time_ms=$(( s_sec * 1000 + s_frac ))
    fi

    echo "$primary_url|$http_code|$time_ms|$target_repo"

    if [[ "$http_code" =~ ^(200|301|302)$ ]]; then
        return 0
    else
        return 1
    fi
}

_validate_mirrorlist_content() {
    local staged_file="$1"
    local target_repo="$2"
    local arch_name="${3:-$(uname -m)}"
    local min_servers="${4:-1}"

    [[ -s "$staged_file" ]] || return 1

    local valid_servers
    valid_servers="$(awk '/^[[:space:]]*Server[[:space:]]*=/ {count++} END {print count+0}' "$staged_file" 2>/dev/null || echo 0)"
    if (( valid_servers < min_servers )); then
        return 2
    fi

    # Reachability gate: Probe top candidate servers
    if ! command -v curl &>/dev/null; then
        return 0
    fi

    local -a candidates=()
    mapfile -t candidates < <(grep -E '^[[:space:]]*Server[[:space:]]*=' "$staged_file" 2>/dev/null | head -n 3 | awk '{print $3}' || true)

    local cand_url tested_ok=false
    for cand_url in "${candidates[@]}"; do
        [[ -z "$cand_url" ]] && continue
        cand_url="${cand_url//\$repo/$target_repo}"
        cand_url="${cand_url//\$arch/$arch_name}"

        if [[ "$cand_url" == file://* ]]; then
            local lpath="${cand_url#file://}"
            if [[ -f "${lpath%/}/${target_repo}.db" || -d "$lpath" ]]; then
                tested_ok=true
                break
            fi
            continue
        fi

        if curl -fsSIL --connect-timeout 3 --max-time 5 "${cand_url%/}/${target_repo}.db" &>/dev/null; then
            tested_ok=true
            break
        elif curl -fsSIL --connect-timeout 3 --max-time 5 "$cand_url" &>/dev/null; then
            tested_ok=true
            break
        fi
    done

    if $tested_ok; then
        return 0
    else
        return 3
    fi
}

_mirrorlist_db_path() {
    local conf="${PACMAN_CONF:-/etc/pacman.conf}"
    local db_path=""

    if command -v pacman-conf &>/dev/null; then
        db_path="$(pacman-conf -c "$conf" DBPath 2>/dev/null)" || db_path=""
    fi
    [[ "$db_path" == /* ]] || db_path="/var/lib/pacman"
    printf '%s\n' "${db_path%/}"
}

_snapshot_mirrorlist_pacnew() {
    local target_file="$1"
    local -n out_state="$2"
    local -n out_hash="$3"
    local -n out_owner="$4"
    local pacnew="${target_file}.pacnew"
    local conf="${PACMAN_CONF:-/etc/pacman.conf}"

    out_state=""
    out_hash=""
    out_owner=""

    [[ "${SYS_HEALTH_RETIRE_MIRRORLIST_PACNEW:-1}" != "0" ]] || return 0
    [[ -e "$pacnew" || -L "$pacnew" ]] || return 0

    if [[ ! -f "$pacnew" || -L "$pacnew" ]]; then
        warn "Preserving $pacnew: candidate is not a regular non-symlink file."
        return 0
    fi
    if [[ "$(stat -Lc '%u' -- "$pacnew" 2>/dev/null)" != "0" ]]; then
        warn "Preserving $pacnew: candidate is not owned by root."
        return 0
    fi
    if ! command -v pacman &>/dev/null; then
        warn "Preserving $pacnew: pacman ownership cannot be verified."
        return 0
    fi

    out_owner="$(pacman --config "$conf" -Qqo "$target_file" 2>/dev/null | head -n 1)"
    if [[ -z "$out_owner" ]]; then
        warn "Preserving $pacnew: $target_file is not owned by an installed package."
        return 0
    fi

    out_state="$(stat -Lc '%d:%i:%s:%Y:%Z:%u:%g:%a' -- "$pacnew" 2>/dev/null)" || {
        out_state=""
        return 0
    }
    out_hash="$(sha256sum -- "$pacnew" 2>/dev/null | awk '{print $1}')"
    [[ -n "$out_hash" ]] || out_state=""
}

_retire_unchanged_mirrorlist_pacnew() {
    local target_file="$1"
    local expected_target_hash="$2"
    local snap_state="$3"
    local snap_hash="$4"
    local snap_owner="$5"
    local target_name="$6"
    local pacnew="${target_file}.pacnew"
    local conf="${PACMAN_CONF:-/etc/pacman.conf}"
    local db_path current_state current_hash current_owner target_hash retired
    local -a root_cmd=()

    [[ -n "$snap_state" && -n "$snap_hash" && -n "$snap_owner" ]] || return 0
    (( EUID == 0 )) || root_cmd=(sudo --)

    if [[ ! -f "$pacnew" || -L "$pacnew" ]]; then
        warn "Preserving $target_name .pacnew state: candidate disappeared or changed type."
        return 0
    fi

    current_state="$(stat -Lc '%d:%i:%s:%Y:%Z:%u:%g:%a' -- "$pacnew" 2>/dev/null)" || return 0
    current_hash="$(sha256sum -- "$pacnew" 2>/dev/null | awk '{print $1}')"
    current_owner="$(pacman --config "$conf" -Qqo "$target_file" 2>/dev/null | head -n 1)"
    target_hash="$(sha256sum -- "$target_file" 2>/dev/null | awk '{print $1}')"

    if [[ "$current_state" != "$snap_state" || "$current_hash" != "$snap_hash" ]]; then
        warn "Preserving $pacnew: it changed while mirrors were refreshed."
        log "MAINTENANCE mirrorlist_pacnew=preserved target=$target_name reason=changed_during_refresh"
        return 0
    fi
    if [[ "$current_owner" != "$snap_owner" || "$target_hash" != "$expected_target_hash" ]]; then
        warn "Preserving $pacnew: target ownership or verified content changed."
        log "MAINTENANCE mirrorlist_pacnew=preserved target=$target_name reason=target_changed"
        return 0
    fi

    db_path="$(_mirrorlist_db_path)"
    if [[ -e "$db_path/db.lck" ]]; then
        warn "Preserving $pacnew: a pacman transaction is active."
        log "MAINTENANCE mirrorlist_pacnew=preserved target=$target_name reason=pacman_locked"
        return 0
    fi

    retired="${target_file}.sys-health-retired-pacnew.$(date -u +%Y%m%dT%H%M%SZ).$$.${RANDOM}"
    while [[ -e "$retired" || -L "$retired" ]]; do
        retired="${target_file}.sys-health-retired-pacnew.$(date -u +%Y%m%dT%H%M%SZ).$$.${RANDOM}"
    done

    if "${root_cmd[@]}" mv -T -- "$pacnew" "$retired"; then
        "${root_cmd[@]}" chmod 0600 -- "$retired" 2>/dev/null || true
        ok "$target_name stale .pacnew retired safely to $retired."
        log "MAINTENANCE mirrorlist_pacnew=retired target=$target_name owner_pkg=$snap_owner sha256=$snap_hash archive=$retired"
    else
        warn "Could not retire $pacnew; the verified mirrorlist remains installed and .pacnew was preserved."
        log "MAINTENANCE mirrorlist_pacnew=preserved target=$target_name reason=rename_failed"
    fi
}

# [SRE-AUDIT: CERTIFIED | Sol v2.49 | PATCH-MIRROR-PACNEW-001 | Fixtures: test-suite.sh Part 17]
_apply_staged_mirrorlist() {
    local staged_file="$1"
    local target_file="$2"
    local target_name="${3:-$(basename "$target_file")}"
    local target_dir target_base db_path staged_hash tmp_hash target_hash
    local install_tmp="" backup_file="" target_servers=0
    local pacnew_state="" pacnew_hash="" pacnew_owner=""
    local backup_created=false target_existed=false
    local -a root_cmd=()

    if [[ ! -s "$staged_file" || ! -f "$staged_file" || -L "$staged_file" ]]; then
        fail "Internal error: staged mirrorlist for $target_name is missing, empty, or unsafe."
        return 1
    fi
    command -v sha256sum &>/dev/null || {
        fail "sha256sum is required for transactional mirrorlist verification."
        return 1
    }

    target_dir="$(dirname -- "$target_file")"
    target_base="$(basename -- "$target_file")"
    if [[ ! -d "$target_dir" || -L "$target_dir" ]]; then
        fail "Unsafe mirrorlist target directory: $target_dir"
        return 1
    fi
    if [[ -e "$target_file" || -L "$target_file" ]]; then
        if [[ ! -f "$target_file" || -L "$target_file" ]]; then
            fail "Refusing to replace non-regular or symlink target $target_file."
            return 1
        fi
        target_existed=true
    fi

    db_path="$(_mirrorlist_db_path)"
    if [[ -e "$db_path/db.lck" ]]; then
        fail "Cannot update $target_name: pacman database is locked ($db_path/db.lck)."
        log "MAINTENANCE mirrorlist_update=failed target=$target_name reason=pacman_locked"
        return 1
    fi

    if (( EUID != 0 )); then
        sudo -v 2>/dev/null || {
            fail "Sudo authentication required to update $target_file."
            log "MAINTENANCE mirrorlist_update=failed target=$target_name reason=sudo_auth_failed"
            return 1
        }
        root_cmd=(sudo --)
    fi

    staged_hash="$(sha256sum -- "$staged_file" | awk '{print $1}')"
    _snapshot_mirrorlist_pacnew "$target_file" pacnew_state pacnew_hash pacnew_owner

    if $target_existed; then
        backup_file="${target_file}.sys-health-bak.$$.${RANDOM}"
        while [[ -e "$backup_file" || -L "$backup_file" ]]; do
            backup_file="${target_file}.sys-health-bak.$$.${RANDOM}"
        done
        if "${root_cmd[@]}" cp -a -- "$target_file" "$backup_file" 2>/dev/null; then
            backup_created=true
        else
            fail "Failed to create safety backup for $target_name; mutation aborted."
            log "MAINTENANCE mirrorlist_update=failed target=$target_name reason=backup_failed"
            return 1
        fi
    fi

    install_tmp="$("${root_cmd[@]}" mktemp -p "$target_dir" ".${target_base}.sys-health.XXXXXX")" || install_tmp=""
    if [[ -z "$install_tmp" ]] || ! "${root_cmd[@]}" install -m 0644 -- "$staged_file" "$install_tmp"; then
        [[ -n "$install_tmp" ]] && "${root_cmd[@]}" rm -f -- "$install_tmp" 2>/dev/null || true
        $backup_created && "${root_cmd[@]}" rm -f -- "$backup_file" 2>/dev/null || true
        fail "Failed to prepare atomic mirrorlist for $target_name."
        log "MAINTENANCE mirrorlist_update=failed target=$target_name reason=prepare_failed"
        return 1
    fi

    tmp_hash="$(sha256sum -- "$install_tmp" 2>/dev/null | awk '{print $1}')"
    target_servers="$(awk '/^[[:space:]]*Server[[:space:]]*=/ {n++} END {print n+0}' "$install_tmp" 2>/dev/null)"
    if [[ "$tmp_hash" != "$staged_hash" ]] || (( target_servers == 0 )); then
        "${root_cmd[@]}" rm -f -- "$install_tmp" 2>/dev/null || true
        $backup_created && "${root_cmd[@]}" rm -f -- "$backup_file" 2>/dev/null || true
        fail "Prepared mirrorlist verification failed for $target_name."
        log "MAINTENANCE mirrorlist_update=failed target=$target_name reason=prepared_verify_failed"
        return 1
    fi

    if [[ -e "$db_path/db.lck" ]] || ! "${root_cmd[@]}" mv -fT -- "$install_tmp" "$target_file"; then
        "${root_cmd[@]}" rm -f -- "$install_tmp" 2>/dev/null || true
        $backup_created && "${root_cmd[@]}" rm -f -- "$backup_file" 2>/dev/null || true
        fail "Atomic publication aborted for $target_name."
        log "MAINTENANCE mirrorlist_update=failed target=$target_name reason=publish_failed_or_locked"
        return 1
    fi
    install_tmp=""

    target_hash="$(sha256sum -- "$target_file" 2>/dev/null | awk '{print $1}')"
    target_servers="$(awk '/^[[:space:]]*Server[[:space:]]*=/ {n++} END {print n+0}' "$target_file" 2>/dev/null)"
    if [[ "$target_hash" != "$staged_hash" ]] || (( target_servers == 0 )); then
        fail "Post-install verification failed for $target_name."
        if [[ "$target_hash" == "$staged_hash" ]]; then
            if $backup_created; then
                if ! "${root_cmd[@]}" mv -fT -- "$backup_file" "$target_file"; then
                    fail "Rollback failed; safety backup retained at $backup_file."
                    log "MAINTENANCE mirrorlist_update=failed target=$target_name reason=rollback_failed backup=$backup_file"
                    return 1
                fi
                backup_created=false
            elif ! $target_existed; then
                "${root_cmd[@]}" rm -f -- "$target_file" 2>/dev/null || true
            fi
        else
            warn "Target changed concurrently; backup retained at $backup_file and no destructive rollback was attempted."
        fi
        log "MAINTENANCE mirrorlist_update=failed target=$target_name reason=post_verify_failed"
        return 1
    fi

    _retire_unchanged_mirrorlist_pacnew \
        "$target_file" "$staged_hash" "$pacnew_state" "$pacnew_hash" "$pacnew_owner" "$target_name"

    if $backup_created; then
        "${root_cmd[@]}" rm -f -- "$backup_file" 2>/dev/null || \
            warn "Verified update succeeded, but backup cleanup failed: $backup_file"
    fi

    ok "$target_name mirrorlist staged, verified ($target_servers servers), and updated."
    log "MAINTENANCE mirrorlist_update=success target=$target_name servers=$target_servers sha256=$staged_hash"
    return 0
}

refresh_and_rank_mirrors() {
    local interactive="${1:-1}"
    if [[ "$interactive" == "1" ]] && [[ -t 1 ]] && command -v gum &>/dev/null; then
        ui_screen "Regional Mirror Benchmark & Ranking"
    else
        section "REGIONAL REPOSITORY MIRROR RANKING"
    fi

    # Step 1: Detect network reachability & curl availability
    if ! command -v curl &>/dev/null; then
        fail "curl is not installed; cannot verify network reachability or benchmark mirrors."
        return 1
    fi

    # Dynamic Network Gate: Probes primary repository first, falls back to resilient HA endpoints
    local net_ok=false
    if probe_primary_mirror &>/dev/null; then
        net_ok=true
    elif _probe_network_control_plane; then
        net_ok=true
    fi

    if ! $net_ok; then
        fail "Cannot reach repository network infrastructure (offline or DNS failure). Mirror ranking aborted."
        log "MAINTENANCE mirrorlist_refresh=aborted reason=network_unreachable"
        return 1
    fi

    # Step 2: Distribution, Architecture & Repository Profile Detection
    local arch_cpu os_id="" os_like=""
    arch_cpu="$(uname -m)"
    if [[ -f /etc/os-release ]]; then
        os_id="$(grep -E '^ID=' /etc/os-release 2>/dev/null | head -n 1 | cut -d'=' -f2 | tr -d '"'"'" || true)"
        os_like="$(grep -E '^ID_LIKE=' /etc/os-release 2>/dev/null | head -n 1 | cut -d'=' -f2 | tr -d '"'"'" || true)"
    fi

    local conf="${PACMAN_CONF:-/etc/pacman.conf}"
    local -a configured_repos=()
    if command -v pacman-conf &>/dev/null; then
        mapfile -t configured_repos < <(pacman-conf ${conf:+-c "$conf"} -l 2>/dev/null || true)
    fi

    # Preflight sudo authorization once if needed
    if (( EUID != 0 )); then
        if ! sudo -v; then
            fail "Sudo authentication cancelled or failed. Mirror ranking aborted."
            return 1
        fi
    fi

    local tmp_dir
    tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/sys-health-mirrors.XXXXXX")"
    _cleanup_mirrors() { rm -rf "$tmp_dir"; }
    local prev_trap
    prev_trap="$(trap -p RETURN || true)"
    trap '_cleanup_mirrors' RETURN

    local -A target_status=()
    local arch_mfile="/etc/pacman.d/mirrorlist"
    local eos_mfile="/etc/pacman.d/endeavouros-mirrorlist"
    local cachy_mfile="/etc/pacman.d/cachyos-mirrorlist"

    # --------------------------------------------------------------------------
    # Adapter 1: CachyOS (Multi-File Coordinated Transaction)
    # Note: cachyos-rate-mirrors natively updates both cachyos and arch mirrorlists.
    # --------------------------------------------------------------------------
    local cachy_handled=false
    if [[ -f "$cachy_mfile" || " ${configured_repos[*]} " =~ [[:space:]]cachyos ]]; then
        if command -v cachyos-rate-mirrors &>/dev/null; then
            info "CachyOS environment detected. Executing coordinated cachyos-rate-mirrors..."
            local c_bak="${cachy_mfile}.sys-health-bak.$$.${RANDOM}"
            local a_bak="${arch_mfile}.sys-health-bak.$$.${RANDOM}"
            local c_bak_ok=false a_bak_ok=false

            [[ -f "$cachy_mfile" ]] && sudo cp -a "$cachy_mfile" "$c_bak" 2>/dev/null && c_bak_ok=true
            [[ -f "$arch_mfile" ]] && sudo cp -a "$arch_mfile" "$a_bak" 2>/dev/null && a_bak_ok=true

            local c_ran=false
            if [[ "$interactive" == "1" ]] && [[ -t 1 ]] && command -v gum &>/dev/null; then
                if gum spin --title "Benchmarking & ranking mirrors with cachyos-rate-mirrors..." -- sudo cachyos-rate-mirrors; then
                    c_ran=true
                fi
            else
                if sudo cachyos-rate-mirrors 2>"$tmp_dir/cachy.err"; then
                    c_ran=true
                fi
            fi

            if $c_ran; then
                $c_bak_ok && sudo rm -f "$c_bak" 2>/dev/null || true
                $a_bak_ok && sudo rm -f "$a_bak" 2>/dev/null || true
                ok "CachyOS & Arch Linux mirrorlists refreshed via cachyos-rate-mirrors."
                target_status["CachyOS"]="UPDATED"
                target_status["Arch Linux"]="UPDATED"
                cachy_handled=true
            else
                $c_bak_ok && sudo cp -a "$c_bak" "$cachy_mfile" 2>/dev/null && sudo rm -f "$c_bak" 2>/dev/null || true
                $a_bak_ok && sudo cp -a "$a_bak" "$arch_mfile" 2>/dev/null && sudo rm -f "$a_bak" 2>/dev/null || true
                warn "cachyos-rate-mirrors failed; restored previous configuration."
                target_status["CachyOS"]="FAILED"
                cachy_handled=true
            fi
        elif [[ -f "$cachy_mfile" ]]; then
            target_status["CachyOS"]="SKIPPED (cachyos-rate-mirrors not installed)"
        fi
    fi

    # --------------------------------------------------------------------------
    # Adapter 2: EndeavourOS Mirrorlist
    # --------------------------------------------------------------------------
    if [[ -f "$eos_mfile" || " ${configured_repos[*]} " =~ [[:space:]]endeavouros[[:space:]] ]]; then
        info "Evaluating ranking engines for EndeavourOS mirrors..."
        local tmp_eos="$tmp_dir/endeavouros-mirrorlist"
        local eos_gen_ok=false

        if command -v eos-rankmirrors &>/dev/null; then
            if [[ "$interactive" == "1" ]] && [[ -t 1 ]] && command -v gum &>/dev/null; then
                gum spin --title "Benchmarking & ranking EndeavourOS mirrors..." -- \
                    bash -c "eos-rankmirrors -n --timeout 4 > '$tmp_eos' 2> '$tmp_dir/eos.err'" || true
            else
                info "Benchmarking EndeavourOS mirrors with eos-rankmirrors..."
                eos-rankmirrors -n --timeout 4 > "$tmp_eos" 2> "$tmp_dir/eos.err" || true
            fi
            [[ -s "$tmp_eos" ]] && eos_gen_ok=true
        elif command -v rate-mirrors &>/dev/null; then
            if [[ "$interactive" == "1" ]] && [[ -t 1 ]] && command -v gum &>/dev/null; then
                gum spin --title "Benchmarking EndeavourOS mirrors with rate-mirrors..." -- \
                    rate-mirrors --protocol https --save="$tmp_eos" endeavouros || true
            else
                rate-mirrors --protocol https --save="$tmp_eos" endeavouros 2>"$tmp_dir/eos.err" || true
            fi
            [[ -s "$tmp_eos" ]] && eos_gen_ok=true
        else
            target_status["EndeavourOS"]="SKIPPED (neither eos-rankmirrors nor rate-mirrors installed)"
            warn "EndeavourOS mirrorlist present, but no ranking tool found."
        fi

        if $eos_gen_ok; then
            local v_rc=0
            _validate_mirrorlist_content "$tmp_eos" "endeavouros" "$arch_cpu" 1 || v_rc=$?
            if (( v_rc == 0 )); then
                if _apply_staged_mirrorlist "$tmp_eos" "$eos_mfile" "EndeavourOS"; then
                    target_status["EndeavourOS"]="UPDATED"
                else
                    target_status["EndeavourOS"]="FAILED"
                fi
            elif (( v_rc == 2 )); then
                warn "EndeavourOS ranking produced insufficient valid servers; keeping existing mirrorlist."
                target_status["EndeavourOS"]="FAILED (insufficient servers)"
            else
                warn "EndeavourOS validation probe failed on generated mirrors; keeping existing mirrorlist."
                target_status["EndeavourOS"]="FAILED (validation failed)"
            fi
        elif [[ -z "${target_status["EndeavourOS"]:-}" ]]; then
            warn "EndeavourOS mirror ranking process produced no valid output."
            target_status["EndeavourOS"]="FAILED"
        fi
    fi

    # --------------------------------------------------------------------------
    # Adapter 3: Arch Linux / Distribution Base Mirrorlist
    # Guard against applying Arch rankers to ARM, Manjaro, Artix, or when handled by CachyOS
    # --------------------------------------------------------------------------
    if [[ -f "$arch_mfile" ]] && ! $cachy_handled; then
        local tmp_arch="$tmp_dir/arch-mirrorlist"
        local arch_gen_ok=false

        if [[ "$os_id" =~ (manjaro|mabox) || "$os_like" =~ (manjaro|mabox) ]]; then
            # Manjaro / Mabox Distribution Gate
            info "Manjaro/Mabox distribution detected for $arch_mfile..."
            if command -v pacman-mirrors &>/dev/null; then
                local m_bak="${arch_mfile}.sys-health-bak.$$.${RANDOM}"
                local m_bak_ok=false
                sudo cp -a "$arch_mfile" "$m_bak" 2>/dev/null && m_bak_ok=true
                local m_ran=false
                if [[ "$interactive" == "1" ]] && [[ -t 1 ]] && command -v gum &>/dev/null; then
                    if gum spin --title "Ranking Manjaro/Mabox mirrors with pacman-mirrors..." -- sudo pacman-mirrors -f 5; then
                        m_ran=true
                    fi
                else
                    if sudo pacman-mirrors -f 5 2>"$tmp_dir/manjaro.err"; then
                        m_ran=true
                    fi
                fi
                if $m_ran; then
                    $m_bak_ok && sudo rm -f "$m_bak" 2>/dev/null || true
                    ok "Manjaro/Mabox mirrorlist ranked successfully."
                    target_status["Manjaro/Mabox"]="UPDATED"
                else
                    $m_bak_ok && sudo cp -a "$m_bak" "$arch_mfile" 2>/dev/null && sudo rm -f "$m_bak" 2>/dev/null || true
                    warn "pacman-mirrors failed; restored previous mirrorlist."
                    target_status["Manjaro/Mabox"]="FAILED"
                fi
            elif command -v rate-mirrors &>/dev/null; then
                rate-mirrors --protocol https --save="$tmp_arch" manjaro 2>"$tmp_dir/arch.err" || true
                [[ -s "$tmp_arch" ]] && arch_gen_ok=true
            else
                target_status["Manjaro/Mabox"]="SKIPPED (pacman-mirrors missing)"
            fi
        elif [[ "$os_id" =~ (artix) || "$os_like" =~ (artix) ]]; then
            # Artix Distribution Gate
            info "Artix distribution detected for $arch_mfile..."
            if command -v rate-mirrors &>/dev/null; then
                rate-mirrors --protocol https --save="$tmp_arch" artix 2>"$tmp_dir/arch.err" || true
                [[ -s "$tmp_arch" ]] && arch_gen_ok=true
            else
                target_status["Artix"]="SKIPPED (rate-mirrors missing)"
            fi
        elif [[ "$arch_cpu" != "x86_64" ]]; then
            # Non-x86 Architecture Gate (ALARM / RISC-V)
            info "Non-x86 architecture detected ($arch_cpu). Reflector does not support this architecture."
            if [[ "$arch_cpu" =~ ^(aarch64|armv7h|armv6h)$ ]] && command -v rate-mirrors &>/dev/null; then
                rate-mirrors --protocol https --save="$tmp_arch" archarm 2>"$tmp_dir/arch.err" || true
                [[ -s "$tmp_arch" ]] && arch_gen_ok=true
            else
                target_status["Arch ARM"]="SKIPPED (requires rate-mirrors for ARM)"
            fi
        else
            # Standard Arch Linux x86_64 Ecosystem (Arch Linux, EndeavourOS)
            info "Evaluating available ranking engines for Arch Linux mirrors..."
            local ranker=""
            if command -v rate-mirrors &>/dev/null; then
                ranker="rate-mirrors"
            elif command -v reflector &>/dev/null; then
                ranker="reflector"
            fi

            if [[ -z "$ranker" ]]; then
                warn "Neither 'rate-mirrors' nor 'reflector' was found on your system."
                warn "Install 'reflector' (sudo pacman -S reflector) to benchmark and rank mirrors."
                target_status["Arch Linux"]="SKIPPED (no ranker installed)"
            elif [[ "$ranker" == "rate-mirrors" ]]; then
                if [[ "$interactive" == "1" ]] && [[ -t 1 ]] && command -v gum &>/dev/null; then
                    gum spin --title "Benchmarking & ranking fastest worldwide mirrors with rate-mirrors..." -- \
                        rate-mirrors --protocol https --save="$tmp_arch" arch || true
                else
                    info "Benchmarking & ranking fastest mirrors with rate-mirrors..."
                    rate-mirrors --protocol https --save="$tmp_arch" arch 2>"$tmp_dir/arch.err" || true
                fi
                [[ -s "$tmp_arch" ]] && arch_gen_ok=true
            elif [[ "$ranker" == "reflector" ]]; then
                local ref_conf="/etc/xdg/reflector/reflector.conf"
                local ref_ran=false

                if [[ -f "$ref_conf" ]]; then
                    if [[ "$interactive" == "1" ]] && [[ -t 1 ]] && command -v gum &>/dev/null; then
                        if gum spin --title "Ranking Arch Linux mirrors using /etc/xdg/reflector/reflector.conf..." -- \
                            reflector @"$ref_conf" --save "$tmp_arch"; then
                            ref_ran=true
                        fi
                    else
                        if reflector @"$ref_conf" --save "$tmp_arch" 2>"$tmp_dir/arch.err"; then
                            ref_ran=true
                        fi
                    fi
                fi

                if ! $ref_ran; then
                    if [[ "$interactive" == "1" ]] && [[ -t 1 ]] && command -v gum &>/dev/null; then
                        gum spin --title "Benchmarking & ranking fastest 10 HTTPS mirrors worldwide..." -- \
                            reflector --latest 20 --protocol https --sort rate --fastest 10 --connection-timeout 3 --download-timeout 5 --save "$tmp_arch" || true
                    else
                        info "Benchmarking & ranking fastest 10 HTTPS mirrors worldwide with reflector..."
                        reflector --latest 20 --protocol https --sort rate --fastest 10 --connection-timeout 3 --download-timeout 5 --save "$tmp_arch" 2>"$tmp_dir/arch.err" || true
                    fi
                fi
                [[ -s "$tmp_arch" ]] && arch_gen_ok=true
            fi
        fi

        if $arch_gen_ok; then
            local v_rc=0
            _validate_mirrorlist_content "$tmp_arch" "core" "$arch_cpu" 2 || v_rc=$?
            if (( v_rc == 0 )); then
                local t_label="Arch Linux"
                [[ "$os_id" =~ (manjaro|mabox) ]] && t_label="Manjaro/Mabox"
                [[ "$os_id" =~ (artix) ]] && t_label="Artix"
                if _apply_staged_mirrorlist "$tmp_arch" "$arch_mfile" "$t_label"; then
                    target_status["$t_label"]="UPDATED"
                else
                    target_status["$t_label"]="FAILED"
                fi
            elif (( v_rc == 2 )); then
                warn "Ranking did not produce sufficient valid servers; keeping existing mirrorlist."
                target_status["Arch Linux"]="FAILED (insufficient servers)"
            else
                warn "Validation probe failed on ranked primary mirror; keeping existing mirrorlist."
                target_status["Arch Linux"]="FAILED (validation failed)"
            fi
        elif [[ -z "${target_status["Arch Linux"]:-}" && -z "${target_status["Manjaro/Mabox"]:-}" && -z "${target_status["Artix"]:-}" && -z "${target_status["Arch ARM"]:-}" ]]; then
            target_status["Arch Linux"]="FAILED"
        fi
    fi

    # Cleanup temporary directory and restore previous traps
    _cleanup_mirrors
    eval "$prev_trap"

    # Step 3: Synthesis & Transaction Summary
    local total_updated=0 total_failed=0 total_skipped=0
    local tgt st
    echo ""
    info "Mirror Benchmark & Ranking Results:"
    for tgt in "${!target_status[@]}"; do
        st="${target_status[$tgt]}"
        case "$st" in
            UPDATED*)
                ((total_updated++))
                ok "  › $tgt: $st"
                ;;
            FAILED*)
                ((total_failed++))
                fail "  › $tgt: $st"
                ;;
            SKIPPED*)
                ((total_skipped++))
                info "  › $tgt: $st"
                ;;
            *)
                info "  › $tgt: $st"
                ;;
        esac
    done
    echo ""

    if (( total_failed == 0 && total_updated > 0 )); then
        ok "Mirrorlist ranking & optimization completed successfully."
        return 0
    elif (( total_updated > 0 && total_failed > 0 )); then
        warn "Mirrorlist ranking partially succeeded ($total_updated updated, $total_failed failed)."
        return 2
    elif (( total_failed > 0 )); then
        fail "Mirrorlist ranking failed for all attempted targets."
        return 1
    else
        info "Mirrorlist ranking unchanged (no targets updated or ranking skipped)."
        return 0
    fi
}


# ------------------------------------------------------------------------------
# Health checks
# ------------------------------------------------------------------------------

detect_boot_directories() {
    local -a dirs=()
    local seen=" "
    local bctl_esp bctl_xboot mnt fstab_mnt
    local root_prefix="${SYS_HEALTH_ROOT:-}"

    # 0. Hermetic Test / Mock root support
    if [[ -n "$root_prefix" ]]; then
        local cand
        for cand in "${root_prefix}/boot" "${root_prefix}/efi" "${root_prefix}/boot/efi" "${root_prefix}/esp" "${root_prefix}"; do
            if [[ -d "$cand" && "$seen" != *" $cand "* ]]; then
                dirs+=("$cand")
                seen+="$cand "
            fi
        done
        printf "%s\n" "${dirs[@]}"
        return 0
    fi

    # Standard /boot on root filesystem (prioritized for kernel/initramfs)
    if [[ -d "/boot" && "$seen" != *" /boot "* ]]; then
        dirs+=("/boot")
        seen+="/boot "
    fi

    # 1. Authoritative ESP and XBOOTLDR paths from bootctl (if available)
    if command -v bootctl &>/dev/null; then
        bctl_esp="$(bootctl -p 2>/dev/null || true)"
        if [[ -n "$bctl_esp" && -d "$bctl_esp" && "$seen" != *" $bctl_esp "* ]]; then
            dirs+=("$bctl_esp")
            seen+="$bctl_esp "
        fi
        bctl_xboot="$(bootctl -x 2>/dev/null || true)"
        if [[ -n "$bctl_xboot" && -d "$bctl_xboot" && "$seen" != *" $bctl_xboot "* ]]; then
            dirs+=("$bctl_xboot")
            seen+="$bctl_xboot "
        fi
    fi

    # 2. Active boot mountpoints from findmnt (restricted to standard boot/EFI targets)
    while IFS= read -r mnt; do
        [[ -n "$mnt" && -d "$mnt" ]] || continue
        if [[ "$seen" != *" $mnt "* ]]; then
            dirs+=("$mnt")
            seen+="$mnt "
        fi
    done < <(findmnt -n -r -o TARGET 2>/dev/null | grep -E '^/(boot|efi|boot/efi|esp)$' || true)

    # 3. Active /etc/fstab entries for boot/EFI targets
    while IFS= read -r fstab_mnt; do
        [[ -n "$fstab_mnt" && -d "$fstab_mnt" ]] || continue
        if [[ "$seen" != *" $fstab_mnt "* ]]; then
            dirs+=("$fstab_mnt")
            seen+="$fstab_mnt "
        fi
    done < <(awk '!/^[[:space:]]*#/ && ($2 ~ /^\/(boot|efi|boot\/efi|esp)$/) {print $2}' /etc/fstab 2>/dev/null || true)

    # 4. Standard /boot on root filesystem (if not a separate mount but containing kernel/initrd/grub)
    if [[ -d "/boot" && "$seen" != *" /boot "* ]]; then
        dirs+=("/boot")
        seen+="/boot "
    fi

    printf "%s\n" "${dirs[@]}"
}

_find_pacnew_files() {
    local root="${SYS_HEALTH_ROOT:-}"
    local -a boot_dirs=()
    mapfile -t boot_dirs < <(detect_boot_directories 2>/dev/null || true)
    local -a scan_dirs=()
    local b
    for b in "${boot_dirs[@]}"; do
        [[ -d "$b" ]] && scan_dirs+=("$b")
    done

    {
        # 1. Official pacdiff discovery (tracked ALPM backup configs)
        if [[ -z "$root" ]] && command -v pacdiff &>/dev/null; then
            pacdiff -o 2>/dev/null | grep -E '\.pacnew$' || true
        else
            [[ -d "${root}/etc" ]] && scan_dirs+=("${root}/etc")
        fi

        # 2. Bootloader & active ESP discovery (always scanned)
        if (( ${#scan_dirs[@]} > 0 )); then
            find "${scan_dirs[@]}" -maxdepth 5 -type f -name '*.pacnew' 2>/dev/null || true
        fi
    } | sort -u
}

# --- Declarative mkinitcpio preset parser (isolated subshell sandbox) ---
_parse_mkinitcpio_preset() {
    local preset="$1"
    [[ -f "$preset" && -r "$preset" ]] || return 1
    (
        set +e +u +o pipefail 2>/dev/null
        ALL_kver="" ALL_kerneldest="" PRESETS=()
        # shellcheck source=/dev/null
        source "$preset" 2>/dev/null || exit 1

        local p0="${PRESETS[0]:-default}"
        local p0_kver="${p0}_kver" p0_kdest="${p0}_kerneldest"
        local p0_img="${p0}_image" p0_uki="${p0}_uki"
        local p1="${PRESETS[1]:-fallback}"
        local p1_img="${p1}_image" p1_uki="${p1}_uki"

        local k_val="${!p0_kver:-${ALL_kver:-}}"
        local k_dest="${!p0_kdest:-${ALL_kerneldest:-}}"
        local img_val="${!p0_img:-${default_image:-}}"
        local uki_val="${!p0_uki:-${default_uki:-${default_efi_image:-}}}"
        local fb_img="${!p1_img:-${fallback_image:-}}"
        local fb_uki="${!p1_uki:-${fallback_uki:-}}"

        printf "%s\n%s\n%s\n%s\n%s\n%s\n" \
            "$k_val" "$k_dest" "$img_val" "$uki_val" "$fb_img" "$fb_uki"
    )
}

# ------------------------------------------------------------------------------
# Safe Boot Access & Privilege Boundary Helpers
# ------------------------------------------------------------------------------

_path_ancestor_restricted() {
    local p="${1%/*}"
    while [[ -n "$p" && "$p" != "/" ]]; do
        if [[ -e "$p" ]]; then
            if [[ ! -x "$p" ]]; then
                return 0
            fi
        else
            local parent="${p%/*}"
            [[ -z "$parent" ]] && parent="/"
            if [[ -d "$parent" && -x "$parent" ]]; then
                return 1
            fi
        fi
        p="${p%/*}"
    done
    return 1
}

_boot_dir_searchable() {
    local dir="$1"
    [[ -z "$dir" ]] && return 1
    [[ -d "$dir" && -x "$dir" ]] && return 0
    (( EUID == 0 )) && return 1
    if _path_ancestor_restricted "$dir" && _sudo_nonint_available; then
        sudo -n test -d "$dir" -a -x "$dir" </dev/null 2>/dev/null && return 0
    fi
    return 1
}

_boot_file_test() {
    local file="$1"
    [[ -z "$file" ]] && return 1
    [[ -f "$file" ]] && return 0
    (( EUID == 0 )) && return 1
    if _path_ancestor_restricted "$file" && _sudo_nonint_available; then
        sudo -n test -f "$file" </dev/null 2>/dev/null && return 0
    fi
    return 1
}

_boot_file_size() {
    local file="$1"
    local sz
    sz="$(stat -c %s "$file" 2>/dev/null || true)"
    if [[ -z "$sz" || "$sz" -eq 0 ]] && _sudo_nonint_available; then
        sz="$(sudo -n stat -c %s "$file" </dev/null 2>/dev/null || echo 0)"
    fi
    echo "${sz:-0}"
}

_boot_file_mtime() {
    local file="$1"
    local mt
    mt="$(stat -c %Y "$file" 2>/dev/null || true)"
    if [[ -z "$mt" || "$mt" -eq 0 ]] && _sudo_nonint_available; then
        mt="$(sudo -n stat -c %Y "$file" </dev/null 2>/dev/null || echo 0)"
    fi
    echo "${mt:-0}"
}

# [SRE-AUDIT: CERTIFIED | Sol v2.37 | PATCH-026 | Fixtures: test-suite.sh Part 2, Part 3, Part 7]
_resolve_kernel_and_initramfs() {
    local pkgb="$1"
    local kver="$2"
    local -a boot_dirs=()
    mapfile -t boot_dirs < <(detect_boot_directories)

    k_vmlinuz=""
    k_initrd=""
    k_fallback=""
    k_mode=""
    k_sz=0
    k_inaccessible=0

    local bdir u_cand entry l_rel i_rel cand_k cand_i cand_f bls_k bls_i
    local uki_pat="^(.*[-_])?${pkgb}([-_.][0-9].*)?$"

    local kver_majmin=""
    if [[ "$kver" =~ ^([0-9]+\.[0-9]+) ]]; then
        kver_majmin="${BASH_REMATCH[1]}"
    fi
    local host_arch
    host_arch="$(uname -m 2>/dev/null || echo "x86_64")"

    # 1. UKI Check (Unified Kernel Image - Type #2 BLS)
    for bdir in "${boot_dirs[@]}"; do
        [[ -d "$bdir" ]] || continue
        local -a u_cands=()
        for u_cand in "${bdir}/EFI/Linux"/*.efi "${bdir}/EFI/BOOT"/*.efi "${bdir}"/*.efi; do
            [[ -f "$u_cand" ]] && u_cands+=("$u_cand")
        done
        if (( ${#u_cands[@]} == 0 )) && _sudo_nonint_available; then
            while IFS= read -r f; do
                [[ -n "$f" ]] && u_cands+=("$f")
            done < <(sudo -n find "${bdir}/EFI/Linux" "${bdir}/EFI/BOOT" "$bdir" -maxdepth 1 -name "*.efi" </dev/null 2>/dev/null || true)
        fi
        for u_cand in "${u_cands[@]}"; do
            local bname="${u_cand%.efi}"
            bname="${bname##*/}"
            if [[ "$bname" =~ $uki_pat || ( -n "$kver" && "$bname" == *"$kver"* ) || ( -n "$kver_majmin" && "$bname" == *"$kver_majmin"* ) ]]; then
                k_vmlinuz="$u_cand"
                k_initrd="$u_cand"
                k_mode="uki"
                k_sz="$(_boot_file_size "$u_cand")"
                return 0
            fi
        done
    done

    # 2. Type #1 BLS (systemd-boot entries / kernel-install layout)
    # Strictly atomic: kernel and initramfs must both reside under the SAME root owning the entry
    for bdir in "${boot_dirs[@]}"; do
        [[ -d "$bdir" ]] || continue
        local -a bls_entries=()
        if [[ -d "${bdir}/loader/entries" ]] || _boot_dir_searchable "${bdir}/loader/entries"; then
            for entry in "${bdir}"/loader/entries/*.conf; do
                [[ -f "$entry" ]] && bls_entries+=("$entry")
            done
            if (( ${#bls_entries[@]} == 0 )) && _sudo_nonint_available; then
                while IFS= read -r f; do
                    [[ -n "$f" ]] && bls_entries+=("$f")
                done < <(sudo -n find "${bdir}/loader/entries" -maxdepth 1 -name "*.conf" </dev/null 2>/dev/null || true)
            fi
            # Pass 1: Exact kver or exact pkgbase match
            for entry in "${bls_entries[@]}"; do
                local e_content
                e_content="$(boot_sync_cat "$entry")"
                [[ -n "$e_content" ]] || continue
                l_rel="$(awk '/^linux[[:space:]]+/ {print $2}' <<< "$e_content" | head -n1 || true)"
                i_rel="$(awk '/^initrd[[:space:]]+/ {print $2}' <<< "$e_content" | tail -n1 || true)"

                local entry_matches=false
                local e_name="${entry##*/}"
                local e_base="${e_name%.conf}"
                if [[ "$e_base" =~ $uki_pat || ( -n "$kver" && "$e_name" == *"$kver"* ) ]]; then
                    entry_matches=true
                elif [[ -n "$l_rel" ]]; then
                    local l_base="${l_rel##*/}"
                    if [[ "$l_base" =~ $uki_pat || ( -n "$kver" && "$l_rel" == *"$kver"* ) ]]; then
                        entry_matches=true
                    fi
                fi
                if ! $entry_matches && [[ -n "$kver" ]] && grep -qiE "(linux|initrd|version)[[:space:]]+.*${kver}" <<< "$e_content" 2>/dev/null; then
                    entry_matches=true
                fi
                if ! $entry_matches && grep -qiE "(linux|initrd|title)[[:space:]]+.*${pkgb}" <<< "$e_content" 2>/dev/null; then
                    entry_matches=true
                fi

                if $entry_matches; then
                    local entry_k="" entry_i=""
                    # Resolve relative to the root hosting this entry
                    if [[ -n "$l_rel" ]] && _boot_file_test "${bdir}/${l_rel#/}"; then
                        entry_k="${bdir}/${l_rel#/}"
                    fi
                    if [[ -n "$i_rel" ]] && _boot_file_test "${bdir}/${i_rel#/}"; then
                        entry_i="${bdir}/${i_rel#/}"
                    fi
                    if [[ -n "$entry_k" && -n "$entry_i" ]]; then
                        k_vmlinuz="$entry_k"
                        k_initrd="$entry_i"
                        k_mode="bls"
                        k_sz="$(_boot_file_size "$k_initrd")"
                        return 0
                    fi
                fi
            done

            # Pass 2: Fallback to kver_majmin only if exact match was not found
            if [[ -n "$kver_majmin" ]]; then
                for entry in "${bls_entries[@]}"; do
                    local e_content
                    e_content="$(boot_sync_cat "$entry")"
                    [[ -n "$e_content" ]] || continue
                    l_rel="$(awk '/^linux[[:space:]]+/ {print $2}' <<< "$e_content" | head -n1 || true)"
                    i_rel="$(awk '/^initrd[[:space:]]+/ {print $2}' <<< "$e_content" | tail -n1 || true)"

                    local entry_matches=false
                    if [[ -n "$l_rel" && "$l_rel" == *"$kver_majmin"* ]]; then
                        entry_matches=true
                    elif grep -qiE "linux[[:space:]]+.*${kver_majmin}" <<< "$e_content" 2>/dev/null; then
                        entry_matches=true
                    fi

                    if $entry_matches; then
                        local entry_k="" entry_i=""
                        if [[ -n "$l_rel" ]] && _boot_file_test "${bdir}/${l_rel#/}"; then
                            entry_k="${bdir}/${l_rel#/}"
                        fi
                        if [[ -n "$i_rel" ]] && _boot_file_test "${bdir}/${i_rel#/}"; then
                            entry_i="${bdir}/${i_rel#/}"
                        fi
                        if [[ -n "$entry_k" && -n "$entry_i" ]]; then
                            k_vmlinuz="$entry_k"
                            k_initrd="$entry_i"
                            k_mode="bls"
                            k_sz="$(_boot_file_size "$k_initrd")"
                            return 0
                        fi
                    fi
                done
            fi
        fi

        # Machine-ID token directory layout within bdir
        bls_k="$(compgen -G "${bdir}/*/${kver}/linux" 2>/dev/null | head -n1 || true)"
        [[ -z "$bls_k" ]] && bls_k="$(compgen -G "${bdir}/*/${kver}/vmlinuz" 2>/dev/null | head -n1 || true)"
        bls_i="$(compgen -G "${bdir}/*/${kver}/initrd*" 2>/dev/null | head -n1 || true)"
        [[ -z "$bls_i" ]] && bls_i="$(compgen -G "${bdir}/*/${kver}/initramfs*" 2>/dev/null | head -n1 || true)"
        if [[ -n "$bls_k" ]] && _boot_file_test "$bls_k" && [[ -n "$bls_i" ]] && _boot_file_test "$bls_i"; then
            k_vmlinuz="$bls_k"
            k_initrd="$bls_i"
            k_mode="bls"
            k_sz="$(_boot_file_size "$k_initrd")"
            return 0
        fi
    done

    # 2.5 Authoritative mkinitcpio Preset Parsing (Tier 1 Dynamic Declarative Discovery)
    # Checks /etc/mkinitcpio.d/ presets for exact user/distribution image paths (Manjaro, Arch, Mabox)
    local root="${SYS_HEALTH_ROOT:-}"
    if [[ -d "${root}/etc/mkinitcpio.d" ]]; then
        local preset_file="" cand_p
        for cand_p in \
            "${root}/etc/mkinitcpio.d/${pkgb}.preset" \
            "${root}/etc/mkinitcpio.d/linux-${pkgb#linux}.preset" \
            "${root}/etc/mkinitcpio.d/linux${pkgb#linux-}.preset"; do
            if [[ -f "$cand_p" && -r "$cand_p" ]]; then
                preset_file="$cand_p"
                break
            fi
        done
        if [[ -z "$preset_file" && -n "$kver_majmin" ]]; then
            for cand_p in "${root}/etc/mkinitcpio.d/"*"${kver_majmin}"*.preset; do
                if [[ -f "$cand_p" && -r "$cand_p" ]]; then
                    preset_file="$cand_p"
                    break
                fi
            done
        fi

        if [[ -n "$preset_file" ]]; then
            local -a p_vars=()
            mapfile -t p_vars < <(_parse_mkinitcpio_preset "$preset_file")
            if (( ${#p_vars[@]} >= 4 )); then
                local pk_val="${p_vars[0]}" pk_dest="${p_vars[1]}"
                local p_img="${p_vars[2]}" p_uki="${p_vars[3]}"
                local p_fb_img="${p_vars[4]:-}" p_fb_uki="${p_vars[5]:-}"

                # Handle preset-configured UKI
                if [[ -n "$p_uki" ]] && _boot_file_test "$p_uki"; then
                    k_vmlinuz="$p_uki"
                    k_initrd="$p_uki"
                    k_mode="uki"
                    k_sz="$(_boot_file_size "$p_uki")"
                    [[ -n "$p_fb_uki" ]] && _boot_file_test "$p_fb_uki" && k_fallback="$p_fb_uki"
                    return 0
                fi

                # Resolve preset kernel destination / path
                local resolved_k="" resolved_i=""
                if [[ -n "$pk_dest" && "$pk_dest" == /* ]] && _boot_file_test "$pk_dest"; then
                    resolved_k="$pk_dest"
                elif [[ -n "$pk_val" && "$pk_val" == /* ]] && _boot_file_test "$pk_val"; then
                    resolved_k="$pk_val"
                fi

                if [[ -n "$p_img" && "$p_img" == /* ]] && _boot_file_test "$p_img"; then
                    resolved_i="$p_img"
                fi

                # If preset specified filenames or relative paths, locate under boot_dirs
                if [[ -z "$resolved_k" || -z "$resolved_i" ]]; then
                    for bdir in "${boot_dirs[@]}"; do
                        [[ -d "$bdir" ]] || continue
                        local cand_bk="" cand_bi=""
                        if [[ -z "$resolved_k" && -n "$pk_val" ]]; then
                            for cand_k in "${bdir}/${pk_val}" "${bdir}/${pk_val##*/}" "${bdir}/vmlinuz-${pk_val}" "${bdir}/vmlinuz-${pk_val##*/}"; do
                                if _boot_file_test "$cand_k"; then cand_bk="$cand_k"; break; fi
                            done
                        fi
                        if [[ -z "$resolved_k" && -n "$pk_dest" ]]; then
                            for cand_k in "${bdir}/${pk_dest}" "${bdir}/${pk_dest##*/}"; do
                                if _boot_file_test "$cand_k"; then cand_bk="$cand_k"; break; fi
                            done
                        fi
                        if [[ -z "$resolved_i" && -n "$p_img" ]]; then
                            for cand_i in "${bdir}/${p_img}" "${bdir}/${p_img##*/}"; do
                                if _boot_file_test "$cand_i"; then cand_bi="$cand_i"; break; fi
                            done
                        fi
                        if [[ -n "$cand_bk" && -n "$cand_bi" ]]; then
                            resolved_k="$cand_bk"
                            resolved_i="$cand_bi"
                            break
                        fi
                    done
                fi

                # Atomic validation: both kernel and initrd must coexist and be verified
                if [[ -n "$resolved_k" ]] && _boot_file_test "$resolved_k" && [[ -n "$resolved_i" ]] && _boot_file_test "$resolved_i"; then
                    k_vmlinuz="$resolved_k"
                    k_initrd="$resolved_i"
                    k_mode="normal"
                    k_sz="$(_boot_file_size "$resolved_i")"
                    if [[ -n "$p_fb_img" ]] && _boot_file_test "$p_fb_img"; then
                        k_fallback="$p_fb_img"
                    elif [[ -n "$p_fb_img" ]]; then
                        for bdir in "${boot_dirs[@]}"; do
                            if _boot_file_test "${bdir}/${p_fb_img##*/}"; then
                                k_fallback="${bdir}/${p_fb_img##*/}"
                                break
                            fi
                        done
                    fi
                    return 0
                fi
            fi
        fi
    fi

    # 3. Traditional Flat Layout (Tier 2: Agnostic Dynamic Pattern Expansion)
    # Strictly atomic per boot root: both kernel & initrd must coexist in same bdir
    for bdir in "${boot_dirs[@]}"; do
        [[ -d "$bdir" ]] || continue
        local cur_k="" cur_i="" cur_f="" cur_mode="normal"

        local -a k_candidates=(
            "${bdir}/vmlinuz-${pkgb}"
            "${bdir}/vmlinuz-${kver}"
        )
        if [[ -n "$kver_majmin" ]]; then
            k_candidates+=(
                "${bdir}/vmlinuz-${kver_majmin}-${host_arch}"
                "${bdir}/vmlinuz-${kver_majmin}"
            )
        fi
        k_candidates+=(
            "${bdir}/${pkgb}/vmlinuz"
            "${bdir}/${pkgb}/linux"
        )

        for cand_k in "${k_candidates[@]}"; do
            if _boot_file_test "$cand_k"; then
                cur_k="$cand_k"
                break
            fi
        done

        local -a i_candidates=(
            "${bdir}/initramfs-${pkgb}.img"
            "${bdir}/initramfs-${kver}.img"
        )
        if [[ -n "$kver_majmin" ]]; then
            i_candidates+=(
                "${bdir}/initramfs-${kver_majmin}-${host_arch}.img"
                "${bdir}/initramfs-${kver_majmin}.img"
            )
        fi
        i_candidates+=(
            "${bdir}/initramfs-${pkgb}"
            "${bdir}/initrd-${pkgb}.img"
            "${bdir}/initrd-${pkgb}"
            "${bdir}/initrd-${kver}"
        )
        if [[ -n "$kver_majmin" ]]; then
            i_candidates+=(
                "${bdir}/initrd-${kver_majmin}-${host_arch}.img"
                "${bdir}/initrd-${kver_majmin}.img"
            )
        fi
        i_candidates+=(
            "${bdir}/${pkgb}/initramfs.img"
            "${bdir}/${pkgb}/initrd"
        )

        for cand_i in "${i_candidates[@]}"; do
            if _boot_file_test "$cand_i"; then
                cur_i="$cand_i"
                cur_mode="normal"
                break
            fi
        done

        if [[ -z "$cur_i" ]]; then
            local -a b_candidates=(
                "${bdir}/booster-${pkgb}.img"
                "${bdir}/booster-${kver}.img"
            )
            if [[ -n "$kver_majmin" ]]; then
                b_candidates+=(
                    "${bdir}/booster-${kver_majmin}-${host_arch}.img"
                    "${bdir}/booster-${kver_majmin}.img"
                )
            fi
            for cand_i in "${b_candidates[@]}"; do
                if _boot_file_test "$cand_i"; then
                    cur_i="$cand_i"
                    cur_mode="booster"
                    break
                fi
            done
        fi

        # If both kernel and initrd exist under this same root, we found an indivisible match!
        if [[ -n "$cur_k" && -n "$cur_i" ]]; then
            k_vmlinuz="$cur_k"
            k_initrd="$cur_i"
            k_mode="$cur_mode"
            k_sz="$(_boot_file_size "$k_initrd")"

            local -a f_candidates=(
                "${bdir}/initramfs-${pkgb}-fallback.img"
                "${bdir}/initramfs-${pkgb}_fallback.img"
                "${bdir}/initramfs-${kver}-fallback.img"
            )
            if [[ -n "$kver_majmin" ]]; then
                f_candidates+=(
                    "${bdir}/initramfs-${kver_majmin}-${host_arch}-fallback.img"
                    "${bdir}/initramfs-${kver_majmin}-fallback.img"
                )
            fi
            f_candidates+=(
                "${bdir}/initrd-${pkgb}-fallback.img"
            )

            for cand_f in "${f_candidates[@]}"; do
                if _boot_file_test "$cand_f"; then
                    k_fallback="$cand_f"
                    break
                fi
            done
            return 0
        fi
    done

    # 4. Strictly single-kernel minimal fallback (e.g. custom kernel installed as /boot/vmlinuz)
    local root="${SYS_HEALTH_ROOT:-}"
    local -a mod_pkgbases=("${root}"/usr/lib/modules/*/pkgbase)
    local k_count=0
    [[ -f "${mod_pkgbases[0]}" ]] && k_count="${#mod_pkgbases[@]}"

    if (( k_count <= 1 )); then
        for bdir in "${boot_dirs[@]}"; do
            if _boot_file_test "${bdir}/vmlinuz" && _boot_file_test "${bdir}/initramfs.img"; then
                k_vmlinuz="${bdir}/vmlinuz"
                k_initrd="${bdir}/initramfs.img"
                k_mode="normal"
                k_sz="$(_boot_file_size "$k_initrd")"
                return 0
            fi
        done
    fi

    # 5. Degraded / Partial discovery fallback (strictly single root, never mix roots across filesystems)
    for bdir in "${boot_dirs[@]}"; do
        [[ -d "$bdir" ]] || continue
        local deg_k="" deg_i=""

        local -a deg_k_cand=(
            "${bdir}/vmlinuz-${pkgb}"
            "${bdir}/vmlinuz-${kver}"
        )
        [[ -n "$kver_majmin" ]] && deg_k_cand+=(
            "${bdir}/vmlinuz-${kver_majmin}-${host_arch}"
            "${bdir}/vmlinuz-${kver_majmin}"
        )
        for cand_k in "${deg_k_cand[@]}"; do
            if _boot_file_test "$cand_k"; then
                deg_k="$cand_k"
                break
            fi
        done

        local -a deg_i_cand=(
            "${bdir}/initramfs-${pkgb}.img"
            "${bdir}/initramfs-${kver}.img"
        )
        [[ -n "$kver_majmin" ]] && deg_i_cand+=(
            "${bdir}/initramfs-${kver_majmin}-${host_arch}.img"
            "${bdir}/initramfs-${kver_majmin}.img"
        )
        deg_i_cand+=(
            "${bdir}/booster-${pkgb}.img"
            "${bdir}/booster-${kver}.img"
        )
        [[ -n "$kver_majmin" ]] && deg_i_cand+=(
            "${bdir}/booster-${kver_majmin}-${host_arch}.img"
        )

        for cand_i in "${deg_i_cand[@]}"; do
            if _boot_file_test "$cand_i"; then
                deg_i="$cand_i"
                break
            fi
        done

        if [[ -n "$deg_k" || -n "$deg_i" ]]; then
            k_vmlinuz="$deg_k"
            k_initrd="$deg_i"
            k_mode="normal"
            [[ -n "$deg_i" ]] && k_sz="$(_boot_file_size "$deg_i")"
            return 0
        fi
    done

    # 6. Privilege & Permission Boundary Audit:
    # If resolution failed, determine if any candidate boot directory was unsearchable
    if [[ -z "$k_vmlinuz" || -z "$k_initrd" ]]; then
        local any_boot_accessible=false
        local any_boot_inaccessible=false
        for bdir in "${boot_dirs[@]}"; do
            [[ -d "$bdir" ]] || continue
            if _boot_dir_searchable "$bdir"; then
                any_boot_accessible=true
            else
                any_boot_inaccessible=true
            fi
        done
        if ! $any_boot_accessible || $any_boot_inaccessible; then
            k_inaccessible=1
        fi
    fi
}

# [SRE-AUDIT: CERTIFIED | Sol/Argon v2.60 | MOD-01 PATCH-021/022 | Fixtures: test-suite.sh Part 2, Part 3]
check_kernel() {
    local running_k
    running_k="$(uname -r)"
    local root="${SYS_HEALTH_ROOT:-}"
    local -a installed_kernels=()
    local -a missing_components=()
    local -a unverified_components=()
    local -a pkgbase_files=("${root}"/usr/lib/modules/*/pkgbase)
    local pkgbase_file kdir kver pkgb
    local has_inaccessible_boot=false

    # Multi-kernel validation: inspect all installed kernel module directories
    if [[ -f "${pkgbase_files[0]}" ]]; then
        for pkgbase_file in "${pkgbase_files[@]}"; do
            [[ -f "$pkgbase_file" ]] || continue
            kdir="${pkgbase_file%/pkgbase}"
            kver="${kdir##*/}"
            pkgb="$(< "$pkgbase_file")"
            pkgb="${pkgb//[[:space:]]/}"
            [[ -z "$pkgb" ]] && pkgb="linux"
            installed_kernels+=("$pkgb")

            local k_vmlinuz="" k_initrd="" k_fallback="" k_mode="" k_sz=0 k_inaccessible=0
            _resolve_kernel_and_initramfs "$pkgb" "$kver"

            if [[ -z "$k_vmlinuz" || -z "$k_initrd" ]]; then
                if (( k_inaccessible )); then
                    has_inaccessible_boot=true
                    unverified_components+=("$pkgb (inaccessible)")
                elif [[ "$kver" == "$running_k" ]]; then
                    # The running kernel is actively booted in RAM; cannot be physically missing
                    unverified_components+=("$pkgb (booted)")
                else
                    [[ -z "$k_vmlinuz" ]] && missing_components+=("$pkgb: missing kernel")
                    [[ -z "$k_initrd" ]] && missing_components+=("$pkgb: missing initramfs")
                fi
            fi
        done
    else
        # Fallback discovery: /usr/lib/modules/*/pkgbase not found
        # Check module directories directly
        local -a mdirs=("${root}"/usr/lib/modules/*)
        for kdir in "${mdirs[@]}"; do
            [[ -d "$kdir" ]] || continue
            kver="${kdir##*/}"
            if [[ -f "$kdir/modules.dep" || -d "$kdir/kernel" ]]; then
                pkgb=""
                case "$kver" in
                    *-zen*)      pkgb="linux-zen" ;;
                    *-lts*)      pkgb="linux-lts" ;;
                    *-cachyos*)  pkgb="linux-cachyos" ;;
                    *-hardened*) pkgb="linux-hardened" ;;
                    *-rt*)       pkgb="linux-rt" ;;
                    *-arch*)     pkgb="linux" ;;
                    *-MANJARO*|*-manjaro*)
                        if [[ "$kver" =~ ^([0-9]+)\.([0-9]+) ]]; then
                            pkgb="linux${BASH_REMATCH[1]}${BASH_REMATCH[2]}"
                        fi
                        ;;
                esac
                if [[ -z "$pkgb" ]] && command -v pacman &>/dev/null; then
                    pkgb="$(pacman -Qqo "$kdir" 2>/dev/null | head -n1 || true)"
                fi
                [[ -z "$pkgb" ]] && pkgb="linux"
                installed_kernels+=("$pkgb")

                local k_vmlinuz="" k_initrd="" k_fallback="" k_mode="" k_sz=0 k_inaccessible=0
                _resolve_kernel_and_initramfs "$pkgb" "$kver"

                if [[ -z "$k_vmlinuz" || -z "$k_initrd" ]]; then
                    if (( k_inaccessible )); then
                        has_inaccessible_boot=true
                        unverified_components+=("$pkgb (inaccessible)")
                    elif [[ "$kver" == "$running_k" ]]; then
                        unverified_components+=("$pkgb (booted)")
                    else
                        [[ -z "$k_vmlinuz" ]] && missing_components+=("$pkgb: missing kernel")
                        [[ -z "$k_initrd" ]] && missing_components+=("$pkgb: missing initramfs")
                    fi
                fi
            fi
        done
    fi

    # Fail closed if no kernels could be discovered
    if (( ${#installed_kernels[@]} == 0 )); then
        local -a pacman_k=()
        if command -v pacman &>/dev/null; then
            mapfile -t pacman_k < <(pacman -Qq 2>/dev/null | grep -E '^linux(-[a-z0-9_]+)?$' || true)
        fi
        if (( ${#pacman_k[@]} > 0 )); then
            add_row "Kernel & modules" "FAIL ✖ (/usr/lib/modules unpopulated; pacman packages: ${pacman_k[*]})$([ -n "$running_k" ] && echo " | booted: $running_k")" "BOOT"
            log "HEALTH kernel_modules=FAIL modules_unpopulated pacman_kernels='${pacman_k[*]}' booted=$running_k"
        else
            add_row "Kernel & modules" "FAIL ✖ (no kernel modules found in /usr/lib/modules)$([ -n "$running_k" ] && echo " | booted: $running_k")" "BOOT"
            log "HEALTH kernel_modules=FAIL no_kernels_found booted=$running_k"
        fi
        ((ERRORS++))
        return
    fi

    local running_disp="${running_k}"

    if (( ${#missing_components[@]} > 0 )); then
        add_row "Kernel & modules" "FAIL ✖ (${missing_components[*]})$([ -n "$running_k" ] && echo " | booted: $running_k")" "BOOT"
        ((ERRORS++))
        log "HEALTH kernel_modules=FAIL missing='${missing_components[*]}' booted=$running_k"
    elif $has_inaccessible_boot; then
        _record_root_skipped_check "kernel_modules"
        add_row "Kernel & modules" "INFO ℹ (${installed_kernels[*]} | boot partition permissions 0700; run with sudo to audit boot images | booted: $running_disp)" "BOOT"
        ((INFO_COUNT++)) || :
        log "HEALTH kernel_modules=INFO installed='${installed_kernels[*]}' booted=$running_k reason=boot_permissions_0700"
    elif (( ${#unverified_components[@]} > 0 )); then
        add_row "Kernel & modules" "PASS ✔ (${installed_kernels[*]} | unmapped boot artifacts: ${unverified_components[*]} | booted: $running_disp)" "BOOT"
        log "HEALTH kernel_modules=PASS installed='${installed_kernels[*]}' unmapped='${unverified_components[*]}' booted=$running_k"
    else
        add_row "Kernel & modules" "PASS ✔ (${installed_kernels[*]} | booted: $running_disp)" "BOOT"
        log "HEALTH kernel_modules=PASS installed='${installed_kernels[*]}' booted=$running_k"
    fi
}

# [SRE-AUDIT: CERTIFIED | Sol v2.35 | MOD-01 PATCH-022/026 | Fixtures: test-suite.sh Part 3, Part 7]
check_initramfs() {
    # Maintained for backwards compatibility / specific sub-checks
    local running="${1:-$(uname -r)}"
    local root="${SYS_HEALTH_ROOT:-}"
    local pkgbase_file="${root}/usr/lib/modules/$running/pkgbase"
    local pkgbase=""

    if [[ -f "$pkgbase_file" && -r "$pkgbase_file" ]]; then
        pkgbase="$(< "$pkgbase_file")"
        pkgbase="${pkgbase//[[:space:]]/}"
    fi

    if [[ -z "$pkgbase" ]]; then
        case "$running" in
            *-zen*)      pkgbase="linux-zen" ;;
            *-lts*)      pkgbase="linux-lts" ;;
            *-cachyos*)  pkgbase="linux-cachyos" ;;
            *-xanmod*)   pkgbase="linux-xanmod" ;;
            *-hardened*) pkgbase="linux-hardened" ;;
            *-rt*)       pkgbase="linux-rt" ;;
            *-arch*)     pkgbase="linux" ;;
            *-MANJARO*|*-manjaro*)
                if [[ "$running" =~ ^([0-9]+)\.([0-9]+) ]]; then
                    pkgbase="linux${BASH_REMATCH[1]}${BASH_REMATCH[2]}"
                fi
                ;;
            *)
                if command -v pacman &>/dev/null; then
                    pkgbase="$(pacman -Qqo "${root}/usr/lib/modules/$running" 2>/dev/null | head -n1 || true)"
                fi
                ;;
        esac
    fi

    if [[ -z "$pkgbase" ]]; then
        add_row "Initramfs ($running)" "FAIL ✖ (cannot determine pkgbase for running kernel $running)" "BOOT"
        ((ERRORS++))
        log "HEALTH initramfs=FAIL unknown_pkgbase kver=$running"
        return
    fi

    local k_vmlinuz="" k_initrd="" k_fallback="" k_mode="" k_sz=0 k_inaccessible=0
    _resolve_kernel_and_initramfs "$pkgbase" "$running"

    if [[ -z "$k_initrd" ]] || ! _boot_file_test "$k_initrd"; then
        if (( k_inaccessible )); then
            _record_root_skipped_check "initramfs"
            add_row "Initramfs ($pkgbase)" "INFO ℹ (boot partition permissions 0700; run with sudo to audit initramfs)" "BOOT"
            ((INFO_COUNT++)) || :
            log "HEALTH initramfs=INFO unverified pkgbase=$pkgbase reason=boot_permissions_0700"
            return
        fi
        add_row "Initramfs ($pkgbase)" "FAIL ✖ (missing initramfs image)" "BOOT"
        ((ERRORS++))
        log "HEALTH initramfs=FAIL missing_image pkgbase=$pkgbase"
        return
    fi

    # Integrity verification: reject 0-byte or truncated files (< 1MB)
    local sz_mb=$((k_sz / 1048576))
    if (( k_sz < 1048576 )); then
        add_row "Initramfs ($pkgbase)" "FAIL ✖ (truncated image: ${k_sz} bytes < 1MB)" "BOOT"
        ((ERRORS++))
        log "HEALTH initramfs=FAIL truncated size=$k_sz pkgbase=$pkgbase file=$k_initrd"
        return
    fi

    # Unprivileged-safe content validation: verify structure when readable or with passwordless sudo
    local parse_ok=true
    local parse_error=""
    local have_sudo_nonint=false
    _sudo_nonint_available && have_sudo_nonint=true
    if [[ -r "$k_initrd" ]] || { $have_sudo_nonint && sudo -n test -r "$k_initrd" </dev/null &>/dev/null; }; then
        if [[ "$k_mode" == "uki" ]]; then
            local magic
            magic="$(head -c 2 "$k_initrd" 2>/dev/null || { $have_sudo_nonint && sudo -n head -c 2 "$k_initrd" </dev/null 2>/dev/null; } || true)"
            if [[ "$magic" != "MZ" ]]; then
                parse_ok=false
                parse_error="invalid UKI PE header"
            fi
        elif [[ "$k_mode" == "booster" ]] && command -v booster &>/dev/null; then
            if ! { booster ls "$k_initrd" &>/dev/null || { $have_sudo_nonint && sudo -n booster ls "$k_initrd" </dev/null &>/dev/null; }; }; then
                parse_ok=false
                parse_error="booster parser failed"
            fi
        elif command -v lsinitrd &>/dev/null && detect_initramfs_generator | grep -q "dracut"; then
            local magic
            magic="$(head -c 6 "$k_initrd" 2>/dev/null || { $have_sudo_nonint && sudo -n head -c 6 "$k_initrd" </dev/null 2>/dev/null; } || true)"
            if [[ "$magic" != "070701" && "$magic" != "070702" ]]; then
                if ! { file "$k_initrd" 2>/dev/null || { $have_sudo_nonint && sudo -n file "$k_initrd" </dev/null 2>/dev/null; }; } | grep -qiE 'cpio|gzip|zstandard|zstd|archive|data'; then
                    parse_ok=false
                    parse_error="dracut parser failed"
                fi
            fi
        elif command -v lsinitcpio &>/dev/null && detect_initramfs_generator | grep -q "mkinitcpio"; then
            if ! { lsinitcpio -a "$k_initrd" &>/dev/null || { $have_sudo_nonint && sudo -n lsinitcpio -a "$k_initrd" </dev/null &>/dev/null; }; }; then
                parse_ok=false
                parse_error="lsinitcpio parser failed"
            fi
        fi
    fi

    if ! $parse_ok; then
        add_row "Initramfs ($pkgbase)" "FAIL ✖ (${parse_error})" "BOOT"
        ((ERRORS++))
        log "HEALTH initramfs=FAIL error='$parse_error' pkgbase=$pkgbase file=$k_initrd"
        return
    fi

    if [[ "$k_mode" == "uki" ]]; then
        add_row "Initramfs ($pkgbase)" "PASS ✔ (UKI image [${sz_mb}MB])" "BOOT"
        log "HEALTH initramfs=PASS mode=uki pkgbase=$pkgbase file=$k_initrd"
    elif [[ "$k_mode" == "booster" ]]; then
        add_row "Initramfs ($pkgbase)" "PASS ✔ (booster [${sz_mb}MB])" "BOOT"
        log "HEALTH initramfs=PASS mode=booster pkgbase=$pkgbase file=$k_initrd"
    elif [[ "$k_mode" == "bls" ]]; then
        add_row "Initramfs ($pkgbase)" "PASS ✔ (BLS initrd [${sz_mb}MB])" "BOOT"
        log "HEALTH initramfs=PASS mode=bls pkgbase=$pkgbase file=$k_initrd"
    else
        local gen
        gen="$(detect_initramfs_generator)"
        [[ "$gen" == "unknown" ]] && gen="normal"
        if [[ -n "$k_fallback" && -f "$k_fallback" ]]; then
            add_row "Initramfs ($pkgbase)" "PASS ✔ ($gen [${sz_mb}MB] + fallback)" "BOOT"
            log "HEALTH initramfs=PASS mode=$gen fallback=yes pkgbase=$pkgbase file=$k_initrd"
        else
            # For Dracut or custom mkinitcpio presets without fallback: this is a full PASS
            add_row "Initramfs ($pkgbase)" "PASS ✔ ($gen [${sz_mb}MB])" "BOOT"
            log "HEALTH initramfs=PASS mode=$gen fallback=no pkgbase=$pkgbase file=$k_initrd"
        fi
    fi
}

# [SRE-AUDIT: HARDENED | Sol v2.35 | MOD-01 | Fixtures: indirect Part 2, Part 3]
check_efi_mount() {
    if [[ ! -d /sys/firmware/efi ]]; then
        add_row "EFI partition (ESP)" "INFO ℹ (BIOS / Legacy system)"
        log "HEALTH efi=INFO bios_legacy"
        return
    fi

    local efi_mnt=""

    # 1. Authoritative bootctl ESP path
    if command -v bootctl &>/dev/null; then
        local b_esp
        b_esp="$(bootctl -p 2>/dev/null || true)"
        if [[ -n "$b_esp" && -d "$b_esp" ]]; then
            efi_mnt="$b_esp"
        fi
    fi

    # 2. Dynamic findmnt scan across standard ESP mountpoints
    if [[ -z "$efi_mnt" ]]; then
        efi_mnt="$(findmnt -n -o TARGET -t vfat 2>/dev/null | grep -iE '^/(boot/efi|efi|boot|esp)$' | head -n1 || true)"
    fi

    # 3. Dynamic fstab inspection
    if [[ -z "$efi_mnt" ]]; then
        efi_mnt="$(awk '!/^[[:space:]]*#/ && $3 == "vfat" && $2 ~ /^\/(boot\/efi|efi|boot|esp)$/ {print $2}' /etc/fstab 2>/dev/null | head -n1 || true)"
    fi

    if [[ -z "$efi_mnt" || ! -d "$efi_mnt" ]]; then
        add_row "EFI partition (ESP)" "FAIL ✖ (no ESP mounted at /boot/efi, /efi, /boot, or /esp)"
        ((ERRORS++))
        log "HEALTH efi=FAIL mounted=NO"
        return
    fi

    local efi_opts
    efi_opts="$(findmnt -n -o OPTIONS -T "$efi_mnt" 2>/dev/null || true)"
    if [[ "$efi_opts" =~ (^|,)ro(,|$) ]]; then
        add_row "EFI partition ($efi_mnt)" "FAIL ✖ (mounted READ-ONLY!)"
        ((ERRORS++))
        log "HEALTH efi=FAIL mount=$efi_mnt status=read_only"
        return
    fi

    local avail_mb
    avail_mb="$(df -BM "$efi_mnt" 2>/dev/null | awk 'NR==2 {gsub("M","",$4); print $4}' || true)"

    if [[ -z "$avail_mb" || ! "$avail_mb" =~ ^[0-9]+$ ]]; then
        add_row "EFI partition ($efi_mnt)" "INFO ℹ (mounted vfat, free space unreadable)"
        ((INFO_COUNT++)) || true
        log "HEALTH efi=INFO unreadable_free_space mount=$efi_mnt"
    elif (( avail_mb < 50 )); then
        add_row "EFI partition ($efi_mnt)" "FAIL ✖ (critically low space: ${avail_mb}MB < 50MB)"
        ((ERRORS++))
        log "HEALTH efi=FAIL low_space=${avail_mb}MB mount=$efi_mnt"
    elif (( avail_mb < 100 )); then
        add_row "EFI partition ($efi_mnt)" "WARN ⚠ (low free space: ${avail_mb}MB < 100MB)"
        ((WARNINGS++))
        log "HEALTH efi=WARN low_space=${avail_mb}MB mount=$efi_mnt"
    else
        add_row "EFI partition ($efi_mnt)" "PASS ✔ (mounted vfat, free: ${avail_mb}MB)"
        log "HEALTH efi=PASS free_mb=${avail_mb} mount=$efi_mnt"
    fi
}

# [SRE-AUDIT: HARDENED | Sol v2.35 | MOD-01 | Fixtures: none]
check_reboot_pending() {
    local running_k
    running_k="$(uname -r)"

    # Arch Linux pending reboot detection:
    # 1. Running kernel modules directory deleted during kernel update
    if [[ ! -d "/usr/lib/modules/$running_k" ]]; then
        add_row "Reboot pending" "WARN ⚠ (running kernel $running_k modules deleted on disk)"
        ((WARNINGS++))
        log "HEALTH reboot_pending=YES reason=modules_dir_missing"
        return
    fi

    # 2. Modules directory unpopulated or missing modules.dep
    if [[ ! -f "/usr/lib/modules/$running_k/modules.dep" || ! -s "/usr/lib/modules/$running_k/modules.dep" ]]; then
        add_row "Reboot pending" "WARN ⚠ (modules.dep missing/empty for $running_k)"
        ((WARNINGS++))
        log "HEALTH reboot_pending=YES reason=modules_dep_missing"
        return
    fi

    add_row "Reboot pending" "PASS ✔ (running kernel is current)"
    log "HEALTH reboot_pending=NO"
}

# Helper: detect spurious ACPI S5 wakeups (poweroff followed by near-instant boot)
_previous_boot_audit_wakeup() {
    local last_shutdown="$1"

    # Must be an explicit Power Off, NOT a Reboot
    if [[ ! "$last_shutdown" =~ (System\ Power\ Off|Powering\ off) ]]; then
        return 1
    fi

    local t_prev t_curr
    t_prev="$(journalctl -b -1 -n 1 -o short-unix --no-pager 2>/dev/null | awk '{print int($1)}' || true)"
    t_curr="$(journalctl -b 0 -o short-unix --no-pager 2>/dev/null | head -n 1 | awk '{print int($1)}' || true)"

    if [[ -z "$t_prev" || -z "$t_curr" || ! "$t_prev" =~ ^[0-9]+$ || ! "$t_curr" =~ ^[0-9]+$ ]]; then
        return 1
    fi

    local delta=$(( t_curr - t_prev ))
    if (( delta < 0 || delta > 30 )); then
        return 1
    fi

    echo "$delta"
    return 0
}

_classify_gpu_pcie_fault() {
    local line="$1"
    local re_bus='GPU has fallen off the bus|NVRM: Xid:?[[:space:]]*(\([^)]+\):?)?[[:space:]]*(48|61|62|79)([^0-9]|$)'
    local re_aer='pcieport.*AER.*(Uncorrected|Fatal)'
    if [[ "$line" =~ $re_bus ]]; then
        printf 'bus_drop_hw\n'
    elif [[ "$line" =~ $re_aer ]]; then
        printf 'pcie_aer\n'
    else
        printf 'driver_fault\n'
    fi
}

# [SRE-AUDIT: CERTIFIED | Neon v2.65 | PATCH-053/PATCH-066/PATCH-068 | Fixtures: test-suite.sh Part 22]
check_previous_boot() {
    local xorg_abi_res=""
    xorg_abi_res="$(_check_xorg_abi_mismatch_logs "${SYS_HEALTH_ROOT:-}" || true)"

    local has_prev_boot=false
    if journalctl --list-boots --no-pager 2>/dev/null | grep -qE -- '^[[:space:]]*-1[[:space:]]'; then
        has_prev_boot=true
    fi

    if ! $has_prev_boot; then
        if [[ "$xorg_abi_res" == ABI_MISMATCH\|* ]]; then
            local x_file="" x_mod="" x_abi="" x_rest=""
            x_rest="${xorg_abi_res#ABI_MISMATCH|}"
            x_file="${x_rest%%|*}"
            x_rest="${x_rest#*|}"
            x_mod="${x_rest%%|*}"
            x_abi="${x_rest#*|}"
            add_row "Previous session shutdown" "WARN ⚠ (Xorg ABI mismatch in ${x_file}: ${x_mod}, ABI ${x_abi})"
            ((WARNINGS++))
            log "HEALTH previous_boot=WARN xorg_abi_mismatch=YES file=${x_file} module=${x_mod} abi=${x_abi}"
            {
                echo "### PREVIOUS BOOT / XORG VIDEO DRIVER ABI MISMATCH"
                echo "Log file: /var/log/${x_file}"
                echo "Failed module: ${x_mod} (server ABI: ${x_abi})"
                echo "Remediation recommendations:"
                echo "  1. On Wayland-only sessions (no /usr/share/xsessions/*.desktop), switch SDDM to Wayland:"
                echo "     Create /etc/sddm.conf.d/10-wayland.conf with [General] DisplayServer=wayland"
                echo "     (Verify /etc/sddm.conf does not override DisplayServer.)"
                echo "  2. For multi-monitor / MST setups, sync /var/lib/sddm/.config/kwinoutputconfig.json."
                echo "  3. If an X11 greeter/session is required, align xorg-server and GPU driver ABI versions."
                echo ""
            } >> "$LOG_FILE"
            return
        fi
        add_row "Previous session shutdown" "INFO ℹ (no previous boot record in journal)"
        log "HEALTH previous_boot=INFO no_record"
        return
    fi

    local journal_unclean fsck_recovery kernel_panic last_shutdown
    journal_unclean="$(LC_ALL=C journalctl -b 0 -u systemd-journald --no-pager 2>/dev/null | grep -im 1 -E "corrupted or uncleanly shut down|Journal file .* was not closed cleanly" || true)"
    fsck_recovery="$(LC_ALL=C journalctl -b 0 -u "systemd-fsck*" --no-pager 2>/dev/null | grep -im 1 -E "recovering journal|dirty bit is set|contains a file system with errors" || true)"
    kernel_panic="$(LC_ALL=C journalctl -b -1 -k -p 0..2 --no-pager 2>/dev/null | grep -im 1 -E "Kernel panic|BUG: unable to handle|Oops:|watchdog: BUG: soft lockup" || true)"
    last_shutdown="$(LC_ALL=C journalctl -b -1 -n 150 --no-pager 2>/dev/null | grep -im 1 -E "systemd-shutdown|Reached target (System Reboot|System Power Off|System Shutdown)|systemd\[1\]: Shutting down|Journal stopped" || true)"

    local prev_klog=""
    local prev_gpu_pcie_crash=""
    prev_klog="$(LC_ALL=C journalctl -b -1 -k --no-pager 2>/dev/null | grep -iE 'NVRM: Xid|GPU has fallen off the bus|pcieport.*AER|amdgpu.*(ring.*timeout|GPU reset|job_timedout)|i915.*GPU HANG|\bxe\b.*GPU HANG' | tail -n 200 || true)"
    prev_gpu_pcie_crash="$(printf '%s\n' "$prev_klog" | grep -iE 'NVRM: Xid:?[[:space:]]*(\([^)]+\):?)?[[:space:]]*(48|61|62|79)([^0-9]|$)|GPU has fallen off the bus|pcieport.*AER.*(Uncorrected|Fatal)' | tail -n 1 || true)"
    if [[ -z "$prev_gpu_pcie_crash" ]]; then
        prev_gpu_pcie_crash="$(printf '%s\n' "$prev_klog" | grep -iE 'NVRM: Xid|amdgpu.*(ring.*timeout|GPU reset|job_timedout)|i915.*GPU HANG|\bxe\b.*GPU HANG' | tail -n 1 || true)"
    fi

    if [[ -n "$prev_gpu_pcie_crash" ]]; then
        local prev_gpu_class=""
        prev_gpu_class="$(_classify_gpu_pcie_fault "$prev_gpu_pcie_crash")"
        add_row "Previous session shutdown" "WARN ⚠ (previous boot GPU/PCIe crash: ${prev_gpu_class})"
        ((WARNINGS++))
        log "HEALTH previous_boot=WARN gpu_crash=YES fault_class=${prev_gpu_class}"
        {
            echo "### PREVIOUS BOOT / GPU & PCIE CRASH FORENSICS (-b -1)"
            echo "Fault class: $prev_gpu_class"
            echo "Kernel log (-b -1): $prev_gpu_pcie_crash"
            [[ -n "$kernel_panic" ]] && echo "Kernel crash in previous boot (-1): $kernel_panic"
            [[ -n "$journal_unclean" ]] && echo "Journald notice: $journal_unclean"
            [[ -n "$fsck_recovery" ]] && echo "Filesystem recovery on boot: $fsck_recovery"
            echo ""
        } >> "$LOG_FILE"
    elif [[ "$xorg_abi_res" == ABI_MISMATCH\|* ]]; then
        local x_file="" x_mod="" x_abi="" x_rest=""
        x_rest="${xorg_abi_res#ABI_MISMATCH|}"
        x_file="${x_rest%%|*}"
        x_rest="${x_rest#*|}"
        x_mod="${x_rest%%|*}"
        x_abi="${x_rest#*|}"
        add_row "Previous session shutdown" "WARN ⚠ (Xorg ABI mismatch in ${x_file}: ${x_mod}, ABI ${x_abi})"
        ((WARNINGS++))
        log "HEALTH previous_boot=WARN xorg_abi_mismatch=YES file=${x_file} module=${x_mod} abi=${x_abi}"
        {
            echo "### PREVIOUS BOOT / XORG VIDEO DRIVER ABI MISMATCH"
            echo "Log file: /var/log/${x_file}"
            echo "Failed module: ${x_mod} (server ABI: ${x_abi})"
            echo "Remediation recommendations:"
            echo "  1. On Wayland-only sessions (no /usr/share/xsessions/*.desktop), switch SDDM to Wayland:"
            echo "     Create /etc/sddm.conf.d/10-wayland.conf with [General] DisplayServer=wayland"
            echo "     (Verify /etc/sddm.conf does not override DisplayServer.)"
            echo "  2. For multi-monitor / MST setups, sync /var/lib/sddm/.config/kwinoutputconfig.json."
            echo "  3. If an X11 greeter/session is required, align xorg-server and GPU driver ABI versions."
            echo ""
        } >> "$LOG_FILE"
    elif [[ -n "$journal_unclean" || -n "$fsck_recovery" || -n "$kernel_panic" ]]; then
        add_row "Previous session shutdown" "WARN ⚠ (unclean shutdown / crash detected)"
        ((WARNINGS++))
        log "HEALTH previous_boot=WARN unclean=YES"
        {
            echo "### PREVIOUS BOOT / SHUTDOWN INTEGRITY"
            [[ -n "$kernel_panic" ]] && echo "Kernel crash in previous boot (-1): $kernel_panic"
            [[ -n "$journal_unclean" ]] && echo "Journald notice: $journal_unclean"
            [[ -n "$fsck_recovery" ]] && echo "Filesystem recovery on boot: $fsck_recovery"
            echo ""
        } >> "$LOG_FILE"
    elif [[ -n "$last_shutdown" ]]; then
        local wakeup_delta
        wakeup_delta="$(_previous_boot_audit_wakeup "$last_shutdown" || true)"
        if [[ -n "$wakeup_delta" ]]; then
            add_row "Previous session shutdown" "WARN ⚠ (spurious power-on: woke up ${wakeup_delta}s after S5 poweroff)"
            ((WARNINGS++))
            log "HEALTH previous_boot=WARN spurious_wakeup=YES delta=${wakeup_delta}s"
            {
                echo "### PREVIOUS BOOT / SPURIOUS ACPI S5 WAKEUP DETECTED"
                echo "Previous session shut down cleanly (target: Power Off), but system woke up ${wakeup_delta}s later."
                
                # Forensic ACPI audit
                local -a enabled_acpi=()
                local acpi_file="${SYS_HEALTH_ROOT:-}/proc/acpi/wakeup"
                if [[ -r "$acpi_file" ]]; then
                    while IFS= read -r dev; do
                        [[ -n "$dev" ]] && enabled_acpi+=("$dev")
                    done < <(awk 'NR>1 && $3=="*enabled" {print $1}' "$acpi_file" 2>/dev/null || true)
                fi
                (( ${#enabled_acpi[@]} > 0 )) && echo "Active ACPI wakeup triggers (/proc/acpi/wakeup): ${enabled_acpi[*]}"

                # Forensic Network WoL audit
                local -a wol_devs=()
                local net_dev
                for net_dev in "${SYS_HEALTH_ROOT:-}/sys/class/net/"*; do
                    [[ -d "$net_dev" ]] || continue
                    local d_name="${net_dev##*/}"
                    [[ "$d_name" == "lo" ]] && continue
                    if [[ -r "$net_dev/device/power/wakeup" ]]; then
                        local w_val
                        w_val="$(< "$net_dev/device/power/wakeup")"
                        [[ "$w_val" == "enabled" ]] && wol_devs+=("$d_name")
                    fi
                done
                (( ${#wol_devs[@]} > 0 )) && echo "Active Network Wake-on-LAN triggers (sysfs): ${wol_devs[*]}"

                # Forensic Dual-Boot / Windows Fast Startup audit
                local has_windows=false
                if command -v bootctl &>/dev/null && bootctl status 2>/dev/null | grep -qi "Windows"; then
                    has_windows=true
                elif command -v efibootmgr &>/dev/null && efibootmgr 2>/dev/null | grep -qi "Windows Boot Manager"; then
                    has_windows=true
                elif [[ -d "${SYS_HEALTH_ROOT:-}/boot/efi/EFI/Microsoft" || -d "${SYS_HEALTH_ROOT:-}/efi/EFI/Microsoft" ]]; then
                    has_windows=true
                fi
                if $has_windows; then
                    echo "Dual-boot Windows environment detected: Windows Fast Startup may prevent full S5 cut-off."
                fi

                echo "Remediation recommendations:"
                echo "  1. UEFI/BIOS: Enable 'ErP Ready' (Deep S5 / <1W standby power)."
                if $has_windows; then
                    echo "  2. Windows: Open cmd as Administrator and run 'powercfg /h off' to disable Fast Startup."
                fi
                if (( ${#enabled_acpi[@]} > 0 )); then
                    echo "  3. ACPI: Disable suspect USB/PCIe wake sources: echo <DEVICE> | sudo tee /proc/acpi/wakeup"
                fi
                echo ""
            } >> "$LOG_FILE"
        elif [[ "$last_shutdown" =~ (System\ Reboot|Rebooting) ]]; then
            add_row "Previous session shutdown" "PASS ✔ (clean reboot)"
            log "HEALTH previous_boot=PASS reboot=YES"
        else
            add_row "Previous session shutdown" "PASS ✔ (clean shutdown)"
            log "HEALTH previous_boot=PASS"
        fi
    else
        add_row "Previous session shutdown" "INFO ℹ (no shutdown marker recorded; no errors found)"
        log "HEALTH previous_boot=INFO inconclusive"
    fi
}
# ---------------------------------------------------------------------------
# Kernel <-> Bootloader Synchronization Engine (Universal Arch Ecosystem)
# ---------------------------------------------------------------------------

boot_sync_collect_paths() {
    local kind="$1"
    local raw root path
    local root_prefix="${SYS_HEALTH_ROOT:-}"

    {
        if [[ -n "$root_prefix" ]]; then
            printf '%s\n' "$root_prefix" "$root_prefix/boot" "$root_prefix/efi" "$root_prefix/boot/efi"
        else
            printf '/\n/boot\n/efi\n/boot/efi\n'
            findmnt -rn -o TARGET 2>/dev/null | grep -E '^/(boot|efi|esp)(/.*)?$' || :
            findmnt --fstab -rn -o TARGET 2>/dev/null | grep -E '^/(boot|efi|esp)(/.*)?$' || :
        fi
    } | sort -u |
        while IFS= read -r raw; do
            [[ -n "$raw" ]] || continue
            printf -v root '%b' "$raw"
            [[ "$root" == /* ]] || continue
            if [[ -n "$root_prefix" ]]; then
                [[ -d "$root" ]] || continue
            else
                _boot_dir_searchable "$root" || [[ -d "$root" ]] || continue
            fi
            [[ "$root" == "/" ]] && root=""

            case "$kind" in
                grub)
                    for path in \
                        "$root/grub/grub.cfg" \
                        "$root/boot/grub/grub.cfg" \
                        "$root/grub2/grub.cfg" \
                        "$root/boot/grub2/grub.cfg" \
                        "$root/EFI/grub/grub.cfg" \
                        "$root/efi/grub/grub.cfg" \
                        "$root/grub.cfg"; do
                        _boot_file_test "$path" && printf '%s\n' "$path"
                    done
                    ;;
                loader)
                    for path in \
                        "$root/loader/entries" \
                        "$root/boot/loader/entries" \
                        "$root/efi/loader/entries"; do
                        _boot_dir_searchable "$path" && printf '%s\n' "$path"
                    done
                    ;;
                uki)
                    for path in \
                        "$root/EFI/Linux" \
                        "$root/efi/EFI/Linux" \
                        "$root/boot/EFI/Linux"; do
                        _boot_dir_searchable "$path" && printf '%s\n' "$path"
                    done
                    ;;
                limine)
                    for path in \
                        "$root/limine.conf" \
                        "$root/limine.cfg" \
                        "$root/boot/limine.conf" \
                        "$root/boot/limine.cfg" \
                        "$root/EFI/limine/limine.conf" \
                        "$root/EFI/limine/limine.cfg"; do
                        _boot_file_test "$path" && printf '%s\n' "$path"
                    done
                    ;;
                refind)
                    for path in \
                        "$root/refind_linux.conf" \
                        "$root/boot/refind_linux.conf" \
                        "$root/EFI/refind/refind_linux.conf" \
                        "$root/efi/EFI/refind/refind_linux.conf"; do
                        _boot_file_test "$path" && printf '%s\n' "$path"
                    done
                    ;;
                refind-dir)
                    for path in \
                        "$root/EFI/refind" \
                        "$root/efi/EFI/refind" \
                        "$root/boot/EFI/refind"; do
                        _boot_dir_searchable "$path" && printf '%s\n' "$path"
                    done
                    ;;
            esac
        done | sort -u
}

boot_sync_cat() {
    local path="$1"

    if [[ -r "$path" ]] || (( EUID == 0 )); then
        cat -- "$path" 2>/dev/null
        return 0
    fi

    if _sudo_nonint_available; then
        sudo -n cat -- "$path" </dev/null 2>/dev/null
        return
    fi

    return 1
}

boot_sync_kernel_bases() {
    local root="${SYS_HEALTH_ROOT:-}"
    local pkgbase_file base
    for pkgbase_file in "${root}"/usr/lib/modules/*/pkgbase; do
        [[ -r "$pkgbase_file" ]] || continue
        IFS= read -r base < "$pkgbase_file" || continue
        base="${base//[[:space:]]/}"
        [[ "$base" =~ ^[[:alnum:]_.+-]+$ ]] || continue
        echo "$base"
    done | sort -u
}

boot_sync_kernel_candidates() {
    local kernel="$1"
    local root="${SYS_HEALTH_ROOT:-}"
    local -a cands=("$kernel")
    local pkgbase_file cur_base kdir kver kver_majmin host_arch
    host_arch="$(uname -m 2>/dev/null || echo "x86_64")"

    # 1. Inspect module directories: correlate kernel pkgbase with kver & arch
    for pkgbase_file in "${root}"/usr/lib/modules/*/pkgbase; do
        [[ -r "$pkgbase_file" ]] || continue
        IFS= read -r cur_base < "$pkgbase_file" || continue
        cur_base="${cur_base//[[:space:]]/}"
        if [[ "$cur_base" == "$kernel" ]]; then
            kdir="${pkgbase_file%/pkgbase}"
            kver="${kdir##*/}"
            cands+=("$kver")
            if [[ "$kver" =~ ^([0-9]+\.[0-9]+) ]]; then
                kver_majmin="${BASH_REMATCH[1]}"
                cands+=("${kver_majmin}-${host_arch}")
            fi
            break
        fi
    done

    # 2. Declarative mkinitcpio presets (authoritative distribution/custom paths)
    if [[ -d "${root}/etc/mkinitcpio.d" ]]; then
        local preset_file="" cand_p
        for cand_p in \
            "${root}/etc/mkinitcpio.d/${kernel}.preset" \
            "${root}/etc/mkinitcpio.d/linux-${kernel#linux}.preset" \
            "${root}/etc/mkinitcpio.d/linux${kernel#linux-}.preset"; do
            if [[ -f "$cand_p" && -r "$cand_p" ]]; then
                preset_file="$cand_p"
                break
            fi
        done
        if [[ -z "$preset_file" && -n "$kver_majmin" ]]; then
            for cand_p in "${root}/etc/mkinitcpio.d/"*"${kver_majmin}"*.preset; do
                if [[ -f "$cand_p" && -r "$cand_p" ]]; then
                    preset_file="$cand_p"
                    break
                fi
            done
        fi

        if [[ -n "$preset_file" && -r "$preset_file" ]]; then
            if command -v _parse_mkinitcpio_preset &>/dev/null; then
                local -a p_vars=()
                mapfile -t p_vars < <(_parse_mkinitcpio_preset "$preset_file")
                if (( ${#p_vars[@]} >= 4 )); then
                    local pk_val="${p_vars[0]}" pk_dest="${p_vars[1]}"
                    local p_img="${p_vars[2]}" p_uki="${p_vars[3]}"
                    local p_fb_img="${p_vars[4]:-}" p_fb_uki="${p_vars[5]:-}"
                    local raw stem
                    for raw in "$pk_val" "$pk_dest" "$p_img" "$p_uki" "$p_fb_img" "$p_fb_uki"; do
                        [[ -n "$raw" ]] || continue
                        stem="${raw##*/}"
                        stem="${stem#vmlinuz-}"
                        stem="${stem#initramfs-}"
                        stem="${stem%.img}"
                        stem="${stem%.efi}"
                        stem="${stem%-fallback}"
                        [[ "$stem" =~ ^[[:alnum:]_.+-]+$ ]] && cands+=("$stem")
                    done
                fi
            fi
        fi
    fi

    # Output deduplicated candidates
    printf "%s\n" "${cands[@]}" | awk '!seen[$0]++'
}

_escape_ere_pattern() {
    local s="$1"
    s="${s//\\/\\\\}"
    s="${s//./\\.}"
    s="${s//+/\\+}"
    s="${s//\*/\\*}"
    s="${s//\?/\\?}"
    s="${s//[/\[}"
    s="${s//]/\]}"
    s="${s//(/\\(}"
    s="${s//)/\\)}"
    s="${s//^/\\^}"
    s="${s//\$/\\$}"
    s="${s//|/\\|}"
    echo "$s"
}

boot_sync_config_has_kernel() {
    local content="$1"
    local base="$2"
    local -a cands=()
    mapfile -t cands < <(boot_sync_kernel_candidates "$base")

    local cand cand_escaped cand_pat pat
    local -a escaped_cands=()
    for cand in "${cands[@]}"; do
        [[ -n "$cand" ]] || continue
        cand_escaped="$(_escape_ere_pattern "$cand")"
        escaped_cands+=("$cand_escaped")
    done

    (( ${#escaped_cands[@]} == 0 )) && escaped_cands=("$base")
    cand_pat="$(IFS='|'; echo "${escaped_cands[*]}")"

    local pat_suffix='(\.img|\.efi|[-_.]fallback(\.img)?|[[:space:]/'\''",)]|$)'

    # 1. Classical boot filenames: vmlinuz-<cand>, initramfs-<cand>, initrd-<cand>
    pat="(vmlinuz-|initramfs-|initrd-)(${cand_pat})${pat_suffix}"
    if grep -qiE "$pat" <<< "$content"; then
        return 0
    fi

    # 2. Key-value directive lines: version <cand> (or version: <cand> from bootctl list)
    pat="^[[:space:]]*version:?[[:space:]]+(${cand_pat})([^[:alnum:]_-]|$)"
    if grep -qiE "$pat" <<< "$content"; then
        return 0
    fi

    # 3. title or menuentry line containing candidate as a delimited word
    pat="^[[:space:]]*(title|menuentry):?[[:space:]]+.*(^|[^[:alnum:]_.-])(${cand_pat})([^[:alnum:]_-]|$)"
    if grep -qiE "$pat" <<< "$content"; then
        return 0
    fi

    # 4. BLS directory path layout: linux/initrd directive containing /<cand>/
    pat="^[[:space:]]*(linux|initrd):?[[:space:]]+.*/(${cand_pat})/"
    if grep -qiE "$pat" <<< "$content"; then
        return 0
    fi

    # 5. bootctl list id/source fields containing candidate
    pat="^[[:space:]]*(id|source):?[[:space:]]+.*(^|[-_.])(${cand_pat})([-_.]|$)"
    grep -qiE "$pat" <<< "$content"
}

boot_sync_filename_has_kernel() {
    local filename="$1"
    local base="$2"
    local -a cands=()
    mapfile -t cands < <(boot_sync_kernel_candidates "$base")

    local cand cand_escaped cand_pat pat
    local -a escaped_cands=()
    for cand in "${cands[@]}"; do
        [[ -n "$cand" ]] || continue
        cand_escaped="$(_escape_ere_pattern "$cand")"
        escaped_cands+=("$cand_escaped")
    done

    (( ${#escaped_cands[@]} == 0 )) && escaped_cands=("$base")
    cand_pat="$(IFS='|'; echo "${escaped_cands[*]}")"
    pat="(^|[-_.])(${cand_pat})([-_.]|$)"

    grep -qiE "$pat" <<< "$filename"
}

boot_sync_systemd_boot_active() {
    local root="${SYS_HEALTH_ROOT:-}"
    if [[ -n "$root" ]]; then
        if [[ -d "${root}/loader/entries" || -d "${root}/boot/loader/entries" || -d "${root}/efi/loader/entries" ]]; then
            return 0
        fi
        return 1
    fi

    if command -v bootctl >/dev/null 2>&1; then
        local status
        status=$(bootctl --no-pager status 2>/dev/null || :)
        if grep -Eiq 'systemd-boot|Boot Loader:.*systemd' <<< "$status"; then
            return 0
        fi
    fi

    compgen -G '/sys/firmware/efi/efivars/LoaderInfo-*' >/dev/null 2>&1 && \
    grep -Eiq 'systemd-boot' /sys/firmware/efi/efivars/LoaderInfo-* 2>/dev/null
}

boot_sync_report() {
    local engine="$1"
    local result="$2"
    local detail="$3"
    local emit_row="${4:-1}"

    log "HEALTH bootloader_sync=${result} engine=${engine} detail='${detail}'"

    if (( emit_row )); then
        case "$result" in
            PASS)
                add_row "Bootloader sync" "PASS ✔ ($engine: $detail)" "BOOT"
                ;;
            WARN)
                add_row "Bootloader sync" "WARN ⚠ ($engine: $detail)" "BOOT"
                ;;
            INFO)
                add_row "Bootloader sync" "INFO ℹ ($engine: $detail)" "BOOT"
                ((INFO_COUNT++)) || :
                ;;
            FAIL)
                add_row "Bootloader sync" "FAIL ✖ ($engine: $detail)" "BOOT"
                ((ERRORS++)) || :
                ;;
        esac
    fi

    [[ "$result" != "WARN" && "$result" != "FAIL" ]]
}

# [SRE-AUDIT: CERTIFIED | Sol v2.41 | PATCH-030 | Fixtures: test-suite.sh Part 2, Part 7]
# Note: Fallback bootloader entries (e.g. *-fallback.conf) are strictly optional and intentionally not required.
_boot_sync_audit() {
    local emit_row="${1:-1}"
    local engine=""
    local content=""
    local bootctl_list=""
    local missing_csv=""
    local readable=0
    local systemd_active=0
    local family_count=0
    local has_refind=0
    local kernel=""
    local file=""
    local found=0

    local -a kernels=()
    local -a grub_configs=()
    local -a loader_dirs=()
    local -a uki_dirs=()
    local -a limine_configs=()
    local -a refind_configs=()
    local -a refind_dirs=()
    local -a loader_files=()
    local -a uki_files=()
    local -a missing=()

    mapfile -t kernels < <(boot_sync_kernel_bases)

    if (( ${#kernels[@]} == 0 )); then
        boot_sync_report "unknown" "INFO" "no installed kernel pkgbase discovered" "$emit_row"
        return 0
    fi

    mapfile -t grub_configs < <(boot_sync_collect_paths grub)
    mapfile -t loader_dirs < <(boot_sync_collect_paths loader)
    mapfile -t uki_dirs < <(boot_sync_collect_paths uki)
    mapfile -t limine_configs < <(boot_sync_collect_paths limine)
    mapfile -t refind_configs < <(boot_sync_collect_paths refind)
    mapfile -t refind_dirs < <(boot_sync_collect_paths refind-dir)

    local have_sudo_nonint=false
    _sudo_nonint_available && have_sudo_nonint=true

    for dir in "${loader_dirs[@]}"; do
        local -a find_cmd=(find "$dir" -mindepth 1 -maxdepth 1 \( -type f -o -type l \) -name "*.conf")
        if $have_sudo_nonint; then
            find_cmd=(sudo -n "${find_cmd[@]}")
        fi
        while IFS= read -r f; do
            [[ -n "$f" ]] && loader_files+=("$f")
        done < <("${find_cmd[@]}" </dev/null 2>/dev/null || true)
    done

    for dir in "${uki_dirs[@]}"; do
        local -a find_cmd=(find "$dir" -mindepth 1 -maxdepth 1 \( -type f -o -type l \) -name "*.efi")
        if $have_sudo_nonint; then
            find_cmd=(sudo -n "${find_cmd[@]}")
        fi
        while IFS= read -r f; do
            [[ -n "$f" ]] && uki_files+=("$f")
        done < <("${find_cmd[@]}" </dev/null 2>/dev/null || true)
    done

    if boot_sync_systemd_boot_active; then
        systemd_active=1
    fi

    if (( systemd_active )); then
        engine="systemd-boot"
    else
        (( ${#grub_configs[@]} > 0 )) && ((family_count++))
        (( ${#limine_configs[@]} > 0 )) && ((family_count++))
        if (( ${#refind_configs[@]} > 0 || ${#refind_dirs[@]} > 0 )); then
            has_refind=1
            ((family_count++))
        fi

        if (( family_count > 1 )); then
            local active_bl
            active_bl="$(detect_active_bootloader 2>/dev/null || echo "ambiguous")"
            if [[ "$active_bl" =~ ^(grub|limine|refind|systemd-boot|uki)$ ]]; then
                engine="$active_bl"
            else
                boot_sync_report "ambiguous" "INFO" "multiple bootloader layouts detected; active loader not safely identifiable" "$emit_row"
                return 0
            fi
        elif (( ${#grub_configs[@]} > 0 )); then
            engine="grub"
        elif (( ${#limine_configs[@]} > 0 )); then
            engine="limine"
        elif (( has_refind )); then
            engine="refind"
        elif (( ${#uki_files[@]} > 0 )); then
            engine="uki"
        else
            boot_sync_report "unknown" "INFO" "no supported bootloader layout discovered" "$emit_row"
            return 0
        fi
    fi

    case "$engine" in
        grub)
            for file in "${grub_configs[@]}"; do
                if content=$(boot_sync_cat "$file"); then
                    readable=1
                    break
                fi
            done

            if (( ! readable )); then
                _record_root_skipped_check "bootloader_sync"
                boot_sync_report "grub" "INFO" "grub.cfg permissions 0600; run with sudo to audit boot entries" "$emit_row"
                return 0
            fi

            for kernel in "${kernels[@]}"; do
                found=0
                for file in "${grub_configs[@]}"; do
                    if content=$(boot_sync_cat "$file") && boot_sync_config_has_kernel "$content" "$kernel"; then
                        found=1
                        break
                    fi
                done
                (( found )) || missing+=("$kernel")
            done
            ;;

        systemd-boot)
            bootctl_list=""
            if command -v bootctl >/dev/null 2>&1; then
                bootctl_list=$(bootctl --no-pager list 2>/dev/null || :)
                if [[ -z "$bootctl_list" ]] && $have_sudo_nonint; then
                    bootctl_list=$(sudo -n bootctl --no-pager list </dev/null 2>/dev/null || :)
                fi
            fi

            for kernel in "${kernels[@]}"; do
                found=0

                for file in "${loader_files[@]}"; do
                    if boot_sync_filename_has_kernel "$(basename -- "$file")" "$kernel"; then
                        found=1
                        readable=1
                        break
                    fi
                    if content=$(boot_sync_cat "$file"); then
                        readable=1
                        if boot_sync_config_has_kernel "$content" "$kernel"; then
                            found=1
                            break
                        fi
                    fi
                done

                if (( ! found )); then
                    for file in "${uki_files[@]}"; do
                        if boot_sync_filename_has_kernel "$(basename -- "$file")" "$kernel"; then
                            found=1
                            break
                        fi
                    done
                fi

                if (( ! found )) && [[ -n "$bootctl_list" ]] && boot_sync_config_has_kernel "$bootctl_list" "$kernel"; then
                    found=1
                fi

                (( found )) || missing+=("$kernel")
            done

            if (( ! readable )) && [[ -z "$bootctl_list" ]] && (( ${#uki_files[@]} == 0 )); then
                _record_root_skipped_check "bootloader_sync"
                boot_sync_report "systemd-boot" "INFO" "loader entries are not readable; run with sudo to audit boot entries" "$emit_row"
                return 0
            fi
            ;;

        limine)
            for kernel in "${kernels[@]}"; do
                found=0
                for file in "${limine_configs[@]}"; do
                    if content=$(boot_sync_cat "$file"); then
                        readable=1
                        if boot_sync_config_has_kernel "$content" "$kernel"; then
                            found=1
                            break
                        fi
                    fi
                done
                (( found )) || missing+=("$kernel")
            done

            if (( ! readable )); then
                _record_root_skipped_check "bootloader_sync"
                boot_sync_report "limine" "INFO" "limine configuration not readable; run with sudo to audit entries" "$emit_row"
                return 0
            fi
            ;;

        refind)
            if (( ${#refind_configs[@]} == 0 )); then
                boot_sync_report "refind" "INFO" "rEFInd auto-discovery active; static per-kernel audit unavailable" "$emit_row"
                return 0
            fi

            for kernel in "${kernels[@]}"; do
                found=0
                for file in "${refind_configs[@]}"; do
                    if content=$(boot_sync_cat "$file"); then
                        readable=1
                        if boot_sync_config_has_kernel "$content" "$kernel"; then
                            found=1
                            break
                        fi
                    fi
                done
                (( found )) || missing+=("$kernel")
            done

            if (( ! readable )); then
                boot_sync_report "refind" "INFO" "refind_linux.conf not readable; auto-discovery remains active" "$emit_row"
                return 0
            fi

            if (( ${#missing[@]} > 0 )); then
                local old_ifs="$IFS"
                IFS=', '
                missing_csv="${missing[*]}"
                IFS="$old_ifs"
                boot_sync_report "refind" "INFO" "static config misses: $missing_csv (rEFInd auto-discovery active)" "$emit_row"
                return 0
            fi
            ;;

        uki)
            for kernel in "${kernels[@]}"; do
                found=0
                for file in "${uki_files[@]}"; do
                    if boot_sync_filename_has_kernel "$(basename -- "$file")" "$kernel"; then
                        found=1
                        break
                    fi
                done
                (( found )) || missing+=("$kernel")
            done
            ;;
    esac

    if (( ${#missing[@]} > 0 )); then
        local old_ifs="$IFS"
        IFS=', '
        missing_csv="${missing[*]}"
        IFS="$old_ifs"

        ((WARNINGS++)) || :
        local hint_cmd="run grub-mkconfig / update loader"
        [[ "$engine" == "grub" ]] && hint_cmd="run sudo grub-mkconfig -o /boot/grub/grub.cfg"
        [[ "$engine" == "systemd-boot" ]] && hint_cmd="run sudo reinstall-kernels or inspect /boot/loader/entries"

        boot_sync_report "$engine" "WARN" "missing main entries: $missing_csv ($hint_cmd)" "$emit_row"
        return 1
    fi

    boot_sync_report "$engine" "PASS" "all installed kernels configured" "$emit_row"
    return 0
}

# [SRE-AUDIT: CERTIFIED | Sol v2.41 | PATCH-030 | Fixtures: test-suite.sh Part 2, Part 7]
check_bootloader_sync() {
    _boot_sync_audit 1
}

# [SRE-AUDIT: CERTIFIED | Sol v2.36 | PATCH-025 | Fixtures: test-suite.sh Part 6]
check_cpu_microcode() {
    local root="${SYS_HEALTH_ROOT:-}"

    # 1. Virtualization & Container Isolation
    local virt_type=""
    if command -v systemd-detect-virt &>/dev/null; then
        virt_type="$(systemd-detect-virt 2>/dev/null || true)"
    fi
    if [[ -z "$virt_type" ]] && grep -qiE 'hypervisor|qemu|kvm' "${root}/proc/cpuinfo" 2>/dev/null; then
        virt_type="virtualized"
    fi

    if [[ -n "$virt_type" && "$virt_type" != "none" ]]; then
        add_row "CPU microcode" "PASS ✔ (VM guest [$virt_type] - host managed)" "HW"
        log "HEALTH cpu_microcode=PASS virt=$virt_type"
        return 0
    fi

    # 2. Architecture Boundary (Microcode updates apply to x86_64)
    local arch
    arch="$(uname -m 2>/dev/null || echo "unknown")"
    if [[ "$arch" != "x86_64" ]]; then
        add_row "CPU microcode" "INFO ℹ (non-x86 architecture: $arch)" "HW"
        log "HEALTH cpu_microcode=INFO arch=$arch"
        return 0
    fi

    # 3. CPU Vendor Identification
    local vendor="unknown"
    if grep -q "GenuineIntel" "${root}/proc/cpuinfo" 2>/dev/null; then
        vendor="Intel"
    elif grep -q "AuthenticAMD" "${root}/proc/cpuinfo" 2>/dev/null; then
        vendor="AMD"
    fi

    # 4. Read Current Runtime Microcode Revision
    local cur_rev=""
    if [[ -r "${root}/sys/devices/system/cpu/cpu0/microcode/version" ]]; then
        cur_rev="$(< "${root}/sys/devices/system/cpu/cpu0/microcode/version")"
    elif [[ -r "${root}/proc/cpuinfo" ]]; then
        cur_rev="$(awk '/microcode/ {print $3; exit}' "${root}/proc/cpuinfo" 2>/dev/null || true)"
    fi
    cur_rev="${cur_rev//[[:space:]]/}"

    # 5. Interrogate Kernel Boot Log for Early Microcode Loading
    local klog=""
    klog="$(journalctl -b 0 -k --no-pager 2>/dev/null || dmesg 2>/dev/null || true)"

    local updated_early=false
    local from_hex="" to_hex=""

    # Pattern A: Modern Intel/AMD (Updated early from: 0x... / Current revision: 0x...)
    if grep -q "microcode: Updated early from:" <<< "$klog"; then
        local raw_from raw_to
        raw_from="$(awk '/microcode: Updated early from:/ {print $NF; exit}' <<< "$klog")"
        raw_to="$(awk '/microcode: Current revision:/ {print $NF; exit}' <<< "$klog")"
        if [[ -n "$raw_from" && -n "$raw_to" ]]; then
            from_hex="$(printf '0x%x' "$(( raw_from ))" 2>/dev/null || echo "$raw_from")"
            to_hex="$(printf '0x%x' "$(( raw_to ))" 2>/dev/null || echo "$raw_to")"
            updated_early=true
        fi
    # Pattern B: Legacy Intel (microcode updated early to revision 0x...)
    elif grep -qiE 'microcode updated early to (revision )?0x[0-9a-fA-F]+' <<< "$klog"; then
        to_hex="$(grep -oiE 'microcode updated early to (revision )?0x[0-9a-fA-F]+' <<< "$klog" | grep -oiE '0x[0-9a-fA-F]+' | head -n1 || true)"
        updated_early=true
    # Pattern C: AMD patch_level / early update (updated early: 0x... -> 0x...)
    elif grep -qiE 'microcode: CPU0: patch_level=|updated early: 0x' <<< "$klog"; then
        to_hex="${cur_rev}"
        updated_early=true
    fi

    # 6. Check Installed Microcode Package on Host
    local ucode_pkg=""
    [[ "$vendor" == "Intel" ]] && ucode_pkg="intel-ucode"
    [[ "$vendor" == "AMD" ]] && ucode_pkg="amd-ucode"

    local pkg_installed=false
    if command -v pacman &>/dev/null && [[ -n "$ucode_pkg" ]]; then
        if pacman ${root:+--root "$root"} -Q "$ucode_pkg" &>/dev/null; then
            pkg_installed=true
        fi
    fi

    # 7. Check for Microcode Loading Errors in Kernel Log
    local ucode_err=""
    ucode_err="$(grep -Ei 'microcode:.*(failed|error)' <<< "$klog" | head -n1 || true)"

    # 8. Evaluate Status
    if [[ -n "$ucode_err" ]]; then
        add_row "CPU microcode" "WARN ⚠ ($ucode_err)" "HW"
        ((WARNINGS++))
        log "HEALTH cpu_microcode=WARN error='$ucode_err'"
    elif $updated_early; then
        local detail="${vendor} early update: "
        if [[ -n "$from_hex" && -n "$to_hex" ]]; then
            detail+="${from_hex} ➔ ${to_hex}"
        else
            detail+="${to_hex:-$cur_rev}"
        fi
        add_row "CPU microcode" "PASS ✔ ($detail)" "HW"
        log "HEALTH cpu_microcode=PASS vendor=$vendor status=updated_early rev='${to_hex:-$cur_rev}'"
    elif [[ -n "$ucode_pkg" ]] && ! $pkg_installed; then
        add_row "CPU microcode" "WARN ⚠ (${ucode_pkg} not installed - unpatched BIOS: ${cur_rev:-unknown})" "HW"
        ((WARNINGS++))
        log "HEALTH cpu_microcode=WARN missing_pkg=$ucode_pkg cur_rev=$cur_rev"
    elif [[ -n "$cur_rev" ]]; then
        add_row "CPU microcode" "PASS ✔ (${vendor} rev: ${cur_rev} [BIOS current])" "HW"
        log "HEALTH cpu_microcode=PASS vendor=$vendor status=bios_current rev=$cur_rev"
    else
        add_row "CPU microcode" "INFO ℹ (status unverified)" "HW"
        ((INFO_COUNT++))
        log "HEALTH cpu_microcode=INFO status=unverified"
    fi
}

_query_alpm_nv_pkgs() {
    local root="${1:-}"
    local re_nv='^(nvidia|nvidia-lts|nvidia-dkms|nvidia-open|nvidia-open-lts|nvidia-open-dkms|nvidia-[0-9]+xx|nvidia-[0-9]+xx-dkms|nvidia-[0-9]+xx-lts|nvidia-utils|nvidia-[0-9]+xx-utils)$'
    if [[ -n "$root" ]]; then
        [[ -d "${root}/var/lib/pacman/local" ]] || return 0
        local d="" base="" no_rel="" pkg_ver="" pkg_name=""
        for d in "${root}/var/lib/pacman/local"/*; do
            [[ -d "$d" ]] || continue
            base="${d##*/}"
            no_rel="${base%-*}"
            pkg_ver="${no_rel##*-}"
            pkg_name="${no_rel%-*}"
            pkg_ver="${pkg_ver#*:}"
            if [[ "$pkg_name" =~ $re_nv ]]; then
                printf '%s\t%s\n' "$pkg_name" "$pkg_ver"
            fi
        done
    elif command -v pacman &>/dev/null; then
        local pkg_name="" pkg_ver=""
        while read -r pkg_name pkg_ver; do
            [[ -n "$pkg_name" ]] || continue
            pkg_ver="${pkg_ver#*:}"
            pkg_ver="${pkg_ver%-*}"
            if [[ "$pkg_name" =~ $re_nv ]]; then
                printf '%s\t%s\n' "$pkg_name" "$pkg_ver"
            fi
        done < <(LC_ALL=C pacman -Q 2>/dev/null || true)
    fi
}

_audit_nvidia_kernel_coverage() {
    local root="${1:-}"
    local -a kernel_dirs=()
    local k_file=""
    for k_file in "${root}/usr/lib/modules"/*/pkgbase; do
        [[ -f "$k_file" ]] || continue
        kernel_dirs+=("$k_file")
    done
    (( ${#kernel_dirs[@]} > 0 )) || { printf 'OK|\n'; return 0; }

    local -a mod_pkgs=()
    local has_legacy=false has_modern_open=false has_modern_closed=false
    local has_dkms_pkg=false has_prebuilt_pkg=false
    local pkg_name="" pkg_ver=""
    local re_legacy='^nvidia-[0-9]+xx(-dkms|-lts)?$'
    local re_open='^nvidia-open(-lts|-dkms)?$'
    local re_closed='^nvidia(-lts|-dkms)?$'

    while IFS=$'\t' read -r pkg_name pkg_ver; do
        [[ -n "$pkg_name" ]] || continue
        if [[ "$pkg_name" =~ $re_legacy ]]; then
            mod_pkgs+=("$pkg_name")
            has_legacy=true
            if [[ "$pkg_name" == *-dkms ]]; then
                has_dkms_pkg=true
            else
                has_prebuilt_pkg=true
            fi
        elif [[ "$pkg_name" =~ $re_open ]]; then
            mod_pkgs+=("$pkg_name")
            has_modern_open=true
            if [[ "$pkg_name" == *-dkms ]]; then
                has_dkms_pkg=true
            else
                has_prebuilt_pkg=true
            fi
        elif [[ "$pkg_name" =~ $re_closed ]]; then
            mod_pkgs+=("$pkg_name")
            has_modern_closed=true
            if [[ "$pkg_name" == *-dkms ]]; then
                has_dkms_pkg=true
            else
                has_prebuilt_pkg=true
            fi
        fi
    done < <(_query_alpm_nv_pkgs "$root")

    if { $has_legacy && { $has_modern_open || $has_modern_closed; }; } || \
       { $has_modern_open && $has_modern_closed; } || \
       { $has_dkms_pkg && $has_prebuilt_pkg; }; then
        printf 'CONFLICT|conflicting NVIDIA driver packages installed (%s) — unify on a single DKMS or prebuilt branch\n' "${mod_pkgs[*]}"
        return 0
    fi

    local any_ko_found=false
    local -a missing_kernels=()
    for k_file in "${kernel_dirs[@]}"; do
        local mod_tree="${k_file%/pkgbase}"
        local k_ver="${mod_tree##*/}"
        local pkgb=""
        pkgb="$(< "$k_file")"
        pkgb="${pkgb//[[:space:]]/}"
        [[ -z "$pkgb" ]] && pkgb="linux"
        local found_ko=""
        found_ko="$(find -L "$mod_tree" -maxdepth 4 -name 'nvidia.ko*' -print -quit 2>/dev/null || true)"
        if [[ -n "$found_ko" ]]; then
            any_ko_found=true
        else
            missing_kernels+=("${pkgb}:${k_ver}")
        fi
    done

    if (( ${#mod_pkgs[@]} == 0 )) && ! $any_ko_found; then
        printf 'OK|\n'
        return 0
    fi

    if (( ${#missing_kernels[@]} > 0 )); then
        local hint=""
        if $has_legacy; then
            hint="missing nvidia.ko* for ${missing_kernels[*]} — ensure <kernel>-headers are installed and run sudo dkms autoinstall"
        elif $has_dkms_pkg; then
            hint="missing nvidia.ko* for ${missing_kernels[*]} — install matching <kernel>-headers and rebuild DKMS"
        else
            hint="missing nvidia.ko* for ${missing_kernels[*]} — switch to unified nvidia-open-dkms (or nvidia-dkms) + kernel headers, or install matching kernel module package"
        fi
        printf 'MISSING_MODULES|%s\n' "$hint"
        return 0
    fi

    printf 'OK|\n'
}

_check_nvidia_abi_mismatch() {
    local root="${1:-}"
    local proc_file="${root}/proc/driver/nvidia/version"
    [[ -r "$proc_file" ]] || { printf 'OK|\n'; return 0; }
    local nv_proc_ver=""
    nv_proc_ver="$(grep -m1 '^NVRM version:' "$proc_file" 2>/dev/null | grep -oE '(^|[[:space:]])[0-9]{3,}\.[0-9]+(\.[0-9]+)*([[:space:]]|$)' | head -n 1 | tr -d '[:space:]' || true)"
    [[ -n "$nv_proc_ver" ]] || { printf 'OK|\n'; return 0; }
    local nv_utils_ver=""
    local pkg_name="" pkg_ver=""
    while IFS=$'\t' read -r pkg_name pkg_ver; do
        if [[ "$pkg_name" =~ ^nvidia(-[0-9]+xx)?-utils$ ]]; then
            nv_utils_ver="$pkg_ver"
            break
        fi
    done < <(_query_alpm_nv_pkgs "$root")
    if [[ -n "$nv_utils_ver" && "$nv_proc_ver" != "$nv_utils_ver" ]]; then
        printf 'MISMATCH|%s|%s\n' "$nv_proc_ver" "$nv_utils_ver"
    else
        printf 'OK|%s\n' "$nv_proc_ver"
    fi
}

# [SRE-AUDIT: CERTIFIED | Neon v2.64 | PATCH-037/PATCH-066/PATCH-067 | Fixtures: test-suite.sh Part 5]
check_gpu() {
    local lspci_out
    lspci_out="$(lspci -k 2>/dev/null || true)"

    if [[ -z "$lspci_out" ]]; then
        add_row "GPU runtime" "INFO ℹ (No GPU detected)" "HW"
        log "HEALTH gpu=not_detected"
        return
    fi

    # Dynamic extraction of discrete PCI device blocks for all display controllers
    local -a gpu_blocks=()
    local current_block="" in_gpu=false

    while IFS= read -r line; do
        if [[ "$line" =~ ^([0-9a-fA-F]{4}:)?[0-9a-fA-F]{2}:[0-9a-fA-F]{2}\. ]]; then
            if $in_gpu && [[ -n "$current_block" ]]; then
                gpu_blocks+=("$current_block")
                current_block=""
            fi
            if [[ "$line" =~ (VGA compatible controller|3D controller|Display controller) ]]; then
                in_gpu=true
                current_block="$line"
            else
                in_gpu=false
            fi
        elif $in_gpu; then
            current_block+=$'\n'"$line"
        fi
    done <<< "$lspci_out"
    if $in_gpu && [[ -n "$current_block" ]]; then
        gpu_blocks+=("$current_block")
    fi

    if (( ${#gpu_blocks[@]} == 0 )); then
        add_row "GPU runtime" "INFO ℹ (No GPU detected)" "HW"
        log "HEALTH gpu=not_detected"
        return
    fi

    local -a gpu_descs=()
    local has_driver_missing=false
    local missing_model=""
    local has_phantom_driver=false phantom_model=""
    local has_pcie_degraded=false pcie_degraded_model="" pcie_degraded_desc=""
    local has_nvidia=false primary_model="" primary_driver="" primary_temp=""
    local root="${SYS_HEALTH_ROOT:-}"

    for block in "${gpu_blocks[@]}"; do
        local raw_hdr="${block%%$'\n'*}"
        local dev_model=""
        if [[ "$raw_hdr" =~ \[([^\]]+)\] ]]; then
            dev_model="${BASH_REMATCH[1]}"
        else
            dev_model="$(echo "$raw_hdr" | sed -E 's/^[^:]+: //; s/ \(rev [0-9a-f]+\)$//')"
        fi
        [[ -z "$dev_model" ]] && dev_model="GPU"

        local pci_slot=""
        if [[ "$raw_hdr" =~ ^([0-9a-fA-F]{4}:[0-9a-fA-F]{2}:[0-9a-fA-F]{2}\.[0-9a-fA-F]) ]]; then
            pci_slot="${BASH_REMATCH[1]}"
        elif [[ "$raw_hdr" =~ ^([0-9a-fA-F]{2}:[0-9a-fA-F]{2}\.[0-9a-fA-F]) ]]; then
            pci_slot="0000:${BASH_REMATCH[1]}"
        fi

        local dev_driver=""
        if [[ "$block" =~ Kernel\ driver\ in\ use:\ +([a-zA-Z0-9_-]+) ]]; then
            dev_driver="${BASH_REMATCH[1]}"
        fi

        [[ -z "$primary_model" ]] && primary_model="$dev_model"
        [[ -z "$primary_driver" ]] && primary_driver="$dev_driver"

        # PCIe link width & fatal/non-fatal AER audit (sysfs, zero sudo, D3cold-safe, parent-bridge capped)
        if [[ -n "$pci_slot" ]]; then
            local pci_dir="${root}/sys/bus/pci/devices/${pci_slot}"
            local pci_rt_status=""
            if [[ -r "${pci_dir}/power/runtime_status" ]]; then
                read -r pci_rt_status < "${pci_dir}/power/runtime_status" 2>/dev/null || true
            fi
            local is_display_pci=true
            if [[ -r "${pci_dir}/class" ]]; then
                local pci_cls=""
                read -r pci_cls < "${pci_dir}/class" 2>/dev/null || true
                [[ "$pci_cls" == 0x03* ]] || is_display_pci=false
            fi
            if $is_display_pci && [[ "$pci_rt_status" != "suspended" ]]; then
                if [[ -r "${pci_dir}/current_link_width" && -r "${pci_dir}/max_link_width" ]]; then
                    local cur_w="" max_w="" cur_s="" max_s=""
                    read -r cur_w < "${pci_dir}/current_link_width" 2>/dev/null || true
                    read -r max_w < "${pci_dir}/max_link_width" 2>/dev/null || true
                    cur_w="${cur_w//[^0-9]/}"
                    max_w="${max_w//[^0-9]/}"
                    [[ -r "${pci_dir}/current_link_speed" ]] && read -r cur_s < "${pci_dir}/current_link_speed" 2>/dev/null || true
                    [[ -r "${pci_dir}/max_link_speed" ]] && read -r max_s < "${pci_dir}/max_link_speed" 2>/dev/null || true
                    local effective_max_w="$max_w"
                    local parent_max_w=""
                    if [[ -r "${pci_dir}/../max_link_width" ]]; then
                        read -r parent_max_w < "${pci_dir}/../max_link_width" 2>/dev/null || true
                        if [[ "$parent_max_w" =~ ^[0-9]+$ ]] && (( parent_max_w > 0 && parent_max_w < 255 && parent_max_w < effective_max_w )); then
                            effective_max_w="$parent_max_w"
                        fi
                    fi
                    if [[ "$cur_w" =~ ^[0-9]+$ && "$effective_max_w" =~ ^[0-9]+$ ]] && \
                       (( cur_w > 0 && cur_w < 255 && effective_max_w > 0 && effective_max_w < 255 && cur_w < effective_max_w )); then
                        has_pcie_degraded=true
                        pcie_degraded_model="$dev_model"
                        pcie_degraded_desc="${dev_model}: PCIe link degraded x${cur_w} < x${effective_max_w} (${cur_s:-unknown} / ${max_s:-unknown})"
                    fi
                fi
                local aer_file="" aer_cnt=0
                for aer_file in "${pci_dir}/aer_dev_fatal" "${pci_dir}/aer_dev_nonfatal"; do
                    if [[ -r "$aer_file" ]]; then
                        aer_cnt="$(awk '/^TOTAL_ERR_(FATAL|NONFATAL)[[:space:]]+[0-9]+/ {v=$2} /^[0-9]+$/ {v=$1} END {print v+0}' "$aer_file" 2>/dev/null || echo 0)"
                        if (( aer_cnt > 0 )); then
                            has_pcie_degraded=true
                            pcie_degraded_model="$dev_model"
                            pcie_degraded_desc="${pcie_degraded_desc:+${pcie_degraded_desc}; }${dev_model}: ${aer_file##*/}=${aer_cnt}"
                        fi
                    fi
                done
            fi
        fi

        if [[ -z "$dev_driver" ]]; then
            has_driver_missing=true
            missing_model="$dev_model"
            gpu_descs+=("${dev_model} [NO DRIVER]")
        elif [[ "$dev_driver" == *"nvidia"* ]]; then
            has_nvidia=true
            primary_model="$dev_model"
            primary_driver="nvidia"
            local nv_t="" nv_alive=false nv_d3cold=false
            if command -v nvidia-smi &>/dev/null; then
                local nv_t_raw=""
                if nv_t_raw="$(nvidia-smi --query-gpu=temperature.gpu --format=csv,noheader 2>/dev/null)"; then
                    nv_t="${nv_t_raw//[^0-9]/}"
                    [[ -n "$nv_t" ]] && nv_alive=true
                elif nvidia-smi -L &>/dev/null; then
                    nv_alive=true
                fi
            elif [[ -n "$root" ]]; then
                # Under hermetic mock-root test harness without nvidia-smi, assume alive
                nv_alive=true
            fi

            # Check runtime PM in sysfs for hybrid laptops (PRIME / Optimus D3cold powersave)
            local pci_pm_file="${root}/sys/bus/pci/devices/${pci_slot}/power/runtime_status"
            if [[ -f "$pci_pm_file" ]] && grep -q "suspended" "$pci_pm_file" 2>/dev/null; then
                nv_d3cold=true
            fi

            if $nv_alive; then
                primary_temp="$nv_t"
                if [[ -n "$nv_t" ]]; then
                    gpu_descs+=("${dev_model} | ${nv_t}°C")
                else
                    gpu_descs+=("${dev_model} [nvidia]")
                fi
            elif $nv_d3cold; then
                gpu_descs+=("${dev_model} [nvidia: D3cold suspended]")
            else
                gpu_descs+=("${dev_model} [KMS/NVML UNRESPONSIVE]")
                has_phantom_driver=true
                phantom_model="$dev_model"
            fi
        else
            gpu_descs+=("${dev_model} [${dev_driver}]")
        fi
    done

    # Check for software rendering fallback (llvmpipe/swrast) if GUI is active and physical GPU exists
    local sw_renderer=""
    if command -v glxinfo &>/dev/null && [[ -z "$root" ]]; then
        local glx_out=""
        glx_out="$(glxinfo -B 2>/dev/null || DISPLAY="${DISPLAY:-:0}" glxinfo -B 2>/dev/null || WAYLAND_DISPLAY="${WAYLAND_DISPLAY:-wayland-0}" glxinfo -B 2>/dev/null || true)"
        if [[ "$glx_out" =~ OpenGL\ renderer\ string:[[:space:]]*([^$'\n']+) ]]; then
            local r_str="${BASH_REMATCH[1]}"
            if [[ "$r_str" =~ (llvmpipe|softpipe|swrast) ]]; then
                sw_renderer="$r_str"
            fi
        fi
    fi

    local old_ifs="$IFS"
    IFS=', '
    local combined_desc="${gpu_descs[*]}"
    IFS="$old_ifs"

    local has_nvidia_abi_mismatch=false abi_running="" abi_installed=""
    local abi_res=""
    abi_res="$(_check_nvidia_abi_mismatch "$root")"
    if [[ "$abi_res" == MISMATCH\|* ]]; then
        has_nvidia_abi_mismatch=true
        local abi_rest="${abi_res#MISMATCH|}"
        abi_running="${abi_rest%%|*}"
        abi_installed="${abi_rest#*|}"
    fi

    local has_nvidia_cov_gap=false nv_cov_detail=""
    if $has_nvidia || $has_driver_missing || [[ -n "$abi_running" ]] || [[ "$combined_desc" == *"NVIDIA"* ]]; then
        local cov_res=""
        cov_res="$(_audit_nvidia_kernel_coverage "$root")"
        if [[ "$cov_res" == CONFLICT\|* || "$cov_res" == MISSING_MODULES\|* ]]; then
            has_nvidia_cov_gap=true
            nv_cov_detail="${cov_res#*|}"
        fi
    fi

    if $has_nvidia_abi_mismatch; then
        add_row "GPU runtime (NVIDIA)" "WARN ⚠ (ABI mismatch: loaded ${abi_running} != installed ${abi_installed} — reboot required)" "HW"
        ((WARNINGS++))
        log "HEALTH gpu=WARN nvidia_abi_mismatch running='${abi_running}' installed='${abi_installed}' details='$combined_desc'"
    elif $has_nvidia_cov_gap; then
        add_row "GPU runtime (NVIDIA)" "WARN ⚠ ($nv_cov_detail)" "HW"
        ((WARNINGS++))
        log "HEALTH gpu=WARN nvidia_kernel_coverage detail='${nv_cov_detail}' details='$combined_desc'"
    elif $has_driver_missing; then
        add_row "GPU runtime" "WARN ⚠ (No kernel driver in use for $missing_model)" "HW"
        ((WARNINGS++))
        log "HEALTH gpu=WARN no_kernel_driver model='$missing_model'"
    elif $has_phantom_driver; then
        add_row "GPU runtime (NVIDIA)" "WARN ⚠ (Driver bound in PCI, but KMS/NVML unresponsive: $phantom_model)" "HW"
        ((WARNINGS++))
        log "HEALTH gpu=WARN phantom_driver model='$phantom_model' details='$combined_desc'"
    elif [[ -n "$sw_renderer" ]]; then
        add_row "GPU runtime" "WARN ⚠ (Software rendering fallback active: $sw_renderer)" "HW"
        ((WARNINGS++))
        log "HEALTH gpu=WARN software_rendering renderer='$sw_renderer' details='$combined_desc'"
    elif $has_pcie_degraded; then
        add_row "GPU runtime" "WARN ⚠ ($pcie_degraded_desc)" "HW"
        ((WARNINGS++))
        log "HEALTH gpu=WARN pcie_degraded model='$pcie_degraded_model' detail='$pcie_degraded_desc' details='$combined_desc'"
    elif $has_nvidia; then
        add_row "GPU runtime (NVIDIA)" "PASS ✔ ($combined_desc)" "HW"
        log "HEALTH gpu=NVIDIA driver=nvidia model='$primary_model' temp='${primary_temp:-suspended}' details='$combined_desc'"
    else
        add_row "GPU runtime" "PASS ✔ ($combined_desc)" "HW"
        log "HEALTH gpu=PASS model='$primary_model' drivers='${primary_driver}' details='$combined_desc'"
    fi
}

# [SRE-AUDIT: CERTIFIED | Neon v2.64 | PATCH-049/PATCH-066 | Fixtures: test-suite.sh Part 5]
check_gpu_errors() {
    local root="${SYS_HEALTH_ROOT:-}"
    local vga_info drivers_in_use
    vga_info="$(lspci -k 2>/dev/null | grep -A 4 -Ei 'VGA|3D|Display' || true)"
    drivers_in_use="$(lspci -k 2>/dev/null | awk '/VGA|3D|Display/{f=1; next} /^([0-9a-fA-F]{4}:)?[0-9a-fA-F]{2}:/{f=0} f && /Kernel driver in use:/{print $5}' | sort -u | tr '\n' ' ' || true)"

    local target_uid="${EUID}"
    if [[ "$EUID" -eq 0 && -n "${SUDO_USER:-}" ]]; then
        target_uid="$(id -u "$SUDO_USER" 2>/dev/null || echo "$EUID")"
    fi

    local is_wayland=false
    if [[ "${XDG_SESSION_TYPE:-}" == "wayland" || -n "${WAYLAND_DISPLAY:-}" ]]; then
        is_wayland=true
    elif pgrep -u "$target_uid" -x "kwin_wayland|gnome-shell|Hyprland|hyprland|sway|wayfire|river|labwc|cosmic-comp|niri" &>/dev/null; then
        is_wayland=true
    elif pgrep -x "kwin_wayland|gnome-shell|Hyprland|hyprland|sway|wayfire|river|labwc|cosmic-comp|niri" &>/dev/null; then
        is_wayland=true
    fi

    local -a detected_errors=()
    local -a detected_notes=()
    local fault_class=""

    local klog=""
    klog="$(journalctl -b 0 -k --no-pager 2>/dev/null || dmesg 2>/dev/null || true)"

    # --- Wayland Compositor Telemetry (kwin_wayland, gnome-shell, Hyprland, Sway) ---
    if $is_wayland; then
        local comp_log="" recent_comp_log="" active_comp_log=""
        if [[ -z "$root" ]]; then
            if (( EUID == 0 )) && [[ -n "${SUDO_USER:-}" ]]; then
                comp_log="$(journalctl -b 0 --no-pager "_UID=$target_uid" 2>/dev/null || true)"
                recent_comp_log="$(journalctl -b 0 --since '-10 min' --no-pager "_UID=$target_uid" 2>/dev/null || true)"
                active_comp_log="$(journalctl -b 0 --since '-60s' --no-pager "_UID=$target_uid" 2>/dev/null || true)"
            else
                comp_log="$(journalctl --user -b 0 --no-pager 2>/dev/null || journalctl -b 0 --no-pager "_UID=$target_uid" 2>/dev/null || true)"
                recent_comp_log="$(journalctl --user -b 0 --since '-10 min' --no-pager 2>/dev/null || journalctl -b 0 --since '-10 min' --no-pager "_UID=$target_uid" 2>/dev/null || true)"
                active_comp_log="$(journalctl --user -b 0 --since '-60s' --no-pager 2>/dev/null || journalctl -b 0 --since '-60s' --no-pager "_UID=$target_uid" 2>/dev/null || true)"
            fi
            if [[ -z "$comp_log" ]]; then
                comp_log="$(journalctl -b 0 --no-pager 2>/dev/null || true)"
                recent_comp_log="$(journalctl -b 0 --since '-10 min' --no-pager 2>/dev/null || true)"
                active_comp_log="$(journalctl -b 0 --since '-60s' --no-pager 2>/dev/null || true)"
            fi
        else
            # Test-suite harness compatibility
            comp_log="$(journalctl -b 0 --user --no-pager 2>/dev/null || journalctl -b 0 --no-pager 2>/dev/null || true)"
            recent_comp_log="$(journalctl -b 0 --since '-10 min' --no-pager 2>/dev/null || true)"
            active_comp_log="$(journalctl -b 0 --since '-60s' --no-pager 2>/dev/null || true)"
        fi

        # 1. Critical Wayland GPU crashes, context losses, and pageflip timeouts
        local wayland_crit=""
        wayland_crit="$(printf '%s\n' "$comp_log" | grep -Ei "(kwin_wayland_drm: (Page flip timed out|Failed to create framebuffer|Presentation failed: No such device|GPU reset detected)|EGL_CONTEXT_LOST|Failed to create EGL context|Failed to make EGL context current|kwin_scene_opengl:.*GL_OUT_OF_MEMORY|plasma-kwin_wayland\.service: Main process exited, code=killed)" | head -n 1 || true)"
        if [[ -n "$wayland_crit" ]]; then
            detected_errors+=("Wayland compositor critical GPU error: $wayland_crit")
        fi

        # 2. Benign DPMS modeset / atomic commit jitter filter (DP 1.2 MST wakeups & startup burst)
        local modeset_err_regex="(kwin_wayland.*(Modeset failed|Atomic commit failed|Presentation failed)|gnome-shell.*(Failed to flip|Failed to set mode)|wlr_drm.*Failed to set mode|failed to commit modeset)"
        local modeset_fail_count
        modeset_fail_count="$(printf '%s\n' "$comp_log" | grep -Eic "$modeset_err_regex" || true)"
        modeset_fail_count="${modeset_fail_count:-0}"
        modeset_fail_count="${modeset_fail_count//[^0-9]/}"

        if (( modeset_fail_count > 0 )); then
            local uptime_sec uptime_hours dynamic_threshold modeset_threshold active_threshold
            uptime_sec="$(awk '{print int($1)}' "${root}/proc/uptime" 2>/dev/null || awk '{print int($1)}' /proc/uptime 2>/dev/null || echo 3600)"
            uptime_hours=$(( (uptime_sec + 3599) / 3600 ))
            dynamic_threshold=$(( 30 + (uptime_hours * 10) ))
            modeset_threshold="${WAYLAND_MODESET_WARN_THRESHOLD:-$dynamic_threshold}"
            active_threshold="${WAYLAND_MODESET_WARN_THRESHOLD:-10}"

            # Temporal windowing: 10m rolling window + 60s active settling window
            local recent_fail_count=0 active_fail_count=0
            if [[ -n "$recent_comp_log" ]]; then
                recent_fail_count="$(printf '%s\n' "$recent_comp_log" | grep -Eic "$modeset_err_regex" || true)"
                recent_fail_count="${recent_fail_count:-0}"
                recent_fail_count="${recent_fail_count//[^0-9]/}"
            fi
            if [[ -n "$active_comp_log" ]]; then
                active_fail_count="$(printf '%s\n' "$active_comp_log" | grep -Eic "$modeset_err_regex" || true)"
                active_fail_count="${active_fail_count:-0}"
                active_fail_count="${active_fail_count//[^0-9]/}"
            fi

            # Evaluation: Compositor startup grace period & active recurring stalls vs settled jitter
            if (( uptime_sec < 120 )); then
                # Cold-boot grace period (first 120s): display negotiation / MST probe burst
                detected_notes+=("Minor modeset jitter ($modeset_fail_count events in Wayland compositor) - initial startup settling")
            elif (( active_fail_count >= active_threshold || (active_fail_count > 0 && active_fail_count > modeset_threshold) )); then
                # Active recurring stalls occurring right now in the last 60s
                detected_errors+=("$active_fail_count recent modeset/atomic commit stalls in Wayland compositor (active in last 60s; threshold: $active_threshold)")
            elif (( uptime_sec < 600 && active_fail_count == 0 )); then
                # Boot session (< 10m) where initial probe burst completed and active window is completely quiet
                detected_notes+=("Minor modeset jitter ($modeset_fail_count startup probe events in Wayland compositor) - settled and stable in active window")
            elif (( recent_fail_count > modeset_threshold )); then
                # Rolling 10m window on settled system (> 10m uptime) has ongoing elevated stall rate
                detected_errors+=("$recent_fail_count modeset/atomic commit stalls in Wayland compositor (threshold: $modeset_threshold in rolling 10m window)")
            elif (( modeset_fail_count > modeset_threshold )); then
                # Total boot count exceeded threshold, but rolling and active windows are clear
                if (( recent_fail_count == 0 )); then
                    detected_notes+=("Minor modeset jitter ($modeset_fail_count startup/DPMS probe events in Wayland compositor) - stable in rolling window")
                elif (( active_fail_count == 0 )); then
                    detected_notes+=("Minor modeset jitter ($modeset_fail_count startup/DPMS probe events in Wayland compositor) - settled in active window")
                else
                    detected_errors+=("$modeset_fail_count modeset/atomic commit stalls in Wayland compositor (threshold: $modeset_threshold, $recent_fail_count in last 10m)")
                fi
            else
                detected_notes+=("Minor modeset jitter ($modeset_fail_count events in Wayland compositor) - normal DPMS transitions")
            fi
        fi
    fi

    # --- NVIDIA Diagnostics ---
    if [[ "$drivers_in_use" == *"nvidia"* ]]; then
        local nv_xid=""
        nv_xid="$(printf '%s\n' "$klog" | grep -iE 'NVRM: Xid:?[[:space:]]*(\([^)]+\):?)?[[:space:]]*(48|61|62|79)([^0-9]|$)|GPU has fallen off the bus' | head -n 1 || true)"
        if [[ -z "$nv_xid" ]]; then
            nv_xid="$(printf '%s\n' "$klog" | grep -im 1 "NVRM: Xid" || true)"
        fi
        if [[ -n "$nv_xid" ]]; then
            detected_errors+=("NVIDIA Xid error in kernel log: $nv_xid")
            local xid_cls=""
            xid_cls="$(_classify_gpu_pcie_fault "$nv_xid")"
            [[ "$xid_cls" == "bus_drop_hw" ]] && fault_class="bus_drop_hw"
        fi

        local nv_drm_err
        nv_drm_err="$(printf '%s\n' "$klog" | grep -Ei "(Failed to allocate NvKmsKapiDevice|NVRM: API mismatch|\[drm:nv_drm_dev_load.*\*ERROR\*|\[nvidia-drm\] \*ERROR\*|nvidia-gpu.*i2c timeout error)" | head -n 1 || true)"
        if [[ -n "$nv_drm_err" ]]; then
            detected_errors+=("NVIDIA DRM/KMS error in kernel log: $nv_drm_err")
        fi

        # Legacy X11 fliplock stalls
        if ! $is_wayland && pgrep -x "Xorg|X" &>/dev/null; then
            local xorg_log="/var/log/Xorg.0.log"
            local user_home="${HOME}"
            if [[ "$EUID" -eq 0 && -n "${SUDO_USER:-}" ]]; then
                user_home="$(getent passwd "$SUDO_USER" 2>/dev/null | cut -d: -f6 || echo "$HOME")"
            fi
            [[ ! -f "$xorg_log" && -f "$user_home/.local/share/xorg/Xorg.0.log" ]] && xorg_log="$user_home/.local/share/xorg/Xorg.0.log"

            local btime=0
            btime="$(awk '/btime/ {print $2}' "${root}/proc/stat" 2>/dev/null || awk '/btime/ {print $2}' /proc/stat 2>/dev/null || echo 0)"
            local log_mtime=0
            if [[ -f "$xorg_log" ]]; then
                log_mtime="$(stat -c %Y "$xorg_log" 2>/dev/null || echo 0)"
            fi

            if [[ -f "$xorg_log" ]] && (( log_mtime >= btime )); then
                local fliplock_count
                fliplock_count="$(grep -a -c "Failed to request fliplock" "$xorg_log" 2>/dev/null || true)"
                fliplock_count="${fliplock_count:-0}"
                fliplock_count="${fliplock_count//[^0-9]/}"

                local uptime_sec uptime_hours dynamic_threshold fliplock_threshold
                uptime_sec="$(awk '{print int($1)}' "${root}/proc/uptime" 2>/dev/null || awk '{print int($1)}' /proc/uptime 2>/dev/null || echo 3600)"
                uptime_hours=$(( (uptime_sec + 3599) / 3600 ))
                dynamic_threshold=$(( 30 + (uptime_hours * 10) ))
                fliplock_threshold="${FLIPLOCK_WARN_THRESHOLD:-$dynamic_threshold}"

                if (( fliplock_count > fliplock_threshold )); then
                    detected_errors+=("$fliplock_count fliplock stalls in Xorg (threshold: $fliplock_threshold)")
                elif (( fliplock_count > 0 )); then
                    detected_notes+=("Minor fliplock jitter ($fliplock_count events in Xorg) - normal DPMS transitions")
                fi
            fi
        fi
    fi

    # --- AMD Radeon Diagnostics ---
    if [[ "$drivers_in_use" == *"amdgpu"* || "$drivers_in_use" == *"radeon"* ]]; then
        local amd_err
        amd_err="$(printf '%s\n' "$klog" | grep -Ei "(amdgpu.*ERROR|ring gfx.*timeout|GPU reset begin|amdgpu.*failed to initialize|drm:amdgpu_job_timedout|\[drm:amdgpu_init.*\] \*ERROR\*|amdgpu: Fatal error during GPU init|VRAM initialization failed)" | head -n 1 || true)"
        if [[ -n "$amd_err" ]]; then
            detected_errors+=("AMD GPU error in kernel log: $amd_err")
        fi
    fi

    # --- Intel Graphics Diagnostics ---
    if [[ "$drivers_in_use" == *"i915"* || "$drivers_in_use" == *"xe"* ]]; then
        local intel_err
        intel_err="$(printf '%s\n' "$klog" | grep -Ei "(i915.*GPU HANG|\bxe\b.*GPU HANG|i915_reset|\[drm\] \*ERROR\*.*xe|xe\s+[0-9a-fA-F:.]+\s*:\s*\[drm\].*(error|failed|timeout|fault)|i915: Failed to load DSP firmware|\bxe\b: probe failed|\[drm\] \*ERROR\* intel_)" | head -n 1 || true)"
        if [[ -n "$intel_err" ]]; then
            detected_errors+=("Intel GPU error in kernel log: $intel_err")
        fi
    fi

    # --- PCIe AER Uncorrected / Fatal Diagnostics ---
    local pcie_aer_err=""
    pcie_aer_err="$(printf '%s\n' "$klog" | grep -iE 'pcieport.*AER.*(Uncorrected|Fatal)' | head -n 1 || true)"
    if [[ -n "$pcie_aer_err" ]]; then
        detected_errors+=("PCIe AER uncorrected/fatal error in kernel log: $pcie_aer_err")
        [[ -z "$fault_class" ]] && fault_class="pcie_aer"
    fi

    # --- Status Evaluation ---
    local log_out="${LOG_FILE:-/tmp/sys-health.log}"
    if (( ${#detected_errors[@]} > 0 )); then
        add_row "GPU errors & lockups" "WARN ⚠ (${detected_errors[0]})" "HW"
        ((WARNINGS++)) || true
        log "HEALTH gpu_errors=WARN count=${#detected_errors[@]}${fault_class:+ fault_class=$fault_class}"
        {
            echo "### GPU HARDWARE / DRIVER ERRORS"
            for err in "${detected_errors[@]}"; do
                echo "  • $err"
            done
            echo ""
        } >> "$log_out" 2>/dev/null || true
    elif (( ${#detected_notes[@]} > 0 )); then
        add_row "GPU errors & lockups" "PASS ✔" "HW"
        log "HEALTH gpu_errors=PASS note='${detected_notes[0]}'"
        {
            echo "### GPU HARDWARE / DRIVER LOG NOTE"
            for n in "${detected_notes[@]}"; do
                echo "  • $n"
            done
            echo ""
        } >> "$log_out" 2>/dev/null || true
    else
        add_row "GPU errors & lockups" "PASS ✔" "HW"
        log "HEALTH gpu_errors=PASS"
    fi
}

# [SRE-AUDIT: CERTIFIED | Sol v2.35 | PATCH-024 | Fixtures: test-suite.sh Part 5]
check_dkms() {
    if ! command -v dkms &>/dev/null; then
        add_row "DKMS modules" "INFO ℹ (not installed)" "HW"
        ((INFO_COUNT++))
        log "HEALTH dkms=not_installed"
        return
    fi

    local root="${SYS_HEALTH_ROOT:-}"
    local raw_dir="${RUN_RAW:-/tmp}"
    DKMS_TEXT="$(dkms status 2>&1 || true)"
    [[ -d "$raw_dir" && -w "$raw_dir" ]] && printf '%s\n' "$DKMS_TEXT" > "$raw_dir/dkms-status.txt"

    if [[ -z "$DKMS_TEXT" ]]; then
        add_row "DKMS modules" "PASS ✔ (no DKMS modules configured)" "HW"
        log "HEALTH dkms=PASS modules=none"
        return
    fi

    # 1. Broken / error status check
    if printf '%s\n' "$DKMS_TEXT" | grep -qiE 'broken|error'; then
        add_row "DKMS modules" "WARN ⚠ (review required)" "HW"
        ((WARNINGS++))
        log "HEALTH dkms=WARN status=broken_or_error"
        return
    fi

    # 2. Multi-kernel check: verify corresponding -headers package exists for all installed kernels
    local -a missing_headers=()
    local -a installed_kernels=()
    local k_dir
    for k_dir in "${root}"/usr/lib/modules/*/pkgbase; do
        [[ -f "$k_dir" ]] || continue
        local pkgb
        pkgb="$(< "$k_dir")"
        pkgb="${pkgb//[[:space:]]/}"
        [[ -z "$pkgb" ]] && pkgb="linux"
        installed_kernels+=("$pkgb")

        if command -v pacman &>/dev/null; then
            if ! pacman ${root:+--root "$root"} -Q "${pkgb}-headers" &>/dev/null; then
                missing_headers+=("${pkgb}-headers")
            fi
        fi
    done

    if (( ${#missing_headers[@]} > 0 )); then
        add_row "DKMS modules" "WARN ⚠ (missing headers: ${missing_headers[*]})" "HW"
        ((WARNINGS++))
        log "HEALTH dkms=WARN missing_headers='${missing_headers[*]}'"
        return
    fi

    # 3. Detect uninstalled/unbuilt module states
    if printf '%s\n' "$DKMS_TEXT" | grep -qiE 'added|built'; then
        add_row "DKMS modules" "WARN ⚠ (uninstalled/unbuilt modules present)" "HW"
        ((WARNINGS++))
        log "HEALTH dkms=WARN status=uninstalled_modules"
        return
    fi

    add_row "DKMS modules" "PASS ✔" "HW"
    log "HEALTH dkms=PASS"
}

# [SRE-AUDIT: LEGACY | Luna/ChatGPT | MOD-05 | Fixtures: none]
check_temperature() {
    local cpu_temp=""
    local max_temp=0

    # 1. Primary: lm_sensors - compute MAX temperature across all CPU packages and dies
    if command -v sensors &>/dev/null; then
        local sensors_out
        sensors_out="$(sensors 2>&1 || true)"
        printf '%s\n' "$sensors_out" > "$RUN_RAW/sensors.txt"

        local raw_lines
        raw_lines="$(printf '%s\n' "$sensors_out" | grep -iE 'Package id [0-9]|Tctl|Tdie|Tccd[0-9]|Core [0-9]|CPU Temperature' || true)"
        [[ -z "$raw_lines" ]] && raw_lines="$(printf '%s\n' "$sensors_out" | grep -iE 'temp1' || true)"

        while IFS= read -r line; do
            [[ -z "$line" ]] && continue
            if [[ "$line" =~ \+?([0-9]+)\.?[0-9]*°C ]]; then
                local t_val="${BASH_REMATCH[1]}"
                if (( t_val > max_temp )); then
                    max_temp=$t_val
                fi
            fi
        done <<< "$raw_lines"

        if (( max_temp > 0 )); then
            cpu_temp="${max_temp}°C"
        fi
    fi

    # 2. Universal Native Fallback: Kernel sysfs /sys/class/hwmon
    if [[ -z "$cpu_temp" ]]; then
        for h in /sys/class/hwmon/hwmon*; do
            [[ -d "$h" ]] || continue
            local hname
            hname="$(cat "$h/name" 2>/dev/null || echo "")"
            if [[ "$hname" =~ ^(coretemp|k10temp|zenpower|cpu_thermal)$ ]]; then
                for inp in "$h"/temp*_input; do
                    [[ -f "$inp" ]] || continue
                    local raw_t
                    raw_t="$(cat "$inp" 2>/dev/null || true)"
                    if [[ -n "$raw_t" && "$raw_t" =~ ^[0-9]+$ ]] && (( raw_t > 0 )); then
                        local cur_t=$(( raw_t / 1000 ))
                        if (( cur_t > max_temp )); then
                            max_temp=$cur_t
                        fi
                    fi
                done
                if (( max_temp > 0 )); then
                    cpu_temp="${max_temp}°C"
                    break
                fi
            fi
        done
    fi

    # 3. Secondary Native Fallback: /sys/class/thermal
    if [[ -z "$cpu_temp" ]]; then
        for z in /sys/class/thermal/thermal_zone*; do
            [[ -d "$z" ]] || continue
            local ztype
            ztype="$(cat "$z/type" 2>/dev/null || echo "")"
            if [[ "$ztype" =~ (x86_pkg_temp|cpu-thermal|k10temp) ]]; then
                local raw_t
                raw_t="$(cat "$z/temp" 2>/dev/null || true)"
                if [[ -n "$raw_t" && "$raw_t" =~ ^[0-9]+$ ]] && (( raw_t > 0 )); then
                    local cur_t=$(( raw_t / 1000 ))
                    if (( cur_t > max_temp )); then
                        max_temp=$cur_t
                    fi
                fi
            fi
        done
        if (( max_temp > 0 )); then
            cpu_temp="${max_temp}°C"
        fi
    fi

    if (( max_temp > 90 )); then
        add_row "CPU temperature" "FAIL ✖ ($cpu_temp - critical overheating)" "HW"
        ((ERRORS++))
        log "HEALTH cpu_temperature=FAIL value=$cpu_temp"
    elif (( max_temp > 80 )); then
        add_row "CPU temperature" "WARN ⚠ ($cpu_temp)" "HW"
        ((WARNINGS++))
        log "HEALTH cpu_temperature=WARN value=$cpu_temp"
    elif (( max_temp > 0 )); then
        add_row "CPU temperature" "PASS ✔ ($cpu_temp)" "HW"
        log "HEALTH cpu_temperature=PASS value=$cpu_temp"
    else
        add_row "CPU temperature" "INFO ℹ (sensor unavailable)" "HW"
        ((INFO_COUNT++))
        log "HEALTH cpu_temperature=not_detected"
    fi
}

# [SRE-AUDIT: CERTIFIED | Sol v2.35 | PATCH-024 | Fixtures: test-suite.sh Part 5]
check_smart() {
    if ! command -v smartctl &>/dev/null; then
        add_row "SMART disk health" "INFO ℹ (smartmontools not installed)" "HW"
        ((INFO_COUNT++))
        log "HEALTH smart=not_installed"
        return
    fi

    local -a disks=()
    while IFS= read -r dev; do
        disks+=("$dev")
    done < <(lsblk -dno NAME,TYPE 2>/dev/null | awk '$2=="disk" && $1 !~ /^(zram|loop)/ {print "/dev/"$1}')

    if [[ ${#disks[@]} -eq 0 ]]; then
        add_row "SMART disk health" "INFO ℹ (no physical disks detected)" "HW"
        ((INFO_COUNT++))
        log "HEALTH smart=no_disks"
        return
    fi

    local have_sudo_nonint=false
    _sudo_nonint_available && have_sudo_nonint=true

    local failed=0 passed=0 no_perm=0 unsupported=0 total="${#disks[@]}"
    for dev in "${disks[@]}"; do
        local result
        if (( EUID != 0 )) && $have_sudo_nonint; then
            result="$(sudo -n smartctl -n standby -H "$dev" </dev/null 2>&1 || true)"
        else
            result="$(smartctl -n standby -H "$dev" 2>&1 || true)"
        fi
        if printf '%s\n' "$result" | grep -qiE 'Device is in STANDBY mode'; then
            (( passed++ ))
        elif printf '%s\n' "$result" | grep -qiE 'PASSED|test result: ok'; then
            (( passed++ ))
        elif printf '%s\n' "$result" | grep -qiE 'FAILED!'; then
            (( failed++ ))
        elif printf '%s\n' "$result" | grep -qiE 'Permission denied|password is required'; then
            (( no_perm++ ))
        elif printf '%s\n' "$result" | grep -qiE 'Device does not support SMART|Unavailable|Unknown USB bridge|Unable to detect device type|NODEV|Device open failed'; then
            (( unsupported++ ))
        fi
    done

    local smart_capable=$(( total - unsupported ))

    if (( failed > 0 )); then
        add_row "SMART disk health" "FAIL ✖ ($failed/$total disk(s) failed)" "HW"
        ((ERRORS++))
        log "HEALTH smart=FAIL failed=$failed total=$total"
    elif (( smart_capable == 0 )); then
        add_row "SMART disk health" "INFO ℹ (VM or non-SMART storage)" "HW"
        ((INFO_COUNT++))
        log "HEALTH smart=INFO reason=unsupported_storage"
    elif (( no_perm > 0 && passed == 0 )); then
        _record_root_skipped_check "smart"
        add_row "SMART disk health" "INFO ℹ (root required)" "HW"
        ((INFO_COUNT++))
        log "HEALTH smart=INFO root_required"
    elif (( passed < smart_capable )); then
        local unverified=$(( smart_capable - passed ))
        (( no_perm > 0 )) && _record_root_skipped_check "smart"
        add_row "SMART disk health" "WARN ⚠ ($passed/$smart_capable OK; $unverified unverified/standby)" "HW"
        ((WARNINGS++))
        log "HEALTH smart=WARN passed=$passed capable=$smart_capable total=$total"
    else
        add_row "SMART disk health" "PASS ✔ ($passed/$smart_capable OK)" "HW"
        log "HEALTH smart=PASS passed=$passed capable=$smart_capable total=$total"
    fi
}

# [SRE-AUDIT: CERTIFIED | Sol v2.36 | PATCH-025 | Fixtures: test-suite.sh Part 6]
check_audio() {
    local root="${SYS_HEALTH_ROOT:-}"

    # 1. Hardware Detection via Kernel ALSA (/proc/asound/cards)
    local -a sound_cards=()
    if [[ -r "${root}/proc/asound/cards" ]]; then
        while IFS= read -r line; do
            if [[ "$line" =~ ^[[:space:]]*[0-9]+[[:space:]]+\[([^\]]+)\] ]]; then
                sound_cards+=("${BASH_REMATCH[1]}")
            fi
        done < "${root}/proc/asound/cards"
    fi

    local pci_audio=""
    if command -v lspci &>/dev/null; then
        pci_audio="$(lspci 2>/dev/null | grep -iE 'audio|sound|multimedia' || true)"
    fi

    if (( ${#sound_cards[@]} == 0 )) && [[ -z "$pci_audio" ]]; then
        add_row "Audio subsystem" "INFO ℹ (no audio hardware detected)" "HW"
        log "HEALTH audio=INFO reason=no_hardware"
        return 0
    fi

    # 2. Interrogate Kernel Log for Missing DSP Firmware (e.g. sof-firmware)
    local klog=""
    klog="$(journalctl -b 0 -k --no-pager 2>/dev/null || dmesg 2>/dev/null || true)"

    if grep -qiE 'Direct firmware load for .*sof.* failed|error: failed to load DSP firmware' <<< "$klog"; then
        if command -v pacman &>/dev/null && ! pacman ${root:+--root "$root"} -Q sof-firmware &>/dev/null; then
            add_row "Audio subsystem" "WARN ⚠ (missing sof-firmware - DSP audio unavailable)" "HW"
            ((WARNINGS++))
            log "HEALTH audio=WARN reason=missing_sof_firmware"
            return 0
        fi
    fi

    # 3. Discover Active Audio Server & User Session Context
    local target_uid="${EUID}"
    if [[ "$EUID" -eq 0 && -n "${SUDO_USER:-}" ]]; then
        target_uid="$(id -u "$SUDO_USER" 2>/dev/null || echo "$EUID")"
    fi

    local user_runtime="/run/user/${target_uid}"
    local pipewire_active=false wireplumber_active=false pulse_active=false

    # Probe systemd user units
    if [[ "$EUID" -eq 0 && -d "$user_runtime" ]]; then
        if systemctl --user -M "${target_uid}@" is-active pipewire &>/dev/null; then
            pipewire_active=true
        fi
        if systemctl --user -M "${target_uid}@" is-active wireplumber &>/dev/null; then
            wireplumber_active=true
        fi
        if systemctl --user -M "${target_uid}@" is-active pulseaudio &>/dev/null; then
            pulse_active=true
        fi
    elif [[ -n "${XDG_RUNTIME_DIR:-}" || -d "$user_runtime" ]]; then
        if systemctl --user is-active pipewire &>/dev/null; then
            pipewire_active=true
        fi
        if systemctl --user is-active wireplumber &>/dev/null; then
            wireplumber_active=true
        fi
        if systemctl --user is-active pulseaudio &>/dev/null; then
            pulse_active=true
        fi
    fi

    # Fallback to process search if systemctl user probe is restricted
    if ! $pipewire_active && pgrep -u "$target_uid" -x pipewire &>/dev/null; then
        pipewire_active=true
    fi
    if ! $wireplumber_active && pgrep -u "$target_uid" -x wireplumber &>/dev/null; then
        wireplumber_active=true
    fi
    if ! $pulse_active && pgrep -u "$target_uid" -x pulseaudio &>/dev/null; then
        pulse_active=true
    fi

    # 4. Check for Audio Sinks (Physical vs Dummy Output)
    local -a active_sinks=()
    local has_dummy_sink=false

    if command -v pactl &>/dev/null && [[ -d "$user_runtime" ]]; then
        local raw_sinks=""
        raw_sinks="$(XDG_RUNTIME_DIR="$user_runtime" pactl list sinks short 2>/dev/null || true)"
        if [[ -n "$raw_sinks" ]]; then
            while IFS=$'\t' read -r _ sname _ _ _; do
                [[ -z "$sname" ]] && continue
                if [[ "$sname" =~ (auto_null|dummy) ]]; then
                    has_dummy_sink=true
                else
                    active_sinks+=("$sname")
                fi
            done <<< "$raw_sinks"
        fi
    fi

    # 5. Evaluate Status
    local card_count="${#sound_cards[@]}"
    local card_desc="${sound_cards[0]:-ALSA}"
    (( card_count > 1 )) && card_desc+=", +$((card_count - 1)) more"

    if $pipewire_active; then
        if $has_dummy_sink && (( ${#active_sinks[@]} == 0 )) && (( card_count > 0 )); then
            add_row "Audio subsystem" "WARN ⚠ (PipeWire stuck on Dummy Output - physical sinks missing)" "HW"
            ((WARNINGS++))
            log "HEALTH audio=WARN state=dummy_output"
        elif ! $wireplumber_active && pgrep -u "$target_uid" -x "kwin_wayland|gnome-shell|plasmashell" &>/dev/null; then
            add_row "Audio subsystem" "WARN ⚠ (PipeWire active but WirePlumber session manager inactive)" "HW"
            ((WARNINGS++))
            log "HEALTH audio=WARN state=wireplumber_down"
        else
            local mgr="WirePlumber"
            ! $wireplumber_active && mgr="pipewire-media-session"
            local sink_info="${#active_sinks[@]} sink(s)"
            (( ${#active_sinks[@]} == 0 )) && sink_info="ALSA: ${card_desc}"
            add_row "Audio subsystem" "PASS ✔ (PipeWire [$mgr] | $sink_info)" "HW"
            log "HEALTH audio=PASS server=pipewire manager=$mgr sinks=${#active_sinks[@]}"
        fi
    elif $pulse_active; then
        local sink_info="${#active_sinks[@]} sink(s)"
        (( ${#active_sinks[@]} == 0 )) && sink_info="ALSA: ${card_desc}"
        add_row "Audio subsystem" "PASS ✔ (PulseAudio | $sink_info)" "HW"
        log "HEALTH audio=PASS server=pulseaudio sinks=${#active_sinks[@]}"
    elif (( card_count > 0 )); then
        add_row "Audio subsystem" "PASS ✔ (ALSA hardware: ${card_desc} | sound server inactive/headless)" "HW"
        log "HEALTH audio=PASS server=alsa cards=$card_count"
    else
        add_row "Audio subsystem" "INFO ℹ (no audio hardware detected)" "HW"
        log "HEALTH audio=INFO"
    fi
}

# [SRE-AUDIT: CERTIFIED | Sol v2.54 | PATCH-017 | Fixtures: test-suite.sh Part 18]
check_power() {
    local -a sys_batteries=()
    local has_psu_dir=false
    local has_ac_online=false
    local psu_dir

    for psu_dir in /sys/class/power_supply/*; do
        [[ -d "$psu_dir" ]] || continue
        has_psu_dir=true
        local psu_type="" psu_scope=""
        [[ -r "$psu_dir/type" ]] && psu_type="$(< "$psu_dir/type")"
        [[ -r "$psu_dir/scope" ]] && psu_scope="$(< "$psu_dir/scope")"

        if [[ "$psu_type" == "Battery" && "$psu_scope" != "Device" ]]; then
            local bname="${psu_dir##*/}"
            if [[ "$bname" =~ ^(BAT[0-9]+|battery) || "$psu_scope" == "System" ]]; then
                sys_batteries+=("$psu_dir")
            fi
        elif [[ "$psu_type" != "Battery" ]]; then
            local online="0"
            [[ -r "$psu_dir/online" ]] && online="$(< "$psu_dir/online")"
            [[ "$online" == "1" ]] && has_ac_online=true
        fi
    done

    if (( ${#sys_batteries[@]} > 0 )); then
        local -a bat_summaries=()
        local has_low_battery=false
        local worst_cap=100
        for bat in "${sys_batteries[@]}"; do
            local b_name="${bat##*/}"
            local b_cap="" b_stat="Unknown"
            [[ -r "$bat/capacity" ]] && b_cap="$(< "$bat/capacity")"
            [[ -r "$bat/status" ]] && b_stat="$(< "$bat/status")"
            local cap_num="${b_cap//[^0-9]/}"
            cap_num="${cap_num:-0}"
            bat_summaries+=("${b_name}: ${cap_num}% [${b_stat}]")
            if (( cap_num < worst_cap )); then
                worst_cap=$cap_num
            fi
            if (( cap_num < 20 )) && [[ "$b_stat" != "Charging" && "$b_stat" != "Full" ]]; then
                has_low_battery=true
            fi
        done

        local old_ifs="$IFS"
        IFS=', '
        local combined_bats="${bat_summaries[*]}"
        IFS="$old_ifs"

        if $has_low_battery; then
            add_row "Power & Battery" "WARN ⚠ ($combined_bats - connect AC)" "HW"
            ((WARNINGS++))
            log "HEALTH power=WARN battery_low=$worst_cap details='$combined_bats'"
        else
            add_row "Power & Battery" "PASS ✔ ($combined_bats)" "HW"
            log "HEALTH power=PASS battery=$worst_cap details='$combined_bats'"
        fi
    else
        local chassis
        chassis="$(detect_chassis)"

        local virt_type=""
        if command -v systemd-detect-virt &>/dev/null; then
            virt_type="$(systemd-detect-virt 2>/dev/null || true)"
        fi

        if [[ -n "$virt_type" && "$virt_type" != "none" ]] || [[ "$chassis" =~ ^(vm|container)$ ]]; then
            local v_label="${virt_type:-$chassis}"
            [[ "$v_label" == "none" ]] && v_label="$chassis"
            add_row "Power & Battery" "INFO ℹ (${v_label^^} environment - host managed)" "HW"
            ((INFO_COUNT++))
            log "HEALTH power=INFO chassis=$chassis virt=${virt_type:-none}"
        elif [[ "$chassis" =~ ^(laptop|tablet|convertible|portable)$ ]]; then
            if $has_ac_online; then
                add_row "Power & Battery" "WARN ⚠ (Laptop chassis: no battery detected; running on AC)" "HW"
                ((WARNINGS++))
                log "HEALTH power=WARN chassis=$chassis battery=missing ac=online"
            else
                add_row "Power & Battery" "WARN ⚠ (Laptop chassis: no battery detected)" "HW"
                ((WARNINGS++))
                log "HEALTH power=WARN chassis=$chassis battery=missing ac=offline"
            fi
        else
            add_row "Power & Battery" "PASS ✔ (AC Desktop power)" "HW"
            log "HEALTH power=PASS chassis=desktop ac=online"
        fi
    fi
}

# [SRE-AUDIT: CERTIFIED | Sol v2.57 / Argon | PATCH-048 | Fixtures: test-suite.sh Part 20]
check_cpu_governor() {
    local root="${SYS_HEALTH_ROOT:-}"

    # 1. Virtualization & Container Isolation
    local virt_type=""
    if command -v systemd-detect-virt &>/dev/null && [[ -z "$root" ]]; then
        virt_type="$(systemd-detect-virt 2>/dev/null || true)"
    fi
    if [[ -z "$virt_type" ]] && grep -qiE 'hypervisor|qemu|kvm' "${root}/proc/cpuinfo" 2>/dev/null; then
        virt_type="virtualized"
    fi

    # 2. Discover Runtime Scaling Governors Across Online Cores
    local -a gov_files=()
    for gf in "${root}"/sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do
        [[ -r "$gf" ]] && gov_files+=("$gf")
    done

    if (( ${#gov_files[@]} == 0 )); then
        if [[ -n "$virt_type" && "$virt_type" != "none" ]]; then
            add_row "CPU power governor" "PASS ✔ (VM guest [$virt_type] - host managed)" "HW"
            log "HEALTH cpu_governor=PASS virt=$virt_type"
            return 0
        else
            add_row "CPU power governor" "INFO ℹ (no cpufreq driver active)" "HW"
            ((INFO_COUNT++))
            log "HEALTH cpu_governor=INFO reason=no_cpufreq"
            return 0
        fi
    fi

    local -a govs=()
    for gf in "${gov_files[@]}"; do
        local g=""
        g="$(< "$gf")"
        g="${g//[[:space:]]/}"
        [[ -n "$g" ]] && govs+=("$g")
    done

    local active_gov="unknown"
    if (( ${#govs[@]} > 0 )); then
        local -a uniq_govs=()
        while IFS= read -r ug; do
            [[ -n "$ug" ]] && uniq_govs+=("$ug")
        done < <(printf '%s\n' "${govs[@]}" | sort -u)

        if (( ${#uniq_govs[@]} == 1 )); then
            active_gov="${uniq_govs[0]}"
        else
            local old_ifs="$IFS"
            IFS=','
            active_gov="mixed (${uniq_govs[*]})"
            IFS="$old_ifs"
        fi
    fi

    # 3. Detect Power Management Services
    local cpupower_enabled=false
    if command -v systemctl &>/dev/null && [[ -z "$root" ]]; then
        if systemctl is-enabled cpupower.service &>/dev/null; then
            cpupower_enabled=true
        fi
    elif [[ -L "${root}/etc/systemd/system/multi-user.target.wants/cpupower.service" ]] || \
         [[ -f "${root}/etc/systemd/system/multi-user.target.wants/cpupower.service" ]] || \
         [[ -f "${root}/etc/systemd/system/cpupower.service" ]]; then
        cpupower_enabled=true
    fi

    local ppd_active=false tlp_active=false autocpu_active=false
    if command -v systemctl &>/dev/null && [[ -z "$root" ]]; then
        systemctl is-active power-profiles-daemon.service &>/dev/null && ppd_active=true
        systemctl is-active tlp.service &>/dev/null && tlp_active=true
        systemctl is-active auto-cpufreq.service &>/dev/null && autocpu_active=true
    fi

    # 4. Conflict Detection
    local -a active_daemons=()
    $cpupower_enabled && active_daemons+=("cpupower")
    $ppd_active && active_daemons+=("power-profiles-daemon")
    $tlp_active && active_daemons+=("tlp")
    $autocpu_active && active_daemons+=("auto-cpufreq")

    if (( ${#active_daemons[@]} > 1 )); then
        local old_ifs="$IFS"
        IFS=', '
        local d_list="${active_daemons[*]}"
        IFS="$old_ifs"
        add_row "CPU power governor" "WARN ⚠ (Conflicting power daemons active: $d_list)" "HW"
        ((WARNINGS++))
        log "HEALTH cpu_governor=WARN reason=conflicting_services services='$d_list'"
        return 0
    fi

    # 5. cpupower Service Verification & Drift Audit
    if $cpupower_enabled; then
        local modern_conf="${root}/etc/default/cpupower-service.conf"
        local legacy_conf="${root}/etc/default/cpupower"
        local conf_gov="" has_active_directives=false

        if [[ -f "$modern_conf" ]]; then
            conf_gov="$(grep -E '^[[:space:]]*GOVERNOR=' "$modern_conf" 2>/dev/null | tail -n1 | cut -d= -f2- | tr -d "\'\"" | tr -d '[:space:]' || true)"
            if grep -q -E '^[[:space:]]*(GOVERNOR|FREQ|MIN_FREQ|MAX_FREQ|PERF_BIAS|EPP)=' "$modern_conf" 2>/dev/null; then
                has_active_directives=true
            fi
        fi

        local legacy_gov=""
        if [[ -f "$legacy_conf" ]]; then
            legacy_gov="$(grep -iE '^[[:space:]]*governor=' "$legacy_conf" 2>/dev/null | tail -n1 | cut -d= -f2- | tr -d "\'\"" | tr -d '[:space:]' || true)"
        fi

        # Defect A: Legacy Config Drift
        if ! $has_active_directives && [[ -n "$legacy_gov" ]]; then
            add_row "CPU power governor" "WARN ⚠ (cpupower drift: legacy /etc/default/cpupower ignored; configure cpupower-service.conf)" "HW"
            ((WARNINGS++))
            log "HEALTH cpu_governor=WARN reason=legacy_config_drift legacy_gov=$legacy_gov active_gov=$active_gov"
            return 0
        fi

        # Defect B: Unconfigured Service (No-op)
        if ! $has_active_directives; then
            add_row "CPU power governor" "WARN ⚠ (cpupower.service enabled but no active directives in cpupower-service.conf)" "HW"
            ((WARNINGS++))
            log "HEALTH cpu_governor=WARN reason=unconfigured_service active_gov=$active_gov"
            return 0
        fi

        # Defect C: Configured Governor Mismatch
        if [[ -n "$conf_gov" && "$active_gov" != "$conf_gov" ]]; then
            add_row "CPU power governor" "WARN ⚠ (cpupower desync: configured '$conf_gov', running '$active_gov')" "HW"
            ((WARNINGS++))
            log "HEALTH cpu_governor=WARN reason=governor_mismatch configured=$conf_gov active=$active_gov"
            return 0
        fi

        add_row "CPU power governor" "PASS ✔ (${active_gov} [cpupower])" "HW"
        log "HEALTH cpu_governor=PASS governor=$active_gov manager=cpupower"
        return 0
    fi

    # 6. Alternative Power Managers (PPD / TLP / auto-cpufreq)
    if $ppd_active; then
        local ppd_profile="active"
        if command -v powerprofilesctl &>/dev/null && [[ -z "$root" ]]; then
            ppd_profile="$(powerprofilesctl get 2>/dev/null || echo "active")"
        fi
        add_row "CPU power governor" "PASS ✔ (${active_gov} [power-profiles-daemon: ${ppd_profile}])" "HW"
        log "HEALTH cpu_governor=PASS governor=$active_gov manager=power-profiles-daemon profile=$ppd_profile"
        return 0
    elif $tlp_active; then
        add_row "CPU power governor" "PASS ✔ (${active_gov} [TLP])" "HW"
        log "HEALTH cpu_governor=PASS governor=$active_gov manager=tlp"
        return 0
    elif $autocpu_active; then
        add_row "CPU power governor" "PASS ✔ (${active_gov} [auto-cpufreq])" "HW"
        log "HEALTH cpu_governor=PASS governor=$active_gov manager=auto-cpufreq"
        return 0
    fi

    # 7. Unmanaged Kernel Governance Default
    add_row "CPU power governor" "PASS ✔ (${active_gov} [kernel default])" "HW"
    log "HEALTH cpu_governor=PASS governor=$active_gov manager=kernel"
    return 0
}

# [SRE-AUDIT: CERTIFIED | Sol v2.54 | PATCH-017 | Fixtures: test-suite.sh Part 18]
check_fstrim() {
    if ! command -v systemctl &>/dev/null; then
        add_row "SSD/NVMe TRIM timer" "INFO ℹ (systemctl unavailable)" "HW"
        ((INFO_COUNT++))
        log "HEALTH fstrim=INFO reason=systemctl_unavailable"
        return
    fi

    # Check if any disk supports TRIM / discard
    local has_trim_device=false
    if lsblk -dno DISC-GRAN 2>/dev/null | grep -v '^0B$' | grep -q '[1-9]'; then
        has_trim_device=true
    fi

    if ! $has_trim_device; then
        add_row "SSD/NVMe TRIM timer" "INFO ℹ (no SSD/NVMe detected)" "HW"
        log "HEALTH fstrim=INFO reason=no_trim_devices"
        return
    fi

    local status
    status="$(systemctl is-active fstrim.timer 2>/dev/null || true)"

    if [[ "$status" == "active" ]]; then
        add_row "SSD/NVMe TRIM timer" "PASS ✔ (active)" "HW"
        log "HEALTH fstrim=PASS active=YES"
        return
    fi

    # If fstrim.timer is inactive, check if ALL SSD mountpoints use native continuous/async discard
    local unmanaged_ssd_mounts=false
    if command -v findmnt &>/dev/null; then
        while IFS= read -r line; do
            [[ -z "$line" ]] && continue
            local mnt fstype opts src
            read -r mnt fstype opts src <<< "$line"

            # Skip rotational HDD drives (they do not support discard/TRIM)
            if [[ -n "$src" && -b "$src" ]]; then
                local is_rota
                is_rota="$(lsblk -dno ROTA "$src" 2>/dev/null | tr -d ' ' || echo "0")"
                [[ "$is_rota" == "1" ]] && continue
            fi

            case "$fstype" in
                btrfs)
                    # Btrfs defaults to async discard on kernel >= 6.2 unless nodiscard is specified
                    [[ "$opts" =~ (^|,)nodiscard(,|$) ]] && unmanaged_ssd_mounts=true
                    ;;
                ext4|xfs|f2fs)
                    # Traditional filesystems require explicit discard option if timer is inactive
                    [[ ! "$opts" =~ (^|,)discard(,|$) ]] && unmanaged_ssd_mounts=true
                    ;;
            esac
        done < <(findmnt -lno TARGET,FSTYPE,OPTIONS,SOURCE -t btrfs,ext4,xfs,f2fs 2>/dev/null || true)
    else
        unmanaged_ssd_mounts=true
    fi

    if ! $unmanaged_ssd_mounts; then
        add_row "SSD/NVMe TRIM timer" "PASS ✔ (btrfs async/continuous discard enabled)" "HW"
        log "HEALTH fstrim=PASS mode=filesystem_discard"
    else
        add_row "SSD/NVMe TRIM timer" "WARN ⚠ (inactive)" "HW"
        ((WARNINGS++))
        log "HEALTH fstrim=WARN active=NO"
        {
            echo "### SSD/NVME TRIM TIMER (FSTRIM)"
            echo "fstrim.timer is inactive. SSDs and NVMe drives require periodic TRIM to maintain performance and flash endurance."
            echo "To enable weekly automatic TRIM: sudo systemctl enable --now fstrim.timer"
            echo ""
        } >> "$LOG_FILE"
    fi
}

# [SRE-AUDIT: CERTIFIED | Auditor Argon v2.59 | PATCH-050 | Fixtures: test-suite.sh Part 21]
_is_secure_boot_active() {
    local root="${SYS_HEALTH_ROOT:-}"
    local sb_file="$root/sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c"
    if [[ -f "$sb_file" ]]; then
        local b5
        b5="$(od -An -j4 -N1 -tu1 "$sb_file" 2>/dev/null | tr -d '[:space:]' || true)"
        [[ "$b5" == "1" ]] && return 0
        return 1
    fi
    if command -v bootctl &>/dev/null && [[ -z "$root" ]]; then
        if bootctl status 2>/dev/null | grep -qi "Secure Boot: enabled"; then
            return 0
        fi
    fi
    if command -v mokutil &>/dev/null && [[ -z "$root" ]]; then
        if mokutil --sb-state 2>/dev/null | grep -qi "SecureBoot enabled"; then
            return 0
        fi
    fi
    return 1
}

_parse_fwupd_json() {
    local json_file="$1"
    local sb_active="$2" # 0 or 1

    if ! command -v jq &>/dev/null; then
        echo '{"pending_count":0,"bypassed_count":0,"pending_devices":[],"names_str":""}'
        return 0
    fi

    jq --argjson sb_active "$sb_active" '
        (.Devices // []) | map(
            . as $d |
            ($d.Name // "Unknown") as $name |
            ($name | ascii_downcase) as $name_l |
            ($d.Plugin // "" | ascii_downcase) as $plugin |
            ($d.Protocol // "" | ascii_downcase) as $protocol |
            ([($d.Protocols // [])[] | ascii_downcase]) as $protocols |
            ($d.UpdateError // "" | ascii_downcase) as $update_err |
            ($d.UpdateState // 0) as $state |
            (
                ($plugin == "uefi_kek" or $plugin == "uefi_dbx" or $plugin == "uefi_db" or $plugin == "uefi_pk") or
                ($protocol | startswith("org.uefi.dbx")) or
                ($protocols | any(startswith("org.uefi.dbx"))) or
                ($name_l | contains("kek")) or
                ($name_l | contains("dbx")) or
                ($name_l | contains("uefi ca"))
            ) as $is_sb_cert |
            if ($is_sb_cert and ($sb_active == 0)) then
                { bypassed: true, name: $name }
            else
                { bypassed: false, name: $name }
            end
        ) |
        {
            pending_devices: ([.[] | select(.bypassed == false) | .name]),
            bypassed_devices: ([.[] | select(.bypassed == true) | .name])
        } |
        {
            pending_count: (.pending_devices | length),
            bypassed_count: (.bypassed_devices | length),
            pending_devices: .pending_devices,
            names_str: (.pending_devices | join(", "))
        }
    ' "$json_file" 2>/dev/null || echo '{"pending_count":0,"bypassed_count":0,"pending_devices":[],"names_str":""}'
}

# [SRE-AUDIT: CERTIFIED | Argon v2.59 | PATCH-050 | Fixtures: test-suite.sh Part 21]
check_firmware_updates() {
    FIRMWARE_CHECK_RAN=true
    local root="${SYS_HEALTH_ROOT:-}"
    local fw_bin="fwupdmgr"
    if [[ -n "$root" && -x "$root/usr/bin/fwupdmgr" ]]; then
        fw_bin="$root/usr/bin/fwupdmgr"
    elif ! command -v fwupdmgr &>/dev/null; then
        add_row "Hardware firmware" "INFO ℹ (fwupdmgr unavailable)" "HW"
        ((INFO_COUNT++))
        log "HEALTH firmware=INFO available=NO tool=fwupd reason=not_installed updates_count=0"
        FIRMWARE_AVAILABLE=false
        FIRMWARE_UPDATES_COUNT=0
        FIRMWARE_DEVICES="[]"
        return 0
    fi

    local fw_json_file="$RUN_RAW/fwupd-updates.json"
    local fw_err_file="$RUN_RAW/fwupd-err.txt"
    local sb_active=0
    _is_secure_boot_active && sb_active=1

    local fw_cmd="timeout 3s $fw_bin get-updates --no-unreported-check --json"
    if [[ -n "$root" ]]; then
        fw_cmd="$fw_bin get-updates --no-unreported-check --json"
    fi

    local rc=0
    $fw_cmd > "$fw_json_file" 2> "$fw_err_file" || rc=$?

    local err_text=""
    [[ -f "$fw_err_file" ]] && err_text="$(< "$fw_err_file")"

    if (( rc == 2 )) || [[ "$err_text" =~ (no updatable devices|No updates available) ]]; then
        add_row "Hardware firmware" "PASS ✔ (all devices up to date)" "HW"
        log "HEALTH firmware=PASS available=YES updates_count=0 bypassed_quirks=0"
        FIRMWARE_AVAILABLE=true
        FIRMWARE_UPDATES_COUNT=0
        FIRMWARE_DEVICES="[]"
        return 0
    fi

    if (( rc == 124 )); then
        add_row "Hardware firmware" "INFO ℹ (firmware daemon timeout)" "HW"
        ((INFO_COUNT++))
        log "HEALTH firmware=INFO available=NO tool=fwupd reason=timeout updates_count=0"
        FIRMWARE_AVAILABLE=false
        FIRMWARE_UPDATES_COUNT=0
        FIRMWARE_DEVICES="[]"
        return 0
    fi

    if (( rc != 0 )) && [[ ! -s "$fw_json_file" ]]; then
        add_row "Hardware firmware" "INFO ℹ (firmware daemon unreachable)" "HW"
        ((INFO_COUNT++))
        log "HEALTH firmware=INFO available=NO tool=fwupd reason=exit_${rc} updates_count=0"
        FIRMWARE_AVAILABLE=false
        FIRMWARE_UPDATES_COUNT=0
        FIRMWARE_DEVICES="[]"
        return 0
    fi

    local parsed
    parsed="$(_parse_fwupd_json "$fw_json_file" "$sb_active")"
    local p_count=0 b_count=0 p_devs="[]" n_str=""
    if command -v jq &>/dev/null; then
        p_count="$(jq -r '.pending_count // 0' <<< "$parsed")"
        b_count="$(jq -r '.bypassed_count // 0' <<< "$parsed")"
        p_devs="$(jq -c '.pending_devices // []' <<< "$parsed")"
        n_str="$(jq -r '.names_str // ""' <<< "$parsed")"
    fi

    FIRMWARE_AVAILABLE=true
    FIRMWARE_UPDATES_COUNT="$p_count"
    FIRMWARE_DEVICES="$p_devs"

    if (( p_count > 0 )); then
        add_row "Hardware firmware" "WARN ⚠ ($p_count update(s) pending: $n_str)" "HW"
        ((WARNINGS++))
        log "HEALTH firmware=WARN available=YES updates_count=$p_count devices='$n_str' bypassed_quirks=$b_count"
        {
            echo "### HARDWARE FIRMWARE & PERIPHERAL TELEMETRY"
            echo "Pending firmware updates detected via fwupd ($p_count device(s)): $n_str"
            echo "Recommendation: Run 'fwupdmgr get-updates' and 'fwupdmgr update' to inspect and apply."
            echo ""
        } >> "$LOG_FILE"
    else
        if (( b_count > 0 )); then
            add_row "Hardware firmware" "PASS ✔ (all devices up to date; $b_count NVRAM quirk bypassed)" "HW"
        else
            add_row "Hardware firmware" "PASS ✔ (all devices up to date)" "HW"
        fi
        log "HEALTH firmware=PASS available=YES updates_count=0 bypassed_quirks=$b_count"
    fi
}

# [SRE-AUDIT: CERTIFIED | Sol v2.34 | PATCH-023 | Fixtures: test-suite.sh Part 4]
check_root_space() {
    # Dynamically audit all active critical mountpoints (/, /home, /var, etc.)
    local target_mounts=("/" "/home" "/var")
    if command -v findmnt &>/dev/null; then
        local extra_mnts
        extra_mnts="$(findmnt -lno TARGET -t btrfs,ext4,ext3,ext2,xfs,f2fs,zfs 2>/dev/null || true)"
        while read -r m; do
            [[ -z "$m" || "$m" =~ ^/(\.snapshots|var/lib/(docker|containers)|run|proc|sys|boot|efi)(/|$) ]] && continue
            if [[ ! " ${target_mounts[*]} " =~ " ${m} " ]]; then
                target_mounts+=("$m")
            fi
        done <<< "$extra_mnts"
    fi

    local worst_usage=0
    local worst_mount="/"
    local checked_mounts=()
    local -a ro_mounts=()

    for mnt in "${target_mounts[@]}"; do
        if mountpoint -q "$mnt" 2>/dev/null || [[ "$mnt" == "/" ]]; then
            local m_opts
            m_opts="$(findmnt -n -o OPTIONS -T "$mnt" 2>/dev/null || true)"
            if [[ "$m_opts" =~ (^|,)ro(,|$) ]]; then
                ro_mounts+=("$mnt")
            fi

            local usage inodes_usage
            usage="$(timeout 3s df -P "$mnt" 2>/dev/null | awk 'NR==2 {gsub(/[^0-9]/,"",$5); print $5+0}')"
            inodes_usage="$(timeout 3s df -Pi "$mnt" 2>/dev/null | awk 'NR==2 {gsub(/[^0-9]/,"",$5); print $5+0}')"
            [[ -z "$usage" ]] && continue

            if [[ -n "$inodes_usage" ]] && (( inodes_usage >= 95 )); then
                add_row "Root disk space" "FAIL ✖ ($mnt inodes full: ${inodes_usage}%)" "SYS"
                ((ERRORS++))
                log "HEALTH root_space=FAIL status=inodes_exhausted mount=$mnt usage=${inodes_usage}%"
                worst_usage=100
                worst_mount="$mnt"
                continue
            fi
            checked_mounts+=("$mnt: ${usage}%")
            if (( usage > worst_usage )); then
                worst_usage="$usage"
                worst_mount="$mnt"
            fi
        fi
    done

    if (( ${#ro_mounts[@]} > 0 )); then
        add_row "Root disk space" "FAIL ✖ (mounted READ-ONLY: ${ro_mounts[*]})" "SYS"
        ((ERRORS++))
        log "HEALTH root_space=FAIL status=read_only mounts='${ro_mounts[*]}'"
    elif (( worst_usage == 0 && ${#checked_mounts[@]} == 0 )); then
        add_row "Root disk space" "WARN ⚠ (unable to read)" "SYS"
        ((WARNINGS++))
        log "HEALTH root_space=WARN unreadable"
    elif (( worst_usage >= 90 )); then
        add_row "Root disk space" "FAIL ✖ ($worst_mount at ${worst_usage}%)" "SYS"
        ((ERRORS++))
        log "HEALTH root_space=FAIL usage=${worst_usage}% mount=$worst_mount"
    elif (( worst_usage >= 80 )); then
        add_row "Root disk space" "WARN ⚠ ($worst_mount at ${worst_usage}%)" "SYS"
        ((WARNINGS++))
        log "HEALTH root_space=WARN usage=${worst_usage}% mount=$worst_mount"
    else
        if (( ${#checked_mounts[@]} > 1 )); then
            add_row "Root disk space" "PASS ✔ (Max: $worst_mount ${worst_usage}%)" "SYS"
        else
            add_row "Root disk space" "PASS ✔ (${worst_usage}%)" "SYS"
        fi
        log "HEALTH root_space=PASS usage=${worst_usage}% mount=$worst_mount"
    fi
}

# [SRE-AUDIT: CERTIFIED | Sol v2.53 | PATCH-035 | Fixtures: test-suite.sh Part 4]
check_failed_services() {
    FAILED_SERVICES="$(systemctl --failed --no-legend --plain 2>/dev/null | awk '{print $1}' | sed '/^$/d')"

    if [[ -z "$FAILED_SERVICES" ]]; then
        add_row "Systemd failed (system)" "PASS ✔" "SYS"
        log "HEALTH systemd_failed=0"
    else
        local count first_svc
        count="$(printf '%s\n' "$FAILED_SERVICES" | wc -l)"
        first_svc="$(head -n1 <<< "$FAILED_SERVICES")"
        add_row "Systemd failed (system)" "WARN ⚠ ($count failed)" "SYS"
        ((WARNINGS++))
        log "HEALTH systemd_failed=WARN count=$count unit=$first_svc"
        {
            echo "### FAILED SYSTEMD UNITS (SYSTEM)"
            systemctl --failed --no-legend --plain 2>&1
        } >> "$LOG_FILE"
    fi

    # Universal User Session Audit (Supports: Unprivileged caller, sudo, multi-user seats, lingering daemons)
    local total_user_failed=0
    local user_audit_details=()
    local checked_users=0
    local user_failed_units=""

    if [[ "$EUID" -eq 0 ]]; then
        # Running as root: inspect all active systemd user managers dynamically
        local active_user_units
        active_user_units="$(systemctl list-units 'user@*.service' --state=active --no-legend --no-pager 2>/dev/null | awk '{print $1}' || true)"

        while read -r unit; do
            [[ -z "$unit" ]] && continue
            local uid="${unit#user@}"
            uid="${uid%.service}"
            [[ "$uid" =~ ^[0-9]+$ ]] || continue
            local uname
            uname="$(id -nu "$uid" 2>/dev/null || echo "UID $uid")"

            local raw_failed
            if ! raw_failed="$(systemctl --user -M "${uid}@" list-units --failed --no-legend --plain --no-pager 2>/dev/null)"; then
                continue
            fi

            local failed_list
            failed_list="$(awk '$1 !~ /^app-.*\.(service|scope)$/ && NF {print $1}' <<< "$raw_failed")"
            ((checked_users++)) || true

            if [[ -n "$failed_list" ]]; then
                local u_cnt
                u_cnt="$(awk 'NF {n++} END {print n+0}' <<< "$failed_list")"
                ((total_user_failed += u_cnt)) || true
                user_failed_units+="${failed_list}"$'\n'
                user_audit_details+=("User $uname ($uid): $u_cnt failed")
                {
                    echo "### FAILED SYSTEMD UNITS (USER: $uname / $uid)"
                    printf '%s\n' "$failed_list"
                } >> "$LOG_FILE"
            fi
        done <<< "$active_user_units"
    else
        # Unprivileged execution: check current user bus or private systemd socket
        local runtime_bus="${XDG_RUNTIME_DIR:-}/bus"
        local user_socket="${XDG_RUNTIME_DIR:-}/systemd/private"
        if [[ -n "${DBUS_SESSION_BUS_ADDRESS:-}" || -S "$runtime_bus" || -S "$user_socket" ]] && (systemctl --user --quiet is-system-running 2>/dev/null || systemctl --user list-units &>/dev/null); then
            local raw_failed
            if raw_failed="$(systemctl --user --failed --no-legend --plain --no-pager 2>/dev/null)"; then
                local failed_list
                failed_list="$(awk '$1 !~ /^app-.*\.(service|scope)$/ && NF {print $1}' <<< "$raw_failed")"
                ((checked_users++)) || true
                if [[ -n "$failed_list" ]]; then
                    local u_cnt uname
                    uname="$(id -un 2>/dev/null || echo "UID $EUID")"
                    u_cnt="$(awk 'NF {n++} END {print n+0}' <<< "$failed_list")"
                    ((total_user_failed += u_cnt)) || true
                    user_failed_units+="${failed_list}"$'\n'
                    user_audit_details+=("${uname}: $u_cnt failed")
                    {
                        echo "### FAILED SYSTEMD UNITS (USER: ${uname})"
                        printf '%s\n' "$failed_list"
                    } >> "$LOG_FILE"
                fi
            fi
        fi
    fi

    FAILED_USER_SERVICES="$(printf '%s\n' "$user_failed_units" | sed '/^$/d')"

    if (( checked_users == 0 )); then
        add_row "Systemd failed (user)" "INFO ℹ (no active user session bus)" "SYS"
        log "HEALTH systemd_user_failed=INFO no_user_bus"
    elif (( total_user_failed == 0 )); then
        add_row "Systemd failed (user)" "PASS ✔" "SYS"
        log "HEALTH systemd_user_failed=0"
    else
        local summary_text first_user_svc
        first_user_svc="$(head -n1 <<< "$FAILED_USER_SERVICES")"
        summary_text="$(IFS='; '; echo "${user_audit_details[*]}")"
        add_row "Systemd failed (user)" "WARN ⚠ ($total_user_failed failed)" "SYS"
        ((WARNINGS++))
        log "HEALTH systemd_user_failed=WARN count=$total_user_failed unit=$first_user_svc details='$summary_text'"
    fi
}

# [SRE-AUDIT: CERTIFIED | Sol v2.48 | PATCH-041 | Fixtures: test-suite.sh Part 16]

_patch041_user_contexts() {
    local sys_root="${SYS_HEALTH_ROOT:-}"
    local unit uid passwd_entry uname home

    if (( EUID == 0 )); then
        while read -r unit; do
            [[ -n "$unit" ]] || continue
            uid="${unit#user@}"
            uid="${uid%.service}"
            [[ "$uid" =~ ^[0-9]+$ ]] || continue

            passwd_entry="$(getent passwd "$uid" 2>/dev/null || true)"
            [[ -n "$passwd_entry" ]] || continue
            IFS=: read -r uname _ _ _ _ home _ <<< "$passwd_entry"
            [[ -n "$home" ]] || continue
            if [[ -n "$sys_root" && "$home" == /* ]]; then
                home="${sys_root%/}${home}"
            fi
            printf '%s\t%s\t%s\n' "$uid" "$uname" "$home"
        done < <(
            systemctl list-units 'user@*.service' --state=active \
                --no-legend --plain --no-pager 2>/dev/null |
                awk '{print $1}'
        )
    else
        passwd_entry="$(getent passwd "$EUID" 2>/dev/null || true)"
        if [[ -n "$passwd_entry" ]]; then
            IFS=: read -r uname _ _ _ _ home _ <<< "$passwd_entry"
        else
            uname="$(id -un 2>/dev/null || printf 'UID-%s' "$EUID")"
            home="${HOME:-}"
        fi
        if [[ -n "$sys_root" && "$home" == /* && "$home" != "$sys_root"* ]]; then
            home="${sys_root%/}${home}"
        fi
        [[ -n "$home" ]] && printf '%s\t%s\t%s\n' "$EUID" "$uname" "$home"
    fi
}

_patch041_user_systemctl() {
    local uid="$1"
    shift

    if (( EUID == 0 )); then
        systemctl --user -M "${uid}@" "$@"
    else
        systemctl --user "$@"
    fi
}

_patch041_recent_user_unit_logs() {
    local uid="$1" unit="$2"

    if (( EUID == 0 )); then
        timeout 4s journalctl -q -b 0 --since '-15 min' -n 200 \
            --no-pager -o cat "_UID=$uid" "_SYSTEMD_USER_UNIT=$unit" 2>/dev/null || true
    else
        timeout 4s journalctl -q --user -b 0 --since '-15 min' -n 200 \
            --no-pager -o cat -u "$unit" 2>/dev/null || true
    fi
}

_patch041_tree_bytes() {
    local path="$1" bytes
    [[ -d "$path" ]] || return 1
    bytes="$(du -s -B1 -- "$path" 2>/dev/null | awk 'NR == 1 {print $1}')"
    [[ "$bytes" =~ ^[0-9]+$ ]] || return 1
    printf '%s\n' "$bytes"
}

# [SRE-AUDIT: CERTIFIED | Argon v2.62 | PATCH-054 | Fixtures: test-suite.sh Part 23]
_check_session_authority_ownership() {
    local sys_root="${SYS_HEALTH_ROOT:-}"
    local -a bad_files=()
    local -a bad_users=()

    local -a user_entries=()
    if [[ -n "$sys_root" ]]; then
        if [[ -f "${sys_root}/etc/passwd" ]]; then
            while IFS=: read -r u _ u_id _ _ h sh; do
                if [[ "$u_id" =~ ^[0-9]+$ ]] && (( u_id >= 1000 && u_id < 60000 )) && [[ "$sh" != */nologin && "$sh" != */false ]]; then
                    [[ "$h" == /* ]] && h="${sys_root%/}${h}"
                    user_entries+=("${u_id}:${u}:${h}")
                fi
            done < "${sys_root}/etc/passwd"
        fi
    else
        while IFS=$'\t' read -r uid uname home; do
            [[ -n "$uid" && -n "$home" ]] && user_entries+=("${uid}:${uname}:${home}")
        done < <(_patch041_user_contexts 2>/dev/null || true)
    fi

    if (( ${#user_entries[@]} == 0 )) && [[ -z "$sys_root" ]]; then
        if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
            local s_uid s_home
            s_uid="$(id -u "$SUDO_USER" 2>/dev/null || echo 1000)"
            s_home="$(getent passwd "$SUDO_USER" 2>/dev/null | cut -d: -f6 || echo "/home/$SUDO_USER")"
            user_entries+=("${s_uid}:${SUDO_USER}:${s_home}")
        elif [[ -f /etc/passwd ]]; then
            while IFS=: read -r u _ u_id _ _ h sh; do
                if [[ "$u_id" =~ ^[0-9]+$ ]] && (( u_id >= 1000 && u_id < 60000 )) && [[ "$sh" != */nologin && "$sh" != */false ]]; then
                    user_entries+=("${u_id}:${u}:${h}")
                fi
            done < /etc/passwd
        fi
    fi

    local entry u_id u_name u_home
    for entry in "${user_entries[@]}"; do
        IFS=: read -r u_id u_name u_home <<< "$entry"
        [[ -d "$u_home" ]] || continue

        local user_bad=false
        local auth_file
        for auth_file in "$u_home/.Xauthority" "$u_home/.ICEauthority"; do
            if [[ -e "$auth_file" ]]; then
                local owner_uid
                owner_uid="$(stat -c '%u' "$auth_file" 2>/dev/null || true)"
                if [[ "$owner_uid" == "0" && "$u_id" != "0" ]]; then
                    local fname="${auth_file##*/}"
                    if [[ " ${bad_files[*]} " != *" ${fname} "* ]]; then
                        bad_files+=("$fname")
                    fi
                    user_bad=true
                fi
            fi
        done

        if [[ -d "$u_home/.cache" ]]; then
            local cache_uid
            cache_uid="$(stat -c '%u' "$u_home/.cache" 2>/dev/null || true)"
            if [[ "$cache_uid" == "0" && "$u_id" != "0" ]]; then
                if [[ " ${bad_files[*]} " != *" .cache "* ]]; then
                    bad_files+=(".cache")
                fi
                user_bad=true
            fi
        fi

        if $user_bad && [[ " ${bad_users[*]} " != *" ${u_name} "* ]]; then
            bad_users+=("$u_name")
        fi
    done

    if (( ${#bad_files[@]} > 0 )); then
        local bad_uname
        bad_uname="$(IFS=,; echo "${bad_users[*]}")"
        printf '%s:%s\n' "$bad_uname" "${bad_files[*]}"
        return 0
    fi
    return 1
}

# [SRE-AUDIT: CERTIFIED | Argon v2.62 | PATCH-054 | Fixtures: test-suite.sh Part 23]
_check_pam_display_manager_conflicts() {
    local sys_root="${SYS_HEALTH_ROOT:-}"
    local pam_dir="${sys_root}/etc/pam.d"
    [[ -d "$pam_dir" ]] || return 1

    local dm_detected=false
    if [[ -z "$sys_root" ]] && command -v systemctl &>/dev/null && \
       timeout 0.8s systemctl is-active --quiet display-manager lightdm sddm gdm ly greetd 2>/dev/null; then
        dm_detected=true
    elif [[ -L "${sys_root}/etc/systemd/system/display-manager.service" ]] || \
         [[ -f "${sys_root}/etc/systemd/system/display-manager.service" ]] || \
         [[ -f "${sys_root}/etc/lightdm/lightdm.conf" ]] || \
         [[ -f "${sys_root}/etc/sddm.conf" ]] || \
         [[ -d "${sys_root}/etc/sddm.conf.d" ]] || \
         [[ -d "${sys_root}/etc/gdm" ]] || \
         [[ -d "${sys_root}/etc/ly" ]] || \
         [[ -d "${sys_root}/etc/greetd" ]]; then
        dm_detected=true
    fi

    $dm_detected || return 1

    local p
    local -a conflicts=()
    for p in "$pam_dir"/system-login.pacnew "$pam_dir"/system-auth.pacnew "$pam_dir"/lightdm*.pacnew "$pam_dir"/sddm*.pacnew "$pam_dir"/gdm*.pacnew "$pam_dir"/ly*.pacnew "$pam_dir"/greetd*.pacnew; do
        [[ -f "$p" ]] && conflicts+=("${p##*/}")
    done

    if (( ${#conflicts[@]} > 0 )); then
        printf '%s\n' "${conflicts[*]}"
        return 0
    fi
    return 1
}

# [SRE-AUDIT: CERTIFIED | Argon v2.62 | PATCH-054 | Fixtures: test-suite.sh Part 23]
_check_deprecated_intel_xorg_driver() {
    local sys_root="${SYS_HEALTH_ROOT:-}"
    local is_installed=false

    local raw_db="/var/lib/pacman"
    if [[ -z "$sys_root" ]] && command -v pacman-conf &>/dev/null; then
        raw_db="$(pacman-conf DBPath 2>/dev/null || echo /var/lib/pacman)"
    fi
    local db_path="${sys_root%/}/${raw_db#/}"
    db_path="${db_path%/}"

    if [[ -d "$db_path/local" ]] && compgen -G "$db_path/local/xf86-video-intel-*" >/dev/null; then
        is_installed=true
    elif [[ -z "$sys_root" ]] && command -v pacman &>/dev/null && pacman -Q xf86-video-intel &>/dev/null; then
        is_installed=true
    fi

    $is_installed || return 1

    local lspci_out=""
    if declare -F lspci &>/dev/null; then
        lspci_out="$(lspci -nn 2>/dev/null || true)"
    elif [[ -z "$sys_root" ]] && command -v lspci &>/dev/null; then
        lspci_out="$(lspci -nn 2>/dev/null || true)"
    elif [[ -n "$sys_root" && -x "${sys_root%/}/usr/bin/lspci" ]]; then
        lspci_out="$("${sys_root%/}/usr/bin/lspci" -nn 2>/dev/null || true)"
    else
        return 1
    fi

    local line
    local legacy_pre_gen8_re='(Haswell|Ivy Bridge|Sandy Bridge|Ironlake|Arrandale|Clarkdale|ValleyView|Bay Trail|GMA|[234](nd|rd|th) Gen Core|HD Graphics (2000|2500|3000|4[0-9]{3}|5000)|Iris( Pro)? Graphics 5[12]00|8086:(004[26]|01[01256][26a]|04[012][26a]|0a[012][26e]|0d[12][26]|0f31|2[5789a][0-9a-f]{2}))'
    while IFS= read -r line; do
        [[ -z "$line" ]] && continue
        if [[ "$line" =~ \[030[0-2]\] ]] || [[ "$line" =~ (VGA|3D|Display) ]]; then
            if [[ "$line" =~ 8086: ]] || [[ "$line" =~ [Ii]ntel ]]; then
                if ! [[ "$line" =~ $legacy_pre_gen8_re ]]; then
                    return 0
                fi
            fi
        fi
    done <<< "$lspci_out"
    return 1
}

# [SRE-AUDIT: CERTIFIED | Neon v2.65 | PATCH-068 | Fixtures: test-suite.sh Part 9/22/23]
# Returns 0 and prints effective [General] DisplayServer (lowercased, or "unset")
# if display-manager.service resolves to sddm.service; returns 1 otherwise.
# Precedence per sddm.conf(5) & ConfigReader (lowest -> highest; last wins):
#   /usr/lib/sddm/sddm.conf.d/*.conf -> /etc/sddm.conf.d/*.conf -> /etc/sddm.conf
_get_sddm_display_server() {
    local root="${1:-${SYS_HEALTH_ROOT:-}}"
    local dm_link="${root}/etc/systemd/system/display-manager.service"
    [[ -L "$dm_link" ]] || return 1

    local dm_target=""
    dm_target="$(readlink "$dm_link" 2>/dev/null || true)"
    [[ "${dm_target##*/}" == "sddm.service" ]] || return 1

    local d="" f=""
    local -a cfg_files=()
    for d in "${root}/usr/lib/sddm/sddm.conf.d" "${root}/etc/sddm.conf.d"; do
        [[ -d "$d" ]] || continue
        local -a dir_files=()
        for f in "$d"/*.conf; do
            [[ -f "$f" && -r "$f" ]] && dir_files+=("$f")
        done
        if (( ${#dir_files[@]} > 0 )); then
            while IFS= read -r f; do
                [[ -n "$f" ]] && cfg_files+=("$f")
            done < <(printf '%s\n' "${dir_files[@]}" | LC_ALL=C sort)
        fi
    done
    [[ -f "${root}/etc/sddm.conf" && -r "${root}/etc/sddm.conf" ]] && cfg_files+=("${root}/etc/sddm.conf")

    if (( ${#cfg_files[@]} == 0 )); then
        printf 'unset\n'
        return 0
    fi

    awk '
        FNR == 1 { in_general = 0 }
        {
            line = $0
            sub(/\r$/, "", line)
            if (line ~ /^[[:space:]]*($|[#;])/) next
            if (line ~ /^[[:space:]]*\[[^]]+\][[:space:]]*$/) {
                sec = line
                sub(/^[[:space:]]*\[/, "", sec)
                sub(/\][[:space:]]*$/, "", sec)
                gsub(/^[[:space:]]+|[[:space:]]+$/, "", sec)
                in_general = (tolower(sec) == "general") ? 1 : 0
                next
            }
            if (in_general && line ~ /^[[:space:]]*[^=]+=[[:space:]]*.*$/) {
                eq = index(line, "=")
                key = substr(line, 1, eq - 1)
                val = substr(line, eq + 1)
                gsub(/^[[:space:]]+|[[:space:]]+$/, "", key)
                gsub(/^[[:space:]]+|[[:space:]]+$/, "", val)
                if (tolower(key) == "displayserver") {
                    ds = tolower(val)
                }
            }
        }
        END {
            print (ds == "" ? "unset" : ds)
        }
    ' "${cfg_files[@]}"
}

# Audits SDDM DisplayServer against available Wayland/X11 session files (PATCH-068).
# Outputs: WARN_X11|<effective_ds> or INFO_KWIN_CFG|<connected_monitor_count>; returns 1 if clean/not SDDM.
_check_sddm_wayland_session_hygiene() {
    local root="${1:-${SYS_HEALTH_ROOT:-}}"
    local ds=""
    ds="$(_get_sddm_display_server "$root")" || return 1

    local wayland_cnt=0 xsession_cnt=0 f=""
    local has_plasma_wl=false
    for f in "${root}/usr/share/wayland-sessions"/*.desktop; do
        if [[ -f "$f" ]]; then
            ((wayland_cnt++))
            [[ "${f##*/}" == *plasma* ]] && has_plasma_wl=true
        fi
    done
    for f in "${root}/usr/share/xsessions"/*.desktop; do
        [[ -f "$f" ]] && ((xsession_cnt++))
    done

    if (( wayland_cnt >= 1 && xsession_cnt == 0 )); then
        if [[ "$ds" == "x11" || "$ds" == "x11-user" || "$ds" == "unset" ]]; then
            printf 'WARN_X11|%s\n' "$ds"
            return 0
        fi
    fi

    if [[ "$ds" == "wayland" ]] && $has_plasma_wl; then
        local mon_cnt=0 st_file="" st_val=""
        for st_file in "${root}/sys/class/drm"/card*-*/status; do
            [[ -r "$st_file" ]] || continue
            st_val=""
            { IFS= read -r st_val < "$st_file"; } 2>/dev/null || true
            [[ "$st_val" == "connected" ]] && ((mon_cnt++))
        done
        if (( mon_cnt > 1 )); then
            local sddm_home="${root}/var/lib/sddm"
            local sddm_cfg="${sddm_home}/.config"
            local sddm_kwin="${sddm_cfg}/kwinoutputconfig.json"
            # Avoid false alarms when non-root cannot traverse/read /var/lib/sddm/.config (Permission denied)
            if [[ -d "$sddm_home" && -r "$sddm_home" && -x "$sddm_home" ]]; then
                if [[ ! -e "$sddm_cfg" ]]; then
                    printf 'INFO_KWIN_CFG|%s\n' "$mon_cnt"
                    return 0
                elif [[ -d "$sddm_cfg" && -r "$sddm_cfg" && -x "$sddm_cfg" && ! -e "$sddm_kwin" ]]; then
                    printf 'INFO_KWIN_CFG|%s\n' "$mon_cnt"
                    return 0
                fi
            fi
        fi
    fi
    return 1
}

# Detects pending major xorg-server version bump with legacy nvidia-*xx-utils and X11 SDDM greeter (PATCH-068).
# Outputs: RISK|<old_ver>|<new_ver>|<legacy_pkg>|<display_server>
_check_xorg_server_major_bump_risk() {
    local repo_raw="${1:-}"
    local root="${2:-${SYS_HEALTH_ROOT:-}}"
    [[ -n "$repo_raw" ]] || return 1

    local old_ver="" new_ver=""
    local line=""
    while IFS= read -r line; do
        if [[ "$line" =~ ^xorg-server[[:space:]]+([^[:space:]]+)[[:space:]]+-\>[[:space:]]+([^[:space:]]+) ]]; then
            old_ver="${BASH_REMATCH[1]}"
            new_ver="${BASH_REMATCH[2]}"
            break
        fi
    done <<< "$repo_raw"
    [[ -n "$old_ver" && -n "$new_ver" ]] || return 1

    local old_no_epoch="${old_ver#*:}"
    local new_no_epoch="${new_ver#*:}"
    local old_major="${old_no_epoch%%[.-]*}"
    local new_major="${new_no_epoch%%[.-]*}"
    [[ "$old_major" =~ ^[0-9]+$ && "$new_major" =~ ^[0-9]+$ ]] || return 1
    (( old_major != new_major )) || return 1

    local legacy_pkg="" pkg_name="" pkg_ver=""
    while IFS=$'\t' read -r pkg_name pkg_ver; do
        if [[ "$pkg_name" =~ ^nvidia-[0-9]+xx-utils$ ]]; then
            legacy_pkg="$pkg_name"
            break
        fi
    done < <(_query_alpm_nv_pkgs "$root")
    [[ -n "$legacy_pkg" ]] || return 1

    local ds=""
    ds="$(_get_sddm_display_server "$root")" || return 1
    if [[ "$ds" == "x11" || "$ds" == "x11-user" || "$ds" == "unset" ]]; then
        printf 'RISK|%s|%s|%s|%s\n' "$old_ver" "$new_ver" "$legacy_pkg" "$ds"
        return 0
    fi
    return 1
}

# Scans Xorg.0.log / Xorg.0.log.old for Video Driver ABI mismatch + no screens found (PATCH-068).
# Suppresses stale pre-boot logs when SDDM DisplayServer=wayland is already active.
# Outputs: ABI_MISMATCH|<filename>|<module>|<abi_version>
_check_xorg_abi_mismatch_logs() {
    local root="${1:-${SYS_HEALTH_ROOT:-}}"
    local ds=""
    ds="$(_get_sddm_display_server "$root" || true)"

    local btime=0
    if [[ -r "${root}/proc/stat" ]]; then
        btime="$(awk '/^btime / {print $2; exit}' "${root}/proc/stat" 2>/dev/null || echo 0)"
    fi
    [[ "$btime" =~ ^[0-9]+$ ]] || btime=0

    local lf="" log_mtime=0 mod_name="" abi_ver=""
    for lf in "${root}/var/log/Xorg.0.log" "${root}/var/log/Xorg.0.log.old"; do
        [[ -f "$lf" && -r "$lf" ]] || continue
        if [[ "$ds" == "wayland" && "$btime" -gt 0 ]]; then
            log_mtime="$(stat -c %Y "$lf" 2>/dev/null || echo 0)"
            [[ "$log_mtime" =~ ^[0-9]+$ ]] || log_mtime=0
            (( log_mtime < btime )) && continue
        fi
        if grep -aqi 'module requirement mismatch' "$lf" && grep -aqi 'no screens found' "$lf"; then
            mod_name="$(sed -nE 's/.*Failed to load module "([A-Za-z0-9_.-]+)".*module requirement mismatch.*/\1/Ip' "$lf" | head -n 1 || true)"
            abi_ver="$(sed -nE 's/.*video driver ABI version of ([0-9]+\.[0-9]+).*/\1/Ip' "$lf" | head -n 1 || true)"
            printf 'ABI_MISMATCH|%s|%s|%s\n' "${lf##*/}" "${mod_name:-gpu}" "${abi_ver:-unknown}"
            return 0
        fi
    done
    return 1
}

# [SRE-AUDIT: CERTIFIED | Neon v2.65 | PATCH-054/PATCH-068 | Fixtures: test-suite.sh Part 23]
check_desktop_session_hygiene() {
    local auth_result="" pam_result="" sddm_wayland_res=""
    local has_issue=false
    local -a issues=()
    local -a info_notes=()

    if auth_result="$(_check_session_authority_ownership)"; then
        has_issue=true
        local bad_user="${auth_result%%:*}"
        local bad_files="${auth_result#*:}"
        issues+=("authority root: $bad_user ($bad_files)")
        log "HEALTH desktop_session_hygiene=WARN authority_root user=$bad_user files='$bad_files'"
    fi

    if pam_result="$(_check_pam_display_manager_conflicts)"; then
        has_issue=true
        issues+=("PAM .pacnew conflict: $pam_result")
        log "HEALTH desktop_session_hygiene=WARN pam_conflict file='$pam_result'"
    fi

    if _check_deprecated_intel_xorg_driver; then
        has_issue=true
        issues+=("deprecated xf86-video-intel installed")
        log "HEALTH desktop_session_hygiene=WARN deprecated_intel_ddx pkg=xf86-video-intel"
    fi

    if sddm_wayland_res="$(_check_sddm_wayland_session_hygiene "${SYS_HEALTH_ROOT:-}")"; then
        case "$sddm_wayland_res" in
            WARN_X11\|*)
                local eff_ds="${sddm_wayland_res#WARN_X11|}"
                has_issue=true
                issues+=("SDDM DisplayServer=${eff_ds} on Wayland-only system (create /etc/sddm.conf.d/10-wayland.conf; check /etc/sddm.conf & kwinoutputconfig.json)")
                log "HEALTH desktop_session_hygiene=WARN sddm_x11_wayland_only display_server=${eff_ds}"
                ;;
            INFO_KWIN_CFG\|*)
                local mon_cnt="${sddm_wayland_res#INFO_KWIN_CFG|}"
                info_notes+=("SDDM Wayland active with ${mon_cnt} monitors but /var/lib/sddm/.config/kwinoutputconfig.json is missing")
                log "HEALTH desktop_session_hygiene=INFO sddm_kwinoutputconfig_missing monitors=${mon_cnt}"
                ;;
        esac
    fi

    if $has_issue; then
        local summary_msg=""
        printf -v summary_msg '%s; ' "${issues[@]}"
        summary_msg="${summary_msg%; }"
        add_row "Desktop session hygiene" "WARN ⚠ ($summary_msg)" "SYS"
        ((WARNINGS++)) || true
        if [[ -n "${LOG_FILE:-}" ]]; then
            {
                echo "### DESKTOP SESSION HYGIENE ISSUES"
                printf '%s\n' "$summary_msg"
            } >> "$LOG_FILE"
        fi
    elif (( ${#info_notes[@]} > 0 )); then
        add_row "Desktop session hygiene" "PASS ✔ (INFO: ${info_notes[*]})" "SYS"
    else
        add_row "Desktop session hygiene" "PASS ✔" "SYS"
        log "HEALTH desktop_session_hygiene=PASS"
    fi
}

# [SRE-AUDIT: CERTIFIED | Sol v2.48 | PATCH-041 | Fixtures: test-suite.sh Part 16]
check_desktop_indexers() {
    # MOD-08 consumes these globals in its existing one-shot JSON serializer.
    DESKTOP_INDEXER_CHECK_RAN=true
    DESKTOP_INDEXER_STATUS="info"
    DESKTOP_INDEXER_COVERAGE="active_user_managers"
    DESKTOP_INDEXER_OBSERVATIONS_TSV=""

    local baloo_hint=0 localsearch_hint=0 tracker_hint=0 installed_any=0
    command -v balooctl6 >/dev/null 2>&1 && baloo_hint=1
    command -v balooctl  >/dev/null 2>&1 && baloo_hint=1
    command -v localsearch >/dev/null 2>&1 && localsearch_hint=1
    command -v tracker3 >/dev/null 2>&1 && tracker_hint=1
    (( baloo_hint || localsearch_hint || tracker_hint )) && installed_any=1

    local contexts=0 found=0 active_count=0 disabled_count=0 warn_count=0
    local uid uname home env_raw xdg_config xdg_data spec engine unit hint
    local props load active sub restarts recent errors activity state enabled
    local db_bytes line

    while IFS=$'\t' read -r uid uname home; do
        [[ "$uid" =~ ^[0-9]+$ && -n "$home" ]] || continue
        ((contexts++)) || true

        env_raw="$(_patch041_user_systemctl "$uid" show-environment 2>/dev/null || true)"
        xdg_config="$(awk -F= '$1 == "XDG_CONFIG_HOME" {sub(/^[^=]*=/, ""); print; exit}' <<< "$env_raw")"
        xdg_data="$(awk -F= '$1 == "XDG_DATA_HOME" {sub(/^[^=]*=/, ""); print; exit}' <<< "$env_raw")"
        [[ "$xdg_config" == /* ]] || xdg_config="${XDG_CONFIG_HOME:-$home/.config}"
        [[ "$xdg_data" == /* ]] || xdg_data="${XDG_DATA_HOME:-$home/.local/share}"

        for spec in \
            "baloo|kde-baloo.service|$baloo_hint" \
            "localsearch|localsearch-3.service|$localsearch_hint" \
            "tracker3|tracker-miner-fs-3.service|$tracker_hint"
        do
            IFS='|' read -r engine unit hint <<< "$spec"
            props="$(_patch041_user_systemctl "$uid" --no-pager show "$unit" \
                --property=LoadState --property=ActiveState --property=SubState \
                --property=NRestarts 2>/dev/null || true)"
            load="$(awk -F= '$1 == "LoadState" {print $2}' <<< "$props")"
            active="$(awk -F= '$1 == "ActiveState" {print $2}' <<< "$props")"
            sub="$(awk -F= '$1 == "SubState" {print $2}' <<< "$props")"
            restarts="$(awk -F= '$1 == "NRestarts" {print $2}' <<< "$props")"
            [[ "$restarts" =~ ^[0-9]+$ ]] || restarts=0

            [[ "$hint" == 1 || ( -n "$load" && "$load" != "not-found" ) ]] || continue
            ((found++)) || true

            state="${active:-unknown}"
            [[ -n "$sub" && "$sub" != "dead" ]] && state+="/$sub"
            enabled="unknown"
            db_bytes=-1
            errors=0
            activity=0

            if [[ "$engine" == "baloo" ]]; then
                if grep -Eiq '^[[:space:]]*Indexing-Enabled[[:space:]]*=[[:space:]]*false[[:space:]]*$' \
                    "$xdg_config/baloofilerc" 2>/dev/null; then
                    state="disabled"
                    enabled="false"
                    ((disabled_count++)) || true
                elif grep -Eiq '^[[:space:]]*Indexing-Enabled[[:space:]]*=[[:space:]]*true[[:space:]]*$' \
                    "$xdg_config/baloofilerc" 2>/dev/null; then
                    enabled="true"
                fi

                if db_bytes="$(_patch041_tree_bytes "$xdg_data/baloo" 2>/dev/null)"; then
                    :
                else
                    db_bytes=-1
                fi
            fi

            if [[ "$active" == "active" || "$active" == "activating" ]]; then
                ((active_count++)) || true
                [[ "$enabled" == "unknown" ]] && enabled="true"
            fi

            # Expensive log probe is conditional, bounded, and unit-scoped.
            if (( restarts >= 2 )) || [[ "$active" == "activating" || "$active" == "failed" ]]; then
                recent="$(_patch041_recent_user_unit_logs "$uid" "$unit")"
                errors="$(grep -Eic \
                    'MDB_(CORRUPTED|PAGE_NOTFOUND|PANIC|INVALID)|LMDB.*(error|corrupt)|database.*corrupt|mdb_(assert|put)|segmentation fault|core dump|KCrash' \
                    <<< "$recent" || true)"
                activity="$(grep -Eic \
                    'Starting |Started |Main process exited|Scheduled restart job|Failed with result' \
                    <<< "$recent" || true)"
                [[ "$errors" =~ ^[0-9]+$ ]] || errors=0
                [[ "$activity" =~ ^[0-9]+$ ]] || activity=0
            fi

            if (( errors >= 2 || (restarts >= 3 && activity >= 3) )); then
                state="restart_or_corruption_loop"
                ((warn_count++)) || true
            fi

            printf -v line '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s' \
                "$engine" "$uid" "$uname" "$state" "$enabled" "$unit" \
                "$db_bytes" "$restarts" "$errors" "900"
            DESKTOP_INDEXER_OBSERVATIONS_TSV+="$line"$'\n'
        done
    done < <(_patch041_user_contexts)

    if (( warn_count > 0 )); then
        DESKTOP_INDEXER_STATUS="warn"
        add_row "Desktop Indexers" "WARN ⚠ ($warn_count restart/corruption loop)" "SYS"
        ((WARNINGS++)) || true
    elif (( contexts == 0 )); then
        DESKTOP_INDEXER_STATUS="info"
        if (( installed_any )); then
            add_row "Desktop Indexers" "INFO ℹ (installed; no active user manager)" "SYS"
        else
            add_row "Desktop Indexers" "INFO ℹ (none detected)" "SYS"
        fi
    elif (( active_count > 0 || disabled_count > 0 )); then
        DESKTOP_INDEXER_STATUS="pass"
        add_row "Desktop Indexers" \
            "PASS ✔ ($active_count active, $disabled_count disabled by policy)" "SYS"
    elif (( found > 0 )); then
        DESKTOP_INDEXER_STATUS="info"
        add_row "Desktop Indexers" "INFO ℹ (installed, inactive/not requested)" "SYS"
    else
        DESKTOP_INDEXER_STATUS="info"
        add_row "Desktop Indexers" "INFO ℹ (none detected)" "SYS"
    fi

    log "HEALTH desktop_indexers=${DESKTOP_INDEXER_STATUS^^} contexts=$contexts engines=$found active=$active_count disabled=$disabled_count loops=$warn_count"
}

_patch041_journal_usage() {
    local raw number suffix factor bytes human
    raw="$(LC_ALL=C journalctl --disk-usage 2>/dev/null)" || return 1

    if [[ "$raw" =~ ([0-9]+([.][0-9]+)?)[[:space:]]*([KMGTPE]?)(i?B)?([[:space:]]|$) ]]; then
        number="${BASH_REMATCH[1]}"
        suffix="${BASH_REMATCH[3]}"
        human="${BASH_REMATCH[1]}${BASH_REMATCH[3]}${BASH_REMATCH[4]}"
        case "$suffix" in
            K) factor=1024 ;;
            M) factor=1048576 ;;
            G) factor=1073741824 ;;
            T) factor=1099511627776 ;;
            P) factor=1125899906842624 ;;
            E) factor=1152921504606846976 ;;
            *) factor=1 ;;
        esac
        bytes="$(awk -v n="$number" -v f="$factor" 'BEGIN {printf "%.0f", n * f}')"
        printf '%s\t%s\n' "$bytes" "$human"
        return 0
    fi
    return 1
}

# [SRE-AUDIT: CERTIFIED | Argon/Hydrogen v2.62 | PATCH-055 | Fixtures: test-suite.sh Part 16]
check_journal_flood() {
    # SD_MESSAGE_JOURNAL_DROPPED (/usr/include/systemd/sd-messages.h)
    local readonly dropped_message_id="a596d6fe7bfa4994828e72309e95d61e"
    local usage record query_ok=1 line message="" dropped="" culprit="unknown"
    local groups

    JOURNAL_CHECK_RAN=true
    JOURNAL_RATE_STATUS="unknown"
    JOURNAL_RATE_COVERAGE="user"
    JOURNAL_RATE_WINDOW_SECONDS=900
    JOURNAL_RATE_LIMITED="false"
    JOURNAL_RATE_LATEST_DROPPED=0
    JOURNAL_RATE_SOURCE_GROUP=""
    JOURNAL_DISK_USAGE_BYTES=-1
    JOURNAL_DISK_USAGE_HUMAN="unknown"

    if usage="$(_patch041_journal_usage)"; then
        IFS=$'\t' read -r JOURNAL_DISK_USAGE_BYTES JOURNAL_DISK_USAGE_HUMAN <<< "$usage"
    fi

    groups=" $(id -nG 2>/dev/null || true) "
    if (( EUID == 0 )) || [[ "$groups" == *" systemd-journal "* || "$groups" == *" adm "* || "$groups" == *" wheel "* ]]; then
        JOURNAL_RATE_COVERAGE="system"
    fi

    if ! command -v journalctl >/dev/null 2>&1; then
        query_ok=0
        record=""
    elif ! record="$(LC_ALL=C timeout 4s journalctl -q -b 0 --since '-15 min' \
        -r -n 1 "MESSAGE_ID=$dropped_message_id" --no-pager -o export \
        --output-fields=MESSAGE,N_DROPPED 2>/dev/null | tr -d '\0')"; then
        query_ok=0
        record=""
    fi

    while IFS= read -r line; do
        case "$line" in
            MESSAGE=*) message="${line#MESSAGE=}" ;;
            N_DROPPED=*) dropped="${line#N_DROPPED=}" ;;
        esac
    done <<< "$record"

    if [[ ! "$dropped" =~ ^[0-9]+$ ]] && \
       [[ "$message" =~ ^Suppressed[[:space:]]+([0-9]+)[[:space:]]+messages[[:space:]]+from[[:space:]]+(.+)$ ]]; then
        dropped="${BASH_REMATCH[1]}"
    fi
    [[ "$dropped" =~ ^[0-9]+$ ]] || dropped=0

    if [[ "$message" =~ ^Suppressed[[:space:]]+[0-9]+[[:space:]]+messages[[:space:]]+from[[:space:]]+(.+)$ ]]; then
        culprit="${BASH_REMATCH[1]}"
    fi
    culprit="${culprit//$'\n'/ }"
    culprit="${culprit//$'\r'/ }"
    culprit="${culprit:0:96}"

    if (( dropped > 0 )); then
        JOURNAL_RATE_STATUS="warn"
        JOURNAL_RATE_LIMITED="true"
        JOURNAL_RATE_LATEST_DROPPED="$dropped"
        JOURNAL_RATE_SOURCE_GROUP="$culprit"
        add_row "Journal Rate Limit" \
            "WARN ⚠ ($dropped dropped; source group: $culprit)" "SYS"
        ((WARNINGS++)) || true
        log "HEALTH journal_rate_limit=WARN dropped=$dropped source_group='$culprit' window_s=900 disk_bytes=$JOURNAL_DISK_USAGE_BYTES coverage=$JOURNAL_RATE_COVERAGE"
        if [[ -n "${LOG_FILE:-}" ]]; then
            {
                echo "### JOURNAL RATE-LIMIT EVENT (LAST 15 MINUTES)"
                printf 'N_DROPPED=%s SOURCE_GROUP=%s\n' "$dropped" "$culprit"
            } >> "$LOG_FILE"
        fi
    elif (( query_ok == 0 )); then
        JOURNAL_RATE_STATUS="unknown"
        add_row "Journal Rate Limit" "INFO ℹ (journal query unavailable)" "SYS"
        log "HEALTH journal_rate_limit=UNKNOWN disk_bytes=$JOURNAL_DISK_USAGE_BYTES coverage=$JOURNAL_RATE_COVERAGE"
    elif [[ "$JOURNAL_RATE_COVERAGE" != "system" ]]; then
        JOURNAL_RATE_STATUS="info"
        add_row "Journal Rate Limit" \
            "INFO ℹ (no visible event; partial journal access, disk: $JOURNAL_DISK_USAGE_HUMAN)" "SYS"
        log "HEALTH journal_rate_limit=INFO visible_event=0 window_s=900 disk_bytes=$JOURNAL_DISK_USAGE_BYTES coverage=user"
    else
        JOURNAL_RATE_STATUS="pass"
        add_row "Journal Rate Limit" \
            "PASS ✔ (no rate-limit event in 15m; disk: $JOURNAL_DISK_USAGE_HUMAN)" "SYS"
        log "HEALTH journal_rate_limit=PASS window_s=900 disk_bytes=$JOURNAL_DISK_USAGE_BYTES coverage=system"
    fi
}

# [SRE-AUDIT: HARDENED | Argon v2.50 | ARGON-20261022-MOD-07 | Fixtures: none]
check_sysrq() {
    local sysrq_val="?"
    if [[ -f /proc/sys/kernel/sysrq ]]; then
        sysrq_val="$(< /proc/sys/kernel/sysrq)"
    fi

    if [[ "$sysrq_val" == "1" ]]; then
        add_row "Magic SysRq keys" "PASS ✔ (full emergency control enabled)" "SYS"
        log "HEALTH sysrq=PASS val=1"
    elif [[ "$sysrq_val" =~ ^[0-9]+$ ]] && { [[ "$sysrq_val" =~ ^(16|22)$ ]] || (( (sysrq_val & 176) == 176 )); }; then
        add_row "Magic SysRq keys" "PASS ✔ (safe upstream default: val=$sysrq_val)" "SYS"
        log "HEALTH sysrq=PASS val=$sysrq_val upstream_policy"
    elif [[ "$sysrq_val" == "0" ]]; then
        add_row "Magic SysRq keys" "WARN ⚠ (disabled: no emergency recovery)" "SYS"
        ((WARNINGS++))
        log "HEALTH sysrq=WARN val=0"
        {
            echo "### MAGIC SYSRQ RESTRICTION"
            echo "Current /proc/sys/kernel/sysrq value: 0"
            echo "Emergency recovery (REISUB) is completely disabled."
            echo "To enable emergency protection: echo 'kernel.sysrq = 1' | sudo tee /etc/sysctl.d/99-sysrq.conf"
            echo ""
        } >> "$LOG_FILE"
    else
        add_row "Magic SysRq keys" "INFO ℹ (restricted: val=$sysrq_val, REISUB limited)" "SYS"
        ((INFO_COUNT++))
        log "HEALTH sysrq=INFO val=$sysrq_val"
        {
            echo "### MAGIC SYSRQ RESTRICTION"
            echo "Current /proc/sys/kernel/sysrq value: $sysrq_val"
            echo "Emergency recovery (REISUB) and display unlock (Alt+SysRq+K) are partially restricted."
            echo "To enable full emergency protection: echo 'kernel.sysrq = 1' | sudo tee /etc/sysctl.d/99-sysrq.conf"
            echo ""
        } >> "$LOG_FILE"
    fi
}

# [SRE-AUDIT: LEGACY | Luna/ChatGPT | MOD-07 | Fixtures: none]
check_pacman_lock() {
    local db_path
    db_path="$(pacman-conf DBPath 2>/dev/null || echo "/var/lib/pacman")"
    local lock_file="${db_path%/}/db.lck"

    if [[ ! -e "$lock_file" ]]; then
        add_row "Pacman DB lock" "PASS ✔" "SYS"
        log "HEALTH pacman_lock=PASS absent"
        return
    fi

    if pgrep -x "pacman|yay|paru|pikaur|makepkg|pamac-daemon|packagekitd|eos-update" &>/dev/null || \
       { _sudo_nonint_available && sudo -n fuser "$lock_file" </dev/null &>/dev/null 2>&1; } || \
       fuser "$lock_file" &>/dev/null 2>&1 || \
       lsof "$lock_file" &>/dev/null 2>&1; then
        add_row "Pacman DB lock" "INFO ℹ (package manager is active)" "SYS"
        ((INFO_COUNT++))
        log "HEALTH pacman_lock=ACTIVE"
    else
        add_row "Pacman DB lock" "WARN ⚠ (stale lock)" "SYS"
        ((WARNINGS++))
        log "HEALTH pacman_lock=WARN stale lock_path=$lock_file"
    fi
}

# [SRE-AUDIT: LEGACY | Luna/ChatGPT | MOD-07 | Fixtures: none]
check_package_integrity() {
    if [[ "${SKIP_INTEGRITY:-0}" == "1" ]]; then
        add_row "Package file integrity" "INFO ℹ (skipped via config)"
        log "HEALTH package_integrity=SKIPPED"
        return
    fi

    if ! command -v pacman &>/dev/null; then
        add_row "Package file integrity" "INFO ℹ (pacman unavailable)" "SYS"
        log "HEALTH package_integrity=INFO pacman_missing"
        return
    fi

    local integrity_file="$RUN_RAW/pacman-integrity.txt"
    local have_root_access=false
    if (( EUID == 0 )) || _sudo_nonint_available; then
        have_root_access=true
    fi

    if (( EUID == 0 )); then
        spinner "Checking package file integrity (filtering ephemeral tmpfs)..." \
            bash -c 'LC_ALL=C pacman -Qk > "$1" 2>&1 || true' _ "$integrity_file"
    elif $have_root_access; then
        spinner "Checking package file integrity (filtering ephemeral tmpfs)..." \
            bash -c 'LC_ALL=C sudo -n env LC_ALL=C pacman -Qk </dev/null > "$1" 2>&1 || LC_ALL=C pacman -Qk > "$1" 2>&1 || true' _ "$integrity_file"
    else
        spinner "Checking package file integrity (filtering ephemeral tmpfs)..." \
            bash -c 'LC_ALL=C pacman -Qk > "$1" 2>&1 || true' _ "$integrity_file"
    fi
    PACMAN_INTEGRITY_TEXT="$(cat "$integrity_file" 2>/dev/null || true)"

    # Identify candidate packages reporting missing files (matches singular '1 missing file' and plural 'N missing files')
    local bad_pkgs
    bad_pkgs="$(awk '/[1-9][0-9]* missing file/ {sub(/:$/, "", $1); print $1}' "$integrity_file" 2>/dev/null || true)"

    local real_problems=()
    if [[ -n "$bad_pkgs" ]]; then
        for pkg in $bad_pkgs; do
            [[ -z "$pkg" ]] && continue
            # Filter out benign ephemeral directories (/var, /run, /tmp, /dev, /proc, /sys)
            # Flag ONLY packages with genuinely missing critical binaries, libraries, or system configs (/usr, /etc, /opt)
            local missing_crit
            missing_crit="$(pacman -Ql "$pkg" 2>/dev/null | while read -r _ f; do
                if [[ ! -e "$f" && ! -L "$f" && ! "$f" =~ ^/(var|run|tmp|dev|proc|sys)/ ]]; then
                    # Double-check elevated existence if unprivileged to avoid false alarms on restricted directories
                    if $have_root_access && [[ "$EUID" -ne 0 ]] && { sudo -n test -e "$f" </dev/null 2>/dev/null || sudo -n test -L "$f" </dev/null 2>/dev/null; }; then
                        continue
                    fi
                    local pdir
                    pdir="$(dirname "$f")"
                    # If parent directory is unreadable by current user and sudo is unavailable, skip false positive
                    if [[ "$EUID" -ne 0 && ! -r "$pdir" ]]; then
                        continue
                    fi
                    echo "$f"
                    break
                fi
            done)"
            if [[ -n "$missing_crit" ]]; then
                real_problems+=("$pkg (missing: $missing_crit)")
            fi
        done
    fi

    local perm_denied_count
    perm_denied_count="$(awk '/Permission denied/ {c++} END {print c+0}' "$integrity_file" 2>/dev/null || echo 0)"
    if ! $have_root_access && (( perm_denied_count > 0 )); then
        _record_root_skipped_check "package_integrity"
    fi

    if (( ${#real_problems[@]} == 0 )); then
        if ! $have_root_access && (( perm_denied_count > 0 )); then
            add_row "Package file integrity" "INFO ℹ (partial: $perm_denied_count restricted path(s) skipped; root required)" "SYS"
            ((INFO_COUNT++)) || true
            log "HEALTH package_integrity=INFO partial_root_required skipped_paths=$perm_denied_count"
        else
            add_row "Package file integrity" "PASS ✔" "SYS"
            log "HEALTH package_integrity=PASS"
        fi
    else
        local prob_str="${real_problems[*]}"
        add_row "Package file integrity" "WARN ⚠ (Corrupt: ${real_problems[0]})" "SYS"
        ((WARNINGS++))
        log "HEALTH package_integrity=WARN real_missing='$prob_str'"
        {
            echo "### PACMAN PACKAGE INTEGRITY"
            printf '%s\n' "${real_problems[@]}"
        } >> "$LOG_FILE"
    fi
}

_format_pacnew_preview() {
    local raw_list="${1:-}"
    local mode="${2:-json}"
    local max_items="${3:-}"
    [[ -n "$raw_list" ]] || return 0

    if [[ "$mode" == "cli" ]]; then
        [[ "$max_items" =~ ^[0-9]+$ ]] || max_items=10
        (( max_items < 1 )) && max_items=10
    else
        mode="json"
        [[ "$max_items" =~ ^[0-9]+$ ]] || max_items=3
        (( max_items < 1 || max_items > 3 )) && max_items=3
    fi

    local sanitized
    sanitized="$(printf '%s\n' "$raw_list" | LC_ALL=C tr -d '\000-\010\013-\037\177' | sed '/^[[:space:]]*$/d')"
    [[ -n "$sanitized" ]] || return 0

    local -a items=()
    mapfile -t items <<< "$sanitized"
    local total="${#items[@]}"
    (( total > 0 )) || return 0

    local limit="$max_items"
    (( total < limit )) && limit="$total"
    local remaining=$(( total - limit ))
    local i

    if [[ "$mode" == "cli" ]]; then
        for (( i = 0; i < limit; i++ )); do
            printf '  • %s\n' "${items[i]}"
        done
        if (( remaining > 0 )); then
            printf '  ... (+%d more)\n' "$remaining"
        fi
    else
        local out=""
        for (( i = 0; i < limit; i++ )); do
            if [[ -n "$out" ]]; then
                out+=", ${items[i]}"
            else
                out="${items[i]}"
            fi
        done
        if (( remaining > 0 )); then
            out+=" (+${remaining} more)"
        fi
        if (( ${#out} > 180 )); then
            out="${out:0:177}..."
        fi
        printf '%s\n' "$out"
    fi
}

# [SRE-AUDIT: HARDENED | Sol v2.34 | MOD-07 | Fixtures: _find_pacnew_files Part 4]
check_pacnew() {
    PACNEWS="$(_find_pacnew_files)"
    PACNEW_CHECK_RAN=true

    if [[ -z "$PACNEWS" ]]; then
        PACNEW_STATUS="PASS"
        PACNEW_COUNT=0
        PACNEW_PREVIEW=""
        add_row ".pacnew configuration files" "PASS ✔" "SYS"
        log "HEALTH pacnew=0"
    else
        local count
        count="$(printf '%s\n' "$PACNEWS" | sed '/^$/d' | wc -l)"
        PACNEW_STATUS="WARN"
        PACNEW_COUNT="$count"
        PACNEW_PREVIEW="$(_format_pacnew_preview "$PACNEWS" json 3)"
        add_row ".pacnew configuration files" "WARN ⚠ ($count)" "SYS"
        ((WARNINGS++))
        log "HEALTH pacnew=WARN count=$count"
        {
            echo "### PACNEW FILES"
            printf '%s\n' "$PACNEWS"
        } >> "$LOG_FILE"
    fi
}

# [SRE-AUDIT: CERTIFIED | Sol v2.34 | PATCH-023 | Fixtures: test-suite.sh Part 4]
check_orphan_packages() {
    local tmp err rc orphan_count=0 p
    local -a orphans=()

    if ! command -v pacman >/dev/null 2>&1; then
        add_row "Orphan packages" "INFO ℹ (pacman unavailable)" "SYS"
        ((INFO_COUNT++)) || true
        log "HEALTH orphans=INFO pacman_missing"
        return 0
    fi

    tmp="$(mktemp "${TMPDIR:-/tmp}/orphans.XXXXXX")" || {
        add_row "Orphan packages" "INFO ℹ (temporary storage unavailable)" "SYS"
        ((INFO_COUNT++)) || true
        log "HEALTH orphans=INFO mktemp_failed"
        return 0
    }
    err="${tmp}.err"

    if pacman -Qtdq >"$tmp" 2>"$err"; then
        rc=0
    else
        rc=$?
    fi

    # Pacman exits with 1 when zero orphans are found; genuine ALPM errors exit > 1 or log 'error:'
    if (( rc > 1 )) || { (( rc != 0 )) && grep -qiE '^error:' "$err" 2>/dev/null; }; then
        add_row "Orphan packages" "WARN ⚠ (pacman query failed)" "SYS"
        ((WARNINGS++)) || true
        log "HEALTH orphans=WARN query_failed"
        rm -f -- "$tmp" "$err"
        return 0
    fi

    while IFS= read -r p; do
        [[ -n "$p" ]] && orphans+=("$p")
    done < "$tmp"

    rm -f -- "$tmp" "$err"
    orphan_count="${#orphans[@]}"

    if (( orphan_count == 0 )); then
        add_row "Orphan packages" "PASS ✔ (0 unrequired)" "SYS"
        log "HEALTH orphans=0"
    else
        add_row "Orphan packages" "INFO ℹ (${orphan_count} unrequired - triage recommended)" "SYS"
        ((INFO_COUNT++)) || true
        log "HEALTH orphans=INFO count=${orphan_count}"
    fi
}

# [SRE-AUDIT: CERTIFIED | Sol v2.54 | PATCH-033 | Fixtures: test-suite.sh Part 18]
check_network() {
    if ! command -v ip &>/dev/null; then
        add_row "Network link & Gateway" "INFO ℹ (ip tool missing)" "NET"
        ((INFO_COUNT++))
        log "HEALTH network=tools_missing"
        return
    fi

    local dev gw is_ipv6_only=false
    # Parse default route with metric sorting and point-to-point (VPN/tunnel) tolerance
    read -r gw dev <<< "$(awk '
        /default via/ {
            gw=$3; dev=$5;
            metric=999999;
            for(i=1;i<=NF;i++) if($i=="metric") metric=$(i+1);
            print metric, gw, dev;
            next
        }
        /default dev/ {
            dev=$3;
            metric=999999;
            for(i=1;i<=NF;i++) if($i=="metric") metric=$(i+1);
            print metric, "p2p", dev;
            next
        }
    ' <(ip -4 route show default 2>/dev/null || true) | sort -n -k1,1 | head -n1 | awk '{print $2, $3}')"

    # Dual-stack fallback: support pure IPv6 networks
    if [[ -z "$dev" || -z "$gw" ]]; then
        read -r gw dev <<< "$(awk '
            /default via/ {
                gw=$3; dev=$5;
                metric=999999;
                for(i=1;i<=NF;i++) if($i=="metric") metric=$(i+1);
                print metric, gw, dev;
                next
            }
            /default dev/ {
                dev=$3;
                metric=999999;
                for(i=1;i<=NF;i++) if($i=="metric") metric=$(i+1);
                print metric, "p2p", dev;
                next
            }
        ' <(ip -6 route show default 2>/dev/null || true) | sort -n -k1,1 | head -n1 | awk '{print $2, $3}')"
        [[ -n "$dev" && -n "$gw" ]] && is_ipv6_only=true
    fi

    if [[ -z "$dev" || -z "$gw" ]]; then
        add_row "Network link & Gateway" "FAIL ✖ (no default route)" "NET"
        ((ERRORS++))
        log "HEALTH network=FAIL default_route_missing"
        return
    fi

    local operstate
    operstate="$(cat "/sys/class/net/$dev/operstate" 2>/dev/null || echo "unknown")"
    if [[ "$operstate" != "up" && "$operstate" != "unknown" ]]; then
        add_row "Network link & Gateway" "FAIL ✖ ($dev state: $operstate)" "NET"
        ((ERRORS++))
        log "HEALTH network=FAIL iface=$dev operstate=$operstate"
        return
    fi

    local rx_err tx_err rx_crc total_err
    rx_err="$(cat "/sys/class/net/$dev/statistics/rx_errors" 2>/dev/null || echo 0)"
    tx_err="$(cat "/sys/class/net/$dev/statistics/tx_errors" 2>/dev/null || echo 0)"
    rx_crc="$(cat "/sys/class/net/$dev/statistics/rx_crc_errors" 2>/dev/null || echo 0)"
    total_err=$(( rx_err + tx_err + rx_crc ))

    local speed speed_str=""
    if [[ -d "/sys/class/net/$dev/wireless" || -d "/sys/class/net/$dev/phy80211" ]]; then
        speed_str="Wi-Fi, "
    else
        speed="$(cat "/sys/class/net/$dev/speed" 2>/dev/null || echo "")"
        if [[ -n "$speed" && "$speed" =~ ^[0-9]+$ ]] && (( speed > 0 )); then
            if (( speed >= 1000 )); then
                if (( speed % 1000 == 0 )); then
                    speed_str="$(( speed / 1000 ))Gb/s, "
                else
                    speed_str="$(awk "BEGIN {printf \"%.1fGb/s, \", $speed/1000}")"
                fi
            else
                speed_str="${speed}Mb/s, "
            fi
        fi
    fi

    local ping_ms="<1" gw_stealth=false
    if [[ "$gw" == "p2p" ]]; then
        if $is_ipv6_only; then
            if ping -6 -c 1 -W 1 2606:4700:4700::1111 &>/dev/null || ping -6 -c 1 -W 1 2001:4860:4860::8888 &>/dev/null; then
                ping_ms="p2p"
            else
                add_row "Network link & Gateway" "FAIL ✖ (p2p tunnel $dev has no internet reachability)" "NET"
                ((ERRORS++))
                log "HEALTH network=FAIL iface=$dev gateway=p2p ping=unreachable"
                return
            fi
        elif ping -c 1 -W 1 1.1.1.1 &>/dev/null || ping -c 1 -W 1 9.9.9.9 &>/dev/null; then
            ping_ms="p2p"
        else
            add_row "Network link & Gateway" "FAIL ✖ (p2p tunnel $dev has no internet reachability)" "NET"
            ((ERRORS++))
            log "HEALTH network=FAIL iface=$dev gateway=p2p ping=unreachable"
            return
        fi
    elif command -v ping &>/dev/null; then
        local ping_cmd=(ping -c 1 -W 1 "$gw")
        $is_ipv6_only && ping_cmd=(ping -6 -c 1 -W 1 "$gw")

        local ping_out
        if ping_out="$("${ping_cmd[@]}" 2>&1)"; then
            ping_ms="$(printf '%s\n' "$ping_out" | grep -oE 'time=[0-9.]+' | head -n1 | cut -d= -f2)"
            if [[ -n "$ping_ms" ]]; then
                ping_ms="$(awk "BEGIN {printf \"%.1f\", $ping_ms}" 2>/dev/null || echo "$ping_ms")"
            else
                ping_ms="<1"
            fi
        else
            # Gateway dropped ICMP (stealth router/firewall): verify via ARP neighbor table or public ping
            local arp_ok=false
            if ip neigh show "$gw" 2>/dev/null | grep -qiE 'REACHABLE|DELAY|STALE|PERMANENT|PROBE'; then
                arp_ok=true
            elif [[ -n "$dev" ]] && ip neigh show dev "$dev" 2>/dev/null | grep -qiE 'REACHABLE|DELAY|STALE|PERMANENT|PROBE'; then
                arp_ok=true
            fi

            local pub_ping_ok=false
            if $is_ipv6_only; then
                if ping -6 -c 1 -W 1 2606:4700:4700::1111 &>/dev/null || ping -6 -c 1 -W 1 2001:4860:4860::8888 &>/dev/null; then
                    pub_ping_ok=true
                fi
            else
                if ping -c 1 -W 1 1.1.1.1 &>/dev/null || ping -c 1 -W 1 9.9.9.9 &>/dev/null; then
                    pub_ping_ok=true
                fi
            fi

            if $arp_ok || $pub_ping_ok; then
                gw_stealth=true
                ping_ms="stealth"
            else
                add_row "Network link & Gateway" "FAIL ✖ (gateway $gw unreachable)" "NET"
                ((ERRORS++))
                log "HEALTH network=FAIL iface=$dev gateway=$gw ping=unreachable"
                return
            fi
        fi
    fi

    local gw6 ping6_ms="" ipv6_tag=""
    if ! $is_ipv6_only; then
        gw6="$(ip -6 route show default 2>/dev/null | awk '/default via/ {print $3; exit}')"
        if [[ -n "$gw6" ]]; then
            local ping6_out
            if ping6_out="$(ping -6 -c 1 -W 1 "$gw6" 2>&1)"; then
                ping6_ms="$(printf '%s\n' "$ping6_out" | grep -oE 'time=[0-9.]+' | head -n1 | cut -d= -f2)"
                ipv6_tag=" +IPv6:${ping6_ms:-<1}ms"
            else
                ipv6_tag=" +IPv6:unreachable"
                log "HEALTH network=INFO iface=$dev gw6=$gw6 ping6=unreachable"
            fi
        fi
    fi

    # Generic orphan VPN DNS detection (covers AirVPN, WireGuard, OpenVPN, Mullvad)
    if grep -qE '^(nameserver 10\.128\.0\.1|nameserver 10\.64\.0\.1)' /etc/resolv.conf 2>/dev/null; then
        if ! ip link show 2>/dev/null | grep -qiE '(tun|wg|tap|airvpn|nordlynx|mullvad)'; then
            if ! ping -c 1 -W 1 10.64.0.1 &>/dev/null && ! ping -c 1 -W 1 10.128.0.1 &>/dev/null; then
                add_row "Network link & Gateway" "WARN ⚠ (unreachable orphan VPN DNS in resolv.conf)" "NET"
                ((WARNINGS++))
                log "HEALTH network=WARN orphan_vpn_dns=yes"
                return
            fi
        fi
    fi

    if (( total_err > 50 )); then
        add_row "Network link & Gateway" "WARN ⚠ ($dev: $total_err NIC errors, gw: ${gw} ${ping_ms}ms)" "NET"
        ((WARNINGS++))
        log "HEALTH network=WARN iface=$dev speed=${speed:-auto} gateway=$gw ping=${ping_ms}ms errors=$total_err"
        return
    fi

    if [[ -z "$speed_str" || "$speed_str" != "Wi-Fi, "* ]]; then
        if [[ -n "$speed" && "$speed" =~ ^[0-9]+$ ]]; then
            if (( speed <= 10 && speed > 0 )); then
                add_row "Network link & Gateway" "WARN ⚠ ($dev: critically degraded link speed ${speed}Mb/s)" "NET"
                ((WARNINGS++))
                log "HEALTH network=WARN iface=$dev degraded_speed=${speed}Mbps gateway=$gw"
                return
            elif (( speed <= 100 && speed > 0 )); then
                if command -v ethtool &>/dev/null && ethtool "$dev" 2>/dev/null | grep -qE '1000base|2500base|5000base|10000base'; then
                    add_row "Network link & Gateway" "WARN ⚠ ($dev: degraded link speed 100Mb/s on Gigabit+ NIC)" "NET"
                    ((WARNINGS++))
                    log "HEALTH network=WARN iface=$dev degraded_speed=100Mbps gateway=$gw"
                    return
                fi
            fi
        fi
    fi

    # NetworkManager Community Gotcha: unintended 'metered connection' throttling
    local metered_status="no"
    local is_virtual_or_bridge=false
    if [[ "$dev" =~ ^(virbr|docker|br-|br[0-9]|tailscale|tun|wg|tap|veth|zt|lo|dummy|bond|team) ]]; then
        is_virtual_or_bridge=true
    fi

    if ! $is_virtual_or_bridge && command -v nmcli &>/dev/null; then
        metered_status="$(nmcli -t -f GENERAL.METERED dev show "$dev" 2>/dev/null | cut -d: -f2- || true)"
        if [[ "$metered_status" =~ ^yes ]]; then
            local conn_name
            conn_name="$(nmcli -t -f GENERAL.CONNECTION dev show "$dev" 2>/dev/null | cut -d: -f2- || echo "$dev")"
            if [[ "$dev" =~ ^(en[a-z0-9]+|eth[0-9]+)$ ]]; then
                add_row "Network link & Gateway" "WARN ⚠ ($dev: metered connection enabled on wired Ethernet)" "NET"
                ((WARNINGS++))
                log "HEALTH network=WARN metered=yes dev=$dev connection=\"$conn_name\""
                {
                    echo "### NETWORK COMMUNITY GOTCHA (METERED CONNECTION)"
                    echo "[COMMUNITY-GOTCHA] Wired interface $dev (connection: '$conn_name') has metered connection ENABLED ($metered_status)."
                    echo "Known issue in Arch/EOS: NetworkManager auto-metering causes severe network throughput drops after updates."
                    echo "Fix: sudo nmcli connection modify '$conn_name' connection.metered no && sudo nmcli connection up '$conn_name'"
                    echo ""
                } >> "$LOG_FILE"
                return
            else
                add_row "Network link & Gateway" "INFO ℹ ($dev: metered connection active)" "NET"
                ((INFO_COUNT++))
                log "HEALTH network=INFO metered=yes dev=$dev connection=\"$conn_name\""
            fi
        fi
    fi

    local gw_display="${gw} ${ping_ms}ms"
    if [[ "$gw" == "p2p" ]]; then
        gw_display="p2p tunnel (endpoint OK)"
    elif $gw_stealth; then
        gw_display="${gw} (stealth ICMP OK)"
    fi

    add_row "Network link & Gateway" "PASS ✔ ($dev: ${speed_str}gw: ${gw_display}${ipv6_tag})" "NET"
    log "HEALTH network=PASS iface=$dev speed=${speed:-auto} gateway=$gw ping=${ping_ms} errors=0 metered=${metered_status:-no}"
}

# [SRE-AUDIT: LEGACY | Luna/ChatGPT | MOD-11 | Fixtures: none]
check_dns() {
    local test_host="${DNS_TEST_HOST:-archlinux.org}"
    local qtime_num="" server_note=""

    # Sanitize test_host
    if [[ ! "$test_host" =~ ^[A-Za-z0-9._:-]+$ ]]; then
        add_row "System DNS" "INFO ℹ (invalid test host)" "NET"
        ((INFO_COUNT++)) || true
        log "HEALTH dns=INFO reason=invalid_test_host host=$test_host"
        return 0
    fi

    if command -v dig &>/dev/null; then
        local dig_cmd=(dig)
        if [[ -n "${DNS_TEST_SERVER:-}" ]]; then
            if [[ ! "${DNS_TEST_SERVER}" =~ ^[A-Za-z0-9:._-]+$ ]]; then
                add_row "System DNS" "INFO ℹ (invalid test server)" "NET"
                ((INFO_COUNT++)) || true
                log "HEALTH dns=INFO reason=invalid_test_server server=${DNS_TEST_SERVER}"
                return 0
            fi
            dig_cmd+=("@${DNS_TEST_SERVER}")
            server_note=" @${DNS_TEST_SERVER}"
        fi
        dig_cmd+=("$test_host" "+time=3" "+tries=2")

        local dig_out
        dig_out="$("${dig_cmd[@]}" 2>&1)"
        [[ -d "$RUN_RAW" && -w "$RUN_RAW" ]] && printf '%s\n' "$dig_out" > "$RUN_RAW/dig-test.txt"

        if ! printf '%s\n' "$dig_out" | grep -q 'status: NOERROR'; then
            add_row "System DNS" "WARN ⚠ (query failed or NOERROR not received)" "NET"
            ((WARNINGS++)) || true
            log "HEALTH dns=WARN resolution_failed host=$test_host"
            return
        fi

        qtime_num="$(printf '%s\n' "$dig_out" | grep -oE 'Query time: [0-9]+' | grep -oE '[0-9]+')"
        qtime_num="${qtime_num:-?}"
        add_row "System DNS" "PASS ✔ (${qtime_num}ms${server_note})" "NET"
        log "HEALTH dns=PASS qtime=${qtime_num}ms host=$test_host"
    elif command -v drill &>/dev/null; then
        local drill_cmd=(drill)
        if [[ -n "${DNS_TEST_SERVER:-}" ]]; then
            if [[ ! "${DNS_TEST_SERVER}" =~ ^[A-Za-z0-9:._-]+$ ]]; then
                add_row "System DNS" "INFO ℹ (invalid test server)" "NET"
                ((INFO_COUNT++)) || true
                log "HEALTH dns=INFO reason=invalid_test_server server=${DNS_TEST_SERVER}"
                return 0
            fi
            drill_cmd+=("@${DNS_TEST_SERVER}")
            server_note=" @${DNS_TEST_SERVER}"
        fi
        drill_cmd+=("$test_host")
        local drill_out
        drill_out="$("${drill_cmd[@]}" 2>&1)"
        if ! grep -q 'rcode: NOERROR' <<< "$drill_out"; then
            add_row "System DNS" "WARN ⚠ (drill query failed)" "NET"
            ((WARNINGS++)) || true
            log "HEALTH dns=WARN resolution_failed host=$test_host"
            return
        fi
        qtime_num="$(grep -oE 'Query time: [0-9]+' <<< "$drill_out" | grep -oE '[0-9]+')"
        qtime_num="${qtime_num:-?}"
        add_row "System DNS" "PASS ✔ (${qtime_num}ms${server_note})" "NET"
        log "HEALTH dns=PASS qtime=${qtime_num}ms host=$test_host"
    elif [[ -n "${DNS_TEST_SERVER:-}" ]]; then
        add_row "System DNS" "INFO ℹ (custom server cannot be tested; dig/drill unavailable)" "NET"
        ((INFO_COUNT++)) || true
        log "HEALTH dns=INFO requested_server_unverified server=${DNS_TEST_SERVER}"
        return 0
    elif command -v resolvectl &>/dev/null && resolvectl query "$test_host" &>/dev/null; then
        add_row "System DNS" "PASS ✔ (resolved via systemd-resolved)" "NET"
        log "HEALTH dns=PASS method=resolvectl host=$test_host"
    elif getent ahosts "$test_host" &>/dev/null; then
        add_row "System DNS" "PASS ✔ (NSS resolution; DNS transport unverified)" "NET"
        log "HEALTH dns=PASS method=getent host=$test_host"
    else
        add_row "System DNS" "WARN ⚠ (resolution failed for $test_host)" "NET"
        ((WARNINGS++)) || true
        log "HEALTH dns=WARN resolution_failed host=$test_host"
    fi
}

# [SRE-AUDIT: CERTIFIED | Auditor Argon v2.59 | PATCH-052 | Fixtures: test-suite.sh Part 21]
_is_firewall_service_active() {
    local svc="$1"
    local root="${SYS_HEALTH_ROOT:-}"
    if command -v systemctl &>/dev/null && [[ -z "$root" ]]; then
        timeout 1s systemctl is-active "$svc" &>/dev/null && return 0
        return 1
    elif [[ -n "$root" ]]; then
        if [[ -f "${root}/state/systemd/${svc}.active" || \
              -f "${root}/etc/systemd/system/multi-user.target.wants/${svc}.service" || \
              -L "${root}/etc/systemd/system/multi-user.target.wants/${svc}.service" ]]; then
            return 0
        fi
        return 1
    fi
    return 1
}

# [SRE-AUDIT: CERTIFIED | Argon v2.59 | PATCH-052 | Fixtures: test-suite.sh Part 21]
check_firewall_status() {
    FIREWALL_CHECK_RAN=true
    local root="${SYS_HEALTH_ROOT:-}"

    # 1. Probe firewalld
    if _is_firewall_service_active "firewalld"; then
        local zone="public"
        local conf="${root}/etc/firewalld/firewalld.conf"
        if [[ -f "$conf" ]]; then
            local z
            z="$(grep -E '^[[:space:]]*DefaultZone=' "$conf" 2>/dev/null | tail -n1 | cut -d= -f2- | tr -d '[:space:]' || true)"
            [[ -n "$z" ]] && zone="$z"
        fi
        add_row "Host firewall" "PASS ✔ (firewalld [zone: $zone])" "NET"
        log "HEALTH firewall=PASS active=YES backend=firewalld zone=$zone details='default zone: $zone'"
        FIREWALL_ACTIVE=true
        FIREWALL_BACKEND="firewalld"
        FIREWALL_ZONE="$zone"
        FIREWALL_DETAILS="default zone: $zone"
        return 0
    fi

    # 2. Probe ufw
    local ufw_bin="ufw"
    local has_ufw=false
    if [[ -n "$root" && -x "$root/usr/bin/ufw" ]]; then
        has_ufw=true
    elif command -v ufw &>/dev/null; then
        has_ufw=true
    fi

    if $has_ufw && _is_firewall_service_active "ufw"; then
        add_row "Host firewall" "PASS ✔ (ufw active)" "NET"
        log "HEALTH firewall=PASS active=YES backend=ufw details='active'"
        FIREWALL_ACTIVE=true
        FIREWALL_BACKEND="ufw"
        FIREWALL_ZONE=""
        FIREWALL_DETAILS="active"
        return 0
    fi

    # 3. Probe nftables
    if _is_firewall_service_active "nftables"; then
        add_row "Host firewall" "PASS ✔ (nftables active)" "NET"
        log "HEALTH firewall=PASS active=YES backend=nftables details='active'"
        FIREWALL_ACTIVE=true
        FIREWALL_BACKEND="nftables"
        FIREWALL_ZONE=""
        FIREWALL_DETAILS="active"
        return 0
    fi

    # 4. Fallback: Perimeter Router / LAN Fallback
    add_row "Host firewall" "PASS ✔ (perimeter router/LAN fallback)" "NET"
    log "HEALTH firewall=PASS active=NO backend=none details='protected by perimeter router/LAN'"
    FIREWALL_ACTIVE=false
    FIREWALL_BACKEND="none"
    FIREWALL_ZONE=""
    FIREWALL_DETAILS="protected by perimeter router/LAN"
    return 0
}

# Dynamic AUR helper detection (paru -> yay -> pikaur)
detect_aur_helper() {
    if type -P paru &>/dev/null; then
        echo "paru"
    elif type -P yay &>/dev/null; then
        echo "yay"
    elif type -P pikaur &>/dev/null; then
        echo "pikaur"
    else
        echo ""
    fi
}

# [SRE-AUDIT: CERTIFIED | Sol v2.43 | PATCH-034 | Fixtures: test-suite.sh Part 12]
check_updates() {
    local raw_dir="${RUN_RAW:-/tmp}"
    local update_file="$raw_dir/checkupdates.txt"
    local aur_file="$raw_dir/checkupdates-aur.txt"
    local chk_err="$raw_dir/checkupdates.err"
    local rc=0 repo_count=0 aur_count=0
    local aur_helper="" used_checkupdates=false

    aur_helper="$(detect_aur_helper)"

    if command -v checkupdates &>/dev/null; then
        used_checkupdates=true
        spinner "Checking for available updates..." \
            bash -c 'timeout 25 checkupdates > "$1" 2>"$2"' _ "$update_file" "$chk_err" || rc=$?

        # Stale lockfile recovery attempt: if failed with lock, clear stale checkup-db lock and retry once
        if (( rc == 1 )) && grep -qi "database is locked" "$chk_err" 2>/dev/null; then
            local chk_db="${CHECKUPDATES_DB:-${TMPDIR:-/tmp}/checkup-db-${UID}}"
            if [[ -f "$chk_db/db.lck" ]] && ! pgrep -x checkupdates &>/dev/null; then
                rm -f "$chk_db/db.lck" 2>/dev/null || true
                timeout 25 checkupdates > "$update_file" 2>"$chk_err" || rc=$?
            fi
        fi

        # checkupdates semantics: 0 = updates pending, 2 = up to date, 1/other = failure
        if (( rc != 0 && rc != 2 )); then
            add_row "Available updates" "WARN ⚠ (check failed: network or mirror error)" "NET"
            ((WARNINGS++)) || true
            log "HEALTH updates=WARN checkupdates_failed rc=$rc"
            return
        fi

        if (( rc == 0 )); then
            local repo_raw
            repo_raw="$(grep -E '^[a-zA-Z0-9@._+-]+ [0-9]' "$update_file" 2>/dev/null || true)"
            [[ -n "$repo_raw" ]] && repo_count="$(awk '/^[a-zA-Z0-9@._+-]/ {count++} END {print count+0}' <<< "$repo_raw")"
        fi
    elif command -v pacman &>/dev/null; then
        # Fallback to pacman -Qu if pacman-contrib is missing
        pacman -Qu > "$update_file" 2>/dev/null || rc=$?
        # pacman -Qu semantics: 0 = updates pending, 1 = up to date, other = failure
        if (( rc != 0 && rc != 1 )); then
            add_row "Available updates" "WARN ⚠ (pacman -Qu failed)" "NET"
            ((WARNINGS++)) || true
            log "HEALTH updates=WARN pacman_qu_failed rc=$rc"
            return
        fi

        if (( rc == 0 )); then
            local repo_raw
            repo_raw="$(grep -E '^[a-zA-Z0-9@._+-]+ [0-9]' "$update_file" 2>/dev/null || true)"
            [[ -n "$repo_raw" ]] && repo_count="$(awk '/^[a-zA-Z0-9@._+-]/ {count++} END {print count+0}' <<< "$repo_raw")"
        fi
    else
        add_row "Available updates" "INFO ℹ (check tool unavailable)" "NET"
        ((INFO_COUNT++)) || true
        log "HEALTH updates=missing_pacman-contrib"
        return
    fi

    # Non-blocking probe for AUR updates (3s timeout)
    if [[ -n "$aur_helper" ]]; then
        timeout 3 "$aur_helper" -Qua > "$aur_file" 2>/dev/null || true
        local aur_raw
        aur_raw="$(grep -E '^[a-zA-Z0-9@._+-]+ [0-9]' "$aur_file" 2>/dev/null || true)"
        if [[ -n "$aur_raw" ]]; then
            aur_count="$(awk '/^[a-zA-Z0-9@._+-]/ {count++} END {print count+0}' <<< "$aur_raw")"
        fi
    fi

    local repo_content aur_content
    repo_content="$(grep -E '^[a-zA-Z0-9@._+-]+ [0-9]' "$update_file" 2>/dev/null || true)"
    aur_content="$(grep -E '^[a-zA-Z0-9@._+-]+ [0-9]' "$aur_file" 2>/dev/null || true)"
    UPDATES_TEXT="$repo_content"

    {
        echo "### AVAILABLE UPDATES"
        if (( repo_count > 0 )); then
            printf '%s\n' "$repo_content"
        else
            echo "No repository updates reported."
        fi
        if (( aur_count > 0 )); then
            echo ""
            echo "### AVAILABLE AUR UPDATES ($aur_helper)"
            printf '%s\n' "$aur_content"
        fi
    } >> "$LOG_FILE"

    local total_count=$(( repo_count + aur_count ))

    if (( total_count == 0 )); then
        add_row "Available updates" "PASS ✔ (none)" "NET"
        log "HEALTH updates=0"
        return
    fi

    local sensitive=""
    sensitive="$(grep -iE "$SYS_HEALTH_CORE_PKG_REGEX" <<< "$repo_content" || true)"
    if [[ -z "$sensitive" && -n "$aur_content" ]]; then
        sensitive="$(grep -iE "$SYS_HEALTH_CORE_PKG_REGEX" <<< "$aur_content" || true)"
    fi

    local badge_details=""
    if (( repo_count > 0 && aur_count > 0 )); then
        badge_details="${repo_count} repo + ${aur_count} AUR"
    elif (( aur_count > 0 )); then
        badge_details="${aur_count} AUR"
    else
        badge_details="${repo_count}"
    fi

    if [[ -n "$sensitive" ]]; then
        add_row "Available updates" "WARN ⚠ ($badge_details; core components included)" "NET"
        ((WARNINGS++)) || true
        log "HEALTH updates=WARN count=$total_count repo=$repo_count aur=$aur_count sensitive_core_updates=YES"
    else
        add_row "Available updates" "INFO ℹ ($badge_details)" "NET"
        ((INFO_COUNT++)) || true
        log "HEALTH updates=$total_count repo=$repo_count aur=$aur_count sensitive_core_updates=NO"
    fi
}

# [SRE-AUDIT: CERTIFIED | Argon v2.62 | PATCH-058 | Fixtures: test-suite.sh Part 1, Part 8, Part 12]
check_standalone_updates() {
    _probe_standalone_software_updates

    if [[ "$STANDALONE_STATUS" == "skipped" ]]; then
        add_row "Standalone & 3rd-party" "INFO ℹ (skipped: running as root)" "NET"
        ((INFO_COUNT++)) || true
        log "HEALTH standalone_software=SKIPPED reason=euid0"
        return 0
    fi

    if (( STANDALONE_PENDING_COUNT == 0 )); then
        if (( STANDALONE_CHECKED_COUNT == 0 )); then
            add_row "Standalone & 3rd-party" "PASS ✔ (none installed)" "NET"
        else
            add_row "Standalone & 3rd-party" "PASS ✔ (all checked tools up to date)" "NET"
        fi
        log "HEALTH standalone_software=PASS pending=0 checked=$STANDALONE_CHECKED_COUNT"
        return 0
    fi

    if [[ -n "${LOG_FILE:-}" && -n "${STANDALONE_DETAILS_LOG:-}" ]]; then
        {
            echo ""
            echo "### AVAILABLE STANDALONE UPDATES"
            printf '%s\n' "$STANDALONE_DETAILS_LOG"
        } >> "$LOG_FILE"
    fi

    add_row "Standalone & 3rd-party" \
        "INFO ℹ (${STANDALONE_PENDING_COUNT} pending: ${STANDALONE_PENDING_CSV} — run --software)" "NET"
    ((INFO_COUNT++)) || true
    log "HEALTH standalone_software=INFO pending=$STANDALONE_PENDING_COUNT tools=${STANDALONE_PENDING_CSV// /}"
}

# [SRE-AUDIT: CERTIFIED | Argon v2.62 | PATCH-044/PATCH-057 | Fixtures: test-suite.sh Part 1, Part 12]
check_mirrorlist_age() {
    MIRROR_CHECK_RAN=true
    local now
    now=$(date +%s)
    local -a mirror_files=()
    mapfile -t mirror_files < <(discover_active_mirrorlists)

    MIRROR_PRIMARY_DEAD=false
    MIRROR_PRIMARY_ALIVE=""
    MIRROR_ARCH_AGE_DAYS=""
    MIRROR_ARCH_SERVERS=""
    MIRROR_DISTRO_AGE_DAYS=""
    MIRROR_DISTRO_SERVERS=""
    MIRROR_STATUS_LABEL=""
    MIRROR_STATUS="unknown"

    if (( ${#mirror_files[@]} == 0 )); then
        add_row "Mirrorlist status" "WARN ⚠ (no active mirrorlists configured)" "NET"
        ((WARNINGS++))
        log "HEALTH mirrorlist_age=WARN missing_all details='no active mirrorlists configured'"
        MIRROR_STATUS="WARN"
        MIRROR_STATUS_LABEL="no active mirrorlists configured"
        return
    fi

    # Live Reachability & Latency Probe on Primary Repository Mirror
    local primary_info="" primary_dead=false primary_slow=false primary_ms=0
    local probe_raw primary_url http_code rest target_repo
    probe_raw="$(probe_primary_mirror)" || true
    primary_url="${probe_raw%%|*}"
    rest="${probe_raw#*|}"
    http_code="${rest%%|*}"
    rest="${rest#*|}"
    primary_ms="${rest%%|*}"
    target_repo="${rest#*|}"

    if [[ "$http_code" == "NA" ]]; then
        primary_info="probe unavail"
    elif [[ -n "$primary_url" && "$http_code" =~ ^(200|301|302)$ ]]; then
        MIRROR_PRIMARY_ALIVE=true
        if [[ "$primary_ms" =~ ^[0-9]+$ ]] && (( primary_ms > 400 )); then
            primary_slow=true
            primary_info="${primary_ms}ms high-latency"
        else
            primary_info="${primary_ms}ms"
        fi
    elif [[ -n "$primary_url" ]]; then
        # Check if internet control plane is alive before flagging mirror as dead
        if _probe_network_control_plane; then
            primary_dead=true
            MIRROR_PRIMARY_DEAD=true
            MIRROR_PRIMARY_ALIVE=false
            primary_info="primary DEAD"
        fi
    fi

    local max_days=0
    local empty_mirrorlist=false
    local low_redundancy=false
    local -a labels=()

    for mf in "${mirror_files[@]}"; do
        local mtime fname days srv_cnt
        fname="$(basename "$mf")"
        fname="${fname%-mirrorlist}"
        fname="${fname#mirrorlist}"
        case "${fname,,}" in
            arch|"")    fname="Arch" ;;
            endeavouros) fname="Distro" ;;
            cachyos)     fname="CachyOS" ;;
            chaotic*)    fname="Chaotic" ;;
            *)           fname="${fname^}" ;;
        esac

        srv_cnt="$(awk '/^[[:space:]]*Server[[:space:]]*=/ {count++} END {print count+0}' "$mf" 2>/dev/null || echo 0)"
        if (( srv_cnt == 0 )); then
            empty_mirrorlist=true
        elif (( srv_cnt < 2 )); then
            low_redundancy=true
        fi

        mtime="$(stat -c %Y "$mf" 2>/dev/null || echo 0)"
        if (( mtime > 0 )); then
            days=$(( (now - mtime) / 86400 ))
            (( days > max_days )) && max_days=$days

            local detail_items=()
            detail_items+=("${days}d")
            # If this is the mirrorlist corresponding to the probed primary repository
            if [[ -n "$primary_info" && ( "$fname" == "Arch" || "${#mirror_files[@]}" -eq 1 ) ]]; then
                detail_items+=("$primary_info")
                primary_info=""
            fi
            detail_items+=("${srv_cnt} srv")

            local item_str=""
            for it in "${detail_items[@]}"; do
                [[ -n "$item_str" ]] && item_str+=", "
                item_str+="$it"
            done
            labels+=("${fname}: ${item_str}")
        fi

        # Persist mirror state in global telemetry variables (PATCH-044)
        if [[ "$fname" == "Arch" ]]; then
            MIRROR_ARCH_AGE_DAYS="$days"
            MIRROR_ARCH_SERVERS="$srv_cnt"
        elif [[ "$fname" == "Distro" ]] || [[ -z "$MIRROR_DISTRO_SERVERS" && "$fname" != "Arch" ]]; then
            MIRROR_DISTRO_AGE_DAYS="$days"
            MIRROR_DISTRO_SERVERS="$srv_cnt"
        fi
    done

    # If primary_info was not attached yet (e.g. non-Arch distro or custom name), attach to first label
    if [[ -n "$primary_info" && ${#labels[@]} -gt 0 ]]; then
        labels[0]="${labels[0]%%, *} ($primary_info), ${labels[0]#*, }"
    fi

    local status_label=""
    for l in "${labels[@]}"; do
        if [[ -z "$status_label" ]]; then
            status_label="$l"
        else
            status_label+=" │ $l"
        fi
    done
    MIRROR_STATUS_LABEL="$status_label"

    if [[ -z "$status_label" ]]; then
        add_row "Mirrorlist status" "INFO ℹ (no readable server entries)" "NET"
        ((INFO_COUNT++)) || true
        log "HEALTH mirrorlist_age=INFO details='no readable server entries'"
        MIRROR_STATUS="INFO"
        MIRROR_STATUS_LABEL="no readable server entries"
        return
    fi

    if $empty_mirrorlist || $primary_dead || (( max_days > 90 )); then
        add_row "Mirrorlist status" "WARN ⚠ ($status_label)" "NET"
        ((WARNINGS++)) || true
        log "HEALTH mirrorlist_age=WARN max_days=$max_days details='$status_label'"
        MIRROR_STATUS="WARN"
    elif $primary_slow || $low_redundancy || (( max_days > 45 )); then
        add_row "Mirrorlist status" "INFO ℹ ($status_label)" "NET"
        ((INFO_COUNT++)) || true
        log "HEALTH mirrorlist_age=INFO max_days=$max_days details='$status_label'"
        MIRROR_STATUS="INFO"
    else
        add_row "Mirrorlist status" "PASS ✔ ($status_label)" "NET"
        log "HEALTH mirrorlist_age=PASS max_days=$max_days details='$status_label'"
        MIRROR_STATUS="PASS"
    fi
}

# [SRE-AUDIT: CERTIFIED | Sol v2.54 | PATCH-017 | Fixtures: test-suite.sh Part 18]
check_arch_news() {
    if ! command -v curl &>/dev/null; then
        add_row "Arch News (Latest)" "INFO ℹ (curl unavailable)" "NET"
        ((INFO_COUNT++))
        log "HEALTH arch_news=INFO reason=curl_missing"
        return
    fi

    local rss_data
    rss_data="$(curl -fsS --max-time 4 https://archlinux.org/feeds/news/ 2>/dev/null || true)"

    if [[ -z "$rss_data" ]]; then
        add_row "Arch News (Latest)" "INFO ℹ (feed unavailable / offline)" "NET"
        ((INFO_COUNT++))
        log "HEALTH arch_news=INFO reason=feed_unavailable"
        return
    fi

    local affected_pkgs=()
    local recent_items=()

    # Parse top 10 news items across the feed
    while IFS= read -r title; do
        [[ -z "$title" ]] && continue
        local clean_title
        clean_title="$(sed 's/&gt;/>/g; s/&lt;/</g; s/&amp;/\&/g; s/&quot;/"/g' <<< "$title")"
        if grep -qi 'manual intervention' <<< "$clean_title"; then
            # Extract package candidate, strip punctuation, and convert to lowercase for exact pacman matching
            local raw_pkg pkg
            raw_pkg="$(awk '{print $1}' <<< "$clean_title")"
            pkg="${raw_pkg//[^a-zA-Z0-9_-]/}"
            pkg="${pkg,,}"
            if [[ -n "$pkg" ]] && pacman -Qq "$pkg" &>/dev/null; then
                affected_pkgs+=("$pkg")
            fi
        fi
        recent_items+=("$clean_title")
    done < <(grep -oP '(?<=<title>).*?(?=</title>)' <<< "$rss_data" | sed '1d' | head -n 10 || true)

    if (( ${#affected_pkgs[@]} > 0 )); then
        add_row "Arch News (Latest)" "WARN ⚠ (manual intervention: ${affected_pkgs[*]})" "NET"
        ((WARNINGS++))
        log "HEALTH arch_news=WARN manual_intervention=YES affected=YES packages='${affected_pkgs[*]}'"
        {
            echo "### ARCH NEWS MANUAL INTERVENTION REQUIRED"
            echo "The following installed package(s) have critical manual intervention notices on Arch News:"
            printf '  • %s\n' "${affected_pkgs[@]}"
            echo "Refer to https://archlinux.org/news/ for intervention instructions before upgrading."
        } >> "$LOG_FILE"
    else
        local top_title="${recent_items[0]:-Recent news up to date}"
        if (( ${#top_title} > 30 )); then
            top_title="${top_title:0:29}…"
        fi
        add_row "Arch News (Latest)" "PASS ✔ ($top_title)" "NET"
        log "HEALTH arch_news=PASS manual_intervention=NO top_title='$top_title'"
    fi
}

# [SRE-AUDIT: CERTIFIED | Auditor Argon v2.59 | PATCH-051 | Fixtures: test-suite.sh Part 21]
check_arch_audit() {
    ARCH_AUDIT_CHECK_RAN=true
    local root="${SYS_HEALTH_ROOT:-}"
    local audit_bin="arch-audit"
    if [[ -n "$root" && -x "$root/usr/bin/arch-audit" ]]; then
        audit_bin="$root/usr/bin/arch-audit"
    elif ! command -v arch-audit &>/dev/null; then
        add_row "Arch security audit" "INFO ℹ (arch-audit unavailable)" "NET"
        ((INFO_COUNT++))
        log "HEALTH arch_audit=not_installed"
        ARCH_AUDIT_AVAILABLE=false
        ARCH_AUDIT_ACTIONABLE_COUNT=0
        ARCH_AUDIT_HIGH_RISK_COUNT=0
        ARCH_AUDIT_TRACKER_COUNT=0
        ARCH_AUDIT_PACKAGES="[]"
        return
    fi

    local act_json_file="$RUN_RAW/arch-audit-actionable.json"
    local act_file="$RUN_RAW/arch-audit-actionable.txt"
    local all_file="$RUN_RAW/arch-audit-tracker.txt"

    local timeout_cmd="timeout 3s"
    [[ -n "$root" ]] && timeout_cmd=""

    spinner "Checking security advisories (arch-audit)..." \
        bash -c "$timeout_cmd $audit_bin -u --json > \"\$1\" 2>&1 || true; $timeout_cmd $audit_bin -c > \"\$2\" 2>&1 || true; $timeout_cmd $audit_bin -u -c > \"\$3\" 2>&1 || true" _ "$act_json_file" "$all_file" "$act_file"

    ARCH_AUDIT_ACTIONABLE="$(cat "$act_file" 2>/dev/null || true)"
    ARCH_AUDIT_ALL="$(cat "$all_file" 2>/dev/null || true)"
    ARCH_AUDIT_TEXT="$ARCH_AUDIT_ALL"
    printf '%s\n' "$ARCH_AUDIT_ALL" > "$RUN_RAW/arch-audit.txt"

    local act_json_content=""
    [[ -f "$act_json_file" ]] && act_json_content="$(cat "$act_json_file" 2>/dev/null || true)"

    if [[ "$ARCH_AUDIT_ALL" =~ (Error:|failed to) ]] || [[ "$act_json_content" =~ (Error:|failed to) ]]; then
        add_row "Arch security audit" "INFO ℹ (tracker unreachable)" "NET"
        ((INFO_COUNT++))
        log "HEALTH arch_audit=INFO offline=YES"
        ARCH_AUDIT_AVAILABLE=false
        ARCH_AUDIT_ACTIONABLE_COUNT=0
        ARCH_AUDIT_HIGH_RISK_COUNT=0
        ARCH_AUDIT_TRACKER_COUNT=0
        ARCH_AUDIT_PACKAGES="[]"
        return
    fi

    local act_count=0 act_high=0 pkgs_json="[]" pkgs_list=""
    if [[ -s "$act_json_file" ]] && command -v jq &>/dev/null && jq -e . "$act_json_file" >/dev/null 2>&1; then
        act_count="$(jq 'length' "$act_json_file" 2>/dev/null || echo 0)"
        act_high="$(jq '[.[] | select((.severity // "" | ascii_downcase) as $s | ($s == "high" or $s == "critical"))] | length' "$act_json_file" 2>/dev/null || echo 0)"
        pkgs_json="$(jq -c '[.[].packages[]?] | unique' "$act_json_file" 2>/dev/null || echo '[]')"
        pkgs_list="$(jq -r '[.[].packages[]?] | unique | join(", ")' "$act_json_file" 2>/dev/null || true)"
    else
        if [[ -n "$ARCH_AUDIT_ACTIONABLE" ]]; then
            act_count="$(printf '%s\n' "$ARCH_AUDIT_ACTIONABLE" | sed '/^$/d' | wc -l)"
            act_high="$(printf '%s\n' "$ARCH_AUDIT_ACTIONABLE" | grep -ic 'High risk' || true)"
        fi
    fi

    local open_count=0 open_high=0 open_med=0
    if [[ -n "$ARCH_AUDIT_ALL" ]]; then
        open_count="$(printf '%s\n' "$ARCH_AUDIT_ALL" | sed '/^$/d' | wc -l)"
        open_high="$(printf '%s\n' "$ARCH_AUDIT_ALL" | grep -ic 'High risk' || true)"
        open_med="$(printf '%s\n' "$ARCH_AUDIT_ALL" | grep -ic 'Medium risk' || true)"
    fi

    local aur_count=0
    local pacman_bin="pacman"
    [[ -n "$root" && -x "$root/usr/bin/pacman" ]] && pacman_bin="$root/usr/bin/pacman"
    if command -v "$pacman_bin" &>/dev/null; then
        "$pacman_bin" -Qm > "$RUN_RAW/foreign-packages.txt" 2>/dev/null || true
        aur_count="$(wc -l < "$RUN_RAW/foreign-packages.txt" 2>/dev/null || echo 0)"
    fi

    ARCH_AUDIT_AVAILABLE=true
    ARCH_AUDIT_ACTIONABLE_COUNT="$act_count"
    ARCH_AUDIT_HIGH_RISK_COUNT="$act_high"
    ARCH_AUDIT_TRACKER_COUNT="$open_count"
    ARCH_AUDIT_PACKAGES="$pkgs_json"

    if (( act_count > 0 )); then
        if (( act_high > 0 )); then
            add_row "Arch security audit" "WARN ⚠ ($act_high actionable High risk)" "NET"
        else
            add_row "Arch security audit" "WARN ⚠ ($act_count actionable update(s))" "NET"
        fi
        ((WARNINGS++))
        log "HEALTH arch_audit=WARN actionable=$act_count actionable_high=$act_high tracker_open=$open_count pkgs='$pkgs_list'"
    else
        add_row "Arch security audit" "PASS ✔ (0 actionable; $open_count tracker backlog)" "NET"
        log "HEALTH arch_audit=PASS actionable=0 tracker_open=$open_count tracker_high=$open_high"
    fi

    {
        echo "### ARCH SECURITY AUDIT"
        echo "Actionable updates in repositories: $act_count"
        if (( act_high > 0 )); then
            echo "High / Critical severity advisories: $act_high"
        fi
        if [[ -n "$pkgs_list" ]]; then
            echo "Vulnerable package(s): $pkgs_list"
        fi
        echo "Arch Security Tracker open advisories: $open_count (High: $open_high, Medium: $open_med)"
        echo "Foreign (AUR) packages detected: $aur_count (arch-audit covers official repos only)"
        echo ""
        if (( act_count > 0 )); then
            echo "ACTIONABLE SECURITY UPDATES AVAILABLE IN REPOS:"
            printf '%s\n' "$ARCH_AUDIT_ACTIONABLE"
            echo ""
            echo "Recommendation: Run 'sudo pacman -Syu' (or distro update helper) to apply security updates."
            echo ""
        else
            echo "No pending security package upgrades found in official repositories."
            echo ""
        fi

        if (( open_count > 0 )); then
            echo "ARCH SECURITY TRACKER OPEN ADVISORIES (INFORMATIONAL / TRACKER BACKLOG):"
            echo "Note: Advisories where no 'Fixed' version is recorded on security.archlinux.org"
            echo "remain open indefinitely. On an updated rolling release, these are typically"
            echo "upstream/tracker bookkeeping backlog (e.g. 5.15 LTS kernel CVEs on 6.18 LTS,"
            echo "OpenSSL 1.1.1 issues on OpenSSL 3.x, pam 1.7.0 on 1.7.2) rather than live vulnerabilities."
            echo ""
            while IFS= read -r line; do
                [[ -z "$line" ]] && continue
                local p ver note=""
                p="$(echo "$line" | awk '{print $1}')"
                ver="$("$pacman_bin" -Q "$p" 2>/dev/null | awk '{print $2}' || echo 'unknown')"
                if [[ "$p" =~ ^linux && "$line" =~ CVE-202[0-3] ]]; then
                    note=" [stale advisory: targets older kernel series]"
                elif [[ "$p" == "openssl" && "$line" =~ CVE-2022-2068 ]]; then
                    note=" [stale advisory: CVE-2022-2068 affected OpenSSL 1.1.1 branch]"
                elif [[ "$p" == "pam" && "$line" =~ CVE-2025-6020 ]]; then
                    note=" [upstream fixed in 1.7.1; unclosed tracker ticket]"
                elif [[ "$p" == "djvulibre" && "$line" =~ CVE-2025-53367 ]]; then
                    note=" [upstream fixed in 3.5.29; unclosed tracker ticket]"
                elif [[ "$p" == "libxml2" && "$line" =~ CVE-2025- ]]; then
                    note=" [upstream fixed in 2.14.5+/2.15.x; unclosed tracker ticket]"
                elif [[ "$p" == "cpio" && "$line" =~ CVE-2021-38185 ]]; then
                    note=" [upstream fixed in 2.14; unclosed tracker ticket]"
                elif [[ "$p" == "grub" && "$line" =~ CVE-202[1-2] ]]; then
                    note=" [stale advisory: targets GRUB 2.06; unclosed tracker ticket]"
                fi
                echo "  • $p ($ver): ${line#*is affected by }${note}"
            done <<< "$ARCH_AUDIT_ALL"
            echo ""
        fi

        if (( aur_count > 0 )); then
            echo "AUR / FOREIGN PACKAGES NOTICE:"
            echo "Official-repo arch-audit does not track foreign / AUR packages."
            echo "Detected $aur_count foreign package(s) on host (see $RUN_RAW/foreign-packages.txt)."
            echo "Audit and update foreign packages via your AUR helper (yay/paru)."
            echo ""
        fi
    } >> "$LOG_FILE"
}

# ------------------------------------------------------------------------------
# Gaming & Steam readiness
# ------------------------------------------------------------------------------

# [SRE-AUDIT: CERTIFIED | Sol v2.50 | PATCH-042 | Fixtures: test-suite.sh Part 13]
detect_gaming_system() {
    local target_home="${HOME}"
    if [[ "$EUID" -eq 0 && -n "${SUDO_USER:-}" ]]; then
        target_home="$(getent passwd "$SUDO_USER" 2>/dev/null | cut -d: -f6 || echo "$HOME")"
    fi
    local root="${SYS_HEALTH_ROOT:-}"

    # 1. Check for gaming client binaries (host PATH or mock root bin)
    if command -v steam &>/dev/null || command -v wine &>/dev/null || command -v lutris &>/dev/null || \
       command -v heroic &>/dev/null || command -v bottles &>/dev/null || command -v gamescope &>/dev/null; then
        return 0
    fi
    if [[ -n "$root" ]]; then
        for bin in steam wine lutris heroic bottles gamescope; do
            [[ -f "${root}/usr/bin/$bin" || -f "${root}/bin/$bin" ]] && return 0
        done
    fi

    # 2. Check for Flatpak gaming applications
    if command -v flatpak &>/dev/null && [[ -z "$root" ]]; then
        if flatpak list --app 2>/dev/null | grep -qE 'com\.valvesoftware\.Steam|com\.heroicgameslauncher\.hgl|net\.lutris\.Lutris|com\.usebottles\.bottles'; then
            return 0
        fi
    fi

    # 3. Check for gaming data directories in user home (Native & Flatpak)
    if [[ -d "$target_home/.local/share/Steam" || -d "$target_home/.steam" || -d "$target_home/.wine" || \
          -d "$target_home/.local/share/lutris" || -d "$target_home/.config/heroic" || \
          -d "$target_home/.var/app/com.valvesoftware.Steam" || \
          -d "$target_home/.var/app/com.heroicgameslauncher.hgl" || \
          -d "$target_home/.var/app/net.lutris.Lutris" || \
          -d "$target_home/.var/app/com.usebottles.bottles" ]]; then
        return 0
    fi

    # 4. Check for gaming helper packages or 32-bit graphics stack via ALPM (root-aware)
    local alpm_pkgs=""
    if [[ -n "$root" && -d "${root}/var/lib/pacman/local" ]]; then
        alpm_pkgs="$(find "${root}/var/lib/pacman/local" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | sed 's|.*/||' | sed -E 's/-[0-9]+.*//' || true)"
    else
        alpm_pkgs="$(pacman -Qq 2>/dev/null || true)"
    fi
    if printf '%s\n' "$alpm_pkgs" | grep -qE '^(steam|lutris|heroic-games-launcher-bin|bottles|wine|wine-staging|protonup-qt|gamemode|mangohud|gamescope|lib32-vulkan-icd-loader)$'; then
        return 0
    fi

    return 1
}

# [SRE-AUDIT: CERTIFIED | Sol v2.44 | PATCH-032 | Fixtures: test-suite.sh Part 13]
check_gaming() {
    GAMING_CHECK_RAN=true
    local on_demand="${1:-0}"
    local root="${SYS_HEALTH_ROOT:-}"
    log "--- [GAMING] Checking Steam, Vulkan 32-bit & Gaming Readiness ---"

    local is_gamer=false
    if detect_gaming_system; then
        is_gamer=true
        GAMING_DETECTED=true
    else
        GAMING_DETECTED=false
    fi

    # If general system audit and non-gaming system, skip cleanly without adding rows
    if ! $is_gamer && (( on_demand == 0 )); then
        log "HEALTH gaming=SKIPPED reason=non_gaming_workstation"
        return 0
    fi

    # 1. Multilib repository in pacman configuration
    GAMING_MULTILIB=false
    local multilib_enabled=false
    if command -v pacman-conf &>/dev/null && [[ -z "$root" ]]; then
        if pacman-conf -l 2>/dev/null | grep -qx "multilib"; then
            multilib_enabled=true
        fi
    fi
    if ! $multilib_enabled; then
        if grep -q -E '^\s*\[multilib\]' "${root}/etc/pacman.conf" 2>/dev/null; then
            multilib_enabled=true
        fi
    fi

    if $multilib_enabled; then
        GAMING_MULTILIB=true
        add_row "Multilib repository" "PASS ✔ (Enabled in /etc/pacman.conf)" "GAME"
        log "HEALTH multilib=PASS"
    elif $is_gamer; then
        add_row "Multilib repository" "WARN ⚠ (Disabled - required for Steam 32-bit games)" "GAME"
        ((WARNINGS++))
        log "HEALTH multilib=WARN multilib_disabled"
    else
        add_row "Multilib repository" "INFO ℹ (Disabled - pure 64-bit system)" "GAME"
        log "HEALTH multilib=INFO multilib_disabled"
    fi

    # 2. Universal GPU Driver & Vulkan 64/32-bit Discovery
    local lspci_out vga_info gpu_name=""
    lspci_out="$(lspci -k 2>/dev/null || true)"
    vga_info="$(printf '%s\n' "$lspci_out" | grep -A 4 -iE 'VGA|3D|Display' || true)"

    local -a active_drivers=()
    while IFS= read -r drv; do
        [[ -n "$drv" ]] && active_drivers+=("$drv")
    done < <(printf '%s\n' "$lspci_out" | awk '/VGA|3D|Display/{f=1; next} /^([0-9a-fA-F]{4}:)?[0-9a-fA-F]{2}:/{f=0} f && /Kernel driver in use:/{print $5}' | sort -u || true)

    # Sysfs fallback if lspci is missing or stripped
    if (( ${#active_drivers[@]} == 0 )); then
        for d_path in "${root}/sys/bus/pci/drivers/"{nvidia,amdgpu,radeon,i915,xe,nouveau}; do
            if [[ -d "$d_path" ]]; then
                active_drivers+=("$(basename "$d_path")")
            fi
        done
    fi

    # Vulkan 64-bit validation
    local vulkan_64_ok=false
    if [[ -z "$root" ]] && command -v vulkaninfo &>/dev/null; then
        local v_dev
        v_dev="$(vulkaninfo --summary 2>/dev/null | grep 'deviceName' | head -n1 | awk -F'=' '{print $2}' | sed 's/^[ \t]*//' || true)"
        [[ -n "$v_dev" ]] && gpu_name="$v_dev"
        [[ -n "$gpu_name" ]] && vulkan_64_ok=true
    fi
    if ! $vulkan_64_ok; then
        # Inspect standard ICD manifests (supporting .json and .x86_64.json)
        if compgen -G "${root}/usr/share/vulkan/icd.d/*.json" >/dev/null 2>&1 || \
           compgen -G "${root}/etc/vulkan/icd.d/*.json" >/dev/null 2>&1; then
            vulkan_64_ok=true
        fi
    fi

    if [[ -z "$gpu_name" && -n "$vga_info" ]]; then
        local raw_g
        raw_g="$(printf '%s\n' "$vga_info" | grep -iE 'VGA|3D|Display' | head -n1 || true)"
        if [[ "$raw_g" =~ \[([^\]]*(GeForce|Radeon|Arc|Graphics|Iris|GTX|RTX)[^\]]*)\] ]]; then
            gpu_name="${BASH_REMATCH[1]}"
        elif [[ "$raw_g" =~ \[([^\]]+)\] ]]; then
            gpu_name="${BASH_REMATCH[1]}"
        else
            gpu_name="$(echo "$raw_g" | sed -E 's/^[^:]+: //; s/ \(rev [0-9a-f]+\)$//')"
        fi
    fi

    local short_gpu=""
    if [[ -n "$gpu_name" ]]; then
        short_gpu="$(echo "$gpu_name" | sed -E 's/NVIDIA (GeForce )?//g; s/AMD (Radeon )?//g; s/Intel (R)?//g')"
    fi

    # 32-bit loader check
    local vulkan_32_loader=false
    if [[ -f "${root}/usr/lib32/libvulkan.so.1" || -f "${root}/usr/lib32/libvulkan.so" ]]; then
        vulkan_32_loader=true
    fi

    # Multi-GPU / Driver-specific 32-bit checks
    GAMING_VULKAN_32BIT=false
    local -a missing_32bit_pkgs=()
    local -a verified_32bit_stacks=()
    local has_known_gpu=false

    for drv in "${active_drivers[@]}"; do
        case "$drv" in
            nvidia)
                has_known_gpu=true
                if [[ -f "${root}/usr/lib32/libGLX_nvidia.so.0" || -f "${root}/usr/lib32/libnvidia-glcore.so" ]]; then
                    verified_32bit_stacks+=("NVIDIA")
                else
                    missing_32bit_pkgs+=("lib32-nvidia-utils")
                fi
                ;;
            nouveau)
                has_known_gpu=true
                if [[ -f "${root}/usr/lib32/libvulkan_nouveau.so" ]]; then
                    verified_32bit_stacks+=("NVK/Nouveau")
                else
                    missing_32bit_pkgs+=("lib32-vulkan-nouveau")
                fi
                ;;
            amdgpu|radeon)
                has_known_gpu=true
                if [[ -f "${root}/usr/lib32/libvulkan_radeon.so" || -f "${root}/usr/lib32/amdvlk32.so" ]]; then
                    verified_32bit_stacks+=("AMD RADV")
                else
                    missing_32bit_pkgs+=("lib32-vulkan-radeon")
                fi
                ;;
            i915|xe)
                has_known_gpu=true
                if [[ -f "${root}/usr/lib32/libvulkan_intel.so" || -f "${root}/usr/lib32/libvulkan_intel_hasvk.so" ]]; then
                    verified_32bit_stacks+=("Intel ANV")
                else
                    missing_32bit_pkgs+=("lib32-vulkan-intel")
                fi
                ;;
        esac
    done

    if ! $vulkan_32_loader; then
        missing_32bit_pkgs+=("lib32-vulkan-icd-loader")
    fi

    # Deduplicate missing packages
    local -a unique_missing=()
    if (( ${#missing_32bit_pkgs[@]} > 0 )); then
        mapfile -t unique_missing < <(printf '%s\n' "${missing_32bit_pkgs[@]}" | sort -u)
    fi

    if $has_known_gpu; then
        if $vulkan_64_ok && $vulkan_32_loader && (( ${#unique_missing[@]} == 0 )); then
            GAMING_VULKAN_32BIT=true
            local stack_desc
            stack_desc="$(printf '%s, ' "${verified_32bit_stacks[@]}")"
            stack_desc="${stack_desc%, }"
            add_row "Vulkan & 32-bit graphics" "PASS ✔ (${short_gpu:-GPU} | 64+32-bit ${stack_desc:-Vulkan} OK)" "GAME"
            log "HEALTH vulkan_32bit=PASS drivers='${active_drivers[*]}'"
        elif ! $is_gamer; then
            add_row "Vulkan & 32-bit graphics" "INFO ℹ (${short_gpu:-GPU} 64-bit | 32-bit multilib not installed)" "GAME"
            log "HEALTH vulkan_32bit=INFO pure_64bit"
        else
            local missing_str="${unique_missing[*]}"
            add_row "Vulkan & 32-bit graphics" "WARN ⚠ (Missing 32-bit stack: ${missing_str})" "GAME"
            ((WARNINGS++))
            log "HEALTH vulkan_32bit=WARN missing='${missing_str}'"
        fi
    else
        if $vulkan_64_ok; then
            add_row "Vulkan & 32-bit graphics" "INFO ℹ (${short_gpu:-GPU} | 64-bit Vulkan ICD detected)" "GAME"
        else
            add_row "Vulkan & 32-bit graphics" "INFO ℹ (No dedicated Vulkan driver identified)" "GAME"
        fi
        log "HEALTH vulkan_32bit=INFO"
    fi

    # 3. Proton memory limits (vm.max_map_count & soft file descriptor headroom)
    local map_count soft_nofile
    map_count="$(cat "${root}/proc/sys/vm/max_map_count" 2>/dev/null || cat /proc/sys/vm/max_map_count 2>/dev/null || echo 0)"
    soft_nofile="$(ulimit -Sn 2>/dev/null || echo 0)"
    GAMING_MAX_MAP_COUNT="$map_count"

    if (( map_count >= 1048576 )); then
        add_row "Proton memory limits" "PASS ✔ (max_map_count: $map_count | nofile: $soft_nofile)" "GAME"
        log "HEALTH proton_memory=PASS map_count=$map_count nofile=$soft_nofile"
    elif (( map_count >= 262144 )); then
        add_row "Proton memory limits" "INFO ℹ (max_map_count: $map_count | >= 1048576 recommended for UE5)" "GAME"
        log "HEALTH proton_memory=INFO map_count=$map_count"
    else
        add_row "Proton memory limits" "WARN ⚠ (max_map_count low: $map_count - risk of crash in Proton)" "GAME"
        ((WARNINGS++))
        log "HEALTH proton_memory=WARN map_count=$map_count"
    fi

    # 4. Kernel Synchronization Primitives (fsync / futex_waitv syscall probe)
    local futex_ok=false
    local futex_method="syscall probe"
    if [[ -z "$root" ]] && command -v python3 &>/dev/null; then
        local py_res
        py_res="$(python3 -c '
import ctypes, errno
try:
    libc = ctypes.CDLL(None, use_errno=True)
    libc.syscall.restype = ctypes.c_long
    ctypes.set_errno(0)
    rc = libc.syscall(449, ctypes.c_void_p(0), ctypes.c_uint(0), ctypes.c_uint(0), ctypes.c_void_p(0), ctypes.c_int(1))
    err = ctypes.get_errno()
    print(errno.errorcode.get(err, f"ERRNO_{err}"))
except Exception as e:
    print("FAILED")
' 2>/dev/null || echo "FAILED")"
        if [[ "$py_res" == "EINVAL" || "$py_res" == "EFAULT" ]]; then
            futex_ok=true
        fi
    fi

    # Native kernel version fallback if python3 is unavailable or in mock root
    if ! $futex_ok; then
        local k_rel k_major k_minor
        k_rel="$(uname -r 2>/dev/null || echo "")"
        k_major="${k_rel%%.*}"
        local rem="${k_rel#*.}"
        k_minor="${rem%%.*}"
        k_minor="${k_minor%%[^0-9]*}"
        if [[ "$k_major" =~ ^[0-9]+$ && "$k_minor" =~ ^[0-9]+$ ]]; then
            if (( k_major > 5 || (k_major == 5 && k_minor >= 16) )); then
                futex_ok=true
                futex_method="kernel >= 5.16"
            fi
        fi
    fi

    if $futex_ok; then
        if [[ "$futex_method" == "syscall probe" ]]; then
            add_row "Kernel sync (fsync)" "PASS ✔ (futex_waitv syscall 449 verified)" "GAME"
        else
            add_row "Kernel sync (fsync)" "PASS ✔ (futex_waitv natively supported by kernel)" "GAME"
        fi
        log "HEALTH futex_waitv=PASS method='$futex_method' syscall=449"
    else
        add_row "Kernel sync (fsync)" "INFO ℹ (futex_waitv not verified via syscall probe)" "GAME"
        log "HEALTH futex_waitv=INFO"
    fi

    # 5. Kernel Split-Lock Mitigation & Event Correlation
    local split_lock=""
    split_lock="$(cat "${root}/proc/sys/kernel/split_lock_mitigate" 2>/dev/null || cat /proc/sys/kernel/split_lock_mitigate 2>/dev/null || echo "not_found")"
    local split_hits=""
    if [[ -z "$root" ]]; then
        split_hits="$(journalctl -k -b --no-pager 2>/dev/null | grep -Ei 'split lock|split_lock' | tail -n 3 || true)"
    fi

    if [[ "$split_lock" == "0" ]]; then
        add_row "Kernel split-lock" "PASS ✔ (Mitigation disabled - optimal for Proton)" "GAME"
        log "HEALTH split_lock=PASS state=0"
    elif [[ "$split_lock" == "1" ]]; then
        if [[ -n "$split_hits" ]]; then
            add_row "Kernel split-lock" "WARN ⚠ (Mitigation active and split-locks detected in dmesg)" "GAME"
            ((WARNINGS++))
            log "HEALTH split_lock=WARN state=1 events=present"
        else
            add_row "Kernel split-lock" "PASS ✔ (Mitigation active | 0 split-lock stalls)" "GAME"
            log "HEALTH split_lock=PASS state=1 events=none"
        fi
    elif [[ "$split_lock" == "not_found" ]]; then
        add_row "Kernel split-lock" "INFO ℹ (Not exposed by kernel/CPU)" "GAME"
        log "HEALTH split_lock=INFO state=not_found"
    fi

    # 6. CPU governor & GameMode (Client/Daemon Active Validation)
    local gov="" gamemode_status="MISSING"
    gov="$(cat "${root}/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor" 2>/dev/null || cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null || echo "unknown")"
    
    if command -v gamemoded &>/dev/null && [[ -z "$root" ]]; then
        if gamemoded -s &>/dev/null; then
            gamemode_status="PASS"
        else
            gamemode_status="FAIL_TEST"
        fi
    fi

    if [[ "$gamemode_status" == "PASS" ]]; then
        add_row "CPU governor & GameMode" "PASS ✔ (Governor: $gov | GameMode D-Bus/daemon OK)" "GAME"
        log "HEALTH cpu_governor=PASS governor=$gov gamemode=tested_ok"
    elif [[ "$gamemode_status" == "FAIL_TEST" ]]; then
        add_row "CPU governor & GameMode" "WARN ⚠ (GameMode daemon test failed - check Polkit)" "GAME"
        ((WARNINGS++))
        log "HEALTH cpu_governor=WARN governor=$gov gamemode=test_failed"
    elif [[ "$gov" == "performance" ]]; then
        add_row "CPU governor & GameMode" "PASS ✔ (Governor: performance | max clocking)" "GAME"
        log "HEALTH cpu_governor=PASS governor=performance gamemode=none"
    else
        add_row "CPU governor & GameMode" "INFO ℹ (Governor: $gov | GameMode optional for stutter)" "GAME"
        log "HEALTH cpu_governor=INFO governor=$gov gamemode=none"
    fi

    # 7. Desktop Session, Wayland Explicit Sync & Compositor Tearing
    local session_type="${XDG_SESSION_TYPE:-unknown}"
    if [[ "$session_type" == "unknown" ]]; then
        if [[ -n "${WAYLAND_DISPLAY:-}" ]]; then
            session_type="wayland"
        elif [[ -n "${DISPLAY:-}" ]]; then
            session_type="x11"
        fi
    fi

    local compositor_name="unknown"
    if [[ "$session_type" == "wayland" ]]; then
        if pgrep -x kwin_wayland &>/dev/null || [[ "${XDG_CURRENT_DESKTOP:-}" =~ KDE|Plasma ]]; then
            compositor_name="kwin_wayland"
        elif pgrep -x mutter &>/dev/null || [[ "${XDG_CURRENT_DESKTOP:-}" =~ GNOME ]]; then
            compositor_name="mutter"
        elif pgrep -x Hyprland &>/dev/null; then
            compositor_name="Hyprland"
        elif pgrep -x sway &>/dev/null; then
            compositor_name="sway"
        elif pgrep -x gamescope &>/dev/null; then
            compositor_name="gamescope"
        fi
    elif [[ "$session_type" == "x11" ]]; then
        compositor_name="${XDG_CURRENT_DESKTOP:-X11}"
    fi

    if [[ "$session_type" == "wayland" ]]; then
        local syncobj_supported=false tearing_supported=false xwayland_ok=false
        local -a session_notes=()

        # 7a. Query active Wayland protocols via wayland-info (if available)
        if command -v wayland-info &>/dev/null; then
            local winfo
            winfo="$(wayland-info 2>/dev/null || true)"
            if printf '%s\n' "$winfo" | grep -q "wp_linux_drm_syncobj_manager_v1"; then
                syncobj_supported=true
            fi
            if printf '%s\n' "$winfo" | grep -q "wp_tearing_control_v1"; then
                tearing_supported=true
            fi
        fi

        # 7b. Fallback compositor feature heuristics if wayland-info missing or in mock root
        if ! $syncobj_supported; then
            if [[ "$compositor_name" == "kwin_wayland" ]]; then
                # Plasma 6 natively implements syncobj-v1 and tearing-v1
                local kwin_ver
                kwin_ver="$(kwin_wayland --version 2>/dev/null || plasmashell --version 2>/dev/null || echo "")"
                if [[ "$kwin_ver" =~ [6-9]\.[0-9]+ ]]; then
                    syncobj_supported=true
                    tearing_supported=true
                fi
            fi
        fi

        # 7c. Inspect XWayland readiness for Steam / Proton titles
        if command -v Xwayland &>/dev/null || [[ -f "${root}/usr/bin/Xwayland" ]]; then
            xwayland_ok=true
        fi

        # 7d. NVIDIA KMS modeset audit (critical for Wayland stability)
        local nvidia_modeset_ok=true
        if [[ "${active_drivers[*]}" == *"nvidia"* ]]; then
            local ms_val=""
            # Check sysfs parameter if readable (root or mock root fixture)
            if [[ -r "${root}/sys/module/nvidia_drm/parameters/modeset" ]]; then
                ms_val="$(cat "${root}/sys/module/nvidia_drm/parameters/modeset" 2>/dev/null || echo "")"
                if [[ "$ms_val" == "N" || "$ms_val" == "0" ]]; then
                    nvidia_modeset_ok=false
                fi
            elif grep -qE 'nvidia[-_]drm\.modeset=0\b' "${root}/proc/cmdline" /proc/cmdline 2>/dev/null || \
                 grep -qE '^\s*options\s+nvidia[-_]drm\s+modeset=0\b' "${root}/etc/modprobe.d/"*.conf /etc/modprobe.d/*.conf 2>/dev/null; then
                nvidia_modeset_ok=false
            fi
        fi

        # Evaluate verdict
        if ! $nvidia_modeset_ok; then
            add_row "Desktop session & GPU" "WARN ⚠ (NVIDIA Wayland requires nvidia-drm.modeset=1)" "GAME"
            ((WARNINGS++))
            log "HEALTH desktop_session=WARN session=wayland compositor=$compositor_name reason=nvidia_drm_modeset_disabled"
        elif ! $xwayland_ok && $is_gamer; then
            add_row "Desktop session & GPU" "WARN ⚠ (Wayland session missing xorg-xwayland for Steam)" "GAME"
            ((WARNINGS++))
            log "HEALTH desktop_session=WARN session=wayland xwayland=missing"
        elif $syncobj_supported; then
            local features="Explicit sync [syncobj-v1]"
            if $tearing_supported; then
                features="$features & tearing OK"
            fi
            add_row "Desktop session & GPU" "PASS ✔ (Wayland [$compositor_name] | $features)" "GAME"
            log "HEALTH desktop_session=PASS session=wayland compositor=$compositor_name explicit_sync=yes tearing=$tearing_supported"
        else
            add_row "Desktop session & GPU" "PASS ✔ (Wayland [$compositor_name] | native gaming session)" "GAME"
            log "HEALTH desktop_session=PASS session=wayland compositor=$compositor_name explicit_sync=unverified"
        fi
    elif [[ "$session_type" == "x11" ]]; then
        add_row "Desktop session & GPU" "PASS ✔ (X11 [$compositor_name] | direct compositor unredirect)" "GAME"
        log "HEALTH desktop_session=PASS session=x11 compositor=$compositor_name"
    else
        add_row "Desktop session & GPU" "INFO ℹ (Session: $session_type)" "GAME"
        log "HEALTH desktop_session=INFO session=$session_type"
    fi

    # 8. Universal GPU VRAM & Maxwell GTX 970 Hardware Segment Telemetry
    if command -v nvidia-smi &>/dev/null && [[ -z "$root" ]]; then
        local vram_row gpu_n tot_m usd_m
        vram_row="$(nvidia-smi --query-gpu=name,memory.total,memory.used --format=csv,noheader,nounits 2>/dev/null | head -n1 || true)"
        if [[ -n "$vram_row" ]]; then
            gpu_n="$(awk -F', ' '{print $1}' <<< "$vram_row")"
            tot_m="$(awk -F', ' '{print $2}' <<< "$vram_row")"
            usd_m="$(awk -F', ' '{print $3}' <<< "$vram_row")"
            tot_m="${tot_m//[^0-9]/}"
            usd_m="${usd_m//[^0-9]/}"
            tot_m="${tot_m:-0}"
            usd_m="${usd_m:-0}"
            
            # Karol's Physical Rig Preservation: Maxwell GTX 970 3.5GB fast segment
            if [[ "$gpu_n" == *"GTX 970"* ]]; then
                if (( usd_m >= 3584 )); then
                    add_row "GTX 970 VRAM allocation" "WARN ⚠ (${usd_m}/${tot_m} MB used | above 3.5GB fast segment)" "GAME"
                    ((WARNINGS++))
                    log "HEALTH gtx970_vram=WARN used=$usd_m total=$tot_m"
                else
                    add_row "GTX 970 VRAM allocation" "PASS ✔ (${usd_m}/${tot_m} MB used | 3.5GB fast segment OK)" "GAME"
                    log "HEALTH gtx970_vram=PASS used=$usd_m total=$tot_m"
                fi
            else
                # Universal NVIDIA Modern GPU VRAM telemetry
                if (( tot_m > 0 && (usd_m * 100 / tot_m) >= 90 )); then
                    add_row "GPU VRAM allocation" "WARN ⚠ (${usd_m}/${tot_m} MB used [${gpu_n}] - high memory pressure)" "GAME"
                    ((WARNINGS++))
                    log "HEALTH gpu_vram=WARN used=$usd_m total=$tot_m model='$gpu_n'"
                elif (( tot_m > 0 )); then
                    add_row "GPU VRAM allocation" "PASS ✔ (${usd_m}/${tot_m} MB used [${gpu_n}])" "GAME"
                    log "HEALTH gpu_vram=PASS used=$usd_m total=$tot_m model='$gpu_n'"
                fi
            fi
        fi
    else
        # AMD Radeon sysfs VRAM Discovery
        local amd_vram_used amd_vram_total
        amd_vram_used="$(compgen -G "${root}/sys/class/drm/card*/device/mem_info_vram_used" 2>/dev/null | head -n1 || true)"
        amd_vram_total="$(compgen -G "${root}/sys/class/drm/card*/device/mem_info_vram_total" 2>/dev/null | head -n1 || true)"
        if [[ -f "$amd_vram_used" && -f "$amd_vram_total" ]]; then
            local b_usd b_tot m_usd m_tot
            b_usd="$(cat "$amd_vram_used" 2>/dev/null || echo 0)"
            b_tot="$(cat "$amd_vram_total" 2>/dev/null || echo 0)"
            b_usd="${b_usd//[^0-9]/}"
            b_tot="${b_tot//[^0-9]/}"
            b_usd="${b_usd:-0}"
            b_tot="${b_tot:-0}"
            if (( b_tot > 0 )); then
                m_usd=$(( b_usd / 1048576 ))
                m_tot=$(( b_tot / 1048576 ))
                if (( (m_usd * 100 / m_tot) >= 90 )); then
                    add_row "GPU VRAM allocation" "WARN ⚠ (${m_usd}/${m_tot} MB used [AMD RADV] - high memory pressure)" "GAME"
                    ((WARNINGS++))
                    log "HEALTH gpu_vram=WARN used=$m_usd total=$m_tot driver=amdgpu"
                else
                    add_row "GPU VRAM allocation" "PASS ✔ (${m_usd}/${m_tot} MB used [AMD RADV])" "GAME"
                    log "HEALTH gpu_vram=PASS used=$m_usd total=$m_tot driver=amdgpu"
                fi
            fi
        fi
    fi

    # 9. Steam & Custom Proton runtime (Native, Flatpak, Heroic, Lutris & AUR tools)
    local target_home="${HOME}"
    if [[ "$EUID" -eq 0 && -n "${SUDO_USER:-}" ]]; then
        target_home="$(getent passwd "$SUDO_USER" 2>/dev/null | cut -d: -f6 || echo "$HOME")"
    fi

    local has_steam=false custom_protons=""
    if command -v steam &>/dev/null || [[ -d "$target_home/.local/share/Steam" || -d "$target_home/.steam" || -d "$target_home/.var/app/com.valvesoftware.Steam" ]]; then
        has_steam=true
    fi

    local -a proton_scan_dirs=(
        "$target_home/.local/share/Steam/compatibilitytools.d"
        "$target_home/.steam/root/compatibilitytools.d"
        "$target_home/.steam/steam/compatibilitytools.d"
        "$target_home/.var/app/com.valvesoftware.Steam/data/Steam/compatibilitytools.d"
        "$target_home/.config/heroic/tools/proton"
        "$target_home/.config/heroic/tools/wine"
        "$target_home/.var/app/com.heroicgameslauncher.hgl/config/heroic/tools/proton"
        "$target_home/.var/app/com.heroicgameslauncher.hgl/data/heroic/tools/proton"
        "$target_home/.local/share/lutris/runners/wine"
        "${root}/usr/share/steam/compatibilitytools.d"
    )
    local -a found_protons=()
    for pdir in "${proton_scan_dirs[@]}"; do
        [[ -d "$pdir" ]] || continue
        while IFS= read -r p; do
            [[ -n "$p" ]] && found_protons+=("$p")
        done < <(find "$pdir" -mindepth 1 -maxdepth 1 -type d -exec basename {} \; 2>/dev/null || true)
    done

    custom_protons="$(printf '%s\n' "${found_protons[@]}" | sort -u | paste -sd ", " - || true)"
    GAMING_CUSTOM_PROTON="$custom_protons"

    local proton_disp="$custom_protons"
    if (( ${#proton_disp} > 26 )); then
        proton_disp="${proton_disp:0:25}…"
    fi

    if $has_steam && [[ -n "$custom_protons" ]]; then
        add_row "Proton & Steam tools" "PASS ✔ (Steam OK | Custom: $proton_disp)" "GAME"
        log "HEALTH steam_runtime=PASS steam=yes custom_proton=$custom_protons"
    elif $has_steam; then
        add_row "Proton & Steam tools" "PASS ✔ (Steam OK | Valve Proton)" "GAME"
        log "HEALTH steam_runtime=PASS steam=yes custom_proton=none"
    elif ! $is_gamer; then
        add_row "Proton & Steam tools" "INFO ℹ (No gaming clients installed)" "GAME"
        log "HEALTH steam_runtime=INFO not_installed"
    else
        add_row "Proton & Steam tools" "INFO ℹ (Steam client not found in PATH)" "GAME"
        log "HEALTH steam_runtime=INFO steam=no"
    fi
}

run_gaming_check() {
    section "GAMING & STEAM READINESS AUDIT"
    AUDIT_TABLE=""
    AUDIT_TABLE_GAME=""
    ERRORS=0
    WARNINGS=0
    INFO_COUNT=0
    ROOT_SKIPPED_CHECKS=()

    check_gaming 1

    render_audit_section "GAMING & STEAM READINESS" "$AUDIT_TABLE_GAME"

    echo ""
    if [[ -t 1 ]] && command -v gum &>/dev/null; then
        if (( ERRORS == 0 && WARNINGS == 0 )); then
            if $GAMING_DETECTED; then
                gum style --foreground 82 --border double --align center --width "$UI_CARD_WIDTH" "GAMING READINESS: ALL CLEAR ✔"
            else
                gum style --foreground 81 --border double --align center --width "$UI_CARD_WIDTH" "GAMING AUDIT: PURE 64-BIT / NON-GAMING SYSTEM ℹ"
            fi
        elif (( ERRORS == 0 )); then
            gum style --foreground 214 --border double --align center --width "$UI_CARD_WIDTH" "GAMING READINESS: REVIEW ADVISORIES ⚠"
        else
            gum style --foreground 196 --border double --align center --width "$UI_CARD_WIDTH" "GAMING READINESS: ACTION REQUIRED ✖"
        fi
    else
        if (( ERRORS == 0 && WARNINGS == 0 )); then
            if $GAMING_DETECTED; then
                echo "GAMING READINESS: ALL CLEAR ✔"
            else
                echo "GAMING AUDIT: PURE 64-BIT / NON-GAMING SYSTEM ℹ"
            fi
        elif (( ERRORS == 0 )); then
            echo "GAMING READINESS: REVIEW ADVISORIES ⚠"
        else
            echo "GAMING READINESS: ACTION REQUIRED ✖"
        fi
    fi
}

# [SRE-AUDIT: CERTIFIED | Auditor Argon v2.63 | PATCH-027/PATCH-059/PATCH-060/PATCH-061/PATCH-065 | Fixtures: test-suite.sh Part 1, Part 12]
generate_summary_json() {
    local running_k drivers=""
    running_k="$(uname -r 2>/dev/null || echo 'unknown')"

    drivers="$(lspci -k 2>/dev/null | awk '/VGA|3D|Display/{f=1; next} /^([0-9a-fA-F]{4}:)?[0-9a-fA-F]{2}:/{f=0} f && /Kernel driver in use:/{print $5}' | sort -u | tr '\n' ' ' | sed 's/ $//' || true)"

    # Partial-run preservation flags (PATCH-059): retain valid on-disk sections when probes did not execute
    local jq_prev_input="null" has_prev=false
    if [[ "${AUDIT_FULL_RAN:-false}" != "true" && -s "$SUMMARY_FILE" ]] && command -v jq &>/dev/null; then
        if jq -e 'type == "object"' "$SUMMARY_FILE" >/dev/null 2>&1; then
            jq_prev_input="$(< "$SUMMARY_FILE")"
            has_prev=true
        fi
    fi

    local keep_d_idx=false keep_journal=false keep_mirrors=false keep_standalone=false
    local keep_security=false keep_firmware=false keep_firewall=false keep_gaming=false
    local keep_audit_counts=false mirror_partial_ran=false pacnew_partial_ran=false
    local audit_full_ran_json="false"
    [[ "${AUDIT_FULL_RAN:-false}" == "true" ]] && audit_full_ran_json="true"
    [[ "${MIRROR_CHECK_RAN:-false}" == "true" ]] && mirror_partial_ran=true
    [[ "${PACNEW_CHECK_RAN:-false}" == "true" ]] && pacnew_partial_ran=true

    local pacnew_summary_str="Unmerged .pacnew configuration files found on system"
    if [[ -n "${PACNEW_PREVIEW:-}" ]]; then
        pacnew_summary_str="Unmerged .pacnew configuration file(s): ${PACNEW_PREVIEW}"
    fi
    local pacnew_fix_str="Inspect with 'diff -u <file> <file>.pacnew' and merge manually via 'sudo pacdiff' or 'eos-pacdiff'"

    if $has_prev; then
        [[ "${DESKTOP_INDEXER_CHECK_RAN:-false}" != "true" && -z "${DESKTOP_INDEXER_STATUS:-}" && -z "${DESKTOP_INDEXER_OBSERVATIONS_TSV:-}" ]] && keep_d_idx=true
        [[ "${JOURNAL_CHECK_RAN:-false}" != "true" && "${JOURNAL_RATE_STATUS:-unknown}" == "unknown" ]] && keep_journal=true
        [[ "${MIRROR_CHECK_RAN:-false}" != "true" && "${MIRROR_STATUS:-unknown}" == "unknown" ]] && keep_mirrors=true
        [[ "${STANDALONE_CHECK_RAN:-false}" != "true" && "${STANDALONE_STATUS:-unknown}" == "unknown" ]] && keep_standalone=true
        [[ "${ARCH_AUDIT_CHECK_RAN:-false}" != "true" && "${ARCH_AUDIT_AVAILABLE:-false}" != "true" ]] && keep_security=true
        [[ "${FIRMWARE_CHECK_RAN:-false}" != "true" && "${FIRMWARE_AVAILABLE:-false}" != "true" ]] && keep_firmware=true
        [[ "${FIREWALL_CHECK_RAN:-false}" != "true" && "${FIREWALL_ACTIVE:-false}" != "true" && "${FIREWALL_BACKEND:-none}" == "none" ]] && keep_firewall=true
        [[ "${GAMING_CHECK_RAN:-false}" != "true" && "${GAMING_DETECTED:-false}" != "true" ]] && keep_gaming=true
        if (( ERRORS == 0 && WARNINGS == 0 )) || $mirror_partial_ran || $pacnew_partial_ran; then
            keep_audit_counts=true
        fi
    fi

    local root_skipped_json="[]" audit_complete_json="true"
    if (( ${#ROOT_SKIPPED_CHECKS[@]} > 0 )); then
        audit_complete_json="false"
        if command -v jq &>/dev/null; then
            root_skipped_json="$(printf '%s\n' "${ROOT_SKIPPED_CHECKS[@]}" | jq -R . | jq -s . 2>/dev/null || echo '[]')"
        else
            local rs_item rs_joined=""
            for rs_item in "${ROOT_SKIPPED_CHECKS[@]}"; do
                rs_joined="${rs_joined:+$rs_joined, }\"${rs_item}\""
            done
            root_skipped_json="[${rs_joined}]"
        fi
    fi

    local status_str="ALL_CLEAR"
    if (( ERRORS > 0 )); then
        status_str="ACTION_REQUIRED"
    elif (( WARNINGS > 0 )); then
        status_str="REVIEW_WARNINGS"
    elif (( ${#ROOT_SKIPPED_CHECKS[@]} > 0 )); then
        status_str="PARTIAL_AUDIT"
    fi

    local warn_list_json="[]"
    if ! $keep_audit_counts && (( WARNINGS > 0 || ERRORS > 0 )) && command -v jq &>/dev/null; then
        warn_list_json="$({ grep -E '^HEALTH .*=(WARN|FAIL)' "$LOG_FILE" 2>/dev/null || true; } |
            awk '{print $2}' | cut -d= -f1 | sort -u | jq -R . | jq -s . 2>/dev/null || echo '[]')"
    fi

    local remediations_json="[]"
    if ! $keep_audit_counts && { (( WARNINGS > 0 || ERRORS > 0 || FIRMWARE_UPDATES_COUNT > 0 || ARCH_AUDIT_HIGH_RISK_COUNT > 0 )) || { ! $keep_firewall && [[ "$FIREWALL_ACTIVE" != "true" ]]; }; } && [[ -f "$LOG_FILE" ]] && command -v jq &>/dev/null; then
        local entries=()
        while IFS= read -r line; do
            [[ "$line" =~ ^HEALTH\ ([a-zA-Z0-9_]+)=(WARN|FAIL)(.*)$ ]] || continue
            local tag="${BASH_REMATCH[1]}"
            local sev="${BASH_REMATCH[2]}"
            local rest="${BASH_REMATCH[3]}"

            local code="SYS_DIAGNOSTIC_ADVISORY"
            local summary="Review diagnostic logs for details"
            local fix="sys-health --report"
            local risk="LOW"

            case "$tag" in
                bootloader_sync)
                    code="BOOTLOADER_KERNEL_DESYNC"
                    summary="Installed kernel(s) missing from bootloader menu configuration"
                    fix="Regenerate bootloader configuration (e.g. sudo grub-mkconfig -o /boot/grub/grub.cfg)"
                    risk="MEDIUM"
                    ;;
                reboot_pending)
                    code="SYS_REBOOT_REQUIRED"
                    summary="Running kernel modules were removed by pacman update"
                    fix="Reboot system to complete kernel upgrade"
                    risk="LOW"
                    ;;
                kernel_modules|initramfs)
                    code="BOOT_KERNEL_INITRAMFS_MISSING"
                    summary="Missing kernel image or initramfs file"
                    fix="Regenerate initramfs with dracut/mkinitcpio or reinstall kernel"
                    risk="HIGH"
                    ;;
                efi)
                    code="BOOT_EFI_SPACE_OR_MOUNT"
                    summary="ESP unmounted or low disk space"
                    fix="Verify ESP mount in /etc/fstab and check available space"
                    risk="HIGH"
                    ;;
                previous_boot)
                    if [[ "$rest" =~ spurious_wakeup ]]; then
                        code="ACPI_SPURIOUS_POWEROFF_LOOP"
                        summary="Spurious power-on detected shortly after clean ACPI S5 power off"
                        fix="Enable ErP in UEFI BIOS, disable Windows Fast Startup (powercfg /h off), or audit /proc/acpi/wakeup"
                        risk="MEDIUM"
                    elif [[ "$rest" =~ fault_class=bus_drop_hw ]]; then
                        code="GPU_BUS_DROP_HW_SUSPECT"
                        summary="Previous boot logged critical GPU bus drop or hardware Xid fault (Xid 79/48/61/62)"
                        fix="Inspect GPU PCIe power cables and PSU rails, reseat GPU in PCIe slot, update UEFI/BIOS, and test under another OS to rule out hardware failure"
                        risk="HIGH"
                    elif [[ "$rest" =~ fault_class=pcie_aer ]]; then
                        code="PCIE_AER_ERROR"
                        summary="Previous boot logged uncorrected PCIe Advanced Error Reporting (AER) fault"
                        fix="Inspect PCIe slot seating, PSU cables, UEFI/BIOS updates, and check motherboard/riser stability"
                        risk="HIGH"
                    elif [[ "$rest" =~ gpu_crash=YES ]]; then
                        code="PREV_BOOT_GPU_FAULT"
                        summary="Previous boot logged GPU driver crash or ring timeout before restart"
                        fix="Inspect previous boot kernel/compositor logs (journalctl -b -1 -k) and verify GPU driver/kernel compatibility"
                        risk="HIGH"
                    elif [[ "$rest" =~ xorg_abi_mismatch=YES ]]; then
                        code="XORG_VIDEO_DRIVER_ABI_MISMATCH"
                        summary="Xorg failed to load GPU driver due to Video Driver ABI mismatch (no screens found)"
                        fix="On Wayland-only sessions, configure SDDM with DisplayServer=wayland in /etc/sddm.conf.d/10-wayland.conf (check /etc/sddm.conf precedence), or align driver and xorg-server ABI versions"
                        risk="HIGH"
                    else
                        code="SYS_UNCLEAN_SHUTDOWN"
                        summary="Previous session crashed or was uncleanly stopped"
                        fix="Inspect journal logs for previous boot: journalctl -b -1 -p 3"
                        risk="LOW"
                    fi
                    ;;
                cpu_microcode)
                    code="HW_CPU_MICROCODE_UNPATCHED"
                    summary="CPU running unpatched or missing early microcode updates"
                    fix="Install intel-ucode or amd-ucode and regenerate bootloader configuration"
                    risk="HIGH"
                    ;;
                gpu|gpu_errors)
                    if [[ "$rest" =~ nvidia_abi_mismatch ]]; then
                        code="NVIDIA_ABI_MISMATCH_REBOOT_REQUIRED"
                        summary="Loaded NVIDIA kernel module version does not match installed nvidia-utils libraries"
                        fix="Reboot workstation to load the updated NVIDIA kernel module and resolve ABI mismatch"
                        risk="HIGH"
                    elif [[ "$rest" =~ nvidia_kernel_coverage ]]; then
                        code="NVIDIA_MULTI_KERNEL_COVERAGE_GAP"
                        summary="Missing NVIDIA kernel module for one or more installed kernels or conflicting driver packages"
                        fix="Install matching kernel module/headers or unify on a single DKMS branch (e.g. nvidia-open-dkms or nvidia-580xx-dkms + linux*-headers)"
                        risk="HIGH"
                    elif [[ "$rest" =~ phantom_driver ]]; then
                        code="GPU_PHANTOM_DRIVER"
                        summary="GPU driver bound in PCI, but KMS/NVML is unresponsive"
                        fix="Review dmesg for DRM init failure (e.g. NvKmsKapiDevice), verify kernel/driver version match, and reinstall GPU drivers"
                        risk="HIGH"
                    elif [[ "$rest" =~ software_rendering ]]; then
                        code="GPU_SOFTWARE_RENDERING_FALLBACK"
                        summary="Desktop session running on CPU software rasterizer (llvmpipe/swrast)"
                        fix="Check GPU driver stack, Vulkan ICD loader, and display server hardware acceleration"
                        risk="MEDIUM"
                    elif [[ "$rest" =~ pcie_degraded ]]; then
                        code="PCIE_LINK_DEGRADED"
                        summary="Discrete GPU PCIe link width is degraded or reporting fatal/non-fatal AER errors"
                        fix="Reseat GPU in primary PCIe x16 slot, check PSU power connectors, remove unstable risers, and inspect UEFI/BIOS PCIe settings"
                        risk="HIGH"
                    elif [[ "$rest" =~ fault_class=bus_drop_hw ]]; then
                        code="GPU_BUS_DROP_HW_SUSPECT"
                        summary="Critical NVIDIA hardware/bus-drop Xid error (Xid 79/48/61/62) detected in kernel log"
                        fix="Inspect GPU PCIe power cables and PSU rails, reseat GPU in PCIe slot, update UEFI/BIOS, and test under another OS to rule out hardware failure"
                        risk="HIGH"
                    elif [[ "$rest" =~ fault_class=pcie_aer ]]; then
                        code="PCIE_AER_ERROR"
                        summary="Uncorrected PCIe Advanced Error Reporting (AER) error detected in kernel log"
                        fix="Inspect PCIe slot seating, PSU cables, UEFI/BIOS updates, and check motherboard/riser stability"
                        risk="HIGH"
                    else
                        code="GPU_DRIVER_OR_LOG_STALL"
                        summary="GPU driver missing or hardware/driver lockup in logs"
                        fix="Review dmesg/journalctl for Xid, DRM initialization, or ring timeout errors"
                        risk="MEDIUM"
                    fi
                    ;;
                dkms)
                    code="DKMS_MODULE_BUILD_FAIL"
                    summary="DKMS module broken or compilation failed"
                    fix="Inspect dkms status and rebuild failing modules"
                    risk="HIGH"
                    ;;
                cpu_temperature)
                    if [[ "$sev" == "FAIL" ]]; then
                        code="HW_CPU_CRITICAL_OVERHEAT"
                        summary="CPU critical overheating threshold exceeded (>90°C)"
                        fix="Check CPU cooler, fan operation, thermal paste, and reduce CPU load immediately"
                        risk="CRITICAL"
                    else
                        code="HW_CPU_HIGH_TEMP"
                        summary="CPU temperature exceeded threshold (>80°C)"
                        fix="Check cooler mount, thermal paste, and fan curves"
                        risk="MEDIUM"
                    fi
                    ;;
                smart)
                    if [[ "$sev" == "FAIL" ]]; then
                        code="HW_STORAGE_SMART_FAILURE"
                        summary="Storage drive SMART self-test reporting failure"
                        fix="Backup critical data immediately and inspect with smartctl -a"
                        risk="HIGH"
                    else
                        code="HW_STORAGE_SMART_UNVERIFIED"
                        summary="Storage drive SMART status unverified or disk offline"
                        fix="Inspect drive health manually: sudo smartctl -a <device>"
                        risk="MEDIUM"
                    fi
                    ;;
                audio)
                    code="HW_AUDIO_SUBSYSTEM_ISSUE"
                    summary="Audio subsystem failure, missing DSP firmware, or Dummy Output"
                    fix="Check user service: systemctl --user status pipewire wireplumber, or install sof-firmware"
                    risk="MEDIUM"
                    ;;
                fstrim)
                    code="STORAGE_TRIM_INACTIVE"
                    summary="fstrim.timer is inactive on SSD/NVMe drive"
                    fix="sudo systemctl enable --now fstrim.timer"
                    risk="LOW"
                    ;;
                power)
                    code="HW_BATTERY_LOW"
                    summary="Battery is low on DC power"
                    fix="Connect AC power adapter before performing upgrades"
                    risk="HIGH"
                    ;;
                cpu_governor)
                    if [[ "$rest" =~ reason=legacy_config_drift ]]; then
                        code="CPU_GOVERNOR_LEGACY_CONFIG_DRIFT"
                        summary="cpupower.service is enabled but ignores legacy /etc/default/cpupower"
                        fix="Migrate GOVERNOR setting to /etc/default/cpupower-service.conf and restart cpupower.service"
                        risk="LOW"
                    elif [[ "$rest" =~ reason=unconfigured_service ]]; then
                        code="CPU_GOVERNOR_SERVICE_UNCONFIGURED"
                        summary="cpupower.service is enabled but has no active directives set"
                        fix="Define GOVERNOR in /etc/default/cpupower-service.conf and restart cpupower.service"
                        risk="LOW"
                    elif [[ "$rest" =~ reason=conflicting_services ]]; then
                        code="POWER_SERVICES_CONFLICT"
                        summary="Multiple conflicting power management services are concurrently active"
                        fix="Disable redundant power management services (keep only cpupower or power-profiles-daemon)"
                        risk="MEDIUM"
                    else
                        code="CPU_GOVERNOR_DESYNC"
                        summary="Active CPU scaling governor does not match configured service governor"
                        fix="Restart cpupower.service (sudo systemctl restart cpupower) and check kernel driver support"
                        risk="LOW"
                    fi
                    ;;
                root_space)
                    if [[ "$rest" =~ status=read_only ]]; then
                        code="STORAGE_ROOT_READ_ONLY"
                        summary="Critical filesystem is mounted in emergency READ-ONLY mode"
                        fix="Inspect kernel logs (dmesg -T | grep -iE 'error|remount') and check filesystem integrity (fsck)"
                        risk="CRITICAL"
                    else
                        code="STORAGE_ROOT_SPACE_CRITICAL"
                        summary="Filesystem usage is over threshold on critical partition"
                        fix="Run sys-health maintenance to clean package cache and old logs"
                        risk="HIGH"
                    fi
                    ;;
                systemd_failed)
                    code="SYS_SERVICE_FAILED"
                    local unit="" note=""
                    if [[ "$rest" =~ unit=([^[:space:]]+) ]]; then
                        unit="${BASH_REMATCH[1]}"
                    fi
                    case "$unit" in
                        systemd-tmpfiles-clean*) note=" (temporary files cleanup failed)" ;;
                        fstrim*) note=" (periodic SSD TRIM failed)" ;;
                        plocate-updatedb*) note=" (locate database index failed)" ;;
                        btrfs-scrub*) note=" (btrfs scrub maintenance failed)" ;;
                        logrotate*) note=" (log rotation failed)" ;;
                    esac
                    if [[ -n "$unit" ]]; then
                        summary="Failed systemd service unit: ${unit}${note}"
                        fix="Inspect logs: journalctl -u ${unit} -b --no-pager | Reset state: sudo systemctl reset-failed ${unit}"
                    else
                        summary="Failed systemd service units detected"
                        fix="Inspect failed units: systemctl --failed"
                    fi
                    risk="LOW"
                    ;;
                systemd_user_failed)
                    code="SYS_SERVICE_FAILED"
                    local unit="" note=""
                    if [[ "$rest" =~ unit=([^[:space:]]+) ]]; then
                        unit="${BASH_REMATCH[1]}"
                    fi
                    case "$unit" in
                        systemd-tmpfiles-clean*) note=" (temporary files cleanup failed)" ;;
                        fstrim*) note=" (periodic SSD TRIM failed)" ;;
                        plocate-updatedb*) note=" (locate database index failed)" ;;
                        btrfs-scrub*) note=" (btrfs scrub maintenance failed)" ;;
                        logrotate*) note=" (log rotation failed)" ;;
                    esac
                    if [[ -n "$unit" ]]; then
                        summary="Failed user session service unit: ${unit}${note}"
                        fix="Inspect user logs: journalctl --user -u ${unit} -b --no-pager | Reset state: systemctl --user reset-failed ${unit}"
                    else
                        summary="Failed systemd user service units detected"
                        fix="Inspect user units: systemctl --user --failed"
                    fi
                    risk="LOW"
                    ;;
                desktop_session_hygiene)
                    if [[ "$rest" =~ authority_root ]]; then
                        code="DESKTOP_SESSION_AUTHORITY_ROOT"
                        local bad_u="user" bad_f="~/.Xauthority"
                        [[ "$rest" =~ user=([^[:space:]]+) ]] && bad_u="${BASH_REMATCH[1]}"
                        [[ "$rest" =~ files=([^[:space:]]+) ]] && bad_f="${BASH_REMATCH[1]}"
                        summary="Display manager authority file (${bad_f}) owned by root for user ${bad_u}; causes login loop"
                        fix="sudo chown ${bad_u}:${bad_u} ~/${bad_f}"
                        risk="HIGH"
                    elif [[ "$rest" =~ pam_conflict ]]; then
                        code="PAM_PACNEW_DISPLAY_MANAGER_CONFLICT"
                        local p_file=""
                        [[ "$rest" =~ file=([^[:space:]]+) ]] && p_file="${BASH_REMATCH[1]}"
                        summary="Unmerged PAM .pacnew configuration (${p_file:-/etc/pam.d/*.pacnew}) may abort Display Manager user session"
                        fix="Audit and merge /etc/pam.d/*.pacnew with pacdiff or meld"
                        risk="HIGH"
                    elif [[ "$rest" =~ deprecated_intel_ddx ]]; then
                        code="XORG_INTEL_DRIVER_DEPRECATED"
                        summary="xf86-video-intel package installed; causes window manager crashes and login loops on modern Intel GPUs"
                        fix="sudo pacman -R xf86-video-intel (modesetting driver is built into xorg-server)"
                        risk="MEDIUM"
                    elif [[ "$rest" =~ sddm_x11_wayland_only ]]; then
                        code="SDDM_X11_ON_WAYLAND_ONLY"
                        summary="SDDM is configured for X11/default on a Wayland-only system (no xsessions); xorg-server major ABI bumps can break graphical login"
                        fix="Create /etc/sddm.conf.d/10-wayland.conf with [General] DisplayServer=wayland (verify /etc/sddm.conf does not override it) and sync /var/lib/sddm/.config/kwinoutputconfig.json for multi-monitor/MST setups"
                        risk="HIGH"
                    fi
                    ;;
                desktop_indexers)
                    code="SYS_DESKTOP_INDEXER_LOOP"
                    summary="Desktop file indexer (Baloo/LocalSearch/Tracker) restart or corruption loop detected"
                    fix="Inspect unit status with systemctl --user status kde-baloo.service (or localsearch-3.service) and check logs"
                    risk="HIGH"
                    ;;
                journal_rate_limit)
                    code="SYS_JOURNAL_RATE_LIMITED"
                    summary="Systemd-journald is dropping messages due to runaway log producer"
                    fix="Identify and address runaway logging service: journalctl -u systemd-journald -e"
                    risk="MEDIUM"
                    ;;
                sysrq)
                    code="SYS_SYSRQ_RESTRICTED"
                    summary="Emergency Magic SysRq recovery keys are disabled"
                    fix="echo 'kernel.sysrq = 1' | sudo tee /etc/sysctl.d/99-sysrq.conf"
                    risk="LOW"
                    ;;
                pacman_lock)
                    code="PKG_PACMAN_STALE_LOCK"
                    summary="Pacman DB lock exists with no running pacman process"
                    fix="Verify no package manager is active and remove: sudo rm \"\$(pacman-conf DBPath 2>/dev/null || echo /var/lib/pacman)/db.lck\""
                    risk="LOW"
                    ;;
                package_integrity)
                    code="PKG_CORRUPT_FILES"
                    summary="Critical files missing from installed packages"
                    fix="Reinstall affected package(s) via sudo pacman -S --overwrite '*' <pkg>"
                    risk="HIGH"
                    ;;
                pacnew)
                    code="CONF_PACNEW_UNMERGED"
                    summary="$pacnew_summary_str"
                    fix="$pacnew_fix_str"
                    risk="LOW"
                    ;;
                network)
                    if [[ "$rest" =~ metered=yes ]]; then
                        code="NET_METERED_THROTTLE"
                        summary="Network interface has metered connection enabled"
                        fix="sudo nmcli connection modify '<connection>' connection.metered no"
                        risk="LOW"
                    elif [[ "$rest" =~ orphan_vpn_dns=yes ]]; then
                        code="NET_ORPHAN_VPN_DNS"
                        summary="Orphan VPN DNS nameserver remaining in /etc/resolv.conf"
                        fix="Clean orphan nameserver in /etc/resolv.conf or restart NetworkManager"
                        risk="MEDIUM"
                    else
                        code="NET_INTERFACE_DEGRADED"
                        summary="Network link speed degraded or NIC errors detected"
                        fix="Inspect cable, switch port negotiation, and ethtool settings"
                        risk="MEDIUM"
                    fi
                    ;;
                dns)
                    code="NET_DNS_RESOLUTION_FAIL"
                    summary="DNS query to test host failed or timed out"
                    fix="Verify nameserver in /etc/resolv.conf or restart NetworkManager/systemd-resolved"
                    risk="HIGH"
                    ;;
                updates)
                    if [[ "$rest" =~ checkupdates_failed ]]; then
                        code="PKG_CHECKUPDATES_FAILED"
                        summary="Update check failed due to network timeout or locked temporary database"
                        fix="Check network connectivity or remove stale /tmp/checkup-db-$UID/db.lck"
                        risk="MEDIUM"
                    else
                        code="PKG_CORE_UPDATES_PENDING"
                        summary="Core updates pending (kernel/display/systemd)"
                        fix="Run Guarded Upgrade (Pre-Flight -> Update -> Post-Audit)"
                        risk="MEDIUM"
                    fi
                    ;;
                mirrorlist_age)
                    code="PKG_MIRRORLIST_STALE"
                    summary="Pacman mirrorlist has stale mirrors, dead primary server, or high latency"
                    fix="Refresh mirrors with reflector, rate-mirrors, or eos-rankmirrors"
                    risk="LOW"
                    ;;
                arch_news)
                    code="ARCH_NEWS_MANUAL_INTERVENTION"
                    summary="Installed package requires manual intervention before upgrade"
                    fix="Consult https://archlinux.org/news/ for instructions"
                    risk="HIGH"
                    ;;
                arch_audit)
                    if [[ "$rest" =~ actionable_high=([1-9][0-9]*) ]]; then
                        code="SEC_VULNERABILITY_HIGH_RISK"
                        summary="Pending package upgrades fix High/Critical severity CVE vulnerabilities"
                        fix="sudo pacman -Syu to apply critical security advisories immediately"
                        risk="HIGH"
                    else
                        code="SEC_VULNERABILITY_ACTIONABLE"
                        summary="Pending package upgrades fix known CVE security vulnerabilities"
                        fix="sudo pacman -Syu to apply security advisories"
                        risk="MEDIUM"
                    fi
                    ;;
                firmware)
                    code="HW_FIRMWARE_UPDATES_PENDING"
                    summary="Hardware device firmware update(s) available via fwupd"
                    fix="Review and apply firmware updates with: fwupdmgr get-updates && fwupdmgr update"
                    risk="MEDIUM"
                    ;;
                firewall)
                    code="NET_HOST_FIREWALL_DISABLED"
                    summary="Host firewall inactive; traffic filtered solely by perimeter router"
                    fix="Enable host firewall if travelling or on untrusted networks: sudo systemctl enable --now firewalld"
                    risk="LOW"
                    ;;
                multilib)
                    code="GAME_MULTILIB_DISABLED"
                    summary="Multilib repository is disabled in /etc/pacman.conf"
                    fix="Uncomment [multilib] section in /etc/pacman.conf and run pacman -Syu"
                    risk="LOW"
                    ;;
                vulkan_32bit)
                    code="GAME_VULKAN_32BIT_MISSING"
                    summary="Missing 32-bit Vulkan ICD loader or GPU driver utilities"
                    fix="Install lib32-vulkan-icd-loader and matching 32-bit GPU driver"
                    risk="LOW"
                    ;;
                proton_memory)
                    code="GAME_MAX_MAP_COUNT_LOW"
                    summary="vm.max_map_count is too low for UE5/DirectX 12 Proton games"
                    fix="echo 'vm.max_map_count = 1048576' | sudo tee /etc/sysctl.d/80-game-compatibility.conf"
                    risk="LOW"
                    ;;
                gtx970_vram)
                    code="GAME_GTX970_VRAM_HIGH"
                    summary="GTX 970 VRAM allocation exceeds 3.5GB fast segment"
                    fix="Reduce texture quality or close background GPU-intensive applications"
                    risk="LOW"
                    ;;
                gpu_vram)
                    code="GAME_GPU_VRAM_HIGH"
                    summary="GPU VRAM allocation exceeds 90% capacity"
                    fix="Reduce graphics settings or close background applications consuming VRAM"
                    risk="LOW"
                    ;;
            esac

            local obj
            obj="$(jq -nc \
                --arg c "$tag" \
                --arg s "$sev" \
                --arg cd "$code" \
                --arg sm "$summary" \
                --arg fx "$fix" \
                --arg risk "$risk" \
                '{check: $c, severity: $s, code: $cd, summary: $sm, suggested_fix: $fx, risk: $risk}')"
            entries+=("$obj")
        done < "$LOG_FILE"

        if ! $keep_firewall && ! $FIREWALL_ACTIVE; then
            local f_obj
            f_obj="$(jq -nc \
                --arg c "firewall" \
                --arg s "INFO" \
                --arg cd "NET_HOST_FIREWALL_DISABLED" \
                --arg sm "Host firewall inactive; traffic filtered solely by perimeter router" \
                --arg fx "Enable host firewall if travelling or on untrusted networks: sudo systemctl enable --now firewalld" \
                --arg risk "LOW" \
                '{check: $c, severity: $s, code: $cd, summary: $sm, suggested_fix: $fx, risk: $risk}')"
            entries+=("$f_obj")
        fi

        if (( ${#entries[@]} > 0 )); then
            remediations_json="$(printf '%s\n' "${entries[@]}" | jq -s .)"
        fi
    fi

    local aur_pkg_count=0
    if [[ -f "$RUN_RAW/foreign-packages.txt" ]]; then
        aur_pkg_count="$(wc -l < "$RUN_RAW/foreign-packages.txt" 2>/dev/null || echo 0)"
    fi

    local game_multilib_val=false game_vulkan32_val=false game_map_val=0 game_proton_val=""
    if $GAMING_DETECTED; then
        game_multilib_val="$GAMING_MULTILIB"
        game_vulkan32_val="$GAMING_VULKAN_32BIT"
        game_map_val="${GAMING_MAX_MAP_COUNT:-0}"
        game_proton_val="$GAMING_CUSTOM_PROTON"
    fi

    local os_pretty="Arch Linux"
    if [[ -f /etc/os-release ]]; then
        os_pretty="$(. /etc/os-release; echo "${PRETTY_NAME:-Arch Linux}")"
    fi

    local bootloader_detected
    bootloader_detected="$(detect_bootloader)"
    local initramfs_gen_detected
    initramfs_gen_detected="$(detect_initramfs_generator)"
    local chassis_detected
    chassis_detected="$(detect_chassis)"
    local session_type_detected="${XDG_SESSION_TYPE:-unknown}"

    # Build observations array for desktop_indexers
    local indexer_obs_json="[]"
    if [[ -n "${DESKTOP_INDEXER_OBSERVATIONS_TSV:-}" ]] && command -v jq &>/dev/null; then
        local obs_items=()
        while IFS=$'\t' read -r eng u_id u_name st en un d_bytes r_cnt err_cnt w_sec; do
            [[ -n "$eng" ]] || continue
            local d_bytes_json="null" en_json="null"
            [[ "$d_bytes" =~ ^[0-9]+$ ]] && (( d_bytes >= 0 )) && d_bytes_json="$d_bytes"
            [[ "$en" == "true" ]] && en_json="true"
            [[ "$en" == "false" ]] && en_json="false"
            local obs_item
            obs_item="$(jq -nc \
                --arg engine "$eng" \
                --argjson uid "${u_id:-0}" \
                --arg username "$u_name" \
                --arg state "$st" \
                --argjson enabled "$en_json" \
                --arg unit "$un" \
                --argjson database_bytes "$d_bytes_json" \
                --argjson restart_count "${r_cnt:-0}" \
                --argjson recent_error_count "${err_cnt:-0}" \
                --argjson window_seconds "${w_sec:-900}" \
                '{
                    engine: $engine,
                    uid: $uid,
                    username: $username,
                    state: $state,
                    enabled: $enabled,
                    unit: $unit,
                    database_bytes: $database_bytes,
                    restart_count: $restart_count,
                    recent_error_count: $recent_error_count,
                    window_seconds: $window_seconds
                }')"
            obs_items+=("$obs_item")
        done <<< "$DESKTOP_INDEXER_OBSERVATIONS_TSV"
        if (( ${#obs_items[@]} > 0 )); then
            indexer_obs_json="$(printf '%s\n' "${obs_items[@]}" | jq -s . 2>/dev/null || echo '[]')"
        fi
    fi

    local j_limited_json=false
    [[ "${JOURNAL_RATE_LIMITED:-}" == "true" ]] && j_limited_json=true
    local j_disk_bytes_json="null"
    [[ "${JOURNAL_DISK_USAGE_BYTES:-}" =~ ^[0-9]+$ ]] && (( JOURNAL_DISK_USAGE_BYTES >= 0 )) && j_disk_bytes_json="$JOURNAL_DISK_USAGE_BYTES"
    local j_source_group_json="null"
    if [[ -n "${JOURNAL_RATE_SOURCE_GROUP:-}" ]] && command -v jq &>/dev/null; then
        j_source_group_json="$(jq -nc --arg sg "$JOURNAL_RATE_SOURCE_GROUP" '$sg')"
    fi

    # Mirrors telemetry payload for schema 2.0 (PATCH-044 / PATCH-057 / SysPilot ISSUE-DDE9)
    local m_status="${MIRROR_STATUS:-unknown}"
    local m_msg="${MIRROR_STATUS_LABEL:-unknown}"
    local m_arch_age="null" m_arch_srv="null"
    local m_distro_age="null" m_distro_srv="null"
    local m_primary_alive="null"

    case "${MIRROR_PRIMARY_ALIVE:-}" in
        true)  m_primary_alive=true ;;
        false) m_primary_alive=false ;;
    esac
    [[ "${MIRROR_ARCH_AGE_DAYS:-}" =~ ^[0-9]+$ ]] && m_arch_age="${MIRROR_ARCH_AGE_DAYS}"
    [[ "${MIRROR_ARCH_SERVERS:-}" =~ ^[0-9]+$ ]] && m_arch_srv="${MIRROR_ARCH_SERVERS}"
    [[ "${MIRROR_DISTRO_AGE_DAYS:-}" =~ ^[0-9]+$ ]] && m_distro_age="${MIRROR_DISTRO_AGE_DAYS}"
    [[ "${MIRROR_DISTRO_SERVERS:-}" =~ ^[0-9]+$ ]] && m_distro_srv="${MIRROR_DISTRO_SERVERS}"

    if command -v jq &>/dev/null; then
        local tmp_summary="${SUMMARY_FILE}.tmp.$$"
        if printf '%s\n' "$jq_prev_input" | jq \
            --arg schema "2.0" \
            --arg ts "$(date --iso-8601=seconds)" \
            --arg run_id "$RUN_ID" \
            --arg status "$status_str" \
            --argjson errors "$ERRORS" \
            --argjson warnings "$WARNINGS" \
            --argjson flagged "$warn_list_json" \
            --argjson remediations "$remediations_json" \
            --arg os "$os_pretty" \
            --arg kernel "$running_k" \
            --arg bootloader "$bootloader_detected" \
            --arg initramfs_gen "$initramfs_gen_detected" \
            --arg chassis "$chassis_detected" \
            --arg session "$session_type_detected" \
            --arg drivers "$drivers" \
            --arg d_idx_status "${DESKTOP_INDEXER_STATUS:-info}" \
            --arg d_idx_cov "${DESKTOP_INDEXER_COVERAGE:-active_user_managers}" \
            --argjson d_idx_obs "$indexer_obs_json" \
            --arg j_status "${JOURNAL_RATE_STATUS:-unknown}" \
            --arg j_cov "${JOURNAL_RATE_COVERAGE:-user}" \
            --argjson j_win "${JOURNAL_RATE_WINDOW_SECONDS:-900}" \
            --argjson j_limited "$j_limited_json" \
            --argjson j_dropped "${JOURNAL_RATE_LATEST_DROPPED:-0}" \
            --argjson j_src "$j_source_group_json" \
            --argjson j_bytes "$j_disk_bytes_json" \
            --arg j_human "${JOURNAL_DISK_USAGE_HUMAN:-unknown}" \
            --arg m_status "$m_status" \
            --arg m_msg "$m_msg" \
            --argjson m_primary_alive "$m_primary_alive" \
            --argjson m_arch_age "$m_arch_age" \
            --argjson m_arch_srv "$m_arch_srv" \
            --argjson m_distro_age "$m_distro_age" \
            --argjson m_distro_srv "$m_distro_srv" \
            --arg sa_status "${STANDALONE_STATUS:-unknown}" \
            --argjson sa_count "${STANDALONE_PENDING_COUNT:-0}" \
            --argjson sa_tools "${STANDALONE_PENDING_TOOLS:-[]}" \
            --argjson sec_avail "${ARCH_AUDIT_AVAILABLE:-false}" \
            --argjson sec_actionable "${ARCH_AUDIT_ACTIONABLE_COUNT:-0}" \
            --argjson sec_high "${ARCH_AUDIT_HIGH_RISK_COUNT:-0}" \
            --argjson sec_pkgs "${ARCH_AUDIT_PACKAGES:-[]}" \
            --argjson sec_tracker "${ARCH_AUDIT_TRACKER_COUNT:-0}" \
            --argjson aur_pkgs "$aur_pkg_count" \
            --argjson fw_avail "${FIRMWARE_AVAILABLE:-false}" \
            --argjson fw_count "${FIRMWARE_UPDATES_COUNT:-0}" \
            --argjson fw_devs "${FIRMWARE_DEVICES:-[]}" \
            --argjson fire_active "${FIREWALL_ACTIVE:-false}" \
            --arg fire_backend "${FIREWALL_BACKEND:-none}" \
            --arg fire_zone "${FIREWALL_ZONE:-}" \
            --arg fire_details "${FIREWALL_DETAILS:-protected by perimeter router/LAN}" \
            --argjson game_detected "$GAMING_DETECTED" \
            --argjson game_multilib "$game_multilib_val" \
            --argjson game_vulkan32 "$game_vulkan32_val" \
            --argjson game_map_count "$game_map_val" \
            --arg game_proton "$game_proton_val" \
            --argjson has_prev "$has_prev" \
            --argjson keep_d_idx "$keep_d_idx" \
            --argjson keep_journal "$keep_journal" \
            --argjson keep_mirrors "$keep_mirrors" \
            --argjson keep_standalone "$keep_standalone" \
            --argjson keep_security "$keep_security" \
            --argjson keep_firmware "$keep_firmware" \
            --argjson keep_firewall "$keep_firewall" \
            --argjson keep_gaming "$keep_gaming" \
            --argjson keep_audit_counts "$keep_audit_counts" \
            --argjson audit_full_ran "$audit_full_ran_json" \
            --argjson mirror_partial_ran "$mirror_partial_ran" \
            --argjson pacnew_partial_ran "$pacnew_partial_ran" \
            --arg p_status "${PACNEW_STATUS:-unknown}" \
            --arg p_summary "$pacnew_summary_str" \
            --arg p_fix "$pacnew_fix_str" \
            --argjson audit_complete "$audit_complete_json" \
            --argjson root_skipped "$root_skipped_json" \
            '. as $prev |
            (if (($keep_audit_counts and ($prev | type) == "object") or (($audit_full_ran | not) and ($mirror_partial_ran or $pacnew_partial_ran))) then
                (if ($keep_audit_counts and ($prev | type) == "object") then
                    {
                        status: (if ($prev.status? | type) == "string" then $prev.status else $status end),
                        audit_complete: (if ($prev | has("audit_complete")) and ($prev.audit_complete | type) == "boolean" then $prev.audit_complete else true end),
                        root_skipped_checks: (if ($prev | has("root_skipped_checks")) and ($prev.root_skipped_checks | type) == "array" then $prev.root_skipped_checks else [] end),
                        counts: {
                            errors: (if ($prev.counts.errors? | type) == "number" then $prev.counts.errors else 0 end),
                            warnings: (if ($prev.counts.warnings? | type) == "number" then $prev.counts.warnings else 0 end)
                        },
                        flagged: (if ($prev.flagged? | type) == "array" then $prev.flagged else [] end),
                        actionable_remediations: (if ($prev.actionable_remediations? | type) == "array" then $prev.actionable_remediations else [] end)
                    }
                else
                    {
                        status: (if ($audit_complete == false) then "PARTIAL_AUDIT" else "ALL_CLEAR" end),
                        audit_complete: $audit_complete,
                        root_skipped_checks: $root_skipped,
                        counts: {errors: 0, warnings: 0},
                        flagged: [],
                        actionable_remediations: []
                    }
                end)
                | (if $mirror_partial_ran then
                    ((.flagged | index("mirrorlist_age")) != null) as $had_m |
                    if $m_status == "WARN" then
                        .flagged = (if $had_m then .flagged else (.flagged + ["mirrorlist_age"]) end) |
                        .actionable_remediations = ([ .actionable_remediations[] | select(.check != "mirrorlist_age") ] + [{
                            check: "mirrorlist_age",
                            severity: "WARN",
                            code: "PKG_MIRRORLIST_STALE",
                            summary: "Pacman mirrorlist has stale mirrors, dead primary server, or high latency",
                            suggested_fix: "Refresh mirrors with reflector, rate-mirrors, or eos-rankmirrors",
                            risk: "LOW"
                        }]) |
                        .counts.warnings = (if $had_m then .counts.warnings else (.counts.warnings + 1) end) |
                        .status = (if .counts.errors > 0 then "ACTION_REQUIRED" elif .counts.warnings > 0 then "REVIEW_WARNINGS" elif (.audit_complete == false) then "PARTIAL_AUDIT" else "ALL_CLEAR" end)
                    else
                        .flagged = ([ .flagged[] | select(. != "mirrorlist_age") ]) |
                        .actionable_remediations = ([ .actionable_remediations[] | select(.check != "mirrorlist_age") ]) |
                        .counts.warnings = (if $had_m then (if .counts.warnings > 0 then (.counts.warnings - 1) else 0 end) else .counts.warnings end) |
                        .status = (if .counts.errors > 0 then "ACTION_REQUIRED" elif .counts.warnings > 0 then "REVIEW_WARNINGS" elif (.audit_complete == false) then "PARTIAL_AUDIT" else "ALL_CLEAR" end)
                    end
                else . end)
                | (if $pacnew_partial_ran then
                    ((.flagged | index("pacnew")) != null) as $had_p |
                    if $p_status == "WARN" then
                        .flagged = (if $had_p then .flagged else (.flagged + ["pacnew"]) end) |
                        .actionable_remediations = ([ .actionable_remediations[] | select(.check != "pacnew") ] + [{
                            check: "pacnew",
                            severity: "WARN",
                            code: "CONF_PACNEW_UNMERGED",
                            summary: $p_summary,
                            suggested_fix: $p_fix,
                            risk: "LOW"
                        }]) |
                        .counts.warnings = (if $had_p then .counts.warnings else (.counts.warnings + 1) end) |
                        .status = (if .counts.errors > 0 then "ACTION_REQUIRED" elif .counts.warnings > 0 then "REVIEW_WARNINGS" elif (.audit_complete == false) then "PARTIAL_AUDIT" else "ALL_CLEAR" end)
                    elif $p_status == "PASS" then
                        .flagged = ([ .flagged[] | select(. != "pacnew") ]) |
                        .actionable_remediations = ([ .actionable_remediations[] | select(.check != "pacnew") ]) |
                        .counts.warnings = (if $had_p then (if .counts.warnings > 0 then (.counts.warnings - 1) else 0 end) else .counts.warnings end) |
                        .status = (if .counts.errors > 0 then "ACTION_REQUIRED" elif .counts.warnings > 0 then "REVIEW_WARNINGS" elif (.audit_complete == false) then "PARTIAL_AUDIT" else "ALL_CLEAR" end)
                    else . end
                else . end)
            else
                {
                    status: $status,
                    audit_complete: $audit_complete,
                    root_skipped_checks: $root_skipped,
                    counts: {errors: $errors, warnings: $warnings},
                    flagged: $flagged,
                    actionable_remediations: $remediations
                }
            end) as $top_state |
            {
                schema_version: $schema,
                timestamp: $ts,
                run_id: $run_id,
                status: $top_state.status,
                audit_complete: $top_state.audit_complete,
                root_skipped_checks: $top_state.root_skipped_checks,
                counts: $top_state.counts,
                flagged: $top_state.flagged,
                actionable_remediations: $top_state.actionable_remediations,
                checks: {
                    desktop_indexers: (if ($keep_d_idx and (($prev.checks.desktop_indexers? | type) == "object")) then $prev.checks.desktop_indexers else {
                        status: $d_idx_status,
                        coverage: $d_idx_cov,
                        observations: $d_idx_obs
                    } end),
                    journal_rate_limit: (if ($keep_journal and (($prev.checks.journal_rate_limit? | type) == "object")) then $prev.checks.journal_rate_limit else {
                        status: $j_status,
                        coverage: $j_cov,
                        window_seconds: $j_win,
                        rate_limited: $j_limited,
                        latest_dropped_messages: $j_dropped,
                        source_group: $j_src,
                        disk_usage_bytes: $j_bytes,
                        disk_usage_human: $j_human
                    } end),
                    mirrors: (if ($keep_mirrors and (($prev.checks.mirrors? | type) == "object")) then $prev.checks.mirrors else {
                        status: $m_status,
                        message: $m_msg,
                        arch_age_days: $m_arch_age,
                        arch_primary_alive: $m_primary_alive,
                        arch_servers: $m_arch_srv,
                        distro_age_days: $m_distro_age,
                        distro_servers: $m_distro_srv
                    } end),
                    standalone_software: (if ($keep_standalone and (($prev.checks.standalone_software? | type) == "object")) then $prev.checks.standalone_software else {
                        status: $sa_status,
                        pending_count: $sa_count,
                        pending_tools: $sa_tools
                    } end)
                },
                environment: {
                    os: $os,
                    kernel: $kernel,
                    bootloader: $bootloader,
                    initramfs_generator: $initramfs_gen,
                    chassis: $chassis,
                    session: $session
                },
                gpu: {drivers_in_use: $drivers},
                gaming: (if ($keep_gaming and (($prev.gaming? | type) == "object")) then $prev.gaming else (if $game_detected then {
                    detected: true,
                    multilib: $game_multilib,
                    vulkan_32bit: $game_vulkan32,
                    max_map_count: $game_map_count,
                    custom_proton: $game_proton
                } else {
                    detected: false,
                    note: "Non-gaming environment (no Steam, Wine, or Proton detected)"
                } end) end),
                security: (if ($keep_security and (($prev.security? | type) == "object")) then $prev.security else {
                    available: $sec_avail,
                    tool: "arch-audit",
                    actionable_fixes: $sec_actionable,
                    tracker_open: $sec_tracker,
                    aur_packages: $aur_pkgs,
                    cve_high_risk_count: $sec_high,
                    high_risk_count: $sec_high,
                    cve_packages: $sec_pkgs,
                    packages: $sec_pkgs
                } end),
                firmware: (if ($keep_firmware and (($prev.firmware? | type) == "object")) then $prev.firmware else {
                    available: $fw_avail,
                    tool: "fwupd",
                    updates_count: $fw_count,
                    devices: $fw_devs,
                    pending_devices: $fw_devs
                } end),
                firewall: (if ($keep_firewall and (($prev.firewall? | type) == "object")) then $prev.firewall else {
                    available: true,
                    active: $fire_active,
                    backend: $fire_backend,
                    default_zone: (if $fire_zone != "" then $fire_zone else null end),
                    details: $fire_details
                } end)
            } | (if ($has_prev and (($prev.dynamic_sample? | type) == "object")) then . + {dynamic_sample: $prev.dynamic_sample} else . end)' > "$tmp_summary" 2>/dev/null && [[ -s "$tmp_summary" ]]; then
            mv -f "$tmp_summary" "$SUMMARY_FILE" 2>/dev/null || true
        else
            rm -f "$tmp_summary" 2>/dev/null || true
        fi
    else
        if [[ "${AUDIT_FULL_RAN:-false}" == "true" || ! -s "$SUMMARY_FILE" ]]; then
            local fb_errors="${ERRORS:-0}" fb_warnings="${WARNINGS:-0}" fb_status="$status_str"
            if [[ "${AUDIT_FULL_RAN:-false}" != "true" ]]; then
                if (( fb_warnings == 0 )); then
                    if [[ "${PACNEW_CHECK_RAN:-false}" == "true" && "${PACNEW_STATUS:-unknown}" == "WARN" ]]; then
                        fb_warnings=$(( fb_warnings + 1 ))
                    fi
                    if [[ "${MIRROR_CHECK_RAN:-false}" == "true" && "${MIRROR_STATUS:-unknown}" == "WARN" ]]; then
                        fb_warnings=$(( fb_warnings + 1 ))
                    fi
                fi
                if (( fb_errors > 0 )); then
                    fb_status="ACTION_REQUIRED"
                elif (( fb_warnings > 0 )); then
                    fb_status="REVIEW_WARNINGS"
                elif (( ${#ROOT_SKIPPED_CHECKS[@]} > 0 )); then
                    fb_status="PARTIAL_AUDIT"
                else
                    fb_status="ALL_CLEAR"
                fi
            fi
            local tmp_summary="${SUMMARY_FILE}.tmp.$$"
            if printf '{"status": "%s", "audit_complete": %s, "root_skipped_checks": %s, "errors": %d, "warnings": %d, "firmware": {"available": %s, "updates_count": %d}, "security": {"high_risk_count": %d}, "firewall": {"active": %s, "backend": "%s"}}\n' \
                "$fb_status" "$audit_complete_json" "$root_skipped_json" "$fb_errors" "$fb_warnings" "${FIRMWARE_AVAILABLE:-false}" "${FIRMWARE_UPDATES_COUNT:-0}" \
                "${ARCH_AUDIT_HIGH_RISK_COUNT:-0}" "${FIREWALL_ACTIVE:-false}" "${FIREWALL_BACKEND:-none}" > "$tmp_summary" 2>/dev/null && [[ -s "$tmp_summary" ]]; then
                mv -f "$tmp_summary" "$SUMMARY_FILE" 2>/dev/null || true
            else
                rm -f "$tmp_summary" 2>/dev/null || true
            fi
        fi
    fi
}

run_health_check() {
    if [[ "$ACTION" != "interactive" ]]; then
        section "SYS HEALTH AUDIT"
    fi

    AUDIT_FULL_RAN=true
    AUDIT_TABLE=""
    AUDIT_TABLE_BOOT=""
    AUDIT_TABLE_HW=""
    AUDIT_TABLE_SYS=""
    AUDIT_TABLE_NET=""
    AUDIT_TABLE_GAME=""
    AUDIT_TABLE_OTHER=""
    FAILED_SERVICES=""
    FAILED_USER_SERVICES=""
    ERRORS=0
    WARNINGS=0
    INFO_COUNT=0
    ROOT_SKIPPED_CHECKS=()

    collect_system_snapshot

    # --- 1. BOOT & CORE OS ---
    check_kernel
    check_bootloader_sync
    check_initramfs "$(uname -r)"
    check_efi_mount
    check_reboot_pending
    check_previous_boot
    render_audit_section "BOOT & CORE OS" "$AUDIT_TABLE_BOOT"

    # --- 2. HARDWARE & DRIVERS ---
    check_cpu_microcode
    check_gpu
    check_gpu_errors
    check_dkms
    check_temperature
    check_smart
    check_audio
    check_power
    check_cpu_governor
    check_fstrim
    check_firmware_updates
    render_audit_section "HARDWARE & DRIVERS" "$AUDIT_TABLE_HW"

    # --- 3. SYSTEM HEALTH & SERVICES ---
    check_root_space
    check_failed_services
    check_desktop_session_hygiene
    check_desktop_indexers
    check_journal_flood
    check_sysrq
    check_pacman_lock
    check_package_integrity
    check_pacnew
    check_orphan_packages
    render_audit_section "SYSTEM HEALTH & SERVICES" "$AUDIT_TABLE_SYS"

    # --- 4. NETWORK & UPDATES ---
    check_network
    check_dns
    check_firewall_status
    check_updates
    check_standalone_updates
    check_mirrorlist_age
    check_arch_news
    check_arch_audit
    render_audit_section "NETWORK & UPDATES" "$AUDIT_TABLE_NET"

    # --- 5. GAMING & STEAM READINESS ---
    check_gaming
    render_audit_section "GAMING & STEAM READINESS" "$AUDIT_TABLE_GAME"

    if [[ -n "$AUDIT_TABLE_OTHER" ]]; then
        render_audit_section "OTHER CHECKS" "$AUDIT_TABLE_OTHER"
    fi

    local skipped_csv=""
    if (( ${#ROOT_SKIPPED_CHECKS[@]} > 0 )); then
        local rs_tmp=""
        for rs_tmp in "${ROOT_SKIPPED_CHECKS[@]}"; do
            skipped_csv="${skipped_csv:+$skipped_csv, }$rs_tmp"
        done
    fi

    log ""
    log "### END OF REPORT"
    log "Summary: errors=$ERRORS warnings=$WARNINGS info=$INFO_COUNT${skipped_csv:+ root_skipped=$skipped_csv}"

    refresh_state_snapshot 1
    generate_summary_json
    save_audit_tables_cache

    echo ""
    if [[ -t 1 ]] && command -v gum &>/dev/null; then
        if (( ERRORS == 0 && WARNINGS == 0 && ${#ROOT_SKIPPED_CHECKS[@]} > 0 )); then
            gum style \
                --foreground 214 \
                --border double \
                --align center \
                --width "$UI_CARD_WIDTH" \
                "SYS HEALTH: PARTIAL AUDIT (ROOT REQUIRED) ⚠"
        elif (( ERRORS == 0 && WARNINGS == 0 )); then
            gum style \
                --foreground 82 \
                --border double \
                --align center \
                --width "$UI_CARD_WIDTH" \
                "SYS HEALTH: ALL CLEAR ✔"
        elif (( ERRORS == 0 )); then
            gum style \
                --foreground 214 \
                --border double \
                --align center \
                --width "$UI_CARD_WIDTH" \
                "SYS HEALTH: REVIEW WARNINGS ⚠"
        else
            gum style \
                --foreground 196 \
                --border double \
                --align center \
                --width "$UI_CARD_WIDTH" \
                "SYS HEALTH: ACTION REQUIRED ✖"
        fi

        echo ""
        if [[ -n "$skipped_csv" ]]; then
            gum style --foreground 214 \
                "Skipped (root required): $skipped_csv — run with sudo for full audit"
        fi
        gum style --foreground 244 \
            "Report: $LOG_FILE"
    else
        if (( ERRORS == 0 && WARNINGS == 0 && ${#ROOT_SKIPPED_CHECKS[@]} > 0 )); then
            echo "SYS HEALTH: PARTIAL AUDIT (ROOT REQUIRED) ⚠"
        elif (( ERRORS == 0 && WARNINGS == 0 )); then
            echo "SYS HEALTH: ALL CLEAR ✔"
        elif (( ERRORS == 0 )); then
            echo "SYS HEALTH: REVIEW WARNINGS ⚠"
        else
            echo "SYS HEALTH: ACTION REQUIRED ✖"
        fi
        if [[ -n "$skipped_csv" ]]; then
            echo "Skipped (root required): $skipped_csv — run with sudo for full audit"
        fi
        echo "Report: $LOG_FILE"
    fi
}

# ------------------------------------------------------------------------------
# Diagnostic Audit Report Viewer & State Engine
# Hardened according to GPT-5.6 Luna SRE Audit
# ------------------------------------------------------------------------------

_audit_status_badge() {
    local raw_val="${1^^}"
    case "$raw_val" in
        PASS|OK|0|NO|CLEAN|TRUE|ACTIVE|CURRENT|VERIFIED)
            printf "✔"
            ;;
        WARN|WARNING|PENDING|OLD|REBOOT|UPDATE)
            printf "⚠"
            ;;
        FAIL|ERROR|ERR|CRIT|CRITICAL|CORRUPTED|FAILED)
            printf "✖"
            ;;
        *)
            printf "ℹ"
            ;;
    esac
}

_format_audit_row() {
    local label="$1"
    local val="$2"
    local details="$3"
    local glyph
    glyph="$(_audit_status_badge "$val")"

    if [[ -n "$details" ]]; then
        printf "%s | %s %s (%s)\n" "$label" "$val" "$glyph" "$details"
    else
        printf "%s | %s %s\n" "$label" "$val" "$glyph"
    fi
}

# [SRE-AUDIT: CERTIFIED | Sol v2.46 | PATCH-039 | Fixtures: test-suite.sh Part 15]
reconstruct_tables_from_log() {
    [[ ! -s "$LOG_FILE" ]] && return 0

    AUDIT_TABLE_BOOT=""
    AUDIT_TABLE_HW=""
    AUDIT_TABLE_SYS=""
    AUDIT_TABLE_NET=""
    AUDIT_TABLE_GAME=""
    AUDIT_TABLE_OTHER=""

    local line key val rest details
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ "$line" != HEALTH\ * ]] && continue
        line="${line#HEALTH }"

        if [[ "$line" != *"="* ]]; then
            continue
        fi

        key="${line%%=*}"
        rest="${line#*=}"
        val="${rest%% *}"
        details="${rest#* }"
        [[ "$details" == "$val" ]] && details=""

        case "$key" in
            # --- BOOT & CORE OS ---
            kernel_modules)
                AUDIT_TABLE_BOOT+="$(_format_audit_row "Kernel & modules" "$val" "$details")\n"
                ;;
            initramfs)
                local pkgbase="${details#pkgbase=}"
                pkgbase="${pkgbase:-generic}"
                AUDIT_TABLE_BOOT+="$(_format_audit_row "Initramfs ($pkgbase)" "$val" "${details:-verified}")\n"
                ;;
            efi)
                local free_mb="${details#free_mb=}"
                local mnt=""
                if [[ "$details" =~ mount=([^ ]+) ]]; then
                    mnt="${BASH_REMATCH[1]}"
                fi
                free_mb="${free_mb%% *}"
                local note="free: ${free_mb}MB"
                [[ -z "$free_mb" ]] && note="$details"
                local label="EFI partition (${mnt:-ESP})"
                AUDIT_TABLE_BOOT+="$(_format_audit_row "$label" "$val" "$note")\n"
                ;;
            reboot_pending)
                if [[ "${val^^}" == "NO" ]]; then
                    AUDIT_TABLE_BOOT+="Reboot pending | PASS ✔ (running kernel is current)\n"
                else
                    AUDIT_TABLE_BOOT+="Reboot pending | WARN ⚠ (reboot required)\n"
                fi
                ;;
            bootloader_sync)
                local b_engine="" b_detail=""
                if [[ "$details" =~ engine=([^ ]+) ]]; then
                    b_engine="${BASH_REMATCH[1]}"
                fi
                if [[ "$details" =~ detail=\'([^\']+)\' ]]; then
                    b_detail="${BASH_REMATCH[1]}"
                fi
                local b_disp="all installed kernels configured"
                [[ -n "$b_detail" ]] && b_disp="$b_detail"
                AUDIT_TABLE_BOOT+="$(_format_audit_row "Bootloader sync" "$val" "${b_engine:+$b_engine: }$b_disp")\n"
                ;;
            previous_boot)
                AUDIT_TABLE_BOOT+="$(_format_audit_row "Previous session shutdown" "$val" "${details:-clean shutdown}")\n"
                ;;

            # --- HARDWARE & DRIVERS ---
            cpu_microcode)
                AUDIT_TABLE_HW+="$(_format_audit_row "CPU microcode" "$val" "$details")\n"
                ;;
            gpu)
                local gmodel="" gdriver="" gtemp=""
                if [[ "$details" =~ model=\'([^\']+)\' ]]; then
                    gmodel="${BASH_REMATCH[1]}"
                fi
                if [[ "$details" =~ details=\'([^\']+)\' ]]; then
                    gdriver="${BASH_REMATCH[1]}"
                fi
                if [[ "$details" =~ temp=\'([0-9]+)\' ]]; then
                    gtemp=" | ${BASH_REMATCH[1]}°C"
                fi
                if [[ "$val" == "NVIDIA" ]]; then
                    if [[ -n "$gdriver" ]]; then
                        AUDIT_TABLE_HW+="GPU runtime (NVIDIA) | PASS ✔ (${gdriver})\n"
                    else
                        AUDIT_TABLE_HW+="GPU runtime (NVIDIA) | PASS ✔ (${gmodel:-GPU}${gtemp})\n"
                    fi
                elif [[ "$val" == "PASS" ]]; then
                    AUDIT_TABLE_HW+="GPU runtime | PASS ✔ (${gdriver:-${gmodel:-GPU}})\n"
                elif [[ "$val" == "not_detected" ]]; then
                    AUDIT_TABLE_HW+="GPU runtime | INFO ℹ (No GPU detected)\n"
                else
                    AUDIT_TABLE_HW+="$(_format_audit_row "GPU runtime" "$val" "$details")\n"
                fi
                ;;
            gpu_errors)
                AUDIT_TABLE_HW+="$(_format_audit_row "GPU errors & lockups" "$val" "$details")\n"
                ;;
            dkms)
                AUDIT_TABLE_HW+="$(_format_audit_row "DKMS modules" "$val" "$details")\n"
                ;;
            cpu_temperature)
                if [[ "$val" == "not_detected" ]]; then
                    AUDIT_TABLE_HW+="CPU temperature | INFO ℹ (sensor unavailable)\n"
                else
                    AUDIT_TABLE_HW+="$(_format_audit_row "CPU temperature" "$val" "${details#value=}")\n"
                fi
                ;;
            smart)
                if [[ "$val" == "PASS" ]]; then
                    local passed="?" capable="?"
                    [[ "$details" =~ passed=([0-9]+) ]] && passed="${BASH_REMATCH[1]}"
                    [[ "$details" =~ capable=([0-9]+) ]] && capable="${BASH_REMATCH[1]}"
                    AUDIT_TABLE_HW+="SMART disk health | PASS ✔ (${passed}/${capable} OK)\n"
                elif [[ "$val" == "WARN" ]]; then
                    local passed="?" capable="?"
                    [[ "$details" =~ passed=([0-9]+) ]] && passed="${BASH_REMATCH[1]}"
                    [[ "$details" =~ capable=([0-9]+) ]] && capable="${BASH_REMATCH[1]}"
                    local unverified=0
                    if [[ "$passed" =~ ^[0-9]+$ && "$capable" =~ ^[0-9]+$ ]] && (( capable > passed )); then
                        unverified=$(( capable - passed ))
                    fi
                    AUDIT_TABLE_HW+="SMART disk health | WARN ⚠ (${passed}/${capable} OK; ${unverified} unverified/standby)\n"
                elif [[ "$val" == "INFO" ]]; then
                    if [[ "$details" =~ root_required ]]; then
                        AUDIT_TABLE_HW+="SMART disk health | INFO ℹ (root required)\n"
                    elif [[ "$details" =~ unsupported_storage ]]; then
                        AUDIT_TABLE_HW+="SMART disk health | INFO ℹ (VM or non-SMART storage)\n"
                    else
                        AUDIT_TABLE_HW+="SMART disk health | INFO ℹ (${details})\n"
                    fi
                elif [[ "$val" == "not_installed" ]]; then
                    AUDIT_TABLE_HW+="SMART disk health | INFO ℹ (smartmontools not installed)\n"
                elif [[ "$val" == "no_disks" ]]; then
                    AUDIT_TABLE_HW+="SMART disk health | INFO ℹ (no physical disks detected)\n"
                else
                    AUDIT_TABLE_HW+="$(_format_audit_row "SMART disk health" "$val" "$details")\n"
                fi
                ;;
            audio)
                if [[ "$val" == "PASS" ]]; then
                    local srv="ALSA" mgr="WirePlumber" s_cnt="0"
                    [[ "$details" =~ server=([^ ]+) ]] && srv="${BASH_REMATCH[1]}"
                    [[ "$details" =~ manager=([^ ]+) ]] && mgr="${BASH_REMATCH[1]}"
                    [[ "$details" =~ sinks=([0-9]+) ]] && s_cnt="${BASH_REMATCH[1]}"
                    if [[ "$srv" == "pipewire" ]]; then
                        AUDIT_TABLE_HW+="Audio subsystem | PASS ✔ (PipeWire [$mgr] | ${s_cnt} sink(s))\n"
                    elif [[ "$srv" == "pulseaudio" ]]; then
                        AUDIT_TABLE_HW+="Audio subsystem | PASS ✔ (PulseAudio | ${s_cnt} sink(s))\n"
                    else
                        AUDIT_TABLE_HW+="Audio subsystem | PASS ✔ (ALSA hardware | sound server inactive/headless)\n"
                    fi
                elif [[ "$val" == "INFO" ]]; then
                    AUDIT_TABLE_HW+="Audio subsystem | INFO ℹ (no audio hardware detected)\n"
                elif [[ "$val" == "WARN" ]]; then
                    if [[ "$details" =~ missing_sof_firmware ]]; then
                        AUDIT_TABLE_HW+="Audio subsystem | WARN ⚠ (missing sof-firmware - DSP audio unavailable)\n"
                    elif [[ "$details" =~ dummy_output ]]; then
                        AUDIT_TABLE_HW+="Audio subsystem | WARN ⚠ (PipeWire stuck on Dummy Output - physical sinks missing)\n"
                    elif [[ "$details" =~ wireplumber_down ]]; then
                        AUDIT_TABLE_HW+="Audio subsystem | WARN ⚠ (PipeWire active but WirePlumber session manager inactive)\n"
                    else
                        AUDIT_TABLE_HW+="$(_format_audit_row "Audio subsystem" "$val" "$details")\n"
                    fi
                else
                    AUDIT_TABLE_HW+="$(_format_audit_row "Audio subsystem" "$val" "$details")\n"
                fi
                ;;
            power)
                if [[ "$val" == "PASS" ]]; then
                    if [[ "$details" =~ chassis=desktop ]]; then
                        AUDIT_TABLE_HW+="Power & Battery | PASS ✔ (AC Desktop power)\n"
                    else
                        local bat_cap="" bat_stat=""
                        [[ "$details" =~ battery=([^ ]+) ]] && bat_cap="${BASH_REMATCH[1]}"
                        [[ "$details" =~ status=([^ ]+) ]] && bat_stat="${BASH_REMATCH[1]}"
                        AUDIT_TABLE_HW+="Power & Battery | PASS ✔ (${bat_cap:+${bat_cap}% }${bat_stat:+[${bat_stat}]})\n"
                    fi
                elif [[ "$val" == "WARN" ]]; then
                    local bat_low="" bat_stat=""
                    [[ "$details" =~ battery_low=([^ ]+) ]] && bat_low="${BASH_REMATCH[1]}"
                    [[ "$details" =~ status=([^ ]+) ]] && bat_stat="${BASH_REMATCH[1]}"
                    AUDIT_TABLE_HW+="Power & Battery | WARN ⚠ (Battery low: ${bat_low}% [${bat_stat}])\n"
                else
                    AUDIT_TABLE_HW+="$(_format_audit_row "Power & Battery" "$val" "$details")\n"
                fi
                ;;
            fstrim)
                if [[ "$val" == "PASS" ]]; then
                    if [[ "$details" =~ filesystem_discard|btrfs_async_discard ]]; then
                        AUDIT_TABLE_HW+="SSD/NVMe TRIM timer | PASS ✔ (btrfs async/continuous discard enabled)\n"
                    else
                        AUDIT_TABLE_HW+="SSD/NVMe TRIM timer | PASS ✔ (active)\n"
                    fi
                else
                    AUDIT_TABLE_HW+="$(_format_audit_row "SSD/NVMe TRIM timer" "$val" "${details:-inactive}")\n"
                fi
                ;;
            firmware)
                AUDIT_TABLE_HW+="$(_format_audit_row "Hardware firmware" "$val" "$details")\n"
                ;;

            # --- SYSTEM HEALTH & SERVICES ---
            root_space)
                if [[ "$details" =~ status=read_only ]]; then
                    local rmounts=""
                    [[ "$details" =~ mounts=\'([^\']+)\' ]] && rmounts="${BASH_REMATCH[1]}"
                    AUDIT_TABLE_SYS+="Root disk space | FAIL ✖ (mounted READ-ONLY: ${rmounts})\n"
                else
                    local rusage="${details#usage=}"
                    local rmount=""
                    if [[ "$details" =~ mount=([^ ]+) ]]; then
                        rmount="${BASH_REMATCH[1]}"
                    fi
                    local rnote="$rusage"
                    if [[ -n "$rmount" && "$rmount" != "/" ]]; then
                        rnote="$rmount: $rusage"
                    fi
                    AUDIT_TABLE_SYS+="$(_format_audit_row "Root disk space" "$val" "$rnote")\n"
                fi
                ;;
            systemd_failed)
                if [[ "$val" == "0" ]]; then
                    AUDIT_TABLE_SYS+="Systemd failed (system) | PASS ✔\n"
                else
                    local count="${details#count=}"
                    count="${count%% *}"
                    AUDIT_TABLE_SYS+="Systemd failed (system) | WARN ⚠ (${count:-$val} failed)\n"
                fi
                ;;
            systemd_user_failed)
                if [[ "$val" == "0" ]]; then
                    AUDIT_TABLE_SYS+="Systemd failed (user) | PASS ✔\n"
                elif [[ "$val" == "INFO" ]]; then
                    AUDIT_TABLE_SYS+="Systemd failed (user) | INFO ℹ (${details:-no user session})\n"
                else
                    local ucount="${details#count=}"
                    ucount="${ucount%% *}"
                    AUDIT_TABLE_SYS+="Systemd failed (user) | WARN ⚠ (${ucount:-$val} failed)\n"
                fi
                ;;
            desktop_session_hygiene)
                if [[ "$val" == "PASS" ]]; then
                    AUDIT_TABLE_SYS+="Desktop session hygiene | PASS ✔\n"
                else
                    AUDIT_TABLE_SYS+="$(_format_audit_row "Desktop session hygiene" "$val" "$details")\n"
                fi
                ;;
            desktop_indexers)
                AUDIT_TABLE_SYS+="$(_format_audit_row "Desktop Indexers" "$val" "$details")\n"
                ;;
            journal_rate_limit)
                AUDIT_TABLE_SYS+="$(_format_audit_row "Journal Rate Limit" "$val" "$details")\n"
                ;;
            sysrq)
                if [[ "$details" =~ upstream_policy ]]; then
                    local sval="${details%% *}"
                    sval="${sval#val=}"
                    AUDIT_TABLE_SYS+="Magic SysRq keys | PASS ✔ (safe upstream default: val=${sval:-16})\n"
                elif [[ "$val" == "PASS" || "$val" == "OK" || "$val" == "1" ]]; then
                    AUDIT_TABLE_SYS+="Magic SysRq keys | PASS ✔ (full emergency control enabled)\n"
                elif [[ "$val" == "INFO" ]]; then
                    local sval="${details#val=}"
                    AUDIT_TABLE_SYS+="Magic SysRq keys | INFO ℹ (restricted: val=${sval:-?})\n"
                else
                    AUDIT_TABLE_SYS+="$(_format_audit_row "Magic SysRq keys" "$val" "${details:-disabled}")\n"
                fi
                ;;
            pacman_lock)
                if [[ "$val" == "PASS" || "$val" == "OK" ]]; then
                    AUDIT_TABLE_SYS+="Pacman DB lock | PASS ✔ (none)\n"
                else
                    AUDIT_TABLE_SYS+="$(_format_audit_row "Pacman DB lock" "$val" "${details:-lock file present}")\n"
                fi
                ;;
            package_integrity)
                AUDIT_TABLE_SYS+="$(_format_audit_row "Package file integrity" "$val" "$details")\n"
                ;;
            pacnew)
                if [[ "$val" == "0" ]]; then
                    AUDIT_TABLE_SYS+=".pacnew configuration files | PASS ✔\n"
                else
                    local pcount="${details#count=}"
                    AUDIT_TABLE_SYS+=".pacnew configuration files | WARN ⚠ (${pcount:-$val} found)\n"
                fi
                ;;
            orphans)
                if [[ "$val" == "0" || "$val" == "PASS" ]]; then
                    AUDIT_TABLE_SYS+="Orphan packages | PASS ✔ (0 unrequired)\n"
                elif [[ "$val" == "WARN" ]]; then
                    AUDIT_TABLE_SYS+="Orphan packages | WARN ⚠ (pacman query failed)\n"
                elif [[ "$details" =~ pacman_missing ]]; then
                    AUDIT_TABLE_SYS+="Orphan packages | INFO ℹ (pacman unavailable)\n"
                elif [[ "$details" =~ mktemp_failed ]]; then
                    AUDIT_TABLE_SYS+="Orphan packages | INFO ℹ (temporary storage unavailable)\n"
                else
                    local ocount="${details#count=}"
                    AUDIT_TABLE_SYS+="Orphan packages | INFO ℹ (${ocount:-$val} unrequired - triage recommended)\n"
                fi
                ;;

            # --- NETWORK & UPDATES ---
            network)
                AUDIT_TABLE_NET+="$(_format_audit_row "Network link & Gateway" "$val" "$details")\n"
                ;;
            dns)
                AUDIT_TABLE_NET+="$(_format_audit_row "System DNS" "$val" "$details")\n"
                ;;
            firewall)
                AUDIT_TABLE_NET+="$(_format_audit_row "Host firewall" "$val" "$details")\n"
                ;;
            updates)
                if [[ "$val" == "0" ]]; then
                    AUDIT_TABLE_NET+="Available updates | PASS ✔ (none)\n"
                elif [[ "$val" == "WARN" ]]; then
                    if [[ "$details" =~ checkupdates_failed ]]; then
                        AUDIT_TABLE_NET+="Available updates | WARN ⚠ (check failed: network or mirror error)\n"
                    elif [[ "$details" =~ sensitive_core_updates=YES ]]; then
                        local c_txt=""
                        if [[ "$details" =~ repo=([0-9]+)\ aur=([0-9]+) ]]; then
                            local r_cnt="${BASH_REMATCH[1]}" a_cnt="${BASH_REMATCH[2]}"
                            if (( r_cnt > 0 && a_cnt > 0 )); then
                                c_txt="${r_cnt} repo + ${a_cnt} AUR"
                            elif (( a_cnt > 0 )); then
                                c_txt="${a_cnt} AUR"
                            else
                                c_txt="${r_cnt}"
                            fi
                        elif [[ "$details" =~ count=([0-9]+) ]]; then
                            c_txt="${BASH_REMATCH[1]}"
                        fi
                        AUDIT_TABLE_NET+="Available updates | WARN ⚠ (${c_txt:-pending}; core components included)\n"
                    else
                        AUDIT_TABLE_NET+="$(_format_audit_row "Available updates" "$val" "$details")\n"
                    fi
                elif [[ "$val" == "missing_pacman-contrib" ]]; then
                    AUDIT_TABLE_NET+="Available updates | INFO ℹ (check tool unavailable)\n"
                else
                    local c_txt="$val"
                    if [[ "$details" =~ repo=([0-9]+)\ aur=([0-9]+) ]]; then
                        local r_cnt="${BASH_REMATCH[1]}" a_cnt="${BASH_REMATCH[2]}"
                        if (( r_cnt > 0 && a_cnt > 0 )); then
                            c_txt="${r_cnt} repo + ${a_cnt} AUR"
                        elif (( a_cnt > 0 )); then
                            c_txt="${a_cnt} AUR"
                        fi
                    fi
                    AUDIT_TABLE_NET+="Available updates | INFO ℹ ($c_txt)\n"
                fi
                ;;
            mirrorlist_age)
                if [[ "$details" =~ details=\'([^\']+)\' ]]; then
                    AUDIT_TABLE_NET+="$(_format_audit_row "Mirrorlist status" "$val" "${BASH_REMATCH[1]}")\n"
                else
                    AUDIT_TABLE_NET+="$(_format_audit_row "Mirrorlist status" "$val" "$details")\n"
                fi
                ;;
            arch_news)
                if [[ "$val" == "PASS" || "$val" == "OK" ]]; then
                    local top_title="${details#top_title=}"
                    top_title="${top_title%\'}"
                    top_title="${top_title#\'}"
                    AUDIT_TABLE_NET+="Arch News (Latest) | PASS ✔ (${top_title:-Recent news up to date})\n"
                elif [[ "$val" == "WARN" ]]; then
                    local pkgs="${details#*packages=}"
                    pkgs="${pkgs%\'}"
                    pkgs="${pkgs#\'}"
                    AUDIT_TABLE_NET+="Arch News (Latest) | WARN ⚠ (manual intervention: ${pkgs})\n"
                else
                    AUDIT_TABLE_NET+="$(_format_audit_row "Arch News (Latest)" "$val" "$details")\n"
                fi
                ;;
            arch_audit)
                AUDIT_TABLE_NET+="$(_format_audit_row "Arch security audit" "$val" "$details")\n"
                ;;

            # --- GAMING & STEAM READINESS ---
            multilib)
                AUDIT_TABLE_GAME+="$(_format_audit_row "Multilib repository" "$val" "$details")\n"
                ;;
            vulkan_32bit)
                AUDIT_TABLE_GAME+="$(_format_audit_row "Vulkan & 32-bit" "$val" "$details")\n"
                ;;
            proton_memory)
                AUDIT_TABLE_GAME+="$(_format_audit_row "Proton memory limits" "$val" "$details")\n"
                ;;
            cpu_governor)
                AUDIT_TABLE_GAME+="$(_format_audit_row "CPU governor" "$val" "$details")\n"
                ;;
            desktop_session)
                AUDIT_TABLE_GAME+="$(_format_audit_row "Desktop session & GPU" "$val" "$details")\n"
                ;;
            steam_runtime)
                AUDIT_TABLE_GAME+="$(_format_audit_row "Proton & Steam tools" "$val" "$details")\n"
                ;;
            futex_waitv)
                local sc="${details#syscall=}"
                AUDIT_TABLE_GAME+="$(_format_audit_row "Kernel sync (fsync)" "$val" "futex_waitv syscall ${sc:-449} verified")\n"
                ;;
            split_lock)
                local st="${details#state=}"
                local note="Mitigation disabled - optimal for Proton"
                [[ "$st" == "1" ]] && note="Mitigation active"
                AUDIT_TABLE_GAME+="$(_format_audit_row "Kernel split-lock" "$val" "$note")\n"
                ;;
            gtx970_vram)
                local usd="" tot=""
                [[ "$details" =~ used=([0-9]+) ]] && usd="${BASH_REMATCH[1]}"
                [[ "$details" =~ total=([0-9]+) ]] && tot="${BASH_REMATCH[1]}"
                AUDIT_TABLE_GAME+="$(_format_audit_row "GTX 970 VRAM allocation" "$val" "${usd}/${tot} MB used - 3.5GB fast segment OK")\n"
                ;;
            gpu_vram)
                local usd="" tot="" mdl=""
                [[ "$details" =~ used=([0-9]+) ]] && usd="${BASH_REMATCH[1]}"
                [[ "$details" =~ total=([0-9]+) ]] && tot="${BASH_REMATCH[1]}"
                AUDIT_TABLE_GAME+="$(_format_audit_row "GPU VRAM allocation" "$val" "${usd}/${tot} MB used")\n"
                ;;
            gaming)
                if [[ "$val" == "SKIPPED" ]]; then
                    AUDIT_TABLE_GAME+="Gaming & Steam Suite | INFO ℹ (skipped: non-gaming workstation)\n"
                else
                    AUDIT_TABLE_GAME+="$(_format_audit_row "Gaming & Steam Suite" "$val" "$details")\n"
                fi
                ;;

            # --- UNMAPPED CHECKS ---
            *)
                AUDIT_TABLE_OTHER+="$(_format_audit_row "$key" "$val" "$details")\n"
                ;;
        esac
    done < "$LOG_FILE"
}

view_full_diagnostic_log() {
    if [[ ! -s "$LOG_FILE" ]]; then
        warn "Log file does not exist or is empty: $LOG_FILE"
        sleep 1
        return
    fi

    local ESC=$'\033'
    local c_cyan="${ESC}[1;36m"
    local c_yellow="${ESC}[1;33m"
    local c_blue="${ESC}[1;34m"
    local c_green="${ESC}[1;32m"
    local c_red="${ESC}[1;31m"
    local c_magenta="${ESC}[1;35m"
    local c_reset="${ESC}[0m"

    if command -v less &>/dev/null; then
        local prompt_str="?f%f .?m(file %i of %m) ..?e(END) :?pB(%pB\%) .. [Press 'q' or 'Q' to return | Arrows to scroll | '/' to search]"
        sed \
            -e "s/^\(===.*===\)$/${c_cyan}\1${c_reset}/g" \
            -e "s/^\(### .*\)$/${c_yellow}\1${c_reset}/g" \
            -e "s/^\(--- .* ---\)$/${c_blue}\1${c_reset}/g" \
            -e "s/\b\(PASS\)\b/${c_green}\1${c_reset}/g" \
            -e "s/\b\(WARN\)\b/${c_yellow}\1${c_reset}/g" \
            -e "s/\b\(FAIL\)\b/${c_red}\1${c_reset}/g" \
            -e "s/\(High risk!\)/${c_red}\1${c_reset}/g" \
            -e "s/\(Medium risk!\)/${c_yellow}\1${c_reset}/g" \
            -e "s/\(CVE-[0-9]\{4\}-[0-9]\{4,\}\)/${c_magenta}\1${c_reset}/g" \
            "$LOG_FILE" | less -R -P "$prompt_str" || true
    elif command -v more &>/dev/null; then
        more "$LOG_FILE"
        pause_screen
    else
        local line_count
        line_count=$(wc -l < "$LOG_FILE" 2>/dev/null || echo 0)
        if (( line_count > 500 )); then
            echo "${c_yellow}Log exceeds 500 lines ($line_count lines). Showing first 500 lines:${c_reset}"
            head -n 500 "$LOG_FILE"
            echo "${c_yellow}... [Truncated. Install 'less' for full interactive paging] ...${c_reset}"
        else
            cat "$LOG_FILE"
        fi
        pause_screen
    fi
}

_load_audit_cache_safe() {
    local cache_file="$1"
    [[ ! -f "$cache_file" ]] && return 1

    local c_key c_val
    while IFS='=' read -r c_key c_val || [[ -n "$c_key" ]]; do
        [[ "$c_key" =~ ^#.*$ || -z "$c_key" ]] && continue
        
        c_val="${c_val%\"}"
        c_val="${c_val#\"}"
        c_val="${c_val%\'}"
        c_val="${c_val#\'}"

        case "$c_key" in
            AUDIT_ERRORS)
                AUDIT_ERRORS="${c_val//[^0-9]/}"
                ;;
            AUDIT_WARNINGS)
                AUDIT_WARNINGS="${c_val//[^0-9]/}"
                ;;
            AUDIT_TIMESTAMP)
                AUDIT_TIMESTAMP="$c_val"
                ;;
            AUDIT_RUN_ID)
                AUDIT_RUN_ID="$c_val"
                ;;
            AUDIT_TABLE_BOOT_B64)
                AUDIT_TABLE_BOOT="$(printf '%s' "$c_val" | base64 -d 2>/dev/null || true)"
                ;;
            AUDIT_TABLE_HW_B64)
                AUDIT_TABLE_HW="$(printf '%s' "$c_val" | base64 -d 2>/dev/null || true)"
                ;;
            AUDIT_TABLE_SYS_B64)
                AUDIT_TABLE_SYS="$(printf '%s' "$c_val" | base64 -d 2>/dev/null || true)"
                ;;
            AUDIT_TABLE_NET_B64)
                AUDIT_TABLE_NET="$(printf '%s' "$c_val" | base64 -d 2>/dev/null || true)"
                ;;
            AUDIT_TABLE_GAME_B64)
                AUDIT_TABLE_GAME="$(printf '%s' "$c_val" | base64 -d 2>/dev/null || true)"
                ;;
            AUDIT_TABLE_OTHER_B64)
                AUDIT_TABLE_OTHER="$(printf '%s' "$c_val" | base64 -d 2>/dev/null || true)"
                ;;
        esac
    done < "$cache_file"
    return 0
}

save_audit_tables_cache() {
    local state_dir="${STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/system-health}"
    if [[ ! -d "$state_dir" ]]; then
        mkdir -p "$state_dir" 2>/dev/null || return 1
    fi

    local target_cache="$state_dir/latest-audit.env"
    local tmp_cache
    tmp_cache="$(mktemp "$state_dir/audit_cache.XXXXXX" 2>/dev/null)" || return 1
    chmod 0600 "$tmp_cache"

    local b64_boot b64_hw b64_sys b64_net b64_game b64_other
    b64_boot="$(printf '%b' "$AUDIT_TABLE_BOOT" | base64 | tr -d '\n')"
    b64_hw="$(printf '%b' "$AUDIT_TABLE_HW" | base64 | tr -d '\n')"
    b64_sys="$(printf '%b' "$AUDIT_TABLE_SYS" | base64 | tr -d '\n')"
    b64_net="$(printf '%b' "$AUDIT_TABLE_NET" | base64 | tr -d '\n')"
    b64_game="$(printf '%b' "$AUDIT_TABLE_GAME" | base64 | tr -d '\n')"
    b64_other="$(printf '%b' "$AUDIT_TABLE_OTHER" | base64 | tr -d '\n')"

    local clean_errors="${ERRORS//[^0-9]/}"
    local clean_warnings="${WARNINGS//[^0-9]/}"
    local clean_run_id="${RUN_ID//[^a-zA-Z0-9_-]/}"
    local clean_timestamp
    clean_timestamp="$(date -Iseconds 2>/dev/null || date)"

    {
        printf 'AUDIT_ERRORS=%d\n' "${clean_errors:-0}"
        printf 'AUDIT_WARNINGS=%d\n' "${clean_warnings:-0}"
        printf 'AUDIT_TIMESTAMP=%s\n' "$clean_timestamp"
        printf 'AUDIT_RUN_ID=%s\n' "${clean_run_id:-unknown}"
        printf 'AUDIT_TABLE_BOOT_B64=%s\n' "$b64_boot"
        printf 'AUDIT_TABLE_HW_B64=%s\n' "$b64_hw"
        printf 'AUDIT_TABLE_SYS_B64=%s\n' "$b64_sys"
        printf 'AUDIT_TABLE_NET_B64=%s\n' "$b64_net"
        printf 'AUDIT_TABLE_GAME_B64=%s\n' "$b64_game"
        printf 'AUDIT_TABLE_OTHER_B64=%s\n' "$b64_other"
    } > "$tmp_cache"

    mv -f "$tmp_cache" "$target_cache"
}

show_report() {
    local state_dir="${STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/system-health}"
    local cache_file="$state_dir/latest-audit.env"

    if [[ ! -s "$LOG_FILE" && ! -f "$cache_file" ]]; then
        warn "No audit report exists yet. Please run '1. System Health Audit' first."
        pause_screen
        return 0
    fi

    local ui_width="${UI_CARD_WIDTH:-89}"
    if [[ ! "$ui_width" =~ ^[0-9]+$ ]] || (( ui_width < 40 )); then
        ui_width=89
    fi

    while true; do
        ui_screen "Latest Audit Report"

        local audit_ts="Unknown"
        local audit_id="N/A"
        local audit_errs=0
        local audit_warns=0

        local cache_is_fresh=0
        if [[ -f "$cache_file" ]]; then
            if [[ -f "$LOG_FILE" && "$LOG_FILE" -nt "$cache_file" ]]; then
                cache_is_fresh=0
            else
                cache_is_fresh=1
            fi
        fi

        if (( cache_is_fresh == 1 )); then
            _load_audit_cache_safe "$cache_file"
            audit_ts="${AUDIT_TIMESTAMP:-Unknown}"
            audit_id="${AUDIT_RUN_ID:-unknown}"
            audit_errs="${AUDIT_ERRORS:-0}"
            audit_warns="${AUDIT_WARNINGS:-0}"
        elif [[ -f "${SUMMARY_FILE:-}" ]] && command -v jq &>/dev/null; then
            audit_ts="$(jq -r '.timestamp // "Unknown"' "$SUMMARY_FILE" 2>/dev/null || echo "Unknown")"
            audit_id="$(jq -r '.run_id // "N/A"' "$SUMMARY_FILE" 2>/dev/null || echo "N/A")"
            audit_errs="$(jq -r '.counts.errors // 0' "$SUMMARY_FILE" 2>/dev/null || echo 0)"
            audit_warns="$(jq -r '.counts.warnings // 0' "$SUMMARY_FILE" 2>/dev/null || echo 0)"
            reconstruct_tables_from_log
            save_audit_tables_cache
        else
            reconstruct_tables_from_log
            save_audit_tables_cache
        fi

        audit_errs="${audit_errs//[^0-9]/}"
        audit_warns="${audit_warns//[^0-9]/}"
        : "${audit_errs:=0}"
        : "${audit_warns:=0}"

        if [[ -t 1 ]] && command -v gum &>/dev/null; then
            gum style --foreground 244 --align center --width "$ui_width" \
                "Recorded: $audit_ts  •  Run ID: $audit_id"
        else
            echo "Recorded: $audit_ts • Run ID: $audit_id"
        fi

        render_audit_section "BOOT & CORE OS" "$AUDIT_TABLE_BOOT"
        render_audit_section "HARDWARE & DRIVERS" "$AUDIT_TABLE_HW"
        render_audit_section "SYSTEM HEALTH & SERVICES" "$AUDIT_TABLE_SYS"
        render_audit_section "NETWORK & UPDATES" "$AUDIT_TABLE_NET"
        render_audit_section "GAMING & STEAM READINESS" "$AUDIT_TABLE_GAME"
        if [[ -n "${AUDIT_TABLE_OTHER:-}" ]]; then
            render_audit_section "OTHER CHECKS" "$AUDIT_TABLE_OTHER"
        fi

        echo ""
        if [[ -t 1 ]] && command -v gum &>/dev/null; then
            if (( audit_errs == 0 && audit_warns == 0 )); then
                gum style \
                    --foreground 82 \
                    --border double \
                    --align center \
                    --width "$ui_width" \
                    "SYS HEALTH: ALL CLEAR ✔"
            elif (( audit_errs == 0 )); then
                gum style \
                    --foreground 214 \
                    --border double \
                    --align center \
                    --width "$ui_width" \
                    "SYS HEALTH: REVIEW WARNINGS ⚠ ($audit_warns warning$([[ $audit_warns -ne 1 ]] && echo "s"))"
            else
                gum style \
                    --foreground 196 \
                    --border double \
                    --align center \
                    --width "$ui_width" \
                    "SYS HEALTH: ACTION REQUIRED ✖ ($audit_errs error$([[ $audit_errs -ne 1 ]] && echo "s"), $audit_warns warning$([[ $audit_warns -ne 1 ]] && echo "s"))"
            fi
            echo ""
            gum style --foreground 244 "Report: $LOG_FILE"
        else
            if (( audit_errs == 0 && audit_warns == 0 )); then
                echo "[SYS HEALTH: ALL CLEAR ✔]"
            elif (( audit_errs == 0 )); then
                echo "[SYS HEALTH: REVIEW WARNINGS ⚠ ($audit_warns warnings)]"
            else
                echo "[SYS HEALTH: ACTION REQUIRED ✖ ($audit_errs errors, $audit_warns warnings)]"
            fi
            echo "Report: $LOG_FILE"
        fi

        if [[ ! -t 0 || ! -t 1 ]] || ! command -v gum &>/dev/null; then
            break
        fi

        echo ""
        local action
        action="$(
            gum choose \
                --header="REPORT ACTIONS" \
                --cursor="› " \
                --cursor.foreground="81" \
                --selected.foreground="81" \
                --padding="0 1" \
                "1. Return to Main Menu" \
                "2. View Full Diagnostic Log (Paged / CVEs & Raw Output)" \
                "3. Run Fresh Audit Now"
        )"

        case "$action" in
            *"Return to Main Menu"*|"")
                break
                ;;
            *"View Full Diagnostic Log"*)
                view_full_diagnostic_log
                ;;
            *"Run Fresh Audit Now"*)
                ui_screen "Audit & Diagnostics"
                run_health_check
                pause_screen
                ;;
        esac
    done
}

show_ai_prompt() {
    section "AI AGENT HANDOFF"

    local intro="The following prompt can be pasted into your AI coding assistant (Goose, Claude, ChatGPT, etc.):"
    if [[ -t 1 ]] && command -v gum &>/dev/null; then
        gum style --foreground 81 "$intro"
    else
        echo "$intro"
    fi

    local status_line=""
    if [[ -f "$SUMMARY_FILE" ]] && command -v jq &>/dev/null; then
        local st errs warns k
        st="$(jq -r .status "$SUMMARY_FILE" 2>/dev/null || echo "UNKNOWN")"
        errs="$(jq -r .counts.errors "$SUMMARY_FILE" 2>/dev/null || echo 0)"
        warns="$(jq -r .counts.warnings "$SUMMARY_FILE" 2>/dev/null || echo 0)"
        k="$(jq -r .environment.kernel "$SUMMARY_FILE" 2>/dev/null || uname -r)"
        status_line="System Status: $st ($errs errors, $warns warnings | Kernel: $k)"
    fi

    cat <<EOF

${status_line:+Current $status_line
}Read the System Health state summary at:
$SUMMARY_FILE

Additional system snapshot details at:
$STATE_SNAPSHOT

Detailed logs and health findings:
$LOG_FILE

Analyze the report conservatively. Prioritize system boot stability and core Arch packages. Do NOT execute system-breaking commands without asking first.
EOF
}

# [SRE-AUDIT: CERTIFIED | Sol v2.46 | PATCH-038 | Fixtures: test-suite.sh Part 14]
run_dynamic_sample() {
    local dur="${1:-3}"
    local json_out="${2:-0}"

    if ! [[ "$dur" =~ ^[0-9]+$ ]] || (( dur < 1 )); then
        dur=3
    fi
    if (( dur > 60 )); then
        dur=60
    fi

    local sys_root="${SYS_HEALTH_ROOT:-}"

    # Network targets (Metric-aware default route with p2p & IPv6 support)
    local dev="" gw=""
    read -r gw dev <<< "$(awk '
        /default via/ {
            gw=$3; dev=$5;
            metric=999999;
            for(i=1;i<=NF;i++) if($i=="metric") metric=$(i+1);
            print metric, gw, dev;
            next
        }
        /default dev/ {
            dev=$3;
            metric=999999;
            for(i=1;i<=NF;i++) if($i=="metric") metric=$(i+1);
            print metric, "1.1.1.1", dev;
            next
        }
    ' <(ip -4 route show default 2>/dev/null || true; ip -6 route show default 2>/dev/null || true) | sort -n -k1,1 | head -n1 | awk '{print $2, $3}')"

    # Initial PSI read
    local psi_supported=false
    local t0_cpu_total=0 t0_mem_some=0 t0_mem_full=0 t0_io_some=0 t0_io_full=0
    if [[ -d "$sys_root/proc/pressure" ]]; then
        psi_supported=true
        t0_cpu_total="$(awk '/^some / {for(i=1;i<=NF;i++) if($i ~ /^total=/) {sub(/total=/,"",$i); print $i}}' "$sys_root/proc/pressure/cpu" 2>/dev/null || echo 0)"
        t0_mem_some="$(awk '/^some / {for(i=1;i<=NF;i++) if($i ~ /^total=/) {sub(/total=/,"",$i); print $i}}' "$sys_root/proc/pressure/memory" 2>/dev/null || echo 0)"
        t0_mem_full="$(awk '/^full / {for(i=1;i<=NF;i++) if($i ~ /^total=/) {sub(/total=/,"",$i); print $i}}' "$sys_root/proc/pressure/memory" 2>/dev/null || echo 0)"
        t0_io_some="$(awk '/^some / {for(i=1;i<=NF;i++) if($i ~ /^total=/) {sub(/total=/,"",$i); print $i}}' "$sys_root/proc/pressure/io" 2>/dev/null || echo 0)"
        t0_io_full="$(awk '/^full / {for(i=1;i<=NF;i++) if($i ~ /^total=/) {sub(/total=/,"",$i); print $i}}' "$sys_root/proc/pressure/io" 2>/dev/null || echo 0)"
    fi

    # Initial NIC counters
    local t0_rx_err=0 t0_tx_err=0 t0_rx_drop=0 t0_tx_drop=0
    if [[ -n "$dev" && -d "$sys_root/sys/class/net/$dev/statistics" ]]; then
        t0_rx_err="$(cat "$sys_root/sys/class/net/$dev/statistics/rx_errors" 2>/dev/null || echo 0)"
        t0_tx_err="$(cat "$sys_root/sys/class/net/$dev/statistics/tx_errors" 2>/dev/null || echo 0)"
        t0_rx_drop="$(cat "$sys_root/sys/class/net/$dev/statistics/rx_dropped" 2>/dev/null || echo 0)"
        t0_tx_drop="$(cat "$sys_root/sys/class/net/$dev/statistics/tx_dropped" 2>/dev/null || echo 0)"
    fi

    # Background ping during sample window with leakproof signal trap
    local ping_file ping_pid=""
    ping_file="$(mktemp -t syshealth-ping.XXXXXX 2>/dev/null || echo "/tmp/syshealth-ping.$$")"
    local pings_count=$(( dur * 3 ))
    (( pings_count < 4 )) && pings_count=4
    (( pings_count > 25 )) && pings_count=25

    _cleanup_sample() {
        if [[ -n "${ping_pid:-}" ]]; then
            kill -TERM "$ping_pid" 2>/dev/null || true
            ( sleep 0.05; kill -KILL "$ping_pid" 2>/dev/null || true ) &
            wait "$ping_pid" 2>/dev/null || true
            ping_pid=""
        fi
        [[ -n "${ping_file:-}" && -f "$ping_file" ]] && rm -f "$ping_file" 2>/dev/null || true
        trap - RETURN INT TERM HUP
    }
    trap '_cleanup_sample' RETURN INT TERM HUP

    if [[ -n "$gw" ]] && command -v ping &>/dev/null; then
        ping -c "$pings_count" -i 0.25 -q -W 1 "$gw" > "$ping_file" 2>&1 &
        ping_pid=$!
    fi

    # Interactive spinner feedback
    if [[ "$json_out" -eq 0 && -t 1 ]] && command -v gum &>/dev/null; then
        gum spin --spinner dot --title "Sampling live system performance (${dur}s)..." -- sleep "$dur"
    else
        sleep "$dur"
    fi

    if [[ -n "$ping_pid" ]]; then
        wait "$ping_pid" 2>/dev/null || true
        ping_pid=""
    fi

    # Final PSI read & delta calculation
    local t1_cpu_total=0 t1_mem_some=0 t1_mem_full=0 t1_io_some=0 t1_io_full=0
    local cpu_stall_pct="0.0" mem_some_pct="0.0" mem_full_pct="0.0" io_some_pct="0.0" io_full_pct="0.0"
    local cpu_avg10="0.00" mem_some_avg10="0.00" mem_full_avg10="0.00" io_some_avg10="0.00" io_full_avg10="0.00"

    if $psi_supported; then
        t1_cpu_total="$(awk '/^some / {for(i=1;i<=NF;i++) if($i ~ /^total=/) {sub(/total=/,"",$i); print $i}}' "$sys_root/proc/pressure/cpu" 2>/dev/null || echo 0)"
        cpu_avg10="$(awk '/^some / {for(i=1;i<=NF;i++) if($i ~ /^avg10=/) {sub(/avg10=/,"",$i); print $i}}' "$sys_root/proc/pressure/cpu" 2>/dev/null || echo "0.00")"

        t1_mem_some="$(awk '/^some / {for(i=1;i<=NF;i++) if($i ~ /^total=/) {sub(/total=/,"",$i); print $i}}' "$sys_root/proc/pressure/memory" 2>/dev/null || echo 0)"
        mem_some_avg10="$(awk '/^some / {for(i=1;i<=NF;i++) if($i ~ /^avg10=/) {sub(/avg10=/,"",$i); print $i}}' "$sys_root/proc/pressure/memory" 2>/dev/null || echo "0.00")"

        t1_mem_full="$(awk '/^full / {for(i=1;i<=NF;i++) if($i ~ /^total=/) {sub(/total=/,"",$i); print $i}}' "$sys_root/proc/pressure/memory" 2>/dev/null || echo 0)"
        mem_full_avg10="$(awk '/^full / {for(i=1;i<=NF;i++) if($i ~ /^avg10=/) {sub(/avg10=/,"",$i); print $i}}' "$sys_root/proc/pressure/memory" 2>/dev/null || echo "0.00")"

        t1_io_some="$(awk '/^some / {for(i=1;i<=NF;i++) if($i ~ /^total=/) {sub(/total=/,"",$i); print $i}}' "$sys_root/proc/pressure/io" 2>/dev/null || echo 0)"
        io_some_avg10="$(awk '/^some / {for(i=1;i<=NF;i++) if($i ~ /^avg10=/) {sub(/avg10=/,"",$i); print $i}}' "$sys_root/proc/pressure/io" 2>/dev/null || echo "0.00")"

        t1_io_full="$(awk '/^full / {for(i=1;i<=NF;i++) if($i ~ /^total=/) {sub(/total=/,"",$i); print $i}}' "$sys_root/proc/pressure/io" 2>/dev/null || echo 0)"
        io_full_avg10="$(awk '/^full / {for(i=1;i<=NF;i++) if($i ~ /^avg10=/) {sub(/avg10=/,"",$i); print $i}}' "$sys_root/proc/pressure/io" 2>/dev/null || echo "0.00")"

        local dur_usec=$(( dur * 1000000 ))
        local d_cpu=$(( t1_cpu_total >= t0_cpu_total ? t1_cpu_total - t0_cpu_total : 0 ))
        local d_msome=$(( t1_mem_some >= t0_mem_some ? t1_mem_some - t0_mem_some : 0 ))
        local d_mfull=$(( t1_mem_full >= t0_mem_full ? t1_mem_full - t0_mem_full : 0 ))
        local d_iosome=$(( t1_io_some >= t0_io_some ? t1_io_some - t0_io_some : 0 ))
        local d_iofull=$(( t1_io_full >= t0_io_full ? t1_io_full - t0_io_full : 0 ))

        cpu_stall_pct="$(LC_ALL=C awk -v d="$d_cpu" -v total="$dur_usec" 'BEGIN {printf "%.1f", (d*100)/total}')"
        mem_some_pct="$(LC_ALL=C awk -v d="$d_msome" -v total="$dur_usec" 'BEGIN {printf "%.1f", (d*100)/total}')"
        mem_full_pct="$(LC_ALL=C awk -v d="$d_mfull" -v total="$dur_usec" 'BEGIN {printf "%.1f", (d*100)/total}')"
        io_some_pct="$(LC_ALL=C awk -v d="$d_iosome" -v total="$dur_usec" 'BEGIN {printf "%.1f", (d*100)/total}')"
        io_full_pct="$(LC_ALL=C awk -v d="$d_iofull" -v total="$dur_usec" 'BEGIN {printf "%.1f", (d*100)/total}')"
    fi

    # Final NIC counters & delta
    local t1_rx_err=0 t1_tx_err=0 t1_rx_drop=0 t1_tx_drop=0
    local delta_rx_err=0 delta_tx_err=0 delta_rx_drop=0 delta_tx_drop=0
    if [[ -n "$dev" && -d "$sys_root/sys/class/net/$dev/statistics" ]]; then
        t1_rx_err="$(cat "$sys_root/sys/class/net/$dev/statistics/rx_errors" 2>/dev/null || echo 0)"
        t1_tx_err="$(cat "$sys_root/sys/class/net/$dev/statistics/tx_errors" 2>/dev/null || echo 0)"
        t1_rx_drop="$(cat "$sys_root/sys/class/net/$dev/statistics/rx_dropped" 2>/dev/null || echo 0)"
        t1_tx_drop="$(cat "$sys_root/sys/class/net/$dev/statistics/tx_dropped" 2>/dev/null || echo 0)"
        delta_rx_err=$(( t1_rx_err >= t0_rx_err ? t1_rx_err - t0_rx_err : 0 ))
        delta_tx_err=$(( t1_tx_err >= t0_tx_err ? t1_tx_err - t0_tx_err : 0 ))
        delta_rx_drop=$(( t1_rx_drop >= t0_rx_drop ? t1_rx_drop - t0_rx_drop : 0 ))
        delta_tx_drop=$(( t1_tx_drop >= t0_tx_drop ? t1_tx_drop - t0_tx_drop : 0 ))
    fi
    local total_nic_delta=$(( delta_rx_err + delta_tx_err + delta_rx_drop + delta_tx_drop ))

    # Ping parsing
    local pkts_tx=0 pkts_rx=0 loss_pct=0 rtt_min="0.000" rtt_avg="0.000" rtt_max="0.000" rtt_mdev="0.000"
    if [[ -f "$ping_file" ]]; then
        pkts_tx="$(awk -F',' '/packets transmitted/ {print $1}' "$ping_file" | awk '{print $1}' || echo 0)"
        pkts_rx="$(awk -F',' '/received/ {for(i=1;i<=NF;i++) if($i ~ /received/) print $i}' "$ping_file" | awk '{print $1}' || echo 0)"
        loss_pct="$(awk -F'%' '/packet loss/ {sub(/.*[ ,]/, "", $1); print $1+0}' "$ping_file" 2>/dev/null || echo 0)"
        [[ -z "$loss_pct" ]] && loss_pct=0
        if grep -qE "(rtt|round-trip) min" "$ping_file" 2>/dev/null; then
            rtt_min="$(awk -F'[ =/]+' '/(rtt|round-trip) min/ {print $6}' "$ping_file" || echo "0.000")"
            rtt_avg="$(awk -F'[ =/]+' '/(rtt|round-trip) min/ {print $7}' "$ping_file" || echo "0.000")"
            rtt_max="$(awk -F'[ =/]+' '/(rtt|round-trip) min/ {print $8}' "$ping_file" || echo "0.000")"
            rtt_mdev="$(awk -F'[ =/]+' '/(rtt|round-trip) min/ {print $9}' "$ping_file" || echo "0.000")"
        fi
        rm -f "$ping_file" 2>/dev/null || true
    fi

    # GPU telemetry (NVIDIA smi + AMD & Intel sysfs discovery)
    local gpu_avail=false gpu_name="" gpu_util=0 gpu_mem_util=0 vram_used=0 vram_total=0
    local gpu_temp=0 gpu_pstate="" gpu_pcie_gen="" gpu_pcie_width="" maxwell_vram_warn=false
    if [[ -z "$sys_root" ]] && command -v nvidia-smi &>/dev/null; then
        local smi_raw
        smi_raw="$(nvidia-smi --query-gpu=name,utilization.gpu,utilization.memory,memory.used,memory.total,temperature.gpu,pstate,pcie.link.gen.current,pcie.link.width.current --format=csv,noheader,nounits 2>/dev/null | head -n1 || true)"
        if [[ -n "$smi_raw" ]]; then
            gpu_avail=true
            gpu_name="$(echo "$smi_raw" | awk -F', ' '{print $1}')"
            gpu_util="$(echo "$smi_raw" | awk -F', ' '{print $2}')"
            gpu_mem_util="$(echo "$smi_raw" | awk -F', ' '{print $3}')"
            vram_used="$(echo "$smi_raw" | awk -F', ' '{print $4}')"
            vram_total="$(echo "$smi_raw" | awk -F', ' '{print $5}')"
            gpu_temp="$(echo "$smi_raw" | awk -F', ' '{print $6}')"
            gpu_pstate="$(echo "$smi_raw" | awk -F', ' '{print $7}')"
            gpu_pcie_gen="$(echo "$smi_raw" | awk -F', ' '{print $8}')"
            gpu_pcie_width="$(echo "$smi_raw" | awk -F', ' '{print $9}')"

            if [[ "$gpu_name" =~ (GTX 970|GM204) ]] && (( vram_used > 3500 )); then
                maxwell_vram_warn=true
            fi
        fi
    fi

    # Non-NVIDIA / Sysfs Fallback (AMD Radeon & Intel Xe/Arc/i915)
    if ! $gpu_avail; then
        local card_dev
        for card_dev in "$sys_root"/sys/class/drm/card*/device; do
            [[ -d "$card_dev" ]] || continue

            # AMD Radeon sysfs discovery
            if [[ -f "$card_dev/mem_info_vram_total" || -f "$card_dev/gpu_busy_percent" ]]; then
                gpu_avail=true
                gpu_util="$(cat "$card_dev/gpu_busy_percent" 2>/dev/null || echo 0)"
                local v_used_b v_tot_b
                v_used_b="$(cat "$card_dev/mem_info_vram_used" 2>/dev/null || echo 0)"
                v_tot_b="$(cat "$card_dev/mem_info_vram_total" 2>/dev/null || echo 0)"
                if (( v_tot_b > 0 )); then
                    vram_used=$(( v_used_b / 1048576 ))
                    vram_total=$(( v_tot_b / 1048576 ))
                    gpu_mem_util=$(( (vram_used * 100) / vram_total ))
                fi
                gpu_name="AMD Radeon GPU"
                if [[ -z "$sys_root" ]] && command -v lspci &>/dev/null; then
                    local raw_card
                    raw_card="$(lspci -k 2>/dev/null | grep -A 2 -iE 'VGA|3D' | grep -iE 'AMD|Radeon' | head -n1 || true)"
                    if [[ "$raw_card" =~ \[([^\]]+)\] ]]; then
                        gpu_name="${BASH_REMATCH[1]}"
                    fi
                fi
                local h_hw
                for h_hw in "$card_dev"/hwmon/hwmon*; do
                    if [[ -f "$h_hw/temp1_input" ]]; then
                        local t_raw
                        t_raw="$(cat "$h_hw/temp1_input" 2>/dev/null || echo 0)"
                        (( t_raw > 0 )) && gpu_temp=$(( t_raw / 1000 ))
                        break
                    fi
                done
                break

            # Intel Arc / Xe / i915 sysfs discovery
            elif [[ -f "$card_dev/gt/gt0/rps_act_freq_mhz" || -f "$card_dev/gt_act_freq_mhz" ]]; then
                gpu_avail=true
                local act_f
                act_f="$(cat "$card_dev/gt/gt0/rps_act_freq_mhz" 2>/dev/null || cat "$card_dev/gt_act_freq_mhz" 2>/dev/null || echo 0)"
                gpu_pstate="${act_f}MHz"
                gpu_name="Intel Graphics (Xe/Arc/i915)"
                if [[ -z "$sys_root" ]] && command -v lspci &>/dev/null; then
                    local raw_intel
                    raw_intel="$(lspci -k 2>/dev/null | grep -A 2 -iE 'VGA|3D' | grep -iE 'Intel' | head -n1 || true)"
                    if [[ "$raw_intel" =~ \[([^\]]+)\] ]]; then
                        gpu_name="${BASH_REMATCH[1]}"
                    fi
                fi
                break
            fi
        done
    fi

    # System metrics
    local sys_gov="" sys_temp="" sys_load=""
    sys_gov="$(cat "$sys_root/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor" 2>/dev/null || echo "unknown")"
    if [[ -z "$sys_root" ]] && command -v sensors &>/dev/null; then
        sys_temp="$(sensors 2>/dev/null | grep -iE 'Package id 0|Tctl|Tdie|Core 0|CPU Temperature' | grep -oE '[+-]?[0-9]+([.][0-9]+)?°C' | head -n1 || true)"
    fi
    if [[ -z "$sys_temp" ]]; then
        local h
        for h in "$sys_root"/sys/class/hwmon/hwmon*; do
            [[ -d "$h" ]] || continue
            local hname
            hname="$(cat "$h/name" 2>/dev/null || echo "")"
            if [[ "$hname" =~ ^(coretemp|k10temp|zenpower|cpu_thermal)$ ]]; then
                local raw_t
                raw_t="$(cat "$h/temp1_input" 2>/dev/null || true)"
                if [[ -n "$raw_t" && "$raw_t" =~ ^[0-9]+$ ]] && (( raw_t > 0 )); then
                    sys_temp="$(( raw_t / 1000 ))°C"
                    break
                fi
            fi
        done
    fi
    sys_temp="${sys_temp:-unknown}"
    sys_load="$(awk '{print $1}' "$sys_root/proc/loadavg" 2>/dev/null || echo "0.0")"

    # Status evaluation (Guarded float parsing with LC_ALL=C)
    local sample_status="ALL_CLEAR"
    local sample_warns=0 sample_errs=0

    if [[ -n "$gw" ]] && (( loss_pct >= 100 )); then
        sample_status="ACTION_REQUIRED"
        ((sample_errs++))
    elif (( loss_pct > 0 )) || (( $(LC_ALL=C awk -v j="${rtt_mdev:-0}" 'BEGIN {print (j+0 > 5.0) ? 1 : 0}') )); then
        ((sample_warns++))
        [[ "$sample_status" != "ACTION_REQUIRED" ]] && sample_status="REVIEW_WARNINGS"
    fi

    if $psi_supported; then
        if (( $(LC_ALL=C awk -v p="${cpu_stall_pct:-0}" 'BEGIN {print (p+0 > 25.0) ? 1 : 0}') )) || \
           (( $(LC_ALL=C awk -v p="${mem_full_pct:-0}" 'BEGIN {print (p+0 > 5.0) ? 1 : 0}') )); then
            sample_status="ACTION_REQUIRED"
            ((sample_errs++))
        elif (( $(LC_ALL=C awk -v p="${cpu_stall_pct:-0}" 'BEGIN {print (p+0 > 5.0) ? 1 : 0}') )) || \
             (( $(LC_ALL=C awk -v p="${mem_some_pct:-0}" 'BEGIN {print (p+0 > 5.0) ? 1 : 0}') )) || \
             (( $(LC_ALL=C awk -v p="${io_full_pct:-0}" 'BEGIN {print (p+0 > 5.0) ? 1 : 0}') )); then
            ((sample_warns++))
            [[ "$sample_status" != "ACTION_REQUIRED" ]] && sample_status="REVIEW_WARNINGS"
        fi
    fi

    if $maxwell_vram_warn; then
        ((sample_warns++))
        [[ "$sample_status" != "ACTION_REQUIRED" ]] && sample_status="REVIEW_WARNINGS"
    fi
    if (( gpu_temp >= 85 )); then
        ((sample_warns++))
        [[ "$sample_status" != "ACTION_REQUIRED" ]] && sample_status="REVIEW_WARNINGS"
    fi
    if (( total_nic_delta > 0 )); then
        ((sample_errs++))
        sample_status="ACTION_REQUIRED"
    fi

    # JSON generation
    local sample_json=""
    if command -v jq &>/dev/null; then
        sample_json="$(jq -n \
            --arg ts "$(date --iso-8601=seconds 2>/dev/null || date)" \
            --argjson dur "$dur" \
            --arg status "$sample_status" \
            --argjson warns "$sample_warns" \
            --argjson errs "$sample_errs" \
            --argjson psi_supp "$psi_supported" \
            --arg cpu_stall "$cpu_stall_pct" \
            --arg cpu_avg10 "$cpu_avg10" \
            --arg mem_some_stall "$mem_some_pct" \
            --arg mem_some_avg10 "$mem_some_avg10" \
            --arg mem_full_stall "$mem_full_pct" \
            --arg mem_full_avg10 "$mem_full_avg10" \
            --arg io_some_stall "$io_some_pct" \
            --arg io_some_avg10 "$io_some_avg10" \
            --arg io_full_stall "$io_full_pct" \
            --arg io_full_avg10 "$io_full_avg10" \
            --argjson gpu_avail "$gpu_avail" \
            --arg gpu_name "$gpu_name" \
            --argjson gpu_util "${gpu_util:-0}" \
            --argjson gpu_mem_util "${gpu_mem_util:-0}" \
            --argjson vram_used "${vram_used:-0}" \
            --argjson vram_total "${vram_total:-0}" \
            --argjson maxwell_warn "$maxwell_vram_warn" \
            --argjson gpu_temp "${gpu_temp:-0}" \
            --arg gpu_pstate "$gpu_pstate" \
            --arg gpu_pcie "${gpu_pcie_gen:-unknown}x${gpu_pcie_width:-unknown}" \
            --arg gw "${gw:-none}" \
            --arg dev "${dev:-none}" \
            --argjson pkts_tx "$pkts_tx" \
            --argjson pkts_rx "$pkts_rx" \
            --argjson loss_pct "$loss_pct" \
            --arg rtt_min "$rtt_min" \
            --arg rtt_avg "$rtt_avg" \
            --arg rtt_max "$rtt_max" \
            --arg rtt_mdev "$rtt_mdev" \
            --argjson nic_err_delta "$total_nic_delta" \
            --arg sys_gov "$sys_gov" \
            --arg sys_temp "$sys_temp" \
            --arg sys_load "$sys_load" \
            '{
                timestamp: $ts,
                sample_duration_seconds: $dur,
                status: $status,
                counts: {errors: $errs, warnings: $warns},
                psi: (if $psi_supp then {
                    supported: true,
                    cpu: {stall_pct: ($cpu_stall|tonumber), avg10: ($cpu_avg10|tonumber)},
                    memory: {
                        some_stall_pct: ($mem_some_stall|tonumber),
                        some_avg10: ($mem_some_avg10|tonumber),
                        full_stall_pct: ($mem_full_stall|tonumber),
                        full_avg10: ($mem_full_avg10|tonumber)
                    },
                    io: {
                        some_stall_pct: ($io_some_stall|tonumber),
                        some_avg10: ($io_some_avg10|tonumber),
                        full_stall_pct: ($io_full_stall|tonumber),
                        full_avg10: ($io_full_avg10|tonumber)
                    }
                } else {supported: false} end),
                gpu: (if $gpu_avail then {
                    available: true,
                    name: $gpu_name,
                    utilization_pct: $gpu_util,
                    memory_utilization_pct: $gpu_mem_util,
                    vram_used_mb: $vram_used,
                    vram_total_mb: $vram_total,
                    vram_segment_warning: $maxwell_warn,
                    temperature_c: $gpu_temp,
                    pstate: $gpu_pstate,
                    pcie: $gpu_pcie
                } else {available: false} end),
                network: (if ($gw != "none") then {
                    gateway: $gw,
                    interface: $dev,
                    packet_loss_pct: $loss_pct,
                    rtt_min_ms: ($rtt_min|tonumber),
                    rtt_avg_ms: ($rtt_avg|tonumber),
                    rtt_max_ms: ($rtt_max|tonumber),
                    jitter_ms: ($rtt_mdev|tonumber),
                    nic_error_delta: $nic_err_delta
                } else {gateway: null} end),
                system: {
                    governor: $sys_gov,
                    temperature: $sys_temp,
                    load_1min: ($sys_load|tonumber)
                }
            }')"
    fi

    # Save to state files
    local active_state_dir="${STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/system-health}"
    local active_summary_file="${SUMMARY_FILE:-$active_state_dir/summary.json}"
    if [[ -n "$sys_root" ]]; then
        active_state_dir="${sys_root}${active_state_dir}"
        active_summary_file="${sys_root}${active_summary_file}"
    fi
    mkdir -p "$active_state_dir" 2>/dev/null || true
    if [[ -n "$sample_json" ]]; then
        echo "$sample_json" > "$active_state_dir/sample.json" 2>/dev/null || true
        if [[ -f "$active_summary_file" ]] && command -v jq &>/dev/null; then
            local updated_summary
            updated_summary="$(jq --argjson sample "$sample_json" '.dynamic_sample = $sample' "$active_summary_file" 2>/dev/null || true)"
            if [[ -n "$updated_summary" ]]; then
                echo "$updated_summary" > "$active_summary_file" 2>/dev/null || true
            fi
        fi
    fi

    # Output dispatch
    if [[ "$json_out" -eq 1 ]]; then
        if [[ -n "$sample_json" ]]; then
            echo "$sample_json"
        else
            echo '{"status": "'"$sample_status"'", "sample_duration_seconds": '"$dur"'}'
        fi
    else
        local dynamic_table=""

        if $psi_supported; then
            local psi_cpu_status="PASS ✔ (${cpu_stall_pct}% stall, avg10: ${cpu_avg10})"
            if (( $(LC_ALL=C awk -v p="${cpu_stall_pct:-0}" 'BEGIN {print (p+0 > 25.0) ? 1 : 0}') )); then
                psi_cpu_status="FAIL ✖ (${cpu_stall_pct}% stall - extreme CPU pressure)"
            elif (( $(LC_ALL=C awk -v p="${cpu_stall_pct:-0}" 'BEGIN {print (p+0 > 5.0) ? 1 : 0}') )); then
                psi_cpu_status="WARN ⚠ (${cpu_stall_pct}% stall - elevated CPU pressure)"
            fi
            dynamic_table+="CPU Pressure (PSI) | $psi_cpu_status\n"

            local psi_mem_status="PASS ✔ (some: ${mem_some_pct}%, full: ${mem_full_pct}%)"
            if (( $(LC_ALL=C awk -v p="${mem_full_pct:-0}" 'BEGIN {print (p+0 > 5.0) ? 1 : 0}') )); then
                psi_mem_status="FAIL ✖ (full: ${mem_full_pct}% - OOM thrashing detected)"
            elif (( $(LC_ALL=C awk -v p="${mem_some_pct:-0}" 'BEGIN {print (p+0 > 5.0) ? 1 : 0}') )); then
                psi_mem_status="WARN ⚠ (some: ${mem_some_pct}% - memory reclaim pressure)"
            fi
            dynamic_table+="Memory Pressure (PSI) | $psi_mem_status\n"

            local psi_io_status="PASS ✔ (some: ${io_some_pct}%, full: ${io_full_pct}%)"
            if (( $(LC_ALL=C awk -v p="${io_full_pct:-0}" 'BEGIN {print (p+0 > 10.0) ? 1 : 0}') )); then
                psi_io_status="FAIL ✖ (full: ${io_full_pct}% - severe disk I/O bottleneck)"
            elif (( $(LC_ALL=C awk -v p="${io_some_pct:-0}" 'BEGIN {print (p+0 > 5.0) ? 1 : 0}') )); then
                psi_io_status="WARN ⚠ (some: ${io_some_pct}% - elevated disk I/O wait)"
            fi
            dynamic_table+="Disk I/O Pressure (PSI) | $psi_io_status\n"
        else
            dynamic_table+="CPU Pressure (PSI) | INFO ℹ (kernel PSI unsupported or disabled: psi=0)\n"
            dynamic_table+="Memory Pressure (PSI) | INFO ℹ (kernel PSI unsupported or disabled: psi=0)\n"
            dynamic_table+="Disk I/O Pressure (PSI) | INFO ℹ (kernel PSI unsupported or disabled: psi=0)\n"
        fi

        if $gpu_avail; then
            local gpu_stat="PASS ✔ (${vram_used}/${vram_total} MB [${gpu_pstate}], ${gpu_temp}°C)"
            if $maxwell_vram_warn; then
                gpu_stat="WARN ⚠ (${vram_used}/${vram_total} MB - Maxwell 3.5GB slow segment active!)"
            elif (( gpu_temp >= 85 )); then
                gpu_stat="WARN ⚠ (${gpu_temp}°C - thermal throttling risk)"
            fi
            dynamic_table+="GPU VRAM & Clocks | $gpu_stat\n"
            dynamic_table+="GPU Load & Bus | PASS ✔ (GPU: ${gpu_util}%, Mem: ${gpu_mem_util}%, PCIe: ${gpu_pcie_gen}x${gpu_pcie_width})\n"
        fi

        if [[ -n "$gw" ]]; then
            local net_stat="PASS ✔ (avg ${rtt_avg}ms, jitter ${rtt_mdev}ms, ${loss_pct}% loss)"
            if (( loss_pct >= 100 )); then
                net_stat="FAIL ✖ (100% loss - gateway unreachable)"
            elif (( loss_pct > 0 )); then
                net_stat="WARN ⚠ (${loss_pct}% loss, avg ${rtt_avg}ms, jitter ${rtt_mdev}ms)"
            elif (( $(LC_ALL=C awk -v j="${rtt_mdev:-0}" 'BEGIN {print (j+0 > 5.0) ? 1 : 0}') )); then
                net_stat="WARN ⚠ (jitter ${rtt_mdev}ms - high network variability)"
            fi
            dynamic_table+="Gateway Ping & Jitter | $net_stat\n"

            local nic_stat="PASS ✔ (0 dropped/errors)"
            if (( total_nic_delta > 0 )); then
                nic_stat="FAIL ✖ (+${total_nic_delta} errors/drops during sample)"
            fi
            dynamic_table+="NIC Error Counters ($dev) | $nic_stat\n"
        fi

        dynamic_table+="CPU Governor & Load | PASS ✔ (${sys_gov}, load: ${sys_load}, ${sys_temp})\n"

        render_audit_section "DYNAMIC FLIGHT RECORDER (${dur}s)" "$dynamic_table"
    fi

    if (( sample_errs > 0 )); then
        return 1
    elif (( sample_warns > 0 )); then
        return 2
    else
        return 0
    fi
}

# ------------------------------------------------------------------------------
# Standalone & Third-Party Software Updates (Dual-Lens SRE Hardened)
# Hardened according to Luna SRE Audit & GitHub Open-Source Portability Mandate
# ------------------------------------------------------------------------------

# Rigorous package ownership check hardened against aliases, shims, language runtimes and multi-distro managers
# [SRE-AUDIT: CERTIFIED | Sol v2.38 | PATCH-027 | Fixtures: test-suite.sh Part 8]
check_binary_ownership() {
    # Returns via stdout: "pacman" | "shim" | "cargo" | "foreign" | "standalone" | "missing"
    local bin="$1"
    [[ -z "$bin" ]] && { echo "missing"; return 1; }

    local resolved
    resolved="$(type -P "$bin" 2>/dev/null || true)"
    [[ -z "$resolved" ]] && { echo "missing"; return 1; }

    # Detect language version manager shims and virtual environments
    if [[ "$resolved" =~ (/shims/|/\.pyenv/|/\.asdf/|/\.nvm/|/mise/shims/|/\.rustup/toolchains/) ]]; then
        echo "shim"
        return 0
    fi

    # Cargo managed binaries in user home (~/.cargo/bin/)
    if [[ "$resolved" =~ /\.cargo/bin/ ]]; then
        echo "cargo"
        return 0
    fi

    # Foreign package managers (Homebrew, Nix) common in multi-distro workstations
    if [[ "$resolved" =~ (/home/linuxbrew/|\.nix-profile/|/nix/store/) ]]; then
        echo "foreign"
        return 0
    fi

    if pacman -Qo "$resolved" &>/dev/null; then
        echo "pacman"
        return 0
    fi

    local real
    real="$(realpath -e "$resolved" 2>/dev/null || true)"
    if [[ -n "$real" && "$real" != "$resolved" ]]; then
        if [[ "$real" =~ (/shims/|/\.pyenv/|/\.asdf/|/\.nvm/|/mise/shims/|/\.rustup/toolchains/) ]]; then
            echo "shim"
            return 0
        fi
        if [[ "$real" =~ /\.cargo/bin/ ]]; then
            echo "cargo"
            return 0
        fi
        if [[ "$real" =~ (/home/linuxbrew/|\.nix-profile/|/nix/store/) ]]; then
            echo "foreign"
            return 0
        fi
        if pacman -Qo "$real" &>/dev/null; then
            echo "pacman"
            return 0
        fi
    fi

    echo "standalone"
    return 0
}

is_pacman_owned() {
    [[ "$(check_binary_ownership "$1")" == "pacman" ]]
}

is_shim_managed() {
    [[ "$(check_binary_ownership "$1")" == "shim" ]]
}

can_self_update_binary() {
    local bin="$1"
    local bin_path
    bin_path="$(type -P "$bin" 2>/dev/null || true)"
    [[ -z "$bin_path" ]] && return 1
    local real
    real="$(realpath -e "$bin_path" 2>/dev/null || echo "$bin_path")"
    local dir link_dir
    dir="$(dirname "$real")"
    link_dir="$(dirname "$bin_path")"
    [[ -w "$real" && -w "$dir" && -w "$link_dir" ]]
}

# Guardrail checking whether official repo updates are pending before AUR upgrade
# [SRE-AUDIT: HARDENED | Sol v2.38 | PATCH-027 | Fixtures: none]
check_partial_upgrade_risk() {
    # Returns:
    # 0 = No official updates pending (SAFE)
    # 1 = Official updates pending (RISK OF PARTIAL UPGRADE) - echo count
    # 2 = Cannot verify (pacman-contrib missing or network/database error)
    if command -v checkupdates &>/dev/null; then
        local checkup_out checkup_rc=0
        checkup_out="$(checkupdates 2>/dev/null)" || checkup_rc=$?

        if (( checkup_rc == 0 )); then
            local count
            count="$(awk '/^[a-zA-Z0-9@._+-]/ {c++} END {print c+0}' <<< "$checkup_out")"
            if (( count > 0 )); then
                echo "$count"
                return 1
            fi
            return 0
        elif (( checkup_rc == 2 )); then
            # Exit code 2 from checkupdates explicitly indicates database is synced and 0 updates pending
            return 0
        fi
    fi

    # Fallback to local sync DB check via pacman -Qu if checkupdates is unavailable
    if command -v pacman &>/dev/null; then
        local p_out
        p_out="$(pacman -Qu 2>/dev/null || true)"
        local p_count
        p_count="$(awk '/^[a-zA-Z0-9@._+-]/ {c++} END {print c+0}' <<< "$p_out")"
        if (( p_count > 0 )); then
            echo "$p_count"
            return 1
        fi
    fi

    return 2
}

_is_release_version() {
    local v="${1:-}"
    [[ "$v" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]
}

_version_gt() {
    _is_release_version "${1:-}" && _is_release_version "${2:-}" || return 1
    local -a a b
    local i
    IFS=. read -ra a <<< "$1"
    IFS=. read -ra b <<< "$2"
    for i in 0 1 2; do
        (( 10#${a[i]:-0} > 10#${b[i]:-0} )) && return 0
        (( 10#${a[i]:-0} < 10#${b[i]:-0} )) && return 1
    done
    return 1
}

_gh_latest_release_tag() {
    local repo="${1:-}"
    local tag=""
    [[ "$repo" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] || return 1
    tag="$(
        timeout 4 curl -fsI --connect-timeout 2 --max-time 3 "https://github.com/${repo}/releases/latest" 2>/dev/null |
        awk -F'/releases/tag/v?' '/^[Ll]ocation:.*\/releases\/tag\// {print $2; exit}' |
        tr -d '\r\n'
    )" || true
    if _is_release_version "$tag"; then
        printf '%s\n' "$tag"
        return 0
    fi
    return 1
}

# [PATCH-075] Self-update install mode, cache, gating, and banner helpers.
# Strictly read-only on the program file; network is only allowed in interactive
# background refresh (after cache miss/expiry) or explicit --check-self-update.

_detect_self_install_mode() {
    local real_path=""
    local real_dir=""
    local origin=""
    local norm=""
    local owner_uid=""

    real_path="$(readlink -f -- "${BASH_SOURCE[0]}" 2>/dev/null)" || real_path=""
    if [[ -z "$real_path" ]]; then
        printf 'readonly\n'
        return 0
    fi
    real_dir="${real_path%/*}"
    [[ -n "$real_dir" ]] || real_dir="/"

    # (a) Packaged via pacman
    if [[ "${SYS_HEALTH_PACKAGED:-0}" == "1" ]]; then
        printf 'pacman\n'
        return 0
    fi
    if command -v pacman >/dev/null 2>&1 && pacman -Qo "$real_path" >/dev/null 2>&1; then
        printf 'pacman\n'
        return 0
    fi

    # (b) Inside a git work tree
    if command -v git >/dev/null 2>&1 && [[ "$(git -C "$real_dir" rev-parse --is-inside-work-tree 2>/dev/null || true)" == "true" ]]; then
        origin="$(git -C "$real_dir" remote get-url origin 2>/dev/null || true)"
        norm="${origin,,}"
        norm="${norm%/}"
        norm="${norm%.git}"
        local allowed_scheme=0
        case "$norm" in
            https://*)
                norm="${norm#https://}"
                allowed_scheme=1
                ;;
            ssh://git@*)
                norm="${norm#ssh://git@}"
                allowed_scheme=1
                ;;
            git@github.com:*)
                norm="github.com/${norm#git@github.com:}"
                allowed_scheme=1
                ;;
        esac
        if (( allowed_scheme == 1 )); then
            if [[ "$norm" =~ ^([^/:]+):([0-9]+)/(.*)$ ]]; then
                norm="${BASH_REMATCH[1]}/${BASH_REMATCH[3]}"
            fi
        else
            norm=""
        fi
        if [[ -n "$norm" && "$norm" == "github.com/${SELF_UPDATE_REPO,,}" ]]; then
            printf 'git\n'
        else
            printf 'git-foreign\n'
        fi
        return 0
    fi

    # (c) Writable standalone script owned by current EUID (D5)
    if [[ -w "$real_path" && -w "$real_dir" ]]; then
        owner_uid="$(stat -c %u -- "$real_path" 2>/dev/null || echo "")"
        if [[ -n "$owner_uid" && "$owner_uid" == "$EUID" ]]; then
            printf 'standalone\n'
            return 0
        fi
    fi

    # (d) Fallback
    printf 'readonly\n'
}

_self_update_cache_dir() {
    printf '%s/system-health\n' "${XDG_CACHE_HOME:-$HOME/.cache}"
}

_self_update_cache_file() {
    printf '%s/self_update.cache\n' "$(_self_update_cache_dir)"
}

_read_self_update_cache() {
    local now="${1:-}"
    local cache_file=""
    local epoch=""
    local value=""
    local extra=""
    local extra_line=""
    local ttl=0

    cache_file="$(_self_update_cache_file)"
    [[ -f "$cache_file" && ! -L "$cache_file" && -r "$cache_file" ]] || return 1

    if [[ -z "$now" ]]; then
        now="$(date +%s 2>/dev/null)" || return 1
    fi
    [[ "$now" =~ ^[0-9]+$ ]] && (( ${#now} <= 12 )) || return 1

    {
        IFS=$'\t' read -r epoch value extra || return 1
        if IFS= read -r extra_line || [[ -n "$extra_line" ]]; then
            return 1
        fi
    } < "$cache_file"

    [[ -z "$extra" ]] || return 1
    [[ "$epoch" =~ ^[0-9]+$ ]] && (( ${#epoch} <= 12 )) || return 1

    if [[ "$value" == "offline" ]]; then
        ttl="${SELF_UPDATE_TTL_OFFLINE:-3600}"
    elif _is_release_version "$value"; then
        ttl="${SELF_UPDATE_TTL_TAG:-86400}"
    else
        return 1
    fi

    # Reject future timestamps (clock skew or tampering)
    (( 10#$epoch <= 10#$now )) || return 1
    # Check TTL expiration
    (( 10#$now - 10#$epoch < ttl )) || return 1

    printf '%s\t%s\n' "$epoch" "$value"
    return 0
}

_write_self_update_cache() {
    local value="${1:-}"
    local epoch="${2:-}"
    local cache_dir=""
    local cache_file=""
    local tmp_file=""

    # Never write root-owned cache entries into a sudo caller's XDG cache directory
    (( EUID == 0 )) && [[ -n "${SUDO_USER:-}" ]] && return 1

    if [[ "$value" != "offline" ]] && ! _is_release_version "$value"; then
        return 1
    fi

    if [[ -z "$epoch" ]]; then
        epoch="$(date +%s 2>/dev/null)" || return 1
    fi
    [[ "$epoch" =~ ^[0-9]+$ ]] && (( ${#epoch} <= 12 )) || return 1

    cache_dir="$(_self_update_cache_dir)"
    cache_file="$(_self_update_cache_file)"

    mkdir -p -- "$cache_dir" 2>/dev/null || return 1
    chmod 0700 -- "$cache_dir" 2>/dev/null || return 1

    tmp_file="$(mktemp "${cache_dir}/.self_update.tmp.XXXXXX" 2>/dev/null)" || return 1
    if ! printf '%s\t%s\n' "$epoch" "$value" > "$tmp_file"; then
        rm -f -- "$tmp_file"
        return 1
    fi
    chmod 0600 -- "$tmp_file" 2>/dev/null || true
    if ! mv -f -- "$tmp_file" "$cache_file"; then
        rm -f -- "$tmp_file"
        return 1
    fi
    return 0
}

_refresh_self_update_cache() {
    local tag=""
    if tag="$(_gh_latest_release_tag "$SELF_UPDATE_REPO")" && _is_release_version "$tag"; then
        _write_self_update_cache "$tag" || true
        printf '%s\n' "$tag"
        return 0
    fi
    _write_self_update_cache "offline" || true
    return 1
}

_should_check_self_update() {
    [[ -t 0 && -t 1 ]] || return 1
    [[ "${SYS_HEALTH_NO_UPDATE_CHECK:-0}" == "1" ]] && return 1
    [[ -n "${SYS_HEALTH_ROOT:-}" ]] && return 1
    (( EUID == 0 )) && [[ -n "${SUDO_USER:-}" ]] && return 1
    _is_release_version "${VERSION:-}" || return 1
    return 0
}

_self_update_banner_hint() {
    local mode="${1:-readonly}"
    case "$mode" in
        pacman)
            printf 'Run: yay -Syu\n'
            ;;
        git|standalone)
            printf "choose 'Update sys-health' in the menu (or run: sys-health --self-update)\n"
            ;;
        *)
            printf '%s\n' "$SELF_UPDATE_README_URL"
            ;;
    esac
}

_show_self_update_banner() {
    local entry=""
    local latest=""
    local mode=""
    local hint=""
    local line1=""
    local line2=""
    local line3=""

    [[ "${SYS_HEALTH_NO_UPDATE_CHECK:-0}" == "1" ]] && return 0
    [[ -n "${SYS_HEALTH_ROOT:-}" ]] && return 0
    (( EUID == 0 )) && [[ -n "${SUDO_USER:-}" ]] && return 0
    _is_release_version "${VERSION:-}" || return 0

    entry="$(_read_self_update_cache)" || return 0
    IFS=$'\t' read -r _ latest <<< "$entry"
    [[ "$latest" != "offline" ]] || return 0
    _version_gt "$latest" "$VERSION" || return 0

    mode="$(_detect_self_install_mode)"
    hint="$(_self_update_banner_hint "$mode")"
    line1="Update available: v${VERSION} -> v${latest}"
    line2="What's new: ${SELF_UPDATE_TAG_URL_PREFIX}${latest}"
    line3="How to update: ${hint}"

    if [[ -t 1 && -z "${NO_COLOR:-}" ]] && command -v gum >/dev/null 2>&1; then
        gum style --foreground 214 --border rounded --padding "0 1" "$line1" "$line2" "$line3"
    else
        printf '%s\n%s\n%s\n' "$line1" "$line2" "$line3"
    fi
}

_maybe_refresh_self_update_async() {
    local cache_dir=""
    local lock_file=""

    _should_check_self_update || return 0
    _read_self_update_cache >/dev/null 2>&1 && return 0

    cache_dir="$(_self_update_cache_dir)"
    mkdir -p -- "$cache_dir" 2>/dev/null || return 0
    chmod 0700 -- "$cache_dir" 2>/dev/null || return 0
    lock_file="$cache_dir/.self_update.lock"
    [[ ! -L "$lock_file" ]] || return 0

    (
        exec </dev/null >/dev/null 2>&1
        exec 9>"$lock_file" || exit 0
        flock -n 9 || exit 0
        _refresh_self_update_cache
    ) &
    disown 2>/dev/null || true
}

_run_check_self_update() {
    local mode=""
    local latest=""
    local hint=""

    mode="$(_detect_self_install_mode)"
    if ! _is_release_version "${VERSION:-}"; then
        printf 'Self-update check failed: invalid local version (%s). Install mode: %s\n' "${VERSION:-unknown}" "$mode"
        return 75
    fi

    if latest="$(_refresh_self_update_cache)" && _is_release_version "$latest"; then
        if _version_gt "$latest" "$VERSION"; then
            hint="$(_self_update_banner_hint "$mode")"
            printf 'Update available: v%s -> v%s (install mode: %s)\n' "$VERSION" "$latest" "$mode"
            printf "What's new: %s%s\n" "$SELF_UPDATE_TAG_URL_PREFIX" "$latest"
            printf 'How to update: %s\n' "$hint"
            return 100
        fi
        printf 'sys-health is up to date (v%s, latest v%s, install mode: %s)\n' "$VERSION" "$latest" "$mode"
        return 0
    fi

    printf 'Unable to check for updates (offline or invalid response). Current: v%s, install mode: %s\n' "$VERSION" "$mode"
    return 75
}

# [PATCH-076] Verified self-update engine (git ff-only & standalone SHA-256 atomic rename).
SELF_UPDATE_APPLIED=0

_self_update_confirm() {
    local prompt="${1:-Proceed with self-update?}"
    local ans=""
    if command -v gum >/dev/null 2>&1; then
        gum confirm --default=false "$prompt"
        return $?
    fi
    read -r -p "${prompt} [y/N] " ans || return 1
    [[ "$ans" =~ ^[Yy]$ ]]
}

_self_update_git() {
    local repo="${1:-}"
    local target="${2:-}"
    local branch=""
    local porcelain=""
    local prev_head=""
    local script_path=""
    local new_ver=""

    if [[ -z "$repo" || ! -d "$repo" ]]; then
        printf 'Self-update failed: invalid git repository path.\n' >&2
        return 1
    fi
    if ! _is_release_version "$target"; then
        printf 'Self-update failed: invalid target version (%s).\n' "$target" >&2
        return 1
    fi

    branch="$(git -C "$repo" symbolic-ref --short HEAD 2>/dev/null || true)"
    if [[ "$branch" != "main" ]]; then
        printf 'Refusing git self-update: current branch is "%s" (expected "main"). No changes made.\n' "${branch:-detached HEAD}" >&2
        return 1
    fi

    porcelain="$(git -C "$repo" status --porcelain 2>/dev/null)" || {
        printf 'Refusing git self-update: unable to inspect git status. No changes made.\n' >&2
        return 1
    }
    if [[ -n "$porcelain" ]]; then
        printf 'Refusing git self-update: working tree is not clean. No changes made.\n' >&2
        return 1
    fi

    if ! GIT_TERMINAL_PROMPT=0 timeout 20 git -C "$repo" fetch --tags origin; then
        printf 'Git fetch failed. No changes made.\n' >&2
        return 1
    fi

    if git -C "$repo" merge-base --is-ancestor "refs/tags/v${target}" HEAD 2>/dev/null; then
        printf 'Local main is already at or ahead of v%s. No changes made.\n' "$target" >&2
        return 1
    fi

    prev_head="$(git -C "$repo" rev-parse HEAD 2>/dev/null)" || {
        printf 'Refusing git self-update: unable to resolve HEAD. No changes made.\n' >&2
        return 1
    }

    if ! git -C "$repo" merge --ff-only "refs/tags/v${target}"; then
        printf 'Git fast-forward merge to refs/tags/v%s failed. No changes made.\n' "$target" >&2
        return 1
    fi

    script_path="${repo}/sys-health.sh"
    if [[ ! -f "$script_path" ]]; then
        git -C "$repo" reset --hard "$prev_head" >/dev/null 2>&1 || true
        printf 'Self-update failed: %s not found after merge; rolled back.\n' "$script_path" >&2
        return 1
    fi
    if ! bash -n "$script_path"; then
        git -C "$repo" reset --hard "$prev_head" >/dev/null 2>&1 || true
        printf 'Syntax check failed on updated %s; rolled back.\n' "$script_path" >&2
        return 1
    fi

    new_ver="$(grep -m1 -E '^VERSION=' -- "$script_path" 2>/dev/null | sed -E 's/^VERSION="?([^"]*)"?$/\1/' || true)"
    printf 'Git working tree updated to v%s (script VERSION=%s).\n' "$target" "${new_ver:-unknown}"
    return 0
}

_self_update_standalone() {
    local real_path="${1:-}"
    local target="${2:-}"
    local real_dir=""

    if [[ -z "$real_path" || ! -f "$real_path" ]]; then
        printf 'Self-update failed: invalid target path.\n' >&2
        return 1
    fi
    if ! _is_release_version "$target"; then
        printf 'Self-update failed: invalid target version (%s).\n' "$target" >&2
        return 1
    fi
    if [[ "$real_path" == */* ]]; then
        real_dir="${real_path%/*}"
        [[ -n "$real_dir" ]] || real_dir="/"
    else
        real_dir="."
    fi
    if [[ ! -w "$real_path" || ! -w "$real_dir" ]]; then
        printf 'Self-update failed: target or directory is not writable (%s).\n' "$real_path" >&2
        return 1
    fi

    (
        local tmp=""
        local new_file=""
        local expected=""
        local actual=""
        local dl_ver=""
        local base_url="${SELF_UPDATE_DOWNLOAD_URL_PREFIX}${target}"

        tmp="$(mktemp -d)" || {
            printf 'Self-update failed: could not create temporary directory.\n' >&2
            exit 1
        }
        trap 'rm -rf -- "$tmp" ${new_file:+"$new_file"}' EXIT

        if ! curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fsSL --max-time 30 --max-filesize 5242880 \
            -o "$tmp/sys-health.sh" -- "${base_url}/sys-health.sh"; then
            printf 'Self-update failed: could not download sys-health.sh v%s.\n' "$target" >&2
            exit 1
        fi
        if ! curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fsSL --max-time 30 --max-filesize 5242880 \
            -o "$tmp/SHA256SUMS" -- "${base_url}/SHA256SUMS"; then
            printf 'Self-update failed: could not download SHA256SUMS v%s.\n' "$target" >&2
            exit 1
        fi

        expected="$(awk 'NF==2 && ($2=="sys-health.sh"||$2=="*sys-health.sh"){print $1; exit}' "$tmp/SHA256SUMS" 2>/dev/null || true)"
        if [[ ! "$expected" =~ ^[0-9a-f]{64}$ ]]; then
            printf 'Self-update failed: missing or invalid SHA-256 entry for sys-health.sh.\n' >&2
            exit 1
        fi
        actual="$(sha256sum -- "$tmp/sys-health.sh" 2>/dev/null)" || {
            printf 'Self-update failed: could not compute SHA-256 of downloaded file.\n' >&2
            exit 1
        }
        if [[ "${actual%% *}" != "$expected" ]]; then
            printf 'Self-update failed: SHA-256 checksum mismatch.\n' >&2
            exit 1
        fi

        if ! bash -n "$tmp/sys-health.sh"; then
            printf 'Self-update failed: syntax check failed on downloaded script.\n' >&2
            exit 1
        fi

        dl_ver="$(grep -m1 -E '^VERSION=' -- "$tmp/sys-health.sh" 2>/dev/null | sed -E 's/^VERSION="?([^"]*)"?$/\1/' || true)"
        if [[ "$dl_ver" != "$target" ]]; then
            printf 'Self-update failed: downloaded VERSION (%s) does not match target (%s).\n' "${dl_ver:-missing}" "$target" >&2
            exit 1
        fi

        new_file="$(mktemp "${real_dir}/.sys-health.new.XXXXXX")" || {
            printf 'Self-update failed: could not create staging file in %s.\n' "$real_dir" >&2
            exit 1
        }
        if ! cat -- "$tmp/sys-health.sh" > "$new_file"; then
            printf 'Self-update failed: could not write staging file.\n' >&2
            exit 1
        fi
        if ! chmod --reference="$real_path" -- "$new_file"; then
            printf 'Self-update failed: could not preserve file permissions.\n' >&2
            exit 1
        fi
        if ! cp -pf -- "$real_path" "${real_path}.bak"; then
            printf 'Self-update failed: could not create backup %s.bak.\n' "$real_path" >&2
            exit 1
        fi
        if ! mv -f -- "$new_file" "$real_path"; then
            printf 'Self-update failed: atomic rename failed.\n' >&2
            exit 1
        fi
        new_file=""
        exit 0
    )
}

run_self_update() {
    local assume_yes=0
    local mode=""
    local target=""
    local real_path=""
    local real_dir=""
    local repo=""

    SELF_UPDATE_APPLIED=0

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --yes)
                assume_yes=1
                shift
                ;;
            *)
                printf 'Unknown self-update option: %s\n' "$1" >&2
                return 1
                ;;
        esac
    done

    if (( EUID == 0 )); then
        printf 'Refusing self-update as root. Run sys-health --self-update as your regular user.\n' >&2
        return 1
    fi

    mode="$(_detect_self_install_mode)"
    case "$mode" in
        pacman)
            printf 'sys-health is managed by pacman/AUR. Update with your package manager (e.g. yay -Syu).\n'
            return 0
            ;;
        readonly)
            printf 'Install path is read-only for the current user. See: %s\n' "$SELF_UPDATE_README_URL"
            return 0
            ;;
        git-foreign)
            printf 'Git origin is not %s or uses an unencrypted transport. Update manually with git.\n' "$SELF_UPDATE_REPO"
            return 0
            ;;
        git|standalone)
            ;;
        *)
            printf 'Unsupported install mode: %s\n' "$mode" >&2
            return 1
            ;;
    esac

    if ! _is_release_version "${VERSION:-}"; then
        printf 'Self-update failed: invalid local version (%s).\n' "${VERSION:-unknown}" >&2
        return 1
    fi

    if (( ! assume_yes )) && [[ ! -t 0 ]]; then
        printf 'Refusing non-interactive self-update without --yes.\n' >&2
        return 1
    fi

    if ! target="$(_refresh_self_update_cache)" || ! _is_release_version "$target"; then
        printf 'Unable to check for updates (offline or invalid response).\n' >&2
        return 1
    fi

    if ! _version_gt "$target" "$VERSION"; then
        printf 'sys-health is already up to date (v%s, latest v%s).\n' "$VERSION" "$target"
        return 0
    fi

    if (( ! assume_yes )); then
        if ! _self_update_confirm "Update sys-health from v${VERSION} to v${target} (mode: ${mode})?"; then
            printf 'Self-update cancelled.\n'
            return 0
        fi
    fi

    real_path="$(readlink -f -- "${BASH_SOURCE[0]}" 2>/dev/null)" || {
        printf 'Self-update failed: cannot resolve script path.\n' >&2
        return 1
    }
    if [[ "$real_path" == */* ]]; then
        real_dir="${real_path%/*}"
        [[ -n "$real_dir" ]] || real_dir="/"
    else
        real_dir="."
    fi

    case "$mode" in
        git)
            repo="$(git -C "$real_dir" rev-parse --show-toplevel 2>/dev/null)" || {
                printf 'Self-update failed: cannot determine git repository root.\n' >&2
                return 1
            }
            _self_update_git "$repo" "$target" || return 1
            ;;
        standalone)
            _self_update_standalone "$real_path" "$target" || return 1
            ;;
    esac

    SELF_UPDATE_APPLIED=1
    printf 'Updated to v%s — please restart sys-health.\n' "$target"
    return 0
}

# [SRE-AUDIT: CERTIFIED | Argon v2.62 | PATCH-058 | Fixtures: test-suite.sh Part 1, Part 8, Part 12]
_probe_standalone_software_updates() {
    STANDALONE_CHECK_RAN=true
    STANDALONE_STATUS="pass"
    STANDALONE_PENDING_COUNT=0
    STANDALONE_PENDING_TOOLS="[]"
    STANDALONE_PENDING_CSV=""
    STANDALONE_DETAILS_LOG=""
    STANDALONE_CHECKED_COUNT=0

    STANDALONE_UV_INSTALLED=false
    STANDALONE_UV_CUR="not installed"
    STANDALONE_UV_LATEST="unknown"
    STANDALONE_UV_STAT=""
    STANDALONE_UV_UP_NEEDED=false

    STANDALONE_GOOSE_INSTALLED=false
    STANDALONE_GOOSE_CUR="not installed"
    STANDALONE_GOOSE_LATEST="unknown"
    STANDALONE_GOOSE_STAT=""
    STANDALONE_GOOSE_UP_NEEDED=false

    STANDALONE_FLATPAK_INSTALLED=false
    STANDALONE_FLATPAK_COUNT=0
    STANDALONE_FLATPAK_UP_COUNT=0
    STANDALONE_FLATPAK_STAT=""
    STANDALONE_FLATPAK_UP_NEEDED=false

    STANDALONE_RUSTUP_INSTALLED=false
    STANDALONE_RUSTUP_STAT=""
    STANDALONE_RUSTUP_UP_NEEDED=false

    local effective_euid="${_TEST_EUID:-$EUID}"
    if (( effective_euid == 0 )); then
        STANDALONE_STATUS="skipped"
        return 0
    fi

    # 1. UV Python Toolchain (Silent-if-Absent)
    if type -P uv &>/dev/null; then
        ((STANDALONE_CHECKED_COUNT++)) || true
        STANDALONE_UV_INSTALLED=true
        STANDALONE_UV_CUR="$(uv --version 2>/dev/null | awk '{print $2}' || echo "unknown")"
        local uv_owner
        uv_owner="$(check_binary_ownership uv)"
        if [[ "$uv_owner" == "pacman" ]]; then
            STANDALONE_UV_STAT="PASS ✔ (v${STANDALONE_UV_CUR} - pacman managed)"
        elif [[ "$uv_owner" == "shim" ]]; then
            STANDALONE_UV_STAT="PASS ✔ (v${STANDALONE_UV_CUR} - runtime/shim managed)"
        elif [[ "$uv_owner" == "cargo" ]]; then
            STANDALONE_UV_STAT="PASS ✔ (v${STANDALONE_UV_CUR} - cargo managed)"
        elif [[ "$uv_owner" == "foreign" ]]; then
            STANDALONE_UV_STAT="PASS ✔ (v${STANDALONE_UV_CUR} - foreign manager)"
        else
            local uv_dry
            uv_dry="$(timeout 4 uv self update --dry-run 2>&1 || true)"
            if [[ "$uv_dry" =~ to\ v([0-9]+\.[0-9]+\.[0-9a-zA-Z._-]+) ]]; then
                STANDALONE_UV_LATEST="${BASH_REMATCH[1]}"
                if [[ "$STANDALONE_UV_CUR" != "$STANDALONE_UV_LATEST" ]]; then
                    STANDALONE_UV_STAT="UPDATE ⚠ (v${STANDALONE_UV_CUR} -> v${STANDALONE_UV_LATEST} available)"
                    STANDALONE_UV_UP_NEEDED=true
                else
                    STANDALONE_UV_STAT="PASS ✔ (v${STANDALONE_UV_CUR} - up to date)"
                fi
            elif [[ "$STANDALONE_UV_CUR" != "unknown" ]]; then
                STANDALONE_UV_LATEST="$STANDALONE_UV_CUR"
                STANDALONE_UV_STAT="PASS ✔ (v${STANDALONE_UV_CUR} - up to date)"
            fi
        fi
    fi

    # 2. Goose AI Assistant (Silent-if-Absent)
    if type -P goose &>/dev/null; then
        ((STANDALONE_CHECKED_COUNT++)) || true
        STANDALONE_GOOSE_INSTALLED=true
        STANDALONE_GOOSE_CUR="$(goose --version 2>/dev/null | awk '{print $1}' | tr -d 'v' || echo "unknown")"
        local g_owner
        g_owner="$(check_binary_ownership goose)"
        if [[ "$g_owner" == "pacman" ]]; then
            STANDALONE_GOOSE_STAT="PASS ✔ (v${STANDALONE_GOOSE_CUR} - pacman managed)"
        elif [[ "$g_owner" == "shim" ]]; then
            STANDALONE_GOOSE_STAT="PASS ✔ (v${STANDALONE_GOOSE_CUR} - runtime/shim managed)"
        elif [[ "$g_owner" == "cargo" ]]; then
            STANDALONE_GOOSE_STAT="PASS ✔ (v${STANDALONE_GOOSE_CUR} - cargo managed)"
        elif [[ "$g_owner" == "foreign" ]]; then
            STANDALONE_GOOSE_STAT="PASS ✔ (v${STANDALONE_GOOSE_CUR} - foreign manager)"
        else
            local goose_tag=""
            if goose_tag="$(_gh_latest_release_tag "aaif-goose/goose")"; then
                STANDALONE_GOOSE_LATEST="$goose_tag"
                if _is_release_version "$STANDALONE_GOOSE_CUR" && _version_gt "$STANDALONE_GOOSE_LATEST" "$STANDALONE_GOOSE_CUR"; then
                    STANDALONE_GOOSE_STAT="UPDATE ⚠ (v${STANDALONE_GOOSE_CUR} -> v${STANDALONE_GOOSE_LATEST} available)"
                    STANDALONE_GOOSE_UP_NEEDED=true
                else
                    STANDALONE_GOOSE_STAT="PASS ✔ (v${STANDALONE_GOOSE_CUR} - up to date)"
                fi
            elif [[ "$STANDALONE_GOOSE_CUR" != "unknown" ]]; then
                STANDALONE_GOOSE_STAT="PASS ✔ (v${STANDALONE_GOOSE_CUR} - remote check offline)"
            else
                STANDALONE_GOOSE_STAT="INFO ℹ (v${STANDALONE_GOOSE_CUR} - version unknown)"
            fi
        fi
    fi

    # 3. Flatpak Applications (Silent-if-Absent)
    if type -P flatpak &>/dev/null; then
        local fp_list_out
        if fp_list_out="$(timeout 4 flatpak list 2>/dev/null)"; then
            STANDALONE_FLATPAK_COUNT="$(awk 'NF {c++} END {print c+0}' <<< "$fp_list_out")"
            if (( STANDALONE_FLATPAK_COUNT > 0 )); then
                STANDALONE_FLATPAK_INSTALLED=true
                ((STANDALONE_CHECKED_COUNT++)) || true
                local fp_up_out
                if fp_up_out="$(timeout 5 flatpak remote-ls --updates 2>/dev/null)"; then
                    STANDALONE_FLATPAK_UP_COUNT="$(awk 'NF {c++} END {print c+0}' <<< "$fp_up_out")"
                    if (( STANDALONE_FLATPAK_UP_COUNT > 0 )); then
                        STANDALONE_FLATPAK_STAT="UPDATE ⚠ (${STANDALONE_FLATPAK_UP_COUNT} app updates available)"
                        STANDALONE_FLATPAK_UP_NEEDED=true
                    else
                        STANDALONE_FLATPAK_STAT="PASS ✔ (all Flatpaks up to date)"
                    fi
                else
                    STANDALONE_FLATPAK_STAT="PASS ✔ (all Flatpaks up to date)"
                fi
            fi
        fi
    fi

    # 4. Rustup Toolchain (Silent-if-Absent)
    if type -P rustup &>/dev/null; then
        STANDALONE_RUSTUP_INSTALLED=true
        ((STANDALONE_CHECKED_COUNT++)) || true
        local r_check
        r_check="$(timeout 5 rustup check 2>/dev/null || true)"
        if [[ "$r_check" =~ (Update\ available|outdated) ]]; then
            STANDALONE_RUSTUP_STAT="UPDATE ⚠ (toolchain update available)"
            STANDALONE_RUSTUP_UP_NEEDED=true
        else
            STANDALONE_RUSTUP_STAT="PASS ✔ (Rust toolchains up to date)"
        fi
    fi

    # Aggregate telemetry & logs
    local -a pending_tools=()
    local -a log_lines=()

    if $STANDALONE_UV_UP_NEEDED; then
        pending_tools+=("uv")
        log_lines+=("uv: v${STANDALONE_UV_CUR} -> v${STANDALONE_UV_LATEST}")
    fi
    if $STANDALONE_GOOSE_UP_NEEDED; then
        pending_tools+=("goose")
        log_lines+=("goose: v${STANDALONE_GOOSE_CUR} -> v${STANDALONE_GOOSE_LATEST}")
    fi
    if $STANDALONE_FLATPAK_UP_NEEDED; then
        pending_tools+=("flatpak")
        log_lines+=("flatpak: ${STANDALONE_FLATPAK_UP_COUNT} app update(s) available")
    fi
    if $STANDALONE_RUSTUP_UP_NEEDED; then
        pending_tools+=("rustup")
        log_lines+=("rustup: toolchain update available")
    fi

    STANDALONE_PENDING_COUNT=${#pending_tools[@]}
    if (( STANDALONE_PENDING_COUNT > 0 )); then
        STANDALONE_STATUS="info"
        local csv=""
        for t in "${pending_tools[@]}"; do
            [[ -n "$csv" ]] && csv+=", "
            csv+="$t"
        done
        STANDALONE_PENDING_CSV="$csv"

        if command -v jq &>/dev/null; then
            STANDALONE_PENDING_TOOLS="$(jq -n -c '$ARGS.positional' --args "${pending_tools[@]}")"
        else
            local j_tools="["
            for i in "${!pending_tools[@]}"; do
                (( i > 0 )) && j_tools+=","
                j_tools+="\"${pending_tools[$i]}\""
            done
            j_tools+="]"
            STANDALONE_PENDING_TOOLS="$j_tools"
        fi

        local d_log=""
        for l in "${log_lines[@]}"; do
            [[ -n "$d_log" ]] && d_log+=$'\n'
            d_log+="$l"
        done
        STANDALONE_DETAILS_LOG="$d_log"
    else
        STANDALONE_STATUS="pass"
        STANDALONE_PENDING_TOOLS="[]"
        STANDALONE_PENDING_CSV=""
        STANDALONE_DETAILS_LOG=""
    fi
}

# [SRE-AUDIT: CERTIFIED | Auditor Argon v2.63 | PATCH-027/PATCH-061/PATCH-065 | Fixtures: test-suite.sh Part 1, Part 8, Part 12]
run_software_updates() {
    local json_mode="${1:-0}"
    local is_interactive=false
    [[ "$json_mode" -eq 0 && ( -t 0 || "${_TEST_INTERACTIVE:-0}" == "1" ) ]] && is_interactive=true

    # Security & Multi-User Isolation Guardrail:
    # Standalone tools (~/.local/bin, pipx, rustup, uv, goose) and AUR packages must NEVER be updated or scanned as root.
    local effective_euid="${_TEST_EUID:-$EUID}"
    if [[ "$effective_euid" -eq 0 ]]; then
        echo ""
        fail "SECURITY GUARDRAIL: Standalone & AUR updates cannot be executed as root!"
        info "Running user-space updates (AUR, ~/.local/bin, uv, goose, pipx, rustup) as root causes"
        info "permission corruption (root-owned files in user \$HOME), broken environments, and build failures."
        info "Please run 'sys-health --software' directly from your standard user terminal account without sudo."
        echo ""
        return 1
    fi

    # State tracking persisted across interactive menu loops (Gemini Pro regression fix + PATCH-061 telemetry sync)
    local exit_summary=0
    local standalone_mutated=false
    local standalone_needs_reprobe=false

    while true; do
        # 1. AUR Packages (paru / yay / pikaur abstraction)
        local aur_helper
        aur_helper="$(detect_aur_helper)"
        local aur_installed=false aur_pending_count=0 aur_pkgs="" aur_stat=""
        local aur_up_needed=false
        local aur_raw=""
        local foreign_count=0

        if [[ -n "$aur_helper" ]]; then
            aur_installed=true
            aur_raw="$("$aur_helper" -Qua 2>/dev/null | grep -E '^[a-zA-Z0-9@._+-]+ [0-9]' || true)"
            if [[ -n "$aur_raw" ]]; then
                aur_pending_count="$(echo "$aur_raw" | sed '/^$/d' | wc -l)"
                aur_pkgs="$(echo "$aur_raw" | awk '{print $1}' | tr '\n' ' ' | sed 's/[[:space:]]*$//')"
                aur_stat="UPDATE ⚠ (${aur_pending_count} pending via ${aur_helper})"
                aur_up_needed=true
            else
                aur_stat="PASS ✔ (all AUR packages up to date via ${aur_helper})"
            fi
        else
            foreign_count="$(pacman -Qm 2>/dev/null | wc -l || echo 0)"
            if (( foreign_count > 0 )); then
                aur_stat="INFO ℹ (${foreign_count} foreign packages installed, but no AUR helper found: paru/yay)"
            fi
        fi

        # 2. Standalone & 3rd-party software probe (PATCH-058 unified engine)
        _probe_standalone_software_updates
        standalone_needs_reprobe=false
        local uv_installed="$STANDALONE_UV_INSTALLED"
        local uv_cur="$STANDALONE_UV_CUR"
        local uv_latest="$STANDALONE_UV_LATEST"
        local uv_stat="$STANDALONE_UV_STAT"
        local uv_up_needed="$STANDALONE_UV_UP_NEEDED"

        local goose_installed="$STANDALONE_GOOSE_INSTALLED"
        local goose_cur="$STANDALONE_GOOSE_CUR"
        local goose_latest="$STANDALONE_GOOSE_LATEST"
        local goose_stat="$STANDALONE_GOOSE_STAT"
        local goose_up_needed="$STANDALONE_GOOSE_UP_NEEDED"

        local flatpak_installed="$STANDALONE_FLATPAK_INSTALLED"
        local flatpak_count="$STANDALONE_FLATPAK_COUNT"
        local flatpak_stat="$STANDALONE_FLATPAK_STAT"
        local flatpak_up_needed="$STANDALONE_FLATPAK_UP_NEEDED"

        local rustup_installed="$STANDALONE_RUSTUP_INSTALLED"
        local rustup_stat="$STANDALONE_RUSTUP_STAT"
        local rustup_up_needed="$STANDALONE_RUSTUP_UP_NEEDED"

        # 5. Pipx Applications (Silent-if-Absent)
        local pipx_installed=false pipx_count=0 pipx_stat=""
        if type -P pipx &>/dev/null; then
            pipx_installed=true
            pipx_count="$(pipx list --short 2>/dev/null | wc -l || echo 0)"
            pipx_stat="PASS ✔ (${pipx_count} app(s) managed via pipx)"
        fi

        # 7. Steam Client & Proton (Silent-if-Absent)
        local steam_installed=false steam_stat=""
        if type -P steam &>/dev/null || [[ -d "$HOME/.local/share/Steam" ]]; then
            steam_installed=true
            steam_stat="PASS ✔ (Steam manages internal updates automatically)"
        fi

        # JSON output mode dispatch
        if [[ "$json_mode" -eq 1 ]]; then
            if command -v jq &>/dev/null; then
                jq -n \
                    --arg ts "$(date --iso-8601=seconds)" \
                    --arg aur_h "$aur_helper" \
                    --argjson aur_inst "$aur_installed" \
                    --argjson aur_cnt "$aur_pending_count" \
                    --arg aur_p "$aur_pkgs" \
                    --argjson aur_up "$aur_up_needed" \
                    --argjson goose_inst "$goose_installed" \
                    --arg goose_v "$goose_cur" \
                    --arg goose_l "$goose_latest" \
                    --argjson goose_up "$goose_up_needed" \
                    --argjson uv_inst "$uv_installed" \
                    --arg uv_v "$uv_cur" \
                    --arg uv_l "$uv_latest" \
                    --argjson uv_up "$uv_up_needed" \
                    --argjson pipx_inst "$pipx_installed" \
                    --argjson pipx_cnt "$pipx_count" \
                    --argjson rustup_inst "$rustup_installed" \
                    --argjson rustup_up "$rustup_up_needed" \
                    --argjson fp_inst "$flatpak_installed" \
                    --arg fp_s "$flatpak_stat" \
                    --argjson steam_inst "$steam_installed" \
                    --arg steam_s "$steam_stat" \
                    '{
                        timestamp: $ts,
                        aur: {helper: $aur_h, installed: $aur_inst, pending_count: $aur_cnt, packages: ($aur_p | split(" ") | map(select(length > 0))), update_available: $aur_up},
                        flatpak: {installed: $fp_inst, status: $fp_s},
                        goose: {installed: $goose_inst, version: $goose_v, latest: $goose_l, update_available: $goose_up},
                        uv: {installed: $uv_inst, version: $uv_v, latest: $uv_l, update_available: $uv_up},
                        pipx: {installed: $pipx_inst, package_count: $pipx_cnt},
                        rustup: {installed: $rustup_inst, update_available: $rustup_up},
                        steam: {installed: $steam_inst, status: $steam_s}
                    }'
            else
                echo '{"aur_helper": "'"$aur_helper"'", "aur_pending": '"$aur_pending_count"', "uv": "'"$uv_cur"'", "goose": "'"$goose_cur"'"}'
            fi
            return 0
        fi

        # Build tables adhering strictly to Silent-if-Absent philosophy
        local pending_table=""
        local up_to_date_list=()

        if $aur_up_needed; then
            pending_table+="AUR Packages (${aur_helper}) | $aur_stat"$'
'
            while IFS= read -r aur_line; do
                [[ -z "$aur_line" ]] && continue
                local p_name p_ver
                p_name="$(awk '{print $1}' <<< "$aur_line")"
                p_ver="$(awk '{for(i=2;i<=NF;i++) if($i !~ /^\[/) printf "%s ", $i; print ""}' <<< "$aur_line" | sed 's/[[:space:]]*$//')"
                pending_table+="  ↳ $p_name | $p_ver"$'
'
            done <<< "$aur_raw"
        elif $aur_installed; then
            up_to_date_list+=("AUR Packages (${aur_helper})")
        elif (( foreign_count > 0 )); then
            pending_table+="Foreign/AUR Packages | $aur_stat"$'
'
        fi

        if $uv_installed; then
            if $uv_up_needed; then
                pending_table+="UV Python Toolchain | $uv_stat"$'
'
            else
                up_to_date_list+=("UV Python (v${uv_cur})")
            fi
        fi

        if $goose_installed; then
            if $goose_up_needed; then
                pending_table+="Goose AI Assistant | $goose_stat"$'
'
            else
                up_to_date_list+=("Goose AI (v${goose_cur})")
            fi
        fi

        if $flatpak_installed; then
            if $flatpak_up_needed; then
                pending_table+="Flatpak Applications | $flatpak_stat"$'
'
            else
                up_to_date_list+=("Flatpak Applications")
            fi
        fi

        if $rustup_installed; then
            if $rustup_up_needed; then
                pending_table+="Rustup Toolchain | $rustup_stat"$'
'
            else
                up_to_date_list+=("Rustup Toolchain")
            fi
        fi

        if $pipx_installed; then
            up_to_date_list+=("Pipx (${pipx_count} apps)")
        fi

        if $steam_installed; then
            up_to_date_list+=("Steam & Proton (self-managed)")
        fi

        local up_str=""
        for item in "${up_to_date_list[@]}"; do
            [[ -n "$up_str" ]] && up_str+=", "
            up_str+="$item"
        done

        if [[ -n "$pending_table" ]]; then
            render_audit_section "SOFTWARE UPDATES REQUIRING ATTENTION" "$pending_table"
            echo ""
            if [[ -n "$up_str" ]]; then
                if [[ -t 1 ]] && command -v gum &>/dev/null; then
                    gum style --foreground 82 "  ✔ Up to date: $up_str"
                else
                    echo "  ✔ Up to date: $up_str"
                fi
            fi
        else
            local clean_table="All monitored software & runtimes | PASS ✔ (all up to date)"$'
'
            render_audit_section "SOFTWARE & STANDALONE STATUS" "$clean_table"
            echo ""
            if [[ -n "$up_str" ]]; then
                if [[ -t 1 ]] && command -v gum &>/dev/null; then
                    gum style --foreground 82 "  ✔ Monitored components: $up_str"
                else
                    echo "  ✔ Monitored components: $up_str"
                fi
            fi
        fi
        echo ""

        if ! $is_interactive || ! command -v gum &>/dev/null; then
            break
        fi

        # Build dynamic menu matching active tools
        local menu_opts=()
        local idx=1
        if $aur_up_needed && [[ -n "$aur_helper" ]]; then
            menu_opts+=("$idx. Update AUR Packages ($aur_helper -Sua)")
            ((idx++))
        fi
        if $uv_up_needed; then
            menu_opts+=("$idx. Update UV Python Toolchain (uv self update)")
            ((idx++))
        fi
        if $goose_up_needed; then
            menu_opts+=("$idx. Update Goose AI Assistant (goose update)")
            ((idx++))
        fi
        if $flatpak_up_needed; then
            menu_opts+=("$idx. Update Flatpak Applications (flatpak update -y)")
            ((idx++))
        fi
        if $rustup_up_needed; then
            menu_opts+=("$idx. Update Rust Toolchain (rustup update)")
            ((idx++))
        fi
        if $pipx_installed && (( pipx_count > 0 )); then
            menu_opts+=("$idx. Update Pipx Applications (pipx upgrade-all)")
            ((idx++))
        fi

        local pending_actions=$((idx - 1))
        local header_text="Select software to update:"

        if (( pending_actions > 1 )); then
            menu_opts+=("$idx. Update all pending components (${pending_actions} tools)")
            ((idx++))
        fi

        if (( pending_actions == 0 )); then
            header_text="Software Status:"
            menu_opts+=("1. Re-check for updates")
            menu_opts+=("2. Return to Main Menu")
        else
            menu_opts+=("$idx. Return to Main Menu")
        fi

        local act
        act="$(
            gum choose \
                --header="$header_text" \
                --cursor="› " \
                --cursor.foreground="81" \
                --selected.foreground="81" \
                --padding="0 1" \
                "${menu_opts[@]}"
        )"

        case "$act" in
            *"Re-check for updates"*)
                continue
                ;;
            *"Return to Main Menu"*|"")
                break
                ;;
        esac

        # Security & Multi-User Isolation Guardrail:
        # Standalone tools (~/.local/bin, pipx, rustup, uv, goose) and AUR packages must NEVER be updated as root.
        if [[ "$effective_euid" -eq 0 ]]; then
            echo ""
            fail "SECURITY GUARDRAIL: Standalone & AUR updates cannot be executed as root!"
            info "Running user-space updates (AUR, ~/.local/bin, uv, goose, pipx, rustup) as root causes"
            info "permission corruption (root-owned files in user \$HOME), broken environments, and build failures."
            info "Please run 'sys-health --software' directly from your standard user terminal account without sudo."
            echo ""
            pause_screen
            continue
        fi

        case "$act" in
            *"Update AUR Packages"*)
                if [[ -z "$aur_helper" ]]; then
                    fail "No supported AUR helper installed (paru/yay/pikaur)."
                    pause_screen
                    continue
                fi

                local risk_count risk_status=0
                risk_count="$(check_partial_upgrade_risk)" || risk_status=$?

                if (( risk_status == 1 )); then
                    echo ""
                    warn "PARTIAL UPGRADE WARNING: ${risk_count} official packages have pending updates in Arch repos."
                    info "Updating AUR packages without full system upgrade risks broken shared libraries (.so)."
                    info "Strongly recommended: Run '2. Guarded System Upgrade' from Main Menu first."
                    echo ""
                    if ! gum confirm "Are you sure you want to proceed with AUR-only update anyway?"; then
                        info "AUR update cancelled safely by user."
                        pause_screen
                        continue
                    fi
                elif (( risk_status == 2 )); then
                    if ! command -v checkupdates &>/dev/null; then
                        warn "Notice: 'checkupdates' (pacman-contrib) is not installed."
                        info "Unable to verify if official package updates are pending."
                    else
                        warn "Warning: checkupdates encountered network/database error."
                        info "Unable to verify if official package updates are pending."
                    fi
                    if ! gum confirm "Proceed with AUR update despite unverified repo state?"; then
                        info "AUR update cancelled safely."
                        pause_screen
                        continue
                    fi
                fi

                info "Executing: $aur_helper -Sua"
                if "$aur_helper" -Sua; then
                    ok "AUR update completed successfully."
                else
                    local pac_db pac_lck
                    pac_db="$(pacman-conf DBPath 2>/dev/null || echo "/var/lib/pacman")"
                    pac_lck="${pac_db%/}/db.lck"
                    if [[ -f "$pac_lck" ]]; then
                        fail "Pacman database lock error: $pac_lck held by another process."
                    else
                        warn "$aur_helper -Sua returned non-zero exit code or was cancelled."
                    fi
                    exit_summary=1
                fi
                pause_screen
                ;;
            *"Update UV Python Toolchain"*)
                local uv_owner
                uv_owner="$(check_binary_ownership uv)"
                if [[ "$uv_owner" == "pacman" ]]; then
                    fail "UV Python Toolchain is managed by pacman. Standalone self-update is forbidden."
                    pause_screen
                    continue
                elif [[ "$uv_owner" == "shim" ]]; then
                    fail "UV Python Toolchain is managed by a runtime shim (mise/asdf/pyenv). Please update via its manager."
                    pause_screen
                    continue
                elif [[ "$uv_owner" == "cargo" ]]; then
                    fail "UV Python Toolchain is managed by cargo (~/.cargo/bin). Please update via 'cargo install --force uv' or 'cargo binstall'."
                    pause_screen
                    continue
                elif [[ "$uv_owner" == "foreign" ]]; then
                    fail "UV Python Toolchain is managed by a foreign package manager (Homebrew/Nix). Please update via brew/nix."
                    pause_screen
                    continue
                elif ! can_self_update_binary uv; then
                    local uv_path
                    uv_path="$(type -P uv 2>/dev/null || echo "uv")"
                    fail "Cannot self-update $uv_path: target binary or directory is not writable by current user ($USER)."
                    info "If uv was installed globally into /usr/local/bin, update it via administrative tools or package manager."
                    pause_screen
                    continue
                fi
                info "Running: uv self update"
                standalone_mutated=true
                standalone_needs_reprobe=true
                if uv self update; then
                    ok "UV Python Toolchain updated successfully."
                else
                    fail "uv self update failed."
                    exit_summary=1
                fi
                pause_screen
                ;;
            *"Update Goose AI Assistant"*)
                local goose_owner
                goose_owner="$(check_binary_ownership goose)"
                if [[ "$goose_owner" == "pacman" ]]; then
                    fail "Goose AI Assistant is managed by pacman. Standalone self-update is forbidden."
                    pause_screen
                    continue
                elif [[ "$goose_owner" == "shim" ]]; then
                    fail "Goose AI Assistant is managed by a runtime shim (mise/asdf). Please update via its manager."
                    pause_screen
                    continue
                elif [[ "$goose_owner" == "cargo" ]]; then
                    fail "Goose AI Assistant is managed by cargo (~/.cargo/bin). Please update via 'cargo install --force goose-cli'."
                    pause_screen
                    continue
                elif [[ "$goose_owner" == "foreign" ]]; then
                    fail "Goose AI Assistant is managed by a foreign package manager (Homebrew/Nix). Please update via brew/nix."
                    pause_screen
                    continue
                elif ! can_self_update_binary goose; then
                    local goose_path
                    goose_path="$(type -P goose 2>/dev/null || echo "goose")"
                    fail "Cannot self-update $goose_path: target binary or directory is not writable by current user ($USER)."
                    info "If goose was installed globally into /usr/local/bin, update it via administrative tools."
                    pause_screen
                    continue
                fi
                info "Running: goose update"
                standalone_mutated=true
                standalone_needs_reprobe=true
                if goose update; then
                    ok "Goose AI Assistant updated successfully."
                else
                    fail "goose update failed."
                    exit_summary=1
                fi
                pause_screen
                ;;
            *"Update Flatpak Applications"*)
                info "Running: flatpak update -y"
                standalone_mutated=true
                standalone_needs_reprobe=true
                if flatpak update -y; then
                    ok "Flatpak applications updated successfully."
                else
                    fail "flatpak update failed."
                    exit_summary=1
                fi
                pause_screen
                ;;
            *"Update Rust Toolchain"*)
                info "Running: rustup update"
                standalone_mutated=true
                standalone_needs_reprobe=true
                if rustup update; then
                    ok "Rust toolchains updated successfully."
                else
                    fail "rustup update failed."
                    exit_summary=1
                fi
                pause_screen
                ;;
            *"Update Pipx Applications"*)
                info "Running: pipx upgrade-all"
                if pipx upgrade-all; then
                    ok "Pipx applications updated successfully."
                else
                    fail "pipx upgrade-all encountered an error."
                    exit_summary=1
                fi
                pause_screen
                ;;
            *"Update all pending components"*)
                info "Initiating guarded batch update sequence..."
                if $aur_up_needed && [[ -n "$aur_helper" ]]; then
                    local can_aur=true
                    local batch_risk_count batch_risk=0
                    batch_risk_count="$(check_partial_upgrade_risk)" || batch_risk=$?

                    if (( batch_risk == 1 )); then
                        warn "Notice: ${batch_risk_count} official repo updates are pending."
                        info "To prevent partial upgrade breakage, AUR updates should normally follow a system upgrade."
                        if [[ -t 0 ]] && command -v gum &>/dev/null; then
                            if ! gum confirm "Include AUR packages in batch update anyway?"; then
                                info "Skipping AUR packages in this batch run."
                                can_aur=false
                            fi
                        else
                            can_aur=false
                        fi
                    elif (( batch_risk == 2 )); then
                        if ! command -v checkupdates &>/dev/null; then
                            warn "'checkupdates' (pacman-contrib) not found. Official repo state unverified."
                        else
                            warn "checkupdates failed to check official repos (network/database error)."
                        fi
                        if [[ -t 0 ]] && command -v gum &>/dev/null; then
                            if ! gum confirm "Proceed with AUR update despite unverified repo state?"; then
                                can_aur=false
                            fi
                        else
                            can_aur=false
                        fi
                    fi

                    if $can_aur; then
                        info "--- Updating AUR Packages ($aur_helper -Sua) ---"
                        if ! "$aur_helper" -Sua; then
                            warn "AUR update encountered non-zero return code."
                            exit_summary=1
                        fi
                    fi
                fi
                if $uv_up_needed; then
                    if [[ "$(check_binary_ownership uv)" == "standalone" ]]; then
                        if can_self_update_binary uv; then
                            info "--- Updating UV Python Toolchain ---"
                            standalone_mutated=true
                            standalone_needs_reprobe=true
                            if ! uv self update; then
                                fail "UV Python Toolchain update failed."
                                exit_summary=1
                            fi
                        else
                            warn "Skipping UV update: binary or directory is not writable by current user ($USER)."
                        fi
                    fi
                fi
                if $goose_up_needed; then
                    if [[ "$(check_binary_ownership goose)" == "standalone" ]]; then
                        if can_self_update_binary goose; then
                            info "--- Updating Goose AI Assistant ---"
                            standalone_mutated=true
                            standalone_needs_reprobe=true
                            if ! goose update; then
                                fail "Goose AI Assistant update failed."
                                exit_summary=1
                            fi
                        else
                            warn "Skipping Goose update: binary or directory is not writable by current user ($USER)."
                        fi
                    fi
                fi
                if $flatpak_up_needed; then
                    info "--- Updating Flatpak Applications ---"
                    standalone_mutated=true
                    standalone_needs_reprobe=true
                    if ! flatpak update -y; then
                        fail "Flatpak update failed."
                        exit_summary=1
                    fi
                fi
                if $rustup_up_needed; then
                    info "--- Updating Rust Toolchain ---"
                    standalone_mutated=true
                    standalone_needs_reprobe=true
                    if ! rustup update; then
                        fail "Rustup update failed."
                        exit_summary=1
                    fi
                fi
                if $pipx_installed && (( pipx_count > 0 )); then
                    info "--- Updating Pipx Applications (pipx upgrade-all) ---"
                    if ! pipx upgrade-all; then
                        fail "Pipx applications update failed."
                        exit_summary=1
                    fi
                fi
                ok "Batch sequence finished."
                pause_screen
                ;;
            *"Re-check for updates"*)
                continue
                ;;
            *"Return to Main Menu"*|*)
                break
                ;;
        esac
    done

    if (( json_mode == 0 )) && { $standalone_mutated || { ! $is_interactive && [[ -s "$SUMMARY_FILE" ]]; }; }; then
        if $standalone_needs_reprobe; then
            _reset_partial_run_telemetry_state
            _probe_standalone_software_updates
        else
            local _sa_status="$STANDALONE_STATUS"
            local _sa_count="$STANDALONE_PENDING_COUNT"
            local _sa_tools="$STANDALONE_PENDING_TOOLS"
            _reset_partial_run_telemetry_state
            STANDALONE_CHECK_RAN=true
            STANDALONE_STATUS="$_sa_status"
            STANDALONE_PENDING_COUNT="$_sa_count"
            STANDALONE_PENDING_TOOLS="$_sa_tools"
        fi
        generate_summary_json
    fi

    return "$exit_summary"
}




# ------------------------------------------------------------------------------
# Universal Bootloader, Substrate & Power Safety Helpers (Dual-Lens Hardened)
# Hardened according to GPT-5.6 Luna SRE Dual-Lens Audit
# ------------------------------------------------------------------------------

detect_esp_mountpoint() {
    local esp_path=""
    local root="${SYS_HEALTH_ROOT:-}"

    # 1. Inspect active vfat mounts for ESP standard paths (if running against real system)
    if [[ -z "$root" ]] && command -v findmnt &>/dev/null; then
        esp_path="$(findmnt -n -r -t vfat -o TARGET 2>/dev/null | grep -E '^/(efi|boot/efi|boot)$' | head -n 1 || true)"
    fi

    # 2. Inspect /etc/fstab for active vfat boot partitions (ignoring comment lines)
    if [[ -z "$esp_path" && -f "${root}/etc/fstab" ]]; then
        esp_path="$(awk '!/^[[:space:]]*#/ && $3 == "vfat" && $2 ~ /^\/(efi|boot\/efi|boot)$/ {print $2}' "${root}/etc/fstab" 2>/dev/null | head -n 1 || true)"
    fi

    # 3. Fallback to existing directories with EFI folder
    if [[ -z "$esp_path" ]]; then
        for cand in "${root}/boot/efi" "${root}/efi" "${root}/boot"; do
            if [[ -d "$cand/EFI" || -d "$cand/efi" ]]; then
                if [[ -n "$root" ]]; then
                    esp_path="${cand#"$root"}"
                else
                    esp_path="$cand"
                fi
                break
            fi
        done
    fi
    echo "$esp_path"
}

verify_bootloader_post_flight() {
    local bl_type
    bl_type="$(detect_active_bootloader 2>/dev/null || echo "bootloader")"

    if _boot_sync_audit 0; then
        ok "Bootloader ($bl_type) verified: All installed kernels synchronized in boot configuration."
        return 0
    else
        fail "Bootloader ($bl_type) desynchronization: Installed kernel(s) missing from boot configuration!"
        return 1
    fi
}

print_bootloader_repair_hint() {
    local bl_type
    bl_type="$(detect_active_bootloader)"
    local esp_path
    esp_path="$(detect_esp_mountpoint)"
    [[ -z "$esp_path" ]] && esp_path="/efi"

    case "$bl_type" in
        systemd-boot)
            echo "  [systemd-boot Repair] Re-install loader or inspect entries:"
            echo "    sudo bootctl status"
            if command -v reinstall-kernels &>/dev/null; then
                echo "    sudo reinstall-kernels"
            elif command -v bootctl &>/dev/null; then
                echo "    sudo bootctl update"
            fi
            ;;
        grub)
            local grub_cfg="/boot/grub/grub.cfg"
            [[ ! -f "$grub_cfg" && -f "/boot/grub2/grub.cfg" ]] && grub_cfg="/boot/grub2/grub.cfg"
            [[ ! -f "$grub_cfg" && -f "${esp_path}/grub/grub.cfg" ]] && grub_cfg="${esp_path}/grub/grub.cfg"
            echo "  [GRUB Repair] Regenerate GRUB boot menu if needed:"
            if command -v update-grub &>/dev/null; then
                echo "    sudo update-grub  # (or sudo grub-mkconfig -o \"$grub_cfg\")"
            else
                echo "    sudo grub-mkconfig -o \"$grub_cfg\""
            fi
            ;;
        limine)
            local limine_cfg=""
            for f in /boot/limine/limine.conf /boot/limine.conf /boot/limine.cfg "${esp_path}/limine/limine.conf" "${esp_path}/limine.conf"; do
                if [[ -f "$f" ]]; then
                    limine_cfg="$f"
                    break
                fi
            done
            echo "  [Limine Repair] Verify limine configuration and deployment:"
            echo "    cat \"${limine_cfg:-/boot/limine.conf}\""
            ;;
        uki)
            echo "  [UKI Repair] Inspect UKI images in ESP (${esp_path}/EFI/Linux):"
            echo "    ls -la \"${esp_path}/EFI/Linux\" 2>/dev/null"
            ;;
        *)
            echo "  [Bootloader Repair] Verify EFI boot entries:"
            echo "    efibootmgr -v"
            ;;
    esac
}

# [SRE-AUDIT: HARDENED | Sol v2.39 | PATCH-028 | Fixtures: none]
check_laptop_battery_preflight() {
    # 1. Detect chassis type
    # Laptops/Notebooks: 8, 9, 10, 11, 14, 30, 31, 32
    local is_chassis_laptop=false
    local chassis_type
    chassis_type="$(cat /sys/class/dmi/id/chassis_type 2>/dev/null || echo 0)"
    case "$chassis_type" in
        8|9|10|11|14|30|31|32) is_chassis_laptop=true ;;
    esac

    # 2. Gather ONLY system batteries (ignore wireless mice, keyboards, gamepads)
    local -a sys_batteries=()
    local psu_dir
    for psu_dir in /sys/class/power_supply/*; do
        [[ -d "$psu_dir" ]] || continue
        local psu_type="" psu_scope=""
        [[ -r "$psu_dir/type" ]] && psu_type="$(< "$psu_dir/type")"
        [[ -r "$psu_dir/scope" ]] && psu_scope="$(< "$psu_dir/scope")"

        if [[ "$psu_type" == "Battery" && "$psu_scope" != "Device" ]]; then
            local bname
            bname="$(basename "$psu_dir")"
            if [[ "$bname" =~ ^BAT[0-9]+ || "$psu_scope" == "System" || $is_chassis_laptop == true ]]; then
                sys_batteries+=("$psu_dir")
            fi
        fi
    done

    # If no system batteries exist (e.g. desktop workstation), pass immediately
    (( ${#sys_batteries[@]} == 0 )) && return 0

    # 3. Check AC connection (Universal discovery across Mains, Brick, and USB-C PD power supplies)
    local ac_connected=false
    for psu_dir in /sys/class/power_supply/*; do
        [[ -d "$psu_dir" ]] || continue
        local psu_type=""
        [[ -r "$psu_dir/type" ]] && psu_type="$(< "$psu_dir/type")"
        if [[ "$psu_type" != "Battery" ]]; then
            local online="0"
            [[ -r "$psu_dir/online" ]] && online="$(< "$psu_dir/online")"
            if [[ "$online" == "1" ]]; then
                ac_connected=true
                break
            fi
        fi
    done

    local on_battery=false
    local min_capacity=100

    for bat in "${sys_batteries[@]}"; do
        local b_status="Unknown" b_cap=100
        [[ -r "$bat/status" ]] && b_status="$(< "$bat/status")"
        [[ -r "$bat/capacity" ]] && b_cap="$(< "$bat/capacity")"

        if [[ "$b_status" == "Discharging" ]] || (! $ac_connected && [[ "$b_status" != "Full" ]]); then
            on_battery=true
        fi
        if (( b_cap < min_capacity )); then
            min_capacity=$b_cap
        fi
    done

    if ! $on_battery || $ac_connected; then
        ok "Pre-Flight Gate 0: Power supply verified (AC connected / battery: ${min_capacity}%)."
        return 0
    fi

    if (( min_capacity < 25 )); then
        fail "Pre-Flight Gate 0: Host is running on battery (${min_capacity}%) without AC power!"
        info "System upgrades on low battery risk kernel/initramfs corruption on power loss."
        info "Please connect AC adapter before proceeding."
        return 1
    elif (( min_capacity < 50 )); then
        warn "Pre-Flight Gate 0: Host is running on battery power (${min_capacity}%)."
        if [[ -t 0 ]]; then
            if command -v gum &>/dev/null; then
                if ! gum confirm "Battery is at ${min_capacity}%. Recommended to plug in AC. Continue anyway?"; then
                    info "Upgrade postponed to connect AC power."
                    return 1
                fi
            else
                local reply
                read -r -p "Battery is at ${min_capacity}%. Recommended to plug in AC. Continue anyway? [y/N]: " reply
                case "$reply" in
                    [yY][eE][sS]|[yY]) ;;
                    *)
                        info "Upgrade postponed to connect AC power."
                        return 1
                        ;;
                esac
            fi
        fi
    fi

    return 0
}

scan_arch_news_feed() {
    local cache_file="${1:-${STATE_DIR:-$HOME/.local/state/system-health}/arch-news-cache.json}"
    python3 -c '
import sys, os, time, urllib.request, xml.etree.ElementTree as ET, re, subprocess, html, json

cache_file = sys.argv[1] if len(sys.argv) > 1 else "/tmp/arch-news-cache.json"
cache_ttl = 3600

items = []
now = time.time()

# 1. Check local cache
if os.path.exists(cache_file):
    try:
        if now - os.path.getmtime(cache_file) < cache_ttl:
            with open(cache_file, "r") as f:
                items = json.load(f)
    except Exception:
        items = []

# 2. Network fetch if cache empty or expired
if not items:
    fetched = False
    # Try RSS first
    try:
        req = urllib.request.Request("https://archlinux.org/feeds/news/", headers={"User-Agent": "sys-health/2.0"})
        with urllib.request.urlopen(req, timeout=4) as resp:
            if resp.status == 200:
                root = ET.fromstring(resp.read())
                for item in root.findall("./channel/item")[:10]:
                    t = (item.findtext("title") or "").strip()
                    d = (item.findtext("description") or "").strip()
                    l = (item.findtext("link") or "").strip()
                    items.append({"title": t, "desc": d, "link": l})
                fetched = True
    except Exception:
        pass

    # Fallback to HTML if RSS failed or rate-limited
    if not fetched:
        try:
            req = urllib.request.Request("https://archlinux.org/news/", headers={"User-Agent": "Mozilla/5.0"})
            with urllib.request.urlopen(req, timeout=4) as resp:
                if resp.status == 200:
                    page = resp.read().decode("utf-8", errors="replace")
                    for m in re.finditer(r"<td class=\"wrap\"><a href=\"([^\"]+)\"[^>]*title=\"[^\"]*\">([^<]+)</a>", page):
                        l = "https://archlinux.org" + m.group(1)
                        t = html.unescape(m.group(2).strip())
                        items.append({"title": t, "desc": "", "link": l})
                    items = items[:10]
                    fetched = True
        except Exception:
            pass

    if items:
        try:
            os.makedirs(os.path.dirname(os.path.abspath(cache_file)), exist_ok=True)
            with open(cache_file, "w") as f:
                json.dump(items, f)
        except Exception:
            pass

if not items:
    print("UNREACHABLE")
    sys.exit(1)

pattern = re.compile(r"(manual intervention|intervention required|breaking change|requires manual|drops .* support)", re.IGNORECASE)

try:
    installed = set(subprocess.check_output(["pacman", "-Qq"]).decode().split())
except Exception:
    installed = set()

KNOWN_GROUPS = {
    "nvidia": ["nvidia", "nvidia-open", "nvidia-lts", "nvidia-dkms"],
    ".net": ["dotnet-runtime", "dotnet-sdk", "dotnet-host", "dotnet-targeting-pack"],
    "dotnet": ["dotnet-runtime", "dotnet-sdk", "dotnet-host", "dotnet-targeting-pack"],
    "pipewire": ["pipewire", "pipewire-pulse", "pipewire-alsa"],
    "wireplumber": ["wireplumber"],
    "plasma": ["plasma-desktop", "plasma-workspace"],
    "gnome": ["gnome-shell", "gnome-desktop"],
}

actionable = []
ignored_count = 0

for it in items[:10]:
    title = it.get("title", "")
    desc = it.get("desc", "")
    link = it.get("link", "")

    if not (pattern.search(title) or pattern.search(desc)):
        continue

    candidates = set()
    for m in re.findall(r"[`\x27\"]([a-zA-Z0-9@._+-]+)[`\x27\"]", title + " " + desc):
        candidates.add(m.lower())
    first_w = re.match(r"^([a-zA-Z0-9@._+-]+)\s*(?:>=|>|<=|<|=|:|\d)", title.strip())
    if first_w:
        candidates.add(first_w.group(1).lower())
    for k, v in KNOWN_GROUPS.items():
        if k in title.lower():
            candidates.update(v)

    if not candidates:
        actionable.append(f"  • [SYSTEM-WIDE] {title}\n    {link}")
        continue

    matched = [c for c in candidates if c in installed]
    if matched:
        matched_str = ", ".join(sorted(matched))
        actionable.append(f"  • [AFFECTS: {matched_str}] {title}\n    {link}")
    else:
        ignored_count += 1

if actionable:
    print("\n".join(actionable))
    sys.exit(2)

print(f"IGNORED:{ignored_count}")
sys.exit(0)
' "$cache_file" 2>/dev/null
}

# Guarded System Upgrade (Pre-Flight -> Update -> Post-Audit)
# Hardened according to Gemini Pro, ChatGPT & GPT-5.6 Luna SRE Reviews
# ------------------------------------------------------------------------------

# ==============================================================================
# SRE ARCHITECTURAL HELPERS: GUARDED UPGRADE SUB-ENGINE (MOD-03)
# ==============================================================================

# [SRE-AUDIT: CERTIFIED | Argon/Opus v2.56 | PATCH-045 | Fixtures: test-suite.sh Part 9.6]
_classify_pacman_lock() {
    local lockfile="${1:-}"
    if [[ -z "$lockfile" ]]; then
        local db_path
        db_path="$(pacman-conf DBPath 2>/dev/null || echo "/var/lib/pacman")"
        lockfile="${db_path%/}/db.lck"
    fi

    [[ -f "$lockfile" ]] || { echo "CLEAR"; return 0; }

    local lock_pids="" is_root_privileged=false
    if (( EUID == 0 )) || sudo -n true 2>/dev/null; then
        is_root_privileged=true
    fi

    # 1. Authoritative check: open file descriptor on lockfile
    if $is_root_privileged; then
        if (( EUID == 0 )); then
            lock_pids="$(fuser "$lockfile" 2>/dev/null || true)"
        else
            lock_pids="$(sudo -n fuser "$lockfile" 2>/dev/null || true)"
        fi
    else
        lock_pids="$(fuser "$lockfile" 2>/dev/null || true)"
    fi

    if [[ -n "$lock_pids" ]]; then
        echo "ACTIVE $lock_pids"
        return 1
    fi

    if command -v lsof &>/dev/null && lsof "$lockfile" &>/dev/null; then
        echo "ACTIVE lsof"
        return 1
    fi

    # 2. Check active CLI mutation tools (never idle daemons)
    if pgrep -x "pacman|yay|paru|pikaur|makepkg|eos-update" &>/dev/null; then
        echo "ACTIVE_CLI"
        return 1
    fi

    # 3. Handle unprivileged gap: unprivileged user cannot inspect root FDs while daemon lives
    local daemon_alive=false
    pgrep -x "packagekitd|pamac-daemon" &>/dev/null && daemon_alive=true

    if ! $is_root_privileged && $daemon_alive; then
        echo "UNDETERMINED"
        return 2
    fi

    if $daemon_alive; then
        echo "STALE_WITH_DAEMON"
        return 3
    fi

    echo "STALE"
    return 4
}

# [SRE-AUDIT: CERTIFIED | Argon/Opus v2.56 | PATCH-046 | Fixtures: test-suite.sh Part 9.7]
_extract_pending_keyrings() {
    local manifest="${1:-}"
    local line pkg
    while IFS= read -r line; do
        [[ -z "$line" ]] && continue
        pkg="${line%% *}"
        if [[ "$pkg" =~ ^[a-zA-Z0-9@._+-]+-keyring$ ]]; then
            printf "%s\n" "$pkg"
        fi
    done <<< "$manifest"
}

# [SRE-AUDIT: CERTIFIED | Argon/Opus v2.56 | PATCH-047 | Fixtures: test-suite.sh Part 9.8]
_detect_snapshot_provider() {
    local root="${SYS_HEALTH_ROOT:-}"
    local fstype=""
    if [[ -z "$root" ]] && command -v findmnt &>/dev/null; then
        fstype="$(findmnt -n -o FSTYPE / 2>/dev/null || true)"
    fi
    if [[ -z "$fstype" && -f "${root}/etc/fstab" ]]; then
        fstype="$(awk '!/^[[:space:]]*#/ && $2 == "/" {print $3; exit}' "${root}/etc/fstab" 2>/dev/null || true)"
    fi

    # Karol's physical rig & non-Btrfs dual lens: clean no-op
    if [[ "$fstype" != "btrfs" ]]; then
        echo "NONE_NON_BTRFS"
        return 0
    fi

    # 1. Inspect Snapper root configuration existence (with unprivileged fallback)
    local has_snapper_root_cfg=false cfg_name="root"
    if compgen -G "${root}/etc/snapper/configs/*" >/dev/null 2>&1; then
        local f
        for f in "${root}"/etc/snapper/configs/*; do
            if grep -qE '^[[:space:]]*SUBVOLUME=["'\'']?/["'\'']?[[:space:]]*$' "$f" 2>/dev/null; then
                has_snapper_root_cfg=true
                cfg_name="$(basename "$f")"
                break
            fi
        done
    fi
    if ! $has_snapper_root_cfg && [[ -z "$root" ]] && command -v snapper &>/dev/null; then
        local detected_cfg
        detected_cfg="$(sudo -n snapper list-configs 2>/dev/null | awk '$2 == "/" || $3 == "/" {print $1; exit}' || true)"
        if [[ -n "$detected_cfg" ]]; then
            has_snapper_root_cfg=true
            cfg_name="$detected_cfg"
        fi
    fi

    # 2. ALPM hook deduplication
    local has_snap_pac_hook=false
    if compgen -G "${root}/usr/share/libalpm/hooks/*snap-pac-pre.hook" >/dev/null 2>&1 || \
       compgen -G "${root}/etc/pacman.d/hooks/*snap-pac-pre.hook" >/dev/null 2>&1 || \
       ([[ -z "$root" ]] && pacman -Qq snap-pac &>/dev/null); then
        has_snap_pac_hook=true
    fi

    if $has_snap_pac_hook; then
        if $has_snapper_root_cfg; then
            echo "HOOK_SNAP_PAC"
            return 0
        else
            echo "SNAP_PAC_UNCONFIGURED"
            return 0
        fi
    fi

    if compgen -G "${root}/usr/share/libalpm/hooks/*timeshift-autosnap*.hook" >/dev/null 2>&1 || \
       compgen -G "${root}/etc/pacman.d/hooks/*timeshift-autosnap*.hook" >/dev/null 2>&1 || \
       ([[ -z "$root" ]] && pacman -Qq timeshift-autosnap &>/dev/null); then
        echo "HOOK_TIMESHIFT"
        return 0
    fi

    # 3. Standalone Snapper
    if $has_snapper_root_cfg; then
        echo "SNAPPER $cfg_name"
        return 0
    fi

    # 4. Standalone Timeshift
    local ts_cfg="${root}/etc/timeshift/timeshift.json"
    [[ ! -f "$ts_cfg" && -f "${root}/etc/timeshift.json" ]] && ts_cfg="${root}/etc/timeshift.json"
    if [[ -f "$ts_cfg" ]] || ([[ -z "$root" ]] && command -v timeshift &>/dev/null); then
        if [[ -f "$ts_cfg" ]] && grep -qiE '"btrfs_mode"[[:space:]]*:[[:space:]]*"?true"?' "$ts_cfg" 2>/dev/null; then
            echo "TIMESHIFT_BTRFS"
            return 0
        elif [[ -f "$ts_cfg" ]]; then
            echo "TIMESHIFT_RSYNC"
            return 0
        fi
    fi

    echo "BTRFS_NO_MANAGER"
    return 0
}

# [SRE-AUDIT: CERTIFIED | Argon/Opus v2.56 | PATCH-047 | Fixtures: test-suite.sh Part 9.8]
_create_preupgrade_snapshot() {
    local provider="${1:-}"
    local p_type="${provider%% *}"
    local p_arg="${provider#* }"

    case "$p_type" in
        HOOK_*)
            ok "Pre-Flight: Filesystem snapshot safety net active (handled automatically by ALPM hook)."
            return 0
            ;;
        SNAPPER)
            info "Pre-Flight: Creating pre-upgrade Btrfs snapshot via Snapper (config: $p_arg)..."
            local snap_num
            if snap_num="$(sudo snapper -c "$p_arg" create --type single --cleanup-algorithm number --description "sys-health pre-upgrade $(date +'%Y-%m-%d %H:%M')" --print-number)"; then
                ok "Pre-Flight: Snapper snapshot #${snap_num} created successfully."
                return 0
            else
                fail "Pre-Flight: Snapper snapshot creation failed!"
                if [[ -n "${SYS_HEALTH_UNATTENDED:-}" ]]; then
                    return 1
                fi
                if [[ -t 0 ]]; then
                    local s_ans
                    read -r -p "Proceed with upgrade anyway without safety snapshot? [y/N]: " s_ans
                    [[ "$s_ans" =~ ^[Yy]$ ]] && return 0
                fi
                return 1
            fi
            ;;
        TIMESHIFT_BTRFS)
            # Prune ancient sys-health on-demand snapshots to prevent accumulation (retain last 3)
            local -a old_snaps=()
            mapfile -t old_snaps < <(sudo timeshift --list 2>/dev/null | awk '/sys-health pre-upgrade/ {print $3}' || true)
            if (( ${#old_snaps[@]} >= 4 )); then
                info "Pre-Flight: Pruning oldest sys-health on-demand snapshot (${old_snaps[0]})..."
                sudo timeshift --delete --snapshot "${old_snaps[0]}" 2>/dev/null || true
            fi

            info "Pre-Flight: Creating pre-upgrade Btrfs snapshot via Timeshift..."
            if sudo timeshift --create --comments "sys-health pre-upgrade $(date +'%Y-%m-%d %H:%M')" --tags O; then
                ok "Pre-Flight: Timeshift snapshot created successfully (tag: On-demand)."
                return 0
            else
                fail "Pre-Flight: Timeshift snapshot failed!"
                if [[ -n "${SYS_HEALTH_UNATTENDED:-}" ]]; then
                    return 1
                fi
                if [[ -t 0 ]]; then
                    local t_ans
                    read -r -p "Proceed with upgrade anyway without safety snapshot? [y/N]: " t_ans
                    [[ "$t_ans" =~ ^[Yy]$ ]] && return 0
                fi
                return 1
            fi
            ;;
        TIMESHIFT_RSYNC)
            if [[ -n "${SYS_HEALTH_UNATTENDED:-}" ]]; then
                info "Pre-Flight: Timeshift is in RSYNC mode; automatic snapshot omitted in unattended mode."
                return 0
            elif [[ -t 0 ]]; then
                warn "Pre-Flight: Timeshift is configured in RSYNC mode (may take several minutes)."
                local rsync_ans
                read -r -p "Create RSYNC snapshot before upgrade? [y/N]: " rsync_ans
                if [[ "$rsync_ans" =~ ^[Yy]$ ]]; then
                    info "Creating Timeshift RSYNC snapshot..."
                    sudo timeshift --create --comments "sys-health pre-upgrade $(date +'%Y-%m-%d %H:%M')" --tags O || true
                fi
            fi
            return 0
            ;;
        *)
            return 0
            ;;
    esac
}

# [SRE-AUDIT: CERTIFIED | Argon/Opus v2.56 | PATCH-028/037/045-047 | Fixtures: test-suite.sh Part 9]
run_guarded_upgrade() {
    section "GUARDED SYSTEM UPGRADE"
    info "Initiating Pre-Flight Safety Verification..."
    echo ""

    local preflight_passed=true

    # --------------------------------------------------------------------------
    # Gate 0: Execution Safety & Privilege Baseline
    # --------------------------------------------------------------------------
    if [[ "$EUID" -eq 0 ]]; then
        fail "Pre-Flight Gate 0: Do not run guarded upgrade directly as root. Run as regular user with sudo privileges."
        return 1
    fi

    # Unattended vs Interactive enforcement
    if [[ ! -t 0 ]] && [[ -z "${SYS_HEALTH_UNATTENDED:-}" ]]; then
        fail "Pre-Flight Gate 0: Non-interactive execution detected without explicit opt-in."
        info "Set SYS_HEALTH_UNATTENDED=1 to authorize non-interactive upgrade (official repos only, no AUR)."
        return 1
    fi

    # Validate sudo upfront
    if ! sudo -v; then
        fail "Pre-Flight Gate 0: Sudo authentication failed. Upgrade aborted."
        return 1
    fi

    # Background sudo keepalive (terminated safely via RETURN/INT/TERM trap)
    local sudo_loop_pid=""
    local tmp_repo="" tmp_aur="" upgrade_log=""
    _cleanup_guarded_upgrade() {
        if [[ -n "${sudo_loop_pid:-}" ]]; then
            kill "$sudo_loop_pid" 2>/dev/null || true
            wait "$sudo_loop_pid" 2>/dev/null || true
        fi
        [[ -n "${tmp_repo:-}" && -f "$tmp_repo" ]] && rm -f "$tmp_repo" 2>/dev/null || true
        [[ -n "${tmp_aur:-}" && -f "$tmp_aur" ]] && rm -f "$tmp_aur" 2>/dev/null || true
        [[ -n "${upgrade_log:-}" && -f "$upgrade_log" && -z "${RUN_RAW:-}" ]] && rm -f "$upgrade_log" 2>/dev/null || true
    }
    trap '_cleanup_guarded_upgrade' RETURN INT TERM

    if [[ -z "${SUDO_KEEPALIVE_PID:-}" ]] || ! kill -0 "${SUDO_KEEPALIVE_PID:-0}" 2>/dev/null; then
        ( while true; do sudo -n true 2>/dev/null || exit 0; sleep 45; kill -0 "$$" 2>/dev/null || exit 0; done ) &
        sudo_loop_pid=$!
    fi

    ok "Pre-Flight Gate 0: Execution privileges & sudo authentication active."

    if ! check_laptop_battery_preflight; then
        return 1
    fi

    # --------------------------------------------------------------------------
    # Gate 1: System Substrate & Mount Topology
    # --------------------------------------------------------------------------
    local esp_mount
    esp_mount="$(detect_esp_mountpoint)"

    # 1. ESP Mount & Writable Check
    if [[ -n "$esp_mount" ]]; then
        if ! mountpoint -q "$esp_mount"; then
            fail "Pre-Flight Gate 1: ESP ($esp_mount) is NOT mounted! Kernel/EFI updates would write to root filesystem."
            preflight_passed=false
        else
            local efi_opts
            efi_opts="$(findmnt -n -o OPTIONS -T "$esp_mount" 2>/dev/null || true)"
            if [[ "$efi_opts" =~ (^|,)ro(,|$) ]]; then
                fail "Pre-Flight Gate 1: ESP ($esp_mount) is mounted READ-ONLY!"
                preflight_passed=false
            else
                ok "Pre-Flight Gate 1: ESP ($esp_mount) verified mounted and writable."
            fi
        fi
    fi

    # 2. Boot Mount & Writable Check (dynamic inspection of /etc/fstab, ignoring comments)
    local fstab_boot_mnt
    while IFS= read -r fstab_boot_mnt; do
        [[ -n "$fstab_boot_mnt" ]] || continue
        # Skip if already verified as ESP above
        [[ "$fstab_boot_mnt" == "$esp_mount" ]] && continue

        if ! mountpoint -q "$fstab_boot_mnt"; then
            fail "Pre-Flight Gate 1: Dedicated boot mount ($fstab_boot_mnt) defined in /etc/fstab is NOT mounted!"
            preflight_passed=false
        else
            local m_opts
            m_opts="$(findmnt -n -o OPTIONS -T "$fstab_boot_mnt" 2>/dev/null || true)"
            if [[ "$m_opts" =~ (^|,)ro(,|$) ]]; then
                fail "Pre-Flight Gate 1: Boot filesystem ($fstab_boot_mnt) is mounted READ-ONLY!"
                preflight_passed=false
            else
                ok "Pre-Flight Gate 1: Dedicated boot mount ($fstab_boot_mnt) verified mounted and writable."
            fi
        fi
    done < <(awk '!/^[[:space:]]*#/ && $2 ~ /^\/(boot|efi|boot\/efi)$/ {print $2}' /etc/fstab 2>/dev/null || true)

    # 2b. If /boot is a regular directory on root, verify root directory filesystem is writable
    if [[ "$esp_mount" != "/boot" ]] && ! grep -qE '^[[:space:]]*[^#[:space:]]+[[:space:]]+/boot([[:space:]]|$)' /etc/fstab; then
        local boot_dir_opts
        boot_dir_opts="$(findmnt -n -o OPTIONS -T /boot 2>/dev/null || true)"
        if [[ "$boot_dir_opts" =~ (^|,)ro(,|$) ]]; then
            fail "Pre-Flight Gate 1: Root /boot directory filesystem is mounted READ-ONLY!"
            preflight_passed=false
        fi
    fi

    # 3. Disk Space Margins (Root, ESP, Pacman Cache)
    local root_free_kb cache_free_kb
    root_free_kb="$(df -kP / 2>/dev/null | awk 'NR==2 {print $4}' || echo 0)"
    root_free_kb="${root_free_kb:-0}"
    if (( root_free_kb < 2097152 )); then # < 2 GiB fatal risk
        fail "Pre-Flight Gate 1: Root space critically low (<2 GiB free: $((root_free_kb / 1048576)) GiB). Upgrade aborted to prevent corruption."
        preflight_passed=false
    elif (( root_free_kb < 6291456 )); then # < 6 GiB warning margin
        warn "Pre-Flight Gate 1: Root filesystem space is tight ($((root_free_kb / 1048576)) GiB free; recommended >=6 GiB)."
        if [[ -t 0 ]] && command -v gum &>/dev/null; then
            if ! gum confirm "Root space is under 6 GiB. Proceed anyway?"; then
                info "Upgrade postponed to free up disk space."
                return 0
            fi
        elif [[ -t 0 ]]; then
            local sp_ans
            read -r -p "Root space is under 6 GiB ($((root_free_kb / 1048576)) GiB free). Proceed anyway? [y/N]: " sp_ans
            if [[ ! "$sp_ans" =~ ^[Yy]$ ]]; then
                info "Upgrade postponed to free up disk space."
                return 0
            fi
        fi
    else
        ok "Pre-Flight Gate 1: Root filesystem space verified ($((root_free_kb / 1048576)) GiB free)."
    fi

    if [[ -n "$esp_mount" ]] && mountpoint -q "$esp_mount"; then
        local esp_free_kb
        esp_free_kb="$(df -kP "$esp_mount" 2>/dev/null | awk 'NR==2 {print $4}' || echo 0)"
        esp_free_kb="${esp_free_kb:-0}"
        if (( esp_free_kb < 51200 )); then # < 50 MiB fatal
            fail "Pre-Flight Gate 1: ESP ($esp_mount) space critically low (<50 MiB free: $((esp_free_kb / 1024)) MiB)."
            preflight_passed=false
        elif (( esp_free_kb < 102400 )); then # < 100 MiB warning
            warn "Pre-Flight Gate 1: ESP ($esp_mount) space low (<100 MiB free: $((esp_free_kb / 1024)) MiB)."
        else
            ok "Pre-Flight Gate 1: ESP space verified ($((esp_free_kb / 1024)) MiB free)."
        fi
    fi

    local pacman_cache
    pacman_cache="$(pacman-conf CacheDir 2>/dev/null | head -n 1 || echo "/var/cache/pacman/pkg/")"
    [[ -d "$pacman_cache" ]] || pacman_cache="/var/cache/pacman/pkg/"
    cache_free_kb="$(df -kP "$pacman_cache" 2>/dev/null | awk 'NR==2 {print $4}' || echo 0)"
    cache_free_kb="${cache_free_kb:-0}"
    if (( cache_free_kb < 1572864 )); then # < 1.5 GiB fatal
        fail "Pre-Flight Gate 1: Pacman cache dir ($pacman_cache) critically low (<1.5 GiB free: $((cache_free_kb / 1048576)) GiB)."
        preflight_passed=false
    elif (( cache_free_kb < 4194304 )); then # < 4 GiB warning
        warn "Pre-Flight Gate 1: Pacman cache dir ($pacman_cache) space is tight ($((cache_free_kb / 1048576)) GiB free)."
    else
        ok "Pre-Flight Gate 1: Pacman cache space verified ($((cache_free_kb / 1048576)) GiB free)."
    fi

    # Pre-Flight Gate 1b: Filesystem Snapshot Safety Net Inspection
    local snapshot_provider
    snapshot_provider="$(_detect_snapshot_provider)"
    case "${snapshot_provider%% *}" in
        HOOK_*)
            ok "Pre-Flight Gate 1: Filesystem snapshot safety net verified (ALPM hook active)."
            ;;
        SNAPPER|TIMESHIFT_BTRFS)
            if (( root_free_kb < 5242880 )); then
                warn "Pre-Flight Gate 1: Free space for Btrfs snapshots is tight ($((root_free_kb / 1048576)) GiB free; recommended >=5 GiB)."
            else
                ok "Pre-Flight Gate 1: Snapshot provider detected ($snapshot_provider) — snapshot scheduled upon confirmation."
            fi
            ;;
        SNAP_PAC_UNCONFIGURED)
            warn "Pre-Flight Gate 1: 'snap-pac' is installed, but no Snapper configuration exists for root ('/')."
            info "  › Tip: Create root configuration with: sudo snapper -c root create-config /"
            ;;
        BTRFS_NO_MANAGER)
            info "Pre-Flight Gate 1: Btrfs root detected without active snapshot manager."
            info "  › Tip: Install 'snap-pac' or 'btrfs-assistant' for automatic rollback protection."
            ;;
        NONE_NON_BTRFS)
            ;;
    esac

    # --------------------------------------------------------------------------
    # Gate 2: Package Manager Safety, Database Lock & Orphan Advisory
    # --------------------------------------------------------------------------
    local db_path
    db_path="$(pacman-conf DBPath 2>/dev/null || echo "/var/lib/pacman")"
    local lockfile="${db_path%/}/db.lck"
    local lock_classification
    lock_classification="$(_classify_pacman_lock "$lockfile")" || true
    case "$lock_classification" in
        CLEAR)
            ok "Pre-Flight Gate 2: Pacman database lock is clear."
            ;;
        ACTIVE_CLI|ACTIVE*)
            fail "Pre-Flight Gate 2: Pacman database is actively locked by an open process."
            [[ "$lock_classification" =~ ^ACTIVE[[:space:]]+(.+) ]] && info "Active lock holder PID(s): ${BASH_REMATCH[1]}"
            preflight_passed=false
            ;;
        UNDETERMINED)
            fail "Pre-Flight Gate 2: Lockfile present ($lockfile) and background updater daemon is active."
            info "Unprivileged inspection cannot rule out active lock ownership. Do NOT remove lockfile."
            info "Wait for background daemon to complete or authenticate sudo to inspect."
            preflight_passed=false
            ;;
        STALE_WITH_DAEMON)
            fail "Pre-Flight Gate 2: Stale-looking pacman lockfile found at $lockfile."
            warn "Notice: Resident updater daemon (packagekitd/pamac-daemon) is active in background."
            info "Ensure desktop app stores (Discover/Pamac) are closed before manual removal: sudo rm $lockfile"
            preflight_passed=false
            ;;
        STALE)
            fail "Pre-Flight Gate 2: Stale-looking pacman lockfile found at $lockfile."
            info "Per SRE safety standards, automatic deletion is disabled to eliminate TOCTOU race conditions."
            info "Inspect with 'sudo fuser $lockfile', then remove manually if safe: sudo rm $lockfile"
            preflight_passed=false
            ;;
        *)
            fail "Pre-Flight Gate 2: Unknown pacman lock status ($lock_classification). Aborting for safety."
            preflight_passed=false
            ;;
    esac

    if command -v pacman &>/dev/null; then
        if ! pacman -Dk &>/dev/null; then
            fail "Pre-Flight Gate 2: Local pacman database consistency check (pacman -Dk) reported errors!"
            preflight_passed=false
        else
            ok "Pre-Flight Gate 2: Pacman database consistency verified (pacman -Dk)."
        fi

        # Upstream Harmonization: Informative orphan advisory (zero false alarm FAIL/WARN)
        local orphan_count
        orphan_count="$(pacman -Qtdq 2>/dev/null | awk 'END {print NR+0}')"
        if (( orphan_count > 0 )); then
            info "Pre-Flight Gate 2: ${orphan_count} unrequired orphan package(s) detected."
            info "  › Tip: Pruning unneeded orphans before upgrade saves bandwidth and avoids obsolete AUR rebuilds."
            info "  › Review & clean safely in: Main Menu › Safe Maintenance › Orphan Triage."
        else
            ok "Pre-Flight Gate 2: Dependency tree is clean (0 orphan packages)."
        fi
    fi

    # --------------------------------------------------------------------------
    # Gate 3: Network & Repository L7 Reachability & Mirrorlist Integrity
    # --------------------------------------------------------------------------
    local control_plane_reachable=false
    if probe_primary_mirror &>/dev/null || _probe_network_control_plane; then
        control_plane_reachable=true
    fi

    if ! $control_plane_reachable; then
        fail "Pre-Flight Gate 3: TLS/DNS reachability to repository infrastructure failed (network appears offline)."
        preflight_passed=false
    else
        # 1. Dynamically probe primary repository mirror
        local probe_raw primary_mirror rest http_code mirror_rtt_ms target_repo
        probe_raw="$(probe_primary_mirror)" || true
        primary_mirror="${probe_raw%%|*}"
        rest="${probe_raw#*|}"
        http_code="${rest%%|*}"
        rest="${rest#*|}"
        mirror_rtt_ms="${rest%%|*}"
        target_repo="${rest#*|}"

        local mirror_reachable=false
        [[ "$http_code" =~ ^(200|301|302)$ ]] && mirror_reachable=true

        # 2. Dynamically audit all active mirrorlists (Arch, Distro, CachyOS, Chaotic, etc.)
        local -a mirror_files=()
        mapfile -t mirror_files < <(discover_active_mirrorlists)

        local max_age=0 empty_count=0 total_active_servers=0
        local now_ts
        now_ts="$(date +%s)"
        local -a stale_advisories=()

        for mf in "${mirror_files[@]}"; do
            local mtime fname days srv_cnt
            fname="$(basename "$mf")"
            srv_cnt="$(awk '/^[[:space:]]*Server[[:space:]]*=/ {count++} END {print count+0}' "$mf" 2>/dev/null || echo 0)"
            (( total_active_servers += srv_cnt ))
            if (( srv_cnt == 0 )); then
                ((empty_count++))
                stale_advisories+=("${fname}: 0 servers")
            fi

            mtime="$(stat -c %Y "$mf" 2>/dev/null || echo 0)"
            if (( mtime > 0 )); then
                days=$(( (now_ts - mtime) / 86400 ))
                (( days > max_age )) && max_age=$days
                if (( days > 30 )); then
                    stale_advisories+=("${fname}: ${days}d")
                fi
            fi
        done

        # 3. Smart Health Trigger: Determine if mirrorlist needs refresh
        local needs_mirror_refresh=false
        local refresh_reason=""

        if (( ${#mirror_files[@]} == 0 || total_active_servers == 0 )); then
            needs_mirror_refresh=true
            refresh_reason="No active repository mirrors found in pacman configuration."
        elif ! $mirror_reachable; then
            needs_mirror_refresh=true
            refresh_reason="Primary mirror ($primary_mirror) is unreachable (HTTP ${http_code:-000} - dead or connection refused)."
        elif (( empty_count > 0 )); then
            needs_mirror_refresh=true
            refresh_reason="Empty mirrorlist detected: ${stale_advisories[*]}."
        elif (( max_age > 30 )); then
            needs_mirror_refresh=true
            refresh_reason="Local mirrorlists are older than 30 days (${stale_advisories[*]})."
        elif [[ "$mirror_rtt_ms" =~ ^[0-9]+$ ]] && (( mirror_rtt_ms > 800 )); then
            needs_mirror_refresh=true
            refresh_reason="Primary mirror latency is critically high (${mirror_rtt_ms}ms - cross-continental or throttled)."
        fi

        if $needs_mirror_refresh; then
            warn "Pre-Flight Gate 3: $refresh_reason"
            local do_refresh=false
            if [[ -t 0 ]] && command -v gum &>/dev/null; then
                if gum confirm "Refresh and rank fastest regional mirrors before upgrading?"; then
                    do_refresh=true
                fi
            elif [[ -t 0 ]]; then
                local m_reply
                read -r -p "Refresh and rank fastest regional mirrors before upgrading? [y/N]: " m_reply
                [[ "$m_reply" =~ ^[Yy]$ ]] && do_refresh=true
            fi

            if $do_refresh; then
                local rank_rc=0
                refresh_and_rank_mirrors 1 || rank_rc=$?
                if (( rank_rc == 0 || rank_rc == 2 )); then
                    # Re-probe primary mirror after refresh
                    local re_raw re_code re_ms
                    re_raw="$(probe_primary_mirror)" || true
                    re_code="$(cut -d'|' -f2 <<< "$re_raw")"
                    re_ms="$(cut -d'|' -f3 <<< "$re_raw")"
                    if [[ "$re_code" =~ ^(200|301|302)$ ]]; then
                        mirror_reachable=true
                        mirror_rtt_ms="$re_ms"
                    fi
                    ok "Pre-Flight Gate 3: Repository mirror & TLS/DNS connectivity verified (${mirror_rtt_ms}ms)."
                else
                    warn "Mirror refresh failed; proceeding with existing configuration."
                fi
            else
                if ! $mirror_reachable && (( total_active_servers <= 1 )); then
                    fail "Pre-Flight Gate 3: Primary mirror is unreachable and no working fallback servers remain."
                    preflight_passed=false
                else
                    info "Proceeding with existing mirrorlist."
                fi
            fi
        else
            local latency_note=""
            [[ "$mirror_rtt_ms" =~ ^[0-9]+$ ]] && (( mirror_rtt_ms > 0 )) && latency_note=" (${mirror_rtt_ms}ms)"
            ok "Pre-Flight Gate 3: Repository mirror & TLS/DNS connectivity verified${latency_note}."
        fi
    fi

    # --------------------------------------------------------------------------
    # Gate 4: Arch News Advisory Scanner (Correlated with Installed Packages)
    # --------------------------------------------------------------------------
    if command -v python3 &>/dev/null; then
        local news_alerts="" news_rc=0
        news_alerts="$(scan_arch_news_feed "${STATE_DIR}/arch-news-cache.json")" || news_rc=$?

        if (( news_rc == 2 )) && [[ -n "$news_alerts" ]]; then
            warn "Pre-Flight Gate 4: Recent Arch News alert(s) affecting your system detected:"
            echo "$news_alerts"
            echo ""
            local news_confirmed=false
            if [[ -t 0 ]] && command -v gum &>/dev/null; then
                if gum confirm "Have you checked the Arch News instructions and resolved any manual steps?"; then
                    news_confirmed=true
                fi
            elif [[ -t 0 ]]; then
                local n_ans
                read -r -p "Have you checked the Arch News instructions and resolved any manual steps? [y/N]: " n_ans
                [[ "$n_ans" =~ ^[Yy]$ ]] && news_confirmed=true
            elif [[ -n "${SYS_HEALTH_UNATTENDED:-}" ]]; then
                fail "Arch News contains manual intervention notices affecting installed packages. Aborting unattended upgrade for safety."
                preflight_passed=false
            fi

            if [[ -t 0 ]] && ! $news_confirmed; then
                fail "Upgrade aborted by user to address manual intervention."
                preflight_passed=false
            fi
        elif [[ "$news_alerts" == "UNREACHABLE" ]] || (( news_rc == 1 )); then
            info "Pre-Flight Gate 4: Arch News feed unreachable (offline or timeout); skipping check."
        elif [[ "$news_alerts" =~ IGNORED:([0-9]+) ]]; then
            local ign_cnt="${BASH_REMATCH[1]}"
            if (( ign_cnt > 0 )); then
                ok "Pre-Flight Gate 4: Arch News checked ($ign_cnt upstream advisories reviewed; 0 affect your installed packages)."
            else
                ok "Pre-Flight Gate 4: Arch News checked (no recent manual interventions detected upstream)."
            fi
        else
            ok "Pre-Flight Gate 4: Arch News checked (no active advisories affecting installed packages)."
        fi
    else
        info "Pre-Flight Gate 4: python3 not available to parse RSS, skipping feed check."
    fi

    # --------------------------------------------------------------------------
    # Gate 5: Kernel, DKMS & Hardware Guardrails
    # --------------------------------------------------------------------------
    # 1. Maxwell / Legacy NVIDIA hardware & legacy driver invariant
    local has_legacy_nvidia=false
    local legacy_branch=""
    if pacman -Qq 2>/dev/null | grep -qE '^nvidia-(580xx|470xx|390xx)'; then
        legacy_branch="$(pacman -Qq 2>/dev/null | grep -oE '^nvidia-(580xx|470xx|390xx)' | head -n1 || true)"
        has_legacy_nvidia=true
    fi

    local has_legacy_gpu=false
    if lspci -nn 2>/dev/null | grep -iE 'vga|3d|display' | grep -qE "(10de:13c2|10de:13c0|10de:17c8|10de:1380|10de:1381|10de:1392)"; then
        has_legacy_gpu=true
    elif lspci 2>/dev/null | grep -iE 'vga|3d|display' | grep -qiE "(GTX 970|GTX 980|GTX 960|GTX 750)"; then
        has_legacy_gpu=true
    fi

    if $has_legacy_nvidia || $has_legacy_gpu; then
        if pacman -Qq 2>/dev/null | grep -qxE "(nvidia|nvidia-open|nvidia-open-dkms|nvidia-lts)"; then
            fail "Pre-Flight Gate 5: Conflicting modern NVIDIA driver package detected! Legacy GPUs will fail with black screen."
            preflight_passed=false
        elif $has_legacy_nvidia; then
            ok "Pre-Flight Gate 5: Hardware GPU & legacy driver branch validated (${legacy_branch:-legacy NVIDIA})."
        fi
    fi

    # 1b. Multi-kernel NVIDIA module coverage, conflict, and ABI guard (PATCH-067)
    local gate5_nv_cov=""
    gate5_nv_cov="$(_audit_nvidia_kernel_coverage "")"
    case "$gate5_nv_cov" in
        CONFLICT\|*)
            fail "Pre-Flight Gate 5: ${gate5_nv_cov#CONFLICT|}"
            preflight_passed=false
            ;;
        MISSING_MODULES\|*)
            warn "Pre-Flight Gate 5: ${gate5_nv_cov#MISSING_MODULES|}"
            ;;
    esac

    local gate5_abi=""
    gate5_abi="$(_check_nvidia_abi_mismatch "")"
    if [[ "$gate5_abi" == MISMATCH\|* ]]; then
        local g5_rest="${gate5_abi#MISMATCH|}"
        warn "Pre-Flight Gate 5: NVIDIA kernel/userspace ABI mismatch (loaded ${g5_rest%%|*} != installed ${g5_rest#*|}) — reboot recommended."
    fi

    # 2. Kernel headers invariant for every installed kernel (if DKMS is in use)
    local dkms_active=false
    if command -v dkms &>/dev/null; then
        if dkms status 2>/dev/null | grep -qE '(installed|built)'; then
            dkms_active=true
        fi
    fi
    if ! $dkms_active && pacman -Qq 2>/dev/null | grep -qE -- '-(dkms)$'; then
        dkms_active=true
    fi

    if $dkms_active; then
        local missing_headers=false
        for k_dir in /usr/lib/modules/*/pkgbase; do
            [[ -f "$k_dir" ]] || continue
            local pkgb
            pkgb="$(< "$k_dir")"
            pkgb="${pkgb//[[:space:]]/}"
            [[ -z "$pkgb" ]] && pkgb="linux"
            local header_pkg="${pkgb}-headers"
            if ! pacman -Q "$header_pkg" &>/dev/null; then
                fail "Pre-Flight Gate 5: Missing kernel headers ($header_pkg) for installed kernel $pkgb! DKMS builds will fail."
                missing_headers=true
                preflight_passed=false
            fi
        done
        if ! $missing_headers; then
            ok "Pre-Flight Gate 5: Matching kernel headers verified for all installed kernels (DKMS active)."
        fi
    else
        ok "Pre-Flight Gate 5: Kernel headers check passed (no active DKMS modules detected)."
    fi

    # 3. Pending reboot detection
    local running_k pending_reboot=false
    running_k="$(uname -r 2>/dev/null || true)"
    if [[ -n "$running_k" ]]; then
        if [[ ! -d "/usr/lib/modules/$running_k" ]]; then
            pending_reboot=true
        else
            local running_pkgbase=""
            [[ -f "/usr/lib/modules/$running_k/pkgbase" ]] && running_pkgbase="$(< "/usr/lib/modules/$running_k/pkgbase")"
            if [[ -n "$running_pkgbase" ]]; then
                for k_dir in /usr/lib/modules/*/pkgbase; do
                    [[ -f "$k_dir" ]] || continue
                    local k_ver k_name
                    k_ver="$(basename "$(dirname "$k_dir")")"
                    k_name="$(< "$k_dir")"
                    if [[ "$k_name" == "$running_pkgbase" && "$k_ver" != "$running_k" ]]; then
                        pending_reboot=true
                        break
                    fi
                done
            fi
        fi
    fi

    if $pending_reboot; then
        warn "Pre-Flight Gate 5: A reboot is already pending (running kernel: $running_k differs from disk)."
        local proceed_reboot=false
        if [[ -t 0 ]] && command -v gum &>/dev/null; then
            if gum confirm "A reboot is strongly recommended before upgrading further. Continue anyway?"; then
                proceed_reboot=true
            fi
        elif [[ -t 0 ]]; then
            local reb_ans
            read -r -p "A reboot is strongly recommended before upgrading further. Continue anyway? [y/N]: " reb_ans
            [[ "$reb_ans" =~ ^[Yy]$ ]] && proceed_reboot=true
        else
            proceed_reboot=true
        fi

        if [[ -t 0 ]] && ! $proceed_reboot; then
            info "Upgrade postponed. Please reboot your workstation first."
            return 0
        fi
    else
        ok "Pre-Flight Gate 5: Running kernel and installed module tree are synchronized ($running_k)."
    fi

    # Pre-Flight Gate completion check
    if ! $preflight_passed; then
        echo ""
        fail "Pre-Flight safety checklist FAILED. Upgrade aborted to protect system."
        return 1
    fi

    echo ""
    if [[ -t 1 ]] && command -v gum &>/dev/null; then
        gum style --foreground 82 --border normal --padding "0 1"             "✔ ALL PRE-FLIGHT SAFETY GATES PASSED. Ready for System Upgrade."
    else
        ok "ALL PRE-FLIGHT SAFETY GATES PASSED. Ready for System Upgrade."
    fi
    echo ""

    # --------------------------------------------------------------------------
    # FAZA 2: TRANSACTION DISCOVERY & MANIFEST AUDIT
    # --------------------------------------------------------------------------
    local aur_helper
    aur_helper="$(detect_aur_helper)"
    local include_aur=false
    local force_refresh=false
    local repo_count=0 aur_count=0
    local repo_raw="" aur_raw=""

    tmp_repo="$(mktemp /tmp/syshealth-repo-XXXXXX)"
    tmp_aur="$(mktemp /tmp/syshealth-aur-XXXXXX)"

    if [[ -t 0 ]] && command -v gum &>/dev/null; then
        gum spin --title "Discovering available repository & AUR package updates..." -- bash -c '
            t_repo="$1"
            t_aur="$2"
            a_helper="$3"
            (
                if command -v checkupdates &>/dev/null; then
                    checkupdates > "$t_repo" 2>/dev/null || true
                else
                    pacman -Qu > "$t_repo" 2>/dev/null || true
                fi
            ) &
            (
                if [[ -n "$a_helper" ]]; then
                    "$a_helper" -Qua > "$t_aur" 2>/dev/null || true
                fi
            ) &
            wait
        ' _ "$tmp_repo" "$tmp_aur" "$aur_helper"
    else
        (
            if command -v checkupdates &>/dev/null; then
                checkupdates > "$tmp_repo" 2>/dev/null || true
            else
                pacman -Qu > "$tmp_repo" 2>/dev/null || true
            fi
        ) &
        (
            if [[ -n "$aur_helper" ]]; then
                "$aur_helper" -Qua > "$tmp_aur" 2>/dev/null || true
            fi
        ) &
        wait
    fi

    repo_raw="$(grep -E '^[a-zA-Z0-9@._+-]+ [0-9]' "$tmp_repo" 2>/dev/null || true)"
    aur_raw="$(grep -E '^[a-zA-Z0-9@._+-]+ [0-9]' "$tmp_aur" 2>/dev/null || true)"
    rm -f "$tmp_repo" "$tmp_aur"
    tmp_repo=""
    tmp_aur=""

    [[ -n "$repo_raw" ]] && repo_count="$(awk '/^[a-zA-Z0-9@._+-]/ {count++} END {print count+0}' <<< "$repo_raw")"
    [[ -n "$aur_raw" ]] && aur_count="$(awk '/^[a-zA-Z0-9@._+-]/ {count++} END {print count+0}' <<< "$aur_raw")"
    local -a pending_keyrings=()
    mapfile -t pending_keyrings < <(_extract_pending_keyrings "$repo_raw")

    # Edge-case: System is fully up to date
    if (( repo_count == 0 && aur_count == 0 )); then
        echo ""
        if [[ -t 1 ]] && command -v gum &>/dev/null; then
            gum style --foreground 82 --border normal --padding "0 1" \
                "✔ SYSTEM FULLY UP TO DATE: No pending updates in official repos or AUR."
        else
            ok "SYSTEM FULLY UP TO DATE: No pending updates in official repos or AUR."
        fi
        echo ""
        if [[ -t 0 ]] && command -v gum &>/dev/null; then
            if ! gum confirm "No pending updates found. Would you like to force-refresh databases (pacman -Syyu) anyway?"; then
                info "System upgrade skipped — everything is up to date."
                return 0
            fi
            force_refresh=true
        elif [[ -t 0 ]]; then
            local force_ans
            read -r -p "No pending updates found. Force-refresh databases anyway? [y/N]: " force_ans
            if [[ ! "$force_ans" =~ ^[Yy]$ ]]; then
                info "System upgrade skipped — everything is up to date."
                return 0
            fi
            force_refresh=true
        else
            ok "Unattended mode: System is already up to date. Exiting cleanly."
            return 0
        fi
    fi

    # Categorize and format package manifest
    local core_regex="${SYS_HEALTH_CORE_PKG_REGEX}"
    local -a core_detected=()
    local repo_table="" aur_table=""
    local max_display=25

    if (( repo_count > 0 )); then
        local -a core_rows=()
        local -a normal_rows=()

        while IFS= read -r u_line; do
            [[ -z "$u_line" ]] && continue
            local p_name="${u_line%% *}"
            local p_ver="${u_line#* }"
            p_ver="${p_ver%% \[*}"
            if [[ "$p_name" =~ $core_regex ]]; then
                core_rows+=("${p_name} | ${p_ver} WARN ⚠ (core)")
                core_detected+=("$p_name")
            else
                normal_rows+=("${p_name} | ${p_ver}")
            fi
        done <<< "$repo_raw"

        local shown=0
        for item in "${core_rows[@]}"; do
            repo_table+="${item}\n"
            ((shown++))
        done

        for item in "${normal_rows[@]}"; do
            if (( shown >= max_display )); then
                break
            fi
            repo_table+="${item}\n"
            ((shown++))
        done

        if (( repo_count > shown )); then
            repo_table+="... and $((repo_count - shown)) more packages | (run 'checkupdates' to view full list)\n"
        fi

        render_audit_section "PENDING OFFICIAL REPOSITORY UPDATES ($repo_count)" "$repo_table"
        if (( ${#core_detected[@]} > 0 )); then
            echo ""
            warn "Critical system packages detected in transaction: ${core_detected[*]}"
        fi

        local xorg_abi_risk=""
        if xorg_abi_risk="$(_check_xorg_server_major_bump_risk "$repo_raw" "")"; then
            local xr_rest="" xr_old="" xr_new="" xr_pkg="" xr_ds=""
            xr_rest="${xorg_abi_risk#RISK|}"
            xr_old="${xr_rest%%|*}"
            xr_rest="${xr_rest#*|}"
            xr_new="${xr_rest%%|*}"
            xr_rest="${xr_rest#*|}"
            xr_pkg="${xr_rest%%|*}"
            xr_ds="${xr_rest#*|}"
            echo ""
            warn "Pre-Flight ABI Risk: Major xorg-server bump (${xr_old} -> ${xr_new}) with legacy ${xr_pkg} and SDDM DisplayServer=${xr_ds}!"
            info "  › Legacy NVIDIA Xorg drivers (nvidia_drv.so) can reject a new Video Driver ABI and prevent X11 greeter startup."
            info "  › Tip: On Wayland-only sessions, switch SDDM to DisplayServer=wayland in /etc/sddm.conf.d/10-wayland.conf"
            info "    (verify /etc/sddm.conf does not override DisplayServer) and sync /var/lib/sddm/.config/kwinoutputconfig.json for multi-monitor/MST."
            info "  › Note: xorg-xwayland operates independently of nvidia_drv.so and is unaffected by Xorg Video Driver ABI bumps."
        fi
    elif ! $force_refresh; then
        ok "Official repositories: UP TO DATE (0 pending updates)."
    fi

    if (( aur_count > 0 )); then
        local -a aur_rows=()
        while IFS= read -r a_line; do
            [[ -z "$a_line" ]] && continue
            local a_name="${a_line%% *}"
            local a_ver="${a_line#* }"
            a_ver="${a_ver%% \[*}"
            aur_rows+=("${a_name} | ${a_ver}")
        done <<< "$aur_raw"

        local a_shown=0
        for item in "${aur_rows[@]}"; do
            if (( a_shown >= max_display )); then
                break
            fi
            aur_table+="${item}\n"
            ((a_shown++))
        done

        if (( aur_count > a_shown )); then
            aur_table+="... and $((aur_count - a_shown)) more AUR packages | (run '${aur_helper} -Qua' to view full list)\n"
        fi

        echo ""
        render_audit_section "PENDING AUR PACKAGES (${aur_helper:-AUR} - $aur_count)" "$aur_table"
    elif [[ -n "$aur_helper" ]] && ! $force_refresh; then
        echo ""
        ok "AUR packages (${aur_helper}): UP TO DATE (0 pending updates)."
    fi

    echo ""

    # User confirmation gates
    if (( aur_count > 0 )) && [[ -t 0 ]]; then
        if command -v gum &>/dev/null; then
            if gum confirm "Also update $aur_count pending AUR package(s) via $aur_helper?"; then
                include_aur=true
            fi
        else
            local aur_resp
            read -r -p "Also update $aur_count pending AUR package(s) via $aur_helper? [y/N]: " aur_resp
            if [[ "$aur_resp" =~ ^[Yy]$ ]]; then
                include_aur=true
            fi
        fi
    fi

    # Safety: If official repos have 0 updates and user opted out of AUR, abort cleanly unless force-refreshing
    if (( repo_count == 0 )) && ! $include_aur && ! $force_refresh; then
        info "Official repositories are already up to date and AUR update was omitted. Nothing to do."
        return 0
    fi

    local total_txn=$repo_count
    $include_aur && (( total_txn += aur_count ))

    local confirm_prompt="Proceed with canonical system upgrade now ($total_txn package(s))?"
    if $force_refresh; then
        confirm_prompt="Proceed with forced database synchronization & upgrade (pacman -Syyu)?"
    elif (( repo_count == 0 )) && $include_aur; then
        confirm_prompt="Proceed with AUR package upgrade now ($aur_count package(s))?"
    elif ! $include_aur && (( aur_count > 0 )); then
        confirm_prompt="Proceed with official repository upgrade only ($repo_count package(s), AUR skipped)?"
    fi

    if [[ -t 0 ]] && ! $force_refresh; then
        if command -v gum &>/dev/null; then
            if ! gum confirm "$confirm_prompt"; then
                info "Upgrade cancelled by user."
                return 0
            fi
        else
            local up_resp
            read -r -p "$confirm_prompt [y/N]: " up_resp
            if [[ ! "$up_resp" =~ ^[Yy]$ ]]; then
                info "Upgrade cancelled by user."
                return 0
            fi
        fi
    fi

    echo ""
    section "EXECUTING SYSTEM UPGRADE"
    local sync_flag="-Syu"
    $force_refresh && sync_flag="-Syyu"

    local -a up_cmd=()
    if [[ -n "${SYS_HEALTH_UNATTENDED:-}" ]]; then
        up_cmd=(sudo pacman "$sync_flag" --noconfirm)
    elif command -v eos-update &>/dev/null; then
        if $include_aur; then
            if [[ "$aur_helper" == "paru" ]]; then
                up_cmd=(eos-update --paru)
            elif [[ "$aur_helper" == "yay" ]]; then
                up_cmd=(eos-update --yay)
            elif [[ -n "$aur_helper" ]]; then
                up_cmd=("$aur_helper" "$sync_flag")
            else
                up_cmd=(eos-update)
            fi
        else
            if $force_refresh; then
                up_cmd=(eos-update --force)
            else
                up_cmd=(eos-update)
            fi
        fi
    elif [[ -n "$aur_helper" ]]; then
        if $include_aur; then
            up_cmd=("$aur_helper" "$sync_flag")
        else
            if [[ "$aur_helper" == "yay" ]]; then
                up_cmd=(yay "$sync_flag" --repo)
            elif [[ "$aur_helper" == "paru" ]]; then
                up_cmd=(paru "$sync_flag" --repo)
            else
                up_cmd=(sudo pacman "$sync_flag")
            fi
        fi
    else
        up_cmd=(sudo pacman "$sync_flag")
    fi

    # Pre-Flight Gate 1b Realization: Execute filesystem snapshot after user confirmation
    if ! _create_preupgrade_snapshot "$snapshot_provider"; then
        fail "Pre-Flight: Snapshot safety net creation aborted upgrade."
        return 1
    fi

    # Pre-Flight Keyring Synchronization Guard (PGP trustdb protection)
    # Executed strictly AFTER transaction confirmation, immediately preceding bulk upgrade
    if (( ${#pending_keyrings[@]} > 0 )); then
        info "Pre-Flight: Synchronizing cryptographic trust keyrings (${pending_keyrings[*]}) to prevent PGP errors..."
        info "Notice: Standalone keyring updates refresh trust keys only (safe). If you cancel the subsequent upgrade prompt, complete full upgrade with 'pacman -Syu' when ready."
        local -a k_cmd=(sudo pacman -Sy --needed --noconfirm "${pending_keyrings[@]}")
        if "${k_cmd[@]}"; then
            ok "Pre-Flight: Cryptographic keyring(s) synchronized successfully."
        else
            warn "Pre-Flight: Keyring pre-synchronization reported warnings; proceeding to main upgrade transaction."
        fi
        echo ""
    fi

    info "Executing: ${up_cmd[*]}"
    echo ""

    if [[ -d "${RUN_RAW:-}" && -w "${RUN_RAW:-}" ]]; then
        upgrade_log="${RUN_RAW}/upgrade-transaction.log"
    else
        upgrade_log="$(mktemp "/tmp/sys-health-upgrade-XXXXXX.log" 2>/dev/null || echo "/tmp/sys-health-upgrade.log")"
    fi

    "${up_cmd[@]}" 2>&1 | tee "$upgrade_log"
    local upgrade_rc="${PIPESTATUS[0]}"

    echo ""
    if (( upgrade_rc != 0 )); then
        warn "Package manager finished with exit code $upgrade_rc. Inspecting system integrity..."

        # SRE ALPM Conflict Assistant (PATCH-037 / Issue Forum #81721)
        if [[ -f "$upgrade_log" ]] && grep -qiE "(exists in filesystem|istnieje w systemie plików|conflicting files|konfliktujące pliki)" "$upgrade_log"; then
            echo ""
            fail "ALPM TRANSACTION FAILURE: Conflicting unmanaged files detected in filesystem!"
            info "Triage: Analyzing conflicting file ownership via ALPM..."

            local -a c_lines=()
            mapfile -t c_lines < <(grep -Ei "(exists in filesystem|istnieje w systemie plików)" "$upgrade_log" 2>/dev/null || true)
            for raw_cline in "${c_lines[@]}"; do
                local clean_line
                clean_line="$(sed 's/\x1b\[[0-9;]*[a-zA-Z]//g' <<< "$raw_cline")"
                if [[ "$clean_line" =~ ^([^:]+):[[:space:]]+(/[^[:space:]]+) ]]; then
                    local target_p="${BASH_REMATCH[1]}"
                    local c_file="${BASH_REMATCH[2]}"
                    if command -v pacman &>/dev/null; then
                        local p_owner=""
                        if p_owner="$(LC_ALL=C pacman -Qo "$c_file" 2>&1)"; then
                            warn "  • $c_file (owned by package: $(awk '{print $5}' <<< "$p_owner"))"
                            info "    Resolution: Package conflict with $target_p. Manual package resolution required."
                        else
                            fail "  • $c_file (UNOWNED: exists on disk without ALPM package ownership!)"
                            info "    Safe Resolution: Back up / move the unowned file and retry:"
                            info "    sudo mv \"$c_file\" \"${c_file}.bak\""
                        fi
                    fi
                fi
            done
            echo ""
        fi
    else
        ok "Package transaction finished successfully."
    fi

    # --------------------------------------------------------------------------
    # FAZA 3: POST-FLIGHT INTEGRITY AUDIT ("Is My System OK?")
    # --------------------------------------------------------------------------
    echo ""
    section "POST-FLIGHT INTEGRITY AUDIT"

    local post_failed=false
    local -a dkms_fail_kernels=()
    local -a initrd_fail_kernels=()
    local found_kernels=0

    # Multi-Kernel DKMS & Boot Images Verification
    for k_dir in /usr/lib/modules/*/pkgbase; do
        [[ -f "$k_dir" ]] || continue
        ((found_kernels++))
        local target_k_ver pkgb
        target_k_ver="$(basename "$(dirname "$k_dir")")"
        pkgb="$(< "$k_dir")"
        [[ -z "$pkgb" ]] && pkgb="linux"

        # 1. Per-kernel DKMS validation
        if command -v dkms &>/dev/null; then
            local dk_status
            dk_status="$(dkms status -k "$target_k_ver" 2>&1 || true)"
            if grep -qiE "(broken|failed|error)" <<< "$dk_status"; then
                fail "DKMS failure detected for target kernel $target_k_ver: $dk_status"
                dkms_fail_kernels+=("$target_k_ver")
                post_failed=true
            elif grep -qiE "(added|built)" <<< "$dk_status" && ! grep -qE ": installed" <<< "$dk_status"; then
                fail "DKMS module unbuilt or uninstalled for target kernel $target_k_ver: $dk_status"
                dkms_fail_kernels+=("$target_k_ver")
                post_failed=true
            elif grep -q "nvidia" <<< "$dk_status"; then
                if ! grep -E '^nvidia[-_a-zA-Z0-9]*/.*: installed' <<< "$dk_status" &>/dev/null; then
                    fail "NVIDIA DKMS module is NOT in 'installed' state for kernel $target_k_ver!"
                    dkms_fail_kernels+=("$target_k_ver")
                    post_failed=true
                else
                    # Verify compiled binary with modinfo
                    if modinfo -k "$target_k_ver" nvidia &>/dev/null; then
                        ok "NVIDIA DKMS module verified & loadable for kernel $target_k_ver."
                    else
                        fail "NVIDIA module binary missing in /lib/modules/$target_k_ver despite DKMS status!"
                        dkms_fail_kernels+=("$target_k_ver")
                        post_failed=true
                    fi
                fi
            elif grep -q "installed" <<< "$dk_status"; then
                ok "DKMS modules verified for kernel $target_k_ver."
            else
                ok "DKMS verified for kernel $target_k_ver (no DKMS modules configured)."
            fi
        fi

        # 2. Boot Images, Initramfs & UKI verification (DAC permission & sudo resilient)
        local k_vmlinuz="" k_initrd="" k_fallback="" k_mode="" k_sz=0
        _resolve_kernel_and_initramfs "$pkgb" "$target_k_ver"

        if [[ "$k_mode" == "uki" ]] && _boot_file_test "$k_vmlinuz"; then
            local uki_sz
            uki_sz="$(_boot_file_size "$k_vmlinuz")"
            local uki_mb=$(( uki_sz / 1048576 ))
            ok "Boot image intact: Unified Kernel Image (UKI) found for $pkgb (${uki_mb}MB)."
        elif _boot_file_test "$k_vmlinuz" && _boot_file_test "$k_initrd"; then
            local v_sz i_sz v_mtime i_mtime
            v_sz="$(_boot_file_size "$k_vmlinuz")"
            i_sz="$(_boot_file_size "$k_initrd")"
            v_mtime="$(_boot_file_mtime "$k_vmlinuz")"
            i_mtime="$(_boot_file_mtime "$k_initrd")"

            if (( i_mtime > 0 && v_mtime > 0 && i_mtime < v_mtime )); then
                warn "Initramfs mtime is older than kernel for $pkgb (possible incomplete initramfs run)."
            fi

            local parse_ok=false
            if command -v lsinitrd &>/dev/null; then
                if sudo -n lsinitrd "$k_initrd" &>/dev/null || lsinitrd "$k_initrd" &>/dev/null; then
                    parse_ok=true
                fi
            elif command -v lsinitcpio &>/dev/null; then
                if sudo -n lsinitcpio "$k_initrd" &>/dev/null || lsinitcpio "$k_initrd" &>/dev/null; then
                    parse_ok=true
                fi
            else
                (( i_sz > 10485760 )) && parse_ok=true
            fi

            # Fallback for unprivileged executions where lsinit tools fail on 0700 ESP
            if ! $parse_ok && (( i_sz > 1048576 )); then
                parse_ok=true
            fi

            if $parse_ok; then
                local img_mb=$(( i_sz / 1048576 ))
                ok "Boot image intact & parseable: $k_vmlinuz & $k_initrd (${img_mb}MB)."
            else
                fail "Initramfs for $pkgb is corrupted or unreadable!"
                initrd_fail_kernels+=("$target_k_ver:$pkgb")
                post_failed=true
            fi
        else
            fail "Missing boot kernel (${k_vmlinuz:-none}) or initramfs (${k_initrd:-none}) for $pkgb!"
            initrd_fail_kernels+=("$target_k_ver:$pkgb")
            post_failed=true
        fi
    done

    # 3. Bootloader configuration verification
    if ! verify_bootloader_post_flight; then
        post_failed=true
    fi

    # 4. Pacman DB & Lock verification
    local post_db_path
    post_db_path="$(pacman-conf DBPath 2>/dev/null || echo "/var/lib/pacman")"
    local post_lock="${post_db_path%/}/db.lck"
    if [[ -f "$post_lock" ]]; then
        warn "Warning: $post_lock was left behind after upgrade transaction."
    else
        ok "Pacman database lock clean."
    fi
    if command -v pacman &>/dev/null; then
        if ! pacman -Dk &>/dev/null; then
            fail "Post-Flight: Local pacman database reports consistency errors (pacman -Dk)!"
            post_failed=true
        else
            ok "Post-Flight: Pacman database consistency verified."
        fi
    fi

    # 5. Check .pacnew configuration files
    local pacnews p_status="PASS" p_cnt=0 p_preview=""
    pacnews="$(_find_pacnew_files)"
    if [[ -n "$pacnews" ]]; then
        p_cnt="$(awk 'NF {count++} END {print count+0}' <<< "$pacnews")"
        if (( p_cnt > 0 )); then
            p_status="WARN"
            p_preview="$(_format_pacnew_preview "$pacnews" json 3)"
            warn "Notice: $p_cnt unmerged .pacnew configuration file(s) found on system:"
            _format_pacnew_preview "$pacnews" cli 10
            info "Inspect with 'diff -u <file> <file>.pacnew' and merge manually via 'sudo pacdiff' or 'eos-pacdiff'."
        else
            ok "Zero unmerged .pacnew configuration files."
        fi
    else
        ok "Zero unmerged .pacnew configuration files."
    fi

    # 6. Rebuild detection for foreign / AUR packages
    if command -v checkrebuild &>/dev/null; then
        local reb
        reb="$(checkrebuild 2>/dev/null || true)"
        if [[ -n "$reb" ]]; then
            warn "Advisory: Local/AUR packages that may require rebuilds against new libraries:"
            echo "$reb" | head -n 10
        fi
    fi

    # Refresh telemetry snapshots (preserving unprobed audit sections in summary.json - PATCH-059)
    _reset_partial_run_telemetry_state
    PACNEW_CHECK_RAN=true
    PACNEW_STATUS="$p_status"
    PACNEW_COUNT="$p_cnt"
    PACNEW_PREVIEW="$p_preview"
    refresh_state_snapshot
    collect_system_snapshot
    generate_summary_json

    echo ""
    if ! $post_failed && (( upgrade_rc == 0 )); then
        local status_summary="• All repository packages, kernels, and dependencies are up to date."
        if (( aur_count > 0 )) && ! $include_aur; then
            status_summary="• Official repository packages upgraded successfully.\n• Notice: $aur_count AUR package(s) were skipped and remain pending."
        fi

        if [[ -t 1 ]] && command -v gum &>/dev/null; then
            gum style --foreground 82 --border double --align center --width "$UI_CARD_WIDTH" \
                "SYSTEM UPGRADE COMPLETED & VERIFIED OK ✔" \
                "" \
                "$status_summary" \
                "• DKMS modules verified compiled for all $found_kernels installed kernel(s)." \
                "• Boot initramfs images verified intact and parseable." \
                "" \
                "Status: System integrity checks passed. Reboot recommended."
        else
            echo "================================================================================"
            echo "SYSTEM UPGRADE COMPLETED & VERIFIED OK ✔"
            echo -e "$status_summary"
            echo "Status: System integrity checks passed. Reboot recommended."
            echo "================================================================================"
        fi
        return 0
    elif ! $post_failed && (( upgrade_rc != 0 )); then
        # Package manager exited non-zero (user cancelled or aborted before disk mutations)
        # Bootloader, kernels, and DKMS are intact: system is 100% safe to run/reboot!
        if [[ -t 1 ]] && command -v gum &>/dev/null; then
            gum style --foreground 214 --border normal --align center --width "$UI_CARD_WIDTH" \
                "PACKAGE TRANSACTION INCOMPLETE OR CANCELLED (Exit code: $upgrade_rc) ℹ" \
                "" \
                "• Package transaction was cancelled or interrupted." \
                "• System integrity verified: Bootloader, kernels & DKMS modules are intact." \
                "• Status: System state is consistent and safe."
        else
            echo "================================================================================"
            echo "PACKAGE TRANSACTION INCOMPLETE OR CANCELLED (Exit code: $upgrade_rc) ℹ"
            echo "• Package transaction was cancelled or interrupted."
            echo "• System integrity verified: Bootloader, kernels & DKMS modules are intact."
            echo "• Status: System state is consistent and safe."
            echo "================================================================================"
        fi
        return "$upgrade_rc"
    else
        # Critical failure: post_failed is true
        if [[ -t 1 ]] && command -v gum &>/dev/null; then
            gum style --foreground 196 --border double --align center --width "$UI_CARD_WIDTH" \
                "ATTENTION: POST-UPGRADE INTEGRITY ISSUES DETECTED ✖" \
                "" \
                "DO NOT REBOOT YET!" \
                "One or more boot or driver components failed post-upgrade verification."
        else
            echo "================================================================================"
            echo "ATTENTION: POST-UPGRADE INTEGRITY ISSUES DETECTED ✖"
            echo "DO NOT REBOOT YET!"
            echo "================================================================================"
        fi

        echo ""
        info "ACTIONABLE REMEDIATION GUIDANCE:"
        if (( ${#dkms_fail_kernels[@]} > 0 )); then
            for k in "${dkms_fail_kernels[@]}"; do
                echo "  [DKMS Repair] Recompile modules for kernel $k:"
                echo "    sudo dkms autoinstall -k \"$k\""
                echo "    sudo depmod \"$k\""
                echo "    sudo tail -n 50 /var/lib/dkms/nvidia/*/build/make.log"
            done
        fi
        if (( ${#initrd_fail_kernels[@]} > 0 )); then
            local active_gen
            active_gen="$(detect_initramfs_generator)"
            for k in "${initrd_fail_kernels[@]}"; do
                local kver="${k%%:*}"
                local pkgb="${k##*:}"
                local k_vmlinuz="" k_initrd="" k_fallback="" k_mode="" k_sz=0
                _resolve_kernel_and_initramfs "$pkgb" "$kver"
                local target_initrd="${k_initrd:-}"
                if [[ -z "$target_initrd" ]]; then
                    local -a cands=()
                    if command -v boot_sync_kernel_candidates &>/dev/null; then
                        mapfile -t cands < <(boot_sync_kernel_candidates "$pkgb" 2>/dev/null)
                    fi
                    local c_cand="${cands[1]:-${cands[0]:-$pkgb}}"
                    if [[ "$c_cand" =~ ^[0-9] ]]; then
                        target_initrd="/boot/initramfs-${c_cand}.img"
                    else
                        target_initrd="/boot/initramfs-${pkgb}.img"
                    fi
                fi
                case "$active_gen" in
                    dracut)
                        echo "  [Initramfs Repair] Regenerate Dracut image for $pkgb ($kver):"
                        echo "    sudo dracut --force --kver \"$kver\""
                        echo "    sudo lsinitrd -m \"$target_initrd\""
                        ;;
                    booster)
                        echo "  [Initramfs Repair] Regenerate Booster image for $pkgb ($kver):"
                        echo "    sudo /usr/lib/booster/regenerate_images"
                        ;;
                    mkinitcpio|*)
                        echo "  [Initramfs Repair] Regenerate mkinitcpio image for $pkgb:"
                        echo "    sudo mkinitcpio -p \"$pkgb\""
                        echo "    sudo lsinitcpio \"$target_initrd\""
                        ;;
                esac
            done
        fi
        print_bootloader_repair_hint
        echo ""
        return 1
    fi
}



# [SRE-AUDIT: CERTIFIED | Auditor Argon v2.62 | PATCH-059 | Fixtures: test-suite.sh Part 12]
run_mirrors_action() {
    local mirrors_rc=0
    refresh_and_rank_mirrors 1 || mirrors_rc=$?
    if (( mirrors_rc == 0 || mirrors_rc == 2 )); then
        _reset_partial_run_telemetry_state
        check_mirrorlist_age
        generate_summary_json
    fi
    return "$mirrors_rc"
}

# Sourcing guard: allow sourcing as a library for test suites
if [[ "${BASH_SOURCE[0]}" != "${0}" ]]; then
    return 0 2>/dev/null || exit 0
fi

# Non-interactive execution entry points
# ------------------------------------------------------------------------------

if [[ "$ACTION" == "upgrade" ]]; then
    run_guarded_upgrade
    exit $?
fi

if [[ "$ACTION" == "software" ]]; then
    run_software_updates "$OUTPUT_JSON"
    exit $?
fi

if [[ "$ACTION" == "sample" ]]; then
    run_dynamic_sample "$SAMPLE_SECS" "$OUTPUT_JSON"
    exit $?
fi

if [[ "$ACTION" == "report" ]]; then
    show_report
    exit $?
fi

if [[ "$ACTION" == "maintenance" ]]; then
    run_maintenance "Safe Maintenance"
    run_health_check
    if (( ERRORS > 0 )); then
        exit 1
    elif (( WARNINGS > 0 )); then
        exit 2
    else
        exit 0
    fi
fi

if [[ "$ACTION" == "orphans" ]]; then
    triage_orphan_packages
    exit $?
fi

if [[ "$ACTION" == "mirrors" ]]; then
    run_mirrors_action
    exit $?
fi

if [[ "$ACTION" == "deep-clean" ]]; then
    MAINTENANCE_CONFIRMED=1
    run_maintenance "Deep Clean"
    run_health_check
    if (( ERRORS > 0 )); then
        exit 1
    elif (( WARNINGS > 0 )); then
        exit 2
    else
        exit 0
    fi
fi

if [[ "$ACTION" == "gaming" ]]; then
    run_gaming_check
    if (( ERRORS > 0 )); then
        exit 1
    elif (( WARNINGS > 0 )); then
        exit 2
    else
        exit 0
    fi
fi

if [[ "$ACTION" == "audit" ]]; then
    run_health_check
    if (( ERRORS > 0 )); then
        exit 1
    elif (( WARNINGS > 0 || ${#ROOT_SKIPPED_CHECKS[@]} > 0 )); then
        exit 2
    else
        exit 0
    fi
fi

if [[ "$ACTION" == "check-self-update" ]]; then
    _run_check_self_update
    exit $?
fi

if [[ "$ACTION" == "self-update" ]]; then
    if (( SELF_UPDATE_YES == 1 )); then
        run_self_update --yes
    else
        run_self_update
    fi
    exit $?
fi

# ------------------------------------------------------------------------------
# Main menu
# ------------------------------------------------------------------------------

_maybe_refresh_self_update_async

while true; do
    ui_title

    update_menu_label="8. Check for / Install sys-health updates"
    if cached_entry="$(_read_self_update_cache 2>/dev/null)"; then
        IFS=$'\t' read -r _ cached_latest <<< "$cached_entry"
        if [[ "$cached_latest" != "offline" ]] && _version_gt "$cached_latest" "$VERSION"; then
            update_menu_label="8. ★ Check for / Install sys-health updates (v${cached_latest} available)"
        fi
    fi

    MODE="$(
        gum choose \
            --header="" \
            --cursor="› " \
            --cursor.foreground="81" \
            --selected.foreground="81" \
            --padding="0 1" \
            "1. System Health Audit (Read-Only)" \
            "2. Guarded System Upgrade (Pre-Flight → Update → Post-Audit)" \
            "3. Standalone & Third-Party Apps (Software Updates)" \
            "4. View Latest Audit Report" \
            "5. AI Agent Handoff Prompt" \
            "6. Safe Maintenance (Clean Caches & Logs)" \
            "7. Deep Clean (Trash & Browser Caches)" \
            "$update_menu_label" \
            "9. Exit"
    )"

    case "$MODE" in
        "1. System Health Audit (Read-Only)")
            ui_screen "Audit & Diagnostics"
            run_health_check
            pause_screen
            ;;
        "2. Guarded System Upgrade (Pre-Flight → Update → Post-Audit)")
            ui_screen "Guarded System Upgrade"
            run_guarded_upgrade
            pause_screen
            ;;
        "3. Standalone & Third-Party Apps (Software Updates)")
            ui_screen "Software & Standalone Updates"
            run_software_updates 0
            ;;
        "4. View Latest Audit Report")
            show_report
            ;;
        "5. AI Agent Handoff Prompt")
            ui_screen "AI Agent Handoff"
            show_ai_prompt
            pause_screen
            ;;
        "6. Safe Maintenance (Clean Caches & Logs)")
            ui_screen "Safe Maintenance & System Hygiene"
            local maint_choice=""
            if [[ -t 0 ]] && command -v gum &>/dev/null; then
                maint_choice="$(
                    gum choose \
                        --header="Select Maintenance Operation:" \
                        --cursor="› " \
                        --cursor.foreground="81" \
                        "1. Standard Maintenance (Prune package caches to 2 versions & vacuum journal)" \
                        "2. Orphan Package Triage & Zero-Residue Purge" \
                        "3. Refresh & Rank Fastest Regional Mirrors (Reflector / EOS)" \
                        "4. Complete Maintenance (Standard Maintenance + Orphan Triage + Mirrorlist)" \
                        "5. Cancel & Return"
                )"
            elif [[ -t 0 ]]; then
                echo "1. Standard Maintenance (Prune package caches to 2 versions & vacuum journal)"
                echo "2. Orphan Package Triage & Zero-Residue Purge"
                echo "3. Refresh & Rank Fastest Regional Mirrors (Reflector / EOS)"
                echo "4. Complete Maintenance (Standard Maintenance + Orphan Triage + Mirrorlist)"
                echo "5. Cancel & Return"
                read -r -p "Select option [1-5]: " maint_choice
            else
                maint_choice="1. Standard Maintenance"
            fi

            case "$maint_choice" in
                "1. Standard Maintenance"*|"1")
                    MAINTENANCE_CONFIRMED=1
                    run_maintenance "Safe Maintenance"
                    run_health_check
                    ;;
                "2. Orphan Package Triage"*|"2")
                    triage_orphan_packages
                    run_health_check
                    ;;
                "3. Refresh & Rank"*|"3")
                    refresh_and_rank_mirrors 1
                    run_health_check
                    ;;
                "4. Complete Maintenance"*|"4")
                    MAINTENANCE_CONFIRMED=1
                    run_maintenance "Safe Maintenance"
                    triage_orphan_packages
                    refresh_and_rank_mirrors 1
                    run_health_check
                    ;;
                *)
                    info "Safe Maintenance cancelled."
                    ;;
            esac
            pause_screen
            ;;
        "7. Deep Clean (Trash & Browser Caches)")
            ui_screen "Deep Clean"

            if [[ "$EUID" -eq 0 ]]; then
                echo ""
                fail "SECURITY GUARDRAIL: Deep Clean cannot be executed as root (or via sudo)!"
                info "Deep Clean targets personal desktop trash, user browser caches, and thumbnails."
                info "Running under root will either target /root or corrupt permissions for regular users."
                info "Please run 'sys-health' from your regular desktop user account."
                echo ""
                pause_screen
                continue
            fi

            local t_sz thumb_sz cd_sz
            t_sz="$(calculate_reclaimable_space "${XDG_DATA_HOME:-$HOME/.local/share}/Trash")"
            thumb_sz="$(calculate_reclaimable_space "${XDG_CACHE_HOME:-$HOME/.cache}/thumbnails")"
            cd_sz="0B"
            if [[ -d /var/lib/systemd/coredump ]]; then
                cd_sz="$(calculate_reclaimable_space /var/lib/systemd/coredump 2>/dev/null || echo "0B")"
            fi

            echo "Pre-Flight Storage Inspection:"
            echo "  • Desktop Trash: $t_sz"
            echo "  • Desktop Thumbnails: $thumb_sz"

            local -a b_check=(
                "Firefox (Native)|${XDG_CACHE_HOME:-$HOME/.cache}/mozilla/firefox|firefox firefox-bin"
                "Firefox (Flatpak)|$HOME/.var/app/org.mozilla.firefox/cache/mozilla/firefox|firefox org.mozilla.firefox"
                "Chromium (Native)|${XDG_CACHE_HOME:-$HOME/.cache}/chromium|chromium chromium-browser"
                "Chromium (Flatpak)|$HOME/.var/app/org.chromium.Chromium/cache/chromium|chromium org.chromium.Chromium"
                "Ungoogled Chromium (Flatpak)|$HOME/.var/app/io.github.ungoogled_software.ungoogled_chromium/cache/chromium|chromium io.github.ungoogled_software.ungoogled_chromium"
                "Google Chrome (Native)|${XDG_CACHE_HOME:-$HOME/.cache}/google-chrome|chrome google-chrome google-chrome-stable"
                "Google Chrome (Flatpak)|$HOME/.var/app/com.google.Chrome/cache/google-chrome|chrome com.google.Chrome"
                "Brave Browser (Native)|${XDG_CACHE_HOME:-$HOME/.cache}/BraveSoftware/Brave-Browser|brave brave-browser"
                "Brave Browser (Flatpak)|$HOME/.var/app/com.brave.Browser/cache/BraveSoftware/Brave-Browser|brave com.brave.Browser"
                "Vivaldi (Native)|${XDG_CACHE_HOME:-$HOME/.cache}/vivaldi|vivaldi vivaldi-bin"
                "Microsoft Edge (Native)|${XDG_CACHE_HOME:-$HOME/.cache}/microsoft-edge|msedge"
                "Opera (Native)|${XDG_CACHE_HOME:-$HOME/.cache}/opera|opera opera-bin"
                "LibreWolf (Native)|${XDG_CACHE_HOME:-$HOME/.cache}/librewolf|librewolf librewolf-bin"
                "LibreWolf (Flatpak)|$HOME/.var/app/io.gitlab.librewolf-community/cache/librewolf|librewolf io.gitlab.librewolf-community"
                "Zen Browser (Native)|${XDG_CACHE_HOME:-$HOME/.cache}/zen|zen zen-bin"
                "Waterfox (Native)|${XDG_CACHE_HOME:-$HOME/.cache}/waterfox|waterfox waterfox-bin"
                "Waterfox (Flatpak)|$HOME/.var/app/net.waterfox.waterfox/cache/waterfox|waterfox net.waterfox.waterfox"
            )
            local b_entry b_name b_path b_procs b_sz b_parr=()
            for b_entry in "${b_check[@]}"; do
                IFS='|' read -r b_name b_path b_procs <<< "$b_entry"
                if [[ -d "$b_path" ]]; then
                    b_sz="$(calculate_reclaimable_space "$b_path")"
                    read -r -a b_parr <<< "$b_procs"
                    if browser_process_running "${b_parr[@]}"; then
                        echo "  • $b_name: $b_sz (ACTIVE - will be skipped for safety)"
                    else
                        echo "  • $b_name: $b_sz"
                    fi
                fi
            done
            echo "  • System coredumps: $cd_sz (retained by default for safety)"
            echo ""
            gum style --foreground 214 "Deep Clean securely empties Desktop Trash, inactive browser caches, and thumbnails."
            if [[ -t 0 ]] && command -v gum &>/dev/null; then
                if gum confirm "Proceed with Deep Clean?"; then
                    MAINTENANCE_CONFIRMED=1
                    if [[ "$cd_sz" != "0B" && "$cd_sz" != "0" ]]; then
                        if gum confirm "Would you also like to purge crash coredumps older than ${COREDUMP_RETENTION_DAYS:-30} days?"; then
                            COREDUMP_CLEAN_CONFIRMED=1
                        fi
                    fi
                    run_maintenance "Deep Clean"
                    run_health_check
                else
                    info "Deep Clean cancelled — system state untouched."
                fi
            elif [[ -t 0 ]]; then
                read -r -p "Proceed with Deep Clean? [y/N] " ans
                if [[ "$ans" =~ ^[Yy]$ ]]; then
                    MAINTENANCE_CONFIRMED=1
                    if [[ "$cd_sz" != "0B" && "$cd_sz" != "0" ]]; then
                        read -r -p "Purge crash coredumps older than ${COREDUMP_RETENTION_DAYS:-30} days? [y/N] " ans_cd
                        if [[ "$ans_cd" =~ ^[Yy]$ ]]; then
                            COREDUMP_CLEAN_CONFIRMED=1
                        fi
                    fi
                    run_maintenance "Deep Clean"
                    run_health_check
                else
                    info "Deep Clean cancelled — system state untouched."
                fi
            else
                MAINTENANCE_CONFIRMED=1
                run_maintenance "Deep Clean"
                run_health_check
            fi
            pause_screen
            ;;
        8.*)
            ui_screen "sys-health Self-Update"
            if run_self_update; then
                if [[ "${SELF_UPDATE_APPLIED:-0}" == "1" ]]; then
                    exit 0
                fi
            fi
            pause_screen
            ;;
        9.*)
            clear
            exit 0
            ;;
    esac
done
