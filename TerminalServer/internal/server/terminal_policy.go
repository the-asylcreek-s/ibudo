package server

import (
	"encoding/json"
	"errors"
	"io"
	"log"
	"os"
	"path/filepath"
	"strings"
	"sync"

	"ibudo-remote/hosttools"
	"ibudo-terminal-server/internal/vt"
)

const terminalPolicyLimit = 64 * 1024
const defaultLastPaneExit = "new_terminal"

// Values of newPanePosition and newTabPosition; empty means newPositionEnd.
const (
	newPositionEnd          = "end"
	newPositionAfterCurrent = "after_current"
)

var errInvalidTerminalPolicy = errors.New("invalid terminal policy")

type terminalPolicy struct {
	Version              int               `json:"version"`
	ControlSocketPath    string            `json:"controlSocketPath,omitempty"`
	Shell                string            `json:"shell,omitempty"`
	Arguments            []string          `json:"arguments,omitempty"`
	Command              *launchCommand    `json:"command,omitempty"`
	Environment          map[string]string `json:"environment,omitempty"`
	Locale               string            `json:"locale,omitempty"`
	ShellIntegration     *bool             `json:"shellIntegration,omitempty"`
	WhenLastPaneExits    string            `json:"whenLastPaneExits,omitempty"`
	NewPanePosition      string            `json:"newPanePosition,omitempty"`
	NewTabPosition       string            `json:"newTabPosition,omitempty"`
	ScrollbackLimit      *uint64           `json:"scrollbackLimit,omitempty"`
	ScrollbackLimitLines *uint64           `json:"scrollbackLimitLines,omitempty"`
	// NvimDiscovery and TmuxDiscovery false turn off finding that unconfigured tool from a
	// pane's foreground job; absent means on.
	NvimDiscovery *bool `json:"nvimDiscovery,omitempty"`
	TmuxDiscovery *bool `json:"tmuxDiscovery,omitempty"`
	// Appearance is the owner Mac's theme, used to answer program colour queries.
	Appearance *vt.Appearance `json:"appearance,omitempty"`
}

func decodeTerminalPolicy(data []byte) (terminalPolicy, error) {
	var policy terminalPolicy
	if len(data) > terminalPolicyLimit || json.Unmarshal(data, &policy) != nil || policy.Version != 1 {
		return terminalPolicy{}, errInvalidTerminalPolicy
	}
	for key, value := range policy.Environment {
		if key == "" || strings.ContainsAny(key, "=\x00") || strings.ContainsRune(value, 0) {
			return terminalPolicy{}, errInvalidTerminalPolicy
		}
	}
	if policy.ControlSocketPath != "" &&
		(!filepath.IsAbs(policy.ControlSocketPath) || strings.ContainsRune(policy.ControlSocketPath, 0)) {
		return terminalPolicy{}, errInvalidTerminalPolicy
	}
	if strings.ContainsRune(policy.Shell, 0) || strings.ContainsRune(policy.Locale, 0) ||
		(policy.WhenLastPaneExits != "" && policy.WhenLastPaneExits != defaultLastPaneExit &&
			policy.WhenLastPaneExits != "close_workspace_tab") {
		return terminalPolicy{}, errInvalidTerminalPolicy
	}
	for _, position := range []string{policy.NewPanePosition, policy.NewTabPosition} {
		if position != "" && position != newPositionEnd && position != newPositionAfterCurrent {
			return terminalPolicy{}, errInvalidTerminalPolicy
		}
	}
	if policy.Command != nil {
		if _, err := policy.Command.argv(); err != nil {
			return terminalPolicy{}, errInvalidTerminalPolicy
		}
	}
	for _, arg := range policy.Arguments {
		if strings.ContainsRune(arg, 0) {
			return terminalPolicy{}, errInvalidTerminalPolicy
		}
	}
	if policy.Appearance != nil && policy.Appearance.Validate() != nil {
		return terminalPolicy{}, errInvalidTerminalPolicy
	}
	return policy, nil
}

// toolDiscovery reads the policy as published now, so it applies to terminals and SSH sessions
// that start after a change. A missing or invalid policy leaves discovery on.
func (s *server) toolDiscovery() hosttools.Discovery {
	if s.host == nil {
		return hosttools.Discovery{Nvim: true, Tmux: true}
	}
	policy, _ := loadTerminalPolicy(s.host.terminalPolicyPath)
	on := func(value *bool) bool { return value == nil || *value }
	return hosttools.Discovery{Nvim: on(policy.NvimDiscovery), Tmux: on(policy.TmuxDiscovery)}
}

// policyCache keeps the last valid policy per path. The file is replaced by rename, so an
// unchanged file (same inode, size and modification time) needs no read or decode.
var policyCache struct {
	sync.Mutex
	entries map[string]cachedPolicy
}

type cachedPolicy struct {
	info   os.FileInfo
	policy terminalPolicy
}

func loadTerminalPolicy(path string) (terminalPolicy, error) {
	if path == "" {
		return terminalPolicy{}, nil
	}
	info, err := os.Lstat(path)
	if errors.Is(err, os.ErrNotExist) {
		return terminalPolicy{}, nil
	}
	if err != nil || !info.Mode().IsRegular() || info.Size() > terminalPolicyLimit {
		return terminalPolicy{}, errInvalidTerminalPolicy
	}
	policyCache.Lock()
	cached, hit := policyCache.entries[path]
	policyCache.Unlock()
	if hit && os.SameFile(cached.info, info) && cached.info.Size() == info.Size() && cached.info.ModTime().Equal(info.ModTime()) {
		return cached.policy, nil
	}
	policy, err := readTerminalPolicy(path)
	if err != nil {
		return terminalPolicy{}, err
	}
	policyCache.Lock()
	if policyCache.entries == nil {
		policyCache.entries = map[string]cachedPolicy{}
	}
	policyCache.entries[path] = cachedPolicy{info: info, policy: policy}
	policyCache.Unlock()
	return policy, nil
}

func readTerminalPolicy(path string) (terminalPolicy, error) {
	file, err := os.Open(path)
	if err != nil {
		return terminalPolicy{}, errInvalidTerminalPolicy
	}
	defer file.Close()
	data, err := io.ReadAll(io.LimitReader(file, terminalPolicyLimit+1))
	if err != nil {
		return terminalPolicy{}, errInvalidTerminalPolicy
	}
	return decodeTerminalPolicy(data)
}

// loadAppearanceAtStartup restores the owner's published appearance. A missing
// or invalid policy leaves the emulator defaults.
func (s *server) loadAppearanceAtStartup() {
	policy, err := loadTerminalPolicy(s.host.terminalPolicyPath)
	if err != nil {
		log.Printf("terminal policy appearance not loaded: %v", err)
		return
	}
	s.setAppearance(policy.Appearance)
}

func saveTerminalPolicy(path string, data []byte) error {
	file, err := os.CreateTemp(filepath.Dir(path), ".terminal-policy-*")
	if err != nil {
		return err
	}
	defer os.Remove(file.Name())
	if _, err = file.Write(data); err == nil {
		err = file.Sync()
	}
	closeErr := file.Close()
	if err != nil {
		return err
	}
	if closeErr != nil {
		return closeErr
	}
	return os.Rename(file.Name(), path)
}
