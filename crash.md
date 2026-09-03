# Investigation notes: fd exhaustion + xdg-desktop-portal abort (2026-09-02)

Written by an external agent that diagnosed a crash on the host machine
(`newton`, Omarchy/Arch, Hyprland 0.56.2). lan-mouse is a **suspect, not a
proven cause**. This file exists so someone with knowledge of this codebase can
confirm or eliminate it. Please read the "What would exonerate lan-mouse"
section — eliminating it is a completely acceptable outcome and is genuinely
possible on the evidence below.

## TL;DR

Hyprland exhausted its file descriptors (limit 524288) and took down
`xdg-desktop-portal` and then itself. lan-mouse was the only active
`org.freedesktop.portal.InputCapture` client and had driven **573 InputCapture
sessions in 10.7 hours**, each one performing a fresh `ConnectToEIS`.

**lan-mouse's own process was clean: 15 open fds.** It is not leaking
descriptors in its own address space. The open question is whether its session
churn causes the *compositor side* (Hyprland / xdg-desktop-portal-hyprland) to
allocate EIS sockets it never reclaims.

Important honesty check: 573 sessions cannot by themselves account for 524288
fds — that would require ~915 leaked fds per session, which is not credible. So
either the leak is per-*event* rather than per-session, or the real source is
something else entirely. **Do not assume the session count is the answer.**

## Environment

| | |
|---|---|
| lan-mouse | 0.11.0 (Arch pkg `lan-mouse 0.11.0-1`, installed 2026-09-01 21:55) |
| repo state | branch `local/macos-scroll-fix-v0.11.0`, HEAD `b869bce` |
| ashpd | 0.13.9 |
| reis | 0.5.0 |
| compositor | Hyprland 0.56.2-1, `RLIMIT_NOFILE` soft=hard=524288 |
| portal | xdg-desktop-portal 1.22.1-2, xdg-desktop-portal-hyprland 1.4.1-1 |
| libei | 1.6.0-1 |
| daemon uptime | started 2026-09-01 21:57:39, still running after the incident |

lan-mouse was installed roughly 20 hours before the first fd exhaustion ever
recorded on this boot. That temporal correlation is the main reason it is a
suspect.

## Timeline (from `journalctl`)

```
07:34:16  first InputCapture session of the boot (input-capture-0)
          ... 573 sessions created over the next ~10.7 hours ...
18:16:47  input-capture-572
18:16:57  Hyprland[1867]: error marshalling arguments for keymap:
                          dup failed: Too many open files      <-- first EMFILE
18:17:36  xdph fails ConnectToEIS -> "EIS fd is not ready"
18:17:36  xdg-desktop-portal SIGABRT                            <-- portal dies
18:17:37  portal restarts
18:17:46  omarchy-shell begins crash-looping (Wayland: Invalid argument)
18:18:19  Hyprland[1867]: failed to accept: Too many open files
          -> SIGABRT in CEventManager::flushClient              <-- compositor dies
18:19:25  full session restart, everything healthy again
```

The ordering matters: **fd exhaustion came first (18:16:57), 39 seconds before
the portal crash.** lan-mouse did not "cause the portal crash" directly — the
portal crashed because it could not get an fd.

## Definitively NOT lan-mouse bugs

Please don't spend time on these:

1. **The `xdg-desktop-portal` abort is an upstream portal bug.** In
   `src/input-capture.c:1449` (`handle_connect_to_eis`), when the backend fails,
   the portal logs `Failed to ConnectToEIS: …` and then falls through into the
   *success* reply path, calling the completion helper with a NULL GVariant
   where the `h` fd handle belongs. `g_variant_new("(@h)", NULL)` raises
   `G_LOG_LEVEL_ERROR`, which is unconditionally fatal in GLib → `abort()`.

   Any client can trigger this, including a perfectly well-behaved one. All it
   takes is the backend failing `ConnectToEIS` once.

   (Symbolizing note for anyone re-reading that backtrace: frame #13 is labelled
   `xdp_dbus_camera_complete_open_pipewire_remote`. That is identical-code
   folding — the camera portal is *not* involved. Frames #14 and #20 confirm
   `ConnectToEIS`.)

2. **Hyprland aborting on EMFILE is an upstream Hyprland bug** —
   `CEventManager::flushClient` → `wl_event_source_fd_update` does not survive
   fd exhaustion.

3. `omarchy-shell`'s restart loop is a downstream casualty, not a cause.

So: the only question for this project is **whether lan-mouse drove the
compositor into fd exhaustion.**

