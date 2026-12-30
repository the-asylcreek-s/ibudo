package remoteservers

import "encoding/json"

// The secrets of network servers are kept apart from the rows, which any peer may list.
const keysName = "remote-server-keys.json"

type keysFile struct {
	Version int               `json:"version"`
	Secrets map[string]string `json:"secrets"` // by installation ID
}

// loadKeys gives no secrets for a missing or unreadable file, so that servers reached over SSH
// keep working. The next secret to be saved writes over an unreadable one.
func loadKeys(path string) map[string]string {
	var saved keysFile
	data, err := readFile(path)
	if err != nil || json.Unmarshal(data, &saved) != nil || saved.Version != 1 || saved.Secrets == nil {
		return map[string]string{}
	}
	return saved.Secrets
}

func saveKeys(path string, secrets map[string]string) error {
	data, err := json.Marshal(keysFile{1, secrets})
	if err != nil {
		return err
	}
	return writeFile(path, data)
}
