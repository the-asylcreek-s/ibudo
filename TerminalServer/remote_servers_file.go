package main

import (
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"strings"

	"ibudo-terminal-server/internal/hostapi"
)

const remoteServersFileLimit = 256 * 1024

type remoteServersFile struct {
	Version int                 `json:"version"`
	Servers []savedRemoteServer `json:"servers"`
}

func loadRemoteServers(path, localInstallation string) ([]savedRemoteServer, error) {
	info, err := os.Lstat(path)
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	if !info.Mode().IsRegular() || info.Size() > remoteServersFileLimit {
		return nil, errors.New("invalid remote servers file")
	}
	file, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer file.Close()
	data, err := io.ReadAll(io.LimitReader(file, remoteServersFileLimit+1))
	if err != nil {
		return nil, err
	}
	var saved remoteServersFile
	if len(data) > remoteServersFileLimit || json.Unmarshal(data, &saved) != nil || saved.Version != 1 ||
		saved.Servers == nil || len(saved.Servers) > remoteServerLimit {
		return nil, errors.New("invalid remote servers file")
	}
	ids, profiles := map[string]bool{}, map[string]bool{}
	installations := map[string]bool{localInstallation: true}
	for i, row := range saved.Servers {
		row.ID, row.ProfileID = strings.ToUpper(row.ID), strings.ToUpper(row.ProfileID)
		if !hostapi.ValidUUID(row.ID) || !hostapi.ValidUUID(row.ProfileID) || !validRemoteServerIdentity(row.InstallationID) ||
			row.DisplayName == "" || len(row.DisplayName) > remoteServerNameLimit ||
			(row.Color != "" && !validRemoteServerColor(row.Color)) ||
			ids[row.ID] || profiles[row.ProfileID] || installations[row.InstallationID] {
			return nil, errors.New("invalid remote server entry")
		}
		ids[row.ID], profiles[row.ProfileID], installations[row.InstallationID] = true, true, true
		row.Color = strings.ToUpper(row.Color)
		saved.Servers[i] = row
	}
	return saved.Servers, nil
}

func saveRemoteServers(path string, rows []savedRemoteServer) error {
	data, err := json.Marshal(remoteServersFile{1, rows})
	if err != nil {
		return err
	}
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