## Why lan-mouse is suspected

`input-capture/src/libei.rs`, `do_capture()` (line 250):

The outer `loop {` at **line 267** rebuilds the whole capture session on every
iteration. `session.take()` (line ~300) yields `Some` only on the very first
pass; every subsequent iteration hits **line 302**:

```rust
None => create_session(input_capture).await?.0,
```

and then `do_capture_session()` immediately performs a fresh EIS connection at
**line 362**:

```rust
let (context, _conn, ei_event_stream) = connect_to_eis(input_capture, session).await?;
```

`connect_to_eis` (line 174) receives an fd from the portal and wraps it in a
`UnixStream`. **Each iteration therefore asks the compositor for a brand-new EIS
socket.**

What makes the loop spin:

- `zones_changed` (subscribed line 265) — any monitor/zone change restarts it.
- capture events (client create/destroy).
- **`ei_devices_changed` (lines 428, 444, checked 451)** — this is the one worth
  scrutinising. The comment says:

  ```rust
  /* for whatever reason, GNOME seems to kill the session
   * as soon as devices are added or removed, so we need
   * to cancel */
  ```

  This was a GNOME workaround. If Hyprland/xdph also emits device add/remove
  churn, this `break` re-enters the outer loop and forces a full session +
  `ConnectToEIS` rebuild every time a device blips. That is a plausible engine
  for hundreds of sessions per day, and possibly far more EIS connections than
  the session count suggests.

Corroborating signal: the portal logged **`Invalid session type for signal` 273
times** on this boot. That message fires when the portal receives a signal for a
session whose type doesn't match — consistent with signals arriving for sessions
lan-mouse has already closed. That smells like a **session lifecycle race**, and
stale sessions on the compositor side are exactly the kind of thing that would
hold EIS fds open.

Also note lines 320-324: both teardown calls swallow failures into `log::warn!`:

```rust
if let Err(e) = input_capture.disable(&session, Default::default()).await { log::warn!(...) }
if let Err(e) = session.close().await { log::warn!(...) }
```

If `session.close()` was failing on this machine, sessions would never be
released backend-side and nothing would be obvious in normal operation. **Check
the daemon logs for these two warnings** — if they are firing, that is a very
strong lead.

## What would exonerate lan-mouse

Any of these findings clears the project:

- Hyprland's fd count climbs at the same rate with lan-mouse stopped (leak is
  elsewhere — a screencopy/dmabuf leak in xdph is an alternative suspect).
- `ls /proc/$(pgrep -x Hyprland)/fd` shows the accumulating fds are **not**
  EIS/`socket:` types.
- Session count over the leak window is flat while fds climb (rules out
  per-session causation).
- `session.close()` / `disable()` warnings are absent from the daemon logs.

## Suggested instrumentation

The leak did not reproduce during a 3-minute idle sample (fd count flat at
145-153) — **but that sample was void**, because zero InputCapture sessions were
created in the window. The path has to be exercised.

```bash
# 1. Baseline. Watch compositor fds while exercising the barrier.
watch -n10 'ls /proc/$(pgrep -x Hyprland)/fd | wc -l'

# 2. Drive the barrier: push the pointer across the shared screen edge
#    ~50 times. Note whether the count returns to baseline or ratchets up.

# 3. Correlate with session churn:
journalctl --user -f | grep -E "input-capture|sessionId"

# 4. Identify what type of fd is accumulating:
ls -l /proc/$(pgrep -x Hyprland)/fd | awk '{print $NF}' \
  | sed -E 's/[0-9]+$//' | sort | uniq -c | sort -rn | head

# 5. Same for the backend, which is where EIS sockets are actually served:
ls /proc/$(pgrep -f xdg-desktop-portal-hyprland)/fd | wc -l
```

Baseline on a healthy session: Hyprland ~147, xdph ~23, portal ~24.

The decisive experiment is **step 2 with lan-mouse running vs. stopped.** If
fds ratchet only with lan-mouse active, the churn is implicated even if the
per-session arithmetic doesn't work out — that would point at a per-event rather
than per-session allocation.

## Specific questions worth answering

1. Does `ei_devices_changed` fire on Hyprland at all? If it does, how often? It
   was added for GNOME; gating it per-compositor may cut the churn dramatically.
2. Does the outer loop need to call `create_session` every iteration, or can the
   session be reused across barrier crossings? Reusing it would collapse both
   the session count and the `ConnectToEIS` count.
