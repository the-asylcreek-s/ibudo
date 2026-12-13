package sshclient

import "errors"

// ErrRequestBudget guarantees this request was not written to the transport.
// Callers may replace the transport and retry only this admission failure.
var ErrRequestBudget = errors.New("helper request history exhausted")

// Retire rejects new requests while allowing accepted requests to finish.
func (c *Client) Retire() {
	c.mu.Lock()
	c.retiring = true
	c.notifySlotLocked()
	drained := len(c.pending) == 0 && len(c.incoming) == 0
	c.mu.Unlock()
	if drained {
		c.Close()
	}
}

func (c *Client) closeIfDrained() {
	c.mu.Lock()
	drained := c.retiring && len(c.pending) == 0 && len(c.incoming) == 0
	c.mu.Unlock()
	if drained {
		c.Close()
	}
}
