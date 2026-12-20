# Auto-tiling

Status: implemented (milestones 1 and 2). rook's layout model is a
Pop!_OS-style split tree. A niri-style scrolling layout was considered first
and dropped: on macOS it would need off-screen windows and smooth animation
of many windows, which the Accessibility API handles poorly.

## Behaviour (modelled on Pop!_OS auto-tiling)

- Each display holds a binary split tree. Leaves are windows; every split has
  an axis (side by side, or stacked) and a ratio.
- A new window splits the focused window's tile in two, along the tile's
  longer side. The new window takes the right or bottom half.
- Closing, minimizing or floating a window removes its leaf; its sibling takes
  the space back.
- Tiled windows always fill the display's visible frame, minus gaps.
- Turning tiling on tiles every existing standard window on each display, in
  front-to-back order, so the frontmost window gets the largest tile.
- Turning it off leaves windows where they are. rook then behaves exactly as
  it does today.

## Keys

Tiling uses the Globe (🌐 / fn) key as its modifier, the way Pop!_OS uses
Super. Snapping keeps Ctrl+Option, so the two sets never collide.

| Shortcut | Action | Name |
| --- | --- | --- |
| 🌐 + arrows | Focus the window in that direction | `focus-left` … |
| 🌐 + Shift + arrows | Swap with the window in that direction | `swap-left` … |
| 🌐 + O | Flip the orientation of the focused window's split | `toggle-orientation` |
| 🌐 + G | Float / tile the focused window | `toggle-float` |
| 🌐 + Y | Turn tiling on / off | `toggle-tiling` |

Bindings live in the same `[keys]` table as everything else, with `globe` as a
modifier: `"globe+left" = "focus-left"`.

Letters macOS already uses with 🌐 are avoided (A C D E F H M N Q, and
🌐 + Delete = forward delete). The user may need *Keyboard > Press 🌐 key to:
Do Nothing* so a tap on Globe alone doesn't open the emoji picker.

### Why an event tap

Carbon's `RegisterEventHotKey` (used for every other shortcut) can't take fn
as a modifier. Globe combos come from a keyboard `CGEventTap` instead:

- Track the physical Globe key from `flagsChanged` with key code 63. The
  `maskSecondaryFn` flag can't be used: macOS sets it on every arrow and
  F-key press, with or without fn.
- While Globe is down, macOS turns arrows into Home / End / Page Up /
  Page Down. Map them back: Home → left, End → right, Page Up → up,
  Page Down → down.
- Swallow the matching key-down and key-up so the app never sees them.
- An active (`.defaultTap`) keyboard tap is covered by the Accessibility
  grant rook already has. To verify on a clean machine: if it turns out to
  need Input Monitoring, prompt for it only when a `globe+` binding exists.
- Re-enable the tap when the system disables it (timeout, secure input), as
  `MouseTap` does.

## Config

```toml
[tiling]
enabled = true                       # default; 🌐Y toggles until rook restarts
float = ["com.apple.systempreferences", "com.apple.calculator"]
```

Gaps come from the existing `gaps` setting: `outer` around the display edge,
`inner` between tiles.

## What floats

Never tiled: non-standard subroles (dialogs, sheets, panels, palettes),
windows that can't be resized, native fullscreen windows, minimized windows,
hidden apps, apps in `float`, apps that have a `[[rules]]` entry (the rule
places them), and windows floated with 🌐G. Snap actions work as before on
floating windows. A snap action on a tiled window floats it first, then snaps.

## Architecture

- **RookCore / `TileTree`**: pure value type. Insert next to a window, remove,
  swap, flip orientation, find a neighbour in a direction, and compute frames
  for an area and inner gap. No AppKit, so everything is unit-tested.
- **RookAX / `WindowTracker`**: one AXObserver per running regular app,
  reporting created, destroyed, focused, miniaturized / deminiaturized and
  moved / resized windows. Replaces the rules-only `WindowObserver` (rules
  become one consumer of it).
- **RookInput / `GlobeKeyTap`**: the keyboard event tap above.
- **RookAX / `Spaces`**: the Space each display is showing, through the
  private but stable `CGSManagedDisplayGetCurrentSpace` (yabai and Amethyst
  use it; there is no public API).
- **Rook / `TilingController`**: one tree per display and Space. Only the
  Spaces on screen are reconciled and laid out; hidden Spaces keep their
  trees untouched, so arrangements survive switching away and back. Runs commands, lays
  out after every change, sends only the frames that changed (through the
  existing `setFrame`, with its retry and reanchor logic), and reconciles
  when an app moves a window by itself.

## Milestone 1

1. `TileTree` and tests
2. Globe modifier in `KeyCombo`, `GlobeKeyTap`, tiling commands in config
3. `WindowTracker`
4. `TilingController`: auto-tile one display, focus, swap, orientation,
   float toggle and float rules, tiling on/off, tile existing windows on enable

## Milestone 2 (done)

- Resizing splits: 🌐 + Option + arrows move the tile's edge on that side
  (or the opposite edge at the screen border); dragging an edge by hand
  moves the split under it (`TileTree.fit`).
- Stacks: a leaf holds several windows, one on top. rook draws the tab bar
  as its own panel in a strip left free above the tile, since it can't draw
  inside other apps' windows.
- Multiple displays: focus and swap carry on to the nearest display in
  that direction; next/previous-display moves a tiled window between
  displays' trees.
- Drag to swap: dropping a window on another tile swaps them, across
  displays too; dropping on an empty display moves it there. Changes made
  without the mouse held are the app's own and are undone.

## Open questions

- A window the user resizes by hand: adjust the split ratio to match, or snap
  it back? Pop adjusts the ratio. Start by snapping back; revisit with
  resizing.
- Apps that refuse a tile's size (minimum width, Terminal's character grid):
  reanchor inside the tile as snapping does, and accept a gap.
