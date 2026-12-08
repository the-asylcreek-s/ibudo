package server

import (
	"encoding/json"
	"errors"
	"time"

	"ibudo-terminal-server/internal/hostapi"
)

// Resolve accepted work from the durable connection ledger even after its
// transport receipt expires. Never submit a replacement connection.
func closePendingSSHReset(path string, intent managedResetIntent) error {
	hello, err := resetHostCall(path, nil, "server.info", struct{}{})
	if err != nil {
		return err
	}
	if hello.Identity.ServerID != intent.ServerID {
		return nil
	}
	deadline := time.Now().Add(5 * time.Second)
	for {
		reply, readErr := resetHostCall(path, &hello.Identity, "ssh.connections.operation", struct {
			OperationID string `json:"operationID"`
		}{intent.OperationID})
		if readErr == nil {
			var snapshot sshConnectionSnapshot
			if json.Unmarshal(reply.Result, &snapshot) != nil || snapshot.Resource.OperationID != intent.OperationID || snapshot.Resource.Owner != (hostapi.Identity{ServerID: intent.ServerID, Epoch: intent.Epoch}) {
				return errors.New("reset operation mismatch")
			}
			resource := snapshot.Resource
			if err = closeManagedReset(path, managedResetIntent{Kind: "managedSSH", PaneID: intent.PaneID, ServerID: intent.ServerID, Epoch: intent.Epoch, ConnectionID: resource.ConnectionID, Generation: resource.Generation, TerminalID: resource.TerminalID}); err != nil {
				return err
			}
			if hello.Identity.Epoch == intent.Epoch {
				_, _ = resetHostCall(path, &hello.Identity, "ssh.exchange.release", sshExchangeRequest{ID: intent.OperationID})
			}
			return nil
		}
		if reply.Error == nil || reply.Error.Code != "missing_connection" {
			return readErr
		}
		reply, err = resetHostCall(path, &hello.Identity, "ssh.exchange.status", sshExchangeRequest{ID: intent.OperationID})
		if err != nil {
			if reply.Error == nil || reply.Error.Code != "missing_operation" {
				return err
			}
			// Recheck the durable ledger after observing no receipt. A connect may
			// have published its resource between the first lookup and expiry.
			recheck, lookupErr := resetHostCall(path, &hello.Identity, "ssh.connections.operation", struct {
				OperationID string `json:"operationID"`
			}{intent.OperationID})
			if lookupErr != nil {
				if recheck.Error != nil && recheck.Error.Code == "missing_connection" {
					return nil
				}
				return lookupErr
			}
			if time.Now().After(deadline) {
				return errors.New("reset pending connection unconfirmed")
			}
			continue
		}
		if hello.Identity.Epoch != intent.Epoch {
			return errors.New("reset pending epoch mismatch")
		}
		var receipt sshExchangeReceipt
		if json.Unmarshal(reply.Result, &receipt) != nil || receipt.ID != intent.OperationID {
			return errors.New("invalid reset receipt")
		}
		switch receipt.State {
		case "staging":
			// Release rejects running operations atomically, so racing submit cannot
			// turn an acknowledged staging cleanup into an orphaned connection.
			_, err = resetHostCall(path, &hello.Identity, "ssh.exchange.release", sshExchangeRequest{ID: intent.OperationID})
			return err
		case "completed":
			if receipt.Error == "" {
				if time.Now().After(deadline) {
					return errors.New("reset accepted operation missing resource")
				}
				continue
			}
			_, err = resetHostCall(path, &hello.Identity, "ssh.exchange.release", sshExchangeRequest{ID: intent.OperationID})
			return err
		case "running":
			if time.Now().After(deadline) {
				return errors.New("reset pending connection unconfirmed")
			}
			time.Sleep(10 * time.Millisecond)
		default:
			return errors.New("invalid reset receipt state")
		}
	}
}