3. Are `session.close()` / `disable()` returning errors in practice? They are
   currently invisible above `warn`.
4. Is the `Invalid session type for signal` storm caused by lan-mouse closing a
   session while signals are still in flight, and does the backend release the
   EIS fd in that case?

## Reproduction status

**Not reproduced.** Single occurrence — `"EIS fd is not ready"` has appeared
exactly once, ever, on this machine. The portal's fatal path only fires when
the backend fails `ConnectToEIS`, which here required pre-existing fd
exhaustion. Expect this to need hours of soak time, not a quick test.

---

# Findings from the host maintainer (2026-09-02, evening)

Investigated on `newton` with access to the lan-mouse daemon's own 20-hour log
spanning the incident, plus live experiments on the post-crash session.

## 1. The accumulating fds are NOT sockets or EIS — criterion #2 is met

At the time of measurement Hyprland held 2902 fds:

```
2601  (deleted)            <-- all /dev/shm/<uuid>
  61  anon_inode:[eventpoll]
  28  /dmabuf:
  11  /dev/input/event
   6  /dev/dri/renderD128
   ~8 socket:[...]         <-- a handful, not thousands
```

Every leaked descriptor is an unlinked POSIX shm segment,
`/dev/shm/<uuid> (deleted)`, with the *same* uuid dup'd hundreds of times
(478 copies of one segment). `/dev/shm` itself is empty on disk and **only
Hyprland holds them** — the creating client already closed its copy.

This satisfies the file's own exoneration criterion:

> `ls /proc/$(pgrep -x Hyprland)/fd` shows the accumulating fds are **not**
> EIS/`socket:` types.

The EIS-socket theory is dead. Whatever leaks, it leaks **shm keymap
segments**, which is consistent with Hyprland's first EMFILE being
`error marshalling arguments for keymap: dup failed`.

## 2. `session.close()` / `disable()` never failed — criterion #4 is met

Exact strings from `input-capture/src/libei.rs:321,324` are
`input_capture.disable(&session) {e}` and `session.close(): {e}`.

**Zero occurrences in 20 hours of daemon logs.** Teardown succeeded every
time. Question 3 in the original file is answered: no, they are not
returning errors.

## 3. Ruled out as the shm source

- **wayvnc** — 11 fds total, no shm segments, no VNC client connected.
- **Chrome** — uses `.com.google.Chrome.XXXXXX`, not uuid names.

Both lan-mouse (n=2) and xdg-desktop-portal-hyprland (n=1) *do* hold
uuid-named shm segments, so these segments are associated with the
InputCapture/EIS path.

## 4. MECHANISM REPRODUCED (accidentally) — the important result

Attempting to mitigate by running `lan-mouse --capture-backend dummy`
produced a **hot loop**: `releasing capture: no active client at this
position` fired **167,251 times in 5 minutes (~558/s)**.

While that loop ran, Hyprland's fd count climbed:

```
18:45:24  2670
18:46:24  3975   +1305
18:47:24  4341    +366
18:48:25  5134    +793     <-- dummy backend reverted at 18:48:24
18:49:25  5524    +390
18:50:25  5524       0
18:51:25  5873    +349
18:52:25  5873       0     <-- flat; 90s spot check: 5873 -> 5872
```

**A spinning capture loop leaks Hyprland fds at roughly 400-1300/min.** With
the normal `input-capture-portal` backend and no spin, the count is flat.

This resolves the arithmetic objection in the TL;DR. The leak is not
per-*session* (915 fds/session is indeed absurd); it is **per loop
iteration**, and the loop can iterate orders of magnitude faster than
sessions appear in any log. At ~800 fds/min sustained, 524288 fds takes
~11 hours. The crashed session ran 07:34 -> 18:16 = **10.7 hours.**

WARNING for anyone repeating this: do NOT use `--capture-backend dummy` as a
mitigation. It is far worse than the default.

## 5. What this does and does not prove

**Does:** the capture loop is a demonstrated mechanism for exactly this
failure — right fd type, right subsystem (keymap), right order of magnitude,
right timescale.

**Does not:** show the loop was actually spinning on the day of the crash.
Against that hypothesis: the daemon logged only 232 "no active client"
releases in 20 hours, and capture activity was at its *lowest* in the two
hours before the fd exhaustion (T13:58, T14:88, T17:60 vs **T22:6, T23:4**).
Portal-side churn in the final 20 minutes was modest — 306 input-capture
entries, 100 keymap compiles — not 558/s.

