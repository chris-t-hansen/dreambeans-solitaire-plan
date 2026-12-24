# Requirements: Pure-Bash Ghostty Solitaire

Source: Dreambeans plan "Pure-Bash Ghostty Solitaire Implementation Guide" (pasted by the user).

## Constraints (apply to every requirement)
- C1. Single script `solitaire.sh`, `#!/usr/bin/env bash`, Bash 5+ only. Checked at startup via `BASH_VERSINFO`.
- C2. No external binaries (`awk`, `sed`, `stty`, `tput`, etc.) and no `$(...)` subshells in game, render, or shuffle code. Use arrays, `(( ))`, `printf`, `printf -v`, `read`. Development tools (`shellcheck`) are exempt.
- C3. Target terminal is Ghostty with 256-colour ANSI and UTF-8.
- C4. Input latency under 1 ms per keypress in the render path (no forks).

## Requirements

### R1. Deck and shuffle
- 1.1 The deck is integers `0..51`. `suit = id / 13`, `rank = id % 13` (0 = Ace, 12 = King).
- 1.2 Shuffle is Fisher-Yates from index 51 down to 1, swapping with `RANDOM % (i + 1)`, after `RANDOM=$seed`.
- 1.3 `--seed N` reproduces the exact deal. When no seed is given, one is chosen and displayed so the deal can be replayed.

### R2. Canfield mode
- 2.1 Deal: 13 cards to reserve, 4 to tableau (one per column), 1 to the foundation as base rank, 34 to stock.
- 2.2 Foundations build upward in suit from the base rank, wrapping King to Ace: next rank is valid when `(rank - base + 13) % 13` equals the foundation's current count.
- 2.3 Tableau builds downward, alternating colour (red `♥ ♦`, black `♠ ♣`), with wrap-around: a King may be placed on an Ace.
- 2.4 An empty tableau column auto-fills from the reserve. The player chooses a card only after the reserve is empty.
- 2.5 Stock draws 3 cards to waste. Recycling the waste is allowed when the stock is empty.

### R3. Klondike mode
- 3.1 Deal: 7 tableau columns (28 cards, top card face up), 24 to stock.
- 3.2 Foundations start at Ace. Draw is 1 or 3 (option `--draw 1|3`, default 1).
- 3.3 Only a King or a King-led sequence may be moved to an empty column.
- 3.4 Tableau builds descending, alternating colour. Exposed face-down cards flip face up.

### R4. Rendering
- 4.1 Suit glyphs `♠ ♥ ♦ ♣`. Red is colour 196 (hearts, diamonds). White is colour 255 (spades, clubs).
- 4.2 Each frame is built in a string with `printf -v`, starts with `\e[1;1H`, and is flushed once per turn. `\e[2J` is used only at setup.
- 4.3 Cursor is hidden during play (`\e[?25l`).
- 4.4 Before drawing, the script checks terminal size and shows a "terminal too small" message instead of wrapping card rows.

### R5. Input and undo
- 5.1 Moves are two keys read with `read -rsn2` (source, destination), for example `r1` = reserve to column 1. Keys for stock, waste, foundation, undo, new game, and quit are defined in the key map.
- 5.2 Each successful move pushes serialized state onto a ring buffer of `MAX_UNDO=32` using `head = (head + 1) % MAX_UNDO`. Undo pops the most recent entry.
- 5.3 Illegal moves show a one-line message and change nothing.
- 5.4 A win is detected when all foundations are full.

### R6. Terminal safety
- 6.1 `trap 'printf "\e[?25h\e[0m\n"' EXIT` restores the cursor and colours on any exit, including Ctrl-C.

### R7. Verification
- 7.1 `./solitaire.sh --test` runs built-in tests, including that a given `--seed` yields an identical deal on repeated runs and 52 unique cards.
- 7.2 `shellcheck -s bash solitaire.sh` passes with no findings.
- 7.3 A static check in `--test` or CI confirms no forbidden external commands or `$(` appear in the script's loop bodies.

### R8. Agent handoff
- 8.1 `SPEC.md` at the repo root contains the spec snippet from the plan.
- 8.2 The coding-agent prompt from the plan is stored in `docs/AGENT_PROMPT.md`.

## Out of scope
Moving cards back from a foundation to the tableau (the key map has no foundation source).
Other variants, mouse input, persistence, non-Ghostty terminals (may work, not targeted), animation.

## Open questions
None outstanding. Decisions confirmed by the user: default mode is Klondike (`--mode klondike|canfield`), the key map in `design.md`, the `\e[6n` terminal-size approach, same-shell seed reproducibility, and the `--test` self-scan.
