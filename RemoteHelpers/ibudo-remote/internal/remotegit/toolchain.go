package remotegit

import (
	"bytes"
	"context"
	"io"
	"os"
	"path/filepath"
	"runtime"
	"strings"

	"ibudo-remote/toolpath"
)

const (
	launcherGit          = "/usr/bin/git"
	defaultDeveloperLink = "/var/db/xcode_select_link"
)

// Where the /usr/bin/git launcher looks after DEVELOPER_DIR and the xcode-select link.
var defaultDeveloperDirs = []string{"/Applications/Xcode.app/Contents/Developer", "/Library/Developer/CommandLineTools"}

func (service *Service) tools() *toolpath.Resolver {
	if service.Tools != nil {
		return service.Tools
	}
	return toolpath.Default
}

// toolchainGit finds the Git that the /usr/bin/git launcher would run, without running
// the launcher (it forks xcodebuild, which the read sandbox forbids). Nothing is cached,
// so a newly installed toolchain or a changed xcode-select choice is seen at once.
func (service *Service) toolchainGit(env []string) (string, bool) {
	var directories []string
	for _, entry := range env {
		if value, ok := strings.CutPrefix(entry, "DEVELOPER_DIR="); ok {
			directories = append(directories, value)
		}
	}
	link := service.devLink
	if link == "" {
		link = defaultDeveloperLink
	}
	if target, err := os.Readlink(link); err == nil {
		directories = append(directories, target)
	}
	fallbacks := service.developerDirs
	if fallbacks == nil {
		fallbacks = defaultDeveloperDirs
	}
	for _, directory := range append(directories, fallbacks...) {
		if filepath.IsAbs(directory) {
			if git := filepath.Join(directory, "usr/bin/git"); executableFile(git) {
				return git, true
			}
		}
	}
	return "", false
}

func executableFile(path string) bool {
	info, err := os.Stat(path)
	return err == nil && info.Mode().IsRegular() && info.Mode()&0111 != 0
}

// gitBinary picks the one Git used for reads, mutations and network commands. The
// launcher is never returned on macOS; ok is false when no real Git is installed.
func (service *Service) gitBinary(ctx context.Context, env []string) (string, bool) {
	if service.Executable != "git" {
		return service.Executable, true
	}
	path, err := service.tools().Resolve(ctx, "git")
	if err != nil {
		return "", false
	}
	if runtime.GOOS == "darwin" && path == launcherGit {
		return service.toolchainGit(env)
	}
	return path, true
}

// sandboxable returns the real path of a thin or fat Mach-O binary. The read sandbox
// forbids forking, so scripts and launchers cannot run under it.
func sandboxable(path string) (string, bool) {
	real, err := filepath.EvalSymlinks(path)
	if err != nil {
		return "", false
	}
	file, err := os.Open(real)
	if err != nil {
		return "", false
	}
	defer file.Close()
	if info, err := file.Stat(); err != nil || !info.Mode().IsRegular() {
		return "", false
	}
	var magic [4]byte
	if _, err := io.ReadFull(file, magic[:]); err != nil {
		return "", false
	}
	for _, accepted := range [][]byte{
		{0xFE, 0xED, 0xFA, 0xCE}, {0xFE, 0xED, 0xFA, 0xCF}, {0xCE, 0xFA, 0xED, 0xFE}, {0xCF, 0xFA, 0xED, 0xFE},
		{0xCA, 0xFE, 0xBA, 0xBE}, {0xBE, 0xBA, 0xFE, 0xCA},
	} {
		if bytes.Equal(magic[:], accepted) {
			return real, true
		}
	}
	return "", false
}
