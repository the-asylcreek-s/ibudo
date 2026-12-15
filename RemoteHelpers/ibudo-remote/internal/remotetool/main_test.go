package remotetool

import (
	"context"
	"os"
	"testing"

	"ibudo-remote/toolpath"
)

// TestMain keeps tests off the developer's login shell: the default resolver reads the PATH
// this test process already has instead of capturing one from `zsh -l -i` in the real home.
func TestMain(m *testing.M) {
	toolpath.Default = &toolpath.Resolver{Path: func(context.Context) (string, error) { return os.Getenv("PATH"), nil }}
	os.Exit(m.Run())
}
