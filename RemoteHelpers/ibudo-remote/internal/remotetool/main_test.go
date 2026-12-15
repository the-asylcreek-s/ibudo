package remotetool

import (
	"context"
	"os"
	"testing"
	"time"

	"ibudo-remote/toolpath"
)

// TestMain keeps tests off the developer's login shell: the default resolver reads the PATH
// this test process already has instead of capturing one from `zsh -l -i` in the real home.
func TestMain(m *testing.M) {
	if os.Getenv(impostorEnvironment) != "" { // see impostor: a long-lived process with a chosen argv
		time.Sleep(time.Minute)
		os.Exit(0)
	}
	toolpath.Default = &toolpath.Resolver{Path: func(context.Context) (string, error) { return os.Getenv("PATH"), nil }}
	os.Exit(m.Run())
}
