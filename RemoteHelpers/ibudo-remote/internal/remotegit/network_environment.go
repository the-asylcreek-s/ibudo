package remotegit

import (
	"context"
	"log"
	"strings"
)

// networkCommand reports whether git talks to a remote and so may need the
// credentials of the owner's repository shell (for example a direnv token).
func networkCommand(arguments []string) bool {
	if len(arguments) > 0 && arguments[0] == "--literal-pathspecs" {
		arguments = arguments[1:]
	}
	if len(arguments) == 0 {
		return false
	}
	switch arguments[0] {
	case "fetch":
		// `fetch . <ref>:<ref>` moves a local branch within this repository.
		for _, argument := range arguments[1:] {
			if !strings.HasPrefix(argument, "-") {
				return argument != "."
			}
		}
		return true
	case "pull", "push":
		return true
	case "ls-remote":
		// --get-url only prints the configured URL.
		for _, argument := range arguments {
			if argument == "--" {
				break
			}
			if argument == "--get-url" {
				return false
			}
		}
		return true
	}
	return false
}

// networkSnapshot returns the owner's repository environment for a network
// command, or nil when the caller should use the plain server environment.
// The error is non-nil only when ctx ended.
func (service *Service) networkSnapshot(ctx context.Context, root string, request Request) (map[string]string, error) {
	if request.Snapshot != nil || service.NetworkEnvironment == nil || !networkCommand(request.Arguments) {
		return nil, nil
	}
	snapshot, err := service.NetworkEnvironment(ctx, root)
	if ctx.Err() != nil {
		return nil, ctx.Err()
	}
	if err != nil {
		// The error carries a fixed code only, never environment values.
		log.Printf("git network environment unavailable: %v", err)
		return nil, nil
	}
	if len(snapshot) == 0 {
		return nil, nil
	}
	return snapshot, nil
}
