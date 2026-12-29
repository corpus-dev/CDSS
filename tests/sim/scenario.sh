#!/usr/bin/env bash
# Runs INSIDE `unshare -rm`. Sets up a fake host (bind-mounted /etc, /var,
# /opt, /usr/local/bin) and stub commands, then executes one scenario.
set -uo pipefail

SIM_ROOT="${SIM_ROOT:-/tmp/cdss-sim}"
REPO="${REPO:-/mnt/d/GITHUB/CDSS}"
export HOME="$SIM_ROOT/home"
export GIT_CONFIG_GLOBAL="$SIM_ROOT/home/.gitconfig"
export GIT_CONFIG_SYSTEM="/dev/null"
export PATH="$SIM_ROOT/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

mount --bind "$SIM_ROOT/etc" /etc
mount --bind "$SIM_ROOT/var" /var
mount --bind "$SIM_ROOT/opt" /opt
mount --bind "$SIM_ROOT/usr_local" /usr/local/bin
mkdir -p /var/lib/cdss /var/log /etc/systemd/system /etc/init.d

FAILURES=0
pass() { echo "  PASS: $*"; }
fail() { echo "  FAIL: $*"; FAILURES=$((FAILURES + 1)); }
check() { local desc="$1"; shift; if "$@" >/dev/null 2>&1; then pass "$desc"; else fail "$desc"; fi; }
assert_eq() { if [[ "$1" == "$2" ]]; then pass "$3"; else fail "$3: expected '$1', got '$2'"; fi; }

write_os_release() {
  local id="$1" name="$2" like="$3" version="$4"
  {
    echo "NAME=\"$name\""
    echo "VERSION_ID=\"$version\""
    echo "ID=$id"
    [[ -n "$like" ]] && echo "ID_LIKE=\"$like\""
  } > /etc/os-release
}

setup_stubs() {
  mkdir -p "$SIM_ROOT/bin" "$SIM_ROOT/state/active" "$SIM_ROOT/state/failed" "$SIM_ROOT/state/enabled"
  : > "$SIM_ROOT/state/systemctl.log"

  cat > "$SIM_ROOT/bin/systemctl" <<'EOF'
#!/usr/bin/env bash
state="${SIM_STATE:-/tmp/cdss-sim/state}"
echo "systemctl $*" >> "$state/systemctl.log"
case "${1:-}" in
  is-system-running|list-units)
    [[ "${SIM_INIT:-systemd}" == systemd ]] ;;
  is-active)
    [[ -f "$state/active/${2:-}" ]] ;;
  is-failed)
    [[ -f "$state/failed/${2:-}" ]] ;;
  enable) touch "$state/enabled/${2:-}" ;;
  disable) rm -f "$state/enabled/${2:-}" ;;
  start) touch "$state/active/${2:-}" ;;
  stop) rm -f "$state/active/${2:-}" ;;
  restart) touch "$state/active/${2:-}" ;;
  daemon-reload) : ;;
  *) : ;;
esac
EOF

  cat > "$SIM_ROOT/bin/rc-service" <<'EOF'
#!/usr/bin/env bash
state="${SIM_STATE:-/tmp/cdss-sim/state}"
case "${2:-}" in
  start) touch "$state/active/${1:-}" ;;
  stop) rm -f "$state/active/${1:-}" ;;
  restart) touch "$state/active/${1:-}" ;;
  status|is-active) [[ -f "$state/active/${1:-}" ]] ;;
  *) : ;;
esac
EOF

  cat > "$SIM_ROOT/bin/rc-update" <<'EOF'
#!/usr/bin/env bash
state="${SIM_STATE:-/tmp/cdss-sim/state}"
case "${1:-}" in
  add) touch "$state/enabled/${2:-}" ;;
  del) rm -f "$state/enabled/${2:-}" ;;
  show) [[ -f "$state/enabled/${2:-}" ]] ;;
  *) : ;;
esac
EOF

  cat > "$SIM_ROOT/bin/sv" <<'EOF'
#!/usr/bin/env bash
state="${SIM_STATE:-/tmp/cdss-sim/state}"
case "${1:-}" in
  status) [[ -f "$state/active/${2:-}" ]] ;;
  start|up) touch "$state/active/${2:-}" ;;
  stop|down) rm -f "$state/active/${2:-}" ;;
  *) : ;;
esac
EOF

  cat > "$SIM_ROOT/bin/crontab" <<'EOF'
#!/usr/bin/env bash
state="${SIM_STATE:-/tmp/cdss-sim/state}"
if [[ "${1:-}" == "-l" ]]; then
  if [[ -f "$state/crontab" ]]; then cat "$state/crontab"; else exit 1; fi
elif [[ -n "${1:-}" ]]; then
  cp "$1" "$state/crontab"
fi
EOF

  cat > "$SIM_ROOT/bin/dialog" <<'EOF'
#!/usr/bin/env bash
if [[ "${SIM_DIALOG_EXIT:-0}" != "0" ]]; then exit "$SIM_DIALOG_EXIT"; fi
case "$*" in
  *--infobox*) exit 0 ;;
  *--menu*)
    if [[ -n "${SIM_DIALOG_QUEUE:-}" && -s "$SIM_DIALOG_QUEUE" ]]; then
      head -n 1 "$SIM_DIALOG_QUEUE"
      sed -i '1d' "$SIM_DIALOG_QUEUE"
      exit 0
    fi
    exit 1 ;;
  *) exit 0 ;;
esac
EOF

  cat > "$SIM_ROOT/bin/ufw" <<'EOF'
#!/usr/bin/env bash
echo "ufw $*" >> "${SIM_STATE:-/tmp/cdss-sim/state}/ufw.log"
if [[ "${1:-}" == status ]]; then echo "Status: active"; fi
exit 0
EOF

  cat > "$SIM_ROOT/bin/firewall-cmd" <<'EOF'
#!/usr/bin/env bash
echo "firewall-cmd $*" >> "${SIM_STATE:-/tmp/cdss-sim/state}/firewall.log"
exit 0
EOF

  cat > "$SIM_ROOT/bin/docker" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF

  cat > "$SIM_ROOT/bin/uname" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "-m" ]]; then echo "${SIM_UNAME:-x86_64}"; else /usr/bin/uname "$@"; fi
EOF

  cat > "$SIM_ROOT/bin/curl" <<'EOF'
#!/usr/bin/env bash
out=""
fail=0
url=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --fail) fail=1; shift ;;
    --*) shift ;;
    -*o*) out="$2"; shift 2 ;;
    -*) shift ;;
    *) url="$1"; shift ;;
  esac
