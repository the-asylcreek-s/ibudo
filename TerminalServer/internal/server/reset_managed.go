package server

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"net"
	"strings"
	"time"

	"ibudo-terminal-server/internal/hostapi"
)

const managedResetPrefix = "\nibudo-reset-v1:"

type managedResetIntent struct {
	Kind         string `json:"kind"`
	PaneID       string `json:"paneID"`
	ServerID     string `json:"serverID"`
	Epoch        string `json:"epoch"`
	ConnectionID string `json:"connectionID,omitempty"`
	TerminalID   string `json:"terminalID,omitempty"`
	Generation   string `json:"generation,omitempty"`
	OperationID  string `json:"operationID,omitempty"`
}

func decodeManagedReset(key string) (*managedResetIntent, error) {
	if !strings.HasPrefix(key, managedResetPrefix) {
		return nil, errors.New("invalid reset intent")
	}
	var intent managedResetIntent
	if len(key) > 4096 || hostapi.Decode([]byte(strings.TrimPrefix(key, managedResetPrefix)), &intent) != nil {
		return nil, errors.New("invalid reset intent")
	}
	switch intent.Kind {
	case "managedSSH":
		if !hostapi.ValidUUID(intent.ConnectionID) || !hostapi.ValidUUID(intent.Generation) || intent.TerminalID != "ssh-"+intent.ConnectionID || (intent.OperationID != "" && !hostapi.ValidUUID(intent.OperationID)) {
			return nil, errors.New("invalid reset intent")
		}
	case "pendingSSH":
		if !hostapi.ValidUUID(intent.OperationID) || intent.ConnectionID != "" || intent.Generation != "" || intent.TerminalID != "" {
			return nil, errors.New("invalid reset intent")
		}
	default:
		return nil, errors.New("invalid reset intent")
	}
	for _, value := range []string{intent.PaneID, intent.ServerID, intent.Epoch} {
		if value == "" || len(value) > 256 || strings.ContainsAny(value, "\x00\r\n") {
			return nil, errors.New("invalid reset intent")
		}
	}
	return &intent, nil
}

func (i managedResetIntent) matchesResource(r sshConnectionResource) bool {
	if r.Owner != (hostapi.Identity{ServerID: i.ServerID, Epoch: i.Epoch}) {
		return false
	}
	if i.Kind == "pendingSSH" {
		return r.OperationID == i.OperationID
	}
	return r.ConnectionID == i.ConnectionID && r.Generation == i.Generation && r.TerminalID == i.TerminalID
}

