#!/usr/bin/env bash
# shellcheck disable=SC2218
set -uo pipefail

export GREEN='\033[0;32m'
export RED='\033[0;31m'
export NC='\033[0m'
export ORANGE='\033[0;33m'

WORKING_DIR="/opt/cybercorps"
INSTALL_SOURCE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd -P)"
RAW_BASE_URL="${CDSS_RAW_BASE_URL:-https://raw.githubusercontent.com/corpus-dev/CDSS/main}"
CDSS_GIT_URL="${CDSS_GIT_URL:-https://github.com/corpus-dev/CDSS.git}"
BOOTSTRAP_DIR=""

cleanup_bootstrap_dir() {
  if [[ -n "${BOOTSTRAP_DIR:-}" && -d "$BOOTSTRAP_DIR" ]]; then
    rm -rf "$BOOTSTRAP_DIR"
  fi
}

source_cdss_file() {
  local rel_path="$1"
  local required="${2:-required}"
  local local_path="${INSTALL_SOURCE_DIR}/${rel_path}"

  if [[ -f "$local_path" ]]; then
    if source "$local_path"; then
      return 0
    fi

    if [[ "$required" == "required" ]]; then
      echo -e "${RED}Failed to load required CDSS installer helper: ${rel_path}${NC}"
      exit 1
    fi

    return 1
  fi

  if ! command -v curl >/dev/null 2>&1; then
    if [[ "$required" == "required" ]]; then
      echo -e "${RED}curl is required to bootstrap CDSS installer helpers.${NC}"
      exit 1
    fi
    return 1
  fi

  if [[ -z "$BOOTSTRAP_DIR" ]]; then
    BOOTSTRAP_DIR="$(mktemp -d)"
    trap cleanup_bootstrap_dir EXIT
  fi

  local download_path="${BOOTSTRAP_DIR}/${rel_path}"
  mkdir -p "$(dirname "$download_path")"

  if curl -fsSL "${RAW_BASE_URL}/${rel_path}" -o "$download_path"; then
    if source "$download_path"; then
      return 0
    fi
  fi

  if [[ "$required" == "required" ]]; then
    echo -e "${RED}Failed to load required CDSS installer helper: ${rel_path}${NC}"
    exit 1
  fi

  return 1
}

export SCRIPT_DIR="$INSTALL_SOURCE_DIR"

source_cdss_file "utils/privileges.sh"
source_cdss_file "utils/platform_matrix.sh"

trans() { echo "$@"; }
source_cdss_file "utils/translate.sh" optional || true

# Parse --lang argument for localization during install
INSTALL_LANG=""
expect_lang=false
for arg in "$@"; do
  if $expect_lang; then
    INSTALL_LANG="$arg"
    break
  fi
  case "$arg" in
    --lang=*)
      INSTALL_LANG="${arg#--lang=}"
      break
      ;;
    --lang)
      expect_lang=true
      ;;
  esac
done
if [[ -n "$INSTALL_LANG" ]]; then
  case "$INSTALL_LANG" in
    en|pl|de|es|it)
      source_cdss_file "i18n/${INSTALL_LANG}.sh" optional
      ;;
  esac
fi

install_cdss_command() {
  sudo_or_root chmod +x "$WORKING_DIR/bin/cdss"
  sudo_or_root ln -sf "$WORKING_DIR/bin/cdss" /usr/local/bin/cdss
}

dist_id=$(get_distribution_id)
dist_family=$(get_distribution_family)
init_system=$(get_init_system)
arch=$(get_normalized_arch)
support_level=$(get_platform_support_level)

require_privileges

if command -v git >/dev/null 2>&1; then
  git config --global --add safe.directory "$WORKING_DIR" 2>/dev/null || true
  git config --global pull.autostash true 2>/dev/null || true
fi

if [[ "$support_level" == "unsupported" ]]; then
  echo -e "${RED}$(transf "Дистрибутив '%s' не підтримується. Встановлення призупинено." "$dist_id")${NC}"
  echo -e "${RED}$(transf "Сімейство: %s. Init: %s. Arch: %s." "$dist_family" "$init_system" "$arch")${NC}"
  exit 1
fi

if [[ "$support_level" == "partial" ]]; then
  echo -e "${ORANGE}$(transf "Дистрибутив '%s' має partial support. Деякі функції можуть бути обмежені." "$dist_id")${NC}"
  echo -e "${ORANGE}$(transf "Сімейство: %s. Init: %s. Arch: %s." "$dist_family" "$init_system" "$arch")${NC}"
  echo -e "${ORANGE}$(trans "Натисніть Enter для продовження або Ctrl+C для виходу.")${NC}"
  read -n 1 -s || exit 1
fi

ensure_cdss_service_user

pkg_manager=$(get_package_manager)
if [[ "$pkg_manager" == "unknown" ]]; then
  echo -e "${RED}$(transf "Менеджер пакетів не знайдено для '%s'" "$dist_id")${NC}"
  exit 1
fi

assert_supported_init_for_distribution || true

