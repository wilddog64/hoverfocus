#!/usr/bin/env bash
set -euo pipefail
unset CODESIGN_IDENTITY SIGNING_NAME

# Create scratch root
root=$(mktemp -d)
snapshot_file=$(mktemp)
current_file=$(mktemp)
trap 'rm -rf "$root" "$snapshot_file" "$current_file"' EXIT

touch "$root/HF_TEST_ROOT"
mkdir -p "$root/home" "$root/bin" "$root/stubs"
export HOME="$root/home"
APPDIR="$root/home/Applications"
AGENTDIR="$root/home/Library/LaunchAgents"
mkdir -p "$APPDIR" "$AGENTDIR"

CODESIGN="$root/stubs/codesign"
OPENSSL="$root/stubs/openssl"
PGREP="$root/stubs/pgrep"
KILL="$root/stubs/kill"
export CODESIGN OPENSSL PGREP KILL
[[ "$PGREP" == "$root/"* && "$KILL" == "$root/"* ]] || { echo "PGREP/KILL stubs are not under root" >&2; exit 1; }

cat << 'EOF' > "$PGREP"
#!/usr/bin/env bash
# Capture: m4-air, macOS 26.5.2, 2026-11-29; pgrep -x -U <uid> hoverfocus lists app pids.
root="__ROOT__"
[ -f "$root/HF_TEST_ROOT" ] || exit 97
{ printf 'pgrep'; printf ' %s' "$@"; printf '\n'; } >> "$root/stubs/pgrep.log"
{ printf 'pgrep'; printf ' %s' "$@"; printf '\n'; } >> "$root/stubs/order.log"
if [ -f "$root/stubs/pgrep_pids" ] && [ -s "$root/stubs/pgrep_pids" ]; then cat "$root/stubs/pgrep_pids"; exit 0; fi
if [ -f "$root/stubs/pgrep.rc" ]; then exit "$(cat "$root/stubs/pgrep.rc")"; fi
exit 1
EOF
cat << 'EOF' > "$KILL"
#!/usr/bin/env bash
root="__ROOT__"
[ -f "$root/HF_TEST_ROOT" ] || exit 97
{ printf 'kill'; printf ' %s' "$@"; printf '\n'; } >> "$root/stubs/kill.log"
{ printf 'kill'; printf ' %s' "$@"; printf '\n'; } >> "$root/stubs/order.log"
mode="${1:-}"; pid="${2:-}"
[ -n "$pid" ] || exit 97
[ -f "$root/stubs/agent_pid" ] && [ "$(cat "$root/stubs/agent_pid")" = "$pid" ] && exit 97
[ -f "$root/stubs/pgrep_pids" ] && grep -Fxq "$pid" "$root/stubs/pgrep_pids" || exit 97
case "$mode" in
  -0) [ -f "$root/stubs/alive_$pid" ] ;;
  -TERM) [ -f "$root/stubs/term_ignored_$pid" ] || rm -f "$root/stubs/alive_$pid"; exit 0 ;;
  *) exit 97 ;;
esac
EOF
sed -i '' "s|__ROOT__|$root|g" "$PGREP" "$KILL"
chmod +x "$PGREP" "$KILL"

# Stub launchctl in $root/bin
# m4-air, macOS 26.5.2, 2026-11-23: print of a missing service rc 113; managername over SSH prints Background
cat << 'EOF' > "$root/bin/launchctl"
#!/usr/bin/env bash
# m4-air, macOS 26.5.2, 2026-11-23: print of a missing service rc 113; managername over SSH prints Background
root="__ROOT__"
if [ ! -f "$root/HF_TEST_ROOT" ]; then
    exit 97
fi
echo "$@" >> "$root/launchctl.log"
echo "launchctl $@" >> "$root/stubs/order.log"

cmd="${1:-}"
case "$cmd" in
    managername)
        if [ -f "$root/managername" ]; then
            cat "$root/managername"
        else
            echo "Aqua"
        fi
        exit 0
        ;;
    print)
        loaded=0
        if [ -f "$root/print_loaded" ]; then
            loaded=$(cat "$root/print_loaded")
        fi
        if [ "$loaded" -gt 0 ]; then
            echo $((loaded - 1)) > "$root/print_loaded"
            if [ -f "$root/stubs/agent_pid" ]; then printf '\tstate = running\n\t\tstate = active\n\t\tpid = 4000099\n\tpid = %s\n' "$(cat "$root/stubs/agent_pid")"; fi
            exit 0
        else
            exit 113
        fi
        ;;
    kickstart)
        if [ -f "$root/kickstart.fail" ]; then
            exit 1
        fi
        exit 0
        ;;
    *)
        exit 0
        ;;
esac
EOF
sed -i '' "s|__ROOT__|$root|g" "$root/bin/launchctl"
chmod +x "$root/bin/launchctl"
LAUNCHCTL="$root/bin/launchctl"

# Stub sudo in $root/bin (first on PATH)
cat << 'EOF' > "$root/bin/sudo"
#!/usr/bin/env bash
root="__ROOT__"
if [ ! -f "$root/HF_TEST_ROOT" ]; then
    exit 97
fi
echo "$@" >> "$root/sudo.log"
exit 97
EOF
sed -i '' "s|__ROOT__|$root|g" "$root/bin/sudo"
chmod +x "$root/bin/sudo"

# Stub security in $root/bin (on PATH)
cat << 'EOF' > "$root/bin/security"
#!/usr/bin/env bash
root="__ROOT__"
if [ ! -f "$root/HF_TEST_ROOT" ]; then
    exit 97
fi

redact_next=0
for arg in "$@"; do
    if [ "$redact_next" -eq 1 ]; then
        if [ -z "$arg" ]; then
            echo "security stub: empty password after -P" >&2
            exit 1
        fi
        echo "<redacted>" >> "$root/security.log"
        redact_next=0
    else
        echo "<$arg>" >> "$root/security.log"
        if [ "$arg" = "-P" ]; then
            redact_next=1
        fi
    fi
done

cmd="${1:-}"
case "$cmd" in
    find-certificate)
        if [ -f "$root/security.state" ] && [ "$(cat "$root/security.state")" != "absent" ]; then
            exit 0
        else
            exit 1
        fi
        ;;
    find-identity)
        has_v=0
        for a in "$@"; do
            if [ "$a" = "-v" ]; then
                has_v=1
            fi
        done
        if [ "$has_v" -eq 1 ]; then
            exit 0
        fi
        if [ -f "$root/security.find-identity-rc" ]; then
            exit "$(cat "$root/security.find-identity-rc")"
        fi
        if [ -f "$root/security.state" ] && [ "$(cat "$root/security.state")" = "present" ]; then
            echo '  1) 1234567890abcdef1234567890abcdef12345678 "HoverFocus Local Signing" (CSSMERR_TP_NOT_TRUSTED)'
        fi
        exit 0
        ;;
    import)
        if [ ! -f "$root/security.import-noop" ]; then
            echo "present" > "$root/security.state"
        fi
        exit 0
        ;;
    *)
        exit 0
        ;;
esac
EOF
sed -i '' "s|__ROOT__|$root|g" "$root/bin/security"
chmod +x "$root/bin/security"

# Stub codesign in $root/stubs (not on PATH)
cat << 'EOF' > "$root/stubs/codesign"
#!/usr/bin/env bash
root="__ROOT__"
if [ ! -f "$root/HF_TEST_ROOT" ]; then
    exit 97
fi
for arg in "$@"; do
    echo "<$arg>" >> "$root/codesign.log"
done
if [ "${1:-}" = "-dvv" ]; then
    if [ -f "$root/codesign.authority" ]; then
        {
            echo "Identifier=com.wilddog64.hoverfocus"
            echo "Signature size=1689"
            echo "Authority=$(cat "$root/codesign.authority")"
            echo "TeamIdentifier=not set"
        } >&2
    else
        {
            echo "Signature=adhoc"
            echo "TeamIdentifier=not set"
        } >&2
    fi
    exit 0
