#!/bin/sh
# Rex port of the herdr extrakto popup. $1 is the pane to read from: the popup
# runs in its own block, so REX_BLOCK here is the popup, not the source.
# Starts in word mode; ctrl-f cycles word, all (paths/urls/quotes), line.
# Enter copies the pick, Tab types it into the pane.
set -eu

extrakto="$HOME/.tmux/plugins/extrakto/extrakto.py"
self="$0"

# extrakto.py crashes on --lines without an explicit -m, unlike the other modes
if [ "${1:-}" = list ]; then
  case "$2" in
    word) python3 "$extrakto" --words -r < "$3" ;;
    all) python3 "$extrakto" --all --alt -r < "$3" ;;
    line) python3 "$extrakto" --lines -m 5 -r < "$3" ;;
  esac | awk 'NF && !seen[$0]++'
  exit 0
fi

pane=$1
others=$(rex block ls --json | jq -r --arg b "$pane" '
  .blocks as $all
  | ($all[] | select(.block_id == $b) | .window_id) as $w
  | $all[]
  | select(.window_id == $w and .block_id != $b and .placement == "placed"
           and .creator_name == "com.superlogical.terminal")
  | .block_id')

text=$(mktemp)
trap 'rm -f "$text"' EXIT
# source pane last, so after reversing its lines come first, as in tmux extrakto
for p in $others $pane; do
  rex capture -b "$p" --unwrap --trim | tail -n 2000 >> "$text" || true
done

out=$(sh "$self" list word "$text" \
  | fzf --layout=reverse --tiebreak=index --expect=tab \
        --prompt='word> ' --header='enter: copy · tab: insert · ctrl-f: word/all/line' \
        --bind "ctrl-f:transform:case \$FZF_PROMPT in
          word*) echo 'change-prompt(all> )+reload(sh \"$self\" list all \"$text\")' ;;
          all*) echo 'change-prompt(line> )+reload(sh \"$self\" list line \"$text\")' ;;
          *) echo 'change-prompt(word> )+reload(sh \"$self\" list word \"$text\")' ;;
        esac") || exit 0

key=$(printf '%s\n' "$out" | sed -n 1p)
pick=$(printf '%s\n' "$out" | sed -n 2p)
[ -n "$pick" ] || exit 0

if [ "$key" = tab ]; then
  rex send -b "$pane" "$pick"
else
  printf '%s' "$pick" | pbcopy
fi
