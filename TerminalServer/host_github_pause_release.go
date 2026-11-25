//go:build !ibudo_debug

package main

import "context"

func pauseAfterGitHubClose(context.Context) {}
