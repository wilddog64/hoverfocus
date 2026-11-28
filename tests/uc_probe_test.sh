#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$REPO_ROOT"

echo "=== Running HoverFocus uc-probe test suite ==="

# (a) swiftc -typecheck tools/uc-probe.swift rc 0
echo "--- (a) swiftc typecheck ---"
swiftc -typecheck tools/uc-probe.swift
echo "[PASS] (a) swiftc -typecheck tools/uc-probe.swift exited 0"

# (b) Forbidden API grep check
echo "--- (b) Forbidden API scan ---"
check_forbidden_apis() {
    local target_file="$1"
    local forbidden=(
        "tapCreate"
        "CGEventPost"
        ".post("
        "postToPid"
        "AXUIElement"
        "FileManager"
        "write(to"
        "URLSession"
        "Network"
    )
    local found=0
    for pat in "${forbidden[@]}"; do
        if grep -F "$pat" "$target_file" > /dev/null 2>&1; then
            echo "  [FOUND] forbidden pattern: $pat in $target_file" >&2
            found=1
        fi
    done
    return "$found"
}

if ! check_forbidden_apis "tools/uc-probe.swift"; then
    echo "Check (b) failed: forbidden API found in tools/uc-probe.swift" >&2
    exit 1
fi
echo "[PASS] (b) No forbidden APIs found in tools/uc-probe.swift"

# Red control: copy script, add CGEventPost, verify check (b) fails, remove copy
echo "--- Red control test for check (b) ---"
tmp_copy=$(mktemp "${TMPDIR:-/tmp}/uc_probe_red_XXXXXX.swift")
trap 'rm -f "$tmp_copy"' EXIT
cp tools/uc-probe.swift "$tmp_copy"
echo "func triggerRed() { CGEventPost(.cghidEventTap, nil) }" >> "$tmp_copy"

if check_forbidden_apis "$tmp_copy" > /dev/null 2>&1; then
    echo "Red control failed: check (b) did NOT catch injected CGEventPost" >&2
    rm -f "$tmp_copy"
    exit 1
fi
rm -f "$tmp_copy"
trap - EXIT
echo "[PASS] Red control: check (b) successfully caught injected CGEventPost and failed"

# (c) 2 s run exits 0, header starts 'uc-probe v1', sample line has documented field count
echo "--- (c) 2 s run test ---"
out2=$(swift tools/uc-probe.swift --seconds 2 --interval-ms 100)
header=$(head -n 1 <<< "$out2")
echo "Header: $header"

if [[ ! "$header" =~ ^uc-probe\ v1 ]]; then
    echo "Check (c) failed: header line does not start with 'uc-probe v1'" >&2
    exit 1
fi

samples2=$(tail -n +2 <<< "$out2" | grep -v '^$' || true)
if [[ -z "$samples2" ]]; then
    echo "Check (c) failed: no sample lines output in 2 s run" >&2
    exit 1
fi

# Documented field count: 10 fields (tab-separated)
while IFS= read -r line; do
    nf=$(awk -F'\t' '{print NF}' <<< "$line")
    if [[ "$nf" -ne 10 ]]; then
        echo "Check (c) failed: sample line has $nf fields, expected 10: $line" >&2
        exit 1
    fi

    # Validate documented fields:
    # 6: display (id or none), 7: outer_edge (true/false), 8: idle_sec (num), 9: cursor_visible (true/false), 10: frontmost
    display=$(awk -F'\t' '{print $6}' <<< "$line")
    outer_edge=$(awk -F'\t' '{print $7}' <<< "$line")
    idle_sec=$(awk -F'\t' '{print $8}' <<< "$line")
    cursor_vis=$(awk -F'\t' '{print $9}' <<< "$line")
    frontmost=$(awk -F'\t' '{print $10}' <<< "$line")

    if [[ ! "$display" =~ ^[0-9]+$ && "$display" != "none" ]]; then
        echo "Check (c) failed: invalid display value '$display'" >&2
        exit 1
    fi
    if [[ "$outer_edge" != "true" && "$outer_edge" != "false" ]]; then
        echo "Check (c) failed: invalid outer_edge value '$outer_edge'" >&2
        exit 1
    fi
    if [[ ! "$idle_sec" =~ ^[0-9]+(\.[0-9]+)?$ ]]; then
        echo "Check (c) failed: invalid idle_sec value '$idle_sec'" >&2
        exit 1
    fi
    if [[ "$cursor_vis" != "true" && "$cursor_vis" != "false" ]]; then
        echo "Check (c) failed: invalid cursor_visible value '$cursor_vis'" >&2
        exit 1
    fi
    if [[ -z "$frontmost" ]]; then
        echo "Check (c) failed: empty frontmost bundle id" >&2
        exit 1
    fi
done <<< "$samples2"
echo "[PASS] (c) 2 s run produced valid header ('$header') and 10-field sample lines"

# (d) 12 s run prints at most 4 sample lines
echo "--- (d) 12 s run change-only throttling test ---"
out12=$(swift tools/uc-probe.swift --seconds 12 --interval-ms 100)
count12=$(tail -n +2 <<< "$out12" | grep -c -v '^$' | tr -d ' ')
echo "12 s sample line count: $count12"
if [[ "$count12" -gt 4 ]]; then
    echo "Check (d) failed: 12 s run output $count12 sample lines (> 4)" >&2
    exit 1
fi
echo "[PASS] (d) 12 s run output $count12 sample lines (<= 4)"

# (e) git diff --quiet -- Package.swift Sources Makefile packaging
echo "--- (e) app integrity check ---"
if ! git diff --quiet -- Package.swift Sources Makefile packaging; then
    echo "Check (e) failed: changes detected in app paths" >&2
    exit 1
fi
echo "[PASS] (e) Positive control: app targets untouched"

echo "=== All checks PASSED ==="
