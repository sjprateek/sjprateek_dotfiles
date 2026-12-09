# Sourced by bash and zsh, so everything here has to work in both. These are
# functions, not scripts: mkc has to change the caller's directory.
# "builtin cd" because Omarchy aliases cd to a zoxide wrapper that prints.

# bash run as sh (it can read ~/.profile) rejects names like 3p and <( ).
if [ -n "${BASH_VERSION-}" ] && shopt -qo posix; then
  return 0
fi

# Set here instead of linking ~/.config/starship.toml, which Omarchy updates own.
if [ -n "${ZSH_VERSION-}" ]; then
  # eval: bash cannot parse zsh's way of naming the sourced file.
  eval 'export STARSHIP_CONFIG=${${(%):-%x}:A:h}/starship.toml'
else
  STARSHIP_CONFIG=$(CDPATH= builtin cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/starship.toml
  export STARSHIP_CONFIG
fi

mkc() {
  mkdir -p -- "$1" && builtin cd -- "$1"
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
  # Declared separately: older zsh cannot assign an array in "local".
  local -a columns
  columns=("$TMUX_PANE")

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

# Prompt: starship when installed, otherwise a built-in one with the same look
# (host, folder, git marker). A distro may have initialised starship already.
_dot_in_git() {
  local dir=$PWD
  while [[ -n $dir ]]; do
    [[ -e $dir/.git ]] && return 0
    dir=${dir%/*}
  done
  return 1
}

case $- in
  *i*)
    if command -v starship >/dev/null 2>&1; then
      if ! typeset -f starship_precmd >/dev/null && ! typeset -f prompt_starship_precmd >/dev/null; then
        if [ -n "${ZSH_VERSION-}" ]; then
          eval "$(starship init zsh)"
        else
          eval "$(starship init bash)"
        fi
      fi
    elif [ -n "${ZSH_VERSION-}" ]; then
      _dot_prompt() {
        local mark=
        _dot_in_git && mark='%F{yellow}◆%f '
        PROMPT="%B%F{green}%m%f%b %B%F{cyan}%1~%f%b ${mark}%(?.%B%F{cyan}❯.%B%F{red}✗)%f%b "
      }
      autoload -Uz add-zsh-hook
      add-zsh-hook precmd _dot_prompt
    else
      _dot_prompt() {
        local rc=$? mark= sym='\[\e[1;36m\]❯'
        ((rc)) && sym='\[\e[1;31m\]✗'
        _dot_in_git && mark='\[\e[0;33m\]◆ '
        PS1='\[\e[1;32m\]\h \[\e[1;36m\]\W '$mark$sym'\[\e[0m\] '
        # Later PROMPT_COMMAND entries still see the last command's status.
        return $rc
      }
      if [[ ${PROMPT_COMMAND-} != *_dot_prompt* ]]; then
        PROMPT_COMMAND="_dot_prompt${PROMPT_COMMAND:+;$PROMPT_COMMAND}"
      fi
    fi
    ;;
esac

# Only vi: vim stays the real Vim. Machines without nvim keep their own vi.
if command -v nvim >/dev/null 2>&1; then
  alias vi=nvim
fi
