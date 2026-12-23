package remotecwd

import (
	"errors"
	"fmt"
	"strings"

	"ibudo-remote/fishshell"
)

func RenderSession(reporter string) ([]byte, error) {
	if !validReporterPath(reporter) {
		return nil, errors.New("invalid reporter path")
	}
	bashHook, _ := RenderScript(Bash, reporter)
	zshHook, _ := RenderScript(Zsh, reporter)
	activation := fmt.Sprintf(`
case $- in *x*) set +x; __ibudo_session_x=1 ;; *) __ibudo_session_x= ;; esac
case $- in *a*) set +a; __ibudo_session_a=1 ;; *) __ibudo_session_a= ;; esac
typeset +x IBUDO_REMOTE_CWD_CHANNEL __ibudo_session_x __ibudo_session_a 2>/dev/null
IBUDO_REMOTE_CWD_CHANNEL=$(env -i HOME="$HOME" PATH=/usr/bin:/bin %s internal-cwd-claim "$IBUDO_SESSION_LOCATOR" "$IBUDO_SESSION_DEADLINE" 2>/dev/null) || IBUDO_REMOTE_CWD_CHANNEL=
unset IBUDO_SESSION_LOCATOR IBUDO_SESSION_DEADLINE
`, shellQuote(reporter))
	finish := `
unset IBUDO_REMOTE_CWD_CHANNEL
if [ -n "$__ibudo_session_a" ]; then set -a; fi
unset __ibudo_session_a
if [ -n "$__ibudo_session_x" ]; then unset __ibudo_session_x; set -x; else unset __ibudo_session_x; fi
`
	bash := `
[ ! -r /etc/profile ] || . /etc/profile
for __ibudo_profile in "$HOME/.bash_profile" "$HOME/.bash_login" "$HOME/.profile"; do
 if [ -r "$__ibudo_profile" ]; then . "$__ibudo_profile"; break; fi
done
unset __ibudo_profile
` + activation + string(bashHook) + finish
	bashenv := `
case $- in *a*) set +a; __ibudo_startup_a=1 ;; *) __ibudo_startup_a= ;; esac
set +o posix
if [ "$IBUDO_SESSION_INHERIT_ERREXIT" != 1 ]; then shopt -u inherit_errexit; fi
if [ "$IBUDO_SESSION_ENV_SET" = x ]; then ENV=$IBUDO_SESSION_USER_ENV; export ENV; else unset ENV; fi
[ "$IBUDO_SESSION_HISTFILE_SET" = x ] || HISTFILE="$HOME/.bash_history"
[ "$IBUDO_SESSION_MAILCHECK_SET" = x ] || MAILCHECK=60
unset IBUDO_SESSION_DIRECTORY IBUDO_SESSION_INHERIT_ERREXIT IBUDO_SESSION_ENV_SET IBUDO_SESSION_USER_ENV IBUDO_SESSION_HISTFILE_SET IBUDO_SESSION_MAILCHECK_SET
if [ -n "$__ibudo_startup_a" ]; then unset __ibudo_startup_a; set -a; else unset __ibudo_startup_a; fi
` + bash
	zshenv := `
if [ "$IBUDO_SESSION_ZDOTDIR_SET" = 1 ]; then ZDOTDIR=$IBUDO_SESSION_USER_ZDOTDIR; else unset ZDOTDIR; fi
[ ! -r "${ZDOTDIR-$HOME}/.zshenv" ] || . "${ZDOTDIR-$HOME}/.zshenv"
IBUDO_SESSION_ZDOTDIR_SET=${ZDOTDIR+1}
IBUDO_SESSION_USER_ZDOTDIR=${ZDOTDIR-}
ZDOTDIR=$IBUDO_SESSION_DIRECTORY
`
	zshStage := func(name string, final bool) string {
		body := `if [ "$IBUDO_SESSION_ZDOTDIR_SET" = 1 ]; then ZDOTDIR=$IBUDO_SESSION_USER_ZDOTDIR; else unset ZDOTDIR; fi
[ ! -r "${ZDOTDIR-$HOME}/` + name + `" ] || . "${ZDOTDIR-$HOME}/` + name + `"
`
		if final {
			return body + `unset IBUDO_SESSION_ZDOTDIR_SET IBUDO_SESSION_USER_ZDOTDIR IBUDO_SESSION_DIRECTORY
` + activation + string(zshHook) + finish
		}
		return body + `IBUDO_SESSION_ZDOTDIR_SET=${ZDOTDIR+1}
IBUDO_SESSION_USER_ZDOTDIR=${ZDOTDIR-}
ZDOTDIR=$IBUDO_SESSION_DIRECTORY
`
	}
	var script strings.Builder
	script.WriteString(`IBUDO_SESSION_BOOTSTRAP_VERSION=3
set -f
unset IBUDO_REMOTE_CWD_CHANNEL
`)
	// Registers this process, the pane's session leader, before any shell takes over. Never blocks the prompt.
	fmt.Fprintf(&script, "[ -x %[1]s ] && ( env -i HOME=\"$HOME\" PATH=/usr/bin:/bin %[1]s internal-shell-anchor \"${1-}\" \"${2-}\" \"$$\" </dev/null >/dev/null 2>&1 & )\n", shellQuote(reporter))
	script.WriteString(`case ${SHELL-} in */bash) kind=bash ;; */zsh) kind=zsh ;; */fish) exec "$SHELL" -l -C ` + shellQuote(fishshell.Init) + ` ;; *) exec "${SHELL:-/bin/sh}" -l ;; esac
session_now=$(date +%s) || exec "$SHELL" -l
session_deadline=${2-$((session_now + 30))}
case $session_deadline in ''|*[!0-9]*) exec "$SHELL" -l ;; esac
if [ "${#session_deadline}" -gt 10 ] || [ "$session_deadline" -le "$session_now" ]; then exec "$SHELL" -l; fi
if [ "$session_deadline" -gt "$((session_now + 30))" ]; then session_deadline=$((session_now + 30)); fi
session_umask=$(umask)
umask 077
integration="$HOME/.ibudo/shell-integration"
[ -d "$integration" ] && [ ! -L "$integration" ] || { umask "$session_umask"; exec "$SHELL" -l; }
uid=$(id -u) || { umask "$session_umask"; exec "$SHELL" -l; }
[ "$(find "$integration" -prune -type d -user "$uid" -perm 0700 -exec printf x \;)" = x ] || { umask "$session_umask"; exec "$SHELL" -l; }
session=$(mktemp -d "$integration/.session-XXXXXXXX") || { umask "$session_umask"; exec "$SHELL" -l; }
trap 'rm -rf "$session"' 0
trap 'exit 129' 1
trap 'exit 130' 2
trap 'exit 143' 15
`)
	for _, file := range []struct{ name, body string }{{"bashrc", bash}, {"bashenv", bashenv}, {".zshenv", zshenv}, {".zprofile", zshStage(".zprofile", false)}, {".zshrc", zshStage(".zshrc", false)}, {".zlogin", zshStage(".zlogin", true)}} {
		fmt.Fprintf(&script, "cat > \"$session/%s\" <<'IBUDO_SESSION_STARTUP' || { rm -rf \"$session\"; umask \"$session_umask\"; exec \"$SHELL\" -l; }\n%s\nIBUDO_SESSION_STARTUP\n", file.name, file.body)
	}
	script.WriteString(`umask "$session_umask"
IBUDO_SESSION_LOCATOR=$1
IBUDO_SESSION_DEADLINE=$session_deadline
export IBUDO_SESSION_LOCATOR IBUDO_SESSION_DEADLINE
if [ "$kind" = bash ]; then
 modern_bash=
 if command -v printenv >/dev/null 2>&1 && ! printenv POSIXLY_CORRECT >/dev/null 2>&1; then
  case :$(printenv SHELLOPTS 2>/dev/null): in
   *:posix:*) ;;
   *) case "$(LC_ALL=C "$SHELL" --version 2>/dev/null)" in 'GNU bash, version 5.'*) modern_bash=1 ;; esac ;;
  esac
 fi
 if [ "$modern_bash" = 1 ]; then
  IBUDO_SESSION_DIRECTORY=$session
  IBUDO_SESSION_ENV_SET=${ENV+x}
  IBUDO_SESSION_USER_ENV=${ENV-}
  IBUDO_SESSION_HISTFILE_SET=${HISTFILE+x}
  IBUDO_SESSION_MAILCHECK_SET=${MAILCHECK+x}
  case :$(printenv BASHOPTS 2>/dev/null): in *:inherit_errexit:*) IBUDO_SESSION_INHERIT_ERREXIT=1 ;; *) IBUDO_SESSION_INHERIT_ERREXIT=0 ;; esac
  export IBUDO_SESSION_DIRECTORY IBUDO_SESSION_ENV_SET IBUDO_SESSION_USER_ENV IBUDO_SESSION_HISTFILE_SET IBUDO_SESSION_MAILCHECK_SET IBUDO_SESSION_INHERIT_ERREXIT
  ENV='${IBUDO_SESSION_DIRECTORY}/bashenv' "$SHELL" --login --noprofile --posix -i
 else
  "$SHELL" --noprofile --rcfile "$session/bashrc" -i
 fi
else
 IBUDO_SESSION_ZDOTDIR_SET=${ZDOTDIR+1}
 IBUDO_SESSION_USER_ZDOTDIR=${ZDOTDIR-}
 IBUDO_SESSION_DIRECTORY=$session
 ZDOTDIR=$session
 export IBUDO_SESSION_ZDOTDIR_SET IBUDO_SESSION_USER_ZDOTDIR IBUDO_SESSION_DIRECTORY ZDOTDIR
 "$SHELL" -l -i
fi
exit $?
`)
	return []byte(script.String()), nil
}
