#!/usr/bin/env bash
# Pure-Bash Ghostty Solitaire (Klondike and Canfield).
# Bash 5+ only. No external commands or $(...) subshells in game code.
# Status: deck, seeded shuffle, and deal are implemented. Rules, rendering,
# and input are still to come (see .kiro/specs/solitaire-tui/tasks.md).
# SC2034: globals are consumed by modules added in later tasks.
# SC2178: columns are arrays accessed through namerefs (local -n col=tabN).
# shellcheck disable=SC2034,SC2178

if ((BASH_VERSINFO[0] < 5)); then
  printf 'solitaire.sh requires Bash 5 or newer (found %s)\n' "$BASH_VERSION" >&2
  exit 1
fi

shopt -s checkwinsize

readonly MAX_UNDO=32
readonly NUM_TAB_MAX=7

# ---------------------------------------------------------------------------
# Settings (set by option parsing)
# ---------------------------------------------------------------------------
mode=klondike # klondike | canfield
draw_n=1      # klondike: 1 or 3; canfield is always 3
seed=''       # empty means "pick one"
run_tests=0

# ---------------------------------------------------------------------------
# Game state
# ---------------------------------------------------------------------------
deck=()
stock=()
waste=()
reserve=()
found=(0 0 0 0)   # cards placed per suit pile
found_base=0      # rank at which foundations start (0 = Ace)
faceup_from=()    # klondike: index of first face-up card per column
num_tab=0
moves=0
resized=0
declare -ga tab0=() tab1=() tab2=() tab3=() tab4=() tab5=() tab6=()

# Card helpers: set globals instead of printing (no subshells).
# suit: 0=spade 1=heart 2=diamond 3=club. rank: 0=Ace .. 12=King.
card_suit=0
card_rank=0
card_red=0
decode_card() {
  local id=$1
  card_suit=$((id / 13))
  card_rank=$((id % 13))
  card_red=$((card_suit == 1 || card_suit == 2))
}

# ---------------------------------------------------------------------------
# Deck and shuffle
# ---------------------------------------------------------------------------
make_deck() {
  deck=({0..51})
}

# Fisher-Yates from 51 down to 1, seeded for repeatable deals.
shuffle() {
  local i j tmp
  RANDOM=$seed
  for ((i = 51; i > 0; i--)); do
    j=$((RANDOM % (i + 1)))
    tmp=${deck[i]}
    deck[i]=${deck[j]}
    deck[j]=$tmp
  done
}

# ---------------------------------------------------------------------------
# Deal
# ---------------------------------------------------------------------------
reset_state() {
  local c
  stock=()
  waste=()
  reserve=()
  found=(0 0 0 0)
  found_base=0
  faceup_from=()
  moves=0
  for ((c = 0; c < NUM_TAB_MAX; c++)); do
    local -n col=tab$c
    col=()
    unset -n col
  done
}

# Canfield: 13 reserve, 4 tableau (one each), 1 foundation base, 34 stock.
deal_canfield() {
  local c
  reset_state
  num_tab=4
  draw_n=3
  reserve=("${deck[@]:0:13}")
  for ((c = 0; c < 4; c++)); do
    local -n col=tab$c
    col=("${deck[13 + c]}")
    unset -n col
    faceup_from[c]=0
  done
  decode_card "${deck[17]}"
  found_base=$card_rank
  found[card_suit]=1
  stock=("${deck[@]:18}")
}

# Klondike: columns of 1..7 (dealt row by row), top card face up, 24 stock.
deal_klondike() {
  local r c n=28
  reset_state
  num_tab=7
  for ((r = 0; r < 7; r++)); do
    for ((c = r; c < 7; c++)); do
      local -n col=tab$c
      col+=("${deck[n - 28]}")
      unset -n col
      ((n++))
    done
  done
  for ((c = 0; c < 7; c++)); do
    faceup_from[c]=$c
  done
  stock=("${deck[@]:28}")
}