fi
sign_value=""
want_sign_value=0
for arg in "$@"; do
    if [ "$want_sign_value" -eq 1 ]; then
        sign_value="$arg"
        want_sign_value=0
    elif [ "$arg" = "--sign" ]; then
        want_sign_value=1
    fi
done
if [ -f "$root/codesign.fail-any" ] || { [ -f "$root/codesign.fail" ] && [ "$sign_value" != "-" ]; }; then
    exit 1
fi
exit 0
EOF
sed -i '' "s|__ROOT__|$root|g" "$root/stubs/codesign"
chmod +x "$root/stubs/codesign"

# Stub openssl in $root/stubs (not on PATH)
cat << 'EOF' > "$root/stubs/openssl"
#!/usr/bin/env bash
root="__ROOT__"
if [ ! -f "$root/HF_TEST_ROOT" ]; then
    exit 97
fi
for arg in "$@"; do
    echo "<$arg>" >> "$root/openssl.log"
done

cmd="${1:-}"
case "$cmd" in
    rand)
        echo "STUB_P12_SECRET"
        exit 0
        ;;
    req)
        config_file=""
        keyout_file=""
        out_file=""
        prev=""
        for a in "$@"; do
            if [ "$prev" = "-config" ]; then
                config_file="$a"
            elif [ "$prev" = "-keyout" ]; then
                keyout_file="$a"
            elif [ "$prev" = "-out" ]; then
                out_file="$a"
            fi
            prev="$a"
        done
        if [ -n "$config_file" ] && [ -f "$config_file" ]; then
            cp "$config_file" "$root/req.cnf.seen"
            cfg_dir=$(dirname "$config_file")
            if /usr/bin/stat -f "%Lp" "$cfg_dir" >/dev/null 2>&1; then
                /usr/bin/stat -f "%Lp" "$cfg_dir" > "$root/req_dir_mode"
            else
                stat -c "%a" "$cfg_dir" > "$root/req_dir_mode"
            fi
        fi
        if [ -n "$keyout_file" ]; then
            touch "$keyout_file"
        fi
        if [ -n "$out_file" ]; then
            touch "$out_file"
        fi
        exit 0
        ;;
    pkcs12)
        out_file=""
        prev=""
        for a in "$@"; do
            if [ "$prev" = "-out" ]; then
                out_file="$a"
            fi
            prev="$a"
        done
        if [ -n "$out_file" ]; then
            touch "$out_file"
        fi
        exit 0
        ;;
    *)
        exit 0
        ;;
esac
EOF
sed -i '' "s|__ROOT__|$root|g" "$root/stubs/openssl"
chmod +x "$root/stubs/openssl"

export PATH="$root/bin:$PATH"

# Assert HOME is under $root
[[ "$HOME" == "$root"* ]] || { echo "HOME is not under root" >&2; exit 1; }

assert_no_sudo() {
    if [ -f "$root/sudo.log" ] && [ -s "$root/sudo.log" ]; then
        echo "Unexpected sudo call logged: $(< "$root/sudo.log")" >&2
        exit 1
    fi
}

reset_scratch() {
    rm -rf "${root:?}/home" "$root/launchctl.log" "$root/sudo.log" \
           "$root/security.log" "$root/codesign.log" "$root/openssl.log" \
           "$root/security.state" "$root/security.import-noop" \
           "$root/codesign.authority" "$root/security.find-identity-rc" \
           "$root/req.cnf.seen" "$root/req_dir_mode" \
           "$root/codesign.fail" "$root/codesign.fail-any" "$root/kickstart.fail" \
           "$root/stubs/pgrep_pids" "$root/stubs/pgrep.rc" "$root/stubs/agent_pid" \
           "$root/stubs/pgrep.log" "$root/stubs/kill.log" "$root/stubs/order.log"
    rm -f "$root/stubs/alive_"* "$root/stubs/term_ignored_"*
    mkdir -p "$root/home"
    export HOME="$root/home"
    APPDIR="$root/home/Applications"
    AGENTDIR="$root/home/Library/LaunchAgents"
    mkdir -p "$APPDIR" "$AGENTDIR"
    echo "Aqua" > "$root/managername"
    echo "0" > "$root/print_loaded"
}

uid=$(id -u)
if grep -n 'kill ' Makefile | grep -v '"$$KILL"'; then echo "Bare kill in Makefile" >&2; exit 1; fi
if grep -n 'pgrep' Makefile | grep -v -e '"$$PGREP"' -e 'PGREP ?=' -e 'echo "'; then echo "Bare pgrep in Makefile" >&2; exit 1; fi
expected_bootout="bootout gui/$uid/com.wilddog64.hoverfocus"
expected_print="print gui/$uid/com.wilddog64.hoverfocus"
expected_bootstrap="bootstrap gui/$uid $AGENTDIR/com.wilddog64.hoverfocus.plist"

# ==============================================================================
# F4 cases: implicit identity lookup and installed signature protection
# ==============================================================================
# T2 allow: first install with no matching identity still signs ad-hoc.
reset_scratch
make bundle APPDIR="$APPDIR" CODESIGN="$CODESIGN" OPENSSL="$OPENSSL"
grep -Fq '<->' "$root/codesign.log"
echo "T2 allow: PASS"

# T3 allow: an installed ad-hoc app does not prevent another ad-hoc build.
reset_scratch
mkdir -p "$APPDIR/HoverFocus.app"
make bundle APPDIR="$APPDIR" CODESIGN="$CODESIGN" OPENSSL="$OPENSSL"
grep -Fq '<->' "$root/codesign.log"
echo "T3 allow: PASS"

# T4 explicit ad-hoc override skips identity lookup and signature inspection.
reset_scratch
mkdir -p "$APPDIR/HoverFocus.app"
echo "HoverFocus Local Signing" > "$root/codesign.authority"
make bundle APPDIR="$APPDIR" CODESIGN_IDENTITY=- CODESIGN="$CODESIGN" OPENSSL="$OPENSSL"
grep -Fq '<->' "$root/codesign.log"
if { [ -f "$root/security.log" ] && grep -Fq '<find-identity>' "$root/security.log"; } || \
   { [ -f "$root/codesign.log" ] && grep -Fq '<-dvv>' "$root/codesign.log"; }; then
    echo "T4 explicit: unexpected identity lookup/signature inspection" >&2; exit 1
fi
echo "T4 explicit: PASS"

# T1 refuse: preserve the installed bundle and agent when identity is missing.
if [ "${HF_SKIP_T1:-0}" != "1" ]; then
    reset_scratch
    mkdir -p "$APPDIR/HoverFocus.app" "$AGENTDIR"
    echo "HoverFocus Local Signing" > "$root/codesign.authority"
    echo "installed app marker" > "$APPDIR/HoverFocus.app/marker"
    echo "existing agent plist" > "$AGENTDIR/com.wilddog64.hoverfocus.plist"
    cp "$APPDIR/HoverFocus.app/marker" "$root/marker.before"
    cp "$AGENTDIR/com.wilddog64.hoverfocus.plist" "$root/plist.before"
    t1_err=$(mktemp)
    rc=0
    make install APPDIR="$APPDIR" AGENTDIR="$AGENTDIR" LAUNCHCTL="$LAUNCHCTL" CODESIGN="$CODESIGN" OPENSSL="$OPENSSL" >"$root/t1.out" 2>"$t1_err" || rc=$?
    [ "$rc" -ne 0 ] || { echo "T1 refuse: make install unexpectedly succeeded" >&2; exit 1; }
    grep -Fq "refusing to build ad-hoc" "$t1_err"
    if grep -Fq '<--sign>' "$root/codesign.log"; then echo "T1 refuse: codesign --sign was called" >&2; exit 1; fi
    cmp -s "$root/marker.before" "$APPDIR/HoverFocus.app/marker"
    cmp -s "$root/plist.before" "$AGENTDIR/com.wilddog64.hoverfocus.plist"
    [ ! -s "$root/launchctl.log" ]
    [ ! -e build/.codesign-identity ]
    rm -f "$t1_err"
    echo "T1 refuse: PASS"
