# Pure-Bash Ghostty Solitaire Spec
- Runtime: `#!/usr/bin/env bash` (Bash 5+ only, zero external tools/subshells).
- Deck: `0..51` integer array (`suit = id / 13`, `rank = id % 13`).
- Shuffle: Deterministic Fisher-Yates seeded via `--seed` (`RANDOM=$seed`).
- Modes: Canfield (13-card reserve, 4 tableau, wrapping base) and Klondike.
- UI: Ghostty 256-color ANSI (`\e[38;5;<n>m`), `\e[1;1H` redraw, `printf -v` frame buffer.
- Input & Undo: `read -rsn2` two-key moves + fixed-size ring buffer (`MAX_UNDO=32`).
- Safety: `trap` `EXIT` to restore cursor (`\e[?25h\e[0m`); guard `$LINES`/`$COLUMNS`.
