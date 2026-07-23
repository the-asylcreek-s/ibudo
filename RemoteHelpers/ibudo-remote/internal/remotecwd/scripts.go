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
if [ -n "${IBUDO_REMOTE_CWD_CHANNEL-}" ]; then
  case $- in
    *a*) set +a; __ibudo_remote_cwd_activation_allexport=1 ;;
    *) __ibudo_remote_cwd_activation_allexport= ;;
  esac
  typeset +x __ibudo_remote_cwd_activation_allexport __ibudo_remote_cwd_report_allexport __ibudo_remote_cwd_channel __ibudo_remote_cwd_reporter __ibudo_remote_cwd_instance __ibudo_remote_cwd_next_sequence __ibudo_remote_cwd_receipt_sequence __ibudo_remote_cwd_last __ibudo_remote_cwd_sequence __ibudo_remote_cwd_status 2>/dev/null
  __ibudo_remote_cwd_channel=$IBUDO_REMOTE_CWD_CHANNEL
  unset IBUDO_REMOTE_CWD_CHANNEL
  __ibudo_remote_cwd_reporter=%s
  if [ -x "$__ibudo_remote_cwd_reporter" ]; then
  __ibudo_remote_cwd_instance="ibudo-$$-${RANDOM-0}-${RANDOM-0}"
  __ibudo_remote_cwd_next_sequence=0
  __ibudo_remote_cwd_receipt_sequence=0
  __ibudo_remote_cwd_last=
  __ibudo_remote_cwd_report() {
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
      unset __ibudo_remote_cwd_status
    fi
    unset __ibudo_remote_cwd_sequence
    if [ -n "$__ibudo_remote_cwd_report_allexport" ]; then
      set -a
    fi
    unset __ibudo_remote_cwd_report_allexport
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
	return []byte(common + composition), nil
}

func validReporterPath(path string) bool {
	return len(path) > 0 && len(path) <= 4096 && strings.HasPrefix(path, "/") && !strings.ContainsAny(path, "\x00\n\r") && reporterNamePattern.MatchString(filepath.Base(path))
}

func shellQuote(value string) string { return "'" + strings.ReplaceAll(value, "'", "'\"'\"'") + "'" }
