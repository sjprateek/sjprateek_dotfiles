# zsh settings, sourced from ~/.zshrc. Only what zsh ships with, no plugins.

# History: appended as you go, not shared live between open shells.
HISTFILE=${HISTFILE:-$HOME/.zsh_history}
HISTSIZE=10000
SAVEHIST=10000
setopt append_history inc_append_history extended_history
setopt hist_expire_dups_first hist_ignore_dups hist_ignore_space hist_verify
unsetopt share_history

# Completion
# -i skips insecure directories (common with Homebrew) instead of prompting.
autoload -Uz compinit && compinit -i
zmodload -i zsh/complist
WORDCHARS=''
unsetopt menu_complete flowcontrol
setopt auto_menu complete_in_word always_to_end
zstyle ':completion:*' completer _oldlist _expand _complete _match _ignored _approximate
zstyle ':completion:*' matcher-list 'm:{a-z}={A-Z}'
zstyle ':completion:*' menu select=2
zstyle ':completion:*' list-colors ''
zstyle ':completion:*' insert-tab pending
zstyle ':completion:*' rehash true

# Keys: vi mode, keeping the familiar control keys while inserting.
bindkey -v
bindkey '^P' up-history
bindkey '^N' down-history
bindkey '^W' backward-kill-word
bindkey '^A' beginning-of-line
bindkey '^E' end-of-line
bindkey '^R' history-incremental-search-backward
bindkey '^H' backward-delete-char
bindkey '^?' backward-delete-char
bindkey '^[[3~' delete-char

autoload -Uz edit-command-line
zle -N edit-command-line
bindkey '^X^E' edit-command-line
bindkey -M vicmd '^X^E' edit-command-line
bindkey -M vicmd 'v' edit-command-line

# Up/Down search history for what is already typed. Terminals send either form.
autoload -Uz up-line-or-beginning-search down-line-or-beginning-search
zle -N up-line-or-beginning-search
zle -N down-line-or-beginning-search
bindkey '^[[A' up-line-or-beginning-search
bindkey '^[OA' up-line-or-beginning-search
bindkey '^[[B' down-line-or-beginning-search
bindkey '^[OB' down-line-or-beginning-search

# Functions and prompt shared with bash. Last, so starship wraps the keys above.
source "${${(%):-%x}:A:h}/shell.sh"