fi

# T5 lookup error: fail closed before signing.
reset_scratch
echo 2 > "$root/security.find-identity-rc"
t5_err=$(mktemp)
rc=0
make bundle APPDIR="$APPDIR" CODESIGN="$CODESIGN" OPENSSL="$OPENSSL" >"$root/t5.out" 2>"$t5_err" || rc=$?
[ "$rc" -ne 0 ] || { echo "T5 lookup error: make bundle unexpectedly succeeded" >&2; exit 1; }
grep -Fq "could not list signing identities (security exit 2)" "$t5_err"
if [ -f "$root/codesign.log" ] && grep -Fq '<--sign>' "$root/codesign.log"; then echo "T5 lookup error: codesign --sign was called" >&2; exit 1; fi
rm -f "$t5_err"
echo "T5 lookup error: PASS"


# ==============================================================================
# Case 1: Default path (v0.0.1 checks + plutil extracts + log order checks)
# ==============================================================================
reset_scratch

# Snapshot path list under $root (excluding stub logs, states and $root/stubs)
find "$root" ! -name "launchctl.log" ! -name "sudo.log" ! -name "security.log" ! -name "codesign.log" ! -name "openssl.log" ! -name "security.state" ! -name "security.import-noop" ! -name "codesign.authority" ! -name "security.find-identity-rc" ! -name "req.cnf.seen" ! -name "req_dir_mode" ! -name "codesign.fail" ! -name "codesign.fail-any" ! -name "kickstart.fail" ! -path "$root/stubs" ! -path "$root/stubs/*" | sort > "$snapshot_file"

# Run make install twice
make install APPDIR="$APPDIR" AGENTDIR="$AGENTDIR" LAUNCHCTL="$LAUNCHCTL" HOME="$HOME" CODESIGN="$CODESIGN" OPENSSL="$OPENSSL"
make install APPDIR="$APPDIR" AGENTDIR="$AGENTDIR" LAUNCHCTL="$LAUNCHCTL" HOME="$HOME" CODESIGN="$CODESIGN" OPENSSL="$OPENSSL"

# Check bundle and plist exist after install
[ -d "$APPDIR/HoverFocus.app" ] || { echo "Bundle missing after install" >&2; exit 1; }
[ -f "$AGENTDIR/com.wilddog64.hoverfocus.plist" ] || { echo "Plist missing after install" >&2; exit 1; }

# Check plist has LimitLoadToSessionType Aqua
session_type=$(plutil -extract LimitLoadToSessionType raw "$AGENTDIR/com.wilddog64.hoverfocus.plist")
if [ "$session_type" != "Aqua" ]; then
    echo "LimitLoadToSessionType is not Aqua: $session_type" >&2
    exit 1
fi

# Check ProgramArguments count and exact binary path
plutil -lint "$AGENTDIR/com.wilddog64.hoverfocus.plist"
[ "$(plutil -extract ProgramArguments raw "$AGENTDIR/com.wilddog64.hoverfocus.plist")" = "1" ]
[ "$(plutil -extract ProgramArguments.0 raw "$AGENTDIR/com.wilddog64.hoverfocus.plist")" = "$APPDIR/HoverFocus.app/Contents/MacOS/hoverfocus" ]
[ "$(grep -c __PROGRAM__ "$AGENTDIR/com.wilddog64.hoverfocus.plist")" -eq 0 ]

# Check log holds bootout/print/bootstrap before each subsequent operation
filtered_log=$(grep -v '^managername' "$root/launchctl.log")
line1=$(echo "$filtered_log" | sed -n '1p')
line2=$(echo "$filtered_log" | sed -n '2p')
line3=$(echo "$filtered_log" | sed -n '3p')
line4=$(echo "$filtered_log" | sed -n '4p')
line5=$(echo "$filtered_log" | sed -n '5p')
line6=$(echo "$filtered_log" | sed -n '6p')
line7=$(echo "$filtered_log" | sed -n '7p')

if [ "$line1" != "$expected_bootout" ] || [ "$line2" != "$expected_print" ] || [ "$line3" != "$expected_bootstrap" ] || \
   [ "$line4" != "$expected_bootout" ] || [ "$line5" != "$expected_print" ] || [ "$line6" != "$expected_bootstrap" ] || \
   [ -n "$line7" ]; then
    echo "Unexpected launchctl log before uninstall: $(< "$root/launchctl.log")" >&2
    exit 1
fi

assert_no_sudo

# Run make uninstall
make uninstall APPDIR="$APPDIR" AGENTDIR="$AGENTDIR" LAUNCHCTL="$LAUNCHCTL" HOME="$HOME" CODESIGN="$CODESIGN" OPENSSL="$OPENSSL"

# Check log has bootout for uninstall
filtered_log=$(grep -v '^managername' "$root/launchctl.log")
line7=$(echo "$filtered_log" | sed -n '7p')
line8=$(echo "$filtered_log" | sed -n '8p')
if [ "$line7" != "$expected_bootout" ] || [ -n "$line8" ]; then
    echo "Uninstall did not log expected bootout: $(< "$root/launchctl.log")" >&2
    exit 1
fi

# Check bundle and plist are gone
[ ! -e "$APPDIR/HoverFocus.app" ] || { echo "Bundle still exists after uninstall" >&2; exit 1; }
[ ! -e "$AGENTDIR/com.wilddog64.hoverfocus.plist" ] || { echo "Plist still exists after uninstall" >&2; exit 1; }

# Path list equals the snapshot
find "$root" ! -name "launchctl.log" ! -name "sudo.log" ! -name "security.log" ! -name "codesign.log" ! -name "openssl.log" ! -name "security.state" ! -name "security.import-noop" ! -name "codesign.authority" ! -name "security.find-identity-rc" ! -name "req.cnf.seen" ! -name "req_dir_mode" ! -name "codesign.fail" ! -name "codesign.fail-any" ! -name "kickstart.fail" ! -path "$root/stubs" ! -path "$root/stubs/*" | sort > "$current_file"
if ! cmp -s "$snapshot_file" "$current_file"; then
    echo "Path list differs from snapshot after uninstall:" >&2
    diff "$snapshot_file" "$current_file" >&2 || true
    exit 1
fi

assert_no_sudo
echo "case 1: PASS"

# ==============================================================================
# Case 2: wait (print_loaded=3 -> 1 bootout, 4 prints, 1 bootstrap)
# ==============================================================================
reset_scratch
echo "3" > "$root/print_loaded"

make install APPDIR="$APPDIR" AGENTDIR="$AGENTDIR" LAUNCHCTL="$LAUNCHCTL" HOME="$HOME" CODESIGN="$CODESIGN" OPENSSL="$OPENSSL"
assert_no_sudo

wait_log=$(grep -v '^managername' "$root/launchctl.log")
w_line1=$(echo "$wait_log" | sed -n '1p')
w_line2=$(echo "$wait_log" | sed -n '2p')
w_line3=$(echo "$wait_log" | sed -n '3p')
w_line4=$(echo "$wait_log" | sed -n '4p')
w_line5=$(echo "$wait_log" | sed -n '5p')
w_line6=$(echo "$wait_log" | sed -n '6p')
w_line7=$(echo "$wait_log" | sed -n '7p')

if [ "$w_line1" != "$expected_bootout" ] || \
   [ "$w_line2" != "$expected_print" ] || \
   [ "$w_line3" != "$expected_print" ] || \
   [ "$w_line4" != "$expected_print" ] || \
   [ "$w_line5" != "$expected_print" ] || \
   [ "$w_line6" != "$expected_bootstrap" ] || \
   [ -n "$w_line7" ]; then
    echo "Wait case unexpected launchctl log: $(< "$root/launchctl.log")" >&2
    exit 1
fi
echo "case 2: PASS"

