#!/usr/bin/env bash
# [SRE-TOOLING: Universalism, Systemd Contract & OPSEC Linter for eos-cleaner]
set -Eeuo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
project_root=$(cd -- "$script_dir/.." && pwd -P)
export PROJECT_ROOT="$project_root"

python3 - "$@" << 'EOF'
import os
import re
import subprocess
import sys

quiet = False
project_root = os.environ.get("PROJECT_ROOT", os.path.realpath("."))
target_file = None
sd_header = "/usr/include/systemd/sd-messages.h"

args = sys.argv[1:]
i = 0
while i < len(args):
    arg = args[i]
    if arg in ("-q", "--quiet"):
        quiet = True
        i += 1
    elif arg == "--root" and i + 1 < len(args):
        project_root = os.path.realpath(args[i + 1])
        i += 2
    elif arg == "--target" and i + 1 < len(args):
        target_file = os.path.realpath(args[i + 1])
        i += 2
    elif arg == "--sd-header" and i + 1 < len(args):
        sd_header = args[i + 1]
        i += 2
    else:
        i += 1

if target_file is None:
    target_file = os.path.join(project_root, "sys-health.sh")

violations = []
rel_target = os.path.relpath(target_file, project_root) if target_file.startswith(project_root) else os.path.basename(target_file)

# 1. Load & Parse /usr/include/systemd/sd-messages.h
uuid_to_sym = {}
sym_to_uuid = {}
try:
    with open(sd_header, "r", encoding="utf-8", errors="replace") as fh:
        for line in fh:
            m = re.match(
                r"^\s*#define\s+(SD_MESSAGE_[A-Z0-9_]+)\s+SD_ID128_MAKE\(([0-9a-fA-F,\s]+)\)",
                line,
            )
            if m:
                sym = m.group(1)
                hex_bytes = [b.strip().lower().zfill(2) for b in m.group(2).split(",") if b.strip()]
                if len(hex_bytes) == 16:
                    u = "".join(hex_bytes)
                    uuid_to_sym[u] = sym
                    sym_to_uuid[sym] = u
    if not uuid_to_sym:
        violations.append(f"sd-messages.h ({sd_header}): 0 SD_MESSAGE_* macros parsed (empty or invalid header)")
except OSError as e:
    violations.append(f"sd-messages.h ({sd_header}): header missing or unreadable ({e.strerror or e})")

# 2. Inspect target Bash script
if not os.path.exists(target_file):
    violations.append(f"{rel_target}: target script not found")
