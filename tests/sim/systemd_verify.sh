#!/usr/bin/env bash
# Host-side: regenerate service units from a fixture config and verify
# them with the REAL systemd-analyze (no namespace, no stubs).
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
SIM_TMP="$(mktemp -d)"
export SCRIPT_DIR="$SIM_TMP"
export OSARCH="x86_64"
export CDSS_RUNTIME_LOADED=1
export RED="" GREEN="" ORANGE="" NC=""

mkdir -p "$SIM_TMP/services" "$SIM_TMP/bin" "$SIM_TMP/x100-for-docker/for-macOS-and-Linux-hosts" "$SIM_TMP/x100-for-docker/put-your-ovpn-files-here"
cp "$REPO/services/"*.service "$SIM_TMP/services/"
printf '#!/bin/bash\nexit 0\n' > "$SIM_TMP/bin/mhddos_proxy_linux"
printf '#!/bin/bash\nexit 0\n' > "$SIM_TMP/bin/distress"
printf '#!/bin/bash\nexit 0\n' > "$SIM_TMP/x100-for-docker/for-macOS-and-Linux-hosts/run-and-auto-update.bash"
printf '#!/bin/bash\nexit 0\n' > "$SIM_TMP/x100-for-docker/for-macOS-and-Linux-hosts/stop.bash"
chmod +x "$SIM_TMP/bin/"* "$SIM_TMP/x100-for-docker/for-macOS-and-Linux-hosts/"*
cat > "$SIM_TMP/services/EnvironmentFile" <<'EOF'
[mhddos]
user-id=123
lang=ua
copies=auto
threads=8000
proxies=
ifaces=eth0 eth1
use-my-ip=0
source=cdss
[/mhddos]
[distress]
user-id=456
use-my-ip=1
enable-icmp-flood=1
concurrency=4096
[/distress]
EOF

source "$REPO/utils/privileges.sh"
source "$REPO/utils/platform_matrix.sh"
source "$REPO/utils/translate.sh"
source "$REPO/utils/definitions.sh"
source "$REPO/utils/runtime_environment.sh"
source "$REPO/utils/mhddos.sh"
source "$REPO/utils/distress.sh"
source "$REPO/utils/x100.sh"
sudo_or_root() { "$@"; }
get_init_system() { echo systemd; }
service_daemon_reload() { return 0; }

regenerate_mhddos_service_file
regenerate_distress_service_file
regenerate_x100_service_file

FAILED=0
for unit in mhddos distress x100; do
  if systemd-analyze verify "$SIM_TMP/services/$unit.service" > "/tmp/cdss-verify-$unit.log" 2>&1; then
    echo "PASS: systemd-analyze verify $unit.service"
  else
    echo "FAIL: systemd-analyze verify $unit.service"
    cat "/tmp/cdss-verify-$unit.log"
    FAILED=1
  fi
done

case "$SIM_TMP" in
  /tmp/*) rm -rf "$SIM_TMP" ;;
esac
[[ "$FAILED" -eq 0 ]] && echo "tests/sim/systemd_verify.sh: OK" || echo "tests/sim/systemd_verify.sh: FAILED"
exit "$FAILED"