# ==============================================================================
# Case 3: timeout (print_loaded=1000, BOOTOUT_WAIT_TRIES=3 -> fail, no bootstrap)
# ==============================================================================
reset_scratch
echo "1000" > "$root/print_loaded"
timeout_err=$(mktemp)

if make install APPDIR="$APPDIR" AGENTDIR="$AGENTDIR" LAUNCHCTL="$LAUNCHCTL" HOME="$HOME" BOOTOUT_WAIT_TRIES=3 CODESIGN="$CODESIGN" OPENSSL="$OPENSSL" 2>"$timeout_err"; then
    echo "make install unexpectedly succeeded during timeout test" >&2
    rm -f "$timeout_err"
    exit 1
fi
if ! grep -q "still loaded" "$timeout_err"; then
    echo "Expected 'still loaded' in stderr: $(< "$timeout_err")" >&2
    rm -f "$timeout_err"
    exit 1
fi
rm -f "$timeout_err"

if grep -q "^bootstrap" "$root/launchctl.log"; then
    echo "Unexpected bootstrap in launchctl.log after timeout" >&2
    exit 1
fi
assert_no_sudo
echo "case 3: PASS"

# ==============================================================================
# Case 4: SSH session (managername=Background)
# ==============================================================================
reset_scratch
echo "Background" > "$root/managername"
find "$root" ! -name "launchctl.log" ! -name "sudo.log" ! -name "security.log" ! -name "codesign.log" ! -name "openssl.log" ! -name "security.state" ! -name "security.import-noop" ! -name "codesign.authority" ! -name "security.find-identity-rc" ! -name "req.cnf.seen" ! -name "req_dir_mode" ! -name "codesign.fail" ! -name "codesign.fail-any" ! -name "kickstart.fail" ! -path "$root/stubs" ! -path "$root/stubs/*" | sort > "$snapshot_file"

ssh_err=$(mktemp)
make install APPDIR="$APPDIR" AGENTDIR="$AGENTDIR" LAUNCHCTL="$LAUNCHCTL" HOME="$HOME" CODESIGN="$CODESIGN" OPENSSL="$OPENSSL" 2>"$ssh_err"

[ -d "$APPDIR/HoverFocus.app" ] || { echo "Bundle missing after SSH install" >&2; exit 1; }
[ -f "$AGENTDIR/com.wilddog64.hoverfocus.plist" ] || { echo "Plist missing after SSH install" >&2; exit 1; }

if grep -q "^bootout" "$root/launchctl.log" 2>/dev/null || grep -q "^bootstrap" "$root/launchctl.log" 2>/dev/null; then
    echo "Unexpected bootout or bootstrap in launchctl.log during SSH install" >&2
    exit 1
fi
if grep -q "^kickstart" "$root/launchctl.log" 2>/dev/null; then
    echo "Unexpected kickstart for unloaded agent" >&2
    exit 1
fi

expected_ssh_bootstrap="sudo launchctl asuser $uid launchctl bootstrap gui/$uid '$AGENTDIR/com.wilddog64.hoverfocus.plist'"
if ! grep -Fq "$expected_ssh_bootstrap" "$ssh_err"; then
    echo "Expected asuser bootstrap line in stderr: $(< "$ssh_err")" >&2
    rm -f "$ssh_err"
    exit 1
fi
rm -f "$ssh_err"
assert_no_sudo

ssh_uninst_err=$(mktemp)
make uninstall APPDIR="$APPDIR" AGENTDIR="$AGENTDIR" LAUNCHCTL="$LAUNCHCTL" HOME="$HOME" CODESIGN="$CODESIGN" OPENSSL="$OPENSSL" 2>"$ssh_uninst_err"

[ ! -e "$APPDIR/HoverFocus.app" ] || { echo "Bundle still exists after SSH uninstall" >&2; exit 1; }
[ ! -e "$AGENTDIR/com.wilddog64.hoverfocus.plist" ] || { echo "Plist still exists after SSH uninstall" >&2; exit 1; }

if grep -q "^bootout" "$root/launchctl.log" 2>/dev/null; then
    echo "Unexpected bootout in launchctl.log during SSH uninstall" >&2
    exit 1
fi

expected_ssh_bootout="sudo launchctl asuser $uid launchctl bootout gui/$uid/com.wilddog64.hoverfocus"
if ! grep -Fq "$expected_ssh_bootout" "$ssh_uninst_err"; then
    echo "Expected asuser bootout line in stderr: $(< "$ssh_uninst_err")" >&2
    rm -f "$ssh_uninst_err"
    exit 1
fi
rm -f "$ssh_uninst_err"
assert_no_sudo
echo "case 4: PASS"

# ==============================================================================
# Case 5: odd path (APPDIR with space, &, |, <, >, ')
# ==============================================================================
reset_scratch
odd_appdir="$root/home/Apps & Co|x <y> 'z'"
mkdir -p "$odd_appdir"
find "$root" ! -name "launchctl.log" ! -name "sudo.log" ! -name "security.log" ! -name "codesign.log" ! -name "openssl.log" ! -name "security.state" ! -name "security.import-noop" ! -name "codesign.authority" ! -name "security.find-identity-rc" ! -name "req.cnf.seen" ! -name "req_dir_mode" ! -name "codesign.fail" ! -name "codesign.fail-any" ! -name "kickstart.fail" ! -path "$root/stubs" ! -path "$root/stubs/*" | sort > "$snapshot_file"

make install APPDIR="$odd_appdir" AGENTDIR="$AGENTDIR" LAUNCHCTL="$LAUNCHCTL" HOME="$HOME" CODESIGN="$CODESIGN" OPENSSL="$OPENSSL"
plutil -lint "$AGENTDIR/com.wilddog64.hoverfocus.plist"
[ "$(plutil -extract ProgramArguments raw "$AGENTDIR/com.wilddog64.hoverfocus.plist")" = "1" ]
[ "$(plutil -extract ProgramArguments.0 raw "$AGENTDIR/com.wilddog64.hoverfocus.plist")" = "$odd_appdir/HoverFocus.app/Contents/MacOS/hoverfocus" ]
[ "$(grep -c __PROGRAM__ "$AGENTDIR/com.wilddog64.hoverfocus.plist")" -eq 0 ]
[ -d "$odd_appdir/HoverFocus.app" ] || { echo "Bundle missing after odd path install" >&2; exit 1; }
assert_no_sudo

make uninstall APPDIR="$odd_appdir" AGENTDIR="$AGENTDIR" LAUNCHCTL="$LAUNCHCTL" HOME="$HOME" CODESIGN="$CODESIGN" OPENSSL="$OPENSSL"
[ ! -e "$odd_appdir/HoverFocus.app" ] || { echo "Bundle still exists after odd path uninstall" >&2; exit 1; }
[ ! -e "$AGENTDIR/com.wilddog64.hoverfocus.plist" ] || { echo "Plist still exists after odd path uninstall" >&2; exit 1; }
assert_no_sudo

find "$root" ! -name "launchctl.log" ! -name "sudo.log" ! -name "security.log" ! -name "codesign.log" ! -name "openssl.log" ! -name "security.state" ! -name "security.import-noop" ! -name "codesign.authority" ! -name "security.find-identity-rc" ! -name "req.cnf.seen" ! -name "req_dir_mode" ! -name "codesign.fail" ! -name "codesign.fail-any" ! -name "kickstart.fail" ! -path "$root/stubs" ! -path "$root/stubs/*" | sort > "$current_file"
if ! cmp -s "$snapshot_file" "$current_file"; then
    echo "Path list differs from snapshot after odd path uninstall:" >&2
    diff "$snapshot_file" "$current_file" >&2 || true
    exit 1
fi
echo "case 5: PASS"

# ==============================================================================
# Case 6: hint (CODESIGN_IDENTITY=-)
# ==============================================================================
reset_scratch
hint_out=$(mktemp)
make install APPDIR="$APPDIR" AGENTDIR="$AGENTDIR" LAUNCHCTL="$LAUNCHCTL" HOME="$HOME" CODESIGN_IDENTITY="-" CODESIGN="$CODESIGN" OPENSSL="$OPENSSL" >"$hint_out"
if ! grep -Fq "tccutil reset Accessibility com.wilddog64.hoverfocus" "$hint_out"; then
    echo "Expected hint in install output: $(< "$hint_out")" >&2
    rm -f "$hint_out"
    exit 1