done
base="${url##*/}"
fixture="${SIM_FIXTURES:-/tmp/cdss-sim/fixtures}/$base"
if [[ "$url" == file://* ]]; then
  _p="${url#file://}"
  if [[ "$_p" == */fixtures/raw/* ]]; then
    fixture="$_p"
  fi
fi
if [[ -f "$fixture" ]]; then
  if [[ -n "$out" ]]; then cat "$fixture" > "$out"; else cat "$fixture"; fi
  exit 0
fi
if [[ "$fail" == 1 ]]; then
  if [[ -n "$out" ]]; then printf '404 Not Found' > "$out"; else printf '404 Not Found'; fi
  exit 22
fi
if [[ -n "$out" ]]; then printf '404 Not Found' > "$out"; else printf '404 Not Found'; fi
exit 0
EOF
  for pm in apt-get dnf yum pacman xbps-install apk emerge; do
    cat > "$SIM_ROOT/bin/$pm" <<'EOF'
#!/usr/bin/env bash
echo "$(basename "$0") $*" >> "${SIM_STATE:-/tmp/cdss-sim/state}/pm.log"
exit 0
EOF
  done
  chmod +x "$SIM_ROOT/bin"/*
  export SIM_STATE="$SIM_ROOT/state"
}

# Clone the origin repo into /opt/cybercorps and seed tool binaries.
seed_client() {
  export CDSS_GIT_URL="file://$SIM_ROOT/origin.git"
  git config --global user.email sim@example.com
  git config --global user.name "CDSS Sim"
  rm -rf /opt/cybercorps
  git clone --quiet "$CDSS_GIT_URL" /opt/cybercorps >/dev/null 2>&1
  cp "$SIM_ROOT/fixtures/mhddos_proxy_linux" /opt/cybercorps/bin/mhddos_proxy_linux 2>/dev/null || true
  cp "$SIM_ROOT/fixtures/distress_x86_64-unknown-linux-musl" /opt/cybercorps/bin/distress 2>/dev/null || true
  chmod +x /opt/cybercorps/bin/mhddos_proxy_linux /opt/cybercorps/bin/distress 2>/dev/null || true
}

dialog_queue() {
  export SIM_DIALOG_QUEUE="$SIM_ROOT/dialog.queue"
  printf '%s\n' "$@" > "$SIM_DIALOG_QUEUE"
}

source_cdss() {
  export SCRIPT_DIR="$REPO"
  export OSARCH="$(uname -m)"
  export RED="" GREEN="" ORANGE="" NC=""
  source "$REPO/utils/privileges.sh"
  source "$REPO/utils/platform_matrix.sh"
  source "$REPO/utils/translate.sh"
  source "$REPO/utils/definitions.sh"
  source "$REPO/utils/dialog.sh"
  source "$REPO/utils/datapatch.sh"
  source "$REPO/utils/scheduler.sh"
  source "$REPO/utils/updater.sh"
  source "$REPO/utils/runtime_environment.sh"
  source "$REPO/utils/mhddos.sh"
  source "$REPO/utils/distress.sh"
  source "$REPO/utils/x100.sh"
  sudo_or_root() { "$@"; }
  log_cdss_event() { :; }
  cdss_dialog() { echo "DIALOG: $*"; }
}

scenario_distro_matrix() {
  export SIM_INIT=systemd SIM_UNAME=x86_64
  source_cdss
  local cases=(
    "ubuntu|Ubuntu|debian|22.04|full|apt-get|debian"
    "debian|Debian GNU/Linux|debian|12|full|apt-get|debian"
    "fedora|Fedora Linux|fedora|40|full|dnf|rhel"
    "rocky|Rocky Linux|rhel|9|full|dnf|rhel"
    "almalinux|AlmaLinux|rhel|9|full|dnf|rhel"
    "ol|Oracle Linux|rhel|9|full|dnf|rhel"
    "kali|Kali GNU/Linux|debian|2024|full|apt-get|debian"
    "parrot|Parrot|debian|6|full|apt-get|debian"
    "arch|Arch Linux|arch|rolling|full|pacman|arch"
    "manjaro|Manjaro|arch|23|full|pacman|arch"
    "centos|CentOS Stream|rhel|9|full|dnf|rhel"
    "centos|CentOS Linux|rhel|9|partial|yum|rhel"
    "void|Void Linux||rolling|partial|xbps-install|void"
    "gentoo|Gentoo Linux||rolling|unsupported|emerge|gentoo"
    "alpine|Alpine Linux||3.20|partial|apk|alpine"
  )
  local c
  for c in "${cases[@]}"; do
    IFS='|' read -r id name like ver want_level want_pkg want_family <<< "$c"
    write_os_release "$id" "$name" "$like" "$ver"
    assert_eq "$want_level" "$(get_platform_support_level)" "support level for $id"
    assert_eq "$want_pkg" "$(get_package_manager)" "package manager for $id"
    assert_eq "$want_family" "$(get_distribution_family)" "family for $id"
  done
}

scenario_install_ubuntu() {
  export SIM_INIT=systemd SIM_UNAME=x86_64
  write_os_release ubuntu "Ubuntu" debian 22.04
  export CDSS_GIT_URL="file://$SIM_ROOT/origin.git"
  if ! bash "$REPO/install.sh" > "$SIM_ROOT/install.log" 2>&1; then
    cat "$SIM_ROOT/install.log"
    fail "install.sh exited non-zero on ubuntu"
    return
  fi
  check "version.txt installed" test -f /opt/cybercorps/version.txt
  check "bin/cdss executable" test -x /opt/cybercorps/bin/cdss
  check "symlink /usr/local/bin/cdss" test -L /usr/local/bin/cdss
  assert_eq "$(cat "$REPO/version.txt")" "$(cat /opt/cybercorps/version.txt)" "installed version matches repo"
  check "EnvironmentFile present" test -f /opt/cybercorps/services/EnvironmentFile
}

scenario_install_gentoo_stops() {
  export SIM_INIT=systemd SIM_UNAME=x86_64
  write_os_release gentoo "Gentoo Linux" "" rolling
  export CDSS_GIT_URL="file://$SIM_ROOT/origin.git"
  if bash "$REPO/install.sh" > "$SIM_ROOT/gentoo.log" 2>&1; then
    fail "gentoo (unsupported) install should stop"
  else
    pass "gentoo install stops"
  fi
}

scenario_update_client() {
  export SIM_INIT=systemd SIM_UNAME=x86_64
  write_os_release ubuntu "Ubuntu" debian 22.04
  export CDSS_GIT_URL="file://$SIM_ROOT/origin.git"
  git config --global user.email sim@example.com
  git config --global user.name "CDSS Sim"
  git config --global init.defaultBranch main

  # Make origin "old" (2.0.0 + custom user-id), clone it as the client.
  rm -rf /opt/cybercorps "$SIM_ROOT/work-old" "$SIM_ROOT/work-new"
  git clone --quiet "$CDSS_GIT_URL" "$SIM_ROOT/work-old" >/dev/null 2>&1
  (cd "$SIM_ROOT/work-old" && printf '2.0.0\n' > version.txt \
    && printf '\n[mhddos]\nuser-id=777\n[/mhddos]\n' >> services/EnvironmentFile \
    && git add -A && git commit -qm old && git push -q origin main)
  git clone --quiet "$CDSS_GIT_URL" /opt/cybercorps >/dev/null 2>&1
  [[ -f /opt/cybercorps/version.txt ]] || { fail "client clone missing"; return; }
  assert_eq "2.0.0" "$(cat /opt/cybercorps/version.txt)" "client starts at 2.0.0"

  # The updater reads the remote version from CDSS_RAW_BASE_URL; point the
  # curl stub at a fixture that reports the "new" version.
  export SIM_FIXTURES="$SIM_ROOT/fixtures"
  export CDSS_RAW_BASE_URL="file://$SIM_ROOT/fixtures/raw"
  mkdir -p "$SIM_ROOT/fixtures/raw"
  printf '2.0.1\n' > "$SIM_ROOT/fixtures/raw/version.txt"
  cp "$SIM_ROOT/fixtures/raw/version.txt" "$SIM_ROOT/fixtures/version.txt"

  # Advance origin to "new" (2.0.1 + upstream new key).
  git clone --quiet "$CDSS_GIT_URL" "$SIM_ROOT/work-new" >/dev/null 2>&1
  (cd "$SIM_ROOT/work-new" && printf '2.0.1\n' > version.txt \
    && printf '\n[mhddos]\nupstream-new-key=from-upstream\n[/mhddos]\n' >> services/EnvironmentFile \
    && git add -A && git commit -qm new && git push -q origin main)

  # Stale throttle timestamp so the update actually runs.
  printf 'CDSS_DEPLOYMENT_VERSION=%s\n' "$(( $(date +%s) - 600 ))" > /etc/environment

  bash /opt/cybercorps/bin/cdss --update-only > "$SIM_ROOT/update.log" 2>&1
  assert_eq "2.0.1" "$(cat /opt/cybercorps/version.txt 2>/dev/null)" "client updated to 2.0.1"
  check "updated tree matches origin HEAD" bash -c "test \"\$(git -C /opt/cybercorps rev-parse HEAD)\" = \"\$(git -C '$SIM_ROOT/work-new' rev-parse HEAD)\""
  check "custom user-id preserved after merge" grep -q '^user-id=777$' /opt/cybercorps/services/EnvironmentFile
  check "upstream new key present" grep -q '^upstream-new-key=from-upstream$' /opt/cybercorps/services/EnvironmentFile
  check "backup created" test -f /var/lib/cdss/last-update-backup/EnvironmentFile

  # Second run within throttle: no fetch, version unchanged.
  local before before_log
  before="$(cat /opt/cybercorps/version.txt)"
  bash /opt/cybercorps/bin/cdss --update-only > "$SIM_ROOT/update2.log" 2>&1
  assert_eq "$before" "$(cat /opt/cybercorps/version.txt)" "throttled run keeps version"
}

scenario_cron_jobs() {
  export SIM_INIT=systemd SIM_UNAME=x86_64
  write_os_release ubuntu "Ubuntu" debian 22.04
  source_cdss
  cron_install_job mhddos_run "0 20 * * *" "bash /opt/cybercorps/utils/mhddos.sh" || fail "first cron_install_job"
  cron_install_job mhddos_run "0 22 * * *" "bash /opt/cybercorps/utils/mhddos.sh" || fail "second cron_install_job"
  assert_eq "1" "$(grep -c '^# CDSS:mhddos_run$' "$SIM_STATE/crontab")" "one marker after two installs"
  assert_eq "1" "$(grep -c '^0 22 \* \* \* ' "$SIM_STATE/crontab")" "latest schedule kept"
  check "old schedule replaced" grep -q '^0 22' "$SIM_STATE/crontab"
  cron_install_job distress_run "0 21 * * *" "bash /opt/cybercorps/utils/distress.sh" || fail "distress cron_install_job"
  cron_remove_job mhddos_run || fail "cron_remove_job mhddos_run"
  check "mhddos job removed" bash -c "! grep -q 'mhddos_run' $SIM_STATE/crontab"
  check "distress job kept" grep -q 'CDSS:distress_run' "$SIM_STATE/crontab"
  cleanup_all_cdss_crons
  assert_eq "0" "$(wc -l < "$SIM_STATE/crontab" | tr -d ' ')" "cleanup_all empties crontab"
}

scenario_cron_entry() {
  export SIM_INIT=systemd SIM_UNAME=x86_64
  write_os_release ubuntu "Ubuntu" debian 22.04
  # Simulate a cron line: source only the tool file, call mhddos_run.
  # systemctl stub records starts; mhddos must start, others stop.
  bash -c '. /mnt/d/GITHUB/CDSS/utils/mhddos.sh && mhddos_run' > "$SIM_ROOT/cron_run.log" 2>&1
  if [[ -f "$SIM_STATE/active/mhddos" ]]; then pass "cron mhddos_run started mhddos"; else fail "cron mhddos_run did not start mhddos"; fi
  if [[ -f "$SIM_STATE/active/distress" ]]; then fail "cron mhddos_run left distress active"; else pass "cron mhddos_run stopped distress"; fi
}

scenario_service_generation() {
  export SIM_INIT=systemd SIM_UNAME=x86_64
  write_os_release ubuntu "Ubuntu" debian 22.04
  local tmp="$SIM_ROOT/gen"
  rm -rf "$tmp"; mkdir -p "$tmp/services" "$tmp/bin"
  cp "$REPO/services/mhddos.service" "$REPO/services/distress.service" "$tmp/services/"
  cat > "$tmp/services/EnvironmentFile" <<'EOF'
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
[distress]
user-id=456
use-my-ip=1
enable-icmp-flood=1
enable-packet-flood=0
disable-udp-flood=0
concurrency=4096
cron-to-run=0 20 * * *
[/distress]
EOF
  export SCRIPT_DIR="$tmp"
  export CDSS_RUNTIME_LOADED=1 RED="" GREEN="" ORANGE="" NC=""
  source "$REPO/utils/privileges.sh"
  source "$REPO/utils/platform_matrix.sh"
  source "$REPO/utils/translate.sh"
  source "$REPO/utils/definitions.sh"
  source "$REPO/utils/dialog.sh"
  source "$REPO/utils/runtime_environment.sh"
  source "$REPO/utils/mhddos.sh"
  source "$REPO/utils/distress.sh"
  sudo_or_root() { "$@"; }
  regenerate_mhddos_service_file
  regenerate_distress_service_file
  local mh_exec dist_exec
  mh_exec=$(grep '^ExecStart=' "$tmp/services/mhddos.service")
  dist_exec=$(grep '^ExecStart=' "$tmp/services/distress.service")
  [[ "$mh_exec" == *'"eth0 eth1"'* ]] && pass "mhddos ifaces quoted in ExecStart" || fail "mhddos ifaces not quoted: $mh_exec"
  [[ "$mh_exec" != *"cron-to-run"* ]] && pass "mhddos ExecStart has no cron keys" || fail "mhddos ExecStart leaked cron: $mh_exec"
  [[ "$dist_exec" == *"--user-id 456"* ]] && pass "distress user-id in ExecStart" || fail "distress user-id missing: $dist_exec"
  [[ "$dist_exec" == *"--enable-icmp-flood "* || "$dist_exec" == *"--enable-icmp-flood$" ]] && pass "distress flag-only icmp" || fail "distress icmp flag wrong: $dist_exec"
  [[ "$dist_exec" != *"enable-packet-flood"* ]] && pass "distress packet-flood=0 skipped" || fail "distress packet-flood leaked: $dist_exec"
  [[ "$dist_exec" != *"cron-to-run"* ]] && pass "distress ExecStart has no cron keys" || fail "distress ExecStart leaked cron: $dist_exec"
  check "mhddos unit still valid" validate_service_file "$tmp/services/mhddos.service" mhddos
}

scenario_openrc_generation() {
  export SIM_INIT=openrc SIM_UNAME=x86_64
  write_os_release gentoo "Gentoo Linux" "" rolling
  # Use a dedicated init dir inside the sim root.
  export CDSS_INITD_DIR="$SIM_ROOT/init.d"
  mkdir -p "$CDSS_INITD_DIR"
  local tmp="$SIM_ROOT/gen-openrc"
  rm -rf "$tmp"; mkdir -p "$tmp/services" "$tmp/bin"
  cp "$REPO/services/mhddos.service" "$tmp/services/"
  cat > "$tmp/services/EnvironmentFile" <<'EOF'
[mhddos]
user-id=99
lang=ua
copies=auto
threads=100
use-my-ip=0
source=cdss
[/mhddos]
EOF
  export SCRIPT_DIR="$tmp"
  export CDSS_RUNTIME_LOADED=1 RED="" GREEN="" ORANGE="" NC=""
  source "$REPO/utils/privileges.sh"
  source "$REPO/utils/platform_matrix.sh"
  source "$REPO/utils/translate.sh"
  source "$REPO/utils/definitions.sh"
  source "$REPO/utils/dialog.sh"
  source "$REPO/utils/runtime_environment.sh"
  source "$REPO/utils/mhddos.sh"
  sudo_or_root() { "$@"; }
  regenerate_mhddos_service_file
  check "OpenRC init script generated" test -f "$CDSS_INITD_DIR/mhddos"
  check "OpenRC script uses start-stop-daemon" grep -q 'start-stop-daemon --start' "$CDSS_INITD_DIR/mhddos"
  check "OpenRC script carries user-id" grep -q -- '--user-id' "$CDSS_INITD_DIR/mhddos"
}

scenario_repair_runtime() {
  export SIM_INIT=systemd SIM_UNAME=x86_64
  write_os_release ubuntu "Ubuntu" debian 22.04
  local tmp="$SIM_ROOT/repair"
  rm -rf "$tmp"; mkdir -p "$tmp/services" "$tmp/bin"
  cp "$REPO/services/mhddos.service" "$REPO/services/distress.service" "$tmp/services/"
  cat > "$tmp/services/EnvironmentFile" <<'EOF'
[mhddos]
user-id=1
[/mhddos]
[distress]
user-id=2
[/distress]
EOF
  export SCRIPT_DIR="$tmp"
  export CDSS_RUNTIME_LOADED=1 RED="" GREEN="" ORANGE="" NC=""
  source "$REPO/utils/privileges.sh"
  source "$REPO/utils/platform_matrix.sh"
  source "$REPO/utils/translate.sh"
  source "$REPO/utils/definitions.sh"
  source "$REPO/utils/dialog.sh"
  source "$REPO/utils/runtime_environment.sh"
  source "$REPO/utils/scheduler.sh"
  sudo_or_root() { "$@"; }
  log_cdss_event() { :; }
  touch "$SIM_STATE/active/mhddos"
  : > "$SIM_STATE/systemctl.log"
  repair_runtime > "$SIM_ROOT/repair.log" 2>&1
  # mhddos unit changes (placeholder ExecStart -> real args) -> exactly one restart.
  assert_eq "1" "$(grep -c '^systemctl restart mhddos$' "$SIM_STATE/systemctl.log")" "repair restarted changed active mhddos once"
  check "mhddos still active after repair" test -f "$SIM_STATE/active/mhddos"
  assert_eq "0" "$(grep -c '^systemctl restart distress$' "$SIM_STATE/systemctl.log" || true)" "repair did not restart distress"
  if [[ -f "$SIM_STATE/active/distress" ]]; then fail "repair started inactive distress"; else pass "repair left inactive distress inactive"; fi
}

x100_install_in_tmp() {
  local tmp="$1" fixture="$2"
  rm -rf "$tmp"; mkdir -p "$tmp/services" "$tmp/bin"
  cp "$REPO/services/"*.service "$tmp/services/"
  # Pre-seed an old tree to prove the swap preserves it on failure.
  mkdir -p "$tmp/x100-for-docker/put-your-ovpn-files-here" "$tmp/x100-for-docker/for-macOS-and-Linux-hosts"
  echo old > "$tmp/x100-for-docker/put-your-ovpn-files-here/x100-config.txt"
  echo old-script > "$tmp/x100-for-docker/for-macOS-and-Linux-hosts/custom-script-before-run.bash"
  printf 'marker' > "$tmp/x100-for-docker/for-macOS-and-Linux-hosts/run-and-auto-update.bash"
  export SCRIPT_DIR="$tmp"
  export SIM_FIXTURES="$SIM_ROOT/fixtures"
  touch "$SIM_STATE/active/docker"
  printf 'simuser\nx\n' | install_x100 > "$SIM_ROOT/x100-$fixture.log" 2>&1
  return $?
}

scenario_x100_extraction() {
  export SIM_INIT=systemd SIM_UNAME=x86_64
  write_os_release ubuntu "Ubuntu" debian 22.04
  export CDSS_RUNTIME_LOADED=1 RED="" GREEN="" ORANGE="" NC=""
  source "$REPO/utils/privileges.sh"
  source "$REPO/utils/platform_matrix.sh"
  source "$REPO/utils/translate.sh"
  source "$REPO/utils/definitions.sh"
  source "$REPO/utils/dialog.sh"
  source "$REPO/utils/runtime_environment.sh"
  source "$REPO/utils/x100.sh"
  source "$REPO/menu/ddos_tool_managment.sh"
  sudo_or_root() { "$@"; }
  docker() { return 0; }

  # Evil archive: member escapes the staging dir. Must be rejected and
  # the old tree preserved.
  cp "$SIM_ROOT/fixtures/x100-evil.tar.gz" "$SIM_ROOT/fixtures/x100-for-docker.tar.gz"
  x100_install_in_tmp "$SIM_ROOT/x100-evil" evil || true
  if [[ "$(cat "$SIM_ROOT/x100-evil/x100-for-docker/put-your-ovpn-files-here/x100-config.txt" 2>/dev/null)" == "old" ]]; then
    pass "evil archive rejected, old tree preserved"
  else
    fail "evil archive overwrote old tree"
  fi

  # Good archive: installs, writes statisticsUserId, replaces the tree.
  cp "$SIM_ROOT/fixtures/x100-good.tar.gz" "$SIM_ROOT/fixtures/x100-for-docker.tar.gz"
  if x100_install_in_tmp "$SIM_ROOT/x100-good" good; then
    pass "good archive installed"
  else
    fail "good archive install failed"
  fi
  check "good archive wrote statisticsUserId" grep -q '^statisticsUserId=simuser$' "$SIM_ROOT/x100-good/x100-for-docker/put-your-ovpn-files-here/x100-config.txt"
  check "good archive replaced old marker" bash -c "! grep -q '^old$' $SIM_ROOT/x100-good/x100-for-docker/put-your-ovpn-files-here/x100-config.txt"
}

scenario_install_matrix() {
  export SIM_UNAME=x86_64
  export CDSS_GIT_URL="file://$SIM_ROOT/origin.git"
  local cases=(
    "ubuntu|Ubuntu|debian|22.04|systemd"
    "debian|Debian GNU/Linux|debian|12|systemd"
    "fedora|Fedora Linux|fedora|40|systemd"
    "rocky|Rocky Linux|rhel|9|systemd"
    "almalinux|AlmaLinux|rhel|9|systemd"
    "ol|Oracle Linux|rhel|9|systemd"
    "kali|Kali GNU/Linux|debian|2024|systemd"
    "parrot|Parrot|debian|6|systemd"
    "arch|Arch Linux|arch|rolling|systemd"
    "manjaro|Manjaro|arch|23|systemd"
    "centos|CentOS Stream|rhel|9|systemd"
    "centos|CentOS Linux|rhel|9|systemd"
    "void|Void Linux||rolling|runit"
    "alpine|Alpine Linux||3.20|systemd"
  )
  local c id name like ver init
  for c in "${cases[@]}"; do
    IFS='|' read -r id name like ver init <<< "$c"
    export SIM_INIT="$init"
    write_os_release "$id" "$name" "$like" "$ver"
    rm -rf /opt/cybercorps "$SIM_STATE/pm.log"
    if printf '\n' | bash "$REPO/install.sh" > "$SIM_ROOT/install-$id.log" 2>&1; then
      pass "install succeeds on $id ($init)"
      check "version installed on $id" test -f /opt/cybercorps/version.txt
      check "pm index refresh logged for $id" test -s "$SIM_STATE/pm.log"
    else
      fail "install failed on $id ($init) — see install-$id.log"
      cat "$SIM_ROOT/install-$id.log" | tail -5
    fi
  done
}

scenario_pm_index_dispatch() {
  export SIM_INIT=systemd SIM_UNAME=x86_64
  source_cdss
  local cases=(
    "ubuntu|Ubuntu|debian|22.04|apt-get update|cron|cron|ufw"
    "fedora|Fedora Linux|fedora|40|dnf makecache|cronie|crond|firewalld"
    "arch|Arch Linux|arch|rolling|pacman -Sy|cronie|crond|ufw"
    "void|Void Linux||rolling|xbps-install -S|cronie|crond|ufw"
    "alpine|Alpine Linux||3.20|apk update|cronie|cronie|ufw"
    "gentoo|Gentoo Linux||rolling|emerge --sync|cronie|cronie|ufw"
  )
  local c id name like ver want want_pkg want_svc want_fw
  for c in "${cases[@]}"; do
    IFS='|' read -r id name like ver want want_pkg want_svc want_fw <<< "$c"
    write_os_release "$id" "$name" "$like" "$ver"
    rm -f "$SIM_STATE/pm.log"
    update_package_index || { fail "update_package_index failed on $id"; continue; }
    assert_eq "$want" "$(head -1 "$SIM_STATE/pm.log")" "index refresh command for $id"
    assert_eq "$want_pkg" "$(get_cron_package_name)" "cron package for $id"
    assert_eq "$want_svc" "$(get_cron_service_name)" "cron service for $id"
    assert_eq "$want_fw" "$(get_firewall_backend)" "firewall backend for $id"
  done

  # Void under runit uses the runit service name, not the systemd crond one.
  export SIM_INIT=runit
  write_os_release void "Void Linux" "" rolling
  mkdir -p /etc/runit
  mv "$SIM_ROOT/bin/rc-service" "$SIM_ROOT/bin/rc-service.off" 2>/dev/null || true
  hash -r 2>/dev/null || true
  assert_eq "cronie" "$(get_cron_service_name)" "cron service for void+runit"
  mv "$SIM_ROOT/bin/rc-service.off" "$SIM_ROOT/bin/rc-service" 2>/dev/null || true
  rm -rf /etc/runit
  export SIM_INIT=systemd
}

scenario_apt_real() {
  export SIM_INIT=systemd SIM_UNAME=x86_64
  write_os_release ubuntu "Ubuntu" debian 22.04
  rm -f "$SIM_ROOT/bin/apt-get"
  mkdir -p /etc/apt /var/lib/apt/lists/partial /var/cache/apt/archives
  mount --bind "$SIM_ROOT/apt-etc" /etc/apt
  mount --bind "$SIM_ROOT/apt-var" /var/lib/apt
  mount --bind "$SIM_ROOT/apt-cache" /var/cache/apt
  source_cdss
  if apt-get -o APT::Sandbox::User=root update >/dev/null 2>&1; then
    pass "real apt-get update succeeds"
  else
    fail "real apt-get update failed"
  fi
  check "apt lists populated" test -n "$(ls /var/lib/apt/lists/ 2>/dev/null | grep -v partial | head -1)"
}

scenario_init_matrix() {
  export SIM_UNAME=x86_64
  write_os_release ubuntu "Ubuntu" debian 22.04
  source_cdss
  local init
  for init in systemd openrc runit; do
    export SIM_INIT="$init"
    rm -rf "$SIM_STATE/active" "$SIM_STATE/enabled" "$SIM_STATE/failed"
    mkdir -p "$SIM_STATE/active" "$SIM_STATE/enabled" "$SIM_STATE/failed"
    if [[ "$init" == runit ]]; then
      mkdir -p /etc/runit
      mv "$SIM_ROOT/bin/rc-service" "$SIM_ROOT/bin/rc-service.off" 2>/dev/null || true
      mv "$SIM_ROOT/bin/rc-update" "$SIM_ROOT/bin/rc-update.off" 2>/dev/null || true
    else
      rm -rf /etc/runit
      mv "$SIM_ROOT/bin/rc-service.off" "$SIM_ROOT/bin/rc-service" 2>/dev/null || true
      mv "$SIM_ROOT/bin/rc-update.off" "$SIM_ROOT/bin/rc-update" 2>/dev/null || true
    fi
    hash -r 2>/dev/null || true
    service_start mhddos || fail "$init: service_start mhddos"
    check "$init: mhddos active after start" test -f "$SIM_STATE/active/mhddos"
    service_is_active mhddos || fail "$init: service_is_active mhddos"
    service_stop mhddos || fail "$init: service_stop mhddos"
    check "$init: mhddos inactive after stop" bash -c "! test -f $SIM_STATE/active/mhddos"
    if [[ "$init" != runit ]]; then
      service_enable mhddos || fail "$init: service_enable mhddos"
      check "$init: mhddos enabled" test -f "$SIM_STATE/enabled/mhddos"
      service_disable mhddos || fail "$init: service_disable mhddos"
      check "$init: mhddos disabled" bash -c "! test -f $SIM_STATE/enabled/mhddos"
    else
      if service_enable mhddos 2>/dev/null; then
        fail "runit: service_enable should report unsupported"
      else
        pass "runit: service_enable reports unsupported"
      fi
    fi
  done
}

scenario_arch_matrix() {
  export SIM_INIT=systemd
  write_os_release ubuntu "Ubuntu" debian 22.04
  source_cdss
  local cases=(
    "x86_64|amd64|0|0"
    "aarch64|arm64|0|0"
    "armv7l|arm32|1|0"
    "armv6l|arm32|1|0"
    "i686|386|1|1"
  )
  local c uname want_arch want_mh want_dist
  for c in "${cases[@]}"; do
    IFS='|' read -r uname want_arch want_mh want_dist <<< "$c"
    export SIM_UNAME="$uname"
    assert_eq "$want_arch" "$(get_normalized_arch)" "normalized arch for $uname"
    if tool_supports_platform mhddos debian "$want_arch" systemd; then
      [[ "$want_mh" == 0 ]] && pass "mhddos supported on $uname" || fail "mhddos should be rejected on $uname"
    else
      [[ "$want_mh" == 1 ]] && pass "mhddos rejected on $uname" || fail "mhddos should be supported on $uname"
    fi
    if tool_supports_platform distress debian "$want_arch" systemd; then
      [[ "$want_dist" == 0 ]] && pass "distress supported on $uname" || fail "distress should be rejected on $uname"
    else
      [[ "$want_dist" == 1 ]] && pass "distress rejected on $uname" || fail "distress should be supported on $uname"
    fi
  done
}

scenario_binary_download() {
  export SIM_INIT=systemd SIM_UNAME=x86_64 SIM_FIXTURES="$SIM_ROOT/fixtures"
  write_os_release ubuntu "Ubuntu" debian 22.04
  local tmp="$SIM_ROOT/dl"
  rm -rf "$tmp"; mkdir -p "$tmp/services" "$tmp/bin"
  cp "$REPO/services/"*.service "$tmp/services/"
  cp "$REPO/services/EnvironmentFile" "$tmp/services/"
  export SCRIPT_DIR="$tmp" TOOL_DIR="$tmp/bin" CDSS_RUNTIME_LOADED=1 OSARCH=x86_64 RED="" GREEN="" ORANGE="" NC=""
  source "$REPO/utils/privileges.sh"
  source "$REPO/utils/platform_matrix.sh"
  source "$REPO/utils/translate.sh"
  source "$REPO/utils/definitions.sh"
  source "$REPO/utils/dialog.sh"
  source "$REPO/utils/runtime_environment.sh"
  source "$REPO/utils/mhddos.sh"
  source "$REPO/menu/ddos_tool_managment.sh"
  sudo_or_root() { "$@"; }

  if install_mhddos > "$SIM_ROOT/dl.log" 2>&1; then
    pass "install_mhddos with ELF fixture"
  else
    fail "install_mhddos with ELF fixture"
  fi
  check "binary installed" test -x "$tmp/bin/mhddos_proxy_linux"

  mv "$SIM_ROOT/fixtures/mhddos_proxy_linux" "$SIM_ROOT/fixtures/mhddos_proxy_linux.bak"
  if install_mhddos > "$SIM_ROOT/dl404.log" 2>&1; then
    fail "install_mhddos should fail on 404"
  else
    pass "install_mhddos fails on 404"
  fi
  check "previous binary preserved after 404" test -x "$tmp/bin/mhddos_proxy_linux"
  mv "$SIM_ROOT/fixtures/mhddos_proxy_linux.bak" "$SIM_ROOT/fixtures/mhddos_proxy_linux"

  printf 'Not Found' > "$SIM_ROOT/fixtures/mhddos_proxy_linux"
  if install_mhddos > "$SIM_ROOT/dlhtml.log" 2>&1; then
    fail "install_mhddos should fail on non-ELF body"
  else
    pass "install_mhddos rejects non-ELF body"
  fi
  check "previous binary preserved after bad body" test -x "$tmp/bin/mhddos_proxy_linux"
  # Restore the ELF fixture for later scenarios.
  printf '\x7fELF\x02\x01\x01\x00fake-binary\n' > "$SIM_ROOT/fixtures/mhddos_proxy_linux"
}

scenario_menu_exit() {
  export SIM_INIT=systemd SIM_UNAME=x86_64 SIM_DIALOG_SELECT="" SIM_DIALOG_EXIT=1
  write_os_release ubuntu "Ubuntu" debian 22.04
  seed_client
  printf 'CDSS_DEPLOYMENT_VERSION=%s\n' "$(date +%s)" > /etc/environment
  if bash /opt/cybercorps/bin/cdss > "$SIM_ROOT/menu.log" 2>&1; then
    pass "cdss menu exits cleanly on cancel"
  else
    fail "cdss menu did not exit cleanly"
    tail -5 "$SIM_ROOT/menu.log"
  fi
}

scenario_uninstall() {
  export SIM_INIT=systemd SIM_UNAME=x86_64
  write_os_release ubuntu "Ubuntu" debian 22.04
  export CDSS_GIT_URL="file://$SIM_ROOT/origin.git"
  git config --global user.email sim@example.com
  git config --global user.name "CDSS Sim"
  rm -rf /opt/cybercorps
  git clone --quiet "$CDSS_GIT_URL" /opt/cybercorps >/dev/null 2>&1
  printf '# CDSS:mhddos_run\n0 20 * * * bash run\n' > "$SIM_STATE/crontab"
  bash /opt/cybercorps/bin/cdss --uninstall > "$SIM_ROOT/uninstall.log" 2>&1
  check "install dir removed" bash -c "! test -d /opt/cybercorps"
  check "symlink removed" bash -c "! test -L /usr/local/bin/cdss"
  assert_eq "0" "$(wc -l < "$SIM_STATE/crontab" 2>/dev/null | tr -d ' ')" "cron cleaned on uninstall"
}

scenario_cli_params() {
  export SIM_INIT=systemd SIM_UNAME=x86_64
  write_os_release ubuntu "Ubuntu" debian 22.04
  seed_client
  printf 'CDSS_DEPLOYMENT_VERSION=%s\n' "$(date +%s)" > /etc/environment

  if bash /opt/cybercorps/bin/cdss config > "$SIM_ROOT/cli-config.log" 2>&1; then
    pass "cdss config exits 0"
  else
    fail "cdss config failed"
  fi
  check "cdss config prints EnvironmentFile" grep -q '^\[mhddos\]' "$SIM_ROOT/cli-config.log"

  if bash /opt/cybercorps/bin/cdss --repair-runtime > "$SIM_ROOT/cli-repair.log" 2>&1; then
    pass "cdss --repair-runtime exits 0"
  else
    fail "cdss --repair-runtime failed"
  fi

  export SIM_DIALOG_EXIT=1
  if bash /opt/cybercorps/bin/cdss --bogus > "$SIM_ROOT/cli-bogus.log" 2>&1; then
    pass "cdss --bogus falls through to menu and exits"
  else
    fail "cdss --bogus failed"
  fi
  if bash /opt/cybercorps/bin/cdss --lang en > "$SIM_ROOT/cli-en.log" 2>&1; then
    pass "cdss --lang en exits"
  else
    fail "cdss --lang en failed"
  fi
  if bash /opt/cybercorps/bin/cdss --lang=en > "$SIM_ROOT/cli-en2.log" 2>&1; then
    pass "cdss --lang=en exits"
  else
    fail "cdss --lang=en failed"
  fi
}

scenario_cli_restore() {
  export SIM_INIT=systemd SIM_UNAME=x86_64
  write_os_release ubuntu "Ubuntu" debian 22.04
  seed_client
  export SIM_FIXTURES="$SIM_ROOT/fixtures"
  export CDSS_RAW_BASE_URL="file://$SIM_ROOT/fixtures/raw"
  cp "$SIM_ROOT/fixtures/raw/install.sh" "$SIM_ROOT/fixtures/install.sh"
  printf '\n[mhddos]\nuser-id=restore-test\n[/mhddos]\n' >> /opt/cybercorps/services/EnvironmentFile
  if bash /opt/cybercorps/bin/cdss --restore > "$SIM_ROOT/restore.log" 2>&1; then
    pass "cdss --restore exits 0"
  else
    fail "cdss --restore failed"
    tail -5 "$SIM_ROOT/restore.log"
  fi
  check "restored tree exists" test -f /opt/cybercorps/bin/cdss
  check "EnvironmentFile backup restored" grep -q '^user-id=restore-test$' /opt/cybercorps/services/EnvironmentFile
}

scenario_menu_navigation() {
  export SIM_INIT=systemd SIM_UNAME=x86_64
  write_os_release ubuntu "Ubuntu" debian 22.04
  seed_client
  printf 'CDSS_DEPLOYMENT_VERSION=%s\n' "$(date +%s)" > /etc/environment
  dialog_queue "DDOS" "Керування DDOS інструментами" "Повернутись назад" "Повернутись назад"
  if printf 'x' | bash /opt/cybercorps/bin/cdss > "$SIM_ROOT/menu-nav.log" 2>&1; then
    pass "menu: DDOS -> manage -> back -> back exits"
  else
    fail "menu navigation failed"
    tail -5 "$SIM_ROOT/menu-nav.log"
  fi
}

scenario_menu_tool_start_stop() {
  export SIM_INIT=systemd SIM_UNAME=x86_64
  write_os_release ubuntu "Ubuntu" debian 22.04
  seed_client
  printf 'CDSS_DEPLOYMENT_VERSION=%s\n' "$(date +%s)" > /etc/environment
  touch "$SIM_STATE/active/distress"
  dialog_queue "DDOS" "Керування DDOS інструментами" "MHDDOS" "Запуск MHDDOS" "Повернутись назад" "Повернутись назад" "Повернутись назад"
  if printf 'x' | bash /opt/cybercorps/bin/cdss > "$SIM_ROOT/menu-start.log" 2>&1; then
    pass "menu: MHDDOS start flow exits"
  else
    fail "menu: MHDDOS start flow failed"
    tail -5 "$SIM_ROOT/menu-start.log"
  fi
  check "mhddos started via menu" test -f "$SIM_STATE/active/mhddos"
  check "distress stopped by mhddos_run" bash -c "! test -f $SIM_STATE/active/distress"
}

scenario_menu_autoload() {
  export SIM_INIT=systemd SIM_UNAME=x86_64
  write_os_release ubuntu "Ubuntu" debian 22.04
  seed_client
  printf 'CDSS_DEPLOYMENT_VERSION=%s\n' "$(date +%s)" > /etc/environment
  dialog_queue "DDOS" "Керування DDOS інструментами" "Налаштування автозапуску" "Увімкнути автозапуск MHDDOS" "Повернутись назад" "Повернутись назад" "Повернутись назад"
  if printf 'x' | bash /opt/cybercorps/bin/cdss > "$SIM_ROOT/menu-auto.log" 2>&1; then
    pass "menu: autostart enable flow exits"
  else
    fail "menu: autostart enable flow failed"
    tail -5 "$SIM_ROOT/menu-auto.log"
  fi
  check "mhddos enabled via menu" test -f "$SIM_STATE/enabled/mhddos"
  check "systemd symlink created" test -L /etc/systemd/system/mhddos.service
}

scenario_menu_security() {
  export SIM_INIT=systemd SIM_UNAME=x86_64
  write_os_release ubuntu "Ubuntu" debian 22.04
  seed_client
  printf 'CDSS_DEPLOYMENT_VERSION=%s\n' "$(date +%s)" > /etc/environment
  dialog_queue "Налаштування безпеки" "Встановлення захисту" "Налаштування захисту" "Налаштувати фаєрвол" "Повернутись назад"
  if printf 'x' | bash /opt/cybercorps/bin/cdss > "$SIM_ROOT/menu-sec.log" 2>&1; then
    pass "menu: security install flow exits"
  else
    fail "menu: security install flow failed"
    tail -5 "$SIM_ROOT/menu-sec.log"
  fi
  check "ufw configured via menu" grep -q 'default deny incoming' "$SIM_STATE/ufw.log"
  check "ufw enabled via menu" grep -q -- '--force enable' "$SIM_STATE/ufw.log"
}

scenario_menu_configure_mhddos() {
  export SIM_INIT=systemd SIM_UNAME=x86_64
  write_os_release ubuntu "Ubuntu" debian 22.04
  seed_client
  printf 'CDSS_DEPLOYMENT_VERSION=%s\n' "$(date +%s)" > /etc/environment
  dialog_queue "DDOS" "Керування DDOS інструментами" "MHDDOS" "Налаштування MHDDOS" "Повернутись назад" "Повернутись назад" "Повернутись назад"
  # configure_mhddos reads 8 prompts in order; feed valid values.
  printf '4242\nua\nauto\n0\n1234\n\n\neth0\n' | bash /opt/cybercorps/bin/cdss > "$SIM_ROOT/menu-cfg.log" 2>&1
  check "configure wrote user-id" grep -q '^user-id=4242$' /opt/cybercorps/services/EnvironmentFile
  check "configure wrote threads" grep -q '^threads=1234$' /opt/cybercorps/services/EnvironmentFile
  check "configure wrote ifaces" grep -q '^ifaces=eth0$' /opt/cybercorps/services/EnvironmentFile
  check "configure regenerated ExecStart" grep -q -- '--user-id 4242' /opt/cybercorps/services/mhddos.service
}

scenario_menu_scheduler() {
  export SIM_INIT=systemd SIM_UNAME=x86_64
  write_os_release ubuntu "Ubuntu" debian 22.04
  seed_client
  printf 'CDSS_DEPLOYMENT_VERSION=%s\n' "$(date +%s)" > /etc/environment
  dialog_queue "DDOS" "Керування DDOS інструментами" "Налаштування автозапуску" "Керування розкладом MHDDOS" "Так" "Повернутись назад" "Повернутись назад" "Повернутись назад"
  # mhddos_configure_scheduler reads cron-to-run then cron-to-stop.
  printf '0 20 * * *\n0 8 * * *\n' | bash /opt/cybercorps/bin/cdss > "$SIM_ROOT/menu-sched.log" 2>&1
  check "schedule stored in config" grep -q '^cron-to-run=0 20 \* \* \*$' /opt/cybercorps/services/EnvironmentFile
  check "run job installed" grep -q '^# CDSS:mhddos_run$' "$SIM_STATE/crontab"
  check "stop job installed" grep -q '^# CDSS:mhddos_stop$' "$SIM_STATE/crontab"
}

scenario_auto_install() {
  export SIM_INIT=systemd SIM_UNAME=x86_64 SIM_FIXTURES="$SIM_ROOT/fixtures"
  write_os_release ubuntu "Ubuntu" debian 22.04
  seed_client
  printf 'CDSS_DEPLOYMENT_VERSION=%s\n' "$(date +%s)" > /etc/environment
  if printf 'x' | bash /opt/cybercorps/bin/cdss --auto-install > "$SIM_ROOT/auto.log" 2>&1; then
    pass "cdss --auto-install exits 0"
  else
    fail "cdss --auto-install failed"
    tail -8 "$SIM_ROOT/auto.log"
  fi
  check "distress binary installed by --auto-install" test -x /opt/cybercorps/bin/distress
  check "mhddos binary installed by --auto-install" test -x /opt/cybercorps/bin/mhddos_proxy_linux
  check "mhddos started by --auto-install" test -f "$SIM_STATE/active/mhddos"
  check "port-range file written" test -f /etc/sysctl.d/99-cdss-port-range.conf
}

scenario_menu_distress_config() {
  export SIM_INIT=systemd SIM_UNAME=x86_64
  write_os_release ubuntu "Ubuntu" debian 22.04
  seed_client
  printf 'CDSS_DEPLOYMENT_VERSION=%s\n' "$(date +%s)" > /etc/environment
  dialog_queue "DDOS" "Керування DDOS інструментами" "DISTRESS" "Налаштування DISTRESS" "Повернутись назад" "Повернутись назад" "Повернутись назад"
  # configure_distress with use-my-ip=0: user-id, use-my-ip, use-tor, concurrency, proxies, interface
  printf '5555\n0\n10\n4096\n\neth0\n' | bash /opt/cybercorps/bin/cdss > "$SIM_ROOT/menu-dist-cfg.log" 2>&1
  check "distress configure wrote user-id" grep -q '^user-id=5555$' /opt/cybercorps/services/EnvironmentFile
  check "distress configure wrote concurrency" grep -q '^concurrency=4096$' /opt/cybercorps/services/EnvironmentFile
  check "distress configure regenerated ExecStart" grep -q -- '--user-id 5555' /opt/cybercorps/services/distress.service
}

scenario_menu_x100_start() {
  export SIM_INIT=systemd SIM_UNAME=x86_64
  write_os_release ubuntu "Ubuntu" debian 22.04
  seed_client
  mkdir -p /opt/cybercorps/x100-for-docker/put-your-ovpn-files-here
  printf 'statisticsUserId=\n' > /opt/cybercorps/x100-for-docker/put-your-ovpn-files-here/x100-config.txt
  printf 'CDSS_DEPLOYMENT_VERSION=%s\n' "$(date +%s)" > /etc/environment
  dialog_queue "DDOS" "Керування DDOS інструментами" "X100" "Запуск X100" "Повернутись назад" "Повернутись назад" "Повернутись назад"
  if printf 'x' | bash /opt/cybercorps/bin/cdss > "$SIM_ROOT/menu-x100.log" 2>&1; then
    pass "menu: X100 start flow exits"
  else
    fail "menu: X100 start flow failed"
    tail -5 "$SIM_ROOT/menu-x100.log"
  fi
  check "x100 started via menu" test -f "$SIM_STATE/active/x100"
  check "mhddos stopped by x100_run" bash -c "! test -f $SIM_STATE/active/mhddos"
}

scenario_menu_ddos_install() {
  export SIM_INIT=systemd SIM_UNAME=x86_64 SIM_FIXTURES="$SIM_ROOT/fixtures"
  write_os_release ubuntu "Ubuntu" debian 22.04
  seed_client
  printf 'CDSS_DEPLOYMENT_VERSION=%s\n' "$(date +%s)" > /etc/environment
  rm -f /opt/cybercorps/bin/mhddos_proxy_linux /opt/cybercorps/bin/distress
  dialog_queue "DDOS" "Встановити DDOS інструменти"
  if printf '7777\n' | bash /opt/cybercorps/bin/cdss > "$SIM_ROOT/menu-install.log" 2>&1; then
    pass "menu: DDOS install flow exits"
  else
    fail "menu: DDOS install flow failed"
    tail -5 "$SIM_ROOT/menu-install.log"
  fi
  check "mhddos installed via DDOS menu" test -x /opt/cybercorps/bin/mhddos_proxy_linux
  check "distress installed via DDOS menu" test -x /opt/cybercorps/bin/distress
  check "user-id written by DDOS menu" grep -q '^user-id=7777$' /opt/cybercorps/services/EnvironmentFile
}

scenario_menu_main_buttons() {
  export SIM_INIT=systemd SIM_UNAME=x86_64
  write_os_release ubuntu "Ubuntu" debian 22.04
  seed_client
  printf 'CDSS_DEPLOYMENT_VERSION=%s\n' "$(date +%s)" > /etc/environment
  touch /var/log/cdss.log
  dialog_queue "Статус атаки" "Розширення портів"
  if printf 'x' | bash /opt/cybercorps/bin/cdss > "$SIM_ROOT/menu-main.log" 2>&1; then
    pass "main menu: status + ports flow exits"
  else
    fail "main menu: status + ports flow failed"
    tail -5 "$SIM_ROOT/menu-main.log"
  fi
  check "port-range file written via main menu" test -f /etc/sysctl.d/99-cdss-port-range.conf
}

scenario_menu_manage_status_stop() {
  export SIM_INIT=systemd SIM_UNAME=x86_64
  write_os_release ubuntu "Ubuntu" debian 22.04
  seed_client
  printf 'CDSS_DEPLOYMENT_VERSION=%s\n' "$(date +%s)" > /etc/environment
  touch /var/log/cdss.log "$SIM_STATE/active/mhddos"
  dialog_queue "DDOS" "Керування DDOS інструментами" "Статус атаки" "Зупинити атаку" "Повернутись назад" "Повернутись назад" "Повернутись назад"
  if printf 'x' | bash /opt/cybercorps/bin/cdss > "$SIM_ROOT/menu-mstop.log" 2>&1; then
    pass "manage: status + stop flow exits"
  else
    fail "manage: status + stop flow failed"
    tail -5 "$SIM_ROOT/menu-mstop.log"
  fi
  check "mhddos stopped via manage menu" bash -c "! test -f $SIM_STATE/active/mhddos"
}

scenario_menu_mhddos_stop_status() {
  export SIM_INIT=systemd SIM_UNAME=x86_64
  write_os_release ubuntu "Ubuntu" debian 22.04
  seed_client
  printf 'CDSS_DEPLOYMENT_VERSION=%s\n' "$(date +%s)" > /etc/environment
  touch "$SIM_STATE/active/mhddos"
  dialog_queue "DDOS" "Керування DDOS інструментами" "MHDDOS" "Зупинка MHDDOS" "Статус MHDDOS" "Повернутись назад" "Повернутись назад" "Повернутись назад"
  if printf 'xx' | bash /opt/cybercorps/bin/cdss > "$SIM_ROOT/menu-mstop2.log" 2>&1; then
    pass "MHDDOS: stop + status flow exits"
  else
    fail "MHDDOS: stop + status flow failed"
    tail -5 "$SIM_ROOT/menu-mstop2.log"
  fi
  check "mhddos stopped via initiate menu" bash -c "! test -f $SIM_STATE/active/mhddos"
}

scenario_menu_distress_start_stop_status() {
  export SIM_INIT=systemd SIM_UNAME=x86_64
  write_os_release ubuntu "Ubuntu" debian 22.04
  seed_client
  printf 'CDSS_DEPLOYMENT_VERSION=%s\n' "$(date +%s)" > /etc/environment
  dialog_queue "DDOS" "Керування DDOS інструментами" "DISTRESS" "Запуск DISTRESS" "Зупинка DISTRESS" "Статус DISTRESS" "Повернутись назад" "Повернутись назад" "Повернутись назад"
  if printf 'xxx' | bash /opt/cybercorps/bin/cdss > "$SIM_ROOT/menu-dist.log" 2>&1; then
    pass "DISTRESS: start + stop + status flow exits"
  else
    fail "DISTRESS: start + stop + status flow failed"
    tail -5 "$SIM_ROOT/menu-dist.log"
  fi
  check "distress stopped at end of flow" bash -c "! test -f $SIM_STATE/active/distress"
}

scenario_menu_x100_stop_config() {
  export SIM_INIT=systemd SIM_UNAME=x86_64
  write_os_release ubuntu "Ubuntu" debian 22.04
  seed_client
  mkdir -p /opt/cybercorps/x100-for-docker/put-your-ovpn-files-here
  printf 'statisticsUserId=\ninitialDistressScale=\nignoreBundledFreeVpn=\n' \
    > /opt/cybercorps/x100-for-docker/put-your-ovpn-files-here/x100-config.txt
  printf 'CDSS_DEPLOYMENT_VERSION=%s\n' "$(date +%s)" > /etc/environment
  touch "$SIM_STATE/active/x100"
  dialog_queue "DDOS" "Керування DDOS інструментами" "X100" "Зупинка X100" "Налаштування X100" "Повернутись назад" "Повернутись назад" "Повернутись назад"
  printf 'x9999\n9999\n' | bash /opt/cybercorps/bin/cdss > "$SIM_ROOT/menu-x100cfg.log" 2>&1
  check "x100 stopped via initiate menu" bash -c "! test -f $SIM_STATE/active/x100"
  check "x100 configure wrote statisticsUserId" grep -q '^statisticsUserId=9999$' /opt/cybercorps/x100-for-docker/put-your-ovpn-files-here/x100-config.txt
  check "x100 configure wrote scale" grep -q '^initialDistressScale=9999$' /opt/cybercorps/x100-for-docker/put-your-ovpn-files-here/x100-config.txt
}

scenario_menu_x100_not_installed() {
  export SIM_INIT=systemd SIM_UNAME=x86_64
  write_os_release ubuntu "Ubuntu" debian 22.04
  seed_client
  printf 'CDSS_DEPLOYMENT_VERSION=%s\n' "$(date +%s)" > /etc/environment
  dialog_queue "DDOS" "Керування DDOS інструментами" "X100" "Ні" "Повернутись назад" "Повернутись назад"
  if printf 'x' | bash /opt/cybercorps/bin/cdss > "$SIM_ROOT/menu-x100no.log" 2>&1; then
    pass "X100 not installed: Ні returns to manage"
  else
    fail "X100 not installed: Ні flow failed"
    tail -5 "$SIM_ROOT/menu-x100no.log"
  fi
  check "x100 still not installed" bash -c "! test -d /opt/cybercorps/x100-for-docker"
}

scenario_menu_autoload_schedule_distress() {
  export SIM_INIT=systemd SIM_UNAME=x86_64
  write_os_release ubuntu "Ubuntu" debian 22.04
  seed_client
  printf 'CDSS_DEPLOYMENT_VERSION=%s\n' "$(date +%s)" > /etc/environment
  dialog_queue "DDOS" "Керування DDOS інструментами" "Налаштування автозапуску" "Увімкнути автозапуск DISTRESS" "Керування розкладом DISTRESS" "Так" "Вимкнути автозапуск DISTRESS" "Повернутись назад" "Повернутись назад" "Повернутись назад"
  if [[ -n "${SIM_DEBUG:-}" ]]; then
    printf '0 21 * * *\n0 9 * * *\n' | bash -x /opt/cybercorps/bin/cdss > "$SIM_ROOT/menu-auto-dist.log" 2>&1
  else
    printf '0 21 * * *\n0 9 * * *\n' | bash /opt/cybercorps/bin/cdss > "$SIM_ROOT/menu-auto-dist.log" 2>&1
  fi
  check "distress run job installed" grep -q '^# CDSS:distress_run$' "$SIM_STATE/crontab"
  check "distress stop job installed" grep -q '^# CDSS:distress_stop$' "$SIM_STATE/crontab"
  check "distress disabled at end of flow" bash -c "! test -f $SIM_STATE/enabled/distress"
}

scenario_menu_autoload_schedule_x100() {
  export SIM_INIT=systemd SIM_UNAME=x86_64
  write_os_release ubuntu "Ubuntu" debian 22.04
  seed_client
  mkdir -p /opt/cybercorps/x100-for-docker/put-your-ovpn-files-here
  printf 'statisticsUserId=\n' > /opt/cybercorps/x100-for-docker/put-your-ovpn-files-here/x100-config.txt
  printf 'CDSS_DEPLOYMENT_VERSION=%s\n' "$(date +%s)" > /etc/environment
  dialog_queue "DDOS" "Керування DDOS інструментами" "Налаштування автозапуску" "Увімкнути автозапуск X100" "Керування розкладом X100" "Так" "Вимкнути автозапуск X100" "Повернутись назад" "Повернутись назад" "Повернутись назад"
  if [[ -n "${SIM_DEBUG:-}" ]]; then
    printf '0 21 * * *\n0 9 * * *\n' | bash -x /opt/cybercorps/bin/cdss > "$SIM_ROOT/menu-auto-x100.log" 2>&1
  else
    printf '0 21 * * *\n0 9 * * *\n' | bash /opt/cybercorps/bin/cdss > "$SIM_ROOT/menu-auto-x100.log" 2>&1
  fi
  check "x100 run job installed" grep -q '^# CDSS:x100_run$' "$SIM_STATE/crontab"
  check "x100 stop job installed" grep -q '^# CDSS:x100_stop$' "$SIM_STATE/crontab"
  check "x100 disabled at end of flow" bash -c "! test -f $SIM_STATE/enabled/x100"
}

scenario_menu_security_variants() {
  export SIM_INIT=systemd SIM_UNAME=x86_64
  write_os_release ubuntu "Ubuntu" debian 22.04
  seed_client
  printf 'CDSS_DEPLOYMENT_VERSION=%s\n' "$(date +%s)" > /etc/environment
  mkdir -p /etc/fail2ban
  printf '[sshd]\n' > /etc/fail2ban/jail.conf
  touch "$SIM_STATE/active/fail2ban" "$SIM_STATE/enabled/fail2ban"
  # ufw stub reports active -> menu offers Вимкнути фаєрвол.
  dialog_queue "Налаштування безпеки" "Налаштування захисту" "Вимкнути фаєрвол" "Налаштування захисту" "Вимкнути захист від брутфорсу" "Налаштування захисту" "Налаштувати Fail2ban" "Повернутись назад"
  if printf 'x' | bash /opt/cybercorps/bin/cdss > "$SIM_ROOT/menu-sec2.log" 2>&1; then
    pass "security variants flow exits"
  else
    fail "security variants flow failed"
    tail -5 "$SIM_ROOT/menu-sec2.log"
  fi
  check "ufw disabled via menu" grep -q -- '--force disable' "$SIM_STATE/ufw.log"
  check "fail2ban disabled via menu" bash -c "! test -f $SIM_STATE/enabled/fail2ban"
  check "fail2ban jail file written" test -f /etc/fail2ban/jail.d/cdss-ssh.conf
}

finish() {
  echo "scenario $1: $FAILURES failure(s)"
  [[ "$FAILURES" -eq 0 ]]
}

setup_stubs
case "${1:-}" in
  distro_matrix) scenario_distro_matrix; finish distro_matrix ;;
  install_ubuntu) scenario_install_ubuntu; finish install_ubuntu ;;
  install_gentoo) scenario_install_gentoo_stops; finish install_gentoo ;;
  update_client) scenario_update_client; finish update_client ;;
  cron_jobs) scenario_cron_jobs; finish cron_jobs ;;
  cron_entry) scenario_cron_entry; finish cron_entry ;;
  service_generation) scenario_service_generation; finish service_generation ;;
  openrc_generation) scenario_openrc_generation; finish openrc_generation ;;
  repair_runtime) scenario_repair_runtime; finish repair_runtime ;;
  x100_extraction) scenario_x100_extraction; finish x100_extraction ;;
  install_matrix) scenario_install_matrix; finish install_matrix ;;
  pm_index_dispatch) scenario_pm_index_dispatch; finish pm_index_dispatch ;;
  apt_real) scenario_apt_real; finish apt_real ;;
  init_matrix) scenario_init_matrix; finish init_matrix ;;
  arch_matrix) scenario_arch_matrix; finish arch_matrix ;;
  binary_download) scenario_binary_download; finish binary_download ;;
  menu_exit) scenario_menu_exit; finish menu_exit ;;
  uninstall) scenario_uninstall; finish uninstall ;;
  cli_params) scenario_cli_params; finish cli_params ;;
  cli_restore) scenario_cli_restore; finish cli_restore ;;
  menu_navigation) scenario_menu_navigation; finish menu_navigation ;;
  menu_tool_start_stop) scenario_menu_tool_start_stop; finish menu_tool_start_stop ;;
  menu_autoload) scenario_menu_autoload; finish menu_autoload ;;
  menu_security) scenario_menu_security; finish menu_security ;;
  menu_configure_mhddos) scenario_menu_configure_mhddos; finish menu_configure_mhddos ;;
  menu_scheduler) scenario_menu_scheduler; finish menu_scheduler ;;
  auto_install) scenario_auto_install; finish auto_install ;;
  menu_distress_config) scenario_menu_distress_config; finish menu_distress_config ;;
  menu_x100_start) scenario_menu_x100_start; finish menu_x100_start ;;
  menu_ddos_install) scenario_menu_ddos_install; finish menu_ddos_install ;;
  menu_main_buttons) scenario_menu_main_buttons; finish menu_main_buttons ;;
  menu_manage_status_stop) scenario_menu_manage_status_stop; finish menu_manage_status_stop ;;
  menu_mhddos_stop_status) scenario_menu_mhddos_stop_status; finish menu_mhddos_stop_status ;;
  menu_distress_start_stop_status) scenario_menu_distress_start_stop_status; finish menu_distress_start_stop_status ;;
  menu_x100_stop_config) scenario_menu_x100_stop_config; finish menu_x100_stop_config ;;
  menu_x100_not_installed) scenario_menu_x100_not_installed; finish menu_x100_not_installed ;;
  menu_autoload_schedule_distress) scenario_menu_autoload_schedule_distress; finish menu_autoload_schedule_distress ;;
  menu_autoload_schedule_x100) scenario_menu_autoload_schedule_x100; finish menu_autoload_schedule_x100 ;;
  menu_security_variants) scenario_menu_security_variants; finish menu_security_variants ;;
  *) echo "unknown scenario: ${1:-}" >&2; exit 2 ;;
esac
