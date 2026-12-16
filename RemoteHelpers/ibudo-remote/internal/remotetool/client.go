package remotetool

import (
	"crypto/sha256"
	"encoding/base64"
	"ibudo-remote/internal/remotecwd"
	"strings"
)

func DeriveChannel(value string) (string, error) {
	if _, err := remotecwd.ParseChannel(value); err != nil {
		return "", err
	}
	parts := strings.Split(value, ".")
	hash := sha256.Sum256([]byte("ibudo.remote-tool.v1\x00" + value))
	return "v1." + base64.RawURLEncoding.EncodeToString(hash[:]) + "." + parts[2], nil
}
