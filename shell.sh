# Sourced from ~/.bashrc, so these are functions: mkc has to change the caller's directory.

mkc() {
  mkdir -p -- "$1" && cd -- "$1"
}

# Split the current tmux pane into a grid. Only that pane is divided (no
# select-layout), so other panes in the window keep their places.
_panes() {
  local cols=$1 rows=$2 pane width height zoomed left i col
  if [[ -z $TMUX || -z $TMUX_PANE ]]; then
    echo "panes: not inside tmux" >&2
    return 1
  fi
  # -c is format-expanded by tmux, so a literal # in the path must be doubled.
  local dir=${PWD//\#/##}
  local columns=("$TMUX_PANE")

  read -r width height zoomed < <(tmux display-message -p -t "$TMUX_PANE" \
    '#{pane_width} #{pane_height} #{window_zoomed_flag}')
  # A zoomed pane reports the window's size, not the space it can be split into.
  if [[ $zoomed == 1 ]]; then
    tmux resize-pane -Z -t "$TMUX_PANE" || return
    read -r width height < <(tmux display-message -p -t "$TMUX_PANE" \
      '#{pane_width} #{pane_height}')
  fi
  # Fail before splitting rather than leave a half-built grid.
  if ((width < 2 * cols - 1 || height < 2 * rows - 1)); then
    echo "panes: pane too small" >&2
    return 1
  fi

  # Explicit sizes, recomputed each time, keep columns within one cell of each
  # other; each split costs one cell for the border.
  pane=$TMUX_PANE
  for ((i = cols; i > 1; i--)); do
    left=$(((width - (i - 1)) / i))
    width=$((width - left - 1))
    pane=$(tmux split-window -h -d -t "$pane" -l "$width" -c "$dir" \
      -P -F '#{pane_id}') || return
    columns+=("$pane")
  done

  if ((rows == 2)); then
    for col in "${columns[@]}"; do
      tmux split-window -v -d -t "$col" -l "$(((height - 1) / 2))" -c "$dir" || return
    done
  fi

  # The original pane is the top-left one.
  tmux select-pane -t "$TMUX_PANE"
}

3p() { _panes 3 1; }
4p() { _panes 2 2; }
6p() { _panes 3 2; }
10p() { _panes 5 2; }
