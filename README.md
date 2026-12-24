# dreambeans-solitaire-plan
Testing Dreambeans TUI Solitaire Plan

## Usage
Requires Bash 5+.

```
./solitaire.sh [--seed N] [--mode klondike|canfield] [--draw 1|3] [--test]
```

Default mode is Klondike. Specs are in `.kiro/specs/solitaire-tui/`.
Progress: tasks 1-7 done (scaffold, deck, shuffle, deal, rules, renderer). Running the script draws one frame and exits; the input loop is next. The game loop and renderer are not implemented yet.