base_packages=$(get_base_packages_for_distribution)
if [[ "$base_packages" == "unknown" ]]; then
  echo -e "${RED}$(transf "Базові пакети не визначено для сімейства '%s'" "$dist_family")${NC}"
  exit 1
fi

ensure_alpine_community_repo || true
if ! update_package_index; then
  echo -e "${RED}$(trans "Оновлення індексу пакетів не вдалося. Встановлення зупинено.")${NC}"
  exit 1
fi
ensure_cron_installed || true
ensure_cron_running || true
for pkg in $base_packages; do
  echo -e "${GREEN}$(transf "Встановлюємо %s" "$pkg")${NC}"
  case "$pkg_manager" in
    apt-get)
      sudo_or_root apt-get install -y "$pkg" || { echo -e "${RED}$(transf "Не вдалося встановити %s" "$pkg")${NC}"; exit 1; }
      ;;
    dnf|yum)
      sudo_or_root "$pkg_manager" install -y "$pkg" || { echo -e "${RED}$(transf "Не вдалося встановити %s" "$pkg")${NC}"; exit 1; }
      ;;
    pacman)
      sudo_or_root pacman -Sy "$pkg" --noconfirm || { echo -e "${RED}$(transf "Не вдалося встановити %s" "$pkg")${NC}"; exit 1; }
      ;;
    xbps-install)
      sudo_or_root xbps-install -S "$pkg" || { echo -e "${RED}$(transf "Не вдалося встановити %s" "$pkg")${NC}"; exit 1; }
      ;;
    emerge)
      sudo_or_root "$pkg_manager" -n "$pkg" || { echo -e "${RED}$(transf "Не вдалося встановити %s" "$pkg")${NC}"; exit 1; }
      ;;
    apk)
      sudo_or_root apk add "$pkg" || { echo -e "${RED}$(transf "Не вдалося встановити %s" "$pkg")${NC}"; exit 1; }
      ;;
    *)
      echo -e "${RED}$(transf "Невідомий пакет менеджер: %s" "$pkg_manager")${NC}"
      exit 1
      ;;
  esac
done

if [[ -d "$WORKING_DIR" ]] && [[ "$(ls -A "$WORKING_DIR")" ]]; then
  echo -e "${GREEN}$(trans "CDSS вже встановлено. Запускаємо оновлення...")${NC}"
  export SCRIPT_DIR="${WORKING_DIR}"
  source "${WORKING_DIR}/utils/updater.sh"
  source "${WORKING_DIR}/utils/translate.sh"
  install_update_status=0
  backup_module_settings || true
  if update_cdss; then
    merge_environment_file || true
    if [[ -f "${WORKING_DIR}/utils/definitions.sh" ]]; then
      source "${WORKING_DIR}/utils/definitions.sh"
    fi
    if [[ -f "${WORKING_DIR}/utils/runtime_environment.sh" ]]; then
      source "${WORKING_DIR}/utils/runtime_environment.sh"
      ensure_runtime_update_environment
    fi
  else
    echo -e "${ORANGE}$(trans "Звичайне оновлення не вдалося. Запускаємо bootstrap-синхронізацію...")${NC}"
    if [[ -d "${WORKING_DIR}/.git" ]] && command -v git >/dev/null 2>&1; then
      if sudo_or_root git -C "$WORKING_DIR" fetch "${CDSS_GIT_URL:-https://github.com/corpus-dev/CDSS.git}" main \
         && sudo_or_root git -C "$WORKING_DIR" reset --hard FETCH_HEAD; then
        sudo_or_root chown -R cdss:cdss "$WORKING_DIR" 2>/dev/null || true
        merge_environment_file || true
        install_update_status=0
      else
        install_update_status=1
      fi
    else
      install_update_status=1
    fi
  fi
  install_cdss_command
  exit "$install_update_status"
else
  sudo_or_root mkdir -p "$WORKING_DIR"
  sudo_or_root chown "$(get_real_user)" "$WORKING_DIR"
  echo -e "${GREEN}$(trans "Клонуємо CDSS...")${NC}"
  if ! git clone "$CDSS_GIT_URL" "$WORKING_DIR"; then
    echo -e "${RED}$(trans "git clone CDSS не вдався.")${NC}"
    exit 1
  fi
  if ! cd "$WORKING_DIR" || ! git checkout main; then
    echo -e "${RED}$(trans "git checkout main не вдався.")${NC}"
    exit 1
  fi

  sudo_or_root chown -R cdss:cdss "$WORKING_DIR"
  if ! sudo_or_root git config --global --get-all safe.directory 2>/dev/null | grep -qx -- "$WORKING_DIR"; then
    sudo_or_root git config --global --add safe.directory "$WORKING_DIR" 2>/dev/null || true
  fi

  source "$WORKING_DIR/utils/definitions.sh"
  source "$WORKING_DIR/utils/datapatch.sh"
  apply_patch "$WORKING_DIR/services/EnvironmentFile"

  install_cdss_command
  echo -e "${GREEN}$(trans "CDSS встановлено! Запустіть команду 'cdss' для початку.")${NC}"
fi
