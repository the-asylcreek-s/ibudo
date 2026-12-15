//go:build ibudo_test_path

package toolpath

import (
	"context"
	"os"
)

// Test helper binaries are built with this tag so they resolve tools on their own PATH
// instead of running the developer's login shell. Shipped binaries never set it.
func init() {
	Default.Path = func(context.Context) (string, error) { return os.Getenv("PATH"), nil }
}
