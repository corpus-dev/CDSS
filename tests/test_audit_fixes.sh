#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
export SCRIPT_DIR="$ROOT_DIR"
export OSARCH="x86_64"
export RED=""
export GREEN=""
export ORANGE=""
export NC=""

source "$ROOT_DIR/utils/privileges.sh"
source "$ROOT_DIR/utils/platform_matrix.sh"
source "$ROOT_DIR/utils/translate.sh"
source "$ROOT_DIR/utils/definitions.sh"
source "$ROOT_DIR/utils/scheduler.sh"

sudo_or_root() {
  "$@"
}

cdss_dialog() {
  echo "$*"
}

fail() {
  echo "FAIL: $1" >&2
  exit 1
}

assert_eq() {
  local expected="$1"
  local actual="$2"
  local message="$3"
  [[ "$expected" == "$actual" ]] || fail "$message: expected '$expected', got '$actual'"
}

assert_success() {
  "$@" || fail "command failed: $*"
}

# --- get_normalized_arch: real uname -m values --------------------------------

test_normalized_arch_arm() {
  uname() { echo armv7l; }
  assert_eq "arm32" "$(get_normalized_arch)" "armv7l -> arm32"
  uname() { echo armv6l; }
  assert_eq "arm32" "$(get_normalized_arch)" "armv6l -> arm32"
  uname() { echo armv8l; }
  assert_eq "arm32" "$(get_normalized_arch)" "armv8l -> arm32"
  uname() { echo aarch64; }
  assert_eq "arm64" "$(get_normalized_arch)" "aarch64 -> arm64"
  uname() { echo x86_64; }
  assert_eq "amd64" "$(get_normalized_arch)" "x86_64 -> amd64"
}

# --- transf: positional substitution ------------------------------------------

test_transf_positional() {
  declare -gA localization=()
  localization["Шаблон %s і %s"]="Template %s and %s"
  assert_eq "Template one and two" "$(transf 'Шаблон %s і %s' 'one' 'two')" "transf two args"
  assert_eq "Template %s and two" "$(transf 'Шаблон %s і %s' '%s' 'two')" "transf arg containing %s stays literal"
  assert_eq "Template one and %s" "$(transf 'Шаблон %s і %s' 'one')" "transf missing arg leaves %s"
  assert_eq "Template one and two" "$(transf 'Шаблон %s і %s' 'one' 'two' 'three')" "transf extra arg ignored"
  unset -v localization 2>/dev/null || true
  declare -gA localization=()
}

# --- escape_for_execstart -------------------------------------------------------

test_escape_for_execstart() {
  assert_eq '"eth0 eth1"' "$(escape_for_execstart 'eth0 eth1')" "spaces are quoted"
  assert_eq '100%%' "$(escape_for_execstart '100%')" "percent is doubled for systemd"
  assert_eq 'plain' "$(escape_for_execstart 'plain')" "plain value unchanged"
  assert_eq '"a\"b"' "$(escape_for_execstart 'a"b')" "quotes escaped inside quoting"
}

# --- config: unterminated last line --------------------------------------------

test_config_unterminated_last_line() {
  local tmp_dir config
  tmp_dir=$(mktemp -d)
  config="$tmp_dir/EnvironmentFile"
  printf '[mhddos]\nuser-id=42' > "$config"
  assert_eq "42" "$(get_config_value "$config" mhddos user-id)" "get_config_value reads unterminated last line"
  assert_success set_config_value "$config" mhddos copies auto
  assert_eq "42" "$(get_config_value "$config" mhddos user-id)" "set_config_value preserves unterminated line"
  assert_eq "auto" "$(get_config_value "$config" mhddos copies)" "set_config_value adds key after unterminated line"
  rm -rf "$tmp_dir"
}

# --- scheduler: marker+command pairs -------------------------------------------

CRON_FILE=""

stub_crontab() {
  case "$*" in
    "-l") cat "$CRON_FILE" ;;
    *) cat "$1" > "$CRON_FILE" ;;
  esac
}

test_cron_remove_job() {
  CRON_FILE=$(mktemp)
  printf '# user line\n0 9 * * * /bin/true\n# CDSS:mhddos_run\n0 20 * * * bash run\n# CDSS:distress_run\n0 21 * * * bash dist\n' > "$CRON_FILE"
  crontab() { stub_crontab "$@"; }
  assert_success cron_remove_job mhddos_run
  if grep -q '# CDSS:mhddos_run' "$CRON_FILE"; then fail "cron_remove_job left marker"; fi
  if grep -q 'bash run' "$CRON_FILE"; then fail "cron_remove_job left command"; fi
  grep -q '# CDSS:distress_run' "$CRON_FILE" || fail "cron_remove_job removed other job marker"
  grep -q 'bash dist' "$CRON_FILE" || fail "cron_remove_job removed other job command"
  grep -q '0 9 \* \* \* /bin/true' "$CRON_FILE" || fail "cron_remove_job removed user line"
  if cron_remove_job mhddos_run; then fail "cron_remove_job should return 1 when job absent"; fi
  rm -f "$CRON_FILE"
}

