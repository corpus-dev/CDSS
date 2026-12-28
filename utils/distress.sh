# shellcheck shell=bash
set -uo pipefail

# Cron entries source this file directly, so load the helpers the *_run /
# *_stop functions depend on when bin/cdss has not already done so.
if [[ -z "${CDSS_RUNTIME_LOADED:-}" ]]; then
  if [[ -z "${SCRIPT_DIR:-}" || ! -f "$SCRIPT_DIR/utils/privileges.sh" ]]; then
    export SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
  fi
  export TOOL_DIR="${TOOL_DIR:-$SCRIPT_DIR/bin}"
  export OSARCH="${OSARCH:-$(uname -m)}"
  export CDSS_RUNTIME_LOADED=1
  source "$SCRIPT_DIR/utils/privileges.sh"
  source "$SCRIPT_DIR/utils/platform_matrix.sh"
  source "$SCRIPT_DIR/utils/translate.sh"
  source "$SCRIPT_DIR/utils/dialog.sh"
  source "$SCRIPT_DIR/utils/definitions.sh"
  source "$SCRIPT_DIR/utils/scheduler.sh"
  source "$SCRIPT_DIR/utils/runtime_environment.sh"
  if [[ "${CDSS_LANG:-}" == "en" && -f "$SCRIPT_DIR/i18n/en.sh" ]]; then
    source "$SCRIPT_DIR/i18n/en.sh"
  fi
fi

install_distress() {
    local dist_family
    dist_family=$(get_distribution_family)
    local arch
    arch=$(get_normalized_arch)
    local init_system
    init_system=$(get_init_system)

    if ! tool_supports_platform "distress" "$dist_family" "$arch" "$init_system"; then
      cdss_dialog "$(trans "DISTRESS не підтримується на цій платформі. Потрібно: amd64/arm64/arm32 + systemd/openrc.")${NC}"
      return 1
    fi

    cdss_dialog "$(trans "Встановлюємо DISTRESS")"

    install() {
        local package=''
        case "$arch" in
          amd64)
            package=https://github.com/corpus-dev/distress_releases/releases/latest/download/distress_x86_64-unknown-linux-musl
          ;;

          arm64)
            package=https://github.com/corpus-dev/distress_releases/releases/latest/download/distress_aarch64-unknown-linux-musl
          ;;

          arm32)
            package=https://github.com/corpus-dev/distress_releases/releases/latest/download/distress_arm-unknown-linux-musleabi
          ;;

          *)
            confirm_dialog "$(trans "Неможливо визначити розрядность операційної системи")"
            ddos_tool_managment
            return 1
          ;;
        esac

        # sudo-owned temp file: root must be able to write into it even
        # when the calling user owns /tmp (WSL2 uid mapping blocks root
        # writes to user-owned files), and the user must be able to read
        # the ELF magic after download.
        local tmp_bin
        tmp_bin=$(sudo_or_root mktemp) || return 1
        if ! sudo_or_root curl --fail --show-error --retry 3 --connect-timeout 10 --max-time 120 -Lo "$tmp_bin" "$package"; then
          sudo_or_root rm -f "$tmp_bin"
          return 1
        fi
        sudo_or_root chmod 644 "$tmp_bin" 2>/dev/null || true
        if [[ ! -s "$tmp_bin" ]]; then
          sudo_or_root rm -f "$tmp_bin"
          return 1
        fi
        if [[ "$(head -c 4 "$tmp_bin" 2>/dev/null | od -An -tx1 2>/dev/null | tr -d ' \n')" != "7f454c46" ]]; then
          sudo_or_root rm -f "$tmp_bin"
          return 1
        fi
        sudo_or_root chmod +x "$tmp_bin" || { sudo_or_root rm -f "$tmp_bin"; return 1; }
        sudo_or_root mv -f "$tmp_bin" "$TOOL_DIR/distress" || { sudo_or_root rm -f "$tmp_bin"; return 1; }
        sudo_or_root chown cdss:cdss "$TOOL_DIR/distress" 2>/dev/null || true
        sudo_or_root chmod 755 "$TOOL_DIR/distress" 2>/dev/null || true
    }
    install 2>&1
    if [[ $? -ne 0 ]]; then
      confirm_dialog "$(trans "DISTRESS встановлення не вдалося. Перевірте інтернет-з'єднання.")"
      return 1
    fi
    if [[ ! -f "$TOOL_DIR/distress" ]]; then
      confirm_dialog "$(trans "DISTRESS бінарник не знайдено після встановлення.")"
      return 1
    fi
    regenerate_distress_service_file
    create_symlink
    confirm_dialog "$(trans "DISTRESS успішно встановлено")"
}

