# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

---

## [2.66] - 2026-12-31

### Added & Hardened (`.pacnew` Partial-Run Telemetry, `jq_syntax` Gate & Partial-Run Hygiene / PATCH-069 & PATCH-070)
- **`.pacnew` Partial-Run Telemetry & Sanitized Preview (`_reset_partial_run_telemetry_state`, `_format_pacnew_preview`, `generate_summary_json`, MOD-03/MOD-07/MOD-08, `PATCH-069`)**:
  - Added `PACNEW_*` partial-run trackers and sequential `jq` reconciliation (`mirror_partial_ran` -> `pacnew_partial_ran` with `elif $p_status == "PASS"`), handling cold-start partial runs without double-counting `WARNINGS` or leaking unrelated advisories.
  - Added sanitized `_format_pacnew_preview()` stripping control characters (`LC_ALL=C tr -d '\000-\010\013-\037\177'`), capping JSON preview (`max_items <= 3`, `<= 180` chars) and CLI output (`10` paths + `... (+N more)`).
  - Hardened `warn_list_json` under `set -o pipefail` (`{ grep ... || true; }`) to avoid malformed `[]\n[]` output on empty logs, and added fail-fast `Step 1b (jq_syntax)` to `dev-tools/verify-bash.sh`.
- **Partial-Run Hygiene in `generate_summary_json()` (`sys-health.sh`, MOD-08, `PATCH-070`)**:
  - Guarded `warn_list_json` construction with `! $keep_audit_counts` (matching `remediations_json`) to skip the dead 6-process `$LOG_FILE` scan on partial runs.
  - Aligned the cold-start no-`jq` fallback (`AUDIT_FULL_RAN != "true" && ! -s "$SUMMARY_FILE"`) with `PACNEW_STATUS="WARN"` / `MIRROR_STATUS="WARN"` when `WARNINGS == 0`, preserving existing `summary.json` protection (`PATCH-061`), atomic `.tmp.$$` writes, and zero `stderr`.
- **Hermetic Regression Tests (`dev-tools/test-suite.sh`)**:
  - Added Fixture `25.4` (`PATCH-069`) and extended Test `1.12` (`test_generate_summary_json_no_jq_fallback`) with Case C for cold-start partial-run `WARN` without `jq` (`169/169` tests passing).
- **Automated Release Workflow & Standalone Install Docs (`.github/workflows/release.yml`, `README.md`, `PATCH-074`)**:
  - Added tag-triggered (`v*`) GitHub Actions release workflow with SHA-pinned actions (`actions/checkout`, `actions/attest-build-provenance`), minimal job-scoped permissions (`contents: write`, `id-token: write`, `attestations: write`), `VERSION=` vs. tag verification without `source`, `bash -n`, `shellcheck`, single-line `SHA256SUMS` generation and self-check (`<64 hex>  sys-health.sh`), build provenance attestation, and `gh release create --verify-tag --generate-notes`.
  - Documented verified standalone installation into `~/.local/bin/sys-health` (without `curl | bash`, using a fail-closed subshell and `mktemp -d`) and update paths (AUR/`yay -Syu`, `git pull --ff-only`, and standalone manual reinstall) in `README.md`.
- **Verified Self-Update Engine (`sys-health.sh`, `README.md`, `PATCH-076`)**:
  - Locked `SELF_UPDATE_REPO` and derived release URLs as `readonly` constants (single source of truth, zero stray literals) and hardened `_detect_self_install_mode()` to require encrypted transports (`https://`, `ssh://git@`, `git@github.com:`) post-`insteadOf`.
  - Added `run_self_update [--yes]`, `_self_update_confirm()`, `_self_update_git()` (clean `main`, `GIT_TERMINAL_PROMPT=0` tag fetch, `--ff-only`, `prev_head` rollback on post-merge failure), and `_self_update_standalone()` (subshell `EXIT` trap, `curl --proto '=https' --proto-redir '=https' --tlsv1.2 --max-filesize 5242880`, strict `awk` SHA-256 verification, `bash -n`, `grep -m1 VERSION=`, `cp -pf` `.bak`, atomic same-dir rename).
  - Added `--self-update [--yes]` CLI flag (refusing non-root/non-TTY without `--yes` and rejecting stray `--yes`), interactive menu option `8. Check for / Install sys-health updates` (exiting `0` immediately after update), and updated banner hints and hermetic Fixtures `27.1`, `27.3`, `27.5`, `27.6`.
- **`shellcheck -S error` Cleanup (`sys-health.sh`, `dev-tools/test-suite.sh`, `PATCH-077`)**:
  - Fixed `SC1105` arithmetic-context file test syntax errors (`(( qrc != 0 )) && [[ -s "$errfile" ]]`) in orphan revalidation guards, `SC2316` (`local -r dropped_message_id=...`) in `check_journal_flood()`, and `SC2168` (`local` outside functions) in the main menu loop, adding Fixture `28.1` to prevent regression.

---

## [2.65] - 2026-12-19

### Added & Hardened (SDDM Wayland-Only Audit, `xorg-server` Major ABI Preflight & `Xorg.0.log` Diagnostics / PATCH-068)
- **SDDM `DisplayServer` Precedence Parser & Wayland-Only Hygiene (`_get_sddm_display_server`, `_check_sddm_wayland_session_hygiene`, `check_desktop_session_hygiene`, `generate_summary_json`, MOD-07/MOD-08, `PATCH-068`)**:
  - Parses effective `[General]` `DisplayServer` strictly per `sddm.conf(5)` / `ConfigReader` precedence (`/usr/lib/sddm/sddm.conf.d/*.conf` → `/etc/sddm.conf.d/*.conf` → `/etc/sddm.conf`, `LC_ALL=C` lexical sort, last wins), ignoring non-`.conf` files (e.g. `*.conf.orig`), tolerating malformed section headers (e.g. `[Theme` without `]`), handling case-insensitive keys/values, and resetting to `unset` on empty `DisplayServer=`.
  - Reports `WARN` and emits `SDDM_X11_ON_WAYLAND_ONLY` when `display-manager.service` resolves to `sddm.service`, `/usr/share/wayland-sessions/*.desktop` >= 1, no `/usr/share/xsessions/*.desktop` exist, and effective `DisplayServer` is `x11`, `x11-user`, or `unset`, with guidance for `/etc/sddm.conf.d/10-wayland.conf`, `/etc/sddm.conf` precedence, and `/var/lib/sddm/.config/kwinoutputconfig.json`.
  - Emits a gentle `INFO` note (without incrementing `WARNINGS`) when `DisplayServer=wayland` is active with >1 connected DRM monitor and `/var/lib/sddm/.config/kwinoutputconfig.json` is missing in a readable directory — silently skipping on non-root `Permission denied`.
- **Major `xorg-server` Bump Preflight Warning (`_check_xorg_server_major_bump_risk`, `run_guarded_upgrade`, MOD-03, `PATCH-068`)**:
  - Warns during upgrade manifest review when pending official repository updates change the major version of `xorg-server` (`<old> -> <new>`, epoch-stripped, upgrade or downgrade), a legacy `nvidia-<digits>xx-utils` package is installed (via shared `_query_alpm_nv_pkgs()`), and SDDM uses X11 (`x11`/`x11-user`/`unset`), explicitly noting that `xorg-xwayland` operates independently of `nvidia_drv.so`.
- **Xorg Video Driver ABI Mismatch Diagnostics (`_check_xorg_abi_mismatch_logs`, `check_previous_boot`, `generate_summary_json`, MOD-01/MOD-08, `PATCH-068`)**:
  - Scans `Xorg.0.log` and `Xorg.0.log.old` requiring both `module requirement mismatch` and `no screens found` (preventing single-marker false positives) and emits `XORG_VIDEO_DRIVER_ABI_MISMATCH` with remediation guidance, including when no `-1` journal boot exists.
  - Suppresses stale pre-boot logs (`mtime < btime`) when SDDM `DisplayServer=wayland` is already active while still flagging fresh current-boot failures.
- **Hermetic Regression Tests (`dev-tools/test-suite.sh`)**:
  - Added Fixtures `9.10`, `22.8–22.9`, and `23.5–23.8` (`168/168` tests passing).

---

## [2.64] - 2026-11-26

### Added & Hardened (EOS-SRE Architectural Audit - Cross-Boot GPU/PCIe Forensics, Xid/AER Classification & Multi-Kernel NVIDIA Coverage / PATCH-066 & PATCH-067)
- **Cross-Boot GPU/PCIe Crash Forensics (`check_previous_boot`, `show_ai_context`, MOD-01/MOD-08, `PATCH-066`)**:
  - Extended `check_previous_boot()` with a bounded `-b -1 -k` kernel log scan (`tail -n 200` / `tail -n 1`) and shared `_classify_gpu_pcie_fault()` classifier to capture `NVRM: Xid`, `GPU has fallen off the bus`, `pcieport` Uncorrected/Fatal AER, `amdgpu` ring/job timeouts, and `i915`/`xe` GPU hangs from the previous crashed boot.
  - Emits dedicated `actionable_remediations` codes (`GPU_BUS_DROP_HW_SUSPECT`, `PCIE_AER_ERROR`, `PREV_BOOT_GPU_FAULT`) instead of collapsing GPU crash reboots into generic `SYS_UNCLEAN_SHUTDOWN`, and triggers `evidence.gpu_dkms` in `show_ai_context()` when `previous_boot` flags `gpu_crash=YES`.
- **Xid Hardware-vs-Driver Decoder & Sysfs PCIe Link Audit (`check_gpu`, `check_gpu_errors`, `generate_summary_json`, MOD-05/MOD-08, `PATCH-066`)**:
  - Added priority classification in `check_gpu_errors()` distinguishing hardware/bus-drop faults (`Xid 48/61/62/79`, `GPU has fallen off the bus`, `pcieport` Uncorrected/Fatal AER) from driver/shader faults (`Xid 13/31/43/109`) with slot-safe regex matching so PCI bus numbers such as `(PCI:0000:61:00)` never false-match `Xid 61`.
  - Added unprivileged `sysfs` PCIe link width and `aer_dev_fatal`/`aer_dev_nonfatal` inspection in `check_gpu()` bounded by the parent bridge's `max_link_width` and gated on `power/runtime_status != "suspended"` (D3cold/ASPM-safe), emitting `PCIE_LINK_DEGRADED` on true link width degradation or fatal/non-fatal AER errors.
- **Multi-Kernel NVIDIA Driver Coverage & ABI Mismatch Detection (`_query_alpm_nv_pkgs`, `_audit_nvidia_kernel_coverage`, `_check_nvidia_abi_mismatch`, `check_gpu`, `run_guarded_upgrade` Gate 5, MOD-03/MOD-05/MOD-08, `PATCH-067`)**:
  - Audits physical `nvidia.ko*` presence across every installed kernel (`/usr/lib/modules/*/pkgbase`) and detects conflicting NVIDIA kernel-module packages (`nvidia-open` vs `nvidia-open-dkms`, legacy vs modern, open vs closed) while allowing valid dual-prebuilt pairs (`nvidia` + `nvidia-lts`, `nvidia-open` + `nvidia-open-lts`) and ignoring non-module utilities (`nvidia-settings`, `nvidia*-utils`), emitting `NVIDIA_MULTI_KERNEL_COVERAGE_GAP` and blocking conflicting variants in Gate 5.
  - Added shared `_check_nvidia_abi_mismatch()` comparing `/proc/driver/nvidia/version` (supporting both Closed and Open Kernel Module version headers) against installed `nvidia*-utils` packages, surfacing `NVIDIA_ABI_MISMATCH_REBOOT_REQUIRED` ahead of `GPU_PHANTOM_DRIVER` when NVML fails prior to reboot and warning in Gate 5.
- **Hermetic Regression Tests (`dev-tools/test-suite.sh`)**:
  - Added Fixtures `5.11–5.14`, `9.9`, and `22.5–22.7` (`161/161` tests passing) covering cross-boot `Xid 79`/AER/`amdgpu` forensics, slot-safe Xid classification, PCIe link degradation with parent-bridge cap and D3cold tolerance, multi-kernel NVIDIA coverage/conflicts, and Closed/Open NVIDIA ABI mismatch detection.

---

## [2.63] - 2026-11-17

### Fixed & Hardened
- **Non-Interactive `--audit`/`--batch` `sudo -n` Hardening & Zero False `ALL_CLEAR` (`sys-health.sh`, `dev-tools/test-suite.sh`, MOD-01/MOD-05/MOD-07/MOD-08)**:
  - Unified non-interactive elevation probes via `_sudo_nonint_available()` (`sudo -n true </dev/null`) and tracked skipped root-required probes in `ROOT_SKIPPED_CHECKS` (`kernel_modules`, `initramfs`, `bootloader_sync`, `smart`, `package_integrity` with locale-safe `LC_ALL=C pacman -Qk`).
  - Guarded top-level `HAVE_SUDO` initialization against invoking interactive `sudo -v` when `ACTION == "audit"` even under PTY (`[[ -t 0 && -t 1 ]]`), and replaced false `ALL_CLEAR` / exit `0` when root-required probes are skipped with explicit `PARTIAL_AUDIT`, `audit_complete: false`, `root_skipped_checks` (in both `jq` and `no-jq` fallback + partial-run preservation), stdout `Skipped (root required)` banner, and exit code `2`; added Part 25 Fixtures 25.1–25.3 (`153/153` tests passing).
- **Partial-Run `summary.json` Preservation & Atomic Write (`generate_summary_json`, `run_guarded_upgrade`, MOD-08, `PATCH-059`)**:
  - Added per-probe execution flags (`*_CHECK_RAN`) and `_reset_partial_run_telemetry_state()` so partial workflows such as `run_guarded_upgrade()` update `timestamp`, `run_id`, `environment`, and `gpu` while preserving previously audited `checks.desktop_indexers`, `checks.journal_rate_limit`, `checks.mirrors`, `checks.standalone_software`, `security`, `firmware`, `firewall`, `gaming`, `status`/`counts`/`flagged`/`actionable_remediations`, and `dynamic_sample` instead of overwriting them with `"unknown"` / `false`.
  - Replaced direct `> "$SUMMARY_FILE"` redirection with atomic temp-file writes (`${SUMMARY_FILE}.tmp.$$` + `mv -f`) to eliminate truncated JSON reads by external watchers.
- **Selective `--mirrors` Telemetry Refresh (`run_mirrors_action`, MOD-11, `PATCH-059`)**:
  - Extracted `run_mirrors_action()` for `ACTION == "mirrors"`: upon `refresh_and_rank_mirrors 1` exit codes `0` or `2`, re-runs `check_mirrorlist_age()` and updates `.checks.mirrors` plus `mirrorlist_age` entries in `flagged`, `actionable_remediations`, `counts`, and `status` without clobbering unrelated sections (exit code `1` leaves `summary.json` untouched).
- **Hermetic Regression Tests (`dev-tools/test-suite.sh`)**:
  - Added Test 1.9 (partial-run `summary.json` preservation & corrupt JSON recovery) and Fixture 12.7 (`run_mirrors_action` `rc=0`/`rc=2`/`rc=1` matrix) (`142/142` tests passing).
- **Actionable Remediation Routing for GPU & Read-Only Root (`generate_summary_json`, MOD-08, `PATCH-060`)**:
  - Fixed dead remediation branches in `generate_summary_json()` where `gpu|gpu_errors` (`phantom_driver`, `software_rendering`) and `root_space` (`status=read_only`) matched against undeclared `"$details"` instead of `"$rest"`, restoring emission of `GPU_PHANTOM_DRIVER`, `GPU_SOFTWARE_RENDERING_FALLBACK`, and `STORAGE_ROOT_READ_ONLY` (`risk: "CRITICAL"`).
  - Added Test 1.10 (`test_remediation_code_routing_gpu_and_root_space`) in `dev-tools/test-suite.sh` covering all specific discriminators, fallback paths (`GPU_DRIVER_OR_LOG_STALL`, `STORAGE_ROOT_SPACE_CRITICAL`), and caller `$details` anti-poisoning (`143/143` tests passing).
- **Full 52/52 Remediation Code Coverage, Axis 7 Guard & `SC2154` Gate (`dev-tools/`, MOD-08, `PATCH-062`)**:
  - Added Test 1.11 (`test_remediation_code_matrix_all_remaining`) in `dev-tools/test-suite.sh` covering all 41 previously untested remediation codes (`52/52` total in `generate_summary_json()`), fallback arms, `FIREWALL_ACTIVE=false` `INFO` emission, and caller local-scope anti-poisoning assertions, plus initialized `local k_initrd=""` to clear `SC2154`, and added Fixture 24.9 (`145/145` tests passing).
  - Added **Axis 7 (Remediation Code Coverage Guard)** to `dev-tools/lint-universalism.sh`, enforcing that every unique remediation `code` inside `generate_summary_json()` is referenced in `dev-tools/test-suite.sh`.
  - Added a dedicated `shellcheck -x -s bash -i SC2154 -f gcc` gate in `dev-tools/verify-bash.sh` (without `-S error` warning suppression) covering `dev-tools/*.sh` and the extracted `generate_summary_json()` slice.
- **Full-Monolith `SC2154` Gate, Axis 8 Duplicate Function Guard & CI Parity (`sys-health.sh`, `dev-tools/`, `.github/workflows/ci.yml`, `PATCH-063`)**:
  - Removed duplicate `detect_aur_helper()` definition in `sys-health.sh` (keeping canonical definition at line 8107).
  - Switched primary `shellcheck -S error` pass in `dev-tools/verify-bash.sh` to `-f gcc` for 1-line diagnostic errors and expanded `SC2154` checking across the entire `sys-health.sh` monolith plus `dev-tools/*.sh`.
  - Added **Axis 8 (Duplicate Top-Level Function Definition Guard)** and multi-definition `generate_summary_json()` scanning to `dev-tools/lint-universalism.sh`, unified `.github/workflows/ci.yml` onto `./dev-tools/verify-bash.sh` with `libsystemd-dev`, and added Fixture 24.10 (`146/146` tests passing).
- **Selective `--software` Telemetry Refresh & No-`jq` Atomic Fallback Protection (`run_software_updates`, `generate_summary_json`, MOD-04/MOD-08, `PATCH-061` / `PATCH-065`)**:
  - Updated `run_software_updates()` to track standalone update mutations (`uv`, `goose`, `flatpak`, `rustup` in single or batch mode) and selectively refresh `.checks.standalone_software` in `summary.json` upon exit (as well as after non-interactive `sys-health --software` audits when `summary.json` exists on disk) without redundant double network probing or clobbering unrelated sections (`mirrors`, `security`, `firmware`, `firewall`, `gaming`, `flagged`, `counts`).
  - Hardened the no-`jq` fallback path in `generate_summary_json()` to guard `warn_list_json` and `j_source_group_json` behind `command -v jq &>/dev/null` (eliminating `jq: command not found` on `stderr`), preserve existing non-empty `summary.json` during partial runs (`AUDIT_FULL_RAN != true`), and write via atomic temp-file rename (`${SUMMARY_FILE}.tmp.$$` + `mv -f`).
  - Added Test 1.12 (no-`jq` fallback preservation, atomic write & zero `stderr` assertion) and Fixture 12.8 (5-state interactive & non-interactive `--software` refresh matrix).
