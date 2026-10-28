#!/bin/sh
# herdr port of tmux extrakto. Starts in word mode; ctrl-f cycles word, all
# (paths/urls/quotes), line. Enter copies the pick, Tab types it into the pane.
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

# Runs in a popup, so the source is the focused pane, not this popup's own pane.
pane=$(env -u HERDR_PANE_ID herdr pane current --current \
  | python3 -c 'import json, sys; print(json.load(sys.stdin)["result"]["pane"]["pane_id"])')
others=$(herdr pane list | python3 -c '
import json, sys
panes = json.load(sys.stdin)["result"]["panes"]
tab = next(p["tab_id"] for p in panes if p["pane_id"] == sys.argv[1])
print(" ".join(p["pane_id"] for p in panes if p["tab_id"] == tab and p["pane_id"] != sys.argv[1]))
' "$pane")

text=$(mktemp)
trap 'rm -f "$text"' EXIT
# source pane last, so after reversing its lines come first, as in tmux extrakto
for p in $others $pane; do
  herdr pane read "$p" --source recent-unwrapped --lines 2000 >> "$text" || true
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
  herdr pane send-text "$pane" "$pick" >/dev/null
else
  printf '%s' "$pick" | pbcopy
fi
