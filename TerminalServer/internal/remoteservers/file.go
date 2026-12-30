package remoteservers

import (
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"net/netip"
	"os"
	"path/filepath"
	"regexp"
	"strings"

	"ibudo-terminal-server/internal/hostapi"
)

const remoteServersFileLimit = 256 * 1024

var hostName = regexp.MustCompile(`^[A-Za-z0-9_-]+(\.[A-Za-z0-9_-]+)*\.?$`)

type remoteServersFile struct {
	Version int           `json:"version"`
	Servers []SavedServer `json:"servers"`
}

// readFile reads a saved file, which must be a regular file of a sensible size.
func readFile(path string) ([]byte, error) {
	info, err := os.Lstat(path)
	if err != nil {
		return nil, err
	}
	if !info.Mode().IsRegular() || info.Size() > remoteServersFileLimit {
		return nil, errors.New("not a regular file of a sensible size")
	}
	file, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer file.Close()
	return io.ReadAll(io.LimitReader(file, remoteServersFileLimit+1))
}

func Load(path, localInstallation string) ([]SavedServer, error) {
	data, err := readFile(path)
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var saved remoteServersFile
	if len(data) > remoteServersFileLimit || json.Unmarshal(data, &saved) != nil || saved.Version != 1 && saved.Version != 2 ||
		saved.Servers == nil || len(saved.Servers) > remoteServerLimit {
		return nil, errors.New("invalid remote servers file")
	}
	ids, profiles := map[string]bool{}, map[string]bool{}
	installations := map[string]bool{localInstallation: true}
	for i, row := range saved.Servers {
		row.ID, row.ProfileID = strings.ToUpper(row.ID), strings.ToUpper(row.ProfileID)
		hasProfile := row.ProfileID != ""
		if !hostapi.ValidUUID(row.ID) || !validRemoteServerIdentity(row.InstallationID) ||
			!hasProfile && row.Network == nil || hasProfile && !hostapi.ValidUUID(row.ProfileID) ||
			row.Network != nil && !validSavedNetwork(row.Network) ||
			row.DisplayName == "" || len(row.DisplayName) > NameLimit ||
			(row.Color != "" && !ValidColor(row.Color)) ||
			ids[row.ID] || hasProfile && profiles[row.ProfileID] || installations[row.InstallationID] {
			return nil, errors.New("invalid remote server entry")
		}
		ids[row.ID], profiles[row.ProfileID], installations[row.InstallationID] = true, true, true
		row.Color = strings.ToUpper(row.Color)
		saved.Servers[i] = row
	}
	return saved.Servers, nil
}

func validSavedNetwork(network *SavedNetwork) bool {
	key, err := base64.RawURLEncoding.DecodeString(network.Key)
	if err != nil || len(key) != 32 || network.Port == 0 || len(network.Addresses) > addressLimit ||
		network.Typed == "" && len(network.Addresses) == 0 || network.Typed != "" && !validHost(network.Typed) {
		return false
	}
	for _, saved := range network.Addresses {
		if !validHost(saved.Address) || !validKind(saved.Kind) {
			return false
		}
	}
	return true
}

// validHost reports whether host is an IP address or a host name.
func validHost(host string) bool {
	_, err := netip.ParseAddr(host)
	return len(host) <= 253 && (err == nil || hostName.MatchString(host))
}

func Save(path string, rows []SavedServer) error {
	data, err := json.Marshal(remoteServersFile{2, rows})
	if err != nil {
		return err
	}
	return writeFile(path, data)
}

// writeFile replaces path in one step. os.CreateTemp makes the file 0600.
func writeFile(path string, data []byte) error {
	file, err := os.CreateTemp(filepath.Dir(path), ".remote-servers-*")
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