fi
rm -f "$hint_out"
assert_no_sudo
echo "case 6: PASS"

# ==============================================================================
# Regression checks from v0.0.1
# ==============================================================================
# make install APPDIR= exits non-zero and changes nothing
reset_scratch
snapshot_before=$(find "$root" ! -name "launchctl.log" ! -name "sudo.log" ! -name "security.log" ! -name "codesign.log" ! -name "openssl.log" ! -name "security.state" ! -name "security.import-noop" ! -name "codesign.authority" ! -name "security.find-identity-rc" ! -name "req.cnf.seen" ! -name "req_dir_mode" ! -name "codesign.fail" ! -name "codesign.fail-any" ! -name "kickstart.fail" ! -path "$root/stubs" ! -path "$root/stubs/*" | sort)
refusal_err=$(mktemp)
if make install APPDIR="" AGENTDIR="$AGENTDIR" LAUNCHCTL="$LAUNCHCTL" HOME="$HOME" CODESIGN="$CODESIGN" OPENSSL="$OPENSSL" 2>"$refusal_err"; then
    echo "make install APPDIR= unexpectedly succeeded" >&2
    rm -f "$refusal_err"
    exit 1
fi
if ! grep -q "APPDIR and AGENTDIR must not be empty" "$refusal_err"; then
    echo "make install APPDIR= failed without refusal guard: $(< "$refusal_err")" >&2
    rm -f "$refusal_err"
    exit 1
fi
rm -f "$refusal_err"
snapshot_after=$(find "$root" ! -name "launchctl.log" ! -name "sudo.log" ! -name "security.log" ! -name "codesign.log" ! -name "openssl.log" ! -name "security.state" ! -name "security.import-noop" ! -name "codesign.authority" ! -name "security.find-identity-rc" ! -name "req.cnf.seen" ! -name "req_dir_mode" ! -name "codesign.fail" ! -name "codesign.fail-any" ! -name "kickstart.fail" ! -path "$root/stubs" ! -path "$root/stubs/*" | sort)
if [ "$snapshot_before" != "$snapshot_after" ]; then
    echo "make install APPDIR= changed paths" >&2
    exit 1
fi

# Check Info.plist keys
info_plist="build/HoverFocus.app/Contents/Info.plist"
[ "$(plutil -extract CFBundleIdentifier raw "$info_plist")" = "com.wilddog64.hoverfocus" ]
[ "$(plutil -extract CFBundleExecutable raw "$info_plist")" = "hoverfocus" ]
[ "$(plutil -extract CFBundleIconFile raw "$info_plist")" = "AppIcon" ]
[ "$(plutil -extract LSUIElement raw "$info_plist")" = "true" ] || [ "$(plutil -extract LSUIElement raw "$info_plist")" = "1" ]
[ "$(plutil -extract CFBundleShortVersionString raw "$info_plist")" = "0.1.0" ]
[ "$(plutil -extract LSMinimumSystemVersion raw "$info_plist")" = "14.0" ]

# Check AppIcon.icns exists
[ -f "build/HoverFocus.app/Contents/Resources/AppIcon.icns" ]

# ==============================================================================
# Case 8: identity absent (positive control)
# ==============================================================================
reset_scratch
hint_out=$(mktemp)
make install APPDIR="$APPDIR" AGENTDIR="$AGENTDIR" LAUNCHCTL="$LAUNCHCTL" HOME="$HOME" CODESIGN="$CODESIGN" OPENSSL="$OPENSSL" >"$hint_out"

[ -f "$root/codesign.log" ] || { echo "codesign.log missing in case 8" >&2; exit 1; }
sign_line=$(grep -n '^<--sign>$' "$root/codesign.log" | cut -d: -f1)
val_line=$((sign_line + 1))
[ "$(sed -n "${val_line}p" "$root/codesign.log")" = "<->" ]

if ! grep -Fq "tccutil reset Accessibility com.wilddog64.hoverfocus" "$hint_out"; then
    echo "Expected tccutil hint in case 8 output: $(< "$hint_out")" >&2
    rm -f "$hint_out"
    exit 1
fi
if ! grep -Fq "make signing-identity" "$hint_out"; then
    echo "Expected make signing-identity hint in case 8 output: $(< "$hint_out")" >&2
    rm -f "$hint_out"
    exit 1
fi
rm -f "$hint_out"
assert_no_sudo
echo "case 8: PASS"

# ==============================================================================
# Case 7: identity present
# ==============================================================================
reset_scratch
echo "present" > "$root/security.state"

make bundle CODESIGN="$CODESIGN" OPENSSL="$OPENSSL"
[ -f "$root/codesign.log" ] || { echo "codesign.log missing in case 7" >&2; exit 1; }
sign_line=$(grep -n '^<--sign>$' "$root/codesign.log" | cut -d: -f1)
val_line=$((sign_line + 1))
[ "$(sed -n "${val_line}p" "$root/codesign.log")" = "<HoverFocus Local Signing>" ]

hint_out=$(mktemp)
make install APPDIR="$APPDIR" AGENTDIR="$AGENTDIR" LAUNCHCTL="$LAUNCHCTL" HOME="$HOME" CODESIGN="$CODESIGN" OPENSSL="$OPENSSL" >"$hint_out"
if grep -Fq "tccutil" "$hint_out"; then
    echo "Unexpected tccutil hint in case 7 output: $(< "$hint_out")" >&2
    rm -f "$hint_out"
    exit 1
fi
rm -f "$hint_out"
assert_no_sudo
echo "case 7: PASS"

# ==============================================================================
# Case 9: explicit override
# ==============================================================================
reset_scratch
echo "present" > "$root/security.state"

make bundle CODESIGN_IDENTITY="-" CODESIGN="$CODESIGN" OPENSSL="$OPENSSL"
[ -f "$root/codesign.log" ] || { echo "codesign.log missing in case 9" >&2; exit 1; }
sign_line=$(grep -n '^<--sign>$' "$root/codesign.log" | cut -d: -f1)
val_line=$((sign_line + 1))
[ "$(sed -n "${val_line}p" "$root/codesign.log")" = "<->" ]

if [ -f "$root/security.log" ] && grep -Fq "<find-identity>" "$root/security.log"; then
    echo "Unexpected find-identity call logged in case 9: $(< "$root/security.log")" >&2
    exit 1
fi
echo "case 9: PASS"

# ==============================================================================
# Case 10: signing-identity script
# ==============================================================================
# Sub-case: SSH_CONNECTION=x -> rc 2, no openssl call
reset_scratch
rm -rf "${root:?}/tmp"
mkdir -p "$root/tmp"
ssh_out=$(mktemp)
rc=0
SSH_CONNECTION=x TMPDIR="$root/tmp" CODESIGN="$CODESIGN" OPENSSL="$OPENSSL" SECURITY="$root/bin/security" \
    packaging/signing-identity.sh >"$ssh_out" 2>&1 || rc=$?
if [ "$rc" -ne 2 ]; then
    echo "Expected rc 2 when SSH_CONNECTION is set, got $rc: $(< "$ssh_out")" >&2
    rm -f "$ssh_out"
    exit 1
fi
if [ -f "$root/openssl.log" ] && [ -s "$root/openssl.log" ]; then
    echo "Unexpected openssl call when SSH_CONNECTION is set: $(< "$root/openssl.log")" >&2
    rm -f "$ssh_out"
    exit 1
fi
rm -f "$ssh_out"