else:
    try:
        with open(target_file, "r", encoding="utf-8", errors="replace") as fh:
            raw_lines = fh.readlines()
    except OSError as e:
        violations.append(f"{rel_target}: cannot read target script ({e.strerror or e})")
        raw_lines = []

    if not raw_lines and not violations:
        violations.append(f"{rel_target}: target script is empty (0 lines)")

    def strip_comment(s):
        return re.sub(r"(?<!\$)#.*$", "", s)

    rig_bias_literals = ["192.168.1.1"]
    rig_bias_file = os.environ.get("EOS_LINT_RIG_BIAS_FILE") or os.path.join(project_root, ".local", "rig-bias-literals.txt")
    if os.path.isfile(rig_bias_file):
        try:
            with open(rig_bias_file, "r", encoding="utf-8", errors="replace") as rb_fh:
                for rb_line in rb_fh:
                    rb_pat = rb_line.strip()
                    if rb_pat and not rb_pat.startswith("#"):
                        rig_bias_literals.append(rb_pat)
        except OSError:
            pass
    hardcoded_home_re = re.compile(r"/home/(?![$*{}])([a-zA-Z0-9._-]+)")
    allowed_system_homes = {"linuxbrew"}
    stop_tokens = {"local", "readonly", "declare", "typeset", "sd", "message", "msg", "id", "uuid"}
    seen_functions = {}

    for line_no, raw in enumerate(raw_lines, 1):
        if "eos-lint:allow" in raw:
            continue
        stripped = raw.strip()
        if not stripped or stripped.startswith("#"):
            continue

        # Axis 8: Duplicate Top-Level Function Definition Guard (PATCH-063)
        m_top_fn = re.match(r"^([a-zA-Z_][a-zA-Z0-9_-]*)\s*\(\)\s*\{", raw)
        if m_top_fn:
            top_fn_name = m_top_fn.group(1)
            if top_fn_name in seen_functions:
                violations.append(
                    f"{rel_target}:{line_no}: Duplicate function definition '{top_fn_name}()' (first defined at line {seen_functions[top_fn_name]})"
                )
            else:
                seen_functions[top_fn_name] = line_no

        # Axis 6: SRE-AUDIT Tag Guard on main diagnostic check_*() functions
        m_fn = re.match(r"^(check_[a-z0-9_]+)\s*\(\)\s*\{", stripped)
        if m_fn:
            fn_name = m_fn.group(1)
            prev_raw = raw_lines[line_no - 2].strip() if line_no >= 2 else ""
            if not re.match(r"^#\s*\[SRE-AUDIT:\s*(CERTIFIED|HARDENED|LEGACY)\s*\|[^\]]+\]$", prev_raw):
                violations.append(
                    f"{rel_target}:{line_no}: Missing '# [SRE-AUDIT: (CERTIFIED|HARDENED|LEGACY) | ...]' tag directly above '{fn_name}()'"
                )

        code_part = strip_comment(raw)

        # Axis 1a: Variable assignment of 32-hex UUID
        for m in re.finditer(r"\b([a-zA-Z_][a-zA-Z0-9_]*)=[\"']?([0-9a-fA-F]{32})[\"']?(?![0-9a-fA-F-])", code_part):
            var_name, u_val = m.group(1), m.group(2).lower()
            if uuid_to_sym:
                if u_val not in uuid_to_sym:
                    violations.append(f"{rel_target}:{line_no}: Unknown 128-bit UUID '{u_val}' in '{var_name}' (not in sd-messages.h)")
                else:
                    actual_sym = uuid_to_sym[u_val]
                    var_tokens = [t for t in var_name.lower().split("_") if t and t not in stop_tokens]
                    sym_tokens = [t.lower() for t in actual_sym.split("_")[2:] if t]
                    if var_tokens and not any(vt in sym_tokens for vt in var_tokens):
                        expected_hint = ""
                        for s_name, s_uuid in sym_to_uuid.items():
                            s_toks = [t.lower() for t in s_name.split("_")[2:]]
                            if all(vt in s_toks for vt in var_tokens):
                                expected_hint = f"; expected {s_name}={s_uuid}"
                                break
                        violations.append(
                            f"{rel_target}:{line_no}: Semantic SD_MESSAGE mismatch: '{var_name}' uses '{u_val}' ({actual_sym}){expected_hint}"
                        )

        # Axis 1b: Direct MESSAGE_ID=<literal>
        for m in re.finditer(r"MESSAGE_ID=[\"']?([0-9a-fA-F]{32}|[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12})[\"']?", code_part):
            u_raw = m.group(1).lower().replace("-", "")
            if uuid_to_sym and u_raw not in uuid_to_sym:
                violations.append(f"{rel_target}:{line_no}: Unknown MESSAGE_ID literal '{m.group(1)}' (not in sd-messages.h)")

        # Axis 3: Rig-Bias checks
        for bias in rig_bias_literals:
            if bias in code_part:
                violations.append(f"{rel_target}:{line_no}: Forbidden rig-bias pattern '{bias}'")

        for m in hardcoded_home_re.finditer(code_part):
            if m.group(1) not in allowed_system_homes:
                violations.append(f"{rel_target}:{line_no}: Forbidden hardcoded home path '{m.group(0)}' (use $HOME or dynamic user resolution)")

        for m in re.finditer(r"(\S*)/boot/efi/EFI\b", code_part):
            prefix = m.group(1)
            if not any(tag in prefix for tag in ("$root", "${root", "SYS_HEALTH_ROOT", "$esp", "${esp", "$mnt", "${mnt", "$dir", "${dir")):
                violations.append(f"{rel_target}:{line_no}: Unrooted hardcoded '/boot/efi/EFI' path (must use $root or dynamic mount discovery)")

    # Axis 2: Multi-line Logical Statement Scan for Binary Pipe / Null-Byte Leaks
    logical_stmts = []
    buf = []
    start_ln = 1
    allow_stmt = False
    for line_no, raw in enumerate(raw_lines, 1):
        s = raw.rstrip("\r\n")
        if not buf:
            start_ln = line_no
            allow_stmt = False
        if "eos-lint:allow" in s:
            allow_stmt = True
        if s.lstrip().startswith("#"):
            continue
        if s.endswith("\\"):
            buf.append(s[:-1] + " ")
        else:
            buf.append(s)
            logical_stmts.append((start_ln, "".join(buf), allow_stmt))
            buf = []
    if buf:
        logical_stmts.append((start_ln, "".join(buf), allow_stmt))

    null_sanitize_re = re.compile(r"tr\s+-d\s+(?:['\"]\\0(?:00)?['\"]|\$'\\0')")
    for stmt_ln, stmt, is_allowed in logical_stmts:
        if is_allowed:
            continue
        code_stmt = strip_comment(stmt)
        if "$(" in code_stmt and re.search(r"\bjournalctl\b.*(?:-o\s+export|--output(?:=|\s+)export)\b", code_stmt):
            if not null_sanitize_re.search(code_stmt):
                violations.append(
                    f"{rel_target}:{stmt_ln}: Unsterilized 'journalctl -o export' inside command substitution (missing \"| tr -d '\\0'\")"
                )
        if "$(" in code_stmt and re.search(r"\bfind\b.*-print0\b", code_stmt):
            if not (re.search(r"\bxargs\b.*(?:-0|--null)\b", code_stmt) or null_sanitize_re.search(code_stmt)):
                violations.append(
                    f"{rel_target}:{stmt_ln}: Unsterilized 'find -print0' inside command substitution (missing xargs -0 or tr -d '\\0')"
                )

    # Axis 7: Remediation Code Coverage Guard for generate_summary_json() (PATCH-062 / PATCH-063)
    in_gen_summary = False
    gen_summary_codes = set()
    for raw in raw_lines:
        if "eos-lint:allow" in raw:
            continue
        stripped = raw.strip()
        if not in_gen_summary:
            if re.match(r"^generate_summary_json\s*\(\)\s*\{", stripped):
                in_gen_summary = True
            continue
        code_part = strip_comment(raw)
        for m_code in re.finditer(r'(?:code=|code:\s*|--arg\s+cd\s+)"([A-Z0-9_]+)"', code_part):
            gen_summary_codes.add(m_code.group(1))
        if re.match(r"^\}", raw):
            in_gen_summary = False

    if gen_summary_codes:
        ts_path = os.path.join(project_root, "dev-tools", "test-suite.sh")
        if not os.path.exists(ts_path):
            violations.append(
                f"{rel_target}: generate_summary_json() defines {len(gen_summary_codes)} remediation code(s), but dev-tools/test-suite.sh is missing"
            )
        else:
            try:
                with open(ts_path, "r", encoding="utf-8", errors="replace") as ts_fh:
                    ts_content = ts_fh.read()
                for rem_code in sorted(gen_summary_codes):
                    if not re.search(rf"\b{re.escape(rem_code)}\b", ts_content):
                        violations.append(
                            f"{rel_target}: Untested remediation code '{rem_code}' in generate_summary_json() (missing in dev-tools/test-suite.sh)"
                        )
            except OSError as e:
                violations.append(f"dev-tools/test-suite.sh: cannot read test suite ({e.strerror or e})")

