# Design: Pure-Bash Ghostty Solitaire

Implements `requirements.md`. One script, `solitaire.sh`, organised into sections.

## File layout
```
solitaire.sh          # game, renderer, input, --test
SPEC.md               # spec snippet for coding agents
docs/AGENT_PROMPT.md  # coding-agent prompt from the plan
.github/workflows/ci.yml  # shellcheck + --test
```

## Zero-fork rules
- Functions return values through global variables or `printf -v`/`local -n` namerefs, never through `$(...)`.
- String repetition, padding, and joins use parameter expansion and `printf -v`.
- Terminal size without `stty`/`tput`: move the cursor far right and down (`\e[999;999H`), send `\e[6n`, and parse the `\e[<rows>;<cols>R` reply with `read -rsd R` and `${var#*[}`. Run on startup and on `SIGWINCH` (trap sets a flag, main loop re-queries). Fallback to `$LINES`/`$COLUMNS` with `shopt -s checkwinsize` if the reply times out. This is an assumption to confirm, since `checkwinsize` alone only updates after an external command runs.

## Data model (Bash arrays)
| Name | Type | Content |
|---|---|---|
| `deck` | indexed | 52 ints, shuffled |
| `stock`, `waste`, `reserve` | indexed | card ids, top = last element |
| `tab0..tabN` | indexed via namerefs | card ids per column |
| `found[0..3]` | indexed | count per suit pile; `found_base` = base rank |
| `faceup_from[col]` | indexed | index of first face-up card per column (Klondike) |
| `mode`, `draw_n`, `seed`, `moves` | scalars | game settings |

Card helpers set globals: `card_suit=$((id / 13))`, `card_rank=$((id % 13))`, `card_red=$(( suit == 1 || suit == 2 ))`.

## Modules (functions)

### Deck and shuffle
`make_deck`, `shuffle` (Fisher-Yates, `RANDOM=$seed` first). The seed is stored and shown in the status line. Note: `RANDOM` output is deterministic for a given seed within a Bash version; `--test` compares two runs in the same shell, not across versions.

### Deal
- `deal_canfield`: reserve 13, tableau 4 (one each), 1 card to foundation (sets `found_base`), stock 34.
- `deal_klondike`: dealt row by row into columns of 1..7, top card face up (`faceup_from[c]=c`), 24 to stock.
- Columns live in `tab0..tab6`; helpers use `local -n col=tab$c` and `unset -n col` after each use (re-declaring a live nameref would assign through it).
- `main` defaults to `mode=klondike`, `draw_n=1`. Canfield forces `draw_n=3`.

### Rules
- `can_tab_place card target_top`: opposite colour and `rank == (target_rank - 1 + 13) % 13` (Canfield wraps; Klondike uses no wrap and King-only empty).
- `can_found_place card suit`: `(rank - found_base + 13) % 13 == found[suit]`, where `found[suit]` counts cards in that suit's pile. In Canfield the dealt base card goes to its own suit's pile (`found[suit]=1`) and the other three suits start at the same base rank. Klondike uses `found_base=0`.
- `autofill_columns` (Canfield): after every move, empty columns pull from reserve, if it is non-empty.
- `draw_stock`: moves `draw_n` cards (3 Canfield, 1 or 3 Klondike) to waste; recycles waste when stock is empty.
- `do_move src dst` dispatches on key pair, validates, mutates, increments `moves`, returns non-zero on illegal.

### Undo ring buffer
- `serialize_state` writes all arrays and scalars into one string with `printf -v`, using fixed separators.
- `push_undo` stores at `undo_buf[head]`, `head=(head+1)%MAX_UNDO`, `count` capped at 32.
- `pop_undo`: `head=(head-1+MAX_UNDO)%MAX_UNDO`, `count--`, then `restore_state` splits the string with `read -ra` on a here-string (no fork).

