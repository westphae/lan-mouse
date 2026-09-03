#!/bin/bash
# Warn before Hyprland exhausts its fd table (see ~/projects/lan-mouse/crash.md).
# The leak is a Hyprland keymap-fd leak; fds are only reclaimed by restarting
# the compositor, so the goal is a PLANNED logout rather than an EMFILE abort.
STATE=$HOME/.local/state/fd-watchdog.level
touched=0
while :; do
  HP=$(pgrep -x Hyprland | head -1)
  if [ -n "$HP" ]; then
    n=$(ls /proc/$HP/fd 2>/dev/null | wc -l)
    lim=$(awk '/^Max open files/{print $4}' /proc/$HP/limits 2>/dev/null)
    lim=${lim:-524288}
    pct=$(( n * 100 / lim ))
    prev=$(cat "$STATE" 2>/dev/null || echo 0)
    for t in 50 65 80 90; do
      if [ "$pct" -ge "$t" ] && [ "$prev" -lt "$t" ]; then
        urg=critical; [ "$t" -lt 80 ] && urg=normal
        notify-send -u "$urg" "Hyprland fd usage ${pct}%" \
          "$n / $lim descriptors. Leaked keymap fds are only freed by restarting Hyprland — log out and back in at a convenient point."
        echo "$t" > "$STATE"; touched=1
      fi
    done
    [ "$pct" -lt 50 ] && [ "$touched" = 1 ] && { echo 0 > "$STATE"; touched=0; }
  fi
  sleep 300
done
