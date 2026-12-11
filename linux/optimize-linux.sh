#!/bin/bash
# Jordans Linux Optimizer
# Reversible GNOME privacy and desktop settings and systemd reporting-service toggles.
# This file is ASCII only. It downloads nothing and sends nothing.
#
# Usage:
#   bash optimize-linux.sh
#   bash optimize-linux.sh --status
#   bash optimize-linux.sh --apply --yes
#   bash optimize-linux.sh --undo --yes

set -u

[ -n "${HOME:-}" ] || { printf 'Error: HOME is not set.\n' >&2; exit 1; }

STATE_DIR="$HOME/.jordans-linux-optimizer"
STATE_FILE="$STATE_DIR/backup.tsv"
TWEAK_GROUPS="gnome-usage gnome-recent gnome-search gnome-lock gnome-effects gnome-clock gnome-sound gnome-files gnome-touchpad gnome-window gnome-lock-security gnome-cleanup crash-reports login-news"

if [ -t 1 ] && [ "${TERM:-}" != "dumb" ]; then
  BOLD=$(printf '\033[1m')
  DIM=$(printf '\033[2m')
  GREEN=$(printf '\033[32m')
  RED=$(printf '\033[31m')
  RESET=$(printf '\033[0m')
else
  BOLD=""
  DIM=""
  GREEN=""
  RED=""
  RESET=""
fi

say() { printf '%s\n' "$*"; }
die() { printf 'Error: %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<'EOF'
Jordans Linux Optimizer

Usage:
  bash optimize-linux.sh            Show the menu
  bash optimize-linux.sh --status   Show the current state
  bash optimize-linux.sh --apply    Apply every tweak (asks first)
  bash optimize-linux.sh --undo     Put back the values saved before the first apply
  bash optimize-linux.sh --yes      Do not ask before apply
  bash optimize-linux.sh --help     Show this text

The script changes only the settings listed in linux/README.md.
It needs a GNOME session for the desktop settings and systemd for the
service settings. It downloads nothing.
EOF
}

group_title() {
  case "$1" in
    gnome-usage) say "GNOME usage reports" ;;
    gnome-recent) say "GNOME recent files" ;;
    gnome-search) say "GNOME search providers" ;;
    gnome-lock) say "GNOME lock screen notifications" ;;
    gnome-effects) say "GNOME animations and hot corner" ;;
    gnome-clock) say "GNOME clock and battery" ;;
    gnome-sound) say "GNOME sound effects" ;;
    gnome-files) say "GNOME file manager" ;;
    gnome-touchpad) say "GNOME touchpad and mouse" ;;
    gnome-window) say "GNOME window behaviour" ;;
    gnome-lock-security) say "GNOME lock screen security" ;;
    gnome-cleanup) say "GNOME temp file cleanup" ;;
    crash-reports) say "Crash reporting services" ;;
    login-news) say "Login news" ;;
  esac
}

group_keys() {
  case "$1" in
    gnome-usage)
      printf '%s\n' \
        'org.gnome.desktop.privacy|report-technical-problems|false' \
        'org.gnome.desktop.privacy|send-software-usage-stats|false'
      ;;
    gnome-recent)
      printf '%s\n' 'org.gnome.desktop.privacy|remember-recent-files|false'
      ;;
    gnome-search)
      printf '%s\n' 'org.gnome.desktop.search-providers|disable-external|true'
      ;;
    gnome-lock)
      printf '%s\n' 'org.gnome.desktop.notifications|show-in-lock-screen|false'
      ;;
    gnome-effects)
      printf '%s\n' \
        'org.gnome.desktop.interface|enable-animations|false' \
        'org.gnome.desktop.interface|enable-hot-corners|false'
      ;;
    gnome-clock)
      printf '%s\n' \
        'org.gnome.desktop.interface|clock-show-seconds|true' \
        'org.gnome.desktop.interface|clock-show-date|true' \
        'org.gnome.desktop.interface|clock-show-weekday|true' \
        'org.gnome.desktop.calendar|show-weekdate|true' \
        'org.gnome.desktop.interface|show-battery-percentage|true'
      ;;
    gnome-sound)
      printf '%s\n' \
        'org.gnome.desktop.sound|event-sounds|false' \
        'org.gnome.desktop.sound|input-feedback-sounds|false'
      ;;
    gnome-files)
      printf '%s\n' \
        'org.gnome.nautilus.preferences|show-hidden-files|true' \
        'org.gnome.nautilus.preferences|sort-directories-first|true'
      ;;
    gnome-touchpad)
      printf '%s\n' \
        'org.gnome.desktop.peripherals.touchpad|tap-to-click|true' \
        'org.gnome.desktop.peripherals.touchpad|natural-scroll|false' \
        'org.gnome.desktop.peripherals.mouse|middle-click-emulation|true'
      ;;
    gnome-window)
      printf '%s\n' 'org.gnome.desktop.wm.preferences|resize-with-right-button|true'
      ;;
    gnome-lock-security)
      printf '%s\n' 'org.gnome.desktop.screensaver|lock-enabled|true'
      ;;
    gnome-cleanup)
      printf '%s\n' 'org.gnome.desktop.privacy|remove-old-temp-files|true'
      ;;
  esac
}