# 3. Axis 4 (Version Sync) & Axis 5 (OPSEC Hygiene) on Project Root
ver_match = None
if os.path.exists(target_file):
    try:
        with open(target_file, "r", encoding="utf-8", errors="replace") as fh:
            m = re.search(r'^VERSION="([^"]+)"', fh.read(), re.M)
            if m:
                ver_match = m.group(1)
            else:
                violations.append(f"{rel_target}: missing VERSION=\"...\" declaration")
    except OSError:
        pass

changelog_path = os.path.join(project_root, "CHANGELOG.md")
if os.path.exists(changelog_path) and ver_match:
    try:
        with open(changelog_path, "r", encoding="utf-8", errors="replace") as fh:
            cm = re.search(r"^## \[([^\]]+)\]", fh.read(), re.M)
        if not cm or cm.group(1) != ver_match:
            violations.append(
                f"CHANGELOG.md: top release header '{cm.group(1) if cm else 'NONE'}' does not match {rel_target} VERSION '{ver_match}'"
            )
    except OSError as e:
        violations.append(f"CHANGELOG.md: read error ({e.strerror or e})")

readme_path = os.path.join(project_root, "README.md")
if os.path.exists(readme_path) and ver_match:
    try:
        with open(readme_path, "r", encoding="utf-8", errors="replace") as fh:
            rm = re.search(r"Version-([0-9]+\.[0-9]+(?:\.[0-9]+)?)-", fh.read())
        if not rm or rm.group(1) != ver_match:
            violations.append(
                f"README.md: badge version '{rm.group(1) if rm else 'NONE'}' does not match {rel_target} VERSION '{ver_match}'"
            )
    except OSError as e:
        violations.append(f"README.md: read error ({e.strerror or e})")

