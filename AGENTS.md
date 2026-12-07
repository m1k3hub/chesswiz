# Chesswiz Agent Instructions

## Testing New Code: Drive the Live Chesswiz App (Required)

Unit tests and syntax checks alone are **not sufficient** for changes in this repository. Testing any new code or bug fix MUST include driving the real Chesswiz application under Xvfb + openbox.

### Required workflow for every code change

1. **Rebuild the app bundle/binary before testing**
   - After editing `tcl/*.tcl`, rebuild the merged script with `make -C tcl chesswiz`.
   - After editing C++ files in `src/`, rebuild `src/tkchesswiz` (deleting affected `.o` files if a header changed).
2. **Drive the real app UI end-to-end (headless under Xvfb + openbox)**
   - Run against `./src/tkchesswiz` + `tcl/chesswiz` on a `1920x1080x24` Xvfb display with `openbox` and an isolated throwaway `HOME` (never mutate the user's `~/.chesswiz`, and never drive the live desktop `DISPLAY=:0` unless explicitly asked). Set `PULSE_SINK=cwtests` so audio does not play.
   - Exercise the **real user workflow**, not just widget creation or mocked callbacks: open the real menu/dialog/panel, interact with it (navigate, click, type, toggle options, select items, trigger busy/child widget lifecycles, confirm/cancel, and reopen), and assert both the visible UI state (dialog stays mapped, expected result returned) and zero `bgerror`/Tcl errors.
   - When pointer, grab, focus, menu, or window-manager behavior matters, drive real X11 pointer/keyboard events (e.g., `xdotool` inside Xvfb + `openbox`) in addition to Tk event dispatch.
3. **Add and run an app-backed test (`tests/test_app_*.tcl`)**
   - Every new user-facing feature or bug fix MUST add or update a test in `tests/test_app_<name>.tcl` so it runs automatically in CI (`make -C tests app-tcl`).
   - Run the targeted app test(s) and the startup smoke test before declaring done:
     ```sh
     make -C tests app-tcl APP_TCL_ARGS="-file test_app_<name>.tcl"
     make -C tests smoke
     ```
4. **Keep runs clean and serial**
   - Run app GUI tests serially in the main session (do not run parallel `make -C tests app-tcl` jobs that share `tests/tmp-app`).
   - Leave no open dialogs, grabs, leaked `after` timers, or stray engine/`tkchesswiz` processes behind.
