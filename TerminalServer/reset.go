package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"strings"
	"syscall"
	"time"
)

// Use the existing close protocol, including with a helper from an older build.
// No ensure/start occurs: an absent server has no surviving jobs to clean up.
func closeResetTerminals(path string, ids []string) error {
	for _, id := range ids {
		if id == "" || len(id) > 256 || strings.ContainsAny(id, "\x00\r\n") {
			return fmt.Errorf("invalid reset terminal ID")
		}
	}
	c, err := net.DialTimeout("unix", path, time.Second)
	if errors.Is(err, syscall.ENOENT) || errors.Is(err, syscall.ECONNREFUSED) {
		return nil
	}
	if err != nil {
		return err
	}
	defer c.Close()
	encoder, decoder := json.NewEncoder(c), json.NewDecoder(c)
	c.SetDeadline(time.Now().Add(2 * time.Second))
	if err := encoder.Encode(request{Op: "hello"}); err != nil {
		return err
	}
	var hello event
	if err := decoder.Decode(&hello); err != nil {
		return err
	}
	if hello.Type != "hello" || hello.ProtocolVersion != protocolVersion {
		return errIncompatible
	}
	for _, id := range ids {
		c.SetDeadline(time.Now().Add(2 * time.Second))
		if err := encoder.Encode(request{Op: "terminate", TerminalID: id}); err != nil {
			return err
		}
		var reply event
		if err := decoder.Decode(&reply); err != nil {
			return err
		}
		if reply.TerminalID != id || (reply.Type != "terminated" && reply.Type != "missing") {
			return fmt.Errorf("reset close was not acknowledged for %s", id)
		}
	}
	return nil
}