# Axis 5: OPSEC .gitignore & Git Index Hygiene
gitignore_path = os.path.join(project_root, ".gitignore")
required_gitignore_entries = [
    "AUDIT_MATRIX.md",
    "DEVELOPMENT_PROPOSALS.md",
    "pending-patches.md",
    "OBSERVED_ISSUES.md",
    "*_PLAN.md",
    "ROADMAP_STATUS.md",
    "dev-tools/*.json",
]
if not os.path.exists(gitignore_path):
    violations.append(".gitignore: missing in project root (OPSEC violation)")
else:
    try:
        with open(gitignore_path, "r", encoding="utf-8", errors="replace") as fh:
            gi_lines = {line.strip().lstrip("/") for line in fh if line.strip() and not line.strip().startswith("#")}
        for req in required_gitignore_entries:
            if req not in gi_lines:
                violations.append(f".gitignore: missing mandatory OPSEC exclusion '{req}'")
    except OSError as e:
        violations.append(f".gitignore: unreadable ({e.strerror or e})")

if os.path.isdir(os.path.join(project_root, ".git")):
    try:
        tracked_out = subprocess.check_output(["git", "ls-files"], cwd=project_root, text=True, errors="replace")
        forbidden_exact = {
            "AUDIT_MATRIX.md",
            "DEVELOPMENT_PROPOSALS.md",
            "pending-patches.md",
            "ROADMAP_STATUS.md",
            "OBSERVED_ISSUES.md",
            ".development-proposals.lock",
        }
        for item in tracked_out.splitlines():
            base = os.path.basename(item)
            if base in forbidden_exact or base.endswith("_PLAN.md") or (item.startswith("dev-tools/") and item.endswith(".json")):
                violations.append(f"Git tracking violation: '{item}' must not be tracked in git")
    except Exception:
        pass

if violations:
    first_viol = violations[0].replace("|", "_")
    if quiet:
        print(f"LINT_UNIVERSALISM: FAIL | {first_viol}")
    else:
        print("LINT_UNIVERSALISM: FAIL")
        for v in violations:
            print(f"  {v}")
    sys.exit(1)
else:
    if quiet:
        print("LINT_UNIVERSALISM: PASS")
    else:
        print("LINT_UNIVERSALISM: PASS | All systemd contracts, null-byte pipelines, universalism, version, and OPSEC checks passed.")
    sys.exit(0)
EOF
