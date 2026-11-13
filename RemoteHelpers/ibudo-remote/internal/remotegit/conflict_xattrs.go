package remotegit

import (
	"bytes"
	"encoding/json"
	"os"
	"strings"
)

func conflictXattrs(file *os.File) (map[string][]byte, error) {
	names := make([]byte, 65536)
	n, err := conflictXattrCall(file, "list", "", names)
	if err != nil {
		return nil, conflictError("unsupported")
	}
	attrs := map[string][]byte{}
	total := 0
	for _, name := range bytes.Split(names[:n], []byte{0}) {
		if len(name) == 0 {
			continue
		}
		key := string(name)
		if strings.HasPrefix(key, "system.posix_acl_") || key == "com.apple.system.Security" {
			return nil, conflictError("unsupported")
		}
		value := make([]byte, 65536)
		size, err := conflictXattrCall(file, "get", key, value)
		if err != nil {
			return nil, conflictError("unsupported")
		}
		total += size + len(name)
		if total > 262144 {
			return nil, conflictError("unsupported")
		}
		attrs[key] = value[:size]
	}
	return attrs, nil
}
func encodedConflictXattrs(attrs map[string][]byte) []byte {
	data, _ := json.Marshal(attrs)
	return data
}

func preservesConflictAttributes(source, replacement map[string][]byte) bool {
	// LaunchServices may add system-managed access metadata to newly created files.
	// Preserve all captured attributes and reject every other addition.
	for key, value := range source {
		copied, exists := replacement[key]
		if !exists || !bytes.Equal(value, copied) {
			return false
		}
	}
	for key := range replacement {
		if _, exists := source[key]; !exists && key != "com.apple.macl" {
			return false
		}
	}
	return true
}
