# Design: Solitaire TUI

Based on `requirements.md` (assumed; see note there).

## Architecture
Two layers with one-way dependency: `ui` imports `engine`, never the reverse.

```
solitaire/
  engine/            # pure logic, no I/O
    cards.py         # Card, Suit, Rank, Deck
    state.py         # GameState (immutable snapshot)
    moves.py         # Move types, validation, apply
    game.py          # Game: current state, undo/redo stacks, win check, hint
  ui/
    app.py           # Textual App, key bindings, screens
    widgets.py       # PileWidget, CardRender, StatusBar
    screens.py       # HelpScreen, WinScreen, TooSmallScreen
    theme.py         # colour and ASCII glyph sets
  __main__.py        # CLI entry (--seed, --draw 1|3, --ascii)
tests/
```

## Engine

### Data model
- `Card(rank: int 1..13, suit: Suit, face_up: bool)`, frozen dataclass. Colour derived from suit.
- `GameState`: frozen dataclass with `stock: tuple[Card]`, `waste: tuple[Card]`, `foundations: tuple[tuple[Card]]` (4, indexed by suit), `tableau: tuple[tuple[Card]]` (7), `draw_count`, `moves`.
- Immutable snapshots make undo trivial: `Game` keeps `history: list[GameState]` and `future: list[GameState]`.

### Moves
Each move is a frozen dataclass:
- `Draw()` (includes recycle when stock is empty)
- `WasteToTableau(pile)`, `WasteToFoundation()`
- `TableauToTableau(src, count, dst)`
- `TableauToFoundation(src)`, `FoundationToTableau(suit, dst)`

`moves.legal(state, move) -> bool` and `moves.apply(state, move) -> GameState`. `apply` raises `IllegalMove` if not legal. It flips the exposed tableau card after any move from a tableau pile.
`moves.all_legal(state) -> Iterator[Move]` enumerates moves; used by hint and by tests.

### Game
`Game.new(seed, draw_count)`, `.do(move)`, `.undo()`, `.redo()`, `.is_won()`, `.hint()`. A new `do` clears `future`.
Shuffle uses `random.Random(seed)` so deals are reproducible.

### Hint
First match in priority order: tableau/waste to foundation, move that reveals a face-down card, waste to tableau, draw. Returns `None` if no legal move other than endless recycling.

## UI

### Layout
Textual grid: top row = stock, waste, spacer, 4 foundations; below = 7 tableau columns. Status bar shows moves, time, draw mode. Each card is 7x5 cells (3x1 in compact mode); face-down cards in a tableau stack show one row.

### Interaction
A small selection state machine in `app.py`:
`Idle -> SourceSelected(pile, index) -> (destination chosen -> apply move -> Idle | Esc -> Idle)`.
- Keyboard: arrows or `h/j/k/l` move the cursor; `Enter`/`Space` select/drop; `d` draw; `f` auto-foundation; `u`/`r` undo/redo; `n` new game; `?` help; `q` quit.
- Mouse: click selects, second click drops. Double-click auto-moves to a foundation.
- The UI converts a (source, destination) pair into an engine `Move`, calls `Game.do`, and catches `IllegalMove` to show a status message.

### Rendering
`CardRender` produces Rich text from a `Card` and a `Theme`. Two themes: colour (red/black on white) and ASCII (`H`, `D`, `S`, `C`). The UI re-renders from `GameState` after each action; there is no UI-side game state besides cursor and selection.

### Timer
A Textual interval updates elapsed seconds once per second. It starts on the first move and stops on win.

## Error handling
- Illegal moves: status message, state unchanged.
- Terminal under 80x24: `TooSmallScreen` until resized.
- Invalid CLI args: argparse error, exit code 2.

## Testing
- Engine: pytest unit tests per rule (R2), property tests (hypothesis) that any sequence of legal moves preserves 52 unique cards and that undo restores the prior state.
- Seeded deals: golden test for a known seed.
- UI: Textual `Pilot` tests for key flows (select/move, undo, new game, win screen via a prebuilt near-won state).
- Coverage gate: 90% on `engine/`.

## Decisions
| Decision | Choice | Why |
|---|---|---|
| UI library | Textual | Built-in mouse, key bindings, widgets, test pilot |
| State | Immutable snapshots | Undo/redo without inverse-move logic |
| Engine/UI split | Strict | Rules testable without a terminal |
