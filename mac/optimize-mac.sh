#!/bin/bash
# Jordans Mac Optimizer
# Reversible macOS privacy, Finder, Dock and system settings.
# This file is ASCII only. It downloads nothing and sends nothing.
#
# Usage:
#   bash optimize-mac.sh
#   bash optimize-mac.sh --status
#   bash optimize-mac.sh --apply --yes
#   bash optimize-mac.sh --undo --yes

set -u

[ -n "${HOME:-}" ] || { printf 'Error: HOME is not set.\n' >&2; exit 1; }

STATE_DIR="$HOME/.jordans-mac-optimizer"
STATE_FILE="$STATE_DIR/backup.tsv"
TWEAK_GROUPS="ads safari dock finder text window screenshots crash analytics dsstore timemachine guest"
SAFARI_PLIST="$HOME/Library/Containers/com.apple.Safari/Data/Library/Preferences/com.apple.Safari.plist"
SYSTEM_PLIST="/Library/Application Support/CrashReporter/DiagnosticMessagesHistory.plist"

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
Jordans Mac Optimizer

Usage:
  bash optimize-mac.sh            Show the menu
  bash optimize-mac.sh --status   Show the current state
  bash optimize-mac.sh --apply    Apply every tweak (asks first)
  bash optimize-mac.sh --undo     Put back the values saved before the first apply
  bash optimize-mac.sh --yes      Do not ask before apply
  bash optimize-mac.sh --help     Show this text

The script changes only the settings listed in mac/README.md.
It needs macOS 11 or later. It downloads nothing.
EOF
}

group_title() {
  case "$1" in
    ads) say "Apple personalized ads" ;;
    safari) say "Safari search and download privacy" ;;
    dock) say "Dock behaviour" ;;
    finder) say "Finder" ;;
    text) say "Text, keyboard and save dialogs" ;;
    window) say "Window and Quick Look motion" ;;
    screenshots) say "Screenshots and Look Up" ;;
    crash) say "Crash Reporter dialogs" ;;
    analytics) say "Mac analytics and app developer sharing" ;;
    dsstore) say "DS_Store files on network and USB drives" ;;
    timemachine) say "Time Machine prompts" ;;
    guest) say "Guest user" ;;
  esac
}

group_keys() {
  case "$1" in
    ads)
      printf '%s\n' 'com.apple.AdLib|allowApplePersonalizedAdvertising|bool|0'
      ;;
    safari)
      printf '%s\n' \
        'com.apple.Safari|SuppressSearchSuggestions|bool|1' \
        'com.apple.Safari|UniversalSearchEnabled|bool|0' \
        'com.apple.Safari|SearchProviderSuggestions|bool|0' \
        'com.apple.Safari|PreloadTopHit|bool|0' \
        'com.apple.Safari|AutoOpenSafeDownloads|bool|0' \
        'com.apple.Safari|ShowFullURLInSmartSearchField|bool|1'
      ;;
    dock)
      printf '%s\n' \
        'com.apple.dock|show-recents|bool|0' \
        'com.apple.dock|autohide|bool|1' \
        'com.apple.dock|autohide-delay|float|0' \
        'com.apple.dock|launchanim|bool|0' \
        'com.apple.dock|minimize-to-application|bool|1' \
        'com.apple.dock|mineffect|string|scale' \
        'com.apple.dock|mru-spaces|bool|0' \
        'com.apple.dock|expose-animation-duration|float|0'
      ;;
    finder)
      printf '%s\n' \
        'com.apple.finder|AppleShowAllFiles|bool|1' \
        'com.apple.finder|ShowPathbar|bool|1' \
        'com.apple.finder|ShowStatusBar|bool|1' \
        'com.apple.finder|_FXSortFoldersFirst|bool|1' \
        'com.apple.finder|ShowRecentTags|bool|0'
      ;;
    text)
      printf '%s\n' \
        'NSGlobalDomain|NSAutomaticCapitalizationEnabled|bool|0' \
        'NSGlobalDomain|NSAutomaticDashSubstitutionEnabled|bool|0' \
        'NSGlobalDomain|NSAutomaticPeriodSubstitutionEnabled|bool|0' \
        'NSGlobalDomain|NSAutomaticQuoteSubstitutionEnabled|bool|0' \
        'NSGlobalDomain|NSAutomaticSpellingCorrectionEnabled|bool|0' \
        'NSGlobalDomain|AppleShowAllExtensions|bool|1' \
        'NSGlobalDomain|NSNavPanelExpandedStateForSaveMode|bool|1' \
        'NSGlobalDomain|NSNavPanelExpandedStateForSaveMode2|bool|1' \
        'NSGlobalDomain|PMPrintingExpandedStateForPrint|bool|1' \
        'NSGlobalDomain|PMPrintingExpandedStateForPrint2|bool|1'
      ;;
    window)
      printf '%s\n' \
        'NSGlobalDomain|NSAutomaticWindowAnimationsEnabled|bool|0' \
        'NSGlobalDomain|NSWindowResizeTime|float|0' \
        'NSGlobalDomain|QLPanelAnimationDuration|float|0'
      ;;
    screenshots)
      printf '%s\n' \
        'com.apple.screencapture|disable-shadow|bool|1' \
        'com.apple.screencapture|show-thumbnail|bool|0' \
        'com.apple.lookup.shared|LookupSuggestionsDisabled|bool|1'
      ;;
    crash)
      printf '%s\n' 'com.apple.CrashReporter|DialogType|string|none'
      ;;
    analytics)
      printf '%s\n' \
        "$SYSTEM_PLIST|AutoSubmit|bool|0" \
        "$SYSTEM_PLIST|ThirdPartyDataSubmit|bool|0"
      ;;
    dsstore)
      printf '%s\n' \
        'com.apple.desktopservices|DSDontWriteNetworkStores|bool|1' \
        'com.apple.desktopservices|DSDontWriteUSBStores|bool|1'
      ;;
    timemachine)
      printf '%s\n' 'com.apple.TimeMachine|DoNotOfferNewDisksForBackup|bool|1'
      ;;
    guest)
      printf '%s\n' '/Library/Preferences/com.apple.loginwindow|GuestEnabled|bool|0'
      ;;
  esac
}

