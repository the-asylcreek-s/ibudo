package remotecwd

import (
	"errors"
	"fmt"
	"path/filepath"
	"regexp"
	"strings"
)

var reporterNamePattern = regexp.MustCompile(`^ibudo-remote-[0-9a-f]{64}$`)

func RenderScript(shell Shell, reporterPath string) ([]byte, error) {
	if !validReporterPath(reporterPath) {
		return nil, errors.New("invalid reporter path")
	}
	quoted := shellQuote(reporterPath)
	common := fmt.Sprintf(`
case $- in *x*) set +x; __ibudo_remote_cwd_activation_xtrace=1 ;; *) __ibudo_remote_cwd_activation_xtrace= ;; esac
if [ -n "${IBUDO_REMOTE_CWD_CHANNEL-}" ]; then
  case $- in
    *a*) set +a; __ibudo_remote_cwd_activation_allexport=1 ;;
    *) __ibudo_remote_cwd_activation_allexport= ;;
  esac
  typeset +x __ibudo_remote_cwd_activation_allexport __ibudo_remote_cwd_report_allexport __ibudo_remote_cwd_channel __ibudo_remote_cwd_reporter __ibudo_remote_cwd_instance __ibudo_remote_cwd_next_sequence __ibudo_remote_cwd_receipt_sequence __ibudo_remote_cwd_last __ibudo_remote_cwd_sequence __ibudo_remote_cwd_status __ibudo_remote_cwd_starting __ibudo_remote_cwd_retry_pid __ibudo_remote_cwd_retry_attempt __ibudo_remote_cwd_retry_monitor 2>/dev/null
  __ibudo_remote_cwd_channel=$IBUDO_REMOTE_CWD_CHANNEL
  unset IBUDO_REMOTE_CWD_CHANNEL
  __ibudo_remote_cwd_reporter=%s
  if [ -x "$__ibudo_remote_cwd_reporter" ]; then
  IBUDO_REMOTE_TOOL_HELPER=$__ibudo_remote_cwd_reporter
  IBUDO_REMOTE_TOOL_CHANNEL=$(printf '%%s' "$__ibudo_remote_cwd_channel" | "$__ibudo_remote_cwd_reporter" internal-tool-channel 2>/dev/null) || IBUDO_REMOTE_TOOL_CHANNEL=
  export IBUDO_REMOTE_TOOL_HELPER IBUDO_REMOTE_TOOL_CHANNEL
  "$IBUDO_REMOTE_TOOL_HELPER" internal-publish-tool-route "$(tty 2>/dev/null)" "$$" >/dev/null 2>&1 || :
  __ibudo_remote_cwd_instance="ibudo-$$-${RANDOM-0}-${RANDOM-0}"
  __ibudo_remote_cwd_next_sequence=0
  __ibudo_remote_cwd_receipt_sequence=0
  __ibudo_remote_cwd_last=
  __ibudo_remote_cwd_starting=1
  __ibudo_remote_cwd_stop_retry() {
    if [ -n "${__ibudo_remote_cwd_retry_pid-}" ]; then
      kill "$__ibudo_remote_cwd_retry_pid" >/dev/null 2>&1 || :
      wait "$__ibudo_remote_cwd_retry_pid" >/dev/null 2>&1 || :
      unset __ibudo_remote_cwd_retry_pid
      __ibudo_remote_cwd_instance="ibudo-$$-${RANDOM-0}-${RANDOM-0}"
      __ibudo_remote_cwd_next_sequence=0
      __ibudo_remote_cwd_receipt_sequence=0
      __ibudo_remote_cwd_last=
    fi
  }
  __ibudo_remote_cwd_start_retry() {
    [ -z "${__ibudo_remote_cwd_retry_pid-}" ] || return
    case $- in
      *m*) set +m; __ibudo_remote_cwd_retry_monitor=1 ;;
      *) __ibudo_remote_cwd_retry_monitor= ;;
    esac
    {
      (
        unset __ibudo_remote_cwd_retry_pid
        __ibudo_remote_cwd_retry_attempt=0
        while [ "$__ibudo_remote_cwd_retry_attempt" -lt 180 ]; do
          sleep 0.1 2>/dev/null || exit
          if __ibudo_remote_cwd_report __ibudo_retry; then
            exit
          fi
          __ibudo_remote_cwd_retry_attempt=$((__ibudo_remote_cwd_retry_attempt + 1))
        done
      ) >/dev/null 2>&1 &
      __ibudo_remote_cwd_retry_pid=$!
      disown "$__ibudo_remote_cwd_retry_pid" >/dev/null 2>&1 || :
    } >/dev/null 2>&1
    if [ -n "$__ibudo_remote_cwd_retry_monitor" ]; then
      set -m
    fi
    unset __ibudo_remote_cwd_retry_monitor
  }
  __ibudo_remote_cwd_report() {
    case $- in *x*) set +x; __ibudo_remote_cwd_report_xtrace=1 ;; *) __ibudo_remote_cwd_report_xtrace= ;; esac
    if [ "${1-}" != "__ibudo_retry" ]; then
      __ibudo_remote_cwd_stop_retry
    fi
    unset __ibudo_remote_cwd_status
    case $- in
      *a*) set +a; __ibudo_remote_cwd_report_allexport=1 ;;
      *) __ibudo_remote_cwd_report_allexport= ;;
    esac
    if [ "$PWD" = "$__ibudo_remote_cwd_last" ]; then
      __ibudo_remote_cwd_sequence=$__ibudo_remote_cwd_receipt_sequence
    else
      __ibudo_remote_cwd_sequence=$__ibudo_remote_cwd_next_sequence
    fi
    if { printf '%%s\0%%s\0%%s\0%%s\0%%s\0' "$__ibudo_remote_cwd_channel" %s "$__ibudo_remote_cwd_instance" "$__ibudo_remote_cwd_sequence" "$PWD"; } | env -i HOME="$HOME" PATH=/usr/bin:/bin "$__ibudo_remote_cwd_reporter" internal-cwd-report >/dev/null 2>&1; then
      if [ "$PWD" != "$__ibudo_remote_cwd_last" ]; then
        __ibudo_remote_cwd_last=$PWD
        __ibudo_remote_cwd_receipt_sequence=$__ibudo_remote_cwd_next_sequence
        __ibudo_remote_cwd_next_sequence=$((__ibudo_remote_cwd_next_sequence + 1))
      fi
      if [ "${1-}" != "__ibudo_retry" ]; then
        __ibudo_remote_cwd_starting=
      fi
    else
      __ibudo_remote_cwd_status=$?
      if [ "$__ibudo_remote_cwd_status" -eq 3 ]; then
        __ibudo_remote_cwd_next_sequence=$((__ibudo_remote_cwd_next_sequence + 1))
        __ibudo_remote_cwd_last=
      elif [ "$__ibudo_remote_cwd_status" -eq 4 ]; then
        __ibudo_remote_cwd_instance="ibudo-$$-${RANDOM-0}-${RANDOM-0}"
        __ibudo_remote_cwd_next_sequence=0
        __ibudo_remote_cwd_receipt_sequence=0
        __ibudo_remote_cwd_last=
      fi
    fi
    unset __ibudo_remote_cwd_sequence
    if [ -n "$__ibudo_remote_cwd_report_allexport" ]; then
      set -a
    fi
    unset __ibudo_remote_cwd_report_allexport
    if [ -n "${__ibudo_remote_cwd_status-}" ]; then
      if [ "${1-}" = "__ibudo_retry" ]; then
        if [ -n "$__ibudo_remote_cwd_report_xtrace" ]; then unset __ibudo_remote_cwd_report_xtrace; set -x; fi
        return "$__ibudo_remote_cwd_status"
      fi
      unset __ibudo_remote_cwd_status
      if [ -n "$__ibudo_remote_cwd_starting" ]; then
        __ibudo_remote_cwd_start_retry
      fi
    fi
    if [ -n "$__ibudo_remote_cwd_report_xtrace" ]; then unset __ibudo_remote_cwd_report_xtrace; set -x; else unset __ibudo_remote_cwd_report_xtrace; fi
    return 0
  }
`, quoted, shellQuote(string(shell)))
	var composition string
	switch shell {
	case Bash:
		composition = `  __ibudo_remote_cwd_report
  if declare -p PROMPT_COMMAND 2>/dev/null | grep -q '^declare -a'; then
    PROMPT_COMMAND=(__ibudo_remote_cwd_report "${PROMPT_COMMAND[@]}")
  else
    PROMPT_COMMAND="__ibudo_remote_cwd_report${PROMPT_COMMAND:+;$PROMPT_COMMAND}"
  fi
  fi
  if [ -n "$__ibudo_remote_cwd_activation_allexport" ]; then
    set -a
  fi
  unset __ibudo_remote_cwd_activation_allexport
fi
`
	case Zsh:
		composition = `  __ibudo_remote_cwd_report
  precmd_functions=(__ibudo_remote_cwd_report "${precmd_functions[@]}")
  fi
  if [ -n "$__ibudo_remote_cwd_activation_allexport" ]; then
    set -a
  fi
  unset __ibudo_remote_cwd_activation_allexport
fi
`
	default:
		return nil, errors.New("unsupported shell")
	}
	return []byte(common + composition + `
if [ -n "$__ibudo_remote_cwd_activation_xtrace" ]; then unset __ibudo_remote_cwd_activation_xtrace; set -x; else unset __ibudo_remote_cwd_activation_xtrace; fi
`), nil
}

func validReporterPath(path string) bool {
	return len(path) > 0 && len(path) <= 4096 && strings.HasPrefix(path, "/") && !strings.ContainsAny(path, "\x00\n\r") && reporterNamePattern.MatchString(filepath.Base(path))
}

func shellQuote(value string) string { return "'" + strings.ReplaceAll(value, "'", "'\"'\"'") + "'" }
