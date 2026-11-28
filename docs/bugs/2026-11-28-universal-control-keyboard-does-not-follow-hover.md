# Bug: with Universal Control, hover focus shows the border but the keyboard stays on the other Mac

**Status:** OPEN — capture
**Priority:** P2 (degraded: a click restores typing)
**Introduced by:** pre-existing (Universal Control never handled)
**Should have been caught by:** live check (Tested apps covers one Mac only)
**Introducing change reviewed:** no
**Waiting on:** investigation
**Filed:** 2026-11-28
**Detected by:** operator, m2 and m4 linked with Universal Control, iTerm2 on both

## Symptom (operator, 2026-11-28)

1. Move the pointer from m2 onto m4: the m4 iTerm2 window gets HoverFocus's blue border, but typing does not reach it.
2. Click the m4 iTerm2 window (typing now works there), then move the pointer back onto m2's iTerm2: the blue border on
   m4 stays, and typing does not reach m2's iTerm2 until it is clicked.

## What the code does (v0.0.3, `6bd845c`)

- `Engine.observe` (`Sources/HoverFocusCore/Engine.swift:61`) does nothing when the hovered window already equals
  `state.focusedWindowID`. On the way back (step 2), m2's iTerm2 was never unfocused **locally** (Universal Control
  moves the keyboard between Macs, not window focus within a Mac), so HoverFocus on m2 sees "already focused" and takes
  no action.
- The border follows the locally focused window (`FocusIndicator.observeFocused`), so on m4 it stays on iTerm2 after the
  pointer leaves m4's screens: locally that window is still focused. Nothing hides it when the pointer is on another Mac.

## Hypothesis (unproven; prove before any fix)

Universal Control routes the **keyboard** to a Mac on a click (or another event it treats as activation), not on pointer
entry. Focusing a window locally (what HoverFocus does) cannot move the keyboard stream between Macs. If true, the fix
is not in the focus path: HoverFocus would need to produce whatever Universal Control treats as activation (risky:
a synthetic click can land on content), or the limitation is documented and the border hidden while the pointer is on
another Mac.

## Captures needed (operator, read-only)

1. **Where does typing go?** Step 1 again (pointer from m2 onto m4, no click), then type a word: does it appear in m2's
   iTerm2, in m4's, or nowhere? Then step 2 (click m4, back to m2, no click), type: m4, m2 or nowhere?
2. **Same with HoverFocus quit** on both Macs: does Universal Control alone send typing to the Mac under the pointer
   without a click? This separates Universal Control's own behaviour from HoverFocus.
3. HoverFocus log lines on m2 at the moment the pointer returns (does it see a target and skip as already focused?).

## Acceptance ideas (for the fix spec)

- With the pointer on another Mac, no border is shown on this Mac (red today: the m4 border stays).
- Whatever the keyboard fix is, it never clicks into window content.
