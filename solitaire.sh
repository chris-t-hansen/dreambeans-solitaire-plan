#!/usr/bin/env bash
# Pure-Bash Ghostty Solitaire (Klondike and Canfield).
# Bash 5+ only. No external commands or $(...) subshells in game code.
# Status: deck, shuffle, deal, move rules, and rendering are implemented.
# The input loop and undo are still to come (see .kiro/specs/solitaire-tui/tasks.md).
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
# Rules
# Keys: r reserve, w waste, s stock, f foundation, 1-7 tableau columns.
# do_move SRC [DST]: "s" alone draws; otherwise SRC is r, w, or a column
# and DST is f or a column. Returns 0 on success, 1 on an illegal move
# (state unchanged, reason in $move_msg).
# ---------------------------------------------------------------------------
move_msg=''

# 0 if card $2 may be placed directly on card $1 in a tableau column.
# Needs opposite colours and rank one lower (Canfield wraps Ace under King).
builds_on() {
  local top_rank top_red
  decode_card "$1"
  top_rank=$card_rank
  top_red=$card_red
  decode_card "$2"
  ((card_red != top_red)) || return 1
  if [[ $mode == canfield ]]; then
    ((((top_rank - card_rank + 13) % 13) == 1))
  else
    ((top_rank == card_rank + 1))
  fi
}

