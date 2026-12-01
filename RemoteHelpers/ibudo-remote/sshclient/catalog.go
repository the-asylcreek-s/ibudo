// Package sshclient owns the client side of the existing managed SSH helper
// protocol. It does not execute SSH or depend on a GUI process.
package sshclient

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"strings"

	"ibudo-remote/internal/protocol"
)

type Artifact struct {
	Platform     string                `json:"platform"`
	Path         string                `json:"path"`
	Size         int64                 `json:"size"`
	SHA256       string                `json:"sha256"`
	Executable   bool                  `json:"executable"`
	Capabilities []protocol.Capability `json:"capabilities"`
	source       string
}
type Catalog struct {
	Format          uint16     `json:"format"`
	AppVersion      string     `json:"appVersion"`
	HelperVersion   string     `json:"helperVersion"`
	ProtocolVersion uint16     `json:"protocolVersion"`
	Artifacts       []Artifact `json:"artifacts"`
}

func safeComponent(value string) bool {
	if value == "" || value == "." || value == ".." || len(value) > 256 {
		return false
	}
	for _, r := range value {
		if !(r >= 'a' && r <= 'z') && !(r >= 'A' && r <= 'Z') && !(r >= '0' && r <= '9') && !strings.ContainsRune("._-", r) {
			return false
		}
	}
	return true
}
func validCapabilities(values []protocol.Capability) bool {
	seen := map[protocol.Capability]bool{}
	for _, v := range values {
		if seen[v] {
			return false
		}
		switch v {
		case protocol.Control, protocol.FilesystemTransport, protocol.RemoteToolIngress, protocol.GitTransport, protocol.GitHubHTTP, protocol.TmuxNotifications:
		default:
			return false
		}
		seen[v] = true
	}
	return seen[protocol.Control] && seen[protocol.FilesystemTransport] && seen[protocol.RemoteToolIngress]
}
func validPlatform(value string) bool {
	return value == "linux-amd64" || value == "linux-arm64" || value == "darwin-arm64"
}

func LoadCatalog(root string) (*Catalog, error) {
	f, err := os.Open(filepath.Join(root, "helper-manifest.json"))
	if err != nil {
		return nil, err
	}
	data, err := io.ReadAll(io.LimitReader(f, 256*1024+1))
	f.Close()
	if err != nil || len(data) > 256*1024 {
		return nil, errors.New("invalid helper manifest")
	}
	var catalog Catalog
	if json.Unmarshal(data, &catalog) != nil || catalog.Format != 1 || !safeComponent(catalog.AppVersion) || catalog.HelperVersion != protocol.HelperVersion || catalog.ProtocolVersion != protocol.ProtocolVersion || len(catalog.Artifacts) == 0 {
		return nil, errors.New("invalid helper manifest")
	}
	resolvedRoot, err := filepath.EvalSymlinks(root)
	if err != nil {
		return nil, err
	}
	resolvedRoot, err = filepath.Abs(resolvedRoot)
	if err != nil {
		return nil, err
	}
	seen := map[string]bool{}
	for i := range catalog.Artifacts {
		a := &catalog.Artifacts[i]
		if !validPlatform(a.Platform) || seen[a.Platform] || a.Size < 1 || a.Size > 64*1024*1024 || !a.Executable || !validCapabilities(a.Capabilities) {
			return nil, errors.New("invalid helper artifact")
		}
		seen[a.Platform] = true
		for _, part := range strings.Split(a.Path, "/") {
			if !safeComponent(part) {
				return nil, errors.New("invalid helper path")
			}
		}
		digest, err := hex.DecodeString(a.SHA256)
		if err != nil || len(digest) != sha256.Size || a.SHA256 != strings.ToLower(a.SHA256) {
			return nil, errors.New("invalid helper digest")
		}
		path := filepath.Join(root, a.Path)
		resolved, err := filepath.EvalSymlinks(path)
		if err != nil {
			return nil, err
		}
		resolved, err = filepath.Abs(resolved)
		if err != nil || !strings.HasPrefix(resolved, resolvedRoot+string(filepath.Separator)) {
			return nil, errors.New("helper escaped bundle")
		}
		info, err := os.Lstat(path)
		if err != nil || !info.Mode().IsRegular() || info.Mode().Perm() != 0755 || info.Mode()&(os.ModeSetuid|os.ModeSetgid|os.ModeSticky) != 0 || info.Size() != a.Size {
			return nil, errors.New("invalid helper permissions or size")
		}
		f, err := os.Open(path)
		if err != nil {
			return nil, err
		}
		hash := sha256.New()
		size, err := io.Copy(hash, io.LimitReader(f, a.Size+1))
		f.Close()
		if err != nil || size != a.Size {
			return nil, errors.New("invalid helper size")
		}
		if hex.EncodeToString(hash.Sum(nil)) != a.SHA256 {
			return nil, errors.New("invalid helper digest")
		}
		a.source = resolved
	}
	return &catalog, nil
}

// Only an upload needs binary contents. Installations retain artifact metadata.
func (a *Artifact) readBytes() ([]byte, error) {
	f, err := os.Open(a.source)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	data, err := io.ReadAll(io.LimitReader(f, a.Size+1))
	if err != nil || int64(len(data)) != a.Size {
		return nil, errors.New("invalid helper size")
	}
	sum := sha256.Sum256(data)
	if hex.EncodeToString(sum[:]) != a.SHA256 {
		return nil, errors.New("invalid helper digest")
	}
	return data, nil
}

func (c *Catalog) Select(platform string) (*Artifact, error) {
	for i := range c.Artifacts {
		if c.Artifacts[i].Platform == platform {
			return &c.Artifacts[i], nil
		}
	}
	return nil, errors.New("unsupported helper platform")
}
func (a *Artifact) SelfCheck() []byte {
	value := struct {
		HelperName      string                `json:"helperName"`
		HelperVersion   string                `json:"helperVersion"`
		ProtocolVersion uint16                `json:"protocolVersion"`
		Platform        string                `json:"platform"`
		BuildDigest     string                `json:"buildDigest"`
		Capabilities    []protocol.Capability `json:"capabilities"`
	}{protocol.HelperName, protocol.HelperVersion, protocol.ProtocolVersion, a.Platform, a.SHA256, a.Capabilities}
	data, _ := json.Marshal(value)
	return data
}