# Sub-case: Cert absent -> req, rand, pkcs12, import, find-identity, tmp empty, no leak
reset_scratch
rm -rf "${root:?}/tmp"
mkdir -p "$root/tmp"
script_out=$(mktemp)
rc=0
env -u SSH_CONNECTION TMPDIR="$root/tmp" CODESIGN="$CODESIGN" OPENSSL="$OPENSSL" SECURITY="$root/bin/security" \
    packaging/signing-identity.sh >"$script_out" 2>&1 || rc=$?
if [ "$rc" -ne 0 ]; then
    echo "Expected rc 0 for signing-identity script, got $rc. Output: $(< "$script_out")" >&2
    rm -f "$script_out"
    exit 1
fi

[ -f "$root/openssl.log" ] || { echo "openssl.log missing in case 10" >&2; exit 1; }
req_line=$(grep -n '^<req>$' "$root/openssl.log" | cut -d: -f1)
rand_line=$(grep -n '^<rand>$' "$root/openssl.log" | cut -d: -f1)
pkcs12_line=$(grep -n '^<pkcs12>$' "$root/openssl.log" | cut -d: -f1)
if [ -z "$req_line" ] || [ -z "$rand_line" ] || [ -z "$pkcs12_line" ] || \
   [ "$req_line" -ge "$rand_line" ] || [ "$rand_line" -ge "$pkcs12_line" ]; then
    echo "openssl.log calls not in req, rand, pkcs12 order" >&2
    exit 1
fi

passout_line=$(grep -n '^<-passout>$' "$root/openssl.log" | cut -d: -f1)
passout_arg_line=$((passout_line + 1))
[ "$(sed -n "${passout_arg_line}p" "$root/openssl.log")" = "<env:P12_PASS>" ]
if grep -q "pass:" "$root/openssl.log"; then
    echo "pass: found on openssl argv: $(< "$root/openssl.log")" >&2
    exit 1
fi

grep -Fq "<import>" "$root/security.log"
k_line=$(grep -n '^<-k>$' "$root/security.log" | cut -d: -f1)
k_val_line=$((k_line + 1))
[ "$(sed -n "${k_val_line}p" "$root/security.log")" = "<$root/home/Library/Keychains/login.keychain-db>" ]
grep -Fq "<-T>" "$root/security.log"

[ -f "$root/security.state" ] && [ "$(cat "$root/security.state")" = "present" ]

[ -f "$root/req.cnf.seen" ] || { echo "req.cnf.seen missing" >&2; exit 1; }
grep -Fq "prompt = no" "$root/req.cnf.seen"
grep -Fq "x509_extensions = ext" "$root/req.cnf.seen"
grep -Fq "CN = HoverFocus Local Signing" "$root/req.cnf.seen"
grep -Fq "codeSigning" "$root/req.cnf.seen"

[ -f "$root/req_dir_mode" ] && [ "$(cat "$root/req_dir_mode")" = "700" ]

tmp_contents=$(ls -A "$root/tmp")
[ -z "$tmp_contents" ] || { echo "$root/tmp not empty after exit: $tmp_contents" >&2; exit 1; }

if grep -q "STUB_P12_SECRET" "$root/security.log" "$root/codesign.log" "$root/openssl.log" 2>/dev/null; then
    echo "STUB_P12_SECRET leaked in stub logs" >&2
    exit 1
fi
if grep -q "STUB_P12_SECRET" "$script_out"; then
    echo "STUB_P12_SECRET leaked in script output: $(< "$script_out")" >&2
    exit 1
fi
rm -f "$script_out"

# Sub-case: Import no-op (security.import-noop) -> rc 1 and $root/tmp empty
reset_scratch
rm -rf "${root:?}/tmp"
mkdir -p "$root/tmp"
touch "$root/security.import-noop"
noop_out=$(mktemp)
rc=0
env -u SSH_CONNECTION TMPDIR="$root/tmp" CODESIGN="$CODESIGN" OPENSSL="$OPENSSL" SECURITY="$root/bin/security" \
    packaging/signing-identity.sh >"$noop_out" 2>&1 || rc=$?
if [ "$rc" -ne 1 ]; then
    echo "Expected rc 1 for import no-op, got $rc" >&2
    rm -f "$noop_out"
    exit 1
fi
tmp_contents=$(ls -A "$root/tmp")
[ -z "$tmp_contents" ] || { echo "$root/tmp not empty after import no-op failure: $tmp_contents" >&2; exit 1; }
rm -f "$noop_out"

# Sub-case: Cert present -> already present, no openssl call
reset_scratch
rm -rf "${root:?}/tmp"
mkdir -p "$root/tmp"
echo "present" > "$root/security.state"
present_out=$(mktemp)
rc=0
env -u SSH_CONNECTION TMPDIR="$root/tmp" CODESIGN="$CODESIGN" OPENSSL="$OPENSSL" SECURITY="$root/bin/security" \
    packaging/signing-identity.sh >"$present_out" 2>&1 || rc=$?
if [ "$rc" -ne 0 ]; then
    echo "Expected rc 0 for cert present, got $rc" >&2
    rm -f "$present_out"
    exit 1
fi
if ! grep -q "already present" "$present_out"; then
    echo "Expected 'already present' in output: $(< "$present_out")" >&2
    rm -f "$present_out"
    exit 1
fi
if [ -f "$root/openssl.log" ] && [ -s "$root/openssl.log" ]; then
    echo "Unexpected openssl call when cert already present: $(< "$root/openssl.log")" >&2
    rm -f "$present_out"
    exit 1
fi
rm -f "$present_out"

echo "case 10: PASS"

echo "case 11: starting signing failure checks"
reset_scratch
echo "present" > "$root/security.state"
touch "$root/codesign.fail"
fail_out=$(mktemp)
rc=0
make bundle CODESIGN="$CODESIGN" OPENSSL="$OPENSSL" >"$fail_out" 2>&1 || rc=$?
[ "$rc" -ne 0 ] || { echo "case 11a: make bundle unexpectedly succeeded" >&2; exit 1; }
[ ! -e build/.codesign-identity ] || { echo "case 11a: identity file left behind" >&2; exit 1; }
[ ! -e build/HoverFocus.app ] || { echo "case 11a: failed bundle left behind" >&2; exit 1; }
grep -Fq 'signing with "HoverFocus Local Signing" failed' "$fail_out"
grep -Fq 'probably' "$fail_out"
if grep -Fq 'unlock-keychain' "$fail_out"; then echo "case 11a: unsafe unlock-keychain advice" >&2; exit 1; fi
rm -f "$fail_out"
echo "case 11a: PASS"

reset_scratch
echo "present" > "$root/security.state"
mkdir -p "$APPDIR/HoverFocus.app" "$AGENTDIR"
echo "installed app marker" > "$APPDIR/HoverFocus.app/marker"
echo "existing agent plist" > "$AGENTDIR/com.wilddog64.hoverfocus.plist"
cp "$APPDIR/HoverFocus.app/marker" "$root/marker.before"
cp "$AGENTDIR/com.wilddog64.hoverfocus.plist" "$root/plist.before"
touch "$root/codesign.fail"
fail_out=$(mktemp)
rc=0
make install APPDIR="$APPDIR" AGENTDIR="$AGENTDIR" LAUNCHCTL="$LAUNCHCTL" HOME="$HOME" CODESIGN="$CODESIGN" OPENSSL="$OPENSSL" >"$fail_out" 2>&1 || rc=$?
[ "$rc" -ne 0 ] || { echo "case 11b: make install unexpectedly succeeded" >&2; exit 1; }
cmp -s "$root/marker.before" "$APPDIR/HoverFocus.app/marker"
cmp -s "$root/plist.before" "$AGENTDIR/com.wilddog64.hoverfocus.plist"
if [ -f "$root/launchctl.log" ] && [ -s "$root/launchctl.log" ]; then echo "case 11b: launchctl was called: $(< "$root/launchctl.log")" >&2; exit 1; fi
rm -f "$fail_out"
echo "case 11b: PASS"

