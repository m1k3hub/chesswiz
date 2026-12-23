# X11 windows take 30–100 ms to map under Mutter (Xwayland), vs <1 ms without a window manager

## Summary

On GNOME Wayland, mapping a plain X11 toplevel (Tk 8.6 `wm deiconify`) blocks
for 30–100 ms; each dialog an X11 app opens feels sluggish. CPU is idle during
the wait. The same window maps in under 1 ms on Xvfb, in 0 ms on rootful
Xwayland without a window manager, and in 8–11 ms on rootful Xwayland under
openbox. Mutter's map handling seems to be the main cost.

## Environment

- Ubuntu 26.04.1 LTS, GNOME Shell 50.1-0ubuntu1.3, mutter 50.1-0ubuntu2.4
- Xwayland 24.1.10
- NVIDIA Quadro RTX 4000 + Quadro P4000, driver 580.178.04
- 2560x1440 @ 144 Hz (frame ≈ 7 ms)
- Tk 8.6.15/8.6.17 (`wish`)

## Reproducer

```tcl
# map-latency.tcl — run with: wish map-latency.tcl
package require Tk
wm withdraw .
proc ms {script} { set t [clock microseconds]; uplevel 1 $script; expr {([clock microseconds]-$t)/1000.0} }
for {set i 0} {$i < 10} {incr i} {
	set w [toplevel .t$i]
	wm withdraw $w
	pack [label $w.l -text "dialog $i"] -padx 40 -pady 30
	update idletasks
	set map  [ms { wm deiconify $w; update idletasks }]
	set move [ms { wm geometry $w +[expr {200+$i*10}]+200; update idletasks }]
	puts [format "map %6.1f ms   move %6.1f ms" $map $move]
	destroy $w
	update
}
exit
```

Tk waits for `MapNotify` after mapping a toplevel, so `map` is the time from
`XMapWindow` until the server reports the window mapped.

## Results

| Setup | map | move |
|---|---|---|
| GNOME Wayland session (Xwayland + Mutter) | 28–84 ms (typ. 30–42) | 6–9 ms, outliers to 91 ms |
| Xvfb | 0.2–0.5 ms | 0.1–0.2 ms |
| Rootful `Xwayland :5 -decorate`, no WM | 0 ms | 0 ms |
| Rootful Xwayland + openbox | 8–11 ms | 6–32 ms |

Earlier runs on the GNOME session measured map times up to 123 ms for decorated
windows and 33–61 ms for windows without decorations (Motif hints), so frame
creation is not the whole cost.

Ruled out:
- CPU time: strace shows the client blocked in `poll` on the X socket, and
  simple X requests return at once.
- GNOME Shell extensions: disabling tiling-assistant, ding, windowsNavigator
  and system-monitor did not change the timings.
- App code: the same calls cost nothing on Xvfb.

## Where the time seems to go (reading mutter 50.1 source)

- Showing an X11 window is deferred to the next stage update:
  `META_QUEUE_CALC_SHOWING` → `META_LATER_CALC_SHOWING`, run from the stage's
  `before-update` signal (`src/compositor/meta-later.c`). The map waits for a
  frame rather than happening when the MapRequest is handled.
- Decorated windows also wait for the `mutter-x11-frames` client: the
  `_MUTTER_NEEDS_FRAME` property, then the frame window's MapRequest
  (`src/x11/meta-x11-frame.c`, `src/x11/events.c`).

At 144 Hz, 30–100 ms is 4–14 frames, much more than the one frame the deferral
alone would cost, so something else in the map path seems to wait several
frames.

## X event timeline of one map

Recorded with a client selecting SubstructureNotify/PropertyChange on the
root and on new windows (times relative to the Tk toplevel's creation):

```
 +0.0  Tk wrapper created, client reparented into it
 +4.4  mutter sets _MUTTER_NEEDS_FRAME on the client
 +5.3  mutter-x11-frames creates the frame window
 +9.7  _MUTTER_FRAME_FOR set; +10.6 WM_HINTS/WM_NORMAL_HINTS set,
       GTK calls XMapWindow right after (redirected MapRequest to mutter)
+11.4  mutter sets WM_STATE, _NET_WM_STATE on the client
       ── ~19 ms: nothing on the wire ──
+30.1  mutter handles the frame's MapRequest: configure, reparent client
       into frame, map frame (meta_window_x11_set_frame_xwindow)
+34..+53  frame hints/opaque region updates, _NET_FRAME_EXTENTS, configures
       ── until ──
+56.4  client mapped (MapNotify reaches the app)
```

GTK is not the cause: a GTK 4.22 X11 window on Xvfb maps 0.2–0.3 ms after
setting WM_NORMAL_HINTS, with or without an explicit `gdk_display_flush()`.
Mutter maps the frame synchronously in its MapRequest handler, so the ~19 ms
gap is time before Mutter reads the request.

## Profile of gnome-shell during the gaps

`perf record -k CLOCK_MONOTONIC -g -t <gnome-shell main thread>` aligned with
the event timeline above:

- The main thread is on-CPU only ~30% of each gap, so it is mostly idle, not
  saturated.
- What CPU it uses there is largely `st_widget_get_theme_node` →
  `st_describe_actor` (the "called on the widget … which is not in the stage"
  warning from the workspace-indicator extension). Disabling that extension
  did not change map latency (median 30 vs 32 ms).

So the latency seems to come from successive steps (frame MapRequest handling,
`CALC_SHOWING`, client map) each waiting on the stage/frame clock cycle,
not from CPU load.

## Question

Is waiting on stage updates in the X11 map path intended? Handling a newly
mapped X11 window's frame adoption and `CALC_SHOWING` without waiting for the
next stage update would remove most of the latency.

## Expected

Mapping an X11 toplevel should take about a frame (≤ 7–16 ms), comparable to
other X11 window managers on the same Xwayland.
