package network

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"encoding/pem"
	"errors"
	"io"
	"math/big"
	"os"
	"path/filepath"
	"strings"
	"time"
)

const (
	accessName = "network-access.json"
	keyName    = "network-key.pem"
	fileLimit  = 256 * 1024
)

type accessFile struct {
	Version int           `json:"version"`
	Enabled bool          `json:"enabled"`
	Devices []savedDevice `json:"devices"`
	Removed []string      `json:"removed,omitempty"` // IDs that need a code to get back in
}

type deviceRecord struct {
	ID         string     `json:"id"`
	Name       string     `json:"name"`
	DeviceKind string     `json:"deviceKind"`
	AddedAt    time.Time  `json:"addedAt"`
	LastSeenAt *time.Time `json:"lastSeenAt,omitempty"`
}

type savedDevice struct {
	deviceRecord
	SecretHash string `json:"secretHash"` // lower-case hex SHA-256 of the secret as it is sent
}

// Device is a paired device as network.read shows it.
type Device struct {
	deviceRecord
	Connected bool   `json:"connected"`
	Route     string `json:"route,omitempty"` // lan or vpn, while connected
}

// ValidDeviceID reports whether id is an installation ID.
func ValidDeviceID(id string) bool {
	decoded, err := hex.DecodeString(id)
	return err == nil && len(decoded) == 16 && id == strings.ToLower(id)
}

// loadAccess gives the setting off and no devices for a missing file, and with an error for one
// that cannot be used.
func loadAccess(path string) (accessFile, error) {
	fresh := accessFile{Version: 1, Devices: []savedDevice{}}
	data, err := readRegular(path)
	if errors.Is(err, os.ErrNotExist) {
		return fresh, nil
	}
	if err != nil {
		return fresh, err
	}
	invalid := errors.New("invalid network access file")
	var saved accessFile
	if json.Unmarshal(data, &saved) != nil || saved.Version != 1 || saved.Devices == nil {
		return fresh, invalid
	}
	ids := map[string]bool{}
	for _, device := range saved.Devices {
		if !ValidDeviceID(device.ID) || ids[device.ID] {
			return fresh, invalid
		}
		ids[device.ID] = true
	}
	return saved, nil
}

func readRegular(path string) ([]byte, error) {
	info, err := os.Lstat(path)
	if err != nil {
		return nil, err
	}
	if !info.Mode().IsRegular() || info.Size() > fileLimit {
		return nil, errors.New("not a regular file of a sensible size")
	}
	file, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer file.Close()
	return io.ReadAll(io.LimitReader(file, fileLimit))
}

// writePrivate replaces path in one step. os.CreateTemp makes the file 0600.
func writePrivate(path string, data []byte) error {
	file, err := os.CreateTemp(filepath.Dir(path), ".network-*")
	if err != nil {
		return err
	}
	defer os.Remove(file.Name())
	if _, err = file.Write(data); err == nil {
		err = file.Sync()
	}
	if closeErr := file.Close(); err == nil {
		err = closeErr
	}
	if err != nil {
		return err
	}
	return os.Rename(file.Name(), path)
}

type identity struct {
	certificate tls.Certificate
	fingerprint string // base64url SHA-256 of the public key, which is all the other side checks
}

// loadIdentity reads the key. With create it first makes one if there is none. A key that
// cannot be read is never replaced, because paired devices know this server by it.
func loadIdentity(path string, create bool) (*identity, error) {
	data, err := readRegular(path)
	var key *ecdsa.PrivateKey
	switch {
	case errors.Is(err, os.ErrNotExist) && create:
		if key, err = ecdsa.GenerateKey(elliptic.P256(), rand.Reader); err != nil {
			return nil, err
		}
		der, err := x509.MarshalECPrivateKey(key)
		if err != nil {
			return nil, err
		}
		if err := writePrivate(path, pem.EncodeToMemory(&pem.Block{Type: "EC PRIVATE KEY", Bytes: der})); err != nil {
			return nil, err
		}
	case err != nil:
		return nil, err
	default:
		block, _ := pem.Decode(data)
		if block == nil {
			return nil, errors.New("invalid network key")
		}
		if key, err = x509.ParseECPrivateKey(block.Bytes); err != nil {
			return nil, err
		}
	}
	// Nobody checks the name or the dates.
	template := &x509.Certificate{
		SerialNumber: big.NewInt(1),
		Subject:      pkix.Name{CommonName: "ibudo"},
		NotBefore:    time.Unix(0, 0),
		NotAfter:     time.Date(9999, 12, 31, 0, 0, 0, 0, time.UTC),
	}
	certificate, err := x509.CreateCertificate(rand.Reader, template, template, &key.PublicKey, key)
	if err != nil {
		return nil, err
	}
	public, err := x509.MarshalPKIXPublicKey(&key.PublicKey)
	if err != nil {
		return nil, err
	}
	return &identity{
		certificate: tls.Certificate{Certificate: [][]byte{certificate}, PrivateKey: key},
		fingerprint: keyFingerprint(public),
	}, nil
}

// keyFingerprint is what a Mac knows a server's public key by.
func keyFingerprint(public []byte) string {
	sum := sha256.Sum256(public)
	return base64.RawURLEncoding.EncodeToString(sum[:])
}