reset_scratch
touch "$root/codesign.fail"
fail_out=$(mktemp)
rc=0
make bundle CODESIGN_IDENTITY="Some Identity" CODESIGN="$CODESIGN" OPENSSL="$OPENSSL" >"$fail_out" 2>&1 || rc=$?
[ "$rc" -ne 0 ] || { echo "case 11c: explicit identity unexpectedly succeeded" >&2; exit 1; }
[ ! -e build/.codesign-identity ] || { echo "case 11c: identity file left behind" >&2; exit 1; }
rm -f "$fail_out"
echo "case 11c: PASS"

reset_scratch
touch "$root/codesign.fail-any"
fail_out=$(mktemp)
rc=0
make bundle CODESIGN_IDENTITY=- CODESIGN="$CODESIGN" OPENSSL="$OPENSSL" >"$fail_out" 2>&1 || rc=$?
[ "$rc" -ne 0 ] || { echo "case 11d: ad-hoc signing unexpectedly succeeded" >&2; exit 1; }
grep -Fq 'ad-hoc signing failed' "$fail_out"
[ ! -e build/.codesign-identity ] || { echo "case 11d: identity file left behind" >&2; exit 1; }
rm -f "$fail_out"
echo "case 11d: PASS"

reset_scratch
echo "present" > "$root/security.state"
make bundle CODESIGN="$CODESIGN" OPENSSL="$OPENSSL"
[ "$(cat build/.codesign-identity)" = "HoverFocus Local Signing" ]
echo "case 11e: PASS"

reset_scratch
echo "certificate-only" > "$root/security.state"
rm -rf "$root/tmp"
mkdir -p "$root/tmp"
script_out=$(mktemp)
rc=0
env -u SSH_CONNECTION TMPDIR="$root/tmp" CODESIGN="$CODESIGN" OPENSSL="$OPENSSL" SECURITY="$root/bin/security" \
    packaging/signing-identity.sh >"$script_out" 2>&1 || rc=$?
[ "$rc" -eq 0 ] || { echo "case 12: expected script success, got $rc: $(< "$script_out")" >&2; exit 1; }
if grep -q "already present" "$script_out"; then echo "case 12: certificate-only state reported already present" >&2; exit 1; fi
grep -Fq '<req>' "$root/openssl.log"
rm -f "$script_out"
echo "case 12: PASS"


# ==============================================================================
# Case 13a: SSH session with loaded agent restarts via kickstart
# ==============================================================================
reset_scratch
echo "Background" > "$root/managername"
echo "1" > "$root/print_loaded"
ssh_out=$(mktemp)
ssh_err=$(mktemp)
make install APPDIR="$APPDIR" AGENTDIR="$AGENTDIR" LAUNCHCTL="$LAUNCHCTL" HOME="$HOME" CODESIGN="$CODESIGN" OPENSSL="$OPENSSL" >"$ssh_out" 2>"$ssh_err"
[ "$(grep -c "^kickstart -k gui/$uid/com.wilddog64.hoverfocus$" "$root/launchctl.log")" -eq 1 ]
if grep -Eq "^(bootout|bootstrap)" "$root/launchctl.log"; then echo "Unexpected bootout/bootstrap in loaded SSH install" >&2; exit 1; fi
if grep -Fqi "sudo launchctl" "$ssh_out" "$ssh_err"; then echo "Unexpected sudo command in loaded SSH install" >&2; exit 1; fi
grep -Fq "restarted the running agent" "$ssh_out"
assert_no_sudo
rm -f "$ssh_out" "$ssh_err"
echo "case 13a: PASS"

# Case 13b: kickstart failure falls back to SSH load instructions
reset_scratch
echo "Background" > "$root/managername"
echo "1" > "$root/print_loaded"
touch "$root/kickstart.fail"
ssh_out=$(mktemp)
ssh_err=$(mktemp)
make install APPDIR="$APPDIR" AGENTDIR="$AGENTDIR" LAUNCHCTL="$LAUNCHCTL" HOME="$HOME" CODESIGN="$CODESIGN" OPENSSL="$OPENSSL" >"$ssh_out" 2>"$ssh_err"
grep -Fq "launchctl kickstart failed" "$ssh_err"
expected_ssh_bootstrap="sudo launchctl asuser $uid launchctl bootstrap gui/$uid '$AGENTDIR/com.wilddog64.hoverfocus.plist'"
grep -Fq "$expected_ssh_bootstrap" "$ssh_err"
assert_no_sudo
rm -f "$ssh_out" "$ssh_err"
echo "case 13b: PASS"

# F5 stray process scenarios.
f5_fail() { echo "$*" >&2; exit 1; }
f5_contains() { grep -Fq "$2" "$1" || f5_fail "$3"; }
f5_absent() { if grep -Fq "$2" "$1"; then f5_fail "$3"; fi; }
f5_before() {
    awk -v first="$2" -v second="$3" 'index($0, first) { a=NR } index($0, second) { b=NR } END { if (a && b && a < b) exit 0; exit 1 }' "$1" || f5_fail "$4"
}

reset_scratch; echo 4000001 > "$root/stubs/pgrep_pids"; touch "$root/stubs/alive_4000001"
install_out="$root/stubs/s1.out"; install_err="$root/stubs/s1.err"; make install APPDIR="$APPDIR" AGENTDIR="$AGENTDIR" LAUNCHCTL="$LAUNCHCTL" HOME="$HOME" CODESIGN="$CODESIGN" OPENSSL="$OPENSSL" >"$install_out" 2>"$install_err"
f5_contains "$install_out" 'hoverfocus: quit a HoverFocus that launchd did not start (pid 4000001)' 'S1: missing quit line'
f5_before "$root/stubs/order.log" 'kill -TERM 4000001' 'launchctl bootstrap' 'S1: quit did not precede bootstrap'
launch_calls=$(grep '^launchctl ' "$root/stubs/order.log" | sed 's/^launchctl //' | sed 's/ .*//' | tr '\n' ' ')
[ "$launch_calls" = 'managername bootout print bootstrap ' ] || f5_fail 'S1: unexpected launchctl call sequence'
echo 'S1 GUI stray: PASS'

reset_scratch; echo 4000001 > "$root/stubs/pgrep_pids"; touch "$root/stubs/alive_4000001" "$root/stubs/term_ignored_4000001"; STRAY_WAIT_TRIES=3
export STRAY_WAIT_TRIES
install_err="$root/stubs/s2.err"; rc=0; make install APPDIR="$APPDIR" AGENTDIR="$AGENTDIR" LAUNCHCTL="$LAUNCHCTL" HOME="$HOME" CODESIGN="$CODESIGN" OPENSSL="$OPENSSL" >"$root/stubs/s2.out" 2>"$install_err" || rc=$?
[ "$rc" -ne 0 ] || f5_fail 'S2: make install unexpectedly succeeded'
if grep -q 'bootstrap' "$root/launchctl.log"; then f5_fail 'S2: bootstrapped with a live stray'; fi
f5_contains "$install_err" 'pid 4000001) did not quit' 'S2: missing did-not-quit message'
[ "$(grep -c 'kill -TERM 4000001' "$root/stubs/kill.log")" -eq 1 ] || f5_fail 'S2: expected one TERM'
wait_polls=$(grep -c 'kill -0 4000001' "$root/stubs/kill.log")
[ "$wait_polls" -ge 1 ] || f5_fail 'S2: expected at least one poll'
[ "$wait_polls" -le 3 ] || f5_fail 'S2: exceeded STRAY_WAIT_TRIES polls'
echo 'S2 GUI TERM ignored: PASS'
unset STRAY_WAIT_TRIES

