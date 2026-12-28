# kuraokami bash integration (loaded via --rcfile; sources ~/.bashrc first).
[[ -f ~/.bashrc ]] && source ~/.bashrc
[[ $- == *i* ]] || return 0
_ko_precmd() {
  local ret=$? p=${PWD//\%/%25} t=${PWD/#"$HOME"/\~}
  [[ -n $_ko_running ]] && printf '\e]133;D;%s\a' "$ret"
  _ko_running=
  p=${p// /%20}
  printf '\e]7;file://%s%s\a' "$HOSTNAME" "${p//[[:cntrl:]]/_}"   # names may be anybody's: no control characters
  printf '\e]2;%s\a' "${t//[[:cntrl:]]/}"
  printf '\e]133;A\a'
  _ko_rank   # j: rank this directory (defined below)
}
_ko_rank() { :; }
_ko_arm() { _ko_armed=1; }
# The first DEBUG trap after the prompt is the command line the user typed: report it as the title
# (after PS0's 133;C) so kuraokami can recognize an agent. PROMPT_COMMAND's own commands are skipped:
# _ko_precmd runs first and disarms, _ko_arm runs last and re-arms.
_ko_debug() {
  [[ $BASH_COMMAND == _ko_precmd* ]] && { _ko_armed=; return; }
  [[ -n $_ko_armed ]] || return
  _ko_armed= _ko_running=1
  printf '\e]2;%s\a' "${BASH_COMMAND//[[:cntrl:]]/}"
}
if [[ $(declare -p PROMPT_COMMAND 2>/dev/null) == "declare -a"* ]]; then
  PROMPT_COMMAND=(_ko_precmd "${PROMPT_COMMAND[@]}" _ko_arm)   # bash 5.1+ array form
else
  _ko_pc=$PROMPT_COMMAND
  while [[ $_ko_pc == *';' || $_ko_pc == *' ' ]]; do _ko_pc=${_ko_pc%?}; done   # a trailing ";" would make ";;" below
  PROMPT_COMMAND="_ko_precmd${_ko_pc:+;$_ko_pc};_ko_arm"
  unset _ko_pc
fi
PS0='\e]133;C\a'"${PS0}"
trap _ko_debug DEBUG
[[ ${KURAOKAMI_SHELL_PRESET:-1} == 1 ]] || return 0

# ---------------- preset: what ~/.bashrc has defined already stays ----------------
shopt -s histappend checkwinsize globstar autocd 2>/dev/null
(( HISTSIZE >= 0 && HISTSIZE < 100000 )) && HISTSIZE=100000   # below 0: no limit
(( HISTFILESIZE >= 0 && HISTFILESIZE < 100000 )) && HISTFILESIZE=100000
: "${HISTCONTROL:=ignoreboth:erasedups}"
bind '"\e[A": history-search-backward' 2>/dev/null
bind '"\e[B": history-search-forward' 2>/dev/null
bind 'set completion-ignore-case on' 2>/dev/null
bind 'set show-all-if-ambiguous on' 2>/dev/null
bind 'set colored-stats on' 2>/dev/null
for _ko_f in /usr/share/bash-completion/bash_completion /etc/bash_completion; do [[ -r $_ko_f ]] && { source "$_ko_f"; break; }; done
for _ko_f in ls='ls --color=auto' ll='ls -lah' la='ls -A' grep='grep --color=auto'; do alias "${_ko_f%%=*}" &>/dev/null || alias "$_ko_f"; done
unset _ko_f

# j: jump to frequently used directories (shares its list with the zsh preset)
_ko_dirs=${XDG_DATA_HOME:-$HOME/.local/share}/kuraokami/dirs
_ko_rank() {
  [[ $PWD == "$_ko_lastpwd" || $PWD == "$HOME" || $PWD == / ]] && return
  _ko_lastpwd=$PWD
  mkdir -p "${_ko_dirs%/*}"
  { [[ -r $_ko_dirs ]] && cat "$_ko_dirs"; printf '1\t%s\n' "$PWD"; } |
    awk -F'\t' '{ s[$2] += $1 } END { for (d in s) printf "%d\t%s\n", s[d], d }' | sort -rn | head -500 > "$_ko_dirs.$$" &&
    mv -f "$_ko_dirs.$$" "$_ko_dirs"
}
type -t j >/dev/null || j() {
  [[ $# -eq 0 ]] && { sort -rn "$_ko_dirs" 2>/dev/null | head -20; return; }
  local q n d; q=$(printf '%s' "$*" | tr '[:upper:]' '[:lower:]')
  while IFS=$'\t' read -r n d; do
    [[ ${d,,} == *"$q"* && -d $d ]] && { cd -- "$d"; return; }
  done < <(sort -rn "$_ko_dirs" 2>/dev/null)
  echo "j: '$*' に一致するディレクトリがありません" >&2; return 1
}

# "did you mean" for unknown commands (same first two letters, similar length)
declare -F command_not_found_handle >/dev/null || command_not_found_handle() {
  echo "bash: $1: command not found" >&2
  local c; c=$(compgen -c -- "${1:0:2}" 2>/dev/null | awk -v n=${#1} 'length($0) >= n-1 && length($0) <= n+1' | sort -u | head -5 | paste -sd, -)
  [[ -n $c ]] && echo "  もしかして: ${c//,/, }" >&2
  return 127
}
