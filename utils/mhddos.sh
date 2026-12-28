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

install_mhddos() {
    local dist_family
    dist_family=$(get_distribution_family)
    local arch
    arch=$(get_normalized_arch)
    local init_system
    init_system=$(get_init_system)

    if ! tool_supports_platform "mhddos" "$dist_family" "$arch" "$init_system"; then
      cdss_dialog "$(trans "MHDDOS не підтримується на цій платформі. Потрібно: amd64/arm64 (openrc — partial support).")${NC}"
      return 1
    fi

    cdss_dialog "$(trans "Встановлюємо MHDDOS")"
    install() {
        local package=""
        case "$OSARCH" in
          aarch64*)
            package=https://github.com/corpus-dev/mhddos_proxy/releases/latest/download/mhddos_proxy_linux_arm64
          ;;

          x86_64*)
            package=https://github.com/corpus-dev/mhddos_proxy/releases/latest/download/mhddos_proxy_linux
          ;;

          armv6* | armv7* | armv8*)
            confirm_dialog "$(trans "MHDDOS_PROXY не підтримує ARM32")"
            ddos_tool_managment
            return 1
          ;;

          i386* | i686*)
            confirm_dialog "$(trans "MHDDOS_PROXY не підтримує x86 (i386/i686)")"
            ddos_tool_managment
            return 1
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
        sudo_or_root mv -f "$tmp_bin" "$TOOL_DIR/mhddos_proxy_linux" || { sudo_or_root rm -f "$tmp_bin"; return 1; }
        sudo_or_root chown cdss:cdss "$TOOL_DIR/mhddos_proxy_linux" 2>/dev/null || true
        sudo_or_root chmod 755 "$TOOL_DIR/mhddos_proxy_linux" 2>/dev/null || true
    }
    install 2>&1
    if [[ $? -ne 0 ]];then
      confirm_dialog "$(trans "MHDDOS встановлення не вдалося. Перевірте інтернет-з'єднання.")"
      return 1
    fi
    if [[ ! -f "$TOOL_DIR/mhddos_proxy_linux" ]]; then
      confirm_dialog "$(trans "MHDDOS бінарник не знайдено після встановлення.")"
      return 1
    fi
    regenerate_mhddos_service_file
    create_symlink
    confirm_dialog "$(trans "MHDDOS успішно встановлено")"
}

