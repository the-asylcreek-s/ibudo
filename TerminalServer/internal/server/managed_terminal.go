package server

import "errors"

var errManagedTerminalUnavailable = errors.New("managed_terminal_unavailable")
var errManagedTerminalStale = errors.New("managed_terminal_stale")
var errManagedAttachmentRequired = errors.New("managed_attachment_required")
var errManagedLaunchOptions = errors.New("managed_attachment_cannot_launch")

// This identity belongs to a process generation, never to a viewer or its pane.
type managedTerminalReference struct {
	ConnectionID string `json:"connectionID"`
	Generation   string `json:"generation"`
}

func validateManagedAttachment(r request, owned *managedTerminalReference) error {
	if owned == nil && r.Managed == nil {
		return nil
	}
	if r.Managed == nil {
		return errManagedAttachmentRequired
	}
	if owned == nil || *owned != *r.Managed || r.Managed.ConnectionID == "" || r.Managed.Generation == "" {
		return errManagedTerminalStale
	}
	if r.Recreate || r.Command != nil || r.Environment != nil || r.CWD != "" {
		return errManagedLaunchOptions
	}
	return nil
}
