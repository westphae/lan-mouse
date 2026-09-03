#!/bin/bash
# Correlate Hyprland fd growth against lan-mouse input activity.
# Columns are per-interval DELTAS so the correlation is readable directly.
OUT="${1:-$HOME/.local/state/fd-corr.tsv}"
INT="${2:-2}"
printf 'time\tinterval_s\thypr_fds\td_fds\tlm_syscr\td_syscr\tlm_rchar\td_rchar\tactive\n' > "$OUT"
hp() { pgrep -x Hyprland | head -1; }
lp() { pgrep -x lan-mouse | head -1; }
pf=0; ps_=0; pr=0; first=1
while :; do
  H=$(hp); L=$(lp)
  f=$(ls /proc/$H/fd 2>/dev/null | wc -l)
  s=$(sed -n 's/^syscr: //p' /proc/$L/io 2>/dev/null); s=${s:-0}
  r=$(sed -n 's/^rchar: //p' /proc/$L/io 2>/dev/null); r=${r:-0}
  if [ $first -eq 0 ]; then
    df=$((f-pf)); ds=$((s-ps_)); dr=$((r-pr))
    # "active" = lan-mouse is reading input events at a meaningful rate
    if [ "$ds" -gt 20 ]; then a=DRIVING; else a=idle; fi
    printf '%s\t%s\t%s\t%+d\t%s\t%+d\t%s\t%+d\t%s\n' \
      "$(date +%H:%M:%S)" "$INT" "$f" "$df" "$s" "$ds" "$r" "$dr" "$a" >> "$OUT"
  fi
  pf=$f; ps_=$s; pr=$r; first=0
  sleep "$INT"
done