test_cron_install_idempotent() {
  CRON_FILE=$(mktemp)
  printf '# user line\n0 9 * * * /bin/true\n' > "$CRON_FILE"
  crontab() { stub_crontab "$@"; }
  assert_success cron_install_job mhddos_run "0 20 * * *" "bash run"
  assert_success cron_install_job mhddos_run "0 22 * * *" "bash run"
  assert_eq "1" "$(grep -c '^# CDSS:mhddos_run$' "$CRON_FILE")" "install twice keeps one marker"
  assert_eq "1" "$(grep -c 'bash run' "$CRON_FILE")" "install twice keeps one command"
  grep -q '^0 22 \* \* \* bash run$' "$CRON_FILE" || fail "install twice keeps latest schedule"
  grep -q '# user line' "$CRON_FILE" || fail "install preserves user lines"
  rm -f "$CRON_FILE"
}

test_cron_cleanup_all() {
  CRON_FILE=$(mktemp)
  printf '# user line\n0 9 * * * /bin/true\n# CDSS:mhddos_run\n0 20 * * * bash run\n# CDSS:x100_stop\n0 8 * * * bash stop\n' > "$CRON_FILE"
  crontab() { stub_crontab "$@"; }
  cleanup_all_cdss_crons
  assert_eq "2" "$(wc -l < "$CRON_FILE" | tr -d ' ')" "cleanup_all keeps only user lines"
  grep -q '# user line' "$CRON_FILE" || fail "cleanup_all removed user line"
  grep -q '0 9 \* \* \* /bin/true' "$CRON_FILE" || fail "cleanup_all removed user command"
  rm -f "$CRON_FILE"
}

test_cron_has_job_exact() {
  CRON_FILE=$(mktemp)
  printf '# CDSS:mhddos_run\n0 20 * * * bash run\n' > "$CRON_FILE"
  crontab() { stub_crontab "$@"; }
  assert_success cron_has_job mhddos_run
  if cron_has_job mhddos; then fail "cron_has_job mhddos must not match mhddos_run"; fi
  rm -f "$CRON_FILE"
}

# --- validate_cron_schedule ----------------------------------------------------

test_validate_cron_schedule_ranges() {
  assert_success validate_cron_schedule "*/5 * * * *"
  assert_success validate_cron_schedule "0 20 * * *"
  assert_success validate_cron_schedule "1-5,10 * * * *"
  assert_success validate_cron_schedule "0 0 1 jan mon"
  if validate_cron_schedule "99 * * * *"; then fail "minute 99 must be rejected"; fi
  if validate_cron_schedule "0 24 * * *"; then fail "hour 24 must be rejected"; fi
  if validate_cron_schedule "*/0 * * * *"; then fail "step 0 must be rejected"; fi
  if validate_cron_schedule "5-2 * * * *"; then fail "reversed range must be rejected"; fi
  if validate_cron_schedule "0 0 * * 8"; then fail "weekday 8 must be rejected"; fi
  if validate_cron_schedule "*/100 * * * *"; then fail "step above max must be rejected"; fi
  if validate_cron_schedule "1,,2 * * * *"; then fail "empty list element must be rejected"; fi
  if validate_cron_schedule ",5 * * * *"; then fail "leading comma must be rejected"; fi
}

test_cdss_in_range() {
  assert_success cdss_in_range 42 0 100
  assert_success cdss_in_range 007 0 100
  if cdss_in_range abc 0 100; then fail "cdss_in_range must reject abc"; fi
  if cdss_in_range 101 0 100; then fail "cdss_in_range must reject 101"; fi
  if cdss_in_range "" 0 100; then fail "cdss_in_range must reject empty"; fi
}

test_cron_bootstrap() {
  (
    unset SCRIPT_DIR TOOL_DIR OSARCH CDSS_RUNTIME_LOADED
    export CDSS_LANG=en
    source "$ROOT_DIR/utils/mhddos.sh"
    declare -F service_stop >/dev/null || exit 1
    declare -F trans >/dev/null || exit 1
    declare -F cdss_dialog >/dev/null || exit 1
    declare -F get_init_system >/dev/null || exit 1
    declare -F generate_openrc_init_script >/dev/null || exit 1
    [[ "$(trans "Вихід")" == "Exit" ]] || exit 1
    [[ -n "$SCRIPT_DIR" ]] || exit 1
  ) || fail "mhddos.sh cron bootstrap did not load helpers/localization"
}