// At startup the restored ledger is the only source of accepted SSH work.
// There are no in-flight or staged exchanges until the owner starts serving.
func (s *server) closeStartupManagedReset(intent *managedResetIntent) bool {
	if intent.ServerID != s.host.identity.ServerID {
		return true
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	var snapshot *sshConnectionSnapshot
	if intent.Kind == "pendingSSH" {
		for _, candidate := range s.managedLedger {
			if candidate.Resource.OperationID == intent.OperationID {
				snapshot = candidate
				break
			}
		}
	} else if c := s.sshConnections[intent.ConnectionID]; c != nil {
		snapshot = c.snapshot
	}
	if snapshot == nil {
		return true
	}
	resource := snapshot.Resource
	if !intent.matchesResource(resource) {
		return false
	}
	if snapshot.Closed {
		return true
	}
	_, code := s.applySSHConnectionMethodLocked("ssh.close", managedTerminalReference{
		ConnectionID: resource.ConnectionID, Generation: resource.Generation,
	})
	return code == ""
}

func resetHostCall(path string, identity *hostapi.Identity, method string, payload any) (hostapi.Response, error) {
	var response hostapi.Response
	conn, err := net.DialTimeout("unix", path, time.Second)
	if err != nil {
		return response, err
	}
	defer conn.Close()
	conn.SetDeadline(time.Now().Add(2 * time.Second))
	id, err := hostapi.NewUUID()
	if err != nil {
		return response, err
	}
	data, err := json.Marshal(payload)
	if err != nil {
		return response, err
	}
	if err = json.NewEncoder(conn).Encode(request{Op: "service", Service: &hostapi.Request{Version: hostapi.Version, ID: id, Identity: identity, Method: method, Payload: data}}); err != nil {
		return response, err
	}
	var envelope struct {
		Type    string           `json:"type"`
		Service hostapi.Response `json:"service"`
	}
	if err = json.NewDecoder(io.LimitReader(conn, hostapi.EnvelopeLimit+1)).Decode(&envelope); err != nil {
		return response, err
	}
	response = envelope.Service
	if envelope.Type != "service" || response.Version != hostapi.Version || response.ID != id || response.Identity.ServerID == "" || response.Identity.Epoch == "" || (identity != nil && response.Identity != *identity) {
		return response, errors.New("invalid reset service reply")
	}
	if response.Error != nil {
		return response, errors.New("reset service request failed: " + response.Error.Code)
	}
	return response, nil
}
func closeManagedReset(path string, intent managedResetIntent) error {
	if intent.Kind == "pendingSSH" {
		return closePendingSSHReset(path, intent)
	}
	hello, err := resetHostCall(path, nil, "server.info", struct{}{})
	if err != nil {
		return err
	}
	// Another installation, or an owner with no record of the connection, holds
	// nothing to close. Failing here would block every later app launch.
	if hello.Identity.ServerID != intent.ServerID {
		return nil
	}
	ref := managedTerminalReference{ConnectionID: intent.ConnectionID, Generation: intent.Generation}
	read := func() (sshConnectionSnapshot, error) {
		reply, err := resetHostCall(path, &hello.Identity, "ssh.connections.read", ref)
		var snapshot sshConnectionSnapshot
		if err != nil {
			if reply.Error != nil && reply.Error.Code == "missing_connection" {
				return sshConnectionSnapshot{Closed: true}, nil
			}
			return snapshot, err
		}
		if json.Unmarshal(reply.Result, &snapshot) != nil || snapshot.Resource.Owner != (hostapi.Identity{ServerID: intent.ServerID, Epoch: intent.Epoch}) || snapshot.Resource.ConnectionID != intent.ConnectionID || snapshot.Resource.Generation != intent.Generation || snapshot.Resource.TerminalID != intent.TerminalID {
			return snapshot, errors.New("reset resource mismatch")
		}
		return snapshot, nil
	}
	snapshot, err := read()
	if err != nil {
		return err
	}
	if snapshot.Closed {
		return nil
	}
	// A retired run's ended record is closed too, so a restart can drop it.
	if hello.Identity.Epoch != intent.Epoch && snapshot.State != sshLost && snapshot.State != sshDisconnected && snapshot.State != sshFailed {
		return errors.New("reset epoch mismatch")
	}
	input, _ := json.Marshal(ref)
	digest := sha256.Sum256(input)
	reply, err := resetHostCall(path, &hello.Identity, "ssh.exchange.begin", sshExchangeRequest{Method: "ssh.close", Size: len(input), Digest: hex.EncodeToString(digest[:])})
	if err != nil {
		return err
	}
	var receipt sshExchangeReceipt
	if json.Unmarshal(reply.Result, &receipt) != nil || receipt.ID == "" {
		return errors.New("invalid reset receipt")
	}
	operationID := receipt.ID
	// Every exit frees the slot; the server refuses to release a running close.
	defer resetHostCall(path, &hello.Identity, "ssh.exchange.release", sshExchangeRequest{ID: operationID})
	if _, err = resetHostCall(path, &hello.Identity, "ssh.exchange.append", sshExchangeRequest{ID: operationID, Data: input}); err != nil {
		return err
	}
	reply, err = resetHostCall(path, &hello.Identity, "ssh.exchange.submit", sshExchangeRequest{ID: operationID})
	// A lost submit acknowledgement is resolved through the original receipt.
	deadline := time.Now().Add(5 * time.Second)
	for {
		if err == nil && json.Unmarshal(reply.Result, &receipt) == nil && receipt.ID == operationID && receipt.State == "completed" {
			if receipt.Error != "" {
				return errors.New("reset close failed")
			}
			snapshot, err = read()
			if err != nil {
				return err
			}
			if !snapshot.Closed {
				return errors.New("reset close not acknowledged")
			}
			return nil
		}
		if time.Now().After(deadline) {
			return errors.New("reset close unconfirmed")
		}
		time.Sleep(10 * time.Millisecond)
		reply, err = resetHostCall(path, &hello.Identity, "ssh.exchange.status", sshExchangeRequest{ID: operationID})
	}
}