configure_distress() {
    clear
    local -A params;

echo -e "${ORANGE}$(trans "Залишіть пустим якщо бажаєте видалити параметри")${NC}"
    echo -ne "\n"
    echo -ne "${GREEN}$(trans "В процесі відновлення")${NC}\n"
    echo -ne "${GREEN}$(trans "Corpus ID: https://t.me/corps_statistics_bot")${NC}\n"
    echo -ne "\n"
    read -e -p "$(trans "Corpus ID: ")" -i "$(get_distress_variable 'user-id')" user_id
    if [[ -n "$user_id" ]];then
      while [[ ! $user_id =~ ^[0-9]+$ ]]
      do
        echo "$(trans "Будь ласка введіть правильні значення")"
        read -e -p "$(trans "Corpus ID: ")" -i "$(get_distress_variable 'user-id')" user_id
      done
    fi

    params["user-id"]="$user_id"

    read -e -p "$(trans "Відсоткове співвідношення використання власної IP адреси (0-100): ")" -i "$(get_distress_variable 'use-my-ip')" use_my_ip

    if [[ -n "$use_my_ip" ]]; then
      while ! cdss_in_range "$use_my_ip" 0 100
      do
        echo "$(trans "Будь ласка введіть правильні значення")"
        read -e -p "$(trans "Відсоткове співвідношення використання власної IP адреси (0-100): ")" -i "$(get_distress_variable 'use-my-ip')" use_my_ip
      done

    fi
    params["use-my-ip"]="$use_my_ip"

    if [[ $use_my_ip -gt 0 ]]; then

      read -e -p "$(trans "Увімкнути ICMP флуд (1 | 0): ")" -i "$(get_distress_variable 'enable-icmp-flood')" enable_icmp_flood
      if [[ -n "$enable_icmp_flood" ]];then
        while [[ "$enable_icmp_flood" != "1" && "$enable_icmp_flood" != "0" ]]
        do
          echo "$(trans "Будь ласка введіть правильні значення")"
          read -e -p "$(trans "Увімкнути ICMP флуд (1 | 0): ")" -i "$(get_distress_variable 'enable-icmp-flood')" enable_icmp_flood
        done
      fi

    params["enable-icmp-flood"]="$enable_icmp_flood"

      read -e -p "$(trans "Увімкнути packet флуд (1 | 0): ")" -i "$(get_distress_variable 'enable-packet-flood')" enable_packet_flood
      if [[ -n "$enable_packet_flood" ]];then
        while [[ "$enable_packet_flood" != "1" && "$enable_packet_flood" != "0" ]]
        do
          echo "$(trans "Будь ласка введіть правильні значення")"
          read -e -p "$(trans "Увімкнути packet флуд (1 | 0): ")" -i "$(get_distress_variable 'enable-packet-flood')" enable_packet_flood
        done
      fi
    params["enable-packet-flood"]="$enable_packet_flood"

      read -e -p "$(trans "Вимкнути UDP флуд (1 | 0): ")" -i "$(get_distress_variable 'disable-udp-flood')" disable_udp_flood
      if [[ -n "$disable_udp_flood" ]];then
        while [[ "$disable_udp_flood" != "1" && "$disable_udp_flood" != "0" ]]
        do
          echo "$(trans "Будь ласка введіть правильні значення")"
          read -e -p "$(trans "Вимкнути UDP flood (1 | 0): ")" -i "$(get_distress_variable 'disable-udp-flood')" disable_udp_flood
        done
      fi
    params["disable-udp-flood"]="$disable_udp_flood"

      if [[ "$disable_udp_flood" -eq 0 ]];then
        packageSize="$(get_distress_variable 'udp-packet-size')"
if [[ -z "$packageSize" ]];then
          packageSize=1420
        fi

        read -e -p "$(trans "Розмір UDP пакунку (576-1420): ")" -i "$packageSize" udp_packet_size
        if [[ -n "$udp_packet_size" ]];then
          while ! cdss_in_range "$udp_packet_size" 576 1420
          do
            echo "$(trans "Будь ласка введіть правильні значення")"
            read -e -p "$(trans "Розмір UDP пакунку (576-1420): ")" -i "$packageSize" udp_packet_size
          done
        fi

    params["udp-packet-size"]="$udp_packet_size"

        connCount="$(get_distress_variable 'direct-udp-mixed-flood-packets-per-conn')"
if [[ -z "$connCount" ]];then
          connCount=30
        fi

        read -e -p "$(trans "Кількість пакетів (1-100): ")" -i $connCount direct_udp_mixed_flood_packets_per_conn
        if [[ -n "$direct_udp_mixed_flood_packets_per_conn" ]];then
while ! cdss_in_range "$direct_udp_mixed_flood_packets_per_conn" 1 100
          do
            echo "$(trans "Будь ласка введіть правильні значення")"
            read -e -p "$(trans "Кількість пакетів (1-100): ")" -i $connCount direct_udp_mixed_flood_packets_per_conn
          done
        fi

    params["direct-udp-mixed-flood-packets-per-conn"]="$direct_udp_mixed_flood_packets_per_conn"

      fi
    fi

    read -e -p "$(trans "Кількість підключень Tor (0-100): ")"  -i "$(get_distress_variable 'use-tor')" use_tor
    if [[ -n "$use_tor" ]];then
      while ! cdss_in_range "$use_tor" 0 100
      do
        echo "$(trans "Будь ласка введіть правильні значення")"
        read -e -p "$(trans "Кількість підключень Tor (0-100): ")" -i "$(get_distress_variable 'use-tor')" use_tor
      done
    fi

    params["use-tor"]="$use_tor"

    read -e -p "$(trans "Кількість створювачів завдань (50-100000): ")"  -i "$(get_distress_variable 'concurrency')" concurrency
    if [[ -n "$concurrency" ]];then
      while ! cdss_in_range "$concurrency" 50 100000
      do
        echo "$(trans "Будь ласка введіть правильні значення")"
        read -e -p "$(trans "Кількість створювачів завдань (50-100000): ")" -i "$(get_distress_variable 'concurrency')" concurrency
      done
    fi

    params["concurrency"]="$concurrency"

    read -e -p "$(trans "Проксі (шлях до файлу): ")" -i "$(get_distress_variable 'proxies-path')" proxies

    params["proxies-path"]="$proxies"

    echo -ne "\n"
    echo -e "${ORANGE}$(trans "Мережеві інтерфейси (через кому: eth0,eth1,тощо.)")${NC}"
    read -e -p "$(trans "Інтерфейси: ")"  -i "$(get_distress_variable 'interface')" interface
    if [[ -n "$interface" ]];then
    params["interface"]="$interface"
    else
      params["interface"]=""
    fi

    for i in "${!params[@]}"; do
    	  value="${params[$i]}"
    	  write_distress_variable "$i" "$value"
    done
    regenerate_distress_service_file
    local init_system
    init_system=$(get_init_system)
    if [[ "$init_system" == "systemd" ]] && service_is_active distress; then
        safe_remove_path "/tmp/distress" || true
        service_restart distress
    elif [[ "$init_system" == "openrc" ]] && service_is_active distress; then
        safe_remove_path "/tmp/distress" || true
        service_restart distress
    fi
    confirm_dialog "$(trans "Успішно виконано")"
}