reset_scratch; echo Background > "$root/managername"; echo 1 > "$root/print_loaded"; echo 4000002 > "$root/stubs/agent_pid"; printf '4000002\n4000001\n' > "$root/stubs/pgrep_pids"; touch "$root/stubs/alive_4000001"
make install APPDIR="$APPDIR" AGENTDIR="$AGENTDIR" LAUNCHCTL="$LAUNCHCTL" HOME="$HOME" CODESIGN="$CODESIGN" OPENSSL="$OPENSSL" >"$root/stubs/s3.out" 2>"$root/stubs/s3.err"
f5_absent "$root/stubs/kill.log" '4000002' 'S3: agent pid was signalled'
f5_absent "$root/stubs/kill.log" '4000099' 'S3: decoy pid was signalled'
f5_before "$root/stubs/order.log" 'kill -TERM 4000001' 'launchctl kickstart' 'S3: quit did not precede kickstart'
[ "$(grep -c '^print ' "$root/launchctl.log")" -eq 1 ] || f5_fail 'S3: expected exactly one print'
echo 'S3 SSH loaded agent: PASS'

reset_scratch; echo Background > "$root/managername"; echo 1 > "$root/print_loaded"; echo 4000001 > "$root/stubs/pgrep_pids"; touch "$root/stubs/alive_4000001"
make install APPDIR="$APPDIR" AGENTDIR="$AGENTDIR" LAUNCHCTL="$LAUNCHCTL" HOME="$HOME" CODESIGN="$CODESIGN" OPENSSL="$OPENSSL" >"$root/stubs/s4.out" 2>"$root/stubs/s4.err"
f5_contains "$root/stubs/kill.log" 'kill -TERM 4000001' 'S4: missing TERM'
f5_before "$root/stubs/order.log" 'kill -TERM 4000001' 'launchctl kickstart' 'S4: quit did not precede kickstart'
echo 'S4 SSH loaded without pid: PASS'

reset_scratch; echo Background > "$root/managername"; echo 4000001 > "$root/stubs/pgrep_pids"; touch "$root/stubs/alive_4000001"
make install APPDIR="$APPDIR" AGENTDIR="$AGENTDIR" LAUNCHCTL="$LAUNCHCTL" HOME="$HOME" CODESIGN="$CODESIGN" OPENSSL="$OPENSSL" >"$root/stubs/s5.out" 2>"$root/stubs/s5.err"
f5_absent "$root/stubs/kill.log" 'kill ' 'S5: not-loaded branch signalled a process'
f5_contains "$root/stubs/s5.err" 'pid 4000001) is still running the old build' 'S5: missing old-build warning'
f5_before "$root/stubs/s5.err" 'pid 4000001)' 'not a GUI login session' 'S5: warning did not precede SSH instructions'
echo 'S5 SSH not loaded: PASS'

reset_scratch; echo 2 > "$root/stubs/pgrep.rc"; rc=0; make install APPDIR="$APPDIR" AGENTDIR="$AGENTDIR" LAUNCHCTL="$LAUNCHCTL" HOME="$HOME" CODESIGN="$CODESIGN" OPENSSL="$OPENSSL" >"$root/stubs/s6.out" 2>"$root/stubs/s6.err" || rc=$?
[ "$rc" -ne 0 ] || f5_fail 'S6: make install unexpectedly succeeded'
if grep -q 'bootstrap' "$root/launchctl.log"; then f5_fail 'S6: bootstrapped after pgrep error'; fi
f5_contains "$root/stubs/s6.err" 'could not list running HoverFocus processes (pgrep rc 2)' 'S6: missing could-not-list message'
echo 'S6 pgrep error: PASS'

reset_scratch; make install APPDIR="$APPDIR" AGENTDIR="$AGENTDIR" LAUNCHCTL="$LAUNCHCTL" HOME="$HOME" CODESIGN="$CODESIGN" OPENSSL="$OPENSSL" >"$root/stubs/s7.out" 2>"$root/stubs/s7.err"
f5_contains "$root/stubs/pgrep.log" "pgrep -x -U $uid hoverfocus" 'S7: missing pgrep call'
f5_absent "$root/stubs/order.log" 'kill ' 'S7: unexpectedly called kill'
[ "$(grep '^launchctl ' "$root/stubs/order.log" | wc -l | tr -d ' ')" -eq 4 ] || f5_fail 'S7: unexpected launchctl call count'
echo 'S7 no strays: PASS'

reset_scratch; echo Background > "$root/managername"; echo 1 > "$root/print_loaded"; echo 4000002 > "$root/stubs/agent_pid"; printf '4000002\n4000001\n' > "$root/stubs/pgrep_pids"; touch "$root/stubs/alive_4000001" "$root/kickstart.fail"
make install APPDIR="$APPDIR" AGENTDIR="$AGENTDIR" LAUNCHCTL="$LAUNCHCTL" HOME="$HOME" CODESIGN="$CODESIGN" OPENSSL="$OPENSSL" >"$root/stubs/s8.out" 2>"$root/stubs/s8.err"
f5_contains "$root/stubs/s8.err" 'no HoverFocus is running now' 'S8: missing no-running message'
f5_absent "$root/stubs/kill.log" '4000002' 'S8: agent pid was signalled'
f5_absent "$root/stubs/kill.log" '4000099' 'S8: decoy pid was signalled'
[ "$(grep -c 'kill -TERM 4000001' "$root/stubs/kill.log")" -eq 1 ] || f5_fail 'S8: expected exactly one TERM'
echo 'S8 kickstart fails after quit: PASS'

reset_scratch; printf '4000001\n4000003\n' > "$root/stubs/pgrep_pids"; touch "$root/stubs/alive_4000001" "$root/stubs/alive_4000003"
make install APPDIR="$APPDIR" AGENTDIR="$AGENTDIR" LAUNCHCTL="$LAUNCHCTL" HOME="$HOME" CODESIGN="$CODESIGN" OPENSSL="$OPENSSL" >"$root/stubs/s9.out" 2>"$root/stubs/s9.err"
f5_contains "$root/stubs/s9.out" 'pid 4000001)' 'S9: missing first quit line'
f5_contains "$root/stubs/s9.out" 'pid 4000003)' 'S9: missing second quit line'
[ "$(grep -c 'kill -TERM' "$root/stubs/kill.log")" -eq 2 ] || f5_fail 'S9: expected two TERM calls'
f5_before "$root/stubs/order.log" 'kill -TERM 4000001' 'launchctl bootstrap' 'S9: first quit did not precede bootstrap'
f5_before "$root/stubs/order.log" 'kill -TERM 4000003' 'launchctl bootstrap' 'S9: second quit did not precede bootstrap'
echo 'S9 two strays: PASS'

reset_scratch; echo Background > "$root/managername"; echo 1 > "$root/print_loaded"; touch "$root/kickstart.fail"
make install APPDIR="$APPDIR" AGENTDIR="$AGENTDIR" LAUNCHCTL="$LAUNCHCTL" HOME="$HOME" CODESIGN="$CODESIGN" OPENSSL="$OPENSSL" >"$root/stubs/s10.out" 2>"$root/stubs/s10.err"
f5_absent "$root/stubs/s10.err" 'no HoverFocus is running now' 'S10: false no-running message without a quit'
f5_contains "$root/stubs/s10.err" 'launchctl kickstart failed' 'S10: missing kickstart failure message'
f5_contains "$root/stubs/s10.err" "sudo launchctl asuser $uid launchctl bootstrap gui/$uid '$AGENTDIR/com.wilddog64.hoverfocus.plist'" 'S10: missing SSH load instructions'
echo 'S10 SSH kickstart fails without strays: PASS'

# Case 14a: named identity explains the Keychain prompt
reset_scratch
echo "present" > "$root/security.state"
hint_out=$(mktemp)
make bundle CODESIGN="$CODESIGN" OPENSSL="$OPENSSL" >"$hint_out"
grep -Fq "choose Always Allow" "$hint_out"
rm -f "$hint_out"
echo "case 14a: PASS"

# Case 14b: ad-hoc signing has no Keychain prompt hint
reset_scratch
hint_out=$(mktemp)
make bundle CODESIGN_IDENTITY=- CODESIGN="$CODESIGN" OPENSSL="$OPENSSL" >"$hint_out"
if grep -Fq "Always Allow" "$hint_out"; then echo "Unexpected Always Allow hint for ad-hoc signing" >&2; exit 1; fi
rm -f "$hint_out"
echo "case 14b: PASS"


echo "install_test passed"
