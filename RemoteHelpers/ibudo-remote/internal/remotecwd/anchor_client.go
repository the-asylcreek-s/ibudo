package remotecwd

import (
	"errors"
	"time"
)

const anchorHandshakeWait = 2 * time.Second

var errAnchorUnavailable = errors.New("shell anchor unavailable")

// RegisterAnchor claims the pane's channel, waiting until deadline for the helper to configure it,
// and registers pid, the pane's session leader, as its shell anchor.
func RegisterAnchor(home, locator string, pid int, deadline time.Time) error {
	if pid <= 0 {
		return errAnchorUnavailable
	}
	encoded, err := ClaimWithWait(home, locator, time.Until(deadline))
	if err != nil {
		return errAnchorUnavailable
	}
	channel, err := ParseChannel(encoded)
	if err != nil {
		return errAnchorUnavailable
	}
	connection, err := dialAuthenticated(home, channel, time.Now().Add(anchorHandshakeWait))
	if err != nil {
		return errAnchorUnavailable
	}
	defer connection.Close()
	submission := reporterSubmission{
		ClientProof: channel.AnchorProof(connection.clientChallenge, connection.serverChallenge, pid),
		Anchor:      &anchorSubmission{PID: pid},
	}
	if writeWire(connection, submission) != nil {
		return errAnchorUnavailable
	}
	acknowledgement, err := connection.readAcknowledgement()
	if err != nil || !acknowledgement.AnchorRegistered {
		return errAnchorUnavailable
	}
	return nil
}