needs_sudo() {
  case "$1" in
    /Library/*) return 0 ;;
    *) return 1 ;;
  esac
}

run_defaults() {
  if needs_sudo "$2"; then
    sudo defaults "$@"
  else
    defaults "$@"
  fi
}

status_value() {
  defaults read "$1" "$2" 2>/dev/null | head -n 1
}

value_of() {
  run_defaults read "$1" "$2" 2>/dev/null | head -n 1
}

record_key() {
  local domain=$1 key=$2 had vtype value existing
  existing=$(awk -F '\t' -v d="$domain" -v k="$key" '$1 == d && $2 == k { print "yes"; exit }' "$STATE_FILE" 2>/dev/null)
  if [ -n "$existing" ]; then
    return 0
  fi
  had=0
  vtype=""
  value=""
  if run_defaults read "$domain" "$key" >/dev/null 2>&1; then
    had=1
    vtype=$(run_defaults read-type "$domain" "$key" 2>/dev/null | sed 's/^Type is //')
    value=$(run_defaults read "$domain" "$key" 2>/dev/null | head -n 1)
  fi
  printf '%s\t%s\t%s\t%s\t%s\n' "$domain" "$key" "$had" "$vtype" "$value" >> "$STATE_FILE"
}

restore_key() {
  local domain=$1 key=$2 line had vtype value b
  [ -f "$STATE_FILE" ] || return 0
  line=$(awk -F '\t' -v d="$domain" -v k="$key" '$1 == d && $2 == k { print; exit }' "$STATE_FILE")
  [ -n "$line" ] || return 0
  had=$(printf '%s\n' "$line" | cut -f3)
  vtype=$(printf '%s\n' "$line" | cut -f4)
  value=$(printf '%s\n' "$line" | cut -f5-)
  if [ "$had" = "0" ]; then
    run_defaults delete "$domain" "$key" >/dev/null 2>&1 || true
    return 0
  fi
  case "$vtype" in
    boolean)
      case "$value" in
        1|true|TRUE|yes|YES) b=true ;;
        *) b=false ;;
      esac
      run_defaults write "$domain" "$key" -bool "$b"
      ;;
    integer)
      run_defaults write "$domain" "$key" -int "$value"
      ;;
    float)
      run_defaults write "$domain" "$key" -float "$value"
      ;;
    string)
      run_defaults write "$domain" "$key" -string "$value"
      ;;
    *)
      return 1
      ;;
  esac
}

write_key() {
  local domain=$1 key=$2 vtype=$3 want=$4 b
  case "$vtype" in
    string)
      run_defaults write "$domain" "$key" -string "$want"
      ;;
    float)
      run_defaults write "$domain" "$key" -float "$want"
      ;;
    integer)
      run_defaults write "$domain" "$key" -int "$want"
      ;;
    *)
      if [ "$want" = "1" ]; then
        b=true
      else
        b=false
      fi
      run_defaults write "$domain" "$key" -bool "$b"
      ;;
  esac
}

group_active() {
  local keys domain key vtype want cur
  keys=$(group_keys "$1")
  while IFS='|' read -r domain key vtype want; do
    [ -n "$domain" ] || continue
    cur=$(status_value "$domain" "$key")
    [ "$cur" = "$want" ] || return 1
  done < <(printf '%s\n' "$keys")
  return 0
}

restart_apps() {
  if pgrep -x Dock >/dev/null 2>&1; then
    killall Dock >/dev/null 2>&1 || true
  fi
  if pgrep -x Finder >/dev/null 2>&1; then
    killall Finder >/dev/null 2>&1 || true
  fi
}

safari_ready() {
  if pgrep -x Safari >/dev/null 2>&1; then
    return 1
  fi
  if [ ! -f "$SAFARI_PLIST" ]; then
    return 2
  fi
  if ! head -c 1 "$SAFARI_PLIST" >/dev/null 2>&1 || [ ! -w "$SAFARI_PLIST" ]; then
    return 3
  fi
  return 0
}

group_skip_reason() {
  case "$1" in
    safari)
      safari_ready
      case $? in
        1) say "quit Safari first" ;;
        2) say "open Safari once, then quit it" ;;
        3) say "grant your terminal Full Disk Access" ;;
      esac
      ;;
  esac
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
  local id title keys domain key vtype want ok cur failures reason skipped
  mkdir -p "$STATE_DIR" || die "Cannot create $STATE_DIR"
  chmod 700 "$STATE_DIR" 2>/dev/null || true
  if ! sudo -v; then
    die "An administrator password is needed. Run this from an administrator account."
  fi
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
    keys=$(group_keys "$id")
    ok=1
    while IFS='|' read -r domain key vtype want; do
      [ -n "$domain" ] || continue
      if ! record_key "$domain" "$key"; then
        ok=0
        continue
      fi
      if ! write_key "$domain" "$key" "$vtype" "$want"; then
        ok=0
        continue
      fi
      cur=$(value_of "$domain" "$key")
      if [ "$cur" != "$want" ]; then
        ok=0
      fi
    done < <(printf '%s\n' "$keys")
    if [ "$id" = "analytics" ] && [ "$ok" -eq 1 ]; then
      sudo chmod 644 "$SYSTEM_PLIST" >/dev/null 2>&1 || true
    fi
    if [ "$id" = "guest" ] && [ "$ok" -eq 1 ]; then
      sudo chmod 644 "/Library/Preferences/com.apple.loginwindow.plist" >/dev/null 2>&1 || true
    fi
    if [ "$ok" -eq 1 ]; then
      say "${GREEN}ok${RESET}"
    else
      say "${RED}failed${RESET}"
      if [ "$id" = "safari" ]; then
        say "  Safari: grant Full Disk Access, quit Safari, and run again."
      fi
      failures=$((failures + 1))
    fi
  done
  restart_apps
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
  say ""
  say "Reopen Safari if you closed it for this run."
  return 0
}

undo_all() {
  local id title keys domain key vtype want ok failures reason skipped
  if [ ! -f "$STATE_FILE" ]; then
    say "No saved values found. Nothing to undo."
    return 0
  fi
  if grep -q '^/Library/' "$STATE_FILE"; then
    if ! sudo -v; then
      die "An administrator password is needed to restore the system settings."
    fi
  fi
  failures=0
  skipped=0
  say ""
  say "${BOLD}Undo${RESET}"
  for id in $TWEAK_GROUPS; do
    title=$(group_title "$id")
    printf '  %-46s ' "$title"
    reason=$(group_skip_reason "$id")
    if [ -n "$reason" ]; then
      say "${DIM}skipped: $reason${RESET}"
      skipped=$((skipped + 1))
      continue
    fi
    keys=$(group_keys "$id")
    ok=1
    while IFS='|' read -r domain key vtype want; do
      [ -n "$domain" ] || continue
      if ! restore_key "$domain" "$key"; then
        ok=0
      fi
    done < <(printf '%s\n' "$keys")
    if [ "$ok" -eq 1 ]; then
      say "${GREEN}ok${RESET}"
      if [ "$id" = "analytics" ] || [ "$id" = "guest" ]; then
        sudo chmod 644 "$SYSTEM_PLIST" >/dev/null 2>&1 || true
        sudo chmod 644 "/Library/Preferences/com.apple.loginwindow.plist" >/dev/null 2>&1 || true
      fi
    else
      say "${RED}failed${RESET}"
      if [ "$id" = "safari" ]; then
        say "  Safari: grant Full Disk Access, quit Safari, and run again."
      fi
      failures=$((failures + 1))
    fi
  done
  restart_apps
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
  say ""
  say "Reopen Safari if you closed it for this run."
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
    say "${BOLD}Jordans Mac Optimizer${RESET}"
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

[ "$(uname -s 2>/dev/null)" = "Darwin" ] || die "This script runs on macOS only."
command -v defaults >/dev/null 2>&1 || die "The macOS defaults command was not found."
[ "$(id -u)" -ne 0 ] || die "Run this script as your normal user, not with sudo."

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