configure_mhddos() {
    clear
    local -A params
echo -e "${ORANGE}$(trans "Залишіть пустим якщо бажаєте видалити параметри")${NC}"
    echo -ne "\n"
    echo -ne "${GREEN}$(trans "В процесі відновлення")${NC}\n"
    echo -ne "${GREEN}$(trans "Corpus ID: https://t.me/corps_statistics_bot")${NC}\n"
    echo -ne "\n"
    read -e -p "$(trans "Corpus ID: ")" -i "$(get_mhddos_variable 'user-id')" user_id
    if [[ -n "$user_id" ]];then
      while [[ ! $user_id =~ ^[0-9]+$ ]]
      do
        echo "$(trans "Будь ласка введіть правильні значення")"
        read -e -p "$(trans "Corpus ID: ")" -i "$(get_mhddos_variable 'user-id')" user_id
      done
    fi

    params["user-id"]="$user_id"

    read -e -p "$(trans "Мова (ua | en | es | de | pl | it): ")" -i "$(get_mhddos_variable 'lang')" lang

    languages=("ua" "en" "es" "de" "pl" "it")
    if [[ -n "$lang" ]];then
      while [[ ! " ${languages[*]} " == *" $lang "* ]]
      do
        echo "$(trans "Будь ласка введіть правильні значення")"
        read -e -p "$(trans "Мова (ua | en | es | de | pl | it): ")" -i "$(get_mhddos_variable 'lang')" lang
      done
    fi

    params["lang"]="$lang"

    read -e -p "$(trans "Кількість копій (auto | X): ")" -i "$(get_mhddos_variable 'copies')" copies
    if [[ -n "$copies" ]];then
      while  [[ ! $copies =~ ^[0-9]+$ && "$copies" != "auto" ]]
      do
        echo "$(trans "Будь ласка введіть правильні значення")"
        read -e -p "$(trans "Кількість копій (auto | X): ")" -i "$(get_mhddos_variable 'copies')" copies
      done
    fi

    params["copies"]="$copies"

    read -e -p "$(trans "Відсоткове співвідношення використання власної IP адреси (0-100): ")" -i "$(get_mhddos_variable 'use-my-ip')" use_my_ip
    if [[ -n "$use_my_ip" ]];then
      while ! cdss_in_range "$use_my_ip" 0 100
      do
        echo "$(trans "Будь ласка введіть правильні значення")"
        read -e -p "$(trans "Відсоткове співвідношення використання власної IP адреси (0-100): ")" -i "$(get_mhddos_variable 'use-my-ip')" use_my_ip
      done
    fi

    params["use-my-ip"]="$use_my_ip"

read -e -p "$(trans "Threads: ")" -i "$(get_mhddos_variable "threads")" threads
    if [[ -n "$threads" ]];then
      while [[ ! $threads =~ ^[0-9]+$ ]]
      do
        echo "$(trans "Будь ласка введіть правильні значення")"
        read -e -p "$(trans "Threads: ")" -i "$(get_mhddos_variable 'threads')" threads
      done
    fi

    params["threads"]="$threads"

    read -e -p "$(trans "Проксі (шлях до файлу або веб-ресурсу): ")" -i "$(get_mhddos_variable 'proxies')" proxies

    params["proxies"]="$proxies"

    read -e -p "$(trans "Dev-key — параметр для розробників: ")" -i "$(get_mhddos_variable 'extra-key')" extra_key
    params["extra-key"]="$extra_key"

    echo -ne "\n"
    echo -e "${ORANGE}$(trans "Мережеві інтерфейси (через пробіл: eth0 eth1 тощо.)")${NC}"
    read -e -p "$(trans "Інтерфейси: ")"  -i "$(get_mhddos_variable 'ifaces')" interface
    if [[ -n "$interface" ]];then
      params["ifaces"]="$interface"
    else
      params["ifaces"]=""
    fi

    for i in "${!params[@]}"; do
    	  value="${params[$i]}"
    	  write_mhddos_variable "$i" "$value"
    done
    regenerate_mhddos_service_file
    local init_system
    init_system=$(get_init_system)
    if [[ "$init_system" == "systemd" ]] && service_is_active mhddos; then
        service_stop mhddos || true
        safe_remove_path "/tmp/_MEI*" || true
        service_start mhddos
    elif [[ "$init_system" == "openrc" ]] && service_is_active mhddos; then
        service_stop mhddos || true
        safe_remove_path "/tmp/_MEI*" || true
        service_start mhddos
    fi
    confirm_dialog "$(trans "Успішно виконано")"
}

get_mhddos_variable() {
  get_config_value "${SCRIPT_DIR}/services/EnvironmentFile" "mhddos" "$1"
}

write_mhddos_variable() {
  ensure_config_section "${SCRIPT_DIR}/services/EnvironmentFile" "mhddos"
  set_config_value "${SCRIPT_DIR}/services/EnvironmentFile" "mhddos" "$1" "$2"
}

build_mhddos_execstart_args() {
  local config_file="${SCRIPT_DIR}/services/EnvironmentFile"
  CDSS_EXEC_ARGS=("${SCRIPT_DIR}/bin/mhddos_proxy_linux")
  local in_section=0
  local key value
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$line" == "[mhddos]" ]]; then
      in_section=1
      continue
    fi
    if [[ "$line" == "[/mhddos]" ]]; then
      in_section=0
      continue
    fi
    if [[ "$in_section" == 0 || "$line" != *"="* ]]; then
      continue
    fi
    key="${line%%=*}"
    value="${line#*=}"
    if [[ "$key" == "use-my-ip" && "$value" == "0" ]]; then
      continue
    fi
    if [[ "$key" == "cron-to-run" || "$key" == "cron-to-stop" ]]; then
      continue
    fi
    if [[ -n "$value" ]]; then
      CDSS_EXEC_ARGS+=("--$key" "$value")
    fi
  done < "$config_file"
}

regenerate_mhddos_service_file() {
  local init_system
  init_system=$(get_init_system)
  build_mhddos_execstart_args

  if [[ "$init_system" == "openrc" ]]; then
    generate_openrc_init_script "mhddos" "${CDSS_EXEC_ARGS[0]}"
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
    done < "${SCRIPT_DIR}/services/mhddos.service"
    if ! sudo_or_root mv -f "$tmp_svc" "${SCRIPT_DIR}/services/mhddos.service"; then
      rm -f "$tmp_svc"
      return 1
    fi
    sudo_or_root chown cdss:cdss "${SCRIPT_DIR}/services/mhddos.service" 2>/dev/null || true
    sudo_or_root chmod 644 "${SCRIPT_DIR}/services/mhddos.service" 2>/dev/null || true
    service_daemon_reload
  fi
}