test_distress_regenerate_order_and_cron_skip() {
  local tmp_dir="$ROOT_DIR/.test-distress-tmp.$$"
  rm -rf "$tmp_dir"
  mkdir -p "$tmp_dir/services"
  cp "$ROOT_DIR/services/distress.service" "$tmp_dir/services/distress.service"
  cat > "$tmp_dir/services/EnvironmentFile" <<'EOF'
[distress]
user-id=123
use-my-ip=0
concurrency=4096
cron-to-run=0 20 * * *
cron-to-stop=0 8 * * *
[/distress]
EOF
  local old_script_dir="$SCRIPT_DIR"
  SCRIPT_DIR="$tmp_dir"
  export CDSS_RUNTIME_LOADED=1
  source "$ROOT_DIR/utils/distress.sh"
  get_init_system() { echo systemd; }
  service_daemon_reload() { return 0; }
  regenerate_distress_service_file
  local exec_line
  exec_line=$(grep '^ExecStart=' "$tmp_dir/services/distress.service")
  [[ "$exec_line" == *"--user-id 123"* ]] || fail "distress ExecStart missing user-id: $exec_line"
  [[ "$exec_line" == *"--concurrency 4096"* ]] || fail "distress ExecStart missing concurrency: $exec_line"
  [[ "$exec_line" != *"cron-to-run"* && "$exec_line" != *"cron-to-stop"* ]] || fail "distress ExecStart leaked cron keys: $exec_line"
  if [[ "$exec_line" == *"--concurrency 4096 --user-id"* ]]; then
    fail "distress ExecStart order reversed (config order expected): $exec_line"
  fi
  SCRIPT_DIR="$old_script_dir"
  rm -rf "$tmp_dir"
}

test_mhddos_builder_and_openrc() {
  local tmp_dir="$ROOT_DIR/.test-mhddos-tmp.$$"
  rm -rf "$tmp_dir"
  mkdir -p "$tmp_dir/services" "$tmp_dir/init.d"
  cp "$ROOT_DIR/services/mhddos.service" "$tmp_dir/services/mhddos.service"
  cat > "$tmp_dir/services/EnvironmentFile" <<'EOF'
[mhddos]
user-id=123
lang=ua
copies=auto
threads=8000
proxies=
ifaces=eth0 eth1
use-my-ip=0
extra-key=
source=cdss
cron-to-run=0 20 * * *
cron-to-stop=0 8 * * *
[/mhddos]
EOF
  local old_script_dir="$SCRIPT_DIR"
  SCRIPT_DIR="$tmp_dir"
  export CDSS_RUNTIME_LOADED=1
  source "$ROOT_DIR/utils/mhddos.sh"
  source "$ROOT_DIR/utils/runtime_environment.sh"
  build_mhddos_execstart_args
  assert_eq "${tmp_dir}/bin/mhddos_proxy_linux" "${CDSS_EXEC_ARGS[0]}" "mhddos builder binary first"
  local joined=" ${CDSS_EXEC_ARGS[*]} "
  [[ "$joined" == *" --ifaces eth0 eth1 "* ]] || fail "mhddos builder keeps ifaces value: ${CDSS_EXEC_ARGS[*]}"
  [[ "$joined" != *"cron-to-run"* ]] || fail "mhddos builder leaks cron keys"
  [[ "$joined" != *" --use-my-ip "* ]] || fail "mhddos builder keeps use-my-ip=0"
  export CDSS_INITD_DIR="$tmp_dir/init.d"
  assert_success generate_openrc_init_script mhddos "${CDSS_EXEC_ARGS[0]}"
  grep -q 'start-stop-daemon --start' "$tmp_dir/init.d/mhddos" || fail "openrc script missing start-stop-daemon"
  grep -q -- "--ifaces" "$tmp_dir/init.d/mhddos" || fail "openrc script missing ifaces"
  grep -q 'eth0 eth1' "$tmp_dir/init.d/mhddos" || fail "openrc script missing ifaces value"
  SCRIPT_DIR="$old_script_dir"
  unset CDSS_INITD_DIR
  rm -rf "$tmp_dir"
}

test_normalized_arch_arm
test_mhddos_builder_and_openrc
test_cdss_in_range
test_cron_bootstrap
test_distress_regenerate_order_and_cron_skip
test_transf_positional
test_escape_for_execstart
test_config_unterminated_last_line
test_cron_remove_job
test_cron_install_idempotent
test_cron_cleanup_all
test_cron_has_job_exact
test_validate_cron_schedule_ranges

echo "tests/test_audit_fixes.sh: OK"
