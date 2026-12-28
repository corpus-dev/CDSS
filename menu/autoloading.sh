# shellcheck shell=bash
set -uo pipefail

# Builds the current autostart menu from live state. Called on every loop
# iteration so enable/disable and schedule labels never go stale.
build_autoload_menu_items() {
  AUTOLOAD_MENU_ITEMS=()
  local mhddos_item_menu mhddos_scheduler mhddos_scheduler_stop
  local distress_item_menu distress_scheduler distress_scheduler_stop
  local x100_item_menu x100_scheduler x100_scheduler_stop

  if mhddos_installed; then
    if is_not_arm_arch; then
      if mhddos_enabled; then
        mhddos_item_menu="$(trans "Вимкнути автозапуск MHDDOS")"
      else
        mhddos_item_menu="$(trans "Увімкнути автозапуск MHDDOS")"
      fi
      mhddos_scheduler="$(trans "Керування розкладом MHDDOS")"
      AUTOLOAD_MENU_ITEMS+=("$mhddos_item_menu" "$mhddos_scheduler")
      check_if_mhddos_running_on_schedule
      if [[ $? == 0 ]]; then
        mhddos_scheduler_stop="$(trans "Зупинити запуск MHDDOS за розкладом")"
        AUTOLOAD_MENU_ITEMS+=("$mhddos_scheduler_stop")
      fi
    fi
  fi

  if distress_installed; then
    if distress_enabled; then
      distress_item_menu="$(trans "Вимкнути автозапуск DISTRESS")"
    else
      distress_item_menu="$(trans "Увімкнути автозапуск DISTRESS")"
    fi
    distress_scheduler="$(trans "Керування розкладом DISTRESS")"
    AUTOLOAD_MENU_ITEMS+=("$distress_item_menu" "$distress_scheduler")
    check_if_distress_running_on_schedule
    if [[ $? == 0 ]]; then
      distress_scheduler_stop="$(trans "Зупинити запуск DISTRESS за розкладом")"
      AUTOLOAD_MENU_ITEMS+=("$distress_scheduler_stop")
    fi
  fi

  if x100_installed; then
    if x100_enabled; then
      x100_item_menu="$(trans "Вимкнути автозапуск X100")"
    else
      x100_item_menu="$(trans "Увімкнути автозапуск X100")"
    fi
    x100_scheduler="$(trans "Керування розкладом X100")"
    AUTOLOAD_MENU_ITEMS+=("$x100_item_menu" "$x100_scheduler")
    check_if_x100_running_on_schedule
    if [[ $? == 0 ]]; then
      x100_scheduler_stop="$(trans "Зупинити запуск X100 за розкладом")"
      AUTOLOAD_MENU_ITEMS+=("$x100_scheduler_stop")
    fi
  fi
}

autoload_configuration() {
  local res

  while true; do
    build_autoload_menu_items
    if [[ ${#AUTOLOAD_MENU_ITEMS[@]} -eq 0 ]]; then
      confirm_dialog "$(trans "ДДОС інструменти не встановлено")"
      ddos_tool_managment
      return 0
    fi
    AUTOLOAD_MENU_ITEMS+=("$(trans "Повернутись назад")")

    display_menu "$(trans "Налаштування автозапуску")" "${AUTOLOAD_MENU_ITEMS[@]}"
    res="$CDSS_SELECTION"

    case "$res" in
    "$(trans "Керування розкладом MHDDOS")")
      mhddos_configure_scheduler
      ;;
    "$(trans "Зупинити запуск MHDDOS за розкладом")")
      stop_mhddos_on_schedule
      confirm_dialog "$(trans "Запуск MHDDOS за розкладом успішно ПРИПИНЕНО")"
      ;;
    "$(trans "Керування розкладом DISTRESS")")
      distress_configure_scheduler
      ;;
    "$(trans "Зупинити запуск DISTRESS за розкладом")")
      stop_distress_on_schedule
      confirm_dialog "$(trans "Запуск DISTRESS за розкладом успішно ПРИПИНЕНО")"
      ;;
    "$(trans "Керування розкладом X100")")
      x100_configure_scheduler
      ;;
    "$(trans "Зупинити запуск X100 за розкладом")")
      stop_x100_on_schedule
      confirm_dialog "$(trans "Запуск X100 за розкладом успішно ПРИПИНЕНО")"
      ;;
    "$(trans "Вимкнути автозапуск MHDDOS")")
      mhddos_auto_disable
      ;;
    "$(trans "Увімкнути автозапуск MHDDOS")")
      mhddos_auto_enable
      ;;
    "$(trans "Вимкнути автозапуск DISTRESS")")
      distress_auto_disable
      ;;
    "$(trans "Увімкнути автозапуск DISTRESS")")
      distress_auto_enable
      ;;
    "$(trans "Вимкнути автозапуск X100")")
      x100_auto_disable
      ;;
    "$(trans "Увімкнути автозапуск X100")")
      x100_auto_enable
      ;;
    "$(trans "Повернутись назад")")
      return 0
      ;;
    esac
  done
}