### Renderer
- `render` builds `frame` using `printf -v frame '%s...' "$frame" ...`, starting with `\e[1;1H`. Layout rows: top row (stock, waste, foundations, reserve top in Canfield), then tableau columns drawn row by row.
- `render_card id` appends `\e[38;5;<196|255>m<rank><suit>\e[0m`, with `10` using a 3-wide field. Face-down cards render as `░░`.
- One `printf '%s' "$frame"` per turn.
- Lines are cleared with `\e[K` to avoid leftovers without `\e[2J`.

### Input
`read -rsn2 keys` in the main loop. First key = source, second = destination. Single-key commands (`u` undo, `n` new, `q` quit, `d` draw, `?` help) are recognised when the second key is empty or via `read -rsn1` first, then a second read if the first key is a source key.

Key map (proposed, confirm):
- Sources/destinations: `r` reserve, `w` waste, `s` stock, `f` foundation, `1`-`7` columns (`1`-`4` in Canfield).
- `s` alone = draw.

### Safety
- `trap 'printf "\e[?25h\e[0m\n"' EXIT`; `trap 'resized=1' WINCH`.
- Startup: check `BASH_VERSINFO[0] >= 5`, hide cursor, `\e[2J` once.
- Too-small guard: need at least `cols >= 7 * 6` (Klondike) and enough rows for the longest column.

## `--test` mode
Functions named `test_*` run by a small harness (counters, `assert_eq`). Cases: deck is 52 unique ints; suit/rank decode; same seed gives same deal; Canfield deal sizes 13/4/1/34; Klondike sizes 28/24; wrap maths `(rank - base + 13) % 13`; tableau rules; autofill; undo restores state; ring buffer wraps past 32; script text contains no forbidden commands (reads itself via `mapfile`).

## Build order for the agent
Follows the plan's six steps: deck, shuffle, deal, render, input and undo, handoff. Each step lands with its own tests in `--test`.

## Decisions
| Decision | Choice | Why |
|---|---|---|
| Size detection | `\e[6n` reply parsed with `read` | Pure Bash, works without external commands |
| Undo storage | Serialized strings in ring buffer | Simple, bounded to 32 snapshots |
| Return values | Globals / namerefs | `$()` forks are forbidden |

## Rules implementation notes (task 6)
- `do_move SRC [DST]` returns 0 on success; on an illegal move it returns 1, sets `move_msg`, and changes nothing. Sources: `r`, `w`, `1`-`7`, or `s` alone (draw). Destinations: `f` or `1`-`7`. `f` is destination-only; the pile is chosen by the card's suit.
- Column to column: the movable run is the longest trailing face-up sequence that is properly built. The move takes the longest part of that run that fits the destination. At most one card of a run fits a given target, so this is unambiguous, except for an empty Canfield column, where the whole run moves.
- Canfield wrap: a card builds on a target when `(target_rank - rank + 13) % 13 == 1` and colours differ, so a King can go on an Ace.
- Canfield empty columns accept a player-chosen card only when the reserve is empty. Autofill runs after every successful move.
- Draw and recycle count as moves. Recycling reverses the waste into the stock.

## Renderer implementation notes (task 7)
- Layout: 6-column slots. Row 1 title, row 2 top piles (slot 0 stock, 1 waste, 2 reserve in Canfield, 3-6 foundations in suit order S H D C), row 3 labels with counts (`s:24`), row 5 column numbers, then tableau rows, last row is the message line (`move_msg`).
- Every frame is exactly `term_rows` lines, starts with `\e[1;1H`, ends with `\e[J`, and has no trailing newline, so the screen never scrolls and stale content is cleared.
- Columns longer than the available rows show only their newest cards.
- Cards use one line each. Face-down cards render as `░░░` (colour 244), empty slots as `[ ]` (colour 240).
- Cell width comes from the ASCII rank label plus one for the suit, not from `${#string}`, so the layout does not depend on the locale.
- Minimum terminal is 44x24. Below that, `build_small_frame` shows a "Terminal too small" message.
- `main` currently draws one frame and exits. The input loop is task 8.
