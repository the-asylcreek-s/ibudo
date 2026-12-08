//go:build !ibudo_debug

package github

import "context"

func pauseAfterGitHubClose(context.Context) {}
