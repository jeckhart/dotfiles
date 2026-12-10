# WSL2-only (gated in .chezmoiignore). Sourced from ~/.zshenv, so it covers every zsh.
#
# WSL interop appends the whole Windows PATH (dozens of /mnt/c dirs), and every
# command-not-found lookup stats each one over 9P — ~0.4s per miss, several misses
# per shell startup. Strip the /mnt/<drive>/ entries and append the winbin shim dir
# instead: symlinks to the Windows commands these dotfiles use, built at `chezmoi
# apply` by ~/.bin/winbin-refresh. The stripped entries stay in WSL_WINDOWS_PATH,
# for winbin-refresh and for `winpath` (wsl2.zsh).
() {
  local winbin=$XDG_DATA_HOME/wsl/winbin
  # Not built yet (first apply): keep the full PATH so op.exe etc. still resolve.
  [[ -d $winbin ]] || return 0
  local -a win=(${(M)path:#/mnt/[a-z]/*})
  # Set once: a nested shell's PATH may hold only a subset of the Windows dirs.
  [[ -z $WSL_WINDOWS_PATH ]] && (( $#win )) && export WSL_WINDOWS_PATH=${(j.:.)win}
  path=(${${path:#/mnt/[a-z]/*}:#$winbin} $winbin)
  # `mise activate` rebuilds PATH from __MISE_ORIG_PATH, which a shell inherits from
  # its parent (a tmux server, an IDE terminal) — strip it too, or mise restores the
  # Windows dirs.
  if [[ $__MISE_ORIG_PATH == */mnt/[a-z]/* ]]; then
    local -a orig=(${(s.:.)__MISE_ORIG_PATH})
    export __MISE_ORIG_PATH=${(j.:.)${${orig:#/mnt/[a-z]/*}:#$winbin}}:$winbin
  fi
}