new_game() {
  make_deck
  shuffle
  if [[ $mode == canfield ]]; then
    deal_canfield
  else
    deal_klondike
  fi
}

# ---------------------------------------------------------------------------
# Terminal safety (game mode only)
# ---------------------------------------------------------------------------
setup_traps() {
  trap 'printf "\e[?25h\e[0m\n"' EXIT
  trap 'resized=1' WINCH
}

# ---------------------------------------------------------------------------
# Tests (--test)
# ---------------------------------------------------------------------------
t_pass=0
t_fail=0

assert_eq() {
  local name=$1 expected=$2 actual=$3
  if [[ $expected == "$actual" ]]; then
    ((t_pass++))
  else
    ((t_fail++))
    printf 'FAIL: %s\n  expected: %s\n  actual:   %s\n' "$name" "$expected" "$actual"
  fi
}

# Join the deck into one string for comparison.
deck_string=''
join_deck() {
  printf -v deck_string '%s,' "${deck[@]}"
}

# Count unique card ids across every pile into $uniq_count / $total_count.
uniq_count=0
total_count=0
count_cards() {
  local -A seen=()
  local c id
  uniq_count=0
  total_count=0
  for id in "${stock[@]}" "${waste[@]}" "${reserve[@]}"; do
    seen[$id]=1
    ((total_count++))
  done
  for ((c = 0; c < NUM_TAB_MAX; c++)); do
    local -n col=tab$c
    for id in "${col[@]}"; do
      seen[$id]=1
      ((total_count++))
    done
    unset -n col
  done
  uniq_count=${#seen[@]}
}

test_deck() {
  local -A seen=()
  local id
  make_deck
  for id in "${deck[@]}"; do seen[$id]=1; done
  assert_eq 'deck size' 52 "${#deck[@]}"
  assert_eq 'deck unique' 52 "${#seen[@]}"
  decode_card 0
  assert_eq 'id 0 suit' 0 "$card_suit"
  assert_eq 'id 0 rank' 0 "$card_rank"
  decode_card 51
  assert_eq 'id 51 suit' 3 "$card_suit"
  assert_eq 'id 51 rank' 12 "$card_rank"
  decode_card 14
  assert_eq 'id 14 suit' 1 "$card_suit"
  assert_eq 'id 14 rank' 1 "$card_rank"
  assert_eq 'id 14 red' 1 "$card_red"
  decode_card 27
  assert_eq 'id 27 suit (diamond)' 2 "$card_suit"
  assert_eq 'id 27 red' 1 "$card_red"
  decode_card 39
  assert_eq 'id 39 suit (club)' 3 "$card_suit"
  assert_eq 'id 39 red' 0 "$card_red"
}

test_shuffle() {
  local a b c
  seed=42
  make_deck; shuffle; join_deck; a=$deck_string
  make_deck; shuffle; join_deck; b=$deck_string
  seed=43
  make_deck; shuffle; join_deck; c=$deck_string
  assert_eq 'same seed, same deck' "$a" "$b"
  if [[ $a != "$c" ]]; then
    assert_eq 'different seed, different deck' differ differ
  else
    assert_eq 'different seed, different deck' differ same
  fi
  seed=42
  make_deck; shuffle
  local -A seen=()
  local id
  for id in "${deck[@]}"; do seen[$id]=1; done
  assert_eq 'shuffled deck still 52 unique' 52 "${#seen[@]}"
}

test_deal_canfield() {
  mode=canfield; seed=7
  new_game
  assert_eq 'canfield reserve' 13 "${#reserve[@]}"
  assert_eq 'canfield stock' 34 "${#stock[@]}"
  assert_eq 'canfield tab0' 1 "${#tab0[@]}"
  assert_eq 'canfield tab3' 1 "${#tab3[@]}"
  assert_eq 'canfield tab4 unused' 0 "${#tab4[@]}"
  assert_eq 'canfield num_tab' 4 "$num_tab"
  assert_eq 'canfield draw is 3' 3 "$draw_n"
  decode_card "${deck[17]}"
  assert_eq 'canfield base rank' "$card_rank" "$found_base"
  assert_eq 'canfield base suit pile' 1 "${found[card_suit]}"
  assert_eq 'canfield found total' 1 $((found[0] + found[1] + found[2] + found[3]))
  count_cards
  assert_eq 'canfield cards in piles (excl. foundation)' 51 "$total_count"
  assert_eq 'canfield unique in piles' 51 "$uniq_count"
}

test_deal_klondike() {
  local c
  mode=klondike; draw_n=1; seed=7
  new_game
  for ((c = 0; c < 7; c++)); do
    local -n col=tab$c
    assert_eq "klondike tab$c size" $((c + 1)) "${#col[@]}"
    assert_eq "klondike tab$c face-up index" "$c" "${faceup_from[c]}"
    unset -n col
  done
  assert_eq 'klondike stock' 24 "${#stock[@]}"
  assert_eq 'klondike waste' 0 "${#waste[@]}"
  assert_eq 'klondike reserve' 0 "${#reserve[@]}"
  assert_eq 'klondike base rank' 0 "$found_base"
  count_cards
  assert_eq 'klondike cards in piles' 52 "$total_count"
  assert_eq 'klondike unique in piles' 52 "$uniq_count"
}

test_deal_repeatable() {
  local a b
  mode=klondike; seed=99
  new_game; printf -v a '%s|' "${tab6[@]}" "${stock[@]}"
  new_game; printf -v b '%s|' "${tab6[@]}" "${stock[@]}"
  assert_eq 'klondike deal repeatable' "$a" "$b"
  mode=canfield; seed=99
  new_game; printf -v a '%s|' "${reserve[@]}" "${stock[@]}" "$found_base"
  new_game; printf -v b '%s|' "${reserve[@]}" "${stock[@]}" "$found_base"
  assert_eq 'canfield deal repeatable' "$a" "$b"
}

run_all_tests() {
  test_deck
  test_shuffle
  test_deal_canfield
  test_deal_klondike
  test_deal_repeatable
  printf '%d passed, %d failed\n' "$t_pass" "$t_fail"
  ((t_fail == 0))
}

# ---------------------------------------------------------------------------
# Options and main
# ---------------------------------------------------------------------------
usage() {
  printf 'Usage: %s [--seed N] [--mode klondike|canfield] [--draw 1|3] [--test]\n' "$0"
}

die_usage() {
  printf '%s\n' "$1" >&2
  usage >&2
  exit 2
}

parse_args() {
  while (($#)); do
    case $1 in
      --seed)
        [[ ${2:-} =~ ^[0-9]+$ ]] || die_usage '--seed needs a non-negative integer'
        seed=$2; shift 2 ;;
      --mode)
        [[ ${2:-} == klondike || ${2:-} == canfield ]] || die_usage '--mode must be klondike or canfield'
        mode=$2; shift 2 ;;
      --draw)
        [[ ${2:-} == 1 || ${2:-} == 3 ]] || die_usage '--draw must be 1 or 3'
        draw_n=$2; shift 2 ;;
      --test) run_tests=1; shift ;;
      -h | --help) usage; exit 0 ;;
      *) die_usage "unknown option: $1" ;;
    esac
  done
}

main() {
  parse_args "$@"
  if ((run_tests)); then
    run_all_tests
    exit $?
  fi
  [[ -n $seed ]] || seed=$RANDOM
  setup_traps
  new_game
  # Placeholder until the renderer exists (task 7).
  printf 'mode=%s seed=%s draw=%s stock=%d reserve=%d\n' \
    "$mode" "$seed" "$draw_n" "${#stock[@]}" "${#reserve[@]}"
  printf 'Game loop not implemented yet.\n'
}

main "$@"