group_units() {
  case "$1" in
    crash-reports)
      printf '%s\n' \
        'apport.service' \
        'whoopsie.service' \
        'abrtd.service' \
        'abrt-journal-core.service' \
        'abrt-oops.service' \
        'abrt-xorg.service' \
        'abrt-vmcore.service' \
        'abrt-pstoreoops.service' \
        'abrt-ccpp.service'
      ;;
    login-news)
      printf '%s\n' 'motd-news.timer' 'motd-news.service'
      ;;
  esac
}

gnome_session() {
  case "${XDG_CURRENT_DESKTOP:-}" in
    *GNOME*|*gnome*|*Unity*|*Budgie*) return 0 ;;
    *) return 1 ;;
  esac
}

gnome_ready() {
  gnome_session || return 1
  command -v gsettings >/dev/null 2>&1 || return 1
  gsettings get org.gnome.desktop.privacy remember-recent-files >/dev/null 2>&1 || return 1
  return 0
}

gsettings_group_ready() {
  local keys schema key want
  keys=$(group_keys "$1")
  while IFS='|' read -r schema key want; do
    [ -n "$schema" ] || continue
    gsettings get "$schema" "$key" >/dev/null 2>&1 || return 1
  done < <(printf '%s\n' "$keys")
  return 0
}

unit_present() {
  command -v systemctl >/dev/null 2>&1 || return 1
  systemctl cat "$1" >/dev/null 2>&1
}

unit_ready() {
  local enabled
  unit_present "$1" || return 1
  enabled=$(systemctl is-enabled "$1" 2>/dev/null || true)
  case "$enabled" in
    enabled|disabled) return 0 ;;
    *) return 1 ;;
  esac
}

unit_on() {
  local enabled active
  enabled=$(systemctl is-enabled "$1" 2>/dev/null || true)
  case "$enabled" in
    enabled*) return 0 ;;
  esac
  active=$(systemctl is-active "$1" 2>/dev/null || true)
  [ "$active" = "active" ] && return 0
  return 1
}

units_any_ready() {
  local units unit
  units=$(group_units "$1")
  while IFS= read -r unit; do
    [ -n "$unit" ] || continue
    unit_ready "$unit" && return 0
  done < <(printf '%s\n' "$units")
  return 1
}

gsettings_group_active() {
  local keys schema key want cur
  keys=$(group_keys "$1")
  while IFS='|' read -r schema key want; do
    [ -n "$schema" ] || continue
    cur=$(gsettings get "$schema" "$key" 2>/dev/null) || return 1
    [ "$cur" = "$want" ] || return 1
  done < <(printf '%s\n' "$keys")
  return 0
}

units_group_active() {
  local units unit found
  found=0
  units=$(group_units "$1")
  while IFS= read -r unit; do
    [ -n "$unit" ] || continue
    unit_ready "$unit" || continue
    found=1
    if unit_on "$unit"; then
      return 1
    fi
  done < <(printf '%s\n' "$units")
  [ "$found" -eq 1 ] || return 1
  return 0
}

group_active() {
  case "$1" in
    gnome-*)
      gnome_ready || return 1
      gsettings_group_active "$1"
      ;;
    *)
      units_group_active "$1"
      ;;
  esac
}

group_skip_reason() {
  case "$1" in
    gnome-*)
      if ! gnome_session; then
        say "not a GNOME session"
        return
      fi
      if ! command -v gsettings >/dev/null 2>&1; then
        say "gsettings was not found"
        return
      fi
      if ! gsettings get org.gnome.desktop.privacy remember-recent-files >/dev/null 2>&1; then
        say "the GNOME session is not reachable"
        return
      fi
      if ! gsettings_group_ready "$1"; then
        say "this GNOME version is missing a setting"
      fi
      ;;
    crash-reports)
      units_any_ready crash-reports || say "no supported reporting services found"
      ;;
    login-news)
      units_any_ready login-news || say "motd-news was not found"
      ;;
  esac
}

group_undo_skip_reason() {
  case "$1" in
    gnome-*)
      command -v gsettings >/dev/null 2>&1 || say "gsettings is not available"
      ;;
    *)
      units_any_ready "$1" || say "the services were not found"
      ;;
  esac
}

