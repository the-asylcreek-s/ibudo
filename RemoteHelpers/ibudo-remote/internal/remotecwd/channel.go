package remotecwd

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"strings"
)

const MaximumChannelBytes = 128

var (
	serverProofDomain = []byte("ibudo.remote-cwd.v1.server\x00")
	clientProofDomain = []byte("ibudo.remote-cwd.v1.client\x00")
	anchorProofDomain = []byte("ibudo.remote-anchor.v1.client\x00")
)

type Channel struct {
	secret  [32]byte
	locator [16]byte
}

func ParseChannel(value string) (Channel, error) {
	if len(value) == 0 || len(value) > MaximumChannelBytes || strings.ContainsAny(value, "\x00\n\r") {
		return Channel{}, errors.New("invalid cwd channel")
	}
	fields := strings.Split(value, ".")
	if len(fields) != 3 || fields[0] != "v1" {
		return Channel{}, errors.New("invalid cwd channel")
	}
	secret, err := decodeRawURL(fields[1], 32)
	if err != nil {
		return Channel{}, errors.New("invalid cwd channel")
	}
	locator, err := decodeRawURL(fields[2], 16)
	if err != nil {
		return Channel{}, errors.New("invalid cwd channel")
	}
	var channel Channel
	copy(channel.secret[:], secret)
	copy(channel.locator[:], locator)
	return channel, nil
}

func decodeRawURL(value string, count int) ([]byte, error) {
	if value == "" || strings.Contains(value, "=") {
		return nil, errors.New("invalid encoding")
	}
	decoded, err := base64.RawURLEncoding.DecodeString(value)
	if err != nil || len(decoded) != count || base64.RawURLEncoding.EncodeToString(decoded) != value {
		return nil, errors.New("invalid encoding")
	}
	return decoded, nil
}

func (channel Channel) LocatorHex() string { return hex.EncodeToString(channel.locator[:]) }

func (channel Channel) EqualLocator(value string) bool {
	decoded, err := hex.DecodeString(value)
	return err == nil && len(decoded) == len(channel.locator) && hmac.Equal(decoded, channel.locator[:])
}

func (channel Channel) ServerProof(clientChallenge, serverChallenge []byte) []byte {
	return channel.proof(serverProofDomain, clientChallenge, serverChallenge, nil)
}

func (channel Channel) ClientProof(clientChallenge, serverChallenge []byte) []byte {
	return channel.proof(clientProofDomain, clientChallenge, serverChallenge, nil)
}

func (channel Channel) VerifyServerProof(clientChallenge, serverChallenge, proof []byte) bool {
	return hmac.Equal(channel.ServerProof(clientChallenge, serverChallenge), proof)
}

func (channel Channel) VerifyClientProof(clientChallenge, serverChallenge, proof []byte) bool {
	return hmac.Equal(channel.ClientProof(clientChallenge, serverChallenge), proof)
}

// AnchorProof binds the submitted pid to the handshake, so a report proof cannot register an anchor.
func (channel Channel) AnchorProof(clientChallenge, serverChallenge []byte, pid int) []byte {
	return channel.proof(anchorProofDomain, clientChallenge, serverChallenge, binary.BigEndian.AppendUint64(nil, uint64(pid)))
}

func (channel Channel) VerifyAnchorProof(clientChallenge, serverChallenge []byte, pid int, proof []byte) bool {
	return hmac.Equal(channel.AnchorProof(clientChallenge, serverChallenge, pid), proof)
}

func (channel Channel) proof(domain, clientChallenge, serverChallenge, extra []byte) []byte {
	mac := hmac.New(sha256.New, channel.secret[:])
	_, _ = mac.Write(domain)
	_, _ = mac.Write(channel.locator[:])
	_, _ = mac.Write(clientChallenge)
	_, _ = mac.Write(serverChallenge)
	_, _ = mac.Write(extra)
	return mac.Sum(nil)
}
