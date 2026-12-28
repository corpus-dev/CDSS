# shellcheck shell=bash
set -uo pipefail

_cron_month_num() {
  case "${1,,}" in
    jan) echo 1 ;; feb) echo 2 ;; mar) echo 3 ;; apr) echo 4 ;;
    may) echo 5 ;; jun) echo 6 ;; jul) echo 7 ;; aug) echo 8 ;;
    sep) echo 9 ;; oct) echo 10 ;; nov) echo 11 ;; dec) echo 12 ;;
    *) return 1 ;;
  esac
}

_cron_dow_num() {
  case "${1,,}" in
    sun) echo 0 ;; mon) echo 1 ;; tue) echo 2 ;; wed) echo 3 ;;
    thu) echo 4 ;; fri) echo 5 ;; sat) echo 6 ;;
    *) return 1 ;;
  esac
}

# Validate one cron field: comma list of *, */n, a-b, a-b/n, a/n, or numbers
# (and month/weekday names). min/max bounds are checked per element.
_cron_field_ok() {
  local field="$1" min="$2" max="$3" kind="$4"
  [[ -n "$field" ]] || return 1
  [[ "$field" != *",,"* && "$field" != ,* && "$field" != *, ]] || return 1
  local IFS=','
  local -a elements
  read -r -a elements <<< "$field"
  local el base step lo hi n
  for el in "${elements[@]}"; do
    [[ -n "$el" ]] || return 1
    base="$el"
    step=""
    if [[ "$el" == */* ]]; then
      base="${el%%/*}"
      step="${el#*/}"
      [[ "$step" =~ ^[0-9]+$ ]] || return 1
      (( 10#$step >= 1 && 10#$step <= max )) || return 1
    fi
    if [[ "$base" == "*" ]]; then
      continue
    fi
    if [[ "$base" == *-* ]]; then
      lo="${base%%-*}"
      hi="${base#*-}"
      [[ "$lo" != "$base" && -n "$hi" ]] || return 1
      n=$(_cron_value_num "$lo" "$kind") || return 1
      lo="$n"
      n=$(_cron_value_num "$hi" "$kind") || return 1
      hi="$n"
      (( 10#$lo >= min && 10#$hi <= max && 10#$lo <= 10#$hi )) || return 1
    else
      n=$(_cron_value_num "$base" "$kind") || return 1
      (( 10#$n >= min && 10#$n <= max )) || return 1
    fi
  done
  return 0
}

_cron_value_num() {
  local value="$1" kind="$2"
  if [[ "$value" =~ ^[0-9]+$ ]]; then
    echo "$value"
    return 0
  fi
  case "$kind" in
    month) _cron_month_num "$value" ;;
    dow) _cron_dow_num "$value" ;;
    *) return 1 ;;
  esac
}

validate_cron_schedule() {
  local schedule="$1"
  [[ -n "$schedule" ]] || return 1

  local -a fields=()
  read -r -a fields <<< "$schedule"
  [[ "${#fields[@]}" -eq 5 ]] || return 1

  local minute hour day month weekday
  minute="${fields[0]}"
  hour="${fields[1]}"
  day="${fields[2]}"
  month="${fields[3]}"
  weekday="${fields[4]}"
  _cron_field_ok "$minute" 0 59 "" || return 1
  _cron_field_ok "$hour" 0 23 "" || return 1
  _cron_field_ok "$day" 1 31 "" || return 1
  _cron_field_ok "$month" 1 12 month || return 1
  _cron_field_ok "$weekday" 0 7 dow || return 1
  return 0
}

cron_list() {
  sudo_or_root crontab -l 2>/dev/null || true
}

cron_lock() {
  local lockfile="/tmp/cdss-crontab.lock"
  sudo_or_root touch "$lockfile" 2>/dev/null || true
  sudo_or_root chmod 666 "$lockfile" 2>/dev/null || true
  # Save/restore stderr: a bare `exec 201>file 2>/dev/null` would
  # permanently redirect the shell's stderr to /dev/null.
  exec 3>&2
  exec 201>"$lockfile" 2>/dev/null
  exec 2>&3
  flock -x 201 2>/dev/null || true
}

cron_unlock() {
  flock -u 201 2>/dev/null || true
  exec 201>&- 2>/dev/null || true
}

# Read crontab into $tmp_file while locked; caller writes via cron_store.
cron_store() {
  local tmp_file="$1"
  if sudo_or_root crontab "$tmp_file" 2>/dev/null; then
    return 0
  fi
  return 1
}

cleanup_legacy_cron_lines() {
  local tmp_file
  tmp_file=$(mktemp)
  local crontab_content
  cron_lock
  crontab_content=$(sudo_or_root crontab -l 2>/dev/null || true)
  local legacy_patterns=("mhddos_run" "mhddos_stop" "distress_run" "distress_stop" "x100_run" "x100_stop")
  local keep_next=0
  local line pattern is_legacy
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$line" == "# CDSS:"* ]]; then
      echo "$line" >> "$tmp_file"
      keep_next=1
      continue
    fi
    if [[ "$keep_next" == 1 ]]; then
      keep_next=0
      echo "$line" >> "$tmp_file"
      continue
    fi
    is_legacy=0
    for pattern in "${legacy_patterns[@]}"; do
      if [[ "$line" == *"$pattern"* ]]; then
        is_legacy=1
        break
      fi
    done
    [[ "$is_legacy" == 0 ]] && echo "$line" >> "$tmp_file"
  done <<< "$crontab_content"
  cron_store "$tmp_file" || true
  cron_unlock
  rm -f "$tmp_file"
}

cron_has_job() {
  local job_id="$1"
  local crontab_content
  crontab_content=$(sudo_or_root crontab -l 2>/dev/null || true)
  grep -qx "# CDSS:${job_id}" <<< "$crontab_content" 2>/dev/null
}

cron_remove_job() {
  local job_id="$1"
  local tmp_file
  tmp_file=$(mktemp)
  cron_lock
  local crontab_content
  crontab_content=$(sudo_or_root crontab -l 2>/dev/null || true)
  local found=0
  local skipping=0
  local line
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$line" == "# CDSS:${job_id}" ]]; then
      found=1
      skipping=1
      continue
    fi
    if [[ "$skipping" == 1 ]]; then
      skipping=0
      if [[ -n "$line" && "$line" != "# CDSS:"* ]]; then
        continue
      fi
    fi
    echo "$line" >> "$tmp_file"
  done <<< "$crontab_content"
  local status=1
  if [[ "$found" == 1 ]]; then
    if cron_store "$tmp_file"; then
      status=0
    fi
  fi
  cron_unlock
  rm -f "$tmp_file"
  return "$status"
}

cron_install_job() {
  local job_id="$1"
  local schedule="$2"
  local command="$3"

  if ! validate_cron_schedule "$schedule"; then
    cdss_dialog "$(transf "Некоректний cron-вираз: %s" "$schedule")"
    return 1
  fi

  cleanup_legacy_cron_lines
  cron_remove_job "$job_id" || true

  local tmp_file
  tmp_file=$(mktemp)
  cron_lock
  local crontab_content
  crontab_content=$(sudo_or_root crontab -l 2>/dev/null || true)
  local line
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ -n "$line" ]] && echo "$line" >> "$tmp_file"
  done <<< "$crontab_content"
  echo "# CDSS:${job_id}" >> "$tmp_file"
  echo "${schedule} ${command}" >> "$tmp_file"
  local status=1
  if cron_store "$tmp_file"; then
    status=0
  fi
  cron_unlock
  rm -f "$tmp_file"
  return "$status"
}

cleanup_all_cdss_crons() {
  local tmp_file
  tmp_file=$(mktemp)
  cron_lock
  local crontab_content
  crontab_content=$(sudo_or_root crontab -l 2>/dev/null || true)
  local skipping=0
  local line
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$line" == "# CDSS:"* ]]; then
      skipping=1
      continue
    fi
    if [[ "$skipping" == 1 ]]; then
      skipping=0
      if [[ -n "$line" && "$line" != "# CDSS:"* ]]; then
        continue
      fi
    fi
    echo "$line" >> "$tmp_file"
  done <<< "$crontab_content"
  cron_store "$tmp_file" || true
  cron_unlock
  rm -f "$tmp_file"
}