# 0 if card $1 may start on tableau column index $2.
tab_place_ok() {
  local -n tp_col=tab$2
  if ((${#tp_col[@]} == 0)); then
    if [[ $mode == canfield ]]; then
      # Empty columns refill from the reserve, so the player may only
      # choose a card once the reserve is empty.
      ((${#reserve[@]} == 0))
    else
      decode_card "$1"
      ((card_rank == 12))
    fi
  else
    builds_on "${tp_col[-1]}" "$1"
  fi
}

# 0 if card $1 is the next card its suit's foundation needs.
found_ok() {
  decode_card "$1"
  ((found[card_suit] < 13 && card_rank == (found_base + found[card_suit]) % 13))
}

# Klondike: turn up the new top card of column $1. Empty columns reset to 0.
fix_faceup() {
  [[ $mode == klondike ]] || return 0
  local -n fu_col=tab$1
  local n=${#fu_col[@]}
  if ((n == 0)); then
    faceup_from[$1]=0
  elif ((faceup_from[$1] >= n)); then
    faceup_from[$1]=$((n - 1))
  fi
}

# Canfield: empty columns pull the top reserve card (mandatory).
autofill_columns() {
  [[ $mode == canfield ]] || return 0
  local c
  for ((c = 0; c < num_tab; c++)); do
    local -n af_col=tab$c
    if ((${#af_col[@]} == 0 && ${#reserve[@]} > 0)); then
      af_col+=("${reserve[-1]}")
      unset 'reserve[-1]'
    fi
    unset -n af_col
  done
}

finish_move() {
  autofill_columns
  ((moves++))
  return 0
}

illegal() {
  move_msg=$1
  return 1
}

# Parse a column key ("1".."7") into $col_idx. Returns 1 if not a valid column.
col_idx=0
parse_col() {
  [[ $1 =~ ^[1-7]$ ]] || return 1
  col_idx=$(($1 - 1))
  ((col_idx < num_tab))
}

draw_stock() {
  local k i
  if ((${#stock[@]} == 0)); then
    ((${#waste[@]} > 0)) || illegal 'stock and waste are empty' || return 1
    for ((i = ${#waste[@]} - 1; i >= 0; i--)); do
      stock+=("${waste[i]}")
    done
    waste=()
  else
    for ((k = 0; k < draw_n && ${#stock[@]} > 0; k++)); do
      waste+=("${stock[-1]}")
      unset 'stock[-1]'
    done
  fi
  finish_move
}

# Move the top card of reserve (r) or waste (w) to foundation or a column.
move_single() {
  local kind=$1 dst=$2 id
  if [[ $kind == r ]]; then
    ((${#reserve[@]} > 0)) || illegal 'reserve is empty' || return 1
    id=${reserve[-1]}
  else
    ((${#waste[@]} > 0)) || illegal 'waste is empty' || return 1
    id=${waste[-1]}
  fi
  if [[ $dst == f ]]; then
    found_ok "$id" || illegal 'foundation needs a different card' || return 1
    decode_card "$id"
    ((found[card_suit]++))
  elif parse_col "$dst"; then
    tab_place_ok "$id" "$col_idx" || illegal 'that card does not fit there' || return 1
    local -n ms_dst=tab$col_idx
    ms_dst+=("$id")
    fix_faceup "$col_idx"
  else
    illegal 'invalid destination' || return 1
  fi
  if [[ $kind == r ]]; then
    unset 'reserve[-1]'
  else
    unset 'waste[-1]'
  fi
  finish_move
}

# Move the top card, or the longest legal run, from column index $1.
move_column() {
  local c=$1 dst=$2 n k run_start
  local -n mc_src=tab$c
  n=${#mc_src[@]}
  ((n > 0)) || illegal 'that column is empty' || return 1
  if [[ $dst == f ]]; then
    found_ok "${mc_src[n - 1]}" || illegal 'foundation needs a different card' || return 1
    decode_card "${mc_src[n - 1]}"
    ((found[card_suit]++))
    unset "mc_src[n - 1]"
    fix_faceup "$c"
    finish_move
    return
  fi
  parse_col "$dst" || illegal 'invalid destination' || return 1
  local d=$col_idx
  ((d != c)) || illegal 'source and destination are the same' || return 1
  # Find where the movable run (face-up, properly built) starts.
  run_start=$((n - 1))
  while ((run_start > faceup_from[c])) &&
    builds_on "${mc_src[run_start - 1]}" "${mc_src[run_start]}"; do
    ((run_start--))
  done
  for ((k = run_start; k < n; k++)); do
    if tab_place_ok "${mc_src[k]}" "$d"; then
      local -n mc_dst=tab$d
      mc_dst+=("${mc_src[@]:k}")
      mc_src=("${mc_src[@]:0:k}")
      fix_faceup "$c"
      finish_move
      return
    fi
  done
  illegal 'that move is not allowed'
}

do_move() {
  local src=$1 dst=${2:-}
  move_msg=''
  case $src in
    s)
      [[ -z $dst ]] || illegal 'the stock can only be drawn from' || return 1
      draw_stock ;;
    r | w)
      [[ -n $dst ]] || illegal 'choose a destination' || return 1
      move_single "$src" "$dst" ;;
    [1-7])
      [[ -n $dst ]] || illegal 'choose a destination' || return 1
      parse_col "$src" || illegal 'no such column' || return 1
      move_column "$col_idx" "$dst" ;;
    *) illegal 'invalid source' ;;
  esac
}

is_won() {
  ((found[0] == 13 && found[1] == 13 && found[2] == 13 && found[3] == 13))
}

# ---------------------------------------------------------------------------
# Terminal size
# ---------------------------------------------------------------------------
readonly MIN_ROWS=24
readonly MIN_COLS=44
term_rows=24
term_cols=80

# Parse the reply to ESC[6n ("ESC[<rows>;<cols>", trailing R already
# consumed by read -d R). Returns 1 if it is malformed.
parse_size_reply() {
  local r=${1#*"["}
  [[ $r =~ ^([0-9]+)\;([0-9]+)$ ]] || return 1
  term_rows=${BASH_REMATCH[1]}
  term_cols=${BASH_REMATCH[2]}
}

# Ask the terminal for its size without external commands: park the cursor
# in the far corner and request a cursor-position report. Falls back to
# $LINES/$COLUMNS, then 24x80.
query_term_size() {
  local reply=''
  printf '\e[s\e[999;999H\e[6n\e[u'
  if IFS= read -rs -d R -t 1 reply && parse_size_reply "$reply"; then
    return 0
  fi
  term_rows=${LINES:-24}
  term_cols=${COLUMNS:-80}
}

size_ok() {
  ((term_rows >= MIN_ROWS && term_cols >= MIN_COLS))
}

# ---------------------------------------------------------------------------
# Rendering
# Each frame is built in $frame and flushed once. Layout (rows):
#   1 title   2 top piles   3 pile labels   4 blank   5 column numbers
#   6.. tableau   last row: message
# Top piles by slot: 0 stock, 1 waste, 2 reserve (Canfield), 3-6 foundations.
# ---------------------------------------------------------------------------
readonly ESC=$'\e'
readonly SLOT_W=6
readonly COLOR_DIM=240
readonly COLOR_BACK=244
suit_glyph=("♠" "♥" "♦" "♣")
suit_color=(255 196 196 255)
rank_label=(A 2 3 4 5 6 7 8 9 10 J Q K)

frame=''
line=''

# Append a padded, coloured cell to $line. cell COLOR TEXT VISIBLE_WIDTH
cell() {
  local pad
  printf -v pad '%*s' $((SLOT_W - $3)) ''
  line+="${ESC}[38;5;${1}m${2}${ESC}[0m${pad}"
}

blank_cell() {
  local pad
  printf -v pad '%*s' "$SLOT_W" ''
  line+=$pad
}

card_cell() {
  decode_card "$1"
  cell "${suit_color[card_suit]}" \
    "${rank_label[card_rank]}${suit_glyph[card_suit]}" $((${#rank_label[card_rank]} + 1))
}

# Append the plain text label TEXT (ASCII only) as a dim cell.
label_cell() {
  cell "$COLOR_DIM" "$1" "${#1}"
}

end_line() {
  frame+="${line}${ESC}[K"$'\n'
  line=' '
}

# Foundation pile for suit $1: top card, or an empty marker.
foundation_cell() {
  local s=$1
  if ((found[s] > 0)); then
    card_cell $((s * 13 + (found_base + found[s] - 1) % 13))
  else
    cell "$COLOR_DIM" "[${suit_glyph[s]}]" 3
  fi
}

column_cell() {
  local c=$1 r=$2 avail=$3 n start i
  local -n cc_col=tab$c
  n=${#cc_col[@]}
  start=0
  ((n > avail)) && start=$((n - avail))
  i=$((start + r))
  if ((n == 0)); then
    if ((r == 0)); then cell "$COLOR_DIM" '[ ]' 3; else blank_cell; fi
  elif ((i >= n)); then
    blank_cell
  elif ((i < faceup_from[c])); then
    cell "$COLOR_BACK" '░░░' 3
  else
    card_cell "${cc_col[i]}"
  fi
}

build_small_frame() {
  printf -v frame '%s[2J%s[1;1H Terminal too small: need %dx%d, have %dx%d' \
    "$ESC" "$ESC" "$MIN_COLS" "$MIN_ROWS" "$term_cols" "$term_rows"
}

build_frame() {
  local c r avail txt
  frame="${ESC}[1;1H"
  line=' '

  # 1: title
  printf -v txt '%s  seed %s  draw %s  moves %d' "${mode^}" "$seed" "$draw_n" "$moves"
  line+=$txt
  if is_won; then line+='  YOU WIN!'; fi
  end_line

  # 2: top piles
  if ((${#stock[@]} > 0)); then cell "$COLOR_BACK" '░░░' 3; else cell "$COLOR_DIM" '[ ]' 3; fi
  if ((${#waste[@]} > 0)); then card_cell "${waste[-1]}"; else cell "$COLOR_DIM" '[ ]' 3; fi
  if [[ $mode == canfield ]]; then
    if ((${#reserve[@]} > 0)); then card_cell "${reserve[-1]}"; else cell "$COLOR_DIM" '[ ]' 3; fi
  else
    blank_cell
  fi
  for ((c = 0; c < 4; c++)); do foundation_cell "$c"; done
  end_line

  # 3: labels with counts
  printf -v txt 's:%d' "${#stock[@]}"; label_cell "$txt"
  printf -v txt 'w:%d' "${#waste[@]}"; label_cell "$txt"
  if [[ $mode == canfield ]]; then
    printf -v txt 'r:%d' "${#reserve[@]}"; label_cell "$txt"
  else
    blank_cell
  fi
  for ((c = 0; c < 4; c++)); do label_cell f; done
  end_line

  # 4: blank, 5: column numbers
  end_line
  for ((c = 0; c < num_tab; c++)); do label_cell $((c + 1)); done
  end_line

  # 6..: tableau. Rows left after the 5 header rows and the message row.
  avail=$((term_rows - 6))
  for ((r = 0; r < avail; r++)); do
    for ((c = 0; c < num_tab; c++)); do column_cell "$c" "$r" "$avail"; done
    end_line
  done

  # Last row: message. No trailing newline, so the screen never scrolls.
  line+=$move_msg
  frame+="${line}${ESC}[K${ESC}[J"
}

render() {
  if size_ok; then build_frame; else build_small_frame; fi
  printf '%s' "$frame"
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

# Test helpers: build exact positions. Card id = suit*13 + rank (A=0, K=12).
# Suits: S=0 H=1 D=2 C=3.
S=0 H=1 D=2 C=3
cid() { card_id=$((${1} * 13 + ${2} - 1)); } # cid SUIT RANK(1..13)
card_id=0

fresh() { # fresh MODE
  mode=$1
  seed=1
  if [[ $mode == canfield ]]; then num_tab=4 draw_n=3; else num_tab=7 draw_n=1; fi
  reset_state
}

set_col() { # set_col IDX cards...
  local -n sc_col=tab$1
  shift
  sc_col=("$@")
}

snapshot() {
  printf -v snap '%s|' "${stock[*]}" "${waste[*]}" "${reserve[*]}" "${found[*]}" \
    "${tab0[*]}" "${tab1[*]}" "${tab2[*]}" "${tab3[*]}" "${tab4[*]}" "${tab5[*]}" "${tab6[*]}" "$moves"
}
snap=''

assert_illegal() { # assert_illegal NAME SRC DST
  local before after rc
  snapshot; before=$snap
  do_move "$2" "${3:-}"; rc=$?
  snapshot; after=$snap
  assert_eq "$1: rejected" 1 "$rc"
  assert_eq "$1: state unchanged" "$before" "$after"
  if [[ -n $move_msg ]]; then
    assert_eq "$1: message set" set set
  else
    assert_eq "$1: message set" set empty
  fi
}

test_klondike_tableau() {
  local a b
  fresh klondike
  cid $H 7; a=$card_id; cid $S 6; b=$card_id
  set_col 0 "$b"; set_col 1 "$a"; faceup_from=(0 0 0 0 0 0 0)
  do_move 1 2; assert_eq '6S onto 7H ok' 0 $?
  assert_eq '7H column now 2 cards' 2 "${#tab1[@]}"
  assert_eq 'source column empty' 0 "${#tab0[@]}"
  assert_eq 'move counted' 1 "$moves"

  fresh klondike
  cid $H 7; a=$card_id; cid $H 6; b=$card_id
  set_col 0 "$b"; set_col 1 "$a"; faceup_from=(0 0 0 0 0 0 0)
  assert_illegal 'same colour' 1 2
  cid $S 5; b=$card_id
  set_col 0 "$b"
  assert_illegal 'wrong rank' 1 2
  assert_illegal 'same column' 1 1
  assert_illegal 'empty source column' 3 1
  assert_illegal 'column beyond num_tab' 1 9
  assert_illegal 'no ace wrap in klondike' 3 1
}

test_klondike_empty_column() {
  local k q
  fresh klondike
  cid $S 13; k=$card_id; cid $H 12; q=$card_id
  set_col 0 "$k"; set_col 1 "$q"; faceup_from=(0 0 0 0 0 0 0)
  do_move 1 3; assert_eq 'king to empty column' 0 $?
  assert_eq 'king landed' 1 "${#tab2[@]}"
  assert_illegal 'queen to empty column' 2 4
}

test_klondike_runs_and_flip() {
  local x a b c t
  fresh klondike
  cid $C 2; x=$card_id
  cid $H 7; a=$card_id; cid $S 6; b=$card_id; cid $H 5; c=$card_id
  cid $S 8; t=$card_id
  set_col 0 "$x" "$a" "$b" "$c"; set_col 1 "$t"
  faceup_from=(1 0 0 0 0 0 0)
  do_move 1 2; assert_eq 'run of 3 moves' 0 $?
  assert_eq 'target has 4 cards' 4 "${#tab1[@]}"
  assert_eq 'source has 1 card' 1 "${#tab0[@]}"
  assert_eq 'exposed card turned face up' 0 "${faceup_from[0]}"

  # Face-down card must not move even if it would fit.
  fresh klondike
  cid $H 7; a=$card_id; cid $S 6; b=$card_id; cid $S 13; c=$card_id
  set_col 0 "$b" "$c"; set_col 1 "$a"
  faceup_from=(1 0 0 0 0 0 0)
  assert_illegal 'face-down card is not movable' 1 2

  # A broken run only moves from the break.
  fresh klondike
  cid $H 7; a=$card_id; cid $D 6; b=$card_id; cid $H 5; c=$card_id
  cid $S 8; t=$card_id
  set_col 0 "$a" "$b" "$c"; set_col 1 "$t"
  faceup_from=(0 0 0 0 0 0 0)
  assert_illegal 'run with same-colour break' 1 2
}

test_foundation_klondike() {
  local ah two sp
  fresh klondike
  cid $H 1; ah=$card_id; cid $H 2; two=$card_id; cid $S 1; sp=$card_id
  set_col 0 "$ah"; set_col 1 "$two"; faceup_from=(0 0 0 0 0 0 0)
  assert_illegal 'two before ace' 2 f
  do_move 1 f; assert_eq 'ace to foundation' 0 $?
  assert_eq 'heart pile count' 1 "${found[1]}"
  do_move 2 f; assert_eq 'two follows ace' 0 $?
  assert_eq 'heart pile count 2' 2 "${found[1]}"
  waste=("$sp")
  do_move w f; assert_eq 'waste ace to foundation' 0 $?
  assert_eq 'spade pile' 1 "${found[0]}"
  assert_eq 'waste emptied' 0 "${#waste[@]}"
  assert_illegal 'empty waste' w f
}

test_klondike_flip_on_foundation() {
  local x ah
  fresh klondike
  cid $C 9; x=$card_id; cid $H 1; ah=$card_id
  set_col 0 "$x" "$ah"; faceup_from=(1 0 0 0 0 0 0)
  do_move 1 f
  assert_eq 'foundation move flips next card' 0 "${faceup_from[0]}"
  assert_eq 'column has one card' 1 "${#tab0[@]}"
}

test_waste_to_tableau() {
  local a b
  fresh klondike
  cid $H 7; a=$card_id; cid $C 6; b=$card_id
  set_col 0 "$a"; faceup_from=(0 0 0 0 0 0 0); waste=("$b")
  do_move w 1; assert_eq 'waste to tableau' 0 $?
  assert_eq 'waste emptied' 0 "${#waste[@]}"
  assert_eq 'card placed' 2 "${#tab0[@]}"
  assert_illegal 'reserve key in klondike' r 1
}

test_draw() {
  fresh klondike
  stock=(1 2 3 4 5)
  do_move s; assert_eq 'draw 1 ok' 0 $?
  assert_eq 'draw 1 waste top' 5 "${waste[-1]}"
  assert_eq 'draw 1 stock size' 4 "${#stock[@]}"
  draw_n=3
  do_move s
  assert_eq 'draw 3 waste size' 4 "${#waste[@]}"
  assert_eq 'draw 3 waste top' 2 "${waste[-1]}"
  assert_eq 'draw 3 stock left' 1 "${#stock[@]}"
  do_move s
  assert_eq 'short draw takes remainder' 5 "${#waste[@]}"
  assert_eq 'stock now empty' 0 "${#stock[@]}"
  do_move s; assert_eq 'recycle ok' 0 $?
  assert_eq 'recycle fills stock' 5 "${#stock[@]}"
  assert_eq 'recycle empties waste' 0 "${#waste[@]}"
  assert_eq 'recycle keeps draw order (top)' 5 "${stock[-1]}"
  stock=(); waste=()
  assert_illegal 'nothing to draw' s
  assert_illegal 'stock with destination' s 1
}

test_canfield_tableau() {
  local k a q h
  fresh canfield
  cid $S 1; a=$card_id; cid $H 13; k=$card_id
  set_col 0 "$a"; set_col 1 "$k"
  do_move 2 1; assert_eq 'king onto ace (wrap)' 0 $?
  assert_eq 'ace column has 2' 2 "${#tab0[@]}"

  fresh canfield
  cid $S 1; a=$card_id; cid $S 13; k=$card_id
  set_col 0 "$a"; set_col 1 "$k"
  assert_illegal 'same-colour king on ace' 2 1
  cid $S 7; q=$card_id; cid $H 6; h=$card_id
  set_col 2 "$q"; set_col 3 "$h"
  do_move 4 3; assert_eq 'normal build in canfield' 0 $?
  assert_illegal 'ace key beyond canfield columns' 5 1
}

test_canfield_foundation_wrap() {
  local c6 c7 c5
  fresh canfield
  found_base=5
  cid $D 6; c6=$card_id; cid $D 7; c7=$card_id; cid $D 5; c5=$card_id
  set_col 0 "$c7"; set_col 1 "$c6"; set_col 2 "$c5"
  reserve=(99)
  assert_illegal 'needs base rank first' 1 f
  do_move 2 f; assert_eq 'base rank card accepted' 0 $?
  do_move 1 f; assert_eq 'next rank accepted' 0 $?
  assert_eq 'diamond pile' 2 "${found[2]}"
  # Wrap: base 2 (rank 1), pile of 12 needs an Ace next.
  fresh canfield
  found_base=1
  found[0]=12
  cid $S 1; a=$card_id
  set_col 0 "$a"; reserve=(99)
  do_move 1 f; assert_eq 'ace follows king in wrap' 0 $?
  assert_eq 'pile complete' 13 "${found[0]}"
}

test_canfield_autofill() {
  local ah r1 r2 x
  fresh canfield
  cid $H 1; ah=$card_id; cid $C 9; r1=$card_id; cid $D 4; r2=$card_id
  cid $S 10; x=$card_id
  set_col 0 "$ah"; set_col 1 "$x"; set_col 2 "$x"; set_col 3 "$x"
  reserve=("$r1" "$r2")
  do_move 1 f; assert_eq 'ace to foundation' 0 $?
  assert_eq 'empty column auto-filled' 1 "${#tab0[@]}"
  assert_eq 'filled with top reserve card' "$r2" "${tab0[0]}"
  assert_eq 'reserve shrank' 1 "${#reserve[@]}"
  # Empty column cannot be chosen while reserve has cards.
  set_col 3
  reserve=("$r1")
  assert_illegal 'empty column with reserve' 2 4
  # Reserve to tableau.
  fresh canfield
  cid $S 10; x=$card_id; cid $H 9; r1=$card_id
  set_col 0 "$x"; set_col 1 "$ah"; set_col 2 "$ah"; set_col 3 "$ah"
  reserve=("$r1")
  do_move r 1; assert_eq 'reserve to tableau' 0 $?
  assert_eq 'reserve emptied' 0 "${#reserve[@]}"
  assert_illegal 'reserve now empty' r 1
  # Once the reserve is empty, any card may go to an empty column.
  fresh canfield
  cid $S 10; x=$card_id
  set_col 0 "$x"; set_col 1; set_col 2 "$x"; set_col 3 "$x"
  reserve=()
  do_move 3 2; assert_eq 'any card to empty column, empty reserve' 0 $?
  assert_eq 'moved' 1 "${#tab1[@]}"
}

test_canfield_waste() {
  local a
  fresh canfield
  stock=(1 2 3 4)
  do_move s
  assert_eq 'canfield draws 3' 3 "${#waste[@]}"
  cid $H 1; a=$card_id
  waste=("$a")
  do_move w f; assert_eq 'waste to foundation at base rank' 0 $?
  assert_eq 'heart pile' 1 "${found[1]}"
}

test_win() {
  fresh klondike
  found=(13 13 13 12)
  is_won; assert_eq 'not won with 51' 1 $?
  found=(13 13 13 13)
  is_won; assert_eq 'won with 52' 0 $?
}

# Count non-overlapping occurrences of $2 in $1 into $occurrences.
occurrences=0
count_in() {
  local stripped=${1//"$2"/}
  occurrences=$(((${#1} - ${#stripped}) / ${#2}))
}

assert_has() { # assert_has NAME TEXT PATTERN (glob)
  if [[ $2 == *$3* ]]; then
    assert_eq "$1" ok ok
  else
    assert_eq "$1" "contains $3" 'missing'
  fi
}

test_size() {
  parse_size_reply $'\e[30;100'; assert_eq 'parse ok rc' 0 $?
  assert_eq 'parse rows' 30 "$term_rows"
  assert_eq 'parse cols' 100 "$term_cols"
  parse_size_reply $'\e[x;y'; assert_eq 'parse garbage rc' 1 $?
  parse_size_reply ''; assert_eq 'parse empty rc' 1 $?
  term_rows=24 term_cols=44; size_ok; assert_eq 'minimum size ok' 0 $?
  term_rows=23 term_cols=80; size_ok; assert_eq 'too few rows' 1 $?
  term_rows=30 term_cols=43; size_ok; assert_eq 'too few cols' 1 $?
  term_rows=24 term_cols=80
}

test_card_cell() {
  line=''
  cid $H 10; card_cell "$card_id"
  assert_has 'heart label' "$line" '10♥'
  assert_has 'heart is red' "$line" $'\e[38;5;196m'
  line=''
  cid $S 1; card_cell "$card_id"
  assert_has 'spade label' "$line" 'A♠'
  assert_has 'spade is white' "$line" $'\e[38;5;255m'
  line=''
  cid $D 12; card_cell "$card_id"
  assert_has 'diamond is red' "$line" $'\e[38;5;196m'
  line=''
  cid $C 13; card_cell "$card_id"
  assert_has 'club label' "$line" 'K♣'
  assert_has 'club is white' "$line" $'\e[38;5;255m'
  line=''
}

# Visible width of one frame line: drop escapes, count glyphs as one cell.
visible_width() {
  local t=$1 g
  shopt -s extglob
  t=${t//$'\e'\[*([0-9;])[a-zA-Z]/}
  for g in "${suit_glyph[@]}" '░'; do t=${t//"$g"/x}; done
  shopt -u extglob
  vis_w=${#t}
}
vis_w=0

test_render_klondike() {
  local i
  mode=klondike; draw_n=1; seed=7; move_msg=''
  term_rows=24 term_cols=80
  new_game
  moves=3
  build_frame
  assert_eq 'frame starts with cursor home' $'\e[1;1H' "${frame:0:6}"
  count_in "$frame" $'\n'
  assert_eq 'frame has rows-1 newlines' 23 "$occurrences"
  assert_has 'title shows mode' "$frame" 'Klondike'
  assert_has 'title shows seed' "$frame" 'seed 7'
  assert_has 'title shows moves' "$frame" 'moves 3'
  assert_has 'stock count label' "$frame" 's:24'
  assert_has 'waste count label' "$frame" 'w:0'
  assert_has 'empty foundation marker' "$frame" '[♠]'
  assert_has 'frame clears below' "$frame" $'\e[J'
  count_in "$frame" '░░░'
  assert_eq 'face-down cards (21 tableau + stock)' 22 "$occurrences"
  count_in "$frame" 'r:'
  assert_eq 'no reserve label in klondike' 0 "$occurrences"
  local -a rows
  mapfile -t rows <<<"$frame"
  local widest=0
  for i in "${!rows[@]}"; do
    visible_width "${rows[i]}"
    ((vis_w > widest)) && widest=$vis_w
  done
  assert_eq 'no line wider than 44 columns' 1 $((widest <= 44))
}

test_render_states() {
  local a b
  mode=klondike; draw_n=1; seed=1; moves=0; move_msg=''
  term_rows=24 term_cols=80
  fresh klondike
  cid $H 7; a=$card_id; cid $S 6; b=$card_id
  set_col 0 "$a" "$b"; faceup_from=(1 0 0 0 0 0 0)
  waste=("$b")
  found=(0 2 0 0)
  move_msg='that card does not fit there'
  build_frame
  assert_has 'face-up card drawn' "$frame" '6♠'
  assert_has 'face-down card drawn' "$frame" '░░░'
  assert_has 'empty column marker' "$frame" '[ ]'
  assert_has 'foundation top is 2 of hearts' "$frame" '2♥'
  assert_has 'message on last row' "$frame" 'that card does not fit there'
  assert_has 'not won yet' "$frame" 'moves 0'
  count_in "$frame" 'YOU WIN'
  assert_eq 'no win banner' 0 "$occurrences"
  found=(13 13 13 13)
  build_frame
  assert_has 'win banner' "$frame" 'YOU WIN'
  move_msg=''
}

test_render_clip() {
  local i
  fresh klondike
  term_rows=24 term_cols=80
  for ((i = 0; i < 20; i++)); do tab0+=("$i"); done
  faceup_from=(0 0 0 0 0 0 0)
  build_frame
  # 18 rows available: ranks of cards 2..19 shown, cards 0 and 1 (A♠ 2♠) clipped.
  count_in "$frame" 'A♠'
  assert_eq 'clipped top cards hidden' 0 "$occurrences"
  assert_has 'newest card shown' "$frame" '7♥'
}

test_render_canfield() {
  local r a
  mode=canfield; seed=11; moves=0; move_msg=''
  term_rows=24 term_cols=80
  new_game
  build_frame
  assert_has 'canfield title' "$frame" 'Canfield'
  assert_has 'reserve label' "$frame" 'r:13'
  assert_has 'stock label' "$frame" 's:34'
  decode_card "${reserve[-1]}"
  r="${rank_label[card_rank]}${suit_glyph[card_suit]}"
  assert_has 'reserve top shown' "$frame" "$r"
  decode_card "${deck[17]}"
  a="${rank_label[card_rank]}${suit_glyph[card_suit]}"
  assert_has 'foundation base card shown' "$frame" "$a"
  assert_has 'draw 3 in title' "$frame" 'draw 3'
  count_in "$frame" '░░░'
  assert_eq 'only the stock is face-down' 1 "$occurrences"
}

test_small_frame() {
  term_rows=10 term_cols=30
  build_small_frame
  assert_has 'small frame message' "$frame" 'Terminal too small'
  assert_has 'small frame shows need' "$frame" 'need 44x24'
  assert_has 'small frame shows have' "$frame" 'have 30x10'
  assert_has 'small frame clears screen' "$frame" $'\e[2J'
  term_rows=24 term_cols=80
}

run_all_tests() {
  test_deck
  test_shuffle
  test_deal_canfield
  test_deal_klondike
  test_deal_repeatable
  test_klondike_tableau
  test_klondike_empty_column
  test_klondike_runs_and_flip
  test_foundation_klondike
  test_klondike_flip_on_foundation
  test_waste_to_tableau
  test_draw
  test_canfield_tableau
  test_canfield_foundation_wrap
  test_canfield_autofill
  test_canfield_waste
  test_win
  test_size
  test_card_cell
  test_render_klondike
  test_render_states
  test_render_clip
  test_render_canfield
  test_small_frame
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
  # Ask the terminal for its size only when attached to one.
  if [[ -t 0 && -t 1 ]]; then query_term_size; fi
  # Single frame for now; the input loop arrives with task 8.
  render
  printf '\n'
}

main "$@"
