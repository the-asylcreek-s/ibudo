package foreground

import (
	"os"
	"path/filepath"
	"strings"
	"unicode"
	"unicode/utf8"

	"ibudo-remote/procinfo"
)

const maximumCWDBytes = 4096

// CWDKernel is what the kernel fallback reads. Tests replace the readers.
type CWDKernel struct {
	Read       func(pid int) (procinfo.Info, error)
	Cwd        func(pid int) (string, error)
	Executable func(pid int) (string, error)
	IsDir      func(path string) bool
	EUID       int
}

// SystemCWDKernel reads this machine's kernel.
func SystemCWDKernel() CWDKernel {
	return CWDKernel{
		Read: procinfo.Read, Cwd: procinfo.Cwd, Executable: procinfo.Executable,
		IsDir: func(path string) bool { info, err := os.Stat(path); return err == nil && info.IsDir() },
		EUID:  os.Geteuid(),
	}
}

var shellNames = map[string]bool{
	"sh": true, "bash": true, "zsh": true, "fish": true, "nu": true, "dash": true, "ksh": true,
	"mksh": true, "tcsh": true, "csh": true, "elvish": true, "xonsh": true, "pwsh": true,
}

func shellLike(executable string) bool {
	return shellNames[strings.TrimPrefix(filepath.Base(executable), "-")]
}

// KernelCWD decides the working directory the kernel says is in effect for a pane whose
// foreground group is led by leader. paneShell is the pane's own shell, and reports says it
// already tells the server its directory (an OSC 7 was seen locally, an authenticated report
// exists over SSH).
//
// The result is "" when no fallback applies: the reporting shell is in front, tmux or nvim is
// (they carry their own directory), or the directory cannot be trusted.
func (k CWDKernel) KernelCWD(leader procinfo.Info, paneShell int, reports bool) string {
	executable, _ := k.Executable(leader.PID)
	switch filepath.Base(executable) {
	case "tmux", "nvim":
		return ""
	}
	shell := paneShell
	if shellLike(executable) && leader.UID == k.EUID && leader.EUID == k.EUID {
		shell = leader.PID
	}
	if shell == paneShell && reports {
		return ""
	}
	before, err := k.Read(shell)
	if err != nil {
		return ""
	}
	path, err := k.Cwd(shell)
	if err != nil {
		return ""
	}
	// The process may have exited and its pid been reused while the directory was read.
	if after, err := k.Read(shell); err != nil || after.Start != before.Start {
		return ""
	}
	if !ValidCWD(path) || !k.IsDir(path) {
		return ""
	}
	return path
}

// ValidCWD reports whether path is a directory the kernel fallback may name: absolute, valid
// UTF-8, free of control characters and at most 4096 bytes. It does not touch the filesystem.
func ValidCWD(path string) bool {
	return filepath.IsAbs(path) && len(path) <= maximumCWDBytes && utf8.ValidString(path) &&
		!strings.ContainsFunc(path, unicode.IsControl)
}
