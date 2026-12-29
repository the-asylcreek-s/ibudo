package server

import (
	"cmp"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"unicode"

	"ibudo-remote/hosttools"
	"ibudo-terminal-server/internal/hostapi"
)

const terminalPolicyLimit = 64 * 1024

// Values of whenLastPaneExits; empty means closeWorkspaceTabPolicy.
const (
	closeWorkspaceTabPolicy = "close_workspace_tab"
	newTerminalPolicy       = "new_terminal"
)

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
	NvimDiscovery *bool             `json:"nvimDiscovery,omitempty"`
	TmuxDiscovery *bool             `json:"tmuxDiscovery,omitempty"`
	Programs      []hostapi.Program `json:"programs,omitempty"`
}

func (p terminalPolicy) lastPaneExit() string {
	return cmp.Or(p.WhenLastPaneExits, closeWorkspaceTabPolicy)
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
		(policy.WhenLastPaneExits != "" && policy.WhenLastPaneExits != newTerminalPolicy &&
			policy.WhenLastPaneExits != closeWorkspaceTabPolicy) {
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
	for _, program := range policy.Programs {
		if !validProgram(program) {
			return terminalPolicy{}, errInvalidTerminalPolicy
		}
	}
	return policy, nil
}

func validProgram(p hostapi.Program) bool {
	for _, value := range []string{p.ID, p.Name, p.Command, p.Folder} {
		if strings.ContainsFunc(value, unicode.IsControl) {
			return false
		}
	}
	return strings.TrimSpace(p.ID) != "" && strings.TrimSpace(p.Command) != "" &&
		slices.Contains([]string{"pane", "split_right", "split_down", "tab", "floating"}, p.OpenIn)
}

// program finds id in the owner's policy and the folder it starts in, "" for the
// source pane's. A folder that cannot be a path on this Mac counts as missing.
func (h *hostServices) program(id string) (hostapi.Program, string, error) {
	// A missing or invalid policy has no programs.
	policy, _ := loadTerminalPolicy(h.terminalPolicyPath)
	i := slices.IndexFunc(policy.Programs, func(p hostapi.Program) bool { return p.ID == id })
	if i < 0 {
		return hostapi.Program{}, "", sessionRefusal("program_not_found")
	}
	program := policy.Programs[i]
	folder := program.Folder
	if folder == "" {
		return program, "", nil
	}
	if folder == "~" || strings.HasPrefix(folder, "~/") {
		home, err := h.userHomeDir()
		if err != nil {
			return program, "", sessionRefusal("program_folder_missing")
		}
		folder = home + folder[1:]
	}
	if !filepath.IsAbs(folder) {
		return program, "", sessionRefusal("program_folder_missing")
	}
	return program, filepath.Clean(folder), nil
}

// requireProgramFolder is the part of a program's create that reads the disk.
func (h *hostServices) requireProgramFolder(id string) error {
	_, folder, err := h.program(id)
	if err != nil || folder == "" {
		return err
	}
	if !isAbsoluteDirectory(folder) {
		return sessionRefusal("program_folder_missing")
	}
	return nil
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
