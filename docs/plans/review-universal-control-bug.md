# Blind review brief — Universal Control: border follows hover, keyboard stays on the other Mac

**Status:** review brief, 2026-11-28
**Intent approved:** operator, 2026-11-28
**Intent approval words:** "can you have Fable/Neon review docs/bugs/2026-11-28-universal-control-keyboard-does-not-follow-hover.md then provide intents to me for approval"
**Reviewer role:** blind, read-only; do not read other reviewers' output

## Read

1. `docs/bugs/2026-11-28-universal-control-keyboard-does-not-follow-hover.md` (symptom, code reading, hypothesis,
   captures).
2. The code it cites: `Sources/HoverFocusCore/Engine.swift` (`observe`, `tick`), `Sources/HoverFocusCore/FocusIndicator.swift`,
   `Sources/HoverFocusCore/AppCoordinator.swift` (how focus is applied and the border drawn), `Sources/HoverFocusCore/Interface.swift`.
3. What is publicly documented about Universal Control's keyboard routing (Apple support pages), if you can reach them;
   say plainly when you cannot and the claim stays unproven.

## Files

| File | Change |
|---|---|
| `docs/bugs/2026-11-28-universal-control-keyboard-does-not-follow-hover.md` | read only (start here) |
| `Sources/HoverFocusCore/Engine.swift` | read only |
| `Sources/HoverFocusCore/FocusIndicator.swift` | read only |
| `Sources/HoverFocusCore/AppCoordinator.swift` | read only |

## Answer

1. **Priority:** P2 or P3 (P2: degraded with a workaround; P3: cosmetic). One paragraph.
2. **Code reading:** is the "already focused, so no action" explanation for the return trip right? Any other path that
   explains either symptom (the stuck border on m4; typing needing a click on m2), with file:line.
3. **Hypothesis and captures:** do the three captures separate Universal Control's own behaviour from HoverFocus's?
   What is missing (for example a log line HoverFocus does not emit today, or a check of whether the pointer is on a
   local screen at all)?
4. **Fix directions:** for the border (hide when the pointer is on no local screen?) and for the keyboard (anything
   short of a synthetic click into content; is there a safe activation event?). Risks of each.
5. **Acceptance ideas:** a must_not that is red on today's code, and a positive control.

Output: findings ranked, each BLOCKER / MAJOR / MINOR, then the priority verdict. Do not edit, stage or commit any file.
