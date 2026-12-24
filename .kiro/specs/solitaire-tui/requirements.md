# Requirements: Solitaire TUI

> **Status: assumed.** The Dreambeans plan was not accessible (HTTP 403). These requirements are inferred from the repo name and README ("TUI Solitaire Plan"). Replace or edit them, then regenerate `design.md` and `tasks.md` if they differ.

## Assumptions
- Variant: Klondike, draw-1 (draw-3 as a setting).
- Language/stack: Python 3.11+, Textual for the UI, pytest for tests.
- Single player, runs locally in a terminal. No network, accounts, or persistence beyond optional stats.

## Requirements

### R1. Deal and layout
**As a player, I want a standard Klondike deal so that I can start playing immediately.**
- 1.1 A 52-card deck is shuffled and dealt into 7 tableau piles (pile *i* has *i* cards, top card face up), with the remaining 24 cards in the stock.
- 1.2 The screen shows stock, waste, 4 foundations, and 7 tableau piles.
- 1.3 A new game can be started at any time, optionally with a seed for reproducible deals.

### R2. Moves
- 2.1 Stock click/key draws 1 card to waste (or 3 if draw-3 is set). When the stock is empty, the same action recycles the waste.
- 2.2 Tableau accepts a card or face-up run if it is one rank lower and the opposite colour of the target top card. Empty tableau piles accept only a King (or a run starting with a King).
- 2.3 Foundations accept cards of one suit in ascending order starting with Ace.
- 2.4 Illegal moves are rejected with a visible message and leave the state unchanged.
- 2.5 After a tableau move, a newly exposed face-down card is turned face up.
- 2.6 Auto-move: a key moves the selected card to a foundation if legal.

### R3. Input
- 3.1 Fully playable by keyboard (select source, select destination).
- 3.2 Mouse click selection and click-to-move are supported where the terminal supports mouse events.
- 3.3 A key help overlay lists all bindings.

### R4. Game state
- 4.1 Unlimited undo (and redo) of moves.
- 4.2 Move counter and elapsed timer are shown.
- 4.3 Win is detected when all four foundations are complete, with a win screen offering new game or quit.
- 4.4 A hint key highlights one legal move, if any exists.

### R5. Rendering
- 5.1 Cards render with rank and suit symbols; red and black are distinguishable. A no-colour/ASCII fallback is available.
- 5.2 Layout adapts to terminal size and shows a message if the terminal is smaller than 80x24.

### R6. Quality
- 6.1 Game rules are pure logic with no UI imports and have unit-test coverage of at least 90%.
- 6.2 The app starts with `python -m solitaire` and installs via `pip install .`.

## Out of scope
Other variants (Spider, FreeCell), online play, leaderboards, animations, sound.
