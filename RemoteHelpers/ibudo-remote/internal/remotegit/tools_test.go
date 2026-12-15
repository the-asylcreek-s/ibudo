package remotegit

import (
	"context"
	"os"
	"strings"

	"ibudo-remote/toolpath"
)

// toolsOn resolves tools from the given directories, then the test process PATH.
// Tests use it instead of the login shell, which depends on the machine's dotfiles.
func toolsOn(directories ...string) *toolpath.Resolver {
	list := strings.Join(append(directories, os.Getenv("PATH")), string(os.PathListSeparator))
	return &toolpath.Resolver{Path: func(context.Context) (string, error) { return list, nil }}
}

func newTestService() *Service {
	service := New()
	service.Tools = toolsOn()
	return service
}
