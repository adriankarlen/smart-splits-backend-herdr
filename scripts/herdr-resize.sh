#!/usr/bin/env bash
#
# smart-splits-backend-herdr: the herdr half, for resizing.
#
# herdr runs this for a key binding as: herdr-resize.sh <left|down|up|right>
#
# For each keypress:
#   1. If the focused pane's foreground process is Vim or Neovim (or matches
#      SMART_SPLITS_HERDR_PASSTHROUGH_RE), send the key into the pane. Neovim
#      resizes its own windows and, once a window fills that axis, asks herdr
#      to resize the pane.
#   2. Otherwise resize the herdr pane by SMART_SPLITS_HERDR_RESIZE_AMOUNT
#      cells.
#
# The key sent in step 1 is SMART_SPLITS_HERDR_RESIZE_MODIFIERS plus h/j/k/l, so
# it has to match the keys Neovim binds to smart-splits.nvim's resize functions.
#
# Needs `jq` to tell a Vim pane from any other, and to turn cells into a
# fraction of the split. Without it, step 1 is skipped and step 2 resizes by a
# fixed fraction.

set -euo pipefail

dir="${1:-}"
herdr="${HERDR_BIN_PATH:-herdr}"
pane="${HERDR_PANE_ID:-}"
modifiers="${SMART_SPLITS_HERDR_RESIZE_MODIFIERS:-alt}"
cells="${SMART_SPLITS_HERDR_RESIZE_AMOUNT:-3}"

case "$dir" in
  left) key="$modifiers+h" ;;
  down) key="$modifiers+j" ;;
  up) key="$modifiers+k" ;;
  right) key="$modifiers+l" ;;
  *)
    echo "herdr-resize.sh: usage: herdr-resize.sh <left|down|up|right>" >&2
    exit 2
    ;;
esac

if [ -z "$pane" ]; then
  # no pane to forward to or resize
  exit 0
fi

# Foreground process names that mean Vim is in charge of the pane: vi, vim,
# nvim, view, gvim, vimdiff, nvimdiff and so on. Same matcher as
# vim-tmux-navigator.
vim_re='^g?(view|l?n?vim?x?)(diff)?$'

# Opt-in for other programs that handle the resize keys themselves, e.g.
# SMART_SPLITS_HERDR_PASSTHROUGH_RE='^(lazygit|k9s)$'
passthrough_re="${SMART_SPLITS_HERDR_PASSTHROUGH_RE:-}"

have_jq=0
if command -v jq >/dev/null 2>&1; then
  have_jq=1
fi

resize() {
  exec "$herdr" pane resize --direction "$dir" --amount "$1" --pane "$pane"
}

if [ "$have_jq" -eq 0 ]; then
  resize 0.05
fi

if "$herdr" pane process-info --pane "$pane" 2>/dev/null |
  jq -e --arg vim "$vim_re" --arg pass "$passthrough_re" '
    [.result.process_info.foreground_processes[]?
      | (.name // "") | ascii_downcase
      | select(test($vim) or ($pass != "" and (try test($pass) catch false)))]
    | length > 0' >/dev/null 2>&1; then
  exec "$herdr" pane send-keys "$pane" "$key"
fi

# herdr moves the border on the `dir` side of the pane, or the opposite one when
# there is none, and takes the amount as a change to that split's ratio. The
# same number of cells is a bigger fraction of a small split than of a large
# one, so find the split first, falling back to the tab's size.
amount="$("$herdr" pane layout --pane "$pane" 2>/dev/null |
  jq -r --arg pane "$pane" --arg dir "$dir" --argjson cells "$cells" '
    def divider:
      if .direction == "right" then .rect.x + .rect.width * .ratio
      else .rect.y + .rect.height * .ratio end;
    def contains_rect($r):
      .rect.x <= $r.x and .rect.y <= $r.y
      and .rect.x + .rect.width >= $r.x + $r.width
      and .rect.y + .rect.height >= $r.y + $r.height;

    .result.layout as $layout
    | first($layout.panes[]? | select(.pane_id == $pane) | .rect) as $rect
    | ($dir == "left" or $dir == "right") as $horizontal
    | (if $horizontal then "right" else "down" end) as $axis
    | (if $horizontal then [$rect.x, $rect.x + $rect.width]
       else [$rect.y, $rect.y + $rect.height] end) as [$near, $far]
    # the border herdr prefers, then the one it falls back to
    | (if $dir == "left" or $dir == "up" then [$near, $far] else [$far, $near] end) as $borders
    | [$borders[] as $border
        | [$layout.splits[]?
            | select(.direction == $axis and contains_rect($rect))
            | {split: ., distance: (divider - $border | fabs)}
            | select(.distance <= 1.5)]
        | min_by(.distance) | select(. != null) | .split] as $splits
    | (if ($splits | length) > 0 then $splits[0].rect else $layout.area end) as $area
    | (if $horizontal then $area.width else $area.height end) as $size
    | select($size > 0)
    | [1, $cells / $size] | min' 2>/dev/null || true)"

if [ -n "$amount" ]; then
  resize "$amount"
fi