record_gsetting() {
  local schema=$1 key=$2 existing value
  existing=$(awk -F '\t' -v s="$schema" -v k="$key" '$1 == "g" && $2 == s && $3 == k { print "yes"; exit }' "$STATE_FILE" 2>/dev/null)
  if [ -n "$existing" ]; then
    return 0
  fi
  value=$(gsettings get "$schema" "$key" 2>/dev/null) || return 1
  printf 'g\t%s\t%s\t%s\n' "$schema" "$key" "$value" >> "$STATE_FILE"
}

restore_gsetting() {
  local schema=$1 key=$2 line value
  [ -f "$STATE_FILE" ] || return 0
  line=$(awk -F '\t' -v s="$schema" -v k="$key" '$1 == "g" && $2 == s && $3 == k { print; exit }' "$STATE_FILE")
  [ -n "$line" ] || return 0
  value=$(printf '%s\n' "$line" | cut -f4-)
  if [ -n "$value" ]; then
    gsettings set "$schema" "$key" "$value"
  else
    gsettings reset "$schema" "$key"
  fi
}

record_unit() {
  local unit=$1 existing enabled active
  existing=$(awk -F '\t' -v u="$unit" '$1 == "u" && $2 == u { print "yes"; exit }' "$STATE_FILE" 2>/dev/null)
  if [ -n "$existing" ]; then
    return 0
  fi
  enabled=$(systemctl is-enabled "$unit" 2>/dev/null || true)
  active=$(systemctl is-active "$unit" 2>/dev/null || true)
  printf 'u\t%s\t%s\t%s\n' "$unit" "$enabled" "$active" >> "$STATE_FILE"
}

restore_unit() {
  local unit=$1 line was_enabled was_active
  [ -f "$STATE_FILE" ] || return 0
  line=$(awk -F '\t' -v u="$unit" '$1 == "u" && $2 == u { print; exit }' "$STATE_FILE")
  [ -n "$line" ] || return 0
  was_enabled=$(printf '%s\n' "$line" | cut -f3)
  was_active=$(printf '%s\n' "$line" | cut -f4)
  if [ "$was_enabled" = "enabled" ]; then
    sudo systemctl enable "$unit" >/dev/null 2>&1 || return 1
  fi
  if [ "$was_active" = "active" ]; then
    sudo systemctl start "$unit" >/dev/null 2>&1 || return 1
  fi
  return 0
}

apply_group() {
  local id=$1 ok keys schema key want cur units unit
  ok=1
  case "$id" in
    gnome-*)
      keys=$(group_keys "$id")
      while IFS='|' read -r schema key want; do
        [ -n "$schema" ] || continue
        if ! record_gsetting "$schema" "$key"; then
          ok=0
          continue
        fi
        gsettings set "$schema" "$key" "$want" || ok=0
        cur=$(gsettings get "$schema" "$key" 2>/dev/null || true)
        if [ "$cur" != "$want" ]; then
          ok=0
        fi
      done < <(printf '%s\n' "$keys")
      ;;
    *)
      units=$(group_units "$id")
      while IFS= read -r unit; do
        [ -n "$unit" ] || continue
        unit_ready "$unit" || continue
        if ! record_unit "$unit"; then
          ok=0
          continue
        fi
        sudo systemctl disable --now "$unit" >/dev/null 2>&1 || ok=0
        if unit_on "$unit"; then
          ok=0
        fi
      done < <(printf '%s\n' "$units")
      ;;
  esac
  [ "$ok" -eq 1 ]
}

undo_group() {
  local id=$1 ok keys schema key units unit
  ok=1
  case "$id" in
    gnome-*)
      keys=$(group_keys "$id")
      while IFS='|' read -r schema key want; do
        [ -n "$schema" ] || continue
        restore_gsetting "$schema" "$key" || ok=0
      done < <(printf '%s\n' "$keys")
      ;;
    *)
      units=$(group_units "$id")
      while IFS= read -r unit; do
        [ -n "$unit" ] || continue
        unit_present "$unit" || continue
        restore_unit "$unit" || ok=0
      done < <(printf '%s\n' "$units")
      ;;
  esac
  [ "$ok" -eq 1 ]
}

show_status() {
  local id state active total
  active=0
  total=0
  say ""
  say "${BOLD}Status${RESET}"
  for id in $TWEAK_GROUPS; do
    total=$((total + 1))
    if group_active "$id"; then
      state="${GREEN}ON${RESET}"
      active=$((active + 1))
    else
      state="${DIM}OFF${RESET}"
    fi
    printf '  %-46s %s\n' "$(group_title "$id")" "$state"
  done
  say "  $active of $total groups active."
}