- **Parallel Full-Monolith `SC2154`/`SC2155` Gate, Deterministic CI Test Count & `README.md` Sync Guard (`dev-tools/verify-bash.sh`, `dev-tools/test-suite.sh`, `README.md`, `PATCH-064` / `PATCH-065`)**:
  - Expanded the second `shellcheck` pass in `dev-tools/verify-bash.sh` from `-i SC2154` to `-i SC2154,SC2155` and parallelized both `shellcheck` passes (`-S error` and `-i SC2154,SC2155`) with deterministic error precedence and `trap` temp-file cleanup (cutting `shellcheck` wall-clock time from ~49.2s to ~29.4s).
  - Closed the missing `else` branch in `Test 1.2` (`dev-tools/test-suite.sh`) for hosts/CI runners without `~/.local/state/system-health/summary.json`, added Step 5 (`readme_sync`) in `dev-tools/verify-bash.sh` enforcing `README.md` badge/Coverage parity with `pass_count`, removed dead links to `.gitignore`d local files in `README.md`, and added Fixtures 24.11 & 24.12 (`150/150` tests passing).

---

## [2.62] - 2026-11-14

### Fixed & Hardened (EOS-SRE Architectural Audit - Journald Binary Export Sanitization, Systemd UUID Contract & Verification Tooling / PATCH-055)
- **Journal Rate-Limit Contract & Binary Export Hygiene (`check_journal_flood`, MOD-07, `PATCH-055`)**:
  - Corrected `dropped_message_id` from `fc2e22bc6ee647b6b90729ab34a250b1` (`SD_MESSAGE_COREDUMP`) to `a596d6fe7bfa4994828e72309e95d61e` (`SD_MESSAGE_JOURNAL_DROPPED` per `/usr/include/systemd/sd-messages.h`).
  - Sanitized `journalctl -o export` command substitution pipeline with `| tr -d '\0'` to prevent Bash `ignored null byte in input` warnings on little-endian binary journal fields.
- **SRE Verification Tooling & Hermetic Tests (`dev-tools/`)**:
  - Added `dev-tools/lint-universalism.sh` (systemd `SD_MESSAGE_*` contract validation, null-byte pipeline hygiene, rig-bias checks, version sync, and OPSEC `.gitignore`/git tracking gates) and `dev-tools/verify-bash.sh -q` (`bash -n`, `shellcheck`, linter, and `test-suite.sh -q`).
  - Hardened Fixture 16.4 with strict `MESSAGE_ID=a596d6fe7bfa4994828e72309e95d61e` CLI contract assertion, added Fixture 16.6 for binary `-o export` null-byte resilience, and added Part 24 adversarial tooling tests (134/134 tests passing).
- **Tri-State Mirror Reachability Telemetry (`check_mirrorlist_age`, `generate_summary_json`, MOD-08/MOD-11, `PATCH-057`)**:
  - Replaced `false` default with semantic tri-state (`null` | `true` | `false`) for `checks.mirrors.arch_primary_alive` in `summary.json`, emitting `null` when mirror probing was not executed, `curl` is unavailable (`probe unavail`), no active mirrorlists exist, or the host is offline; `false` is emitted only when the primary mirror fails while internet control plane is verified online (`primary DEAD`).
  - Added Test 1.7 (unprobed `null` contract) and Fixture 12.5 (5-state mirror probe matrix) in `dev-tools/test-suite.sh` (138/138 tests passing).
- **Standalone Software Telemetry & Health Audit (`_probe_standalone_software_updates`, `check_standalone_updates`, `checks.standalone_software`, MOD-08/MOD-11, `PATCH-058`)**:
  - Unified standalone 3rd-party software probing (`uv`, `goose`, `flatpak`, `rustup`) into reusable `_probe_standalone_software_updates()` with root execution guardrails (`_TEST_EUID`), ownership classification, and timeout resilience.
  - Added `check_standalone_updates()` to health audit pipeline and structured telemetry contract `checks.standalone_software` (`status`, `pending_count`, `pending_tools`) in `summary.json`.
  - Added Test 1.8 (`checks.standalone_software` schema & payload $\le 2000$ bytes) and Fixture 12.6 (5-case permutation matrix) in `dev-tools/test-suite.sh` (140/140 tests passing).

---

## [2.61] - 2026-11-01

### Added & Hardened (EOS-SRE Architectural Audit - Desktop Session Hygiene & Display Manager Login Loop Forensics / PATCH-054)
- **Desktop Session Hygiene & Login Loop Forensics (MOD-07, `PATCH-054`)**:
  - Implemented `check_desktop_session_hygiene()` detecting root-owned session authority files (`~/.Xauthority`, `~/.ICEauthority`, `~/.cache`), unmerged Display Manager PAM configuration conflicts (`/etc/pam.d/*.pacnew`), and deprecated legacy Xorg DDX driver `xf86-video-intel`.
  - Machine Telemetry & Remediation (MOD-08): Added structured actionable remediation codes `DESKTOP_SESSION_AUTHORITY_ROOT`, `PAM_PACNEW_DISPLAY_MANAGER_CONFLICT`, and `XORG_INTEL_DRIVER_DEPRECATED`.
  - Hermetic Regression Test Suite (Part 23): Added Fixtures 23.1–23.4 covering authority root ownership, PAM pacnew conflicts, deprecated DDX detection, and clean desktop session baseline (127/127 tests passing).

---

## [2.60] - 2026-11-01

### Added & Hardened (EOS-SRE Architectural Audit - ACPI S5 Wakeup Forensics, WoL & Windows Fast Startup / PATCH-053)
- **Previous Session Shutdown & ACPI S5 Wakeup Forensics (MOD-01, `PATCH-053`)**:
  - Implemented `_previous_boot_audit_wakeup` in `check_previous_boot()` detecting near-instant power-on loops ($\le 30$s) occurring after explicit `System Power Off` shutdown targets.
  - **Drill-Down Forensics & Remediation:** Contextual drill-down capture into `$LOG_FILE` inspecting active `/proc/acpi/wakeup` devices (USB XHC, PCIe PME), unprivileged sysfs Wake-on-LAN state, and Windows Dual-Boot / Fast Startup collision indicators.
  - Zero false-positive design: preserves clean pass for intentional restarts (`PASS ✔ (clean reboot)`) and standard poweroffs.
- **Machine Telemetry & AI Context (MOD-08, Schema 2.0)**:
  - Added `ACPI_SPURIOUS_POWEROFF_LOOP` actionable remediation code in `summary.json`.
- **Hermetic Regression Test Suite (Part 22)**:
  - Added Part 22 (Fixtures 22.1–22.4) in `dev-tools/test-suite.sh` validating clean reboots, normal power-offs, spurious S5 wakeups, and crash isolation (123/123 tests passing).

---

## [2.59] - 2026-10-30

### Added & Hardened (EOS-SRE Architectural Audit - Hardware Firmware, Security Advisories & Host Firewall / PATCH-050, PATCH-051, PATCH-052)
- **Hardware, Firmware & Peripherals (MOD-05) - Hardware Device Firmware Telemetry (`check_firmware_updates`, `PATCH-050`)**:
  - Implemented proactive firmware inspection via `fwupdmgr get-updates --json` (`timeout 3s`) probing pending device updates across SSDs, USB peripherals, and system boards.
  - **Secure Boot NVRAM Quirk Bypass:** Inspects `/sys/firmware/efi/efivars/SecureBoot-*` (byte 5) and gracefully detects disabled Secure Boot workstations, bypassing KEK/dbx NVRAM write failures as recognized quirks (`PASS ✔ (all devices up to date; N NVRAM quirk bypassed)`).
  - Clean degradation to `INFO ℹ (fwupdmgr unavailable)` when `fwupd` is not installed or unreachable.
- **Security & Vulnerability Audits (MOD-01, MOD-11) - Arch Security Tracker Telemetry (`check_arch_audit`, `PATCH-051`)**:
  - Upgraded `check_arch_audit` to leverage `arch-audit -u --json` (`timeout 3s`), exporting structured High/Critical severity CVE counts and affected package lists into Schema 2.0 JSON.
  - Enhanced degradation to `INFO ℹ (tracker unreachable)` on network or tracker timeouts.
- **Network & Zero-Trust Defense Depth (MOD-06, MOD-11) - Host Firewall Inspection (`check_firewall_status`, `PATCH-052`)**:
  - Multi-backend discovery supporting `firewalld`, `ufw`, and `nftables` with local `/etc/firewalld/firewalld.conf` default zone parsing.
  - Zero false-positive design with bounded 1s systemd checks, gracefully recognizing perimeter-protected LAN workstations (`PASS ✔ (perimeter router/LAN fallback)`).
- **Machine Telemetry & AI Context (MOD-08, Schema 2.0)**:
  - Added `firmware` block (`available`, `tool`, `updates_count`, `devices`, `pending_devices`).
  - Added `firewall` block (`available`, `active`, `backend`, `default_zone`, `details`).
  - Enriched `security` block with `cve_high_risk_count`, `cve_packages`, and actionable remediations (`HW_FIRMWARE_UPDATES_PENDING`, `SEC_VULNERABILITY_HIGH_RISK`, `NET_HOST_FIREWALL_DISABLED`).
- **Hermetic Regression Test Suite (`dev-tools/test-suite.sh`)**:
  - Added Part 21 with 10 test fixtures (Fixtures 21.1 to 21.10) covering firmware zero-updates pass, pending updates warn, NVRAM quirk bypass, missing tool fallback, arch-audit JSON high-risk warnings, tracker offline fallback, firewalld zone pass, ufw active pass, nftables pass, and perimeter fallback (`119/119 PASS`).

## [2.58] - 2026-10-28

### Fixed & Hardened (EOS-SRE Architectural Audit - Wayland Cold-Boot Modeset Jitter & Active Settling / PATCH-049)
- **Hardware, GPU & Silikon (MOD-05) - Wayland Compositor Telemetry Hardening (`check_gpu_errors`, `PATCH-049`)**:
  - **Cold-Boot False-Alarm Elimination:** Resolved the logic flaw in PATCH-043 where the 10-minute rolling window (`--since '-10 min'`) on cold boots (`uptime_sec < 600`) enveloped the initial DRM modeset negotiation burst (t=0s..2s), causing benign probe retries (such as 69 MST daisy-chain G-Sync rejections on proprietary NVIDIA) to falsely alert with `REVIEW_WARNINGS`.
  - **Three-Tier Temporal Windowing & Startup Grace Period:**
    - Explicit 120-second compositor startup grace period (`uptime_sec < 120`) allowing multi-monitor and MST link handshakes to settle without false warnings.
    - Added tight 60-second active settling window (`--since '-60s'`) probing real-time recurring stalls. Completed startup bursts with a quiet active window (`active_fail_count == 0`) cleanly degrade to `PASS ✔` notes.
    - True ongoing stalls actively incrementing in the last 60 seconds (`active_fail_count >= threshold`) trigger immediate `WARN ⚠`.
    - Removed arbitrary short-circuiting threshold `recent_fail_count > 10` that previously bypassed user-configured and dynamic thresholds.
- **Hermetic Regression Test Suite (`dev-tools/test-suite.sh`)**:
  - Added Fixture 5.8c verifying seamless pass of cold-boot probe bursts (69 events) with a quiet active settling window.
  - Added Fixture 5.9b verifying deterministic alerting on active recurring stalls during cold-boot (`109/109 PASS`).

## [2.57] - 2026-10-27

### Added & Hardened (EOS-SRE Architectural Audit - CPU Power Governance & Drift Detection / PATCH-048)
- **Hardware & Drivers (MOD-05) - CPU Power Governor & Drift Audit (`check_cpu_governor`, `PATCH-048`)**:
  - Implemented proactive verification of CPU power management and governor enforcement across online cores (`/sys/devices/system/cpu/cpu*/cpufreq/scaling_governor`).
  - **Legacy Config Drift Detection:** Detects `cpupower.service` enabled with deprecated `/etc/default/cpupower` configurations ignored by upstream cpupower 7.3+ (`/etc/default/cpupower-service.conf`), averting silent failure and performance degradation.
  - **Silent No-op Service Detection:** Detects enabled `cpupower.service` with no active directives defined in `cpupower-service.conf`.
  - **Runtime Desync Detection:** Warns when active scaling governor does not match configured service governor (`governor_mismatch`).
  - **Conflicting Daemons Detection:** Detects concurrent activation of conflicting power daemons (`cpupower`, `power-profiles-daemon`, `tlp`, `auto-cpufreq`).
  - **Universalism & Virtualization:** Transparent handling of host-managed virtual guests (KVM/QEMU) and unmanaged kernel defaults (`PASS ✔`), preserving battery and server profiles without hardcoding performance bias.
- **Machine Telemetry & AI Context (MOD-08, Schema 2.0)**:
  - Added structured tags `HEALTH cpu_governor=(WARN|PASS|INFO)` in telemetry log and `generate_summary_json()`.
  - Added actionable remediation entries (`CPU_GOVERNOR_LEGACY_CONFIG_DRIFT`, `CPU_GOVERNOR_SERVICE_UNCONFIGURED`, `POWER_SERVICES_CONFLICT`, `CPU_GOVERNOR_DESYNC`) in `summary.json`.
  - Linked `cpu_governor` flagged events to systemd evidence routing in `show_ai_context()`.
- **Hermetic Regression Test Suite (`dev-tools/test-suite.sh`)**:
  - Added Part 20 with 6 new test fixtures (Fixtures 20.1 - 20.6) covering legacy config drift, unconfigured service, governor desync, cpupower pass, kernel default pass, and VM guest host management (`107/107 PASS`).

## [2.56] - 2026-10-25

### Added & Hardened (EOS-SRE Architectural Audit - Guarded System Upgrade Hardening / PATCH-045, PATCH-046, PATCH-047)
- **Guarded System Upgrade (MOD-03) Pre-Flight Safety & Reversibility (`PATCH-045`–`047`)**:
  - **PATCH-045 (`_classify_pacman_lock`):** Authoritative ALPM database lock classification using open file descriptors (`fuser`/`lsof`) with `(( EUID == 0 ))` and `sudo -n` privilege detection. Closed the unprivileged `fuser` gap by routing unprivileged checks with active resident background daemons (`packagekitd`/`pamac-daemon`) to `UNDETERMINED` (forbidding manual `db.lck` deletion), while segregating idle resident daemons from active CLI installers (`pacman`, `yay`, `paru`, `pikaur`, `makepkg`, `eos-update`).
  - **PATCH-046 (`_extract_pending_keyrings`):** Dynamic multi-distro `*-keyring` discovery (`archlinux-keyring`, `endeavouros-keyring`, `cachyos-keyring`, `chaotic-keyring`, etc.) from pending repository manifests, executing upfront trustdb synchronization strictly after user confirmation and immediately before the main upgrade transaction.
  - **PATCH-047 (`_detect_snapshot_provider`, `_create_preupgrade_snapshot`):** Pre-Flight Snapshot Safety Net inspecting filesystem and snapshot state in Gate 1 (with a 5 GiB free-space advisory on Btrfs) and creating the snapshot only after user confirmation. Includes ALPM hook deduplication (`*snap-pac-pre.hook`, `*timeshift-autosnap*.hook`), exact `SUBVOLUME="/"` Snapper config matching with unprivileged `sudo -n snapper list-configs` fallback, unconfigured `snap-pac` detection (`SNAP_PAC_UNCONFIGURED`), Timeshift `On-demand` (`O`) retention pruning (max 3 snapshots), and clean `no-op` on `ext4` / non-Btrfs roots.
  - **Hermetic Regression Test Suite (`dev-tools/test-suite.sh`):** Added non-tautological Fixtures 9.6, 9.7, and 9.8 directly invoking the new helper functions in isolated mock roots (`101/101 PASS`).

### Fixed & Hardened (EOS-SRE Architectural Audit - Hardware & Wayland Modesetting / PATCH-044)
* **Hardware & GPU (MOD-05):** Implemented two-stage temporal windowing in `check_gpu_errors` (`journalctl --since '-10 min'`) eliminating false-positive `WARN ⚠` alerts during EDID/MST mode-probing bursts at Wayland startup (startup burst filter).
* **Universal Wayland Compositor Telemetry:** Extended modesetting error detection regex to cover wlroots-based compositors (`Hyprland`, `Sway`).
* **Test Suite:** Added hermetic Fixture 5.8b to `dev-tools/test-suite.sh` verifying seamless degradation of the startup burst to `PASS ✔` status (11/11 tests in Part 5, 98/98 overall suite).

### Added & Hardened (EOS-SRE Architectural Audit - Selective Evidence AI-Context & CI Workflow / BUNDLE 3 / PATCH-015 & PATCH-016)
- **MOD-08 AI Telemetry & Selective Evidence Routing (`sys-health --ai-context`, PATCH-015)**:
  - Added dedicated CLI option `sys-health --ai-context` producing an ultra-compact, token-lean diagnostic envelope (<800 tokens, 100% ANSI-free JSON) specifically tailored for LLM agents (Goose, SysPilot, Claude Code, Cursor).
  - Implemented dynamic cache freshness and staleness detection (`cache_stale: true/false`, `age_seconds: N`) with a 300-second (5-minute) TTL gate.
  - Implemented graceful fallback when no previous audit is present (clean `UNKNOWN` status JSON with guidance to run `--audit`).
  - Implemented dynamic Selective Evidence Routing in `ACTION_REQUIRED` and `REVIEW_WARNINGS` states:
    - Failed systemd services (system or user): extracts failing unit name, status, and up to 20 lines of `journalctl` logs into `evidence.systemd`.
    - GPU and DKMS advisories: extracts sections 3–6 of `software-state.txt` into `evidence.gpu_dkms`.
    - Bootloader, initramfs, and kernel issues: extracts sections 7–9b of `software-state.txt` into `evidence.boot_storage`.
  - In `ALL_CLEAR` healthy state, evidence payloads are omitted (`evidence: {}`), keeping token consumption at ~400 tokens (<1500 bytes).
- **GitHub Actions CI Automation (`.github/workflows/ci.yml`, PATCH-016)**:
  - Created automated CI pipeline for open-source repository maintaining multi-hardware Arch Linux portability.
  - Validates bash syntax (`bash -n`) across all executable scripts (`sys-health.sh`, `slice.sh`, `test-suite.sh`).
  - Enforces ShellCheck linting without errors or style regressions.
  - Executes hermetic regression test suite in isolated root.
  - Enforces machine telemetry contract verification (strict JSON validation, zero ANSI escape sequences, byte budget thresholds).
- **Hermetic Regression Test Suite (`dev-tools/test-suite.sh`)**:
  - Added Part 19 with 6 new test fixtures covering `--ai-context` fallback, `ALL_CLEAR` byte budgets, selective evidence routing for systemd, GPU/DKMS, bootloader/initramfs, and cache staleness TTL.
  - All 97/97 tests passing (100% PASS).

---

## [2.54] - 2026-10-24

### Added & Hardened (EOS-SRE Architectural Audit - Network Topology Mock-Suite & 4-State Determinism / BUNDLE 2 / PATCH-033 & PATCH-017)
- **MOD-11 Network & Topology Resilience Mock-Suite (PATCH-033)**:
  - Hermetic routing and topology test suite in `dev-tools/test-suite.sh` (Part 18): test fixtures for default gateway absence, resilience against false-positive `metered connection` alerts on virtual interfaces/bridges, and support for stealth routers (pfSense ICMP drop).
  - Hardened NetworkManager metered connection detection. Virtual interfaces, bridges, and tunnels (`virbr*`, `docker*`, `br-*`, `tailscale*`, `tun*`, `wg*`, `tap*`, `veth*`, `zt*`) are ignored, restricting `WARN ⚠` alerts strictly to physical Ethernet interfaces (`^(en[a-z0-9]+|eth[0-9]+)$`).
  - Extended resilience for pfSense firewall gateways to cover the complete set of ARP neighbor states (`REACHABLE|DELAY|STALE|PERMANENT|PROBE`) as well as IPv6 neighbor probes for pure-IPv6 networks.
