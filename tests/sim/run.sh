#!/usr/bin/env bash
# Host-side simulation driver: builds a fake-host root + fixtures, then runs
# each scenario inside `unshare -rm` (fake /etc, /var, /opt, /usr/local/bin,
# stub systemctl/rc-service/sv/crontab/dialog/curl/uname).
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
SIM_ROOT="${SIM_ROOT:-/tmp/cdss-sim}"
export SIM_ROOT REPO

rm -rf "$SIM_ROOT"
mkdir -p "$SIM_ROOT"/{etc,var,opt,usr_local,home,bin,fixtures,state}
cp /etc/passwd /etc/group /etc/hostname /etc/resolv.conf "$SIM_ROOT/etc/" 2>/dev/null || true
echo 'cdss:x:991:991:CDSS service:/var/lib/cdss:/usr/sbin/nologin' >> "$SIM_ROOT/etc/passwd"
echo 'cdss:x:991:' >> "$SIM_ROOT/etc/group"
echo 'root:x:0:root' >> "$SIM_ROOT/etc/group" 2>/dev/null || true

# Origin repo: bare clone of the current working tree (HEAD).
git clone --bare --quiet "$REPO" "$SIM_ROOT/origin.git"

# Raw-content fixture tree (CDSS_RAW_BASE_URL) for --restore bootstrap.
mkdir -p "$SIM_ROOT/fixtures/raw"
(cd "$REPO" && tar cf - --exclude=.git .) | (cd "$SIM_ROOT/fixtures/raw" && tar xf -)

# Real apt dirs for the apt_real scenario (bind-mounted inside the namespace).
mkdir -p "$SIM_ROOT/apt-etc" "$SIM_ROOT/apt-var/lists/partial" "$SIM_ROOT/apt-cache/archives"
cp -a /etc/apt/. "$SIM_ROOT/apt-etc/" 2>/dev/null || true

# ELF fixture binary (magic 7f454c46) and a plain-text "not a binary".
printf '\x7fELF\x02\x01\x01\x00fake-binary\n' > "$SIM_ROOT/fixtures/mhddos_proxy_linux"
printf '\x7fELF\x02\x01\x01\x00fake-binary\n' > "$SIM_ROOT/fixtures/distress_x86_64-unknown-linux-musl"
printf '\x7fELF\x02\x01\x01\x00fake-binary\n' > "$SIM_ROOT/fixtures/distress_aarch64-unknown-linux-musl"
printf '\x7fELF\x02\x01\x01\x00fake-binary\n' > "$SIM_ROOT/fixtures/distress_arm-unknown-linux-musleabi"
printf 'Not Found' > "$SIM_ROOT/fixtures/html404"

# X100 archive fixtures: good tree and an evil one with a ../ member.
mkdir -p "$SIM_ROOT/x100-src/x100-for-docker/put-your-ovpn-files-here/FreeAndSlowVpn" \
         "$SIM_ROOT/x100-src/x100-for-docker/for-macOS-and-Linux-hosts"
printf 'statisticsUserId=\ndockerInteractiveConfiguration=1\n' \
  > "$SIM_ROOT/x100-src/x100-for-docker/put-your-ovpn-files-here/x100-config.txt"
echo '#!/bin/bash' > "$SIM_ROOT/x100-src/x100-for-docker/for-macOS-and-Linux-hosts/run-and-auto-update.bash"
echo '#!/bin/bash' > "$SIM_ROOT/x100-src/x100-for-docker/for-macOS-and-Linux-hosts/stop.bash"
echo '#!/bin/bash' > "$SIM_ROOT/x100-src/x100-for-docker/put-your-ovpn-files-here/FreeAndSlowVpn/generate-vpngate.bash"
tar -czf "$SIM_ROOT/fixtures/x100-good.tar.gz" -C "$SIM_ROOT/x100-src" x100-for-docker
mkdir -p "$SIM_ROOT/x100-evil-src"
echo evil > "$SIM_ROOT/x100-evil-src/evil.txt"
tar -czf "$SIM_ROOT/fixtures/x100-evil.tar.gz" -C "$SIM_ROOT/x100-evil-src" --transform 's|^evil.txt|../evil.txt|' evil.txt 2>/dev/null \
  || (cd "$SIM_ROOT/x100-evil-src" && tar -czf "$SIM_ROOT/fixtures/x100-evil.tar.gz" ../evil.txt 2>/dev/null; true)
tar tzf "$SIM_ROOT/fixtures/x100-evil.tar.gz" | grep -q '\.\./evil.txt' || {
  echo "WARNING: evil tar member not ../evil.txt:"; tar tzf "$SIM_ROOT/fixtures/x100-evil.tar.gz"; }

FAILED=0
run_scenario() {
  echo "=== scenario: $1 ==="
  if unshare -rm bash "$REPO/tests/sim/scenario.sh" "$1"; then
    echo "--- $1: OK"
  else
    echo "--- $1: FAILED"
    FAILED=1
  fi
  if ! git -C "$REPO" diff --quiet -- services/; then
    echo "--- WARNING: scenario $1 dirtied services/ templates"
    git -C "$REPO" checkout -- services/
  fi
}

run_scenario distro_matrix
run_scenario install_ubuntu
run_scenario install_gentoo
run_scenario update_client
run_scenario cron_jobs
run_scenario cron_entry
run_scenario service_generation
run_scenario openrc_generation
run_scenario repair_runtime
run_scenario x100_extraction
run_scenario install_matrix
run_scenario pm_index_dispatch
run_scenario apt_real
run_scenario init_matrix
run_scenario arch_matrix
run_scenario binary_download
run_scenario menu_exit
run_scenario uninstall
run_scenario cli_params
run_scenario cli_restore
run_scenario menu_navigation
run_scenario menu_tool_start_stop
run_scenario menu_autoload
run_scenario menu_security
run_scenario menu_configure_mhddos
run_scenario menu_scheduler
run_scenario auto_install
run_scenario menu_distress_config
run_scenario menu_x100_start
run_scenario menu_ddos_install
run_scenario menu_main_buttons
run_scenario menu_manage_status_stop
run_scenario menu_mhddos_stop_status
run_scenario menu_distress_start_stop_status
run_scenario menu_x100_stop_config
run_scenario menu_x100_not_installed
run_scenario menu_autoload_schedule_distress
run_scenario menu_autoload_schedule_x100
run_scenario menu_security_variants

echo "=== systemd_verify (real systemd-analyze) ==="
if bash "$REPO/tests/sim/systemd_verify.sh"; then
  echo "--- systemd_verify: OK"
else
  echo "--- systemd_verify: FAILED"
  FAILED=1
fi

if [[ "$FAILED" -eq 0 ]]; then
  echo "tests/sim/run.sh: OK"
else
  echo "tests/sim/run.sh: FAILED"
  exit 1
fi