apply_all() {
  local id title ok failures skipped reason
  mkdir -p "$STATE_DIR" || die "Cannot create $STATE_DIR"
  chmod 700 "$STATE_DIR" 2>/dev/null || true
  failures=0
  skipped=0
  say ""
  say "${BOLD}Apply${RESET}"
  for id in $TWEAK_GROUPS; do
    title=$(group_title "$id")
    printf '  %-46s ' "$title"
    reason=$(group_skip_reason "$id")
    if [ -n "$reason" ]; then
      say "${DIM}skipped: $reason${RESET}"
      skipped=$((skipped + 1))
      continue
    fi
    if apply_group "$id"; then
      say "${GREEN}ok${RESET}"
    else
      say "${RED}failed${RESET}"
      failures=$((failures + 1))
    fi
  done
  show_status
  if [ "$skipped" -gt 0 ]; then
    say ""
    say "$skipped group(s) skipped. See the notes above."
  fi
  if [ "$failures" -gt 0 ]; then
    say ""
    say "$failures group(s) failed. Check the messages above."
    return 1
  fi
  return 0
}

undo_all() {
  local id title ok failures skipped reason
  if [ ! -f "$STATE_FILE" ]; then
    say "No saved values found. Nothing to undo."
    return 0
  fi
  failures=0
  skipped=0
  say ""
  say "${BOLD}Undo${RESET}"
  for id in $TWEAK_GROUPS; do
    title=$(group_title "$id")
    printf '  %-46s ' "$title"
    reason=$(group_undo_skip_reason "$id")
    if [ -n "$reason" ]; then
      say "${DIM}skipped: $reason${RESET}"
      skipped=$((skipped + 1))
      continue
    fi
    if undo_group "$id"; then
      say "${GREEN}ok${RESET}"
    else
      say "${RED}failed${RESET}"
      failures=$((failures + 1))
    fi
  done
  show_status
  if [ "$skipped" -gt 0 ]; then
    say ""
    say "$skipped group(s) skipped. See the notes above."
  fi
  if [ "$failures" -gt 0 ]; then
    say ""
    say "$failures group(s) failed. Check the messages above."
    return 1
  fi
  return 0
}

confirm_apply() {
  local answer
  if [ "$ASSUME_YES" -eq 1 ]; then
    return 0
  fi
  if [ ! -t 0 ]; then
    say "Use --yes when you run without a terminal."
    return 1
  fi
  printf 'Apply all tweaks? [y/N] '
  read -r answer || return 1
  case "$answer" in
    y|Y|yes|YES) return 0 ;;
    *) say "Canceled."; return 1 ;;
  esac
}

menu() {
  local choice
  while :; do
    say ""
    say "${BOLD}Jordans Linux Optimizer${RESET}"
    say "1) Apply all tweaks"
    say "2) Undo all tweaks"
    say "3) Show status"
    say "4) Quit"
    printf 'Choose 1-4: '
    read -r choice || exit 1
    case "$choice" in
      1)
        if confirm_apply; then
          apply_all
        fi
        ;;
      2) undo_all ;;
      3) show_status ;;
      4) say "Bye."; return 0 ;;
      *) say "Enter 1, 2, 3 or 4." ;;
    esac
  done
}

MODE=""
ASSUME_YES=0

while [ $# -gt 0 ]; do
  case "$1" in
    --apply)
      [ -z "$MODE" ] || [ "$MODE" = "apply" ] || die "Choose one of --apply, --undo or --status."
      MODE="apply"
      ;;
    --undo)
      [ -z "$MODE" ] || [ "$MODE" = "undo" ] || die "Choose one of --apply, --undo or --status."
      MODE="undo"
      ;;
    --status)
      [ -z "$MODE" ] || [ "$MODE" = "status" ] || die "Choose one of --apply, --undo or --status."
      MODE="status"
      ;;
    --yes|-y)
      ASSUME_YES=1
      ;;
    --help|-h)
      usage
      exit 0
      ;;
    *)
      usage >&2
      exit 2
      ;;
  esac
  shift
done

[ "$(uname -s 2>/dev/null)" = "Linux" ] || die "This script runs on Linux only."
[ "$(id -u)" -ne 0 ] || die "Run this script as your normal user, not as root."
if ! command -v gsettings >/dev/null 2>&1 && ! command -v systemctl >/dev/null 2>&1; then
  die "Neither gsettings nor systemctl was found."
fi

case "$MODE" in
  apply)
    confirm_apply || exit 1
    apply_all
    exit $?
    ;;
  undo)
    undo_all
    exit $?
    ;;
  status)
    show_status
    exit 0
    ;;
  "")
    if [ -t 0 ] && [ -t 1 ]; then
      menu
    else
      usage
      exit 2
    fi
    ;;
esac