So either the crash-day spin happened in a path that logs nothing (the
`ei_devices_changed` -> `create_session` rebuild in question 1 is the
obvious candidate, and it is silent), or the real consumer is a different
shm client and lan-mouse remains a bystander.

Keymap compile rate did accelerate ~10x into the failure, which is
suggestive but not conclusive:

```
13:00  38    16:00  44    18:00  111 (in 17 min)
14:00  90    17:00 148
```

## 6. Recommended next step

A logged sampler now runs as a systemd user unit, writing
`~/.local/state/fd-samples.tsv` every 60s (hyprland / xdph / portal /
lan-mouse fd counts):

```
systemctl --user status fd-sampler
```

Correlate its output against `[LOG] [input-capture]` volume in the journal
over a full day. If fds ratchet in lockstep with input-capture churn, the
loop is confirmed; if they climb while capture is quiet, look for another
shm client.

---

# REVISION (same evening, after operator feedback)

**Section 4 above is wrong and is superseded by this section.** The operator
pointed out he was actively driving newton from the macOS emitter during the
exact window I attributed to the `--capture-backend dummy` spin. The two
overlapped, so that attribution was confounded. `dummy` is still a bad idea
(167k log lines in 5 min) but it is NOT established as the fd driver.

## The actual mechanism, reproduced on demand

`lan-mouse --emulation-backend wlroots test-emulation` — which exercises only
the `zwlr_virtual_pointer` / `zwp_virtual_keyboard` emulation path, no network,
no capture — leaks Hyprland fds reproducibly:

```
run 1 (25s):  6164 -> 6301 fds          (+137)
run 2 (12s):  shm_fds 5843 -> 6008      (+165) across +2 new segments
              => ~82 leaked fds per new keymap segment
```

Growth is **stepwise at device creation, not per input event**: a jump of +101
as the virtual devices come up, then flat for the rest of the run.

## Why it is a keymap-broadcast leak

At the time of sampling Hyprland held **5843 shm fds spanning only 148 distinct
segments**, i.e. the same segments dup'd over and over:

```
1645 dups  /dev/shm/b33ee8d6-... (deleted)
 478 dups  /dev/shm/48ea908c-... (deleted)
 339 dups  /dev/shm/c984100f-... (deleted)
```

Hyprland was serving ~196 wayland client sockets. One keymap fd dup'd out to
every `wl_keyboard` resource is ~O(clients); 1645 dups of a single segment means
that broadcast happened repeatedly and **the old dups were never closed**.

This is consistent with the very first EMFILE symptom:

```
Hyprland[1867]: error marshalling arguments for keymap: dup failed:
                Too many open files
```

It failed on a keymap `dup()` because keymap `dup()`s are what filled the table.

## Revised verdict

- **The leak is a Hyprland bug**: it retains dup'd keymap shm fds instead of
  closing its copies after sending them to clients.
- **lan-mouse is the trigger, not the leaker.** Its own process stayed at 15-16
  fds throughout, exactly as the original note said. But every virtual-device
  creation — emulation devices on client-enter, and EIS devices on each
  InputCapture session — mints a keymap and triggers a broadcast.
- **The arithmetic now closes.** 899 xkbcomp compiles were logged over the
  10.7h boot. At 82-500 dups per broadcast (the cost rises as more clients
  connect during the day) that is 74k-450k fds, the right order of magnitude
  for the 524288 limit. The original TL;DR's "915 fds per session is not
  credible" objection dissolves: the multiplier is the *client count*, not a
  constant.

## What this means for each project

**Hyprland** — the real bug. Worth reporting: keymap fds dup'd per
`wl_keyboard` resource are never released, so any client that repeatedly
creates virtual keyboards will exhaust the compositor's fd table.

**lan-mouse** — not at fault, but is the most effective way to trigger it.
Question 2 in the original note ("does the outer loop need to call
create_session every iteration, or can the session be reused?") is now clearly
worth doing: reusing devices across barrier crossings would cut keymap
creations, and with them the exposure, by a large factor.

**Do not** use `--capture-backend dummy` as a workaround.

## Measurement tooling left running

`fd-corr.service` (user unit) samples every 2s to
`~/.local/state/fd-corr.tsv`, recording Hyprland fd deltas alongside
lan-mouse's `syscr`/`rchar` deltas, tagging intervals `DRIVING` when the
daemon is actually reading input. To confirm against real usage rather than
`test-emulation`: drive the receiver for ~60s, return to the emitter for ~60s,
repeat, then compare `d_fds` in `DRIVING` vs `idle` rows.