get_distress_variable() {
  get_config_value "${SCRIPT_DIR}/services/EnvironmentFile" "distress" "$1"
}

write_distress_variable() {
  ensure_config_section "${SCRIPT_DIR}/services/EnvironmentFile" "distress"
  set_config_value "${SCRIPT_DIR}/services/EnvironmentFile" "distress" "$1" "$2"
}

build_distress_execstart_args() {
  local config_file="${SCRIPT_DIR}/services/EnvironmentFile"
  CDSS_EXEC_ARGS=("${SCRIPT_DIR}/bin/distress")
  local gate_use_my_ip gate_disable_udp gate_enable_packet gate_enable_icmp gate_use_tor
  gate_use_my_ip=$(get_distress_variable 'use-my-ip')
  gate_disable_udp=$(get_distress_variable 'disable-udp-flood')
  gate_enable_packet=$(get_distress_variable 'enable-packet-flood')
  gate_enable_icmp=$(get_distress_variable 'enable-icmp-flood')
  gate_use_tor=$(get_distress_variable 'use-tor')
  local -A seen=()
  local in_section=0
  local key value
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$line" == "[distress]" ]]; then
      in_section=1
      continue
    fi
    if [[ "$line" == "[/distress]" ]]; then
      in_section=0
      continue
    fi
    if [[ "$in_section" == 0 || "$line" != *"="* ]]; then
      continue
    fi
    key="${line%%=*}"
    value="${line#*=}"
    if [[ "$key" == 'cron-to-run' || "$key" == 'cron-to-stop' ]]; then
      continue
    fi
    if [[ "$key" == 'disable-udp-flood' ]]; then
      if [[ "$gate_use_my_ip" == 0 ]]; then
        continue
      fi
      if [[ "$gate_disable_udp" == 0 ]]; then
        continue
      fi
      if [[ "$gate_disable_udp" == 1 ]]; then
        value=" "
      fi
    fi
    if [[ "$key" == 'udp-packet-size' ]]; then
      if [[ "$gate_use_my_ip" == 0 ]]; then
        continue
      fi
      if [[ "$gate_disable_udp" == 1 ]]; then
        continue
      fi
    fi
    if [[ "$key" == 'direct-udp-mixed-flood-packets-per-conn' ]]; then
      if [[ "$gate_use_my_ip" == 0 ]]; then
        continue
      fi
      if [[ "$gate_disable_udp" == 1 ]]; then
        continue
      fi
    fi
    if [[ "$key" == 'enable-packet-flood' ]]; then
      if [[ "$gate_use_my_ip" == 0 ]]; then
        continue
      fi
      if [[ "$gate_enable_packet" == 0 ]]; then
        continue
      fi
      if [[ "$gate_enable_packet" == 1 ]]; then
        value=" "
      fi
    fi
    if [[ "$key" == 'enable-icmp-flood' ]]; then
      if [[ "$gate_use_my_ip" == 0 ]]; then
        continue
      fi
      if [[ "$gate_enable_icmp" == 0 ]]; then
        continue
      fi
      if [[ "$gate_enable_icmp" == 1 ]]; then
        value=" "
      fi
    fi
    if [[ "$key" == 'use-my-ip' && "$gate_use_my_ip" == 0 ]]; then
      continue
    fi
    if [[ "$key" == 'use-tor' && "$gate_use_tor" == 0 ]]; then
      continue
    fi
    if [[ -n "$value" && -z "${seen[$key]+set}" ]]; then
      seen["$key"]=1
      if [[ "$value" == " " ]]; then
        CDSS_EXEC_ARGS+=("--$key")
      else
        CDSS_EXEC_ARGS+=("--$key" "$value")
      fi
    fi
  done < "$config_file"
}