- **Four-State Deterministic Status Model (PATCH-017)**:
  - Eliminated silent returns (`return` without `add_row`) in `check_fstrim()` and `check_arch_news()` when external tools are missing (`systemctl`, `curl`) or running in offline/non-systemd environments.
  - Eliminated unconditional false `PASS ✔ (AC Desktop power)` in `check_power()` inside virtual machines (KVM/QEMU), containers (`INFO ℹ`), and laptops with missing/undetected batteries (`WARN ⚠`).
  - `detect_chassis()`: Added virtualization detection support (`systemd-detect-virt`) and extended SMBIOS chassis IDs for tablets and convertibles (chassis 30, 31, 32).
- **Hermetic Regression Test Suite (`dev-tools/test-suite.sh`)**:
  - Expanded regression test suite with Part 18 (7 new test fixtures).
  - All 91/91 tests passing successfully (100% PASS).

---

## [2.53] - 2026-10-24

### Added & Hardened (EOS-SRE Architectural Audit - Context-Aware Services Triage & Mirror Telemetry / BUNDLE 1 / PATCH-035 & PATCH-044)
- **MOD-07 System Health & Services (`check_failed_services`, Issue #5)**:
  - Extracted primary failed unit name (`unit=$first_svc` for system units, `unit=$first_user_svc` for user units) in `HEALTH` log lines.
  - Implemented contextual, unit-specific actionable remediations in `generate_summary_json()` with direct `journalctl` inspection and `reset-failed` commands.
  - Added dedicated explanations for known Arch/EOS oneshot maintenance timers (`systemd-tmpfiles-clean.service`, `fstrim.service`, `plocate-updatedb.service`, `btrfs-scrub@*.service`, `logrotate.service`).
  - Enforced strict unprivileged user session context (`systemctl --user`, strictly zero `sudo`).
  - Added regression Fixture 4.4 in `dev-tools/test-suite.sh` validating unit extraction and triage commands.
- **MOD-08 & MOD-11 Network & AI Telemetry (`check_mirrorlist_age`, `generate_summary_json`, SysPilot ISSUE-DDE9)**:
  - Preserved active mirror state across global variables (`MIRROR_PRIMARY_DEAD`, `MIRROR_PRIMARY_ALIVE`, `MIRROR_ARCH_AGE_DAYS`, `MIRROR_ARCH_SERVERS`, `MIRROR_DISTRO_AGE_DAYS`, `MIRROR_DISTRO_SERVERS`, `MIRROR_STATUS_LABEL`, `MIRROR_STATUS`).
  - Added additive `checks.mirrors` object to `summary.json` (schema 2.0) exposing mirror status, latency/reachability, and server counts for desktop dashboards and applets without extra network requests.
  - Added regression Test 1.6 in `dev-tools/test-suite.sh` asserting schema 2.0 mirrors contract.
- **Hermetic Regression Test Suite (`dev-tools/test-suite.sh`)**:
  - Expanded regression test suite to 84 hermetic tests across 17 parts.
  - All 84/84 tests passing (100% PASS).

---

## [2.52] - 2026-10-23

### Fixed & Hardened (EOS-SRE Architectural Audit - Wayland Compositor GPU Telemetry Hardening / PATCH-043 / ARGON-20261023-MOD-005)
- **MOD-05 Hardware & GPU Diagnostics (`check_gpu_errors`)**:
  - Extended `check_gpu_errors()` with active Wayland compositor telemetry (`kwin_wayland`, `gnome-shell`, `Hyprland`).
  - Added dynamic DPMS modeset jitter filtering (`Modeset failed: Invalid argument` / `Atomic commit failed`), preventing false-positive warnings during DisplayPort 1.2 MST display wakeups while logging telemetry notes.
  - Added immediate detection of critical Wayland GPU failures (`Page flip timed out`, `EGL_CONTEXT_LOST`, `Failed to create framebuffer`, `plasma-kwin_wayland` segfaults).
  - Preserved legacy Xorg fliplock inspection for X11 sessions.
  - Added Fixtures 5.8, 5.9, and 5.10 to `dev-tools/test-suite.sh`.
  - All 82/82 regression tests passing (100% PASS).

---

## [2.51] - 2026-10-23

### Fixed & Hardened (EOS-SRE Architectural Audit - Wayland Modernization & Gaming Suite / PATCH-042 / ARGON-20261023-MOD-012)
- **MOD-12 Gaming & Steam Readiness Suite (`check_gaming`, `detect_gaming_system`, line 213)**:
  - Eliminated legacy rig-bias for Maxwell GTX 970 under Wayland, harmonizing with universal modern GPU architecture.
  - Added deterministic Wayland protocol probing: verified explicit sync (`wp_linux_drm_syncobj_manager_v1`), low-latency tearing (`wp_tearing_control_v1`), and `xorg-xwayland` readiness.
  - Added NVIDIA KMS modeset audit (`nvidia_drm.modeset=1`) for Wayland sessions inspecting sysfs (0400 readable/mock), cmdline, and modprobe.d to prevent silent display stalls.
  - Fixed root elevation defect in line 213: exempted unprivileged CLI `--gaming` (`-g`) from triggering interactive `sudo -v` authentication.
  - Hardened `detect_gaming_system()` to honor `SYS_HEALTH_ROOT` hermetic root trees.
  - Expanded regression test suite (`dev-tools/test-suite.sh` Part 13) with fixtures 13.6, 13.7, and 13.8.
  - All 79/79 regression tests passing (100% PASS).

---

## [2.50] - 2026-10-22

### Fixed & Hardened (EOS-SRE Architectural Audit - System Health & Services Hardening / ARGON-20261022-MOD-07-HARDENING)
- **MOD-07 System Health & Services (`check_root_space`, `check_sysrq`, `add_row`)**:
  - Hardened `check_root_space` with 3-second timeout protection on `df -P` to prevent hangs on unresponsive or degraded mounts.
  - Added proactive inode exhaustion detection (`df -Pi`) flagging `FAIL ✖` when filesystem inodes exceed 95% capacity.
  - Enhanced `check_sysrq` evaluation to support dynamic bitmask inspection (`(sysrq_val & 176) == 176`), correctly acknowledging safe custom/upstream REISUB policies.
  - Fixed fallback category routing in `add_row` by mapping "Desktop Indexers", "Journal Rate Limit", and "Orphan packages" to the `SYS` table.
- **Hermetic Regression Test Suite Expansion (`dev-tools/test-suite.sh`)**:
  - Hardened Fixture 14.1 against interactive `gum spin` shell function shadowing.
  - All 76/76 regression tests passing (100% PASS).

---

## [2.49] - 2026-10-20

### Fixed & Hardened (EOS-SRE Architectural Audit - Transactional Mirrorlist Publication & Pacnew Retirement / PATCH-MIRROR-PACNEW-001)
- **MOD-11 Network L7, Mirror Ranking & Pacnew Auto-Retirement (`_apply_staged_mirrorlist`, `refresh_and_rank_mirrors` / PATCH-MIRROR-PACNEW-001)**:
  - Implemented atomic staging publication via root-owned `mktemp -p "$target_dir"` and same-filesystem `mv -fT`, replacing non-atomic in-place `install`.
  - Added strict symlink, directory safety, and dynamic pacman DB lock (`$db_path/db.lck`) checking prior to staging and final publication.
  - Implemented pre-mutation identity/hash snapshot (`_snapshot_mirrorlist_pacnew`) capturing inode, size, mtime, ctime, uid, gid, mode, SHA-256 and ALPM package ownership.
  - Implemented safe, post-verification retirement of stale `.pacnew` mirrorlists (`_retire_unchanged_mirrorlist_pacnew`), moving unchanged `.pacnew` files into secure 0600 technical archives (`*.sys-health-retired-pacnew.*`) upon verified update.
  - Guaranteed fail-closed `.pacnew` preservation for concurrent modifications during ranking, active pacman transactions, non-root ownership, symlink targets, or direct-writer rankers (CachyOS / Manjaro).
  - Added hermetic regression test suite Part 17 covering `.pacnew` retirement success, symlink guard preservation, and post-verification rollback integrity.
  - Expanded test suite coverage from 73/73 to 76/76 tests passing (100% PASS).

## [2.48] - 2026-10-18

### Fixed & Hardened (EOS-SRE Architectural Audit - Desktop Indexers & Journal Rate Limit / PATCH-041)
- **MOD-07 System Services & Indexer Triage (`check_desktop_indexers` & `check_journal_flood` / PATCH-041)**:
  - Added multi-user KDE Baloo (Plasma 5 & 6), GNOME LocalSearch (`localsearch-3.service`), and legacy Tracker (`tracker-miner-fs-3.service`) health discovery via active systemd user managers (`user@*.service`), eliminating caller/root privilege bias.
  - Implemented non-failing evaluation for intentional disablement/inactivity (e.g. `Indexing-Enabled=false`), asserting `PASS ✔` without machine-specific branding or false-alarm warnings.
  - Added bounded, unit-scoped journal inspection during detected restart/activation spikes, capturing LMDB corruption signatures (`MDB_CORRUPTED`, `mdb_put`, `segmentation fault`) into actionable `WARN ⚠` states without destructive disk mutations.
  - Added structured journald rate-limit and log throttling discovery using the native `SD_MESSAGE_JOURNAL_DROPPED` message ID (`fc2e22bc6ee647b6b90729ab34a250b1`) over a 15-minute sliding window with typed dropped counts and bounded source-group hints.
  - Hardened journal disk-usage parser against systemd numeric outputs lacking explicit 'B' suffixes (e.g. `158.8M`).
- **MOD-08 AI Telemetry & JSON Contract (`generate_summary_json` / PATCH-041)**:
  - Added schema-2.0 additive checks for `desktop_indexers` (multi-user observations array with integer database bytes and boolean flags) and `journal_rate_limit` (disk bytes, dropped messages, and access coverage).
  - Prepared structured JSON contracts for zero-cost SysPilot desktop tray and triage decoupling without background process thrashing.
- **Hermetic Regression Test Suite Expansion (`dev-tools/test-suite.sh`)**:
  - Added Part 16: Desktop Indexers & Journal Rate Limit (5 hermetic fixtures: Baloo disabled-by-policy, corruption loop, GNOME LocalSearch discovery, journal throttling event, and disk usage byte parsing).
  - Expanded test suite coverage from 68/68 to 73/73 tests passing (100% PASS).

---

## [2.47] - 2026-10-03

### Fixed & Hardened (EOS-SRE Architectural Audit - TUI ANSI Table Alignment Hotfix / PATCH-040)
- **MOD-14 TUI, ANSI & Report Engine Alignment Hotfix (`render_audit_section` / PATCH-040)**:
  - Eliminated format string argument desynchronization (`10 specifiers : 9 arguments`) in row rendering `printf`.
  - Restored uniform `$c_border` styling (`\033[38;5;240m`) across all middle dividers and outer right borders, eliminating color bleeding where line 1 rendered bright white dividers while wrapped continuation rows rendered dark gray.
  - Restored column padding space (`\033[38;5;240m│ `) to eliminate unpadded text collisions (`│PASS`).
  - Added Fixture 15.3 in `dev-tools/test-suite.sh` simulating interactive PTY table rendering with continuation row boundary checks.
  - Expanded hermetic regression test suite to 68/68 passing tests (100% PASS).

---

## [2.46] - 2026-10-03

### Fixed & Hardened (EOS-SRE Architectural Audit - Dynamic Flight Recorder & TUI Report Engine / PATCH-038 & PATCH-039)
- **MOD-13 Dynamic Flight Recorder Hardening (`run_dynamic_sample` / PATCH-038)**:
  - Added hermetic mock filesystem support (`${SYS_HEALTH_ROOT:-}`) across all pressure stall and hardware sysfs paths, enabling 100% sandboxed regression testing.
  - Eliminated process leakage and orphan trap retention with a leakproof `_cleanup_sample` routine across `RETURN`, `INT`, `TERM`, `HUP`, terminating background `ping` with SIGTERM followed by SIGKILL escalation.
  - Resolved false-positive PASS on systems without kernel PSI (`CONFIG_PSI=n` or boot parameter `psi=0`), replacing it with explicit `INFO ℹ (kernel PSI unsupported or disabled: psi=0)`.
  - Added native Intel Graphics (`xe`/`i915`) and AMD Radeon sysfs GPU load, memory, and thermal discovery without requiring `nvidia-smi`.
  - Enforced `LC_ALL=C` across all awk float calculations to prevent arithmetic syntax errors under comma-decimal locales (`pl_PL.UTF-8`).
  - Integrated and exposed Dynamic Flight Recorder directly as Option 6 in the interactive TUI menu (`gum choose`).
- **MOD-14 TUI, ANSI & Report Engine Hardening (`render_audit_section` & `reconstruct_tables_from_log` / PATCH-039)**:
  - Fixed `sys-health --report` (`-r`) CLI behavior to execute `show_report()` instead of raw `cat "$LOG_FILE"`.
  - Resolved unmapped check bleeding in `reconstruct_tables_from_log()` by mapping `gaming=SKIPPED` cleanly into `AUDIT_TABLE_GAME`.
  - Added dynamic terminal geometry detection via `tput cols` with 80-column downscaling to eliminate box border line-wrapping on Linux virtual consoles (`/dev/tty1`-`/dev/tty6`).
  - Implemented clean ASCII box fallbacks (`+`, `-`, `|`) for `TERM=dumb` and `LANG=C` environments.
  - Hardened unprivileged `check_smart` execution against sudo timeout hangs when `sudo -v` credentials expire.
- **Hermetic Regression Test Suite Expansion (`dev-tools/test-suite.sh`)**:
  - Added Part 14: Dynamic Flight Recorder & Process Isolation (3 fixtures: synthetic high PSI stall, unsupported PSI fallback, and sysfs non-NVIDIA GPU telemetry).
  - Added Part 15: TUI, ANSI & Report Reconstitution Engine (2 fixtures: clean `gaming=SKIPPED` table placement and non-interactive plain-text table formatting).
  - Expanded total hermetic regression suite from 62/62 to 67/67 passing tests (100% PASS).
  - Elevated MOD-13 and MOD-14 to 🟢 **CERTIFIED** status in `AUDIT_MATRIX.md`, achieving 100% SRE certification across all 14 project subsystems.

---

## [2.45] - 2026-10-02

### Fixed & Hardened (EOS-SRE Architectural Audit - Phantom Driver, GPU DRM & ALPM Conflict Assistant / PATCH-037)
- **MOD-05 GPU Runtime & Phantom Driver Detection (`check_gpu`)**:
  - Eliminated silent False-PASS when GPU kernel driver is bound at PCI level (`lspci -k`), but KMS/NVML is unresponsive or dead.
  - Added dynamic sysfs `runtime_status` awareness (`/sys/bus/pci/devices/*/power/runtime_status`) to distinguish broken desktop drivers from normal D3cold powersave on hybrid laptops (PRIME / Optimus).
  - Added software rendering detection (`llvmpipe` / `swrast` fallback via OpenGL query) to warn when graphical desktop sessions lose hardware acceleration on physical GPU systems.
- **MOD-05 Kernel Log GPU Hardware & DRM Initialization Errors (`check_gpu_errors`)**:
  - Expanded NVIDIA kernel log diagnostics beyond `NVRM: Xid` to intercept early DRM/KMS module initialization failures (`NvKmsKapiDevice`, `NVRM: API mismatch`, `[nvidia-drm] *ERROR*`, and UCSI/i2c timeouts).
  - Added early init and VRAM initialization failure signatures for AMD Radeon (`amdgpu_init *ERROR*`, `Fatal error during GPU init`, `VRAM initialization failed`) and Intel (`i915/xe probe failed`, `Failed to load DSP firmware`).
- **MOD-03 Guarded Upgrade ALPM Conflict Assistant (`run_guarded_upgrade`)**:
  - Added real-time transaction output capture via tee into `$RUN_RAW/upgrade-transaction.log` to retain diagnostic traces across cancelled or aborted transactions.
  - Implemented automated triage for ALPM file conflict errors (`exists in filesystem` / `istnieje w systemie plików`): non-destructively inspects conflicting file ownership via `pacman -Qo`.
  - Automatically identifies unowned files and generates exact, safe backup instructions (`sudo mv <file> <file>.bak`) to immediately unblock upgrades.
- **Hermetic Regression Test Suite Expansion (`dev-tools/test-suite.sh`)**:
  - Added Fixture 5.5: Interception of kernel log `NvKmsKapiDevice` DRM initialization failures (`WARN ⚠`).
  - Added Fixture 5.6: Detection of Phantom NVIDIA Drivers when KMS/NVML is unresponsive (`WARN ⚠`).
  - Added Fixture 5.7: Graceful handling of hybrid laptop dGPUs in D3cold runtime-suspended state (`PASS ✔`).
  - Added Fixture 9.5: Automated ALPM unowned file conflict parsing and isolation.
  - Expanded total hermetic regression suite from 58/58 to 62/62 passing tests (100% PASS).

---

## [2.44] - 2026-10-02

### Fixed & Hardened (EOS-SRE Architectural Audit - Gaming & Proton Universality / PATCH-032)
- **MOD-12 SRE Full Certification (`check_gaming` & `detect_gaming_system`)**:
  - Promoted Gaming & Steam Readiness Suite to `🟢 CERTIFIED [Sol]`, closing architectural weak point #3 in `AUDIT_MATRIX.md`.
  - Added hermetic regression coverage in `dev-tools/test-suite.sh` Part 13 (5 new fixtures, expanding total suite to 58/58 tests passing).
- **Universal Multi-GPU & Hybrid Driver 32-bit Architecture**:
  - Replaced rigid single-driver `if ... elif` logic with dynamic PCI and sysfs driver iteration.
  - Implemented full support for AMD Radeon (RADV/AMDVLK), Intel Arc/Xe (ANV), open-source NVIDIA (NVK/Nouveau), and proprietary NVIDIA.
  - Correctly validates 32-bit stacks on hybrid laptops (Intel/AMD iGPU + NVIDIA dGPU) and identifies exact missing packages (`lib32-vulkan-radeon`, `lib32-vulkan-intel`, `lib32-nvidia-utils`, `lib32-vulkan-nouveau`).
- **Physical Testbed Preservation & Universal VRAM Telemetry**:
  - Preserved the physical Maxwell GTX 970 hardware segment quirk (3.5 GB fast allocation threshold) with zero regressions.
  - Added universal GPU VRAM telemetry for modern NVIDIA GPUs via `nvidia-smi` and AMD Radeon GPUs via DRM sysfs (`mem_info_vram_used`).
- **Hermetic Mock-Root Support (`SYS_HEALTH_ROOT`)**:
  - Abstracted all filesystem checks (`/proc/sys/vm/max_map_count`, `/proc/sys/kernel/split_lock_mitigate`, `/etc/pacman.conf`, `/usr/lib32/`, `/usr/share/vulkan/icd.d/`) to respect `${SYS_HEALTH_ROOT:-}`.
- **Flatpak, Heroic, Lutris & AUR Runner Discovery**:
  - Expanded compatibility tool discovery to include Flatpak Steam (`~/.var/app/com.valvesoftware.Steam`), Flatpak Heroic, Lutris wine runners, and system-wide AUR runners in `/usr/share/steam/compatibilitytools.d`.
  - Hardened `detect_gaming_system()` to recognize Flatpak applications and ALPM packages in a single optimized pass.
- **Audit Table Reconstruction & AI Context Telemetry**:
  - Added `gpu_vram` reconstruction to `reconstruct_tables_from_log()` and actionable remediation codes `GAME_GTX970_VRAM_HIGH` and `GAME_GPU_VRAM_HIGH` to AI Agent Context generator.

---

## [2.43] - 2026-10-01

### Fixed & Hardened (EOS-SRE Architectural Audit - check_updates & AUR/Core Parity / PATCH-034)
- **MOD-11 SRE Full Certification (`check_updates`)**:
  - Promoted Package Update Audit to `🟢 CERTIFIED [Sol]`, closing architectural weak point #6 in `AUDIT_MATRIX.md`.
  - Added hermetic regression coverage in `dev-tools/test-suite.sh` Part 12 (4 new fixtures, expanding total suite to 53/53 tests passing).
- **Elimination of Silent False-PASS on Check Failure**:
  - Hardened `check_updates()` to strictly honor `checkupdates` exit code semantics:
    - Exit `0`: Updates pending (logged & formatted).
    - Exit `2`: Normal execution, system completely up to date (`PASS ✔ (none)`).
    - Exit `1` or other non-zero: Failure state (network offline, mirror unreachable, or locked DB). Emits `WARN ⚠ (check failed: network or mirror error)` instead of masking failure and falsely claiming `none`.
- **Auto-Heal Stale Checkup-DB Lock**:
  - Implemented automatic stale lock recovery: if `checkupdates` fails due to a locked temporary database (`/tmp/checkup-db-$UID/db.lck`) without an active `checkupdates` process, the lockfile is safely pruned and the check retries once.
- **Cross-Module Core Package Detection Parity**:
  - Defined single source of truth `SYS_HEALTH_CORE_PKG_REGEX` shared identically across `check_updates()` and `run_guarded_upgrade()`.
  - Core system packages such as `wireplumber`, `pipewire`, bootloaders (`grub`, `systemd-boot`, `limine`, `refind`), kernels, `systemd`, `glibc`, and GPU drivers now deterministically trigger `WARN ⚠ (core components included)` in Audit & Diagnostics as they do in Guarded System Upgrade.
- **AUR Update Visibility in Audit & Diagnostics**:
  - Integrated fast, non-blocking check (`timeout 3`) for pending AUR packages via active helper (`yay`, `paru`, `pikaur`).
  - Formats update status dynamically (e.g. `INFO ℹ (1 repo + 1 AUR)` or `INFO ℹ (1 AUR)`), eliminating visual discrepancies between Audit & Diagnostics and Guarded System Upgrade.
- **Audit Table Reconstruction & AI Context Telemetry**:
  - Synchronized `reconstruct_tables_from_log()` to handle `repo=X aur=Y` and `checkupdates_failed` telemetry without truncation.
  - Added dedicated remediation code `PKG_CHECKUPDATES_FAILED` in the AI Agent Context generator.

---

## [2.42] - 2026-09-30

### Fixed & Hardened (EOS-SRE Architectural Audit - Orphan Package Triage Resiliency & Cascade Protection / PATCH-031)
- **MOD-10 SRE Full Certification (`triage_orphan_packages`)**:
  - Promoted Orphan Package Triage (Option 5) to `🟢 CERTIFIED [Sol]`, closing architectural weak point #2 in `AUDIT_MATRIX.md`.
  - Replaced legacy unverified `pacman -Rs` cascade execution with an audited, dual-strategy removal architecture.
- **Universal Multi-Tier Package Classifier (`classify_orphan_tier`)**:
  - Implemented single-source-of-truth classification logic categorizing candidate dependencies across 3 deterministic tiers:
    - **Tier 1 (Strict Unreferenced)**: Packages installed as dependencies without any direct or optional reverse references (`Optional For: None`).
    - **Tier 2 (Optional for Apps)**: Packages referenced solely as `optdepends` by other installed applications.
    - **Tier 3 (Heuristically Sensitive)**: Expanded whitelist protecting critical system infrastructure across the entire Arch ecosystem (kernels, bootloaders, GPU drivers/firmware, PipeWire/ALSA audio, compiler toolchains, Wayland/KWin/Hyprland compositors, SDDM/GDM display managers, Btrfs/LVM/cryptsetup filesystems, polkit/PAM security, and multilib `lib32-*` gaming runtimes).
- **Pre-flight SRE Cascade Audit Engine (`audit_orphan_cascade`)**:
  - Interrogates dry-run ALPM transaction output (`pacman -Rs -p --print-format '%n'`) to intercept unselected cascaded dependencies.
  - Automatically flags cascaded packages matching Tier 3 with high-visibility warnings (`warn 🚨 SRE CASCADE WARNING`) and requires explicit affirmative user confirmation before proceeding.
  - Transparently identifies Tier 2 reverse optional dependencies in the removal tree, displaying the exact parent applications affected.
- **Dual Removal Strategy Selection (Atomic Target-Only vs Recursive Clean)**:
  - Added interactive strategy prompt offering:
    - **Target-Only (`pacman -R`) [Default / Recommended]**: Zero cascade blast radius — removes only explicitly chosen packages without touching any shared dependencies.
    - **Recursive Clean (`pacman -Rs`)**: Cleans unneeded dependencies protected by pre-flight SRE cascade inspection.
  - Enforces `pacman -R --print` transaction pre-checks in Target-Only mode to safely abort if a target has active reverse dependencies.
  - Preserves modified configuration files with `.pacsave` extensions across both modes.
- **Non-Interactive Batch Contract Hardening**:
  - Guaranteed zero mutations and safe `exit 0` execution when running without an interactive terminal (TTY) or via `--batch` mode, providing safe read-only dependency triage telemetry.
- **Hermetic Regression Test Suite Expansion (`dev-tools/test-suite.sh` / Part 11)**:
  - Added Fixture 11.1: Multi-tier orphan classification logic across standard, optdepend, and 7 sensitive categories.
  - Added Fixture 11.2: Sensitive cascade detection intercepting critical packages (rc=2).
  - Added Fixture 11.3: Reverse optional dependency (`optdepends`) cascade detection (rc=1).
  - Added Fixture 11.4: Non-interactive batch execution contract asserting zero ALPM mutations under closed stdin.
  - Total hermetic regression test suite expanded from 45 to 49 tests (100% PASS).

---

## [2.41] - 2026-09-29

### Fixed & Hardened (EOS-SRE Architectural Audit - Bootloader Sync DAC Boundaries & systemd-boot Entry Matching / PATCH-030)
- **DAC Privilege Boundary Traversal on ESP Mountpoints (`boot_sync_collect_paths`)**:
  - Replaced unprivileged bash `[[ -d "$path" ]]` and `[[ -f "$path" ]]` checks with DAC-aware helper functions `_boot_dir_searchable` and `_boot_file_test`.
  - Enables unprivileged executions using passwordless `sudo -n` to traverse EFI System Partitions mounted with restricted permissions (`0750` or `0700` `root:root`, e.g. `/efi/loader/entries`), preventing false empty directory discovery.
- **Fast-Path Permission Probing & Fork Minimization (`_boot_file_test`, `_boot_dir_searchable`, `_path_ancestor_restricted`)**:
  - Implemented `_path_ancestor_restricted` to detect whether parent directories are accessible to the unprivileged user before attempting `sudo -n test`.
  - Cuts over 750 redundant `sudo` forks across non-existent paths, eliminating heavy CPU core pegging and fan spin-up.
  - Filtered `findmnt` in `boot_sync_collect_paths` to boot-relevant mount targets (`^/(boot|efi|esp)`), preventing traversal of 25 pseudo-filesystems (such as `/sys/kernel/debug` and `/run/credentials`).
  - Prioritized `/boot` discovery before `/boot/efi` in `detect_boot_directories`, reducing `_resolve_kernel_and_initramfs` audit time from 1.5s to 280ms.
- **GameMode D-Bus Status Optimization (`check_gaming`)**:
  - Replaced blocking stress-test invocation `gamemoded -t` (which executed an internal 5-second sleep waiting for reaper threads) with lightweight D-Bus status probe `gamemoded -s` (1ms), shaving over 6 seconds off gaming diagnostics.
- **Dracut Initramfs Fast Header Verification (`check_initramfs`)**:
  - Replaced expensive `lsinitrd --size` (which decompressed the entire 200MB zstd/cpio image to sort files by size) with instant magic header (`070701`/`070702`) and file signature validation, eliminating 1.5s of 100% CPU decompression.
- **systemd-boot Colon Key-Value Directive Alignment (`boot_sync_config_has_kernel`)**:
  - Updated regex parser to support colon-separated key-value directives (`version:?`, `title:?`, `menuentry:?`, `linux:?`, `initrd:?`).
  - Added matching on `id:` and `source:` entries output by `bootctl --no-pager list`.
  - Fixes false `bootloader_sync=WARN` reports where `bootctl list` successfully retrieved all installed kernels but was rejected by the configuration parser due to trailing colons in `systemd-boot` output.
- **Clarified Primary Boot Entry Semantics & Fallback Policy (`_boot_sync_audit`)**:
  - Refined warning message from `missing entries: ...` to `missing main entries: ... ($hint_cmd)`.
  - Formally documents and guarantees in code and SRE tests that fallback bootloader entries (e.g. `*-fallback.conf`) are strictly optional and intentionally not required for bootloader sync certification.
- **Hermetic Regression Test Suite Expansion (`dev-tools/test-suite.sh` / PATCH-030)**:
  - Added Fixture 7.4: verifies `bootctl list` colon-formatted string parsing across multiple kernel candidates.
  - Added Fixture 7.5: verifies systemd-boot single primary entry passing without requiring fallback entries (total hermetic test count expanded from 43 to 45, 100% PASS).

---

## [2.40] - 2026-09-29

### Fixed & Hardened (EOS-SRE Architectural Audit - Safe Maintenance & Deep Clean Engine Certification / PATCH-029)
- **MOD-09 SRE Certification & Zero-Privilege Gate (`run_maintenance` & Option 7)**:
  - Enforced strict execution security boundary preventing Deep Clean (`--deep-clean` / TUI Option 7) from running under root or via `sudo` (`effective_euid == 0`). Prevents catastrophic degradation of desktop account permissions (`root:root` ownership inside `~/.cache` and `~/.local`) and eliminates unintended deletion within `/root`.
- **Safe Delete Multi-FS & Active Socket Sweep (`safe_delete_children`)**:
  - Expanded allowed filesystem boundary crossings to include `ext4`, `xfs`, `f2fs`, `btrfs`, `zfs`, and `tmpfs`, ensuring users with dedicated non-Btrfs cache partitions are not falsely rejected.
  - Hardened protected system roots registry (`CRITICAL_SYSTEM_ROOTS`) with `/tmp`, `/run`, `/mnt`, `/media`, `/var/log`, `/var/lib`, and `/var/cache`.
  - Added pre-emptive write permission pass (`chmod -R u+w`) to safely unlink read-only cache items.
  - Implemented secondary deletion sweep excluding active UNIX domain sockets (`! -type s`), eliminating unhandled `EBUSY` runtime crashes during desktop session cleanups.
- **Dynamic Pacman Multi-CacheDir Discovery (`run_maintenance`)**:
  - Replaced legacy single-entry `head -n 1` with a dynamic discovery loop collecting all configured `CacheDir` paths from `pacman-conf CacheDir`.
  - Implemented trailing slash normalization (`cdir="${cdir%/}"`) and aggregated multiple `-c` flags for `paccache`.
- **Headless & SSH D-Bus Resilience in Desktop Trash (`empty_freedesktop_trash`)**:
  - Eliminated false-alarm red error banners (`fail`) when emptying Desktop Trash without an active graphical session.
  - Probes for active D-Bus session bus (`DBUS_SESSION_BUS_ADDRESS` or user runtime socket `/run/user/$UID/bus`) before invoking `gio trash --empty`, seamlessly falling back to canonical `$XDG_DATA_HOME/Trash` cleanup.
- **Flatpak AppID Process Signatures & TOCTOU Elimination (`clean_browser_cache_safely` & `clean_all_detected_browsers`)**:
  - Synchronized browser process registry with official Flatpak AppIDs (`org.mozilla.firefox`, `org.chromium.Chromium`, `io.github.ungoogled_software.ungoogled_chromium`, `com.google.Chrome`, `com.brave.Browser`, `io.gitlab.librewolf-community`, `net.waterfox.waterfox`) alongside binary variants (`opera-bin`, `librewolf-bin`).
  - Shifted active-process TOCTOU validation immediately prior to directory deletion (after time-consuming `du -shx` size calculations).
- **Btrfs Snapshot Disk-Space Reclaim Clarity (`run_maintenance`)**:
  - Added runtime detection of Btrfs root filesystems with active snapshot directories (`/.snapshots`, `/var/.snapshots`, `/run/timeshift/backup`), notifying users that physical disk space will be reclaimed once snapshots referencing deleted caches expire or are rotated.
- **Hermetic Regression Test Suite (Part 10)**:
  - Added Part 10 to `dev-tools/test-suite.sh` with 5 hermetic fixtures covering Deep Clean root privilege gate, critical system roots protection, gaming shader cache immunity, multi-CacheDir aggregation, and browser active process TOCTOU isolation (all 43/43 tests passing).

---

### Fixed & Hardened (EOS-SRE Architectural Audit - Guarded Upgrade End-to-End Resilience / PATCH-028)
- **Signal-Aware Trap & Background Keepalive Lifecycle (`run_guarded_upgrade`)**:
  - Replaced isolated `RETURN` trap with comprehensive `RETURN INT TERM` signal handling, guaranteeing zero orphaned background keepalive loops and zero `/tmp` orphan residues upon Ctrl+C interruption.
  - Added parent PID liveness interrogation (`kill -0 "$$"`) inside the sudo keepalive loop to immediately terminate background loops if the parent shell closes.
- **Cancelled/Aborted Transaction Immunity & Panic Elimination (`run_guarded_upgrade`)**:
  - Eliminated universal false-positive critical panic (*"ATTENTION: POST-UPGRADE INTEGRITY ISSUES DETECTED ✖ DO NOT REBOOT YET!"*) triggered whenever a package transaction exited non-zero (e.g. user answered 'n' to pacman's installation prompt or interrupted network downloads before disk mutations).
  - Decoupled transaction return codes from system integrity verification: when `post_failed` is false and `upgrade_rc != 0`, emits a clear, reassuring status (*"PACKAGE TRANSACTION INCOMPLETE OR CANCELLED (Exit code: X) ℹ - System integrity verified: Bootloader, kernels & DKMS modules are intact. System state is consistent and safe."*).
- **Unprivileged DAC Permission Resiliency in Post-Flight Audit (`run_guarded_upgrade`)**:
  - Replaced raw unprivileged bash `[[ -f ... && -s ... ]]` tests on boot images with `_boot_file_test` and `_boot_file_size`.
  - Added `_boot_file_mtime()` with `sudo -n` fallback to safely inspect file modification timestamps across `0700` ESP mountpoints without permission denied failures.
  - Added lsinit failure graceful fallback for unprivileged users on `0700` ESP mounts when images exceed 1MB.
- **`/etc/fstab` Comment Line Contamination Defense (`detect_esp_mountpoint` & Gate 1)**:
  - Added strict comment filtering (`!/^[[:space:]]*#/`) across `/etc/fstab` awk parsers, preventing commented-out entries (such as `# /boot/efi was on /dev/sda1`) from falsely triggering missing mount errors or overriding active ESP targets.
- **Elimination of Arithmetic Expansion Syntax Trap in Pre-Flight Gate 2 (`run_guarded_upgrade`)**:
  - Replaced defective `$((pacman -Qtdq ... | wc -l))` arithmetic construct with deterministic awk accumulator (`pacman -Qtdq 2>/dev/null | awk 'END {print NR+0}'`).
- **Forced Database Synchronization & Upgrade Loop Remediation (`run_guarded_upgrade`)**:
  - Resolved dead-end logic trap where user-approved forced synchronization (`pacman -Syyu`) on an up-to-date system was instantly aborted by the 0-update safety guard ("Nothing to do").
  - Implemented `force_refresh=true` state machine that bypasses the 0-update early exit and dispatches `-Syyu` (or `eos-update --force`).
- **Terminal Universalism & Classic Shell Fallback (PATCH-001 Upstream Compliance)**:
  - Implemented POSIX standard `read -r -p` interactive fallbacks across Gates 1 (tight root space), 3 (mirror refresh), 4 (Arch News manual intervention), and 5 (pending reboot), ensuring systems without `gum` never silently bypass confirmation gates or drop to non-interactive mode.
- **DKMS Module State Hardening & Regex Expansion (`run_guarded_upgrade`)**:
  - Proactively flagged unbuilt and uninstalled DKMS states (`added|built`), preventing partial kernel module setups from passing post-flight audit.
  - Expanded NVIDIA DKMS regex to `^nvidia[-_a-zA-Z0-9]*/.*: installed`, seamlessly supporting `nvidia-open`, `nvidia-open-dkms`, and legacy branches.
  - Added positive confirmation output when kernels run cleanly without DKMS modules.
- **Dynamic Initramfs Generator Repair Delegation (`run_guarded_upgrade`)**:
  - Routed post-flight initramfs remediation commands through `detect_initramfs_generator`, dynamically outputting tailored recovery commands for Dracut, Booster (`/usr/lib/booster/regenerate_images`), and Mkinitcpio without generator confusion.
- **AUR Helper Dispatch Resiliency (`run_guarded_upgrade`)**:
  - Prevented erroneous `eos-update --yay` invocation on EndeavourOS systems utilizing alternative helpers (such as `pikaur`), gracefully falling back to native helper invocations (`"$aur_helper" "$sync_flag"`).
- **Hermetic Regression Test Suite Expansion (`dev-tools/test-suite.sh` / PATCH-028)**:
  - Added Part 9 test fixtures covering: ESP detector fstab comment immunity, preflight orphan query syntax verification, cancelled transaction panic decoupling, and dynamic initramfs repair generator delegation (total hermetic test count expanded from 34 to 38, 100% PASS).

## [2.38] - 2026-09-29

### Fixed & Hardened (EOS-SRE Architectural Audit - Multi-Distro & Third-Party Apps / PATCH-027)
- **Local Rig Bias Quarantine & Schema Cleanliness (`run_software_updates`)**:
  - Completely excised a private local tool (`agy`) from core software update routines, interactive TUI menus, and `--software --json` telemetry output. Enforces 100% universalism and clean public telemetry contracts.
- **Multi-Distro Binary Ownership Protection (`check_binary_ownership`)**:
  - Expanded package classifier to dynamically distinguish Cargo-managed binaries (`~/.cargo/bin`), Nix profiles (`.nix-profile`, `/nix/store`), and Homebrew environments (`/home/linuxbrew`).
  - Protects multi-boot / multi-distro workstations (e.g. `@Beiruty` setup) sharing `/home` from accidental binary overwrites or glibc ABI mismatch by preventing standalone self-updaters (`uv self update`, `goose update`) from running against externally managed binaries.
  - Added descriptive, actionable update instructions specific to each foreign manager.
- **Guarded Batch Update Completeness (`run_software_updates`)**:
  - Fixed batch updater omission bug where `pipx upgrade-all` was tracked in pending action counts and individual menus but omitted during "Update all pending components".
- **Network Resilience & Latency Safeguards (`run_software_updates`)**:
  - Added `--connect-timeout 2` to GitHub release API queries and `timeout 5` to `flatpak remote-ls --updates`, eliminating terminal freezes on offline or high-latency network interfaces.
- **Hermetic Regression Test Suite Expansion (`dev-tools/test-suite.sh` / PATCH-027)**:
  - Added Test 1.5: telemetry assertion verifying complete absence of private rig keys (`agy`) in `--software --json`.
  - Added Part 8 test fixtures covering: multi-manager binary ownership classification (`cargo`, `foreign`, `shim`, `standalone`) and batch updater `pipx` completeness (total hermetic test count expanded from 31 to 34, 100% PASS).

## [2.37] - 2026-09-29

### Fixed & Hardened (EOS-SRE Architectural Audit - BLS Machine-ID & DAC Boundaries / PATCH-026)
- **systemd-boot BLS Type #1 Machine-ID Discovery (`_boot_sync_audit`, `boot_sync_config_has_kernel`)**:
  - Broadened bootloader synchronization parser to dynamically recognize standard systemd `kernel-install` layouts containing machine-id directories (`linux /<machine-id>/<kver>/linux`).
  - Added entry filename interrogation (`boot_sync_filename_has_kernel`) on `loader/entries/*.conf` before reading content, preventing false-positive `WARN ⚠` on healthy systemd-boot setups.
  - Hardened config directive pattern to match `version`, `title`, and directory path segments while strictly preserving kernel package boundaries (preventing `linux` from falsely matching `linux-lts` or generic `/linux` filenames).
- **Multi-Kernel Major.Minor Collision Immunity (`_resolve_kernel_and_initramfs`)**:
  - Implemented strict two-pass resolution for Type #1 BLS entries. Prioritizes exact kernel version and `pkgbase` matches in Pass 1, falling back to major.minor version matching only in Pass 2.
  - Prevents concurrent installations of identical kernel versions (e.g. CachyOS 7.2 and XanMod 7.2) from cross-contaminating boot image resolution.
- **Unprivileged DAC Permission Resiliency (`check_initramfs`)**:
  - Eliminated raw unprivileged bash `test -s` check on ESP paths with 0750 permissions, relying strictly on `_boot_file_size` telemetry. Eliminates false-positive `FAIL ✖ (truncated image: 68727953 bytes < 1MB)` during non-root executions.
- **Hermetic Regression Test Suite Expansion (`dev-tools/test-suite.sh` / PATCH-026)**:
  - Added Part 7 test fixtures covering: BLS Type #1 machine-id layout, same-branch multi-kernel isolation, and 0750 DAC permission tolerance (total hermetic test count expanded from 28 to 31, 100% PASS).

## [2.36] - 2026-09-29

### Added & Hardened (EOS-SRE Architectural Audit - CPU Microcode & Audio Subsystem / PATCH-025)
- **Runtime CPU Early Microcode Verification (`check_cpu_microcode`)**:
  - Implemented kernel boot log and hardware sysfs interrogation (`/sys/devices/system/cpu/cpu0/microcode/version`), dynamically detecting early microcode delta updates (e.g. `Intel early update: 0x1e ➔ 0x28`).
  - Added hardware virtualization detection (`systemd-detect-virt`), gracefully bypassing bare-metal microcode requirements on VM guests (KVM, QEMU, Proxmox) and container environments (`PASS ✔ [VM guest - host managed]`).
  - Added unpatched BIOS detection, warning when bare-metal Intel/AMD hosts run without `intel-ucode` or `amd-ucode` packages installed.
  - Eliminated `set -o pipefail` SIGPIPE / 141 trap when grepping large kernel log buffers by utilizing bash here-string stream redirection (`<<< "$klog"`).
- **Audio Subsystem, DSP Firmware & WirePlumber Stack Audit (`check_audio`)**:
  - Added hardware sound card discovery via ALSA `/proc/asound/cards` and PCI audio device enumeration.
  - Added proactive kernel log inspection for missing digital signal processor (DSP) firmware (e.g. `sof-firmware`, `alsa-ucm-conf`), preventing silent audio loss on modern Intel (10th-15th gen) and AMD laptops.
  - Added cross-privilege user session bridge: allows `sudo sys-health` to inspect active user session managers (`PipeWire`, `PulseAudio`, `WirePlumber`) via `/run/user/$target_uid` without D-Bus connection failures.
  - Added "Dummy Output" / `auto_null` stall detection, warning when PipeWire fails to bind physical hardware audio sinks.
  - Provided graceful fallback for headless servers and minimal ALSA configurations.
- **Hermetic Regression Test Suite Expansion (`dev-tools/test-suite.sh` / PATCH-025)**:
  - Added Part 6 test fixtures covering: Intel early microcode delta assertion, VM guest bypass, bare-metal missing microcode warning, kernel DSP firmware missing detection, PipeWire Dummy Output stall warning, and headless ALSA clean pass (total hermetic test count expanded from 22 to 28, 100% PASS).

## [2.35] - 2026-09-29

### Fixed & Hardened (EOS-SRE Architectural Audit - Hardware & Drivers Resiliency / PATCH-024)
- **Intel Graphics `xe` Driver Noise Elimination (`check_gpu_errors`)**:
  - Hardened kernel log error matching regex against benign informational lines (`xe ...: [drm] Finished loading GuC ...`), eliminating 100% false-positive GPU failure warnings on Intel Arc and Meteor/Lunar/Arrow Lake systems.
- **Universal 4-Digit PCI Domain Delimitation (`check_gpu`, `check_gpu_errors`, `check_gaming`, `generate_summary_json`)**:
  - Expanded PCI device boundary regex (`^([0-9a-fA-F]{4}:)?[0-9a-fA-F]{2}:[0-9a-fA-F]{2}\.`) across discrete GPU parsers, preventing non-display devices (audio controllers, ethernet NICs) from leaking into active GPU driver state.
- **Multi-Kernel DKMS Header Audit (`check_dkms`)**:
  - Implemented multi-kernel validation inspecting `/usr/lib/modules/*/pkgbase`, proactively flagging missing `<pkgb>-headers` across all installed kernels before rebooting into uncompiled module states.
  - Added detection of unbuilt/uninstalled DKMS states (`added|built`) and empty module configs.
- **SMART Disk Audit VirtIO & Spin-Down Hardening (`check_smart`)**:
  - Added `-n standby` guard to prevent spinning up low-power/sleeping HDD drives during health checks.
  - Added graceful degradation for VirtIO and non-SMART VM block devices (`Unable to detect device type`, `NODEV`), resolving false-positive `WARN ⚠` on KVM, Proxmox, and QEMU VMs.
- **Hybrid SSD + HDD Storage TRIM Tolerance (`check_fstrim`)**:
  - Filtered filesystem mount discovery by rotational device property (`lsblk -dno ROTA`), preventing classical spinning hard drives lacking the `discard` mount option from falsely triggering TRIM timer warnings.
- **Multi-Battery Laptop Topology (`check_power`)**:
  - Upgraded power audit to enumerate and aggregate multiple physical system batteries (e.g. ThinkPad bridge batteries BAT0 + BAT1), providing unified capacity and charge telemetry without false warnings when secondary batteries are active.
- **Universal Legacy NVIDIA Guardrails (Pre-Flight Gate 5)**:
  - Generalized driver collision checks across legacy branches (`nvidia-580xx`, `nvidia-470xx`, `nvidia-390xx`) and hardware families (Maxwell, Kepler), preventing concurrent package installation from bricking graphical sessions.
- **Hermetic Regression Suite Expansion (`dev-tools/test-suite.sh` / PATCH-024)**:
  - Added Part 5 test fixtures covering: Intel `xe` normal GuC init immunity, 4-digit PCI domain delimitation, VirtIO non-SMART graceful INFO handling, and multi-kernel DKMS headers detection (total hermetic test count expanded from 18 to 22).

## [2.34] - 2026-09-29

### Fixed & Hardened (EOS-SRE Architectural Audit - System Health & Services Resiliency)
- **Universal .pacnew Aggregation (`_find_pacnew_files`)**:
  - Eliminated dead-code path where `pacdiff` prevented physical scanning of bootloader directories; aggregated pacdiff ALPM tracked outputs with dynamic `/boot` and `/efi` traversal.
  - Added hermetic root (`SYS_HEALTH_ROOT`) fallback scanning for chroots and mock testing environments.
- **Read-Only Storage Mount Detection (`check_root_space`)**:
  - Added detection of emergency read-only mounts (`ro`) across critical filesystems (`/`, `/home`, `/var`), flagging `FAIL ✖` instead of false `PASS` on damaged or remounted volumes.
  - Added dedicated telemetry breakdown (`status=read_only`) and critical remediation guidance (`STORAGE_ROOT_READ_ONLY`).
- **Headless / SSH User Session Bus Support (`check_failed_services`)**:
  - Expanded systemd user manager probe to include `$XDG_RUNTIME_DIR/systemd/private` socket, enabling user service audits in pure terminal, cron, and SSH sessions without D-Bus brokers.
- **Resilient Orphan Package Querying (`check_orphan_packages`)**:
  - Isolated genuine ALPM failures (`rc > 1` or `error:`) from expected zero-orphan exits (`rc = 1`) with non-critical stderr output.
- **Package Integrity Broken-Symlink Tolerance (`check_package_integrity`)**:
  - Tolerated existing runtime symlinks (`-L`) and guarded unprivileged test checks to prevent false `WARN ⚠ (Corrupt)`.
- **Hermetic Regression Suite Expansion (`dev-tools/test-suite.sh` / PATCH-023)**:
  - Added Part 4 test fixtures covering: dual `.pacnew` discovery aggregation across `/etc` and `/boot`, clean orphan query handling with non-error stderr, and emergency read-only filesystem detection (total test count expanded to 18).

## [2.33] - 2026-09-29

### Fixed & Hardened (EOS-SRE Architectural Audit - Permission Boundary & Kernel Detection Parity / Beiruty EOS Forum Report)
- **DAC Permission Boundary Awareness (`_resolve_kernel_and_initramfs`, `check_kernel`, `check_initramfs`)**:
  - Eliminated false-positive `FAIL ✖ (missing kernel / missing initramfs)` when boot partitions (`/boot`, `/efi`) are mounted with standard restrictive permissions (`0700` / `umask=0077`, e.g. `systemd-boot`).
  - Added graceful degradation: when candidate boot mountpoints cannot be traversed due to POSIX permissions and no sudo credentials exist, the result is downgraded to `INFO ℹ (boot partition permissions 0700; run with sudo to audit boot images)` with zero errors instead of a fatal failure.
  - Implemented passwordless sudo integration (`_boot_file_test`, `_boot_dir_searchable`, `_boot_file_size`, `boot_sync_cat` via `sudo -n`) allowing full kernel and initramfs verification when `HAVE_SUDO=1` or when sudo credentials are cached.
- **Running Kernel Immunity**:
  - Guaranteed that the actively booted kernel (`uname -r`) cannot be classified as missing from disk, eliminating false alarms on custom or freshly compiled kernels.
- **Expanded Custom Kernel Heuristics (`check_initramfs`)**:
  - Added `*-xanmod*) pkgbase="linux-xanmod" ;;` to heuristic kernel package base mapping and connected module discovery to `SYS_HEALTH_ROOT`.
- **Hermetic Test Harness Expansion (`dev-tools/test-suite.sh` / PATCH-022)**:
  - Added Part 3 test fixtures covering: restricted `0700` boot partition graceful `INFO` degradation, genuine missing kernel failure assertions on accessible boot partitions, and multi-kernel flat boot discovery (total hermetic test count expanded from 12 to 15).

## [2.32] - 2026-09-28

### Fixed & Hardened (Terra EOS-SRE Architectural Audit - Full Ecosystem Parity, Blast-Radius Expansion & Test Harness)
- **Symmetric Kernel Image Path Resolution (`_resolve_kernel_and_initramfs`)**:
  - Eliminated path mismatch when mkinitcpio presets specify absolute or prefixed paths (`/boot/vmlinuz-6.12-x86_64`) across split mountpoints or container environments.
  - Added symmetric filename stem stripping (`${pk_val##*/}`, `${pk_dest##*/}`) matching initramfs resolution behavior.
- **Resilient Manjaro Package Base Fallback (`check_kernel` & `check_initramfs`)**:
  - Added heuristic version-branch parsing (`*-MANJARO*` ➔ `linux${maj}${min}`) preventing spurious fallbacks to generic `linux` when `/usr/lib/modules/*/pkgbase` is inaccessible.
- **ALPM Hook & Preset Generator Disambiguation (`detect_initramfs_generator`)**:
  - Enhanced dual-generator disambiguation by checking `/etc/pacman.d/hooks/`, removal hooks, and active `/etc/mkinitcpio.d/*.preset` definitions, preventing Manjaro systems with dormant Dracut packages from misidentifying the active generator.
- **Adaptive Post-Flight Recovery Guidance (`run_guarded_upgrade`)**:
  - Replaced hardcoded `/boot/initramfs-${pkgb}.img` repair hints with dynamically resolved candidate artifacts.
- **Hermetic Multi-Distro Regression Suite & Testability Hooks (`dev-tools/test-suite.sh` / PATCH-021)**:
  - Implemented 100% hermetic, isolated test harness validating multi-distro boot and kernel resolution logic without modifying or depending on the host filesystem.
  - Added library sourcing guard (`BASH_SOURCE[0] != 0`) and dynamic root support (`SYS_HEALTH_ROOT`) for subagents and regression testing.
  - Added comprehensive test fixtures covering: Arch Linux canonical layout, Manjaro version-named multi-kernel artifacts (`linux612`/`linux618`), chained multi-initrd CPU microcode (`intel-ucode` + `amd-ucode`), systemd-boot Type #1 BLS entries, Type #2 Unified Kernel Images (UKI), Dracut host-only detection, Booster generator recognition, and negative assertions for undetected missing kernels.
- **Machine-Readable Telemetry Contract & Token Budget (PATCH-016 Quick-Wins)**:
  - Added automated assertions ensuring `summary.json` and `--software --json` are strictly valid JSON (`jq -e .`).
  - Added regression test guaranteeing 100% zero ANSI escape sequences in machine-readable JSON outputs.
  - Enforced compact byte budget cap (<=1500 bytes / ~375 tokens) for `ALL_CLEAR` summary state.

## [2.31] - 2026-09-28

### Fixed & Hardened (Terra EOS-SRE Architectural Audit - Manjaro & Multi-Distro Bootloader Sync Resolution)
- **Universal Multi-Distro Bootloader Candidate Resolution Engine (`boot_sync_kernel_candidates`, `boot_sync_config_has_kernel`, `boot_sync_filename_has_kernel`)**:
  - Eliminated universal false-positive desynchronization warning on Manjaro (`missing entries: linux612,linux618`) occurring when kernels are fully present in `grub.cfg` and booting normally.
  - Implemented multi-tiered candidate discovery marrying kernel module metadata (`/usr/lib/modules/<kver>`, `${kver_majmin}-${host_arch}`) with declarative mkinitcpio presets (`_parse_mkinitcpio_preset`).
  - Generalized candidate resolution across all 5 supported bootloader architectures (`grub`, `systemd-boot`, `limine`, `refind`, `uki`) without mutating canonical reporting names or breaking post-flight verification.
  - Added zero-subprocess pure Bash ERE pattern escaping (`_escape_ere_pattern`), guaranteeing sub-millisecond regex compilation and zero regressions on Dracut/EndeavourOS systems.

## [2.30] - 2026-09-28

### Fixed & Hardened (Terra EOS-SRE Architectural Audit - Multi-Distro Kernel & Mkinitcpio Sandboxing)
- **Declarative Mkinitcpio Preset Sandboxing (`_parse_mkinitcpio_preset` & `_resolve_kernel_and_initramfs`)**:
  - Eliminated universal kernel check failure on Manjaro/Mabox (`linux612`, `linux618`) caused by mismatch between package base names and release-branch artifact names (`vmlinuz-6.18-x86_64`).
  - Implemented secure, sandboxed subshell parser for `/etc/mkinitcpio.d/*.preset` files, extracting `ALL_kver`, `ALL_kerneldest`, `${PRESET}_image`, and `${PRESET}_uki` without caller variable pollution or arbitrary code risks.
- **Dynamic Multi-Kernel Pattern Expansion (Tier 2 Flat Layout)**:
  - Added `${kver_majmin}-${host_arch}` candidate matching across traditional flat layouts, booster images, and degraded fallbacks.
  - Ensures robust kernel and initramfs discovery even on systems where presets are omitted, modified, or bypassed by custom build pipelines.

## [2.29] - 2026-09-28

### Fixed & Hardened (Terra EOS-SRE Architectural Audit - Mirror Topology, Discovery & Transactional Ranking Engine)
- **Universal Ecosystem & Distribution Isolation (`refresh_and_rank_mirrors`)**:
  - Eliminated dangerous assumption that `/etc/pacman.d/mirrorlist` belongs exclusively to Arch Linux x86_64.
  - Implemented dynamic distribution profiling via `/etc/os-release` (`ID`, `ID_LIKE`), architecture detection (`uname -m`), and configured repositories (`pacman-conf -l`).
  - Added strict architecture guard: prevents running x86_64 Arch rankers (`reflector`, `rate-mirrors arch`) on ARM systems (`aarch64`, `armv7h`), routing ARM to native tools (`rate-mirrors archarm`) or failing closed with informative diagnostics.
  - Added distribution adapter gates: prevents corrupting Manjaro (`pacman-mirrors` / `rate-mirrors manjaro`) and Artix (`rate-mirrors artix`) configurations with incompatible Arch upstream mirrorlists.
  - Coordinated CachyOS multi-file operations: snapshots both `cachyos-mirrorlist` and `mirrorlist` before executing `cachyos-rate-mirrors`, preventing race conditions, un-restored rollbacks, and redundant double-ranking.
  - EndeavourOS staging: leverages `eos-rankmirrors -n` for pure unprivileged stdout generation into private staging directories without mutating live system files.
- **Fail-Safe Transactional Write Architecture (`_apply_staged_mirrorlist`)**:
  - Eliminated unchecked `sudo install` invocations that reported false success on permission, disk space, or sudo authentication failures.
  - Added preflight sudo credential verification (`sudo -v`) and concurrency checks against active pacman database locks (`db.lck`).
  - Implemented unique per-run backup generation (`.sys-health-bak.$$.$RANDOM`) with guaranteed rollback execution if installation or post-verification fails.
  - Enforced post-installation file content verification, confirming the destination file exists, is non-empty, and contains valid `Server =` directives before removing backups and declaring success.
- **Precision Topology Discovery (`discover_active_mirrorlists`)**:
  - Replaced indiscriminate directory scans of `/etc/pacman.d` (which captured dormant, disabled, testing, or backup mirrorlists) with recursive parsing of active `Include =` directives in `pacman.conf`.
  - Added recursive inclusion support with cycle detection, proper relative path resolution, and glob expansion.
  - Guaranteed only actively configured files containing `Server =` directives are emitted.
- **Resilient Dynamic Reachability & Latency Probing (`probe_primary_mirror` & `_probe_network_control_plane`)**:
  - Replaced brittle single-domain `curl -Ism 4 https://archlinux.org` check with dynamic primary repository probing and a resilient high-availability fallback pool (`archlinux.org`, `1.1.1.1`, `cloudflare.com`).
  - Upgraded probe curl command with `--location` (`-L`) redirect following and TTFB latency measurement (`%{time_starttransfer}`).
  - Added native support for local `file://` repository configurations without failing curl.
- **Structured Transaction Telemetry & Multi-Status Reporting**:
  - Replaced boolean masks with granular per-target status tracking (`UPDATED`, `FAILED`, `SKIPPED`, `UNSUPPORTED`).
  - Output explicit per-ecosystem status breakdown and return appropriate operational exit codes (0 = Full Success, 2 = Partial Success, 1 = Failure).

---

## [2.28] - 2026-09-28

### Fixed & Hardened (Terra EOS-SRE Architectural Audit - Boot & Core OS Health Checks)
- **Atomic Kernel & Initramfs Resolution (`_resolve_kernel_and_initramfs`)**:
  - Eliminated dangerous cross-filesystem and cross-entry coupling where a kernel on one boot root (e.g., `/boot`) could be paired with an initramfs on another (e.g., `/efi`), creating phantom boot configurations no bootloader entry could load.
  - Bound resolution into strictly indivisible records: BLS Type #1 entries require both kernel and initrd to resolve relative to the same entry root; traditional layouts require both artifacts to coexist under the identical boot directory; degraded fallback is restricted to a single candidate root.
  - Eliminated global variable leakage by explicitly localizing all loop and candidate variables (`bdir`, `u_cand`, `entry`, `l_rel`, `i_rel`, `cand_k`, `cand_i`, `cand_f`, `bls_k`, `bls_i`, `deg_k`, `deg_i`).
- **Fail-Closed Kernel Discovery & Modules Reconciliation (`check_kernel`)**:
  - Eliminated silent false `PASS` when `/usr/lib/modules/*/pkgbase` glob returns empty.
  - Added robust secondary directory scanning across `/usr/lib/modules/*` (reading `modules.dep` and package ownership via `pacman -Qqo`) and reconciliation against installed `linux*` packages from pacman.
  - Enforced fail-closed behavior: flags `FAIL ✖` if modules directories are unpopulated or no bootable kernels can be resolved.
- **Boot-Root Authority & Mountpoint Scope (`detect_boot_directories` & `check_efi_mount`)**:
  - Replaced unconstrained VFAT mount scanning (which captured unrelated external USB sticks, recovery media, and SD cards) with authoritative `bootctl -p` (ESP) and `bootctl -x` (XBOOTLDR) discovery.
  - Scoped filesystem and `fstab` discovery strictly to standard boot directories (`/boot`, `/efi`, `/boot/efi`, `/esp`).
  - Added non-numeric / unreadable capacity handling for `df` output in `check_efi_mount`, reporting `INFO ℹ` instead of falling through to a spurious `PASS`.
- **Initramfs Structural Integrity & Format Verification (`check_initramfs`)**:
  - Replaced unsafe default fallback to `linux-lts` with deterministic resolution based on running kernel suffix and `pacman -Qqo`, failing closed with `FAIL ✖` if pkgbase cannot be determined.
  - Added minimum payload validation (rejects truncated or 0-byte images < 1MB).
  - Implemented unprivileged-safe deep content verification: checks PE magic headers (`MZ`) for UKIs, and leverages `lsinitrd --size`, `lsinitcpio -a`, or `booster ls` (with passwordless sudo awareness when files are mode 0600) to ensure images are not corrupt.
- **Deterministic Previous-Boot Forensics (`check_previous_boot`)**:
  - Replaced unreliable heuristic (searching for shutdown markers in last 50 journal entries) with boot verification via `journalctl --list-boots`.
  - Added explicit kernel panic / OOPS detection (`journalctl -b -1 -k -p 0..2`), filesystem recovery alerts, and unclean journal markers.
  - Replaced false crash warnings with nuanced triage: flags `WARN ⚠` on positive crash/recovery evidence, `PASS ✔` on verified shutdown targets, and `INFO ℹ (inconclusive)` when shutdown markers are unrecorded but no faults occurred.
  - Enforced `LC_ALL=C` across all journal parsing to eliminate localization breakage.
- **Pending Reboot Detection Hardening (`check_reboot_pending`)**:
  - In addition to checking for the existence of `/usr/lib/modules/$running_k`, explicitly validates the integrity and presence of `modules.dep`, preventing false passes on partial or stale post-transaction directories.
- **Accurate Critical-Path .pacnew Detection (`_find_pacnew_files`)**:
  - Integrated official `pacdiff -o` for authoritative pacman database tracking, falling back to comprehensive scanning of `/etc` and all dynamically discovered boot roots.

---

## [2.27] - 2026-09-28

### Fixed & Hardened (Terra EOS-SRE Architectural Audit - System State Snapshot & Telemetry Engine)
- **Subshell Isolation, Timestamp Preservation & Injection Immunity (`refresh_state_snapshot` & `dump_software_state_snapshot`)**:
  - Resolved missing timestamp flaw in spinner execution mode: extracted snapshot generation into a dedicated top-level function (`dump_software_state_snapshot`) and safely passed timestamp and output destination via positional arguments (`"$1"`, `"$2"`), preventing subshell variable loss and unquoted shell string injection.
  - Eliminated global namespace pollution by removing nested function declarations inside callers.
  - Resolved Dracut glob stdin hang risk: replaced raw `cat /etc/dracut.conf.d/*.conf` (which hangs awaiting stdin if `nullglob` expands to empty) with verified file existence loops and structured file-boundary tags (`[:/path/file.conf:]`).
  - Implemented unambiguous diagnostic telemetry: replaced silent empty sections with explicit deterministic markers (`status=none`, `status=command_missing`, `status=permission_denied`, `status=unavailable`).
- **Universal Multi-Vendor Hardware & Initramfs Expansion**:
  - Expanded GPU package discovery across the Arch ecosystem to first-class Intel Xe, Arc, and Iris graphics stacks (`intel-media-driver`, `vpl-gpu-rt`, `libva-intel-driver`, `intel-compute-runtime`, `vulkan-intel`).
  - Added native configuration discovery for the `booster` initramfs generator (`/etc/booster.yaml`) alongside Dracut and Mkinitcpio.
  - Appended human-readable system uptime (`uptime -p`) to kernel telemetry for immediate reboot status verification.
- **Universal Boot & Storage Topology Discovery**:
  - Replaced restrictive `findmnt -t vfat` with flat list inspection (`findmnt --real -l`), capturing root filesystems (`/`), boot partitions (`/boot`), and ESPs regardless of filesystem type (`ext4`, `btrfs`, `xfs`, `vfat`).
  - Dynamically detects ESP mountpoints across `/boot/efi`, `/efi`, and `/boot`, surfacing permission-denied states transparently when run unprivileged.
- **Multi-User D-Bus Context Resolution**:
  - Hardened user-space systemd unit query (`systemctl --user --failed`) to resolve active desktop user sessions (`SUDO_USER` / human UIDs >= 1000) when executed with root privileges, preventing failure or erroneous inspection of root's user manager.
- **Documentation & Audit Terminology Reconciliation (`README.md`)**:
  - Aligned README sections 6 and 7 with v2.26 SRE orphan triage architecture, eliminating outdated claims of immediate purge safety and reconciling package cache retention policies.

## [2.26] - 2026-09-28

### Fixed & Hardened (Terra EOS-SRE Architectural Audit - Orphan Package Triage & Safety Engine)
- **Dependency Classification & Optional-Only Reachability (`triage_orphan_packages`)**:
  - Resolved critical architectural flaw where Tier 2 (Yellow) was unreachable: partitioned candidates into strict orphans (`pacman -Qdtq`) and optional-only reverse dependencies (`pacman -Qdttq` set difference).
  - Replaced misleading "safe to purge", "protected", "pristine", and "zero-residue" claims with accurate SRE terminology ("strict unreferenced", "heuristically sensitive", "excluded from automatic selection"), recognizing pacman's inability to track external user scripts, compiled binaries, or manual workflows.
  - Added heuristically sensitive caution tags (kernel, bootloaders, drivers, firmware, audio stack, compiler toolchains); tagged packages are safely excluded from auto-pruning while remaining selectable for informed manual review.
- **Input Sanitization, Mutation Gates & Fail-Closed Safety**:
  - Validated all manual operator selections against the scanned candidate set in both Gum and non-Gum interactive paths, preventing accidental removal of core packages through typos.
  - Added pre-transaction read-only preview via `pacman -Rs --print` to display solver-calculated cascade removals before asking for final confirmation.
  - Switched deletion engine from destructive `-Rns` to `-Rs`, preserving modified user configurations with `.pacsave` backups.
  - Revalidated package candidate status and package manager lock/activity directly before mutating ALPM state, mitigating race conditions during interactive review.
  - Fixed pacman query error handling: distinguishes between clean zero-orphan queries (exit 1 with empty stderr) and actual database/lock failures (exit code propagation and stderr reporting).
  - Scoped all loop and user variables to `local` and pre-initialized associative array fields for `set -u` nounset resilience.
- **Honest & Separately Confirmed Cache Maintenance**:
  - Decoupled `paccache` uninstalled archive purging from package deletion: converted to an explicit, separately confirmed maintenance step with `paccache --dryrun --uninstalled --keep 0` preview.

## [2.25] - 2026-09-27

### Fixed & Hardened (Luna SRE Architectural Audit Priority 4 Remediation)
- **Universal Multi-Vendor Telemetry in Dynamic Flight Recorder (`run_dynamic_sample`)**:
  - Added native kernel sysfs fallback for AMD Radeon GPUs via `/sys/class/drm/card*/device/` (`gpu_busy_percent`, `mem_info_vram_used`, `mem_info_vram_total`, and GPU hwmon temperature), extending live sampling beyond NVIDIA rigs to AMD community users.
  - Implemented background ping process and temporary file lifecycle cleanup traps (`RETURN`, `INT`, `TERM`), preventing zombie ping processes and `/tmp` residues upon cancellation.
  - Hardened ping packet loss calculation (`awk -F'%' '{sub(/.*[ ,]/, "", $1); print $1+0}'`), resolving edge-case string misparsing that previously grabbed transmitted packet counts instead of actual loss.
  - Metric-aware gateway discovery with P2P VPN tunnel fallback (`1.1.1.1`) and multi-stage sysfs CPU temperature fallback (`coretemp`, `k10temp`, `zenpower`).

### Fixed & Hardened (Luna SRE Architectural Audit Priority 3 Remediation)
- **Multi-Route Metric Sorting & P2P Tunnel Tolerance (`check_network`)**:
  - Replaced crude single-line default route extraction with metric-aware evaluation (`awk ... | sort -n -k1,1`), accurately selecting the active primary route on multi-interface systems (e.g. wired Ethernet prioritized over Wi-Fi).
  - Added native support for point-to-point VPN and tunnel interfaces (`default dev wg0` / WireGuard, Tailscale, OpenVPN p2p) where no gateway IP exists, validating tunnel health via upstream DNS reachability instead of false route failures.
  - Contextualized NetworkManager metered connection detection: flags unintended throttling on wired Ethernet connections (`WARN ⚠`) while treating metered Wi-Fi or LTE modems as informative (`INFO ℹ`).
- **Universal Multi-User & Multi-Client Steam Detection (`detect_gaming_system` & `check_gaming`)**:
  - Dynamically resolves user home directory under `SUDO_USER` when run with elevated privileges, preventing false non-gaming classifications during administrative audits.
  - Expanded custom Proton runner discovery across native Steam (`compatibilitytools.d`), Flatpak Steam (`~/.var/app/com.valvesoftware.Steam/...`), and Heroic Games Launcher (`~/.config/heroic/tools/proton`).
  - Added robust kernel version fallback (`uname -r >= 5.16`) for `futex_waitv` (fsync) when Python3 is unavailable or restricted.
  - Added fallback GPU name resolution from `vga_info` when `vulkaninfo` is not installed.

### Fixed & Hardened (Luna SRE Architectural Audit Priority 2B Remediation)
- **Universal Locale & Grammar Independence in Package Integrity (`check_package_integrity`)**:
  - Enforced `LC_ALL=C` across all `pacman -Qk` subshell queries, preventing localized output (e.g. Polish `brakujący plik`, German `fehlende Datei`) from blinding the audit engine on non-English desktop installations.
  - Corrected grammatical regex to match singular `1 missing file` as well as plural `N missing files` (`/[1-9][0-9]* missing file/`).
  - Added non-root privilege boundary verification: avoids falsely reporting packages as corrupt when unprivileged users audit files located inside `0700 root:root` directories (`/etc/sudoers.d`, `/var/named`).
- **Snapshot & Nested Container Mount Filtering in Storage Audit (`check_root_space`)**:
  - Filtered out Btrfs snapshot trees (`/.snapshots`) and container engine storage (`/var/lib/docker`, `/var/lib/containers`) from active mount audits, eliminating performance stalls and false alerts on Snapper/Timeshift setups.
  - Sanitized percentage extraction with numeric awk accumulators (`awk 'NR==2 {gsub(/[^0-9]/,"",$5); print $5+0}'`), preventing arithmetic syntax errors.
- **Deep Configuration .pacnew Scanning (`_find_pacnew_files`)**:
  - Expanded search depth in `/etc` from 4 to 7, guaranteeing detection of nested system configurations (e.g. `/etc/systemd/system/*.service.d/*.pacnew`, `/etc/polkit-1/rules.d/`).
- **Comprehensive Process Lock Detection (`check_pacman_lock`)**:
  - Expanded process detection regex to include `pikaur`, `makepkg`, and `eos-update`. Added `lsof` fallback when `fuser` (`psmisc`) is not installed.

### Fixed & Hardened (Luna SRE Architectural Audit Priority 2A Remediation)
- **Immediate Root Privilege Guardrail in Standalone Hub (`run_software_updates`)**:
  - Enforced an upfront non-root execution barrier (`EUID == 0`) at the very top of `run_software_updates()`, completely blocking discovery probes (`yay -Qua`, `uv self update`, `goose update`) from ever executing under `sudo` or as root.
  - Prevents root-owned cache contamination in `/root/.cache` and eliminates user home directory permission hijacking.
- **Dynamic Pacman DBPath Standardization (`package_manager_busy` & Software Hub)**:
  - Replaced legacy static `/var/lib/pacman/db.lck` checks with dynamic runtime resolution via `pacman-conf DBPath`.
  - Expanded `package_manager_busy()` process detection to include `pikaur`, `pamac-daemon`, `packagekitd`, and `eos-update`.
- **Accurate Runtime Shim & Standalone Classifier (`check_binary_ownership`)**:
  - Refined regex pattern matching to target specific shim directories (`/shims/`, `/\.pyenv/`, `/\.asdf/`, `/\.nvm/`, `/mise/shims/`, `/\.rustup/toolchains/`), ensuring user-compiled tools installed via `cargo install` in `~/.cargo/bin` are accurately recognized as standalone binaries rather than shims.
- **Multi-Path Symlink Writability Assurance (`can_self_update_binary`)**:
  - Validates write permissions for both the canonical target file/directory and the symlink's parent directory (`link_dir`), ensuring in-place atomic self-updates succeed across complex symlink setups.
- **Graceful Local DB Fallback for Partial Upgrade Risk (`check_partial_upgrade_risk`)**:
  - Added fallback evaluation using `pacman -Qu` when `checkupdates` (`pacman-contrib`) is unavailable, enabling immediate partial upgrade risk detection even without optional contrib utilities.

### Fixed & Hardened (Luna SRE Architectural Audit Priority 1 Remediation)
- **Universal Multi-Kernel & UKI Resolution Hardening (`_resolve_kernel_and_initramfs`)**:
  - Implemented boundary-safe regex matching (`^(.*[-_])?${pkgb}([-_.][0-9].*)?$`) for Unified Kernel Images (`.efi`), eliminating substring collisions where `arch-linux-lts.efi` or `linux-zen.efi` falsely matched plain `linux`.
  - Added multi-candidate path scanning across `/EFI/Linux`, `/EFI/BOOT`, and boot roots.
  - Type #1 BLS: verified `linux` entry relative targets against all discovered candidate boot mountpoints rather than exclusively `${bdir}`.
  - Eliminated broad `/boot/vmlinuz` and `/efi/vmlinuz` fallbacks when multiple kernels are detected in `/usr/lib/modules/*/pkgbase`, preventing missing custom kernels from silently reporting false PASS.
- **Boot Mount Discovery & /etc/fstab Comment Filtering (`detect_boot_directories`)**:
  - Hardened `/etc/fstab` parsing to strictly exclude commented lines (`!/^[[:space:]]*#/`), preventing deactivated or historical mount targets from contaminating boot scans.
- **ESP Space Margins & Read-Only Protection (`check_efi_mount`)**:
  - Added direct read-only mount detection (`findmnt -o OPTIONS -T "$efi_mnt"`), logging `FAIL ✖ (mounted READ-ONLY!)` before upgrades attempt writes.
  - Harmonized space threshold grading with SRE guardrails: `< 50MB` triggers `FAIL ✖` (prevents aborted initramfs generation mid-upgrade) and `< 100MB` emits `WARN ⚠`.
- **Pre-Flight Power & USB-PD Universalism (`check_laptop_battery_preflight` - Gate 0)**:
  - Upgraded AC mains detection to dynamically accept modern USB-C Power Delivery and external power supply bricks (`type != "Battery"` with `online == 1`).
- **Arch News Network Resilience & Cache Hardening (`scan_arch_news_feed` - Gate 4)**:
  - Decoupled offline/unreachable states from the zero-manual-intervention pass (`IGNORED:0`). When upstream feeds are unreachable or timeout, emits explicit `UNREACHABLE` status handled as neutral `INFO ℹ` instead of falsely reporting 0 upstream advisories.
- **Rig-Bias Elimination in Hardware Upgrade Gates (`run_guarded_upgrade` - Gate 5)**:
  - Removed strict hardcoded requirement for `nvidia-580xx-dkms` on systems with Maxwell GPUs. If a community user runs modern open drivers (`nouveau` or NVK) or alternative branches on a Maxwell card, the gate no longer blocks upgrades, while still protecting proprietary 580xx users from black screens caused by official repo `nvidia` meta-package overwrites.
  - Expanded `core_regex` package classifier to include modern audio servers (`pipewire`, `wireplumber`), alternative initramfs generators (`booster`), and modern bootloaders (`systemd-boot`, `limine`, `refind`).
- **Temporary File Lifecycle & Trap Cleanup (`run_guarded_upgrade`)**:
  - Registered `tmp_repo` and `tmp_aur` in the function's `RETURN` cleanup trap (`_cleanup_guarded_upgrade`), ensuring zero `/tmp` orphan residues even upon Ctrl+C interruption.

### Fixed & Hardened (Luna SRE Architectural Audit 2.20 Remediation)
- **Elimination of Hybrid GPU Model-Driver Mismatch (`check_gpu` & `check_gpu_errors`)**:
  - Replaced crude single-line extraction with discrete PCI device block scanning (`lspci -k`).
  - Resolved fatal desynchronization on hybrid laptops (Intel/AMD iGPU + NVIDIA dGPU) where NVIDIA temperature was falsely assigned to an Intel GPU label.
  - Added multi-GPU enumeration displaying all active controllers and strictly flagging unmanaged/driverless secondary GPUs.
  - Hardened driver extraction in `check_gpu_errors` and `generate_summary_json` using multi-line `awk` block parsing.
- **Remediation of Partial-Permission False PASS Trap (`check_smart`)**:
  - Fixed logic trap where mixed setups (e.g. unprivileged SATA/NVMe alongside USB/VM disks) bypassed checks and yielded false `PASS ✔ (0/1 OK)`.
  - Disks in standby or returning I/O read errors are strictly flagged (`WARN ⚠`), eliminating silent drive degradation.
  - Added structured remediation codes in `generate_summary_json` (`HW_STORAGE_SMART_FAILURE` vs `HW_STORAGE_SMART_UNVERIFIED`).
- **Universal Multi-Socket & Die Thermal Aggregation (`check_temperature`)**:
  - Implemented dynamic MAX temperature discovery across all package IDs, dies (`Tctl`/`Tdie`), and chiplets (`Tccd*`), resolving blindspots on multi-socket and Threadripper systems.
  - Eliminated synthetic `.0°C` string formatting in sysfs fallbacks.
  - Added strict SRE threshold gating: introduced `FAIL ✖` and `HW_CPU_CRITICAL_OVERHEAT` for critical silicon overheating (> 90°C) and neutral `INFO ℹ` for offline 0°C sensors.
- **Multi-Disk SSD Discard Awareness (`check_fstrim`)**:
  - Eliminated monolithic root mount bias: scans all mounted filesystems across active storage disks when `fstrim.timer` is inactive.
  - Verified explicit `nodiscard` mount options on Btrfs to ensure accurate TRIM lifecycle validation on secondary SSD arrays.
- **Table Reconstruction Synchronization & Power Telemetry Gap (`reconstruct_tables_from_log`)**:
  - Added missing `power` case under Hardware & Drivers, preventing "Power & Battery" from spilling into a rogue `OTHER CHECKS` section in log viewers.
  - Preserved GPU driver telemetry and added structured decoding for uninstalled smartmontools and offline thermal sensors.

## [2.24] - 2026-09-27

### Fixed & Hardened (Luna SRE Architectural Audit 2.21/2.22 Remediation)
- **Elimination of Arithmetic Expansion Syntax Trap in Orphan Audit (`check_orphan_packages`)**:
  - Replaced defective `$(( ... | wc -l ))` construct with isolated standard command output parsing via `mktemp`.
  - Disentangled genuine 0-orphan states (`exit 1` without stderr) from ALPM DB lock contention or query corruption (`WARN ⚠` upon non-empty stderr).
  - Maintained 100% table reconstruction fidelity in `reconstruct_tables_from_log()`.
- **Elimination of Double-Zero Arithmetic Failure Trap (`awk` Server Counting)**:
  - Eliminated the `grep -c ... || echo 0` pattern across `refresh_and_rank_mirrors`, `check_mirrorlist_age`, and `run_guarded_upgrade` (Pre-Flight Gate 3 & Phase 1).
  - When `grep -c` matched zero lines, it emitted `0` and returned code 1, causing `echo 0` to append a second zero (`0\n0`), which broke subsequent bash arithmetic evaluation `(( val >= 3 ))`.
  - Migrated server and update counting to deterministic `awk` accumulators (`END { print count + 0 }`).
- **Primary Mirror Probe & Zero-Curl False Positive Remediation (`probe_primary_mirror`)**:
  - Eliminated artificial `HTTP 200` return code when `curl` was missing, ensuring systems without curl report `NA` probe status rather than falsely passing mirror health checks.
  - Added clean timeout bounds (`--connect-timeout 3 --max-time 4`) and decoupled probe execution from subshell fallback corruption.
- **Universal Mirrorlist Discovery Hardening (`discover_active_mirrorlists`)**:
  - Added `PACMAN_CONF` environment variable override support with dynamic directory resolution.
  - Hardened `Include` parsing with comment stripping and glob expansion.
  - Implemented deduplication via associative arrays and eliminated empty newline generation on unconfigured systems (preventing phantom array elements in `mapfile`).
- **Network Resolution & DNS Transport Integrity (`check_dns`)**:
  - Added regex sanitization for `DNS_TEST_HOST` and `DNS_TEST_SERVER` to prevent argument injection.
  - Added explicit `INFO ℹ` advisory when a custom server is requested but neither `dig` nor `drill` is installed, preventing misleading fallback claims.
  - Added `resolvectl` integration for modern systemd-resolved setups.
  - Updated `getent` fallback to explicitly state `(NSS resolution; DNS transport unverified)`, preventing false assumptions about upstream DNS transport health.
- **Atomic Orphan Safety & Multi-Cache Purge (`triage_orphan_packages`)**:
  - Enforced SRE cardinal safety standard: packages with missing or unparseable ALPM metadata are strictly classified as Tier 3 (Core & Toolchain Protected / Manual Review), eliminating accidental auto-purge risks.
  - Dynamic discovery of all configured `CacheDir` locations from `pacman-conf` during Zero-Residue Cache Purge.
  - Added privilege awareness (`EUID == 0` direct invocation vs `sudo` unprivileged).
- **User Session Audit Race Condition & Bus Isolation (`check_failed_services`)**:
  - Eliminated duplicate `systemctl --user` invocations between detection and logging, ensuring 100% telemetry consistency.
  - Enforced `--no-pager` across all systemd queries.
  - Verified D-Bus session bus existence prior to inspection and queried `id -un` instead of relying on mutable `$USER`.

## [2.23] - 2026-09-27

### Added & Hardened (Universal Bootloader & Kernel Synchronization Engine)
- **Universal Multi-Bootloader Synchronization Audit (`check_bootloader_sync` / `_boot_sync_audit`)**:
  - Implemented an intelligent, read-only audit engine in `BOOT & CORE OS` that cross-references all installed kernel families (`/usr/lib/modules/*/pkgbase`) directly against active bootloader configurations.
  - Resolves the **Silent Kernel-Bootloader Drift Trap**: In Arch Linux, kernel packages run ALPM hooks that compile DKMS modules and build initramfs via dracut/mkinitcpio, but Arch intentionally omits automatic `grub-mkconfig` hooks (avoiding lengthy `os-prober` multi-drive scanning delays). Users installing additional kernels (e.g. `linux-zen`) had valid kernel files on disk, yet bootloader menus lacked boot entries for them.
  - **Universal Ecosystem Support (Cardinal Dual-Lens Standard):**
    - **GRUB:** Dynamically scans `/boot/grub/grub.cfg`, `${esp}/grub/grub.cfg`, `/grub/grub.cfg`, and `grub2` paths across mounted partitions and `/etc/fstab`.
    - **systemd-boot:** Evaluates Type #1 entry files (`${esp}/loader/entries/*.conf`), live UEFI loader state (`bootctl --no-pager list`), and Type #2 standalone UKIs.
    - **Limine:** Parses active `limine.conf` and `limine.cfg` across boot and ESP paths.
    - **rEFInd:** Features dynamic auto-discovery awareness—checks static `refind_linux.conf` without generating false-positive desync warnings on installations leveraging rEFInd's dynamic kernel scanning.
    - **UKI (Unified Kernel Images):** Validates standalone `.efi` kernel binaries in `${esp}/EFI/Linux/`.
- **Non-Root Privilege Boundary & Zero False Alarms**:
  - Respects standard `0600 root:root` permissions on `/boot/grub/grub.cfg` without hanging on interactive password prompts.
  - Non-interactively verifies elevated read access via `sudo -n`. If unprivileged, emits a neutral advisory (`INFO ℹ (grub: grub.cfg permissions 0600; run with sudo to audit boot entries)`) rather than raising false `WARN` or `FAIL` alerts.
- **Boundary-Safe Kernel Regex Matching**:
  - Implemented strict boundary matching regex (`(vmlinuz-|initramfs-|initrd-|Linux[[:space:]]+)${base}([[:space:]/'".,)]|$)`) to eliminate substring collisions between related kernel variants (e.g. guaranteeing `linux-lts` or `linux-zen` does not trigger a false positive match for vanilla `linux`).
- **Structured Actionable Remediation (`BOOTLOADER_KERNEL_DESYNC`)**:
  - Integrates structured actionable remediation in both terminal reports and `summary.json` telemetry (`BOOTLOADER_KERNEL_DESYNC`), surfacing tailored recovery commands (e.g., `sudo grub-mkconfig -o /boot/grub/grub.cfg` or `reinstall-kernels`).

### Changed & Unified (Post-Flight Upgrade Verification)
- **Harmonized Post-Flight Bootloader Check (`verify_bootloader_post_flight`)**:
  - Replaced legacy static bootloader presence checks in Phase 3 of Guarded Upgrade with the unified `_boot_sync_audit 0` engine.
  - Guarantees that newly installed kernels are actively registered in bootloader menus before the user reboots.

---

## [2.22] - 2026-09-27

### Fixed & Hardened (Cardinal Mandate: Universalism & Mirror Resilience)
- **Elimination of Rig Bias in Mirror Ranking (`Pre-Flight Gate 3`)**:
  - Removed hardcoded European countries list (`--country "United Kingdom,France,Netherlands,Germany"`) that previously biased reflector ranking on non-European community installs.
  - Implemented 100% dynamic universalism: queries the 20 most recently synchronized HTTPS mirrors worldwide, benchmarks connection and download speeds, and ranks the 10 fastest (`--latest 20 --protocol https --sort rate --fastest 10`).
- **Reflector Python-Argparse Config Syntax Fix**:
  - Fixed a critical dormant syntax bug where `reflector --config /etc/xdg/reflector/reflector.conf` failed with `unrecognized arguments: --config`.
  - Replaced with standard Python-argparse file syntax (`reflector @"$ref_conf"`), enabling user-customized `reflector.conf` profiles to be correctly applied.
- **Dead Primary Mirror Trap & Forum Failure Remediation (EndeavourOS Threads #55583, #62289)**:
  - Eliminated the critical failure mode where a dead primary mirror (e.g. `mirror.f4st.host`) with fresh file timestamps silently passed Gate 3 and crashed or hung pacman transactions with 3102ms socket timeouts.
  - Upgraded Gate 3 to dynamically probe primary mirror HTTP status and TTFB latency (`curl`) on `core.db`, trigger smart mirror refresh prompts on dead mirrors, empty mirrorlists, or severe network throttling (> 800ms), and safely fail if no working fallback servers exist.
  - Added dynamic hardware architecture discovery (`uname -m`) for non-x86_64 systems instead of static strings.

### Added (Dynamic Mirrorlist Health & Atomic Ranking Engine)
- **Real-Time Mirrorlist Health & Latency Probe (`check_mirrorlist_age`)**:
  - Upgraded read-only audit check to evaluate active server redundancy and measure live TCP/TTFB round-trip latency to the primary Arch repository (`curl`).
  - Differentiates lightning-fast regional mirrors (< 150ms), acceptable continental mirrors (150-400ms), and sub-optimal / cross-continental mirrors (> 400ms - raises `INFO ℹ` advisory).
  - Flags dead primary mirrors (`WARN ⚠`) while verifying general internet reachability.
  - Dynamic discovery across all active `/etc/pacman.d/*mirrorlist*` topologies (Arch, EndeavourOS, CachyOS, Chaotic-AUR) with per-list server counts.
- **Universal, Atomic Mirror Ranking Engine (`refresh_and_rank_mirrors`)**:
  - Standalone engine supporting official `reflector`, AUR `rate-mirrors`, and distribution-specific `eos-rankmirrors`.
  - **Atomic Staging Gate:** Ranks to isolated temporary files (`mktemp`), validates server count (`>= 3`), verifies live HTTP 200 reachability of the primary mirror, and atomically installs via `install -m 644` with automated `.bak` backups and rollback safety.
- **CLI & TUI Integration**:
  - Added `--mirrors` command-line switch for standalone execution.
  - Added Option 3 ("Refresh & Rank Fastest Regional Mirrors") and updated Option 4 ("Complete Maintenance") in Main Menu Option 6 (Safe Maintenance & System Hygiene).

## [2.21] - 2026-09-27

### Fixed & Hardened (Zero-False-Alarm Policy: User Sessions & Encrypted DNS)
- **Transient Desktop App Filtering in User Session Audit (`check_failed_services`)**:
  - Excluded ephemeral XDG desktop application units (`app-*.service` and `app-*.scope`) from systemd user session failure evaluations across both unprivileged and root multi-seat audits.
  - Prioritizes core user daemon health (`pipewire`, `wireplumber`, `dunst`, `gpg-agent`) over safely closed or user-cancelled graphical windows (such as `yad` or `eos-welcome` exiting with code 1).
- **Encrypted & Cold-Cache DNS Fault Tolerance (`check_dns`)**:
  - Increased `dig` query fault tolerance from `+time=2 +tries=1` to `+time=3 +tries=2`.
  - Prevents false-positive `WARN` alarms caused by initial TLS negotiation latency / cold cache lookups on upstream encrypted resolvers (DoT/DoH via pfSense NextDNS CLI, Pi-hole, Unbound, AdGuard Home).

### Added & Hardened (Universal Orphan Triage & Zero-Residue Purge Engine)
- **Dynamic 3-Tier Orphan Safety Classifier (`triage_orphan_packages`)**:
  - Implemented an intelligent offline classifier analyzing unrequired packages (`pacman -Qtdq`) via batch local ALPM metadata queries (`LC_ALL=C pacman -Qi`):
    - 🟢 **Tier 1 (Safe Leaves):** Truly unrequired leaf packages (`Optional For: None`). Safe to purge automatically.
    - 🟡 **Tier 2 (Optional Dependencies):** Packages actively utilized as optional dependencies by installed software. Surfaces exact reverse dependencies (e.g. Dolphin, GIMP, VLC) to prevent silent feature loss.
    - 🔴 **Tier 3 (Core & Toolchain Safety Guard):** Regex blacklist preventing accidental deletion of kernel headers, firmware, GPU drivers, audio servers, fonts, and build toolchains (`base-devel`, `rust`, `cargo`, `go`, `gcc`, `make`, etc.).
- **Zero-Residue Cache Purge (Arch Wiki Maintenance Standard)**:
  - Automatically executes `paccache -c "$pacman_cache_dir" --remove --uninstalled --keep 0` immediately following orphan deinstallation (`pacman -Rns`) to eliminate dead `.pkg.tar.zst` archives while preserving rollback history for installed packages (`PACCACHE_INSTALLED_KEEP=2`).
- **Explicit Intent Protection (`pacman -D --asexplicit`)**:
  - Integrated interactive action allowing users to mark useful build tools or dependencies as explicitly installed, permanently resolving recurring orphan alerts for user tools.
- **Pre-Flight Gate 2 Orphan Advisory**:
  - Added passive informative advisory in `run_guarded_upgrade` warning users about pending orphans and stale AUR compilation risks before initiating system upgrades (100% Upstream Harmonization: zero false alarm FAIL/WARN).
- **Read-Only Audit & Table Reconstruction Fidelity**:
  - Added `check_orphan_packages()` under System Health & Services in `run_health_check` and updated `reconstruct_tables_from_log()` for 100% fidelity across report viewers.
- **CLI & TUI Integration**:
  - Added `-o, --orphans` command-line switch for standalone execution and interactive submenu under Option 6 (Safe Maintenance).

## [2.20] - 2026-09-26

### Fixed & Hardened (Universal Hardware & Drivers Audit Engine)
- **Universal CPU Temperature Detection & AMD Ryzen Prioritization:**
  - Hardened `check_temperature()` to prioritize dedicated CPU package and die sensors (`Package id 0`, `Tctl`, `Tdie`) over generic motherboard `temp1` diodes. Resolves inaccurate low readings on AMD Ryzen platforms where ACPI/Super I/O chips reported motherboard diode temps instead of true CPU temperature.
  - Implemented dual-stage native kernel sysfs fallback (`/sys/class/hwmon` matching `coretemp`, `k10temp`, `zenpower`, `cpu_thermal` and `/sys/class/thermal`), eliminating telemetry dropouts when `lm_sensors` is not installed.
- **Virtual Machine & Non-SMART Storage Awareness:**
  - Added detection for non-SMART devices (`Device does not support SMART` / virtual disks / USB thumb drives) in `check_smart()`.
  - Replaced confusing `PASS ✔ (0/1 OK)` outputs on KVM/QEMU virtio disks, VirtualBox disks, and USB-attached installations with clean `INFO ℹ (VM or non-SMART storage)` or capable-disk tallies (`PASS ✔ ($passed/$capable OK)`).
- **Multi-Vendor GPU Telemetry Democratization:**
  - Expanded `check_gpu()` to extract clean GPU model names from `lspci` for ALL hardware vendors (AMD RDNA/GCN, Intel Arc/Iris/Xe, and NVIDIA).
  - Gracefully handles hybrid laptop NVIDIA Optimus/PRIME power suspension (D3cold), preventing malformed `| °C` temperature strings when the discrete GPU is asleep.
- **Universal Btrfs Async & Filesystem Discard Awareness:**
  - Hardened `check_fstrim()` to recognize modern Btrfs in-kernel asynchronous discard defaults (`FSTYPE=btrfs`) and continuous mount discard options.
  - Prevents false-positive `WARN ⚠ (inactive)` warnings on installations where Btrfs manages SSD discard natively without requiring `fstrim.timer`.
- **Log Table Reconstruction Parser Hardening:**
  - Updated `reconstruct_tables_from_log()` with dedicated pattern extractors for new hardware telemetry keys (`gpu`, `smart`, `fstrim`), guaranteeing 100% formatted table fidelity across log viewers and `--report`.

## [2.19] - 2026-09-26

### Fixed & Hardened (Universal Community Network & Updates Audit Engine)
- **Case-Insensitive Arch News Package Matching:**
  - Resolved fatal community defect where capitalized package names in headlines (e.g. `Mkinitcpio >=42 requires manual intervention...`) caused `pacman -Qq` to fail lookups (`error: package 'Mkinitcpio' was not found`).
  - Added case normalization (`${pkg,,}`) and punctuation stripping, ensuring critical manual intervention warnings (`WARN ⚠`) are accurately triggered for any affected installed package.
- **Stealth Gateway & Firewall Fallback (Zero False Failures):**
  - Eliminated false `FAIL ✖ (gateway unreachable)` audits on networks where routers or firewalls drop ICMP echo requests to their LAN IP (e.g. stealth pfSense/OPNsense rules, enterprise Cisco/MikroTik, dormitories, public Wi-Fi).
  - Implemented dual-stage fallback: verifies gateway presence in kernel ARP neighbor tables (`ip neigh show`) and checks upstream internet ping (`1.1.1.1` / `9.9.9.9`), logging `PASS ✔ (... gw: <IP> (stealth ICMP OK))` when connectivity is healthy.
- **Dual-Stack & Pure IPv6 Network Support:**
  - Added automatic fallback to IPv6 default routes (`ip -6 route show default`) when no IPv4 default route is present, supporting modern pure IPv6 / NAT64 community network environments without flagging false route failures.
- **Reachability-Validated Orphan VPN DNS Checking:**
  - Hardened orphan VPN DNS detection to ping candidate nameservers before alerting, preventing false-positive `WARN ⚠` warnings on standard RFC1918 home subnets (e.g. `10.2.0.1` home routers or local Pi-holes).
- **Intelligent Degraded Ethernet Link Speed Detection:**
  - Replaced crude `<= 100Mb/s` warning with hardware-aware inspection via `ethtool`.
  - Flags degraded link speed (`WARN ⚠`) only when the interface negotiates at `<=100Mb/s` on a card verified to support Gigabit+ (`1000base`, `2500base`, `10000base`), avoiding false alarms on legacy 100M-only hardware while accurately detecting cable/switch pin failures.
- **Tool-Agnostic DNS Diagnostics Hierarchy:**
  - Expanded `check_dns()` beyond `bind-tools` (`dig`) to dynamically support `drill` (from `ldns`), `systemd-resolved`, and standard libc resolution via `getent ahosts`, eliminating test dropouts on minimal CLI installations.
- **Dynamic Distro-Agnostic Mirrorlist Inspection:**
  - Replaced hardcoded EndeavourOS mirrorlist file paths in `check_mirrorlist_age()` with dynamic discovery of all active `/etc/pacman.d/*mirrorlist*` files (filtering backups and pacnews).
  - Seamlessly audits mirror age across Arch Linux, EndeavourOS, CachyOS, and Chaotic-AUR repositories with prioritized Arch ordering (`Arch: Xd │ Distro: Yd │ CachyOS: Zd`).

## [2.18] - 2026-09-26

### Fixed & Hardened (Multi-User & Multi-Config System Health & Services)
- **EndeavourOS & Arch Community-Portability Principles Applied:**
  - **Universal Bootloader & Configuration .pacnew Scanning:** Implemented `_find_pacnew_files()` to scan both `/etc` and all active boot/ESP partitions (`/boot`, `/efi`, `/boot/efi`). Resolves community blindspots where bootloader config updates (e.g. `systemd-boot` `/loader/loader.conf.pacnew` or `limine` `/boot/limine.conf.pacnew`) were previously ignored.
  - **Upstream Magic SysRq Policy Harmonization:** Harmonized `check_sysrq` to recognize standard Arch Linux and systemd upstream security defaults (`16`, `176`, `22`) as `PASS ✔ (safe upstream default: val=...)`. Eliminates false-positive `WARN ⚠` review alerts for community users on clean installs, reserving warnings strictly for completely disabled (`val=0`) states.
  - **Dynamic Pacman DBPath Discovery:** Replaced static `/var/lib/pacman` paths in `check_pacman_lock()` and upgrade post-flight validation with runtime interrogation via `pacman-conf DBPath`, supporting custom user database locations.
- **Universal Multi-User Session Service Auditing:**
  - Hardened `check_failed_services()` to dynamically enumerate and audit all active systemd user managers (`user@*.service`) via `systemctl --user -M <UID>@ list-units --failed`.
  - When executed under `sudo` or as root (cron/maintenance/SSH), it no longer drops to `INFO (no active user session bus)`, but instead audits every active human or lingering background user on the system.
  - Accurately reports failed user unit counts per user account in log files (`### FAILED SYSTEMD UNITS (USER: <USER> / <UID>)`).
- **Dynamic Multi-Mount Storage Discovery:**
  - Expanded `check_root_space()` to inspect all critical storage mountpoints (`/`, `/home`, `/var`, etc.) dynamically via `mountpoint` probing and `findmnt` filesystem discovery.
  - Prevents silent failures where separate `/home` or `/var` partitions hit 100% capacity while `/` remained under threshold.
  - Dynamically highlights the worst-utilized mount in audit tables (e.g. `PASS ✔ (Max: /home 45%)` or `WARN ⚠ (/var at 85%)`), while maintaining single-partition backward compatibility on baseline rigs (`PASS ✔ (19%)`).
- **Pacman DB Lock Wrapper & Helper Awareness:**
  - Hardened `check_pacman_lock()` to recognize active AUR helpers and package daemons (`pacman`, `yay`, `paru`, `pamac-daemon`, `packagekitd`) via exact process name regex matching.
  - Eliminated false-positive `stale lock` warnings when unprivileged users audit the system while an AUR transaction or package daemon holds the lock file.
- **Modernized Remediation Guidance:**
  - Replaced obsolete pacman `--force` flag (removed in Pacman v5.2) with modern `sudo pacman -S --overwrite '*' <pkg>` in package integrity failure recommendations (`PKG_CORRUPT_FILES`).
  - Generalized storage remediation summary in recommendation engine from monolithic "Root filesystem" to "Filesystem usage is over threshold on critical partition".
- **Log Table Reconstruction Row Delimiter Fix:**
  - Fixed a formatting bug in `reconstruct_tables_from_log()` where command substitution `$(_format_audit_row ...)` stripped trailing newlines, causing consecutive audit rows in log reports to concatenate onto a single line.

## [2.17] - 2026-09-26

### Fixed & Hardened (Boot & Core OS Audit Engine)
- **Dynamic ESP & Boot Directory Topology Detection:**
  - Resolved user bug report: script assumed hardcoded `/boot` paths for kernels (`vmlinuz-*`) and initramfs (`initramfs-*.img`), causing complete audit failures on systems mounting the EFI System Partition at `/efi` (e.g., CachyOS, standard `systemd-boot`, and Type #1 BLS layouts).
  - Implemented dynamic boot directory resolution discovering active vfat mounts via `findmnt`, `/etc/fstab`, and candidate paths (`/efi`, `/boot/efi`, `/boot`).
  - Added full support for Type #1 Boot Loader Specification (BLS) entries (`/loader/entries/*.conf` and `<boot>/<entry-token>/<kver>/linux`), Type #2 Unified Kernel Images (`EFI/Linux/*.efi`), and flat layouts across multiple kernels (`linux-lts`, `linux-cachyos`, `linux-xanmod-*`, etc.).
- **Dracut & Alternative Initramfs Generator Support:**
  - Resolved user bug report: script failed to recognize Dracut initramfs images stored outside `/boot` and erroneously failed audits with `FAIL ✖ (missing fallback)`.
  - Dracut builds host-only images without separate fallback images by default. Missing fallback images are now properly classified as normal operation for Dracut systems and are never treated as fatal errors (`ERRORS++`).
  - Expanded `detect_initramfs_generator` to inspect `/etc/dracut.conf`, `/etc/dracut.conf.d`, `/usr/lib/dracut`, and active ALPM hooks, correctly distinguishing Dracut from mkinitcpio.
  - Dynamically formats the detected initramfs generator and image size in audit reports (e.g. `dracut [45MB]`).
- **Guarded System Upgrade (Option 2) Post-Flight Verification [RESOLVED]:**
  - Migrated post-flight kernel and initramfs integrity check from static `/boot/` paths to the dynamic `_resolve_kernel_and_initramfs()` engine.
  - Upgrades on installations mounting ESP at `/efi` or using BLS layout now correctly detect installed kernels and initramfs images without false-positive post-upgrade failure warnings.
  - Updated post-flight disaster recovery guidance to dynamically template the actual detected initramfs image path in `lsinitrd` / `lsinitcpio` inspection commands.
- **Guarded System Upgrade (Option 2) Pre-Flight Gate 1 [RESOLVED]:**
  - Eliminated hardcoded assumption that `/boot` must exist as a dedicated filesystem in `/etc/fstab`.
  - Implemented dynamic inspection of `/etc/fstab` for any partition targets matching `/boot`, `/efi`, or `/boot/efi`.
  - Intelligently skips duplicate checks if a partition was already verified as the ESP.
  - Dynamically verifies read-write status on whichever boot mounts exist without blocking upgrades on systems with unified root and `/efi` partitions.
- **Bootloader Detection Harmonization & Contextual Repair Hints [RESOLVED]:**
  - Harmonized `detect_bootloader()` with `detect_active_bootloader()`: performs multi-source probing via efivars (`LoaderInfo-*`), `bootctl status`, configuration file discovery, and UKI verification.
  - Contextualized `print_bootloader_repair_hint()`: dynamically paths GRUB configs (`/boot/grub/grub.cfg`, `/efi/grub/grub.cfg`), Limine configs, and UKI paths based on the active ESP path instead of hardcoded `/boot` paths.
- **Multi-User & Session Environment Adaptability [RESOLVED]:**
  - Hardened `check_failed_services()` for user systemd units: checks for a live user D-Bus session (`XDG_RUNTIME_DIR/bus` or `is-system-running`) before querying `systemctl --user`, outputting a clean `INFO ℹ` banner when run non-interactively or under root.
  - Enhanced Wayland compositor and Xorg log detection in `check_gpu_errors()` to track active user targets under `SUDO_USER` and check modern compositors (`labwc`, `cosmic-comp`, `river`, `Hyprland`, `kwin_wayland`, `gnome-shell`).
- **Software & Standalone Updates Multi-User Security Guardrails [RESOLVED]:**
  - Enforced strict non-root privilege boundary in `run_software_updates()`: explicitly blocks running standalone user updates (AUR via `yay`/`paru`, `uv self update`, `goose update`, `pipx`, `rustup`) as `root` or via `sudo`, completely eliminating the risk of root-owned file creation and permission hijacking in user home directories (`$HOME`).
  - Added binary writability verifications (`can_self_update_binary()`): checks write permissions for both the target binary and its parent directory before attempting in-place updates, preventing permission faults and partial writes when binaries are installed in shared locations like `/usr/local/bin`.
- **Safe Maintenance & Deep Clean Multiplatform Hardening [RESOLVED]:**
  - Replaced hardcoded pacman cache path with dynamic querying via `pacman-conf CacheDir` with graceful fallback to `/var/cache/pacman/pkg`.
  - Expanded AUR build cache pruning to iterate through all installed helpers (`yay`, `paru`, `pikaur`) rather than exclusively picking the first one found, and expanded `find` depth to 3 for complex build trees.
  - Hardened systemd journal maintenance against volatile RAM-only logging (`/run/log/journal`), cleanly reporting an informative skip notice instead of failing `journalctl --vacuum`.
  - Added Btrfs, ZFS, and tmpfs mount boundary tolerance in `safe_delete_children()` using `findmnt -o FSTYPE` to avoid false-positive aborts on nested subvolumes/datasets.
  - Dynamically resolved XDG standards in Deep Clean (`empty_freedesktop_trash` and `clean_thumbnail_cache`) using `${XDG_DATA_HOME:-$HOME/.local/share}/Trash` and `${XDG_CACHE_HOME:-$HOME/.cache}/thumbnails`, plus legacy `~/.thumbnails` detection.
  - Hardened shader & gaming cache never-touch guards (`get_never_touch_shader_paths()`) to dynamically protect custom `$XDG_CACHE_HOME` and `$XDG_DATA_HOME` locations against accidental purge.
  - Integrated Flatpak process detection in `browser_process_running()` querying `flatpak ps` to prevent race conditions during browser cache cleanup.
  - Implemented strict interactive root guardrail in Main Menu Option 7: blocks executing Deep Clean directly as `root` without `SUDO_USER` to prevent `/root` clutter and home directory permission corruption.
- **Audit View & Log Reconstruction Alignment:**
  - Corrected `reconstruct_tables_from_log` to dynamically display the actual mounted ESP path (e.g. `EFI partition (/efi)`) rather than hardcoding `(/boot/efi)`.
  - Added `/efi` to `CRITICAL_SYSTEM_ROOTS` to prevent path traversal during system maintenance/hygiene operations.
  - Included `/efi` directory enumerations in system diagnostic snapshots (`Section 9b`).
- **Remediation JSON Generator Fix:**
  - Fixed variable scoping typo in `generate_summary_json` where `$risk` caused jq compile failures during headless audits.

### Slated for Assessment (Downstream Multi-Environment Hardening)
- **Wayland / Headless GPU Diagnostics:**
  - *Current State:* Evaluates GPU lockups primarily via `journalctl -k` and Xorg logs.
  - *Focus:* Expand Wayland compositor session log analysis (`journalctl --user -u plasma-kwin_wayland -u gnome-shell`) for multi-user seat configurations.
  - *Status:* Slated for next session.

---

## [2.16] - 2026-09-25

### Added & Improved
- **Transparent Pre-Upgrade Package Manifest (Guarded Upgrade 2.0):**
  - Resolves blind upgrade confirmation in Guarded System Upgrade (Option 2) where pending packages were not displayed.
  - Actively discovers and formats explicit, high-density audit cards for all pending official repository packages (`checkupdates` / `pacman -Qu`) and AUR packages (`yay` / `paru` / `pikaur -Qua`) before operator prompts.
  - **Core Component Awareness & Early Alert:** Automatically classifies critical system infrastructure packages (kernels `linux*`, `nvidia*`, `mesa*`, `systemd*`, `glibc*`, `dracut*`, `grub*`, `mkinitcpio*`, `wayland*`, `xorg*`) with `[core]` tags and displays a prominent warning banner with component names.
  - **Intelligent Zero-Update Handling:** Detects when both official and AUR packages are fully up to date, displaying an all-clear confirmation and preventing redundant empty package transactions.
  - **Safe Pagination & Buffer Protection:** Caps displayed package rows at 25 items for large transactions with a helpful summary notice, ensuring terminal stability while always prioritizing core packages.

---

## [2.15] - 2026-09-25

### Added & Improved
- **Smart Arch News Correlator (Gate 4 2.0):**
  - Correlates upstream Arch News manual intervention alerts directly against locally installed packages (`pacman -Qq`).
  - Eliminates false positive alerts (e.g. `mkinitcpio` on Dracut systems, `kea`, `varnish`, `waydroid`, `dotnet-*`, or official `nvidia` 590+ drops on legacy `nvidia-580xx-dkms` rigs).
  - High-signal UX: Upstream advisories that do not affect the local system are transparently audited and summarized (`Pre-Flight Gate 4: Arch News checked (7 upstream advisories reviewed; 0 affect your installed packages)`) without interrupting the operator.
  - Interactive confirmation prompt (`gum confirm`) is now strictly reserved for cases where an advisory explicitly affects an installed package or is marked as a system-wide breaking change.
- **Upstream Resilience & Local Caching:**
  - Dual-endpoint failover: fetches from Arch News RSS (`/feeds/news/`) with automatic fallback to CDN-cached HTML table (`/news/`) if upstream rate-limiting (HTTP 429) is encountered.
  - Persistent 1-hour local cache at `$STATE_DIR/arch-news-cache.json` eliminates repetitive polling, speeds up pre-flight execution, and protects against Cloudflare/Nginx rate limits.
  - Non-destructive safety fallback: unclassified advisories where package candidates cannot be identified are flagged as `[SYSTEM-WIDE]` and retained for operator review.

---

## [2.14] - 2026-09-25

### Added
- **Universal Multi-Bootloader Support:** Dynamic detection and post-flight entry verification across `systemd-boot`, `GRUB`, `Limine`, `rEFInd`, and standalone `UKI` (Unified Kernel Images).
- **ESP & Mount Topology Gate:** Pre-flight inspection using `findmnt` and `/etc/fstab` validating that the EFI System Partition (`/efi`, `/boot/efi`, or `/boot`) is actively mounted and writable before package transactions start.
- **Bootloader Disaster Recovery Hints:** Context-sensitive CLI repair guidance (`bootctl status`, `grub-mkconfig`, `limine.conf`, `efibootmgr`) displayed automatically if bootloader inconsistencies are identified.
- **Laptop Battery Safety Guardrail (Gate 0):** Hardware ACPI power supply probe detecting battery capacity and charging status; prevents heavy kernel upgrades on discharging laptops below 25% battery.
- **Enhanced TUI Card Renderer & UX:** High-density report cards, formatted category summaries, and streamlined audit report view directly within the interactive menu.

---

## [2.13] - 2026-09-25

### Added
- **Multi-Kernel DKMS & Header Synchronization:** Verifies that matching headers and compiled kernel modules exist across all installed kernel series (`linux`, `linux-lts`, `linux-zen`).
- **Arch News RSS Human-Intervention Scraper:** Proactively parses the top 10 upstream Arch News items, matching advisories requiring manual operator intervention against locally installed packages (`pacman -Qq`).
- **Filtered Package Integrity Audit (`pacman -Qk`):** Intelligent path filtering that discards benign ephemeral files on `tmpfs` mounts (`/tmp`, `/var/run`, `/var/spool`), eliminating noisy false positives while strictly catching real binary/library corruption.
- **Kernel Futex2 / Fsync Probe:** Live userspace syscall probe testing `futex_waitv` (syscall 449) availability for low-latency Wine/Proton game synchronization.
- **Kernel Split-Lock Mitigation & Event Correlation:** Live detection of split-lock penalties and kernel stutter events (`journalctl -k`) impacting modern gaming performance.
- **SRE-Grade Maintenance Protections:**
  - Active browser process locks (`pgrep firefox`, `pgrep chromium`) preventing cache clearing during active sessions (protects SQLite WAL files and session restore).
  - Strict shader cache blacklist (`~/.nv`, `~/.cache/nvidia`, `~/.cache/mesa_shader_cache`, Steam shader pre-caches) to prevent post-maintenance stutter.
  - Emergency rollback package retention retaining at least 1 version of uninstalled packages (`paccache -u -k 1`).

---

## [2.12] - 2026-09-25

### Added
- **Guarded System Upgrade (3-Phase SRE Workflow):**
  - *Phase 1: Pre-Flight Safety Gates* (privileges, network TLS reachability, pacman database lock via `fuser`, disk margins, mirror freshness, Arch News, superseded kernel detection).
  - *Phase 2: Distribution Upgrade* (canonical pacman / yay / paru / eos-update execution).
  - *Phase 3: Post-Flight Integrity Verification* (multi-kernel module build validation, boot image parsing, `.pacnew` tracking).
- **Standalone & Third-Party Software Updates Hub:**
  - Dynamic discovery and 1-click updates for out-of-band software (`Goose AI Assistant`, `uv` Python toolchain, `AUR`, `Steam`, `Flatpak`).
  - Binary ownership guard (`is_pacman_owned`) preventing standalone tool updaters from overwriting distribution-managed packages.
  - Partial upgrade barrier warning against updating AUR packages when official repository updates are pending.

---

## [2.11] - 2026-09-25

### Added
- **Dynamic Performance Flight Recorder (`--sample [SECS]`):** Zero-sudo, live sampling engine measuring:
  - Linux Kernel Pressure Stall Information (`/proc/pressure/{cpu,memory,io}`) for microsecond task starvation metrics.
  - Live GPU utilization, clock states, thermals, and VRAM boundary tracking.
  - Local gateway ICMP round-trip latency (`min/avg/max/mdev`) and packet loss.
  - Unprivileged execution mode for background AI agent sampling without sudo prompts.

---

## [2.10] - 2026-09-24

### Added
- **Gaming & Steam Readiness Suite (`--gaming`):**
  - Multilib repository state audit.
  - 32-bit Vulkan ICD driver stack validation (`lib32-vulkan-icd-loader`, `lib32-nvidia-utils`, `lib32-vulkan-radeon`).
  - Virtual memory map limits (`vm.max_map_count >= 1048576`) and soft file descriptors.
  - GameMode daemon lifecycle verification (`gamemoded -t`).
  - GPU VRAM segment telemetry (highlighting the Maxwell 3.5GB boundary).
- **Silent Troubleshooting & Network Diagnostics:**
  - Detection of accidental NetworkManager "Metered Connection" flags throttling downloads.
  - Physical NIC hardware error counter monitoring (`rx_errors`, `tx_errors`, `rx_crc_errors`).
  - Ethernet link speed negotiation degradation detection (<= 100 Mbps warning on gigabit NICs).
  - Orphan VPN DNS resolver leak detection in `/etc/resolv.conf`.

---

## [2.9] - 2026-09-24

### Changed
- Standardized project naming and executable to `sys-health`.
- Unified telemetry state paths under `~/.local/state/system-health/` (`summary.json`, `system-health.log`, `software-state.txt`).
- Introduced JSON telemetry schema v2.0 for lightweight, zero-token-waste AI assistant integration.
