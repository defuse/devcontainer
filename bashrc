# Devcontainer bash config. Installed as both ~/.bashrc and ~/.bash_profile so
# login and non-login shells behave identically.

# If not running interactively, don't do anything.
case $- in
    *i*) ;;
      *) return;;
esac

# --- history ---------------------------------------------------------------
# /commandhistory is a volume, so history survives container rebuilds.
HISTCONTROL=ignorespace
HISTSIZE=-1
HISTFILESIZE=1000000
[ -d /commandhistory ] && HISTFILE=/commandhistory/.bash_history
shopt -s histappend
PROMPT_COMMAND='history -a'

# --- shell behaviour -------------------------------------------------------
shopt -s checkwinsize
shopt -s cdspell
shopt -s checkjobs
shopt -s globstar

# --- path ------------------------------------------------------------------
# cargo first, matching the host: rustup's shims should win over anything in
# /usr/bin. Idempotent, because the image ENV and /etc/profile.d may already
# have added these and a doubled PATH is just noise.
# .elan/bin is here for Lean, which is not in the image but is a one-line
# install away; the -d guard means a directory nobody installed is skipped
# rather than left dangling on the PATH.
for _d in /opt/venv/bin /usr/local/share/npm-global/bin "$HOME/.local/bin" \
         "$HOME/go/bin" "$HOME/.cargo/bin" "$HOME/.elan/bin" /usr/lib/ccache; do
    [ -d "$_d" ] || continue
    case ":$PATH:" in
        *":$_d:"*) ;;
        *) PATH="$_d:$PATH" ;;
    esac
done
# Debian keeps sbin off the PATH for non-root users, which hides ip, tcpdump,
# ifconfig and route. Appended, so /usr/bin still wins for name collisions.
for _d in /usr/sbin /sbin; do
    case ":$PATH:" in
        *":$_d:"*) ;;
        *) PATH="$PATH:$_d" ;;
    esac
done
unset _d
export PATH

# Blanking UV_EXCLUDE_NEWER in .env is the documented way to turn the Python
# release-age window off, but uv treats an empty string as a parse error rather
# than as unset, so every uv command would fail. Unset it instead.
if [ -z "${UV_EXCLUDE_NEWER:-}" ]; then unset UV_EXCLUDE_NEWER; fi

export EDITOR=vim
export VISUAL=vim
export GCC_COLORS='error=01;31:warning=01;35:note=01;36:caret=01;32:locus=01:quote=01'

# --- prompt ----------------------------------------------------------------
# [user@host dir] branch
# └─ $
__devc_git_branch() {
    local b
    b=$(git branch --show-current 2>/dev/null) || return 0
    if [ -z "$b" ]; then
        b=$(git rev-parse --short HEAD 2>/dev/null) || return 0
        [ -n "$b" ] && b="detached:$b"
    fi
    [ -n "$b" ] && printf '%s' "$b"
}

# 256-colour 183, the pale purple the statusline uses for the xhigh effort
# level. Also keeps the sandbox prompt distinct from the cyan one on the host.
PS1='\[\033[38;5;183m\][\u@\h \W]\[\033[0m\] \[\033[0;33m\]$(__devc_git_branch)\[\033[0m\]\n\[\033[38;5;183m\]└─ \$\[\033[0m\] '

case "$TERM" in
xterm*|rxvt*)
    PS1="\[\e]0;\u@\h: \w\a\]$PS1"
    ;;
esac

# --- colours and aliases ---------------------------------------------------
if [ -x /usr/bin/dircolors ]; then
    test -r ~/.dircolors && eval "$(dircolors -b ~/.dircolors)" || eval "$(dircolors -b)"
    alias ls='ls --color=auto'
fi
alias grep='grep --color=auto'
alias fgrep='fgrep --color=auto'
alias egrep='egrep --color=auto'

alias ll='ls -la'
alias la='ls -A'
alias cx='cd ../'
alias cxx='cd ../../'
alias cxxx='cd ../../../'
alias cxxxx='cd ../../../../'
alias ka='killall'
alias dfd='df -h -t ext4 -t overlay'

# Debian ships these under different names.
command -v batcat >/dev/null 2>&1 && alias bat='batcat'
command -v fdfind >/dev/null 2>&1 && alias fd='fdfind'

# The whole point of the sandbox.
alias yolo='claude --dangerously-skip-permissions'

# --- completion and fzf ----------------------------------------------------
if ! shopt -oq posix; then
    if [ -f /usr/share/bash-completion/bash_completion ]; then
        . /usr/share/bash-completion/bash_completion
    elif [ -f /etc/bash_completion ]; then
        . /etc/bash_completion
    fi
fi

[ -f /usr/share/doc/fzf/examples/key-bindings.bash ] && . /usr/share/doc/fzf/examples/key-bindings.bash
[ -f /usr/share/bash-completion/completions/fzf ] && . /usr/share/bash-completion/completions/fzf

# --- firewall status -------------------------------------------------------
# init-firewall.sh drops /run/devc-firewall-ok only after it verifies egress is
# actually restricted. A run that fails sets everything to DROP and drops
# /run/devc-firewall-failed instead. Neither marker means it never ran or
# something tore it down: the sandbox is not sandboxing.
if [ "${DEVCONTAINER:-}" = "true" ] && [ ! -e /run/devc-firewall-ok ]; then
    if [ "${DEVC_FIREWALL:-on}" = "off" ]; then
        # Asked for, via `devc --internet`. Still said every shell, because you
        # should never be unsure which kind of container you are typing into --
        # but not in red, or the real alarm below stops meaning anything.
        printf '\033[1;33m'
        printf 'Unfirewalled container: network access is unrestricted (devc --internet).\n'
        printf '\033[0m'
    elif [ -e /run/devc-firewall-failed ]; then
        printf '\033[1;31m'
        printf 'WARNING: the egress firewall failed to start, and blocked outbound traffic\n'
        printf 'rather than leave it open. Check the postStart logs, then run:\n'
        printf '  sudo /usr/local/bin/init-firewall.sh\n'
        printf '\033[0m'
    else
        printf '\033[1;31m'
        printf 'WARNING: the egress firewall is NOT active in this container.\n'
        printf 'Network access is unrestricted. Check the postStart logs, or run:\n'
        printf '  sudo /usr/local/bin/init-firewall.sh\n'
        printf '\033[0m'
    fi
fi

# --- local overrides -------------------------------------------------------
[ -f ~/.bashrc.local ] && . ~/.bashrc.local
