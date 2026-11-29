# Universal Control Pointer Probe (`uc-probe.swift`)

`tools/uc-probe.swift` is a lightweight, read-only diagnostic script designed to record pointer position, idle timing, display containment, outer-edge status, cursor visibility, and frontmost application state during Universal Control transitions between Macs.

It runs standalone via the macOS Swift interpreter and requires no compilation into HoverFocus, no app entitlements, no event taps, and no accessibility privileges.

## CLI Usage

```bash
swift tools/uc-probe.swift [--seconds N] [--interval-ms M]
```

- `--seconds N`: Duration to run the probe in seconds (default: `60`).
- `--interval-ms M`: Polling interval in milliseconds (default: `100`).

## Protocol for Capture 2 Crossing (m4 -> m2 -> m4)

To collect diagnostic data for Universal Control crossing:

1. **Start the probe** on m4:
   ```bash
   swift tools/uc-probe.swift --seconds 30
   ```
2. **Phase 1 (Baseline - 5 seconds):** Leave the pointer resting still on m4 for 5 seconds.
3. **Phase 2 (Away - 10 seconds):** Move the pointer across the screen edge to m2 and keep it on m2 for 10 seconds.
4. **Phase 3 (Return - 5 seconds):** Move the pointer back across to m4 and let it rest for 5 seconds.
5. **Paste output:** Copy the entire stdout output from the terminal and paste it into the parent bug document (`2026-11-27-hoverfocus-universal-control-border-without-keyboard-and-stale-border.md`).

## Output Format

The probe emits a single header line followed by tab-separated sample lines. Output is change-only: samples are printed only when pointer coordinates, display ID, outer-edge flag, cursor visibility, or frontmost application change, or at least every 5 seconds if idle.

### Header Line

```text
uc-probe v1 macOS <version> displays=<count> <id:WxH@x,y ...>
```

Example:
```text
uc-probe v1 macOS 26.5.2 displays=1 3:1920x1080@0,0
```

### Sample Fields (10 Tab-Separated Columns)

1. `time_ms`: Monotonic milliseconds elapsed since the start of the probe.
2. `cg_x`: Pointer X coordinate from Quartz (`CGEvent(source: nil)?.location`, top-left origin).
3. `cg_y`: Pointer Y coordinate from Quartz (`CGEvent(source: nil)?.location`, top-left origin).
4. `ns_x`: Pointer X coordinate from AppKit (`NSEvent.mouseLocation`, bottom-left origin).
5. `ns_y`: Pointer Y coordinate from AppKit (`NSEvent.mouseLocation`, bottom-left origin).
6. `display`: DirectDisplayID of the local display containing the Quartz pointer, or `none`.
7. `outer_edge`: `true` if the Quartz pointer is within 2 px of an outer edge of the active display union (edges shared between local displays are excluded), else `false`.
8. `idle_sec`: Elapsed seconds since the last `mouseMoved` event (`CGEventSource.secondsSinceLastEventType`).
9. `cursor_visible`: `true` if `CGCursorIsVisible()` reports true, else `false`.
10. `frontmost`: Bundle identifier of the frontmost application (`NSWorkspace.shared.frontmostApplication`), or `none`.
