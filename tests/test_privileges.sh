#!/usr/bin/env bash
# sudo_or_root / require_privileges: all privilege cases, stubbed id/sudo.
set -uo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
export RED="" GREEN="" ORANGE="" NC=""

STUBBIN="$(mktemp -d)"
export STUBBIN
trap 'rm -rf "$STUBBIN"' EXIT

cat > "$STUBBIN/id" <<'EOF'
#!/bin/bash
case "${1:-} ${2:-}" in
  "-u ") echo "${STUB_UID:-1000}" ;;
  "-un ") echo "testuser" ;;
  *) exit 1 ;;
esac
EOF
cat > "$STUBBIN/sudo" <<'EOF'
#!/bin/bash
echo "sudo $*" >> "$SUDO_LOG"
case "${1:-}" in
  -n) [[ "${2:-}" == "true" && "${SUDO_N_OK:-1}" == "1" ]] ;;
  -v) [[ "${SUDO_V_OK:-1}" == "1" ]] ;;
  *) if [[ "${SUDO_EXIT:-0}" != "0" ]]; then exit "$SUDO_EXIT"; fi; exec "$@" ;;
esac
EOF
cat > "$STUBBIN/logger" <<'EOF'
#!/bin/bash
exit 0
EOF
cat > "$STUBBIN/probe" <<'EOF'
#!/bin/bash
printf 'probe:%s\n' "$*"
EOF
chmod +x "$STUBBIN"/*

FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1" >&2; FAILURES=$((FAILURES + 1)); }
assert_eq() {
  if [[ "$1" == "$2" ]]; then pass "$3"; else fail "$3: expected '$1', got '$2'"; fi
}

# Case 1: root runs commands directly, sudo never invoked.
export PATH="$STUBBIN:$PATH" STUB_UID=0 SUDO_LOG="$STUBBIN/sudo.log"
rm -f "$SUDO_LOG"
( source "$ROOT_DIR/utils/privileges.sh"; sudo_or_root probe hello ) > "$STUBBIN/out1"
assert_eq "probe:hello" "$(cat "$STUBBIN/out1")" "root: command runs directly"
[[ -f "$SUDO_LOG" ]] && fail "root: sudo must not be invoked" || pass "root: sudo not invoked"

# Case 2: non-root with fresh sudo timestamp runs via sudo, no refresh needed.
export STUB_UID=1000 SUDO_N_OK=1 SUDO_V_OK=1 SUDO_EXIT=0
rm -f "$SUDO_LOG"
( source "$ROOT_DIR/utils/privileges.sh"; sudo_or_root probe world ) > "$STUBBIN/out2"
assert_eq "probe:world" "$(cat "$STUBBIN/out2")" "fresh sudo: command runs"
grep -qx 'sudo probe world' "$SUDO_LOG" && pass "fresh sudo: sudo invoked" || fail "fresh sudo: sudo invoked"
grep -q 'sudo -v' "$SUDO_LOG" && fail "fresh sudo: no -v refresh needed" || pass "fresh sudo: no -v refresh needed"

# Case 3: expired timestamp -> sudo -v refresh happens before the command.
export SUDO_N_OK=0 SUDO_V_OK=1
rm -f "$SUDO_LOG"
( source "$ROOT_DIR/utils/privileges.sh"; sudo_or_root probe refreshed ) > "$STUBBIN/out3"
assert_eq "probe:refreshed" "$(cat "$STUBBIN/out3")" "expired sudo: command runs after refresh"
grep -qx 'sudo -v' "$SUDO_LOG" && pass "expired sudo: sudo -v called" || fail "expired sudo: sudo -v called"
awk '/^sudo -v$/{v=NR} /^sudo probe/{p=NR; exit} END{exit !(v && p && v<p)}' "$SUDO_LOG" && pass "expired sudo: refresh before command" || fail "expired sudo: refresh before command"

# Case 4: expired timestamp and sudo -v fails -> command not run, non-zero.
export SUDO_V_OK=0
rm -f "$SUDO_LOG"
( source "$ROOT_DIR/utils/privileges.sh"; sudo_or_root probe denied; echo "rc=$?" > "$STUBBIN/rc4" )
assert_eq "rc=1" "$(cat "$STUBBIN/rc4")" "denied sudo: non-zero exit"
grep -qx 'sudo probe denied' "$SUDO_LOG" && fail "denied sudo: command must not run" || pass "denied sudo: command not run"

# Case 5: exit code propagates through sudo.
export SUDO_N_OK=1 SUDO_EXIT=3
( source "$ROOT_DIR/utils/privileges.sh"; sudo_or_root probe fail; echo "rc=$?" > "$STUBBIN/rc5" )
assert_eq "rc=3" "$(cat "$STUBBIN/rc5")" "sudo exit code propagates"

# Case 6: args with spaces stay one argument.
export SUDO_EXIT=0
( source "$ROOT_DIR/utils/privileges.sh"; sudo_or_root probe "a b" "c" ) > "$STUBBIN/out6"
assert_eq "probe:a b c" "$(cat "$STUBBIN/out6")" "args with spaces preserved"

# Case 7: require_privileges without sudo exits 1 (PATH without sudo at all).
NOSUDOBIN="$(mktemp -d)"
cp "$STUBBIN/id" "$STUBBIN/logger" "$NOSUDOBIN/"
( PATH="$NOSUDOBIN" STUB_UID=1000; hash -r; source "$ROOT_DIR/utils/privileges.sh"; require_privileges ) 2>/dev/null; echo "rc=$?" > "$STUBBIN/rc7"
rm -rf "$NOSUDOBIN"
assert_eq "rc=1" "$(cat "$STUBBIN/rc7")" "no sudo: require_privileges exits 1"

# Case 8: require_privileges with expired timestamp but working sudo -v passes.
cp "$STUBBIN/id" "$STUBBIN/id.bak" 2>/dev/null || true
cat > "$STUBBIN/sudo" <<'EOF'
#!/bin/bash
case "${1:-}" in
  -n) exit 1 ;;
  -v) exit 0 ;;
esac
exit 0
EOF
chmod +x "$STUBBIN/sudo"
( PATH="$STUBBIN:$PATH" STUB_UID=1000 source "$ROOT_DIR/utils/privileges.sh"; require_privileges; echo "rc=$?" > "$STUBBIN/rc8" ) 2>/dev/null
assert_eq "rc=0" "$(cat "$STUBBIN/rc8")" "expired but refreshable: require_privileges passes"

if [[ "$FAILURES" -gt 0 ]]; then
  echo "tests/test_privileges.sh: $FAILURES failure(s)" >&2
  exit 1
fi
echo "tests/test_privileges.sh: OK"
