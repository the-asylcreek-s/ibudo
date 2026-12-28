# Loaded through $ENV by a login Bash the terminal server started with --posix.
[[ -n ${IBUDO_BASH_INJECT-} ]] || return 0
builtin unset IBUDO_BASH_INJECT

# Undo what POSIX mode changed at startup, but keep values the user exported.
builtin set +o posix
builtin shopt -u inherit_errexit 2>/dev/null
if [[ -n ${IBUDO_BASH_ENV+x} ]]; then
    builtin export ENV=$IBUDO_BASH_ENV
    builtin unset IBUDO_BASH_ENV
else
    builtin unset ENV
fi
[[ $(builtin declare -p HISTFILE 2>/dev/null) =~ ^declare\ -[a-zA-Z]*x ]] || HISTFILE=$HOME/.bash_history
[[ $(builtin declare -p MAILCHECK 2>/dev/null) =~ ^declare\ -[a-zA-Z]*x ]] || MAILCHECK=60

# The prompt hook mirrors the one for SSH in RemoteHelpers/ibudo-remote/internal/remotecwd/scripts.go.
# It runs the user's own prompt command ($1) first, so a prompt rebuilt there is still marked.
# $2 is the exit status of the command, taken before that text can replace it.
_ibudo_prompt() {
    # "!" keeps a failure in the user's text from ending a set -e shell.
    ! builtin eval "$1"
    _ibudo_mark "${2-}"
}

# Its own function, so a DEBUG trap set by the user's text fires once for the call and not for each line.
_ibudo_mark() {
    local -
    set +a +x
    case $PS1 in *'\[\e]133;B\a\]') ;; *) PS1='\[\e]133;P;k=i\a\]'$PS1'\[\e]133;B\a\]' ;; esac
    # redraw=1 undoes redraw=last below for the command: fish started from here redraws its whole prompt.
    case ${PS0-} in *'\e]133;C\a'*) ;; *) PS0='\e]133;A;redraw=1\a\e]133;C\a'${PS0-} ;; esac
    # A nested shell that inherits the marked PS1 needs PS0 to end the prompt. Nothing there sets
    # redraw=last again, so redraw=1 would erase its upper prompt lines on a resize.
    [[ ${PS1@a} != *x* ]] || { PS0=${PS0/'\e]133;A;redraw=1\a'}; builtin export PS0; }
    # Reset the keyboard protocol a crashed program may have left on.
    builtin printf '\e[=0u'
    # A line that ran nothing repeats the last status; only one after a 133;C belongs to a command.
    [[ -z ${_ibudo_prompted-} ]] || builtin printf '\e]133;D%s\a' "${1:+;$1}"
    _ibudo_prompted=1
    builtin printf '\e]7;kitty-shell-cwd://%s%s\a' "$HOSTNAME" "${PWD//[[:cntrl:]]/}"
    # Bash redraws only the last line of a prompt after a resize.
    builtin printf '\e]133;A;cl=line;redraw=last\a'
}

# Wraps the last PROMPT_COMMAND entry in one call. Any command after the user's own would fire their
# DEBUG trap and restart command timers such as Starship's. It must stay a single simple command, so
# that DEBUG traps can skip it by comparing $BASH_COMMAND with $PROMPT_COMMAND; traps that do not still
# see it before each prompt, even when the user has no PROMPT_COMMAND. The user's text now runs
# in a function, so a bare declare in it is local. Nested shells that inherit an exported PROMPT_COMMAND
# have no _ibudo_run and fall back to eval. bash-preexec's own entries stay outside, because its DEBUG
# trap takes the next command for the user's.
_ibudo_install() {
    local status=$? anchor index=0 entry= tail=
    unset -f _ibudo_install
    # PS0 marks the start of a command and needs Bash 4.4.
    if [[ $- == *i* ]] && ((BASH_VERSINFO[0] * 100 + BASH_VERSINFO[1] >= 404)); then
        local -
        set +au
        _ibudo_run=_ibudo_prompt
        # Already wrapped when exported by the shell that started the terminal server.
        [[ ${PROMPT_COMMAND[*]} != *_ibudo_run* ]] || return "$status"
        for index in "${!PROMPT_COMMAND[@]}"; do
            entry=${PROMPT_COMMAND[index]}
            for anchor in '__bp_trap_string=' '__bp_interactive_mode'; do
                [[ $entry != *"$anchor"* ]] || { tail=$'\n'$anchor${entry#*"$anchor"}; entry=${entry%%"$anchor"*}; break 2; }
            done
            # Older versions run only the first entry.
            ((BASH_VERSINFO[0] * 100 + BASH_VERSINFO[1] >= 501)) || break
        done
        entry="\"\${_ibudo_run-eval}\" ${entry@Q} \"\${_ibudo_run+\$?}\"$tail"
        if [[ ${PROMPT_COMMAND@a} == *a* ]]; then PROMPT_COMMAND[index]=$entry; else PROMPT_COMMAND=$entry; fi
    fi
    return "$status"
}

# The files a login Bash reads by itself.
[[ ! -r /etc/profile ]] || builtin source /etc/profile
if [[ -r $HOME/.bash_profile ]]; then
    builtin source "$HOME/.bash_profile"
elif [[ -r $HOME/.bash_login ]]; then
    builtin source "$HOME/.bash_login"
elif [[ -r $HOME/.profile ]]; then
    builtin source "$HOME/.profile"
fi
# "&& :" keeps a failure handed on from the user's files exempt from set -e and ERR traps.
_ibudo_install && :
