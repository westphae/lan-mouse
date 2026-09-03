# Local operational tooling

Not upstream material. These accompany `crash.md` in the repository root and
exist so the analysis and tooling are backed up somewhere other than one
machine.

| file | what it does |
|---|---|
| `fd-corr.sh` | samples Hyprland fd count every 2s alongside lan-mouse activity counters |
| `fd-watchdog.sh` | desktop-notifies at 50/65/80/90% of Hyprland's fd limit, so the compositor can be restarted deliberately rather than crashing on EMFILE |
| `lanmouse-bundle-selfcontain.sh` | makes a built macOS `.app` genuinely self-contained by resolving `@rpath/<name>` deps that upstream's `copy-macos-dylib.sh` skips, then ad-hoc re-signs |
| `lanmouse-hammerspoon-hotkeys.lua` | draft macOS hotkeys for activating/deactivating lan-mouse clients |

Caveat on `fd-corr.sh`: it logs `HH:MM:SS` with no date, so any analysis that
sorts or compares times lexicographically will scramble rows across midnight.
Split by row order instead. Its `DRIVING`/`idle` tag is also unreliable —
`syscr`/`rchar` turned out not to track this daemon's socket reads.