mhddos_run() {
  # Stop mhddos first: its live PyInstaller extraction dir lives in
  # /tmp/_MEI*, and removing it under a running process breaks lazy
  # imports/DLL loads, looping on Restart=on-failure.
  service_stop mhddos || true
  safe_remove_path "/tmp/_MEI*" || true

  if service_stop distress; then
    cdss_dialog "$(trans "DISTRESS зупинено")"
  else
    cdss_dialog "$(trans "Не вдалося зупинити DISTRESS")"
  fi
  if service_stop x100; then
    cdss_dialog "$(trans "X100 зупинено")"
  else
    cdss_dialog "$(trans "Не вдалося зупинити X100")"
  fi
  service_start mhddos
}

mhddos_auto_enable() {
  local init_system
  init_system=$(get_init_system)

  # Generate the init script / symlink first so the unit enable has a
  # unit to enable.
  create_symlink || true
  if [[ "$init_system" == "systemd" ]]; then
    service_disable distress
    service_disable x100
    service_enable mhddos
  elif [[ "$init_system" == "openrc" ]]; then
    service_disable distress
    service_disable x100
    service_enable mhddos
  else
    cdss_dialog "$(trans "Автозавантаження підтримується тільки на systemd та openrc.")"
    return 1
  fi
  confirm_dialog "$(trans "MHDDOS додано до автозавантаження")"
}

mhddos_auto_disable() {
  local init_system
  init_system=$(get_init_system)

  if [[ "$init_system" == "systemd" ]]; then
    service_disable mhddos
  elif [[ "$init_system" == "openrc" ]]; then
    service_disable mhddos
  else
    cdss_dialog "$(trans "Автозавантаження підтримується тільки на systemd та openrc.")"
    return 1
  fi
  create_symlink
  confirm_dialog "$(trans "MHDDOS видалено з автозавантаження")"
}

mhddos_enabled() {
  service_is_enabled mhddos
}

mhddos_stop() {
  service_stop mhddos
}

mhddos_get_status() {
  while true; do
    clear
    local init_system
    init_system=$(get_init_system)

    service_status mhddos

    echo -e "${ORANGE}$(trans "Нажміть будь яку клавішу щоб продовжити")${NC}"
    sleep 3
    if read -rsn1 -t 0.1; then
      break
    fi
  done
  return 0
}

mhddos_installed() {
  if [[ ! -f "$TOOL_DIR/mhddos_proxy_linux" ]]; then
      return 1
  else
      return 0
  fi
}

is_arm_arch() {
  [[ "$OSARCH" == armv6* || "$OSARCH" == armv7* || "$OSARCH" == armv8* || "$(get_normalized_arch)" == "arm32" ]]
}

is_not_arm_arch() {
  ! is_arm_arch
}

mhddos_configure_scheduler() {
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
  echo -ne "  ${GREEN}$(trans "Запуск MHDDOS о 20:00 щодня") -${NC} ${RED}0 20 * * *${NC}"
  echo -ne "\n"
  echo -ne "  ${GREEN}$(trans "Зупинка MHDDOS о 08:00 щодня") -${NC} ${RED}0 8 * * *${NC}"
  echo -ne "\n\n"
  read -e -p "$(trans "Введіть cron-час для ЗАПУСКУ (формат: * * * * *): ")" -i "$(get_mhddos_variable 'cron-to-run')" cron_time_to_run
  echo -ne "\n"
  read -e -p "$(trans "Введіть cron-час для ЗУПИНКИ (формат: * * * * *): ")"  -i "$(get_mhddos_variable 'cron-to-stop')" cron_time_to_stop

  if [[ -n "$cron_time_to_run" ]]; then
    write_mhddos_variable "cron-to-run" "$cron_time_to_run"
  elif [[ "$cron_time_to_run" == "" ]]; then
    cron_remove_job "mhddos_run" || true
    write_mhddos_variable "cron-to-run" ""
  fi

  if [[ -n "$cron_time_to_stop" ]]; then
    write_mhddos_variable "cron-to-stop" "$cron_time_to_stop"
  elif [[ "$cron_time_to_stop" == "" ]]; then
    cron_remove_job "mhddos_stop" || true
    write_mhddos_variable "cron-to-stop" ""
  fi

  if [[ "$cron_time_to_run" == "" ]] && [[ "$cron_time_to_stop" == "" ]]; then
      confirm_dialog "$(trans "Запуск MHDDOS за розкладом припинено")"
      autoload_configuration
  elif [[ -n "$cron_time_to_run" ]] || [[ -n "$cron_time_to_stop" ]]; then
    to_start_mhddos_schedule_running
  else
    autoload_configuration
  fi
}