regenerate_distress_service_file() {
  local init_system
  init_system=$(get_init_system)
  build_distress_execstart_args

  if [[ "$init_system" == "openrc" ]]; then
    generate_openrc_init_script "distress" "${CDSS_EXEC_ARGS[0]}"
    return $?
  fi

  if [[ "$init_system" == "systemd" ]]; then
    local start="${CDSS_EXEC_ARGS[0]}"
    local i
    for ((i = 1; i < ${#CDSS_EXEC_ARGS[@]}; i++)); do
      if [[ "${CDSS_EXEC_ARGS[$i]}" == --* ]]; then
        start+=" ${CDSS_EXEC_ARGS[$i]}"
      else
        start+=" $(escape_for_execstart "${CDSS_EXEC_ARGS[$i]}")"
      fi
    done
    local tmp_svc
    tmp_svc=$(mktemp)
    while IFS= read -r line || [[ -n "$line" ]]; do
      if [[ "$line" == "[Install]" ]] && ! grep -q '^WorkingDirectory=' "$tmp_svc"; then
        echo "WorkingDirectory=${SCRIPT_DIR}" >> "$tmp_svc"
      fi
      if [[ "$line" == ExecStart=* ]]; then
        echo "ExecStart=$start" >> "$tmp_svc"
      elif [[ "$line" == ReadWritePaths=* ]]; then
        echo "ReadWritePaths=${SCRIPT_DIR} ${SCRIPT_DIR}/bin /var/log /tmp" >> "$tmp_svc"
      else
        echo "$line" >> "$tmp_svc"
      fi
    done < "${SCRIPT_DIR}/services/distress.service"
    if ! sudo_or_root mv -f "$tmp_svc" "${SCRIPT_DIR}/services/distress.service"; then
      rm -f "$tmp_svc"
      return 1
    fi
    sudo_or_root chown cdss:cdss "${SCRIPT_DIR}/services/distress.service" 2>/dev/null || true
    sudo_or_root chmod 644 "${SCRIPT_DIR}/services/distress.service" 2>/dev/null || true
    service_daemon_reload
  fi
}

distress_run() {
  safe_remove_path "/tmp/distress" || true

  if service_stop mhddos; then
    cdss_dialog "$(trans "MHDDOS зупинено")"
  else
    cdss_dialog "$(trans "Не вдалося зупинити MHDDOS")"
  fi
  if service_stop x100; then
    cdss_dialog "$(trans "X100 зупинено")"
  else
    cdss_dialog "$(trans "Не вдалося зупинити X100")"
  fi
  service_start distress
}

distress_auto_enable() {
  local init_system
  init_system=$(get_init_system)

  # Generate the init script / symlink first so the unit enable has a
  # unit to enable.
  create_symlink || true
  if [[ "$init_system" == "systemd" ]]; then
    service_disable mhddos
    service_disable x100
    service_enable distress
  elif [[ "$init_system" == "openrc" ]]; then
    service_disable mhddos
    service_disable x100
    service_enable distress
  else
    cdss_dialog "$(trans "Автозавантаження підтримується тільки на systemd та openrc.")"
    return 1
  fi
  confirm_dialog "$(trans "DISTRESS додано до автозавантаження")"
}

distress_auto_disable() {
  local init_system
  init_system=$(get_init_system)

  if [[ "$init_system" == "systemd" ]]; then
    service_disable distress
  elif [[ "$init_system" == "openrc" ]]; then
    service_disable distress
  else
    cdss_dialog "$(trans "Автозавантаження підтримується тільки на systemd та openrc.")"
    return 1
  fi
  create_symlink
  confirm_dialog "$(trans "DISTRESS видалено з автозавантаження")"
}

distress_enabled() {
  service_is_enabled distress
}

distress_stop() {
  service_stop distress
}

distress_get_status() {
  while true; do
    clear
    local init_system
    init_system=$(get_init_system)

    service_status distress

    echo -e "${ORANGE}$(trans "Нажміть будь яку клавішу щоб продовжити")${NC}"
    sleep 3
    if read -rsn1 -t 0.1; then
      break
    fi
  done
  return 0
}

distress_installed() {
  if [[ ! -f "$TOOL_DIR/distress" ]]; then
      return 1
  else
      return 0
  fi
}

distress_configure_scheduler() {
  clear
  local min_label hour_label dom_label month_label dow_label
  min_label="$(trans "хвилина")"
  hour_label="$(trans "година")"
  dom_label="$(trans "день місяця")"
  month_label="$(trans "місяць")"
  dow_label="$(trans "день тижня")"
  local crontab_diagram
  crontab_diagram=$(cat <<'CRONTAB_EOF'
  .---------------- MINUTE_LABEL (0 - 59)
  |  .------------- HOUR_LABEL (0 - 23)
  |  |  .---------- DOM_LABEL (1 - 31)
  |  |  |  .------- MONTH_LABEL (1 - 12)
  |  |  |  |  .---- DOW_LABEL (0 - 6)
  |  |  |  |  |
  *  *  *  *  *
CRONTAB_EOF
)
  crontab_diagram="${crontab_diagram//MINUTE_LABEL/$min_label}"
  crontab_diagram="${crontab_diagram//HOUR_LABEL/$hour_label}"
  crontab_diagram="${crontab_diagram//DOM_LABEL/$dom_label}"
  crontab_diagram="${crontab_diagram//MONTH_LABEL/$month_label}"
  crontab_diagram="${crontab_diagram//DOW_LABEL/$dow_label}"
  crontab_diagram="${GREEN}${crontab_diagram}${NC}"
  echo "$crontab_diagram"

  echo -ne "\n\n"
  echo -ne "${GREEN}$(trans "Або згенеруйте його за посиланням") ${NC}${RED}https://crontab.guru/${NC}"
  echo -ne "\n\n"
  echo -ne "$(trans "Зверніть увагу на ваш час командою") ${GREEN}date${NC}"
  echo -ne "\n\n"
  echo -ne "$(trans "Наприклад:")"
  echo -ne "\n"
  echo -ne "  ${GREEN}$(trans "Запуск DISTRESS о 20:00 щодня") -${NC} ${RED}0 20 * * *${NC}"
  echo -ne "\n"
  echo -ne "  ${GREEN}$(trans "Зупинка DISTRESS о 08:00 щодня") -${NC} ${RED}0 8 * * *${NC}"
  echo -ne "\n\n"
  read -e -p "$(trans "Введіть cron-час для ЗАПУСКУ (формат: * * * * *): ")" -i "$(get_distress_variable 'cron-to-run')" cron_time_to_run
  echo -ne "\n"
  read -e -p "$(trans "Введіть cron-час для ЗУПИНКИ (формат: * * * * *): ")"  -i "$(get_distress_variable 'cron-to-stop')" cron_time_to_stop

  if [[ -n "$cron_time_to_run" ]]; then
    write_distress_variable "cron-to-run" "$cron_time_to_run"
  elif [[ "$cron_time_to_run" == "" ]]; then
    cron_remove_job "distress_run" || true
    write_distress_variable "cron-to-run" ""
  fi

  if [[ -n "$cron_time_to_stop" ]]; then
    write_distress_variable "cron-to-stop" "$cron_time_to_stop"
  elif [[ "$cron_time_to_stop" == "" ]]; then
    cron_remove_job "distress_stop" || true
    write_distress_variable "cron-to-stop" ""
  fi

  if [[ "$cron_time_to_run" == "" ]] && [[ "$cron_time_to_stop" == "" ]]; then
      confirm_dialog "$(trans "Запуск DISTRESS за розкладом припинено")"
      autoload_configuration
  elif [[ -n "$cron_time_to_run" ]] || [[ -n "$cron_time_to_stop" ]]; then
    to_start_distress_schedule_running
  else
    autoload_configuration
  fi
}

check_if_distress_running_on_schedule() {
  local crontab_content
  crontab_content=$(sudo_or_root crontab -l 2>/dev/null || true)
  if echo "$crontab_content" | grep -q '# CDSS:distress_run' || echo "$crontab_content" | grep -q '# CDSS:distress_stop'; then
    return 0
  fi
  return 1
}

to_start_distress_schedule_running() {
    local menu_items=("$(trans "Так")" "$(trans "Ні")")
    display_menu "$(trans "Запустити DISTRESS за розкладом?")" "${menu_items[@]}"
    res="$CDSS_SELECTION"
    case "$res" in
    "$(trans "Так")")
      run_distress_on_schedule
      confirm_dialog "$(trans "DISTRESS буде ЗАПУЩЕНО за розкладом")"
      autoload_configuration
    ;;
    "$(trans "Ні")")
      autoload_configuration
    ;;
    esac
}

stop_distress_on_schedule() {
  cron_remove_job "distress_run" || true
  cron_remove_job "distress_stop" || true
  write_distress_variable "cron-to-run" ""
  write_distress_variable "cron-to-stop" ""
}

run_distress_on_schedule() {
  local init_system
  init_system=$(get_init_system)

  if [[ "$init_system" == "systemd" ]]; then
    service_disable mhddos
    service_disable distress
    service_disable x100
  elif [[ "$init_system" == "openrc" ]]; then
    service_disable mhddos
    service_disable distress
    service_disable x100
  fi
  create_symlink

  sudo_or_root chmod +x "$SCRIPT_DIR/utils/distress.sh"
  local cron_time_to_run=$(get_distress_variable 'cron-to-run')
  local cron_time_to_stop=$(get_distress_variable 'cron-to-stop')
  cron_remove_job "distress_run" || true
  cron_remove_job "distress_stop" || true
  cron_remove_job "mhddos_run" || true
  cron_remove_job "mhddos_stop" || true
  cron_remove_job "x100_run" || true
  cron_remove_job "x100_stop" || true

  if [[ -n "$cron_time_to_run" ]]; then
    local distress_script_path
    distress_script_path="$(shell_single_quote "${SCRIPT_DIR}/utils/distress.sh")"
    cron_install_job "distress_run" "$cron_time_to_run" ". ${distress_script_path} && distress_run"
  fi

  if [[ -n "$cron_time_to_stop" ]]; then
    local distress_script_path
    distress_script_path="$(shell_single_quote "${SCRIPT_DIR}/utils/distress.sh")"
    cron_install_job "distress_stop" "$cron_time_to_stop" ". ${distress_script_path} && distress_stop"
  fi
}

initiate_distress() {
   distress_installed
   if [[ $? == 1 ]]; then
    confirm_dialog "$(trans "DISTRESS не встановлений, будь ласка встановіть і спробуйте знову")"
    ddos_tool_managment
  else
      while true; do
         if service_is_active distress; then
           local active_disactive="$(trans "Зупинка DISTRESS")"
         else
           local active_disactive="$(trans "Запуск DISTRESS")"
         fi
         local menu_items=("$active_disactive" "$(trans "Налаштування DISTRESS")" "$(trans "Статус DISTRESS")" "$(trans "Повернутись назад")")
         display_menu "DISTRESS" "${menu_items[@]}"
         res="$CDSS_SELECTION"

          case "$res" in
            "$(trans "Зупинка DISTRESS")" )
               distress_stop
               distress_get_status
            ;;
            "$(trans "Запуск DISTRESS")" )
                distress_run
                distress_get_status
            ;;
            "$(trans "Налаштування DISTRESS")" )
               configure_distress
               continue
              ;;
            "$(trans "Статус DISTRESS")" )
              distress_get_status
            ;;
            "$(trans "Повернутись назад")" )
              return 0
            ;;
          esac
      done
  fi
}

stop_x100_on_schedule() {
  cron_remove_job "x100_run" || true
  cron_remove_job "x100_stop" || true
  write_x100_cdss_variable "cron-to-run" ""
  write_x100_cdss_variable "cron-to-stop" ""
}
