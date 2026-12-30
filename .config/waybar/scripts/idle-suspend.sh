#!/usr/bin/env bash
# Auto-suspend control for waybar + hypridle.
#
#   (no args)   waybar JSON
#   toggle      left click: automatic suspend on/off
#   menu        right click: pick a time, pause for a while, suspend now
#   fire SECS   hypridle on-timeout: suspend if SECS is the chosen time
#   cancel      hypridle on-resume: activity came back, drop a pending wait
#
# hypridle has one listener per time in TIMES; only the chosen one acts, so
# changing the time needs no hypridle restart. Keep both lists in sync.

set -euo pipefail

TIMES=(1800 3600 7200 10800 18000)
DEFAULT=10800
SIGNAL=8   # "signal" of custom/idle-suspend in modules.jsonc

state_dir="${XDG_STATE_HOME:-$HOME/.local/state}/idle-suspend"
time_file="$state_dir/time"      # chosen idle time, seconds
pause_file="$state_dir/paused"   # "off", or the epoch when the pause ends
pid_file="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/idle-suspend.pid"
mkdir -p "$state_dir"

human() {
  local m=$(( ($1 + 59) / 60 ))
  if (( m < 60 )); then printf '%dm' "$m"
  elif (( m % 60 == 0 )); then printf '%dh' $((m / 60))
  else printf '%dh%02d' $((m / 60)) $((m % 60)); fi
}

load() {
  chosen=$(cat "$time_file" 2>/dev/null || true)
  [[ "$chosen" =~ ^[0-9]+$ ]] || chosen=$DEFAULT
  paused=$(cat "$pause_file" 2>/dev/null || true)
  left=0
  if [[ "$paused" =~ ^[0-9]+$ ]]; then
    left=$(( paused - $(date +%s) ))
    (( left > 0 )) || { left=0; paused=""; }
  elif [[ "$paused" != off ]]; then
    paused=""
  fi
}

refresh() { pkill "-RTMIN+$SIGNAL" -x waybar || true; }

status() {
  local value class tip
  if [[ "$paused" == off ]]; then
    value="off"; class="off"
    tip="Suspensão automática desligada"
  elif [[ -n "$paused" ]]; then
    value="+$(human "$left")"; class="paused"
    tip="Pausada até $(date -d "@$paused" +%H:%M), depois volta a $(human "$chosen")"
  else
    value=$(human "$chosen"); class="on"
    tip="Suspende após $(human "$chosen") sem uso"
  fi
  printf '{"text":"<span foreground='\''#727169'\''>slp</span>:%s","tooltip":"%s\\n\\nEsquerdo: liga/desliga\\nDireito: opções","class":"%s"}\n' \
    "$value" "$tip" "$class"
}

# Left edge that centers a menu of width $1 on the pointer, kept on screen.
menu_x() {
  python3 - "$1" <<'PY' 2>/dev/null || echo 0
import json, subprocess, sys
run = lambda *a: subprocess.check_output(["hyprctl", *a], text=True)
width = int(sys.argv[1])
x, y = (int(float(v)) for v in run("cursorpos").split(","))
left, screen = 0, 1920
for m in json.loads(run("monitors", "-j")):
    w, h = m["width"], m["height"]
    if m["transform"] % 2:
        w, h = h, w
    w, h = w / m["scale"], h / m["scale"]
    if m["x"] <= x < m["x"] + w and m["y"] <= y < m["y"] + h:
        left, screen = m["x"], w
print(int(max(4, min(x - left - width / 2, screen - width - 12))))
PY
}

menu() {
  # A second right click closes the open menu.
  if pkill -f 'wofi .*--prompt slp'; then exit 0; fi

  local t mark choice x width=240
  x=$(menu_x "$width")
  choice=$({
    for t in "${TIMES[@]}"; do
      mark=" "
      [[ -z "$paused" && "$t" == "$chosen" ]] && mark="*"
      printf '%s suspender após %s\n' "$mark" "$(human "$t")"
    done
    printf '%s\n' "  pausar por 2h" "  pausar por 8h"
    mark=" "; [[ "$paused" == off ]] && mark="*"
    printf '%s nunca suspender\n' "$mark"
    printf '  suspender agora\n'
  } | wofi --dmenu --prompt slp --hide-search --cache-file /dev/null \
        --location top_left --xoffset "$x" --yoffset 4 --width "$width" --lines 9 \
        --style "$HOME/.config/waybar/idle-menu.css") || exit 0

  case "$choice" in
    *"suspender agora") systemctl suspend ;;
    *"nunca suspender") echo off > "$pause_file" ;;
    *"pausar por 2h") echo $(( $(date +%s) + 7200 )) > "$pause_file" ;;
    *"pausar por 8h") echo $(( $(date +%s) + 28800 )) > "$pause_file" ;;
    *"suspender após "*)
      for t in "${TIMES[@]}"; do
        if [[ "${choice##* }" == "$(human "$t")" ]]; then
          echo "$t" > "$time_file"
          rm -f "$pause_file"
        fi
      done ;;
  esac
  refresh
}

fire() {
  [[ "$1" == "$chosen" && "$paused" != off ]] || exit 0
  # Paused: wait for the pause to end. Activity kills this through "cancel".
  if [[ -n "$paused" ]]; then
    echo $$ > "$pid_file"
    trap 'rm -f "$pid_file"; kill $(jobs -p) 2>/dev/null || true' EXIT
    trap 'exit 0' TERM
    sleep "$left" & wait $!
  fi
  ${IDLE_SUSPEND_CMD:-systemctl suspend}
}

load
case "${1:-}" in
  "") status ;;
  toggle)
    if [[ -n "$paused" ]]; then rm -f "$pause_file"; else echo off > "$pause_file"; fi
    refresh ;;
  menu) menu ;;
  fire) fire "${2:?seconds}" ;;
  cancel) [[ -f "$pid_file" ]] && kill "$(cat "$pid_file")" 2>/dev/null || true ;;
  *) echo "usage: ${0##*/} [toggle|menu|fire SECS|cancel]" >&2; exit 2 ;;
esac
