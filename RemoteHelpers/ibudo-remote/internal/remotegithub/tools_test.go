package remotegithub

import (
	"context"
	"os"
	"strings"

	"ibudo-remote/toolpath"
)

// processTools resolves tools from the given directories, then the test process PATH,
// so tests never depend on the machine's login shell.
func processTools(directories ...string) *toolpath.Resolver {
	list := strings.Join(append(directories, os.Getenv("PATH")), string(os.PathListSeparator))
	return &toolpath.Resolver{Path: func(context.Context) (string, error) { return list, nil }}
}