check_if_mhddos_running_on_schedule() {
  local crontab_content
  crontab_content=$(sudo_or_root crontab -l 2>/dev/null || true)
  if echo "$crontab_content" | grep -q '# CDSS:mhddos_run' || echo "$crontab_content" | grep -q '# CDSS:mhddos_stop'; then
    return 0
  fi
  return 1
}

to_start_mhddos_schedule_running() {
    local menu_items=("$(trans "Так")" "$(trans "Ні")")
    display_menu "$(trans "Запустити MHDDOS за розкладом?")" "${menu_items[@]}"
    res="$CDSS_SELECTION"
    case "$res" in
    "$(trans "Так")")
      run_mhddos_on_schedule
      confirm_dialog "$(trans "MHDDOS буде ЗАПУЩЕНО за розкладом")"
      autoload_configuration
    ;;
    "$(trans "Ні")")
      autoload_configuration
    ;;
    esac
}

run_mhddos_on_schedule() {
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

  sudo_or_root chmod +x "$SCRIPT_DIR/utils/mhddos.sh"
  local cron_time_to_run=$(get_mhddos_variable 'cron-to-run')
  local cron_time_to_stop=$(get_mhddos_variable 'cron-to-stop')
  cron_remove_job "mhddos_run" || true
  cron_remove_job "mhddos_stop" || true
  cron_remove_job "distress_run" || true
  cron_remove_job "distress_stop" || true
  cron_remove_job "x100_run" || true
  cron_remove_job "x100_stop" || true
  if [[ -n "$cron_time_to_run" ]]; then
    local mhddos_script_path
    mhddos_script_path="$(shell_single_quote "${SCRIPT_DIR}/utils/mhddos.sh")"
    cron_install_job "mhddos_run" "$cron_time_to_run" ". ${mhddos_script_path} && mhddos_run"
  fi

  if [[ -n "$cron_time_to_stop" ]]; then
    local mhddos_script_path
    mhddos_script_path="$(shell_single_quote "${SCRIPT_DIR}/utils/mhddos.sh")"
    cron_install_job "mhddos_stop" "$cron_time_to_stop" ". ${mhddos_script_path} && mhddos_stop"
  fi
}

stop_mhddos_on_schedule() {
  cron_remove_job "mhddos_run" || true
  cron_remove_job "mhddos_stop" || true
  write_mhddos_variable "cron-to-run" ""
  write_mhddos_variable "cron-to-stop" ""
}

initiate_mhddos() {
  mhddos_installed
  if [[ $? == 1 ]]; then
    confirm_dialog "$(trans "MHDDOS не встановлений, будь ласка встановіть і спробуйте знову")"
    ddos_tool_managment
  else
      while true; do
         if service_is_active mhddos; then
           local active_disactive="$(trans "Зупинка MHDDOS")"
         else
           local active_disactive="$(trans "Запуск MHDDOS")"
         fi
         local menu_items=("$active_disactive" "$(trans "Налаштування MHDDOS")" "$(trans "Статус MHDDOS")" "$(trans "Повернутись назад")")
         display_menu "MHDDOS" "${menu_items[@]}"
         res="$CDSS_SELECTION"

         case "$res" in
           "$(trans "Зупинка MHDDOS")" )
             mhddos_stop
             mhddos_get_status
           ;;
           "$(trans "Запуск MHDDOS")" )
             mhddos_run
             mhddos_get_status
           ;;
           "$(trans "Налаштування MHDDOS")" )
              configure_mhddos
              continue
             ;;
           "$(trans "Статус MHDDOS")" )
             mhddos_get_status
           ;;
           "$(trans "Повернутись назад")" )
             return 0
           ;;
         esac
      done
  fi
}
