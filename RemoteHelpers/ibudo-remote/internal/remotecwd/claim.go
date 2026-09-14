package remotecwd

import (
	"bufio"
	"encoding/base64"
	"errors"
	"net"
	"time"
)

const SessionClaimWait = 30 * time.Second

var errClaimUnavailable = errors.New("shell session unavailable")

type bootstrapClaim struct {
	ProtocolVersion uint16 `json:"protocolVersion"`
	Method          string `json:"method"`
	Locator         string `json:"locator"`
}

type bootstrapClaimResponse struct {
	ProtocolVersion uint16 `json:"protocolVersion"`
	Channel         string `json:"channel"`
}

func (channel Channel) encoded() string {
	return "v1." + base64.RawURLEncoding.EncodeToString(channel.secret[:]) + "." + base64.RawURLEncoding.EncodeToString(channel.locator[:])
}

func (service *Service) handleClaim(connection *net.UnixConn, firstLine []byte) bool {
	var claim bootstrapClaim
	if decodeWire(firstLine, &claim) != nil || claim.Method != "shell.bootstrap.claim" || claim.ProtocolVersion != wireVersion || !locatorPattern.MatchString(claim.Locator) {
		return false
	}
	_ = connection.SetDeadline(time.Now().Add(ReporterDeadline))
	service.mu.Lock()
	defer service.mu.Unlock()
	if !service.configured || !service.channel.EqualLocator(claim.Locator) {
		return true
	}
	_ = writeWire(connection, bootstrapClaimResponse{ProtocolVersion: wireVersion, Channel: service.channel.encoded()})
	return true
}

func Claim(home, locator string) (string, error) {
	return claimBefore(home, locator, time.Now().Add(ReporterDeadline))
}

func claimBefore(home, locator string, deadline time.Time) (string, error) {
	socket, err := Resolve(DefaultNamespace(home), locator)
	if err != nil || !time.Now().Before(deadline) {
		return "", errClaimUnavailable
	}
	connection, err := net.DialTimeout("unix", socket, time.Until(deadline))
	if err != nil {
		return "", errClaimUnavailable
	}
	defer connection.Close()
	_ = connection.SetDeadline(deadline)
	if writeWire(connection, bootstrapClaim{ProtocolVersion: wireVersion, Method: "shell.bootstrap.claim", Locator: locator}) != nil {
		return "", errClaimUnavailable
	}
	line, err := readWireLine(bufio.NewReaderSize(connection, MaximumChannelBytes+128))
	if err != nil {
		return "", errClaimUnavailable
	}
	var response bootstrapClaimResponse
	if decodeWire(line, &response) != nil || response.ProtocolVersion != wireVersion {
		return "", errClaimUnavailable
	}
	channel, err := ParseChannel(response.Channel)
	if err != nil || !channel.EqualLocator(locator) {
		return "", errClaimUnavailable
	}
	return response.Channel, nil
}

func ClaimWithWait(home, locator string, timeout time.Duration) (string, error) {
	if !locatorPattern.MatchString(locator) || timeout <= 0 {
		return "", errClaimUnavailable
	}
	deadline := time.Now().Add(min(timeout, SessionClaimWait))
	for {
		if !time.Now().Before(deadline) {
			return "", errClaimUnavailable
		}
		attemptDeadline := time.Now().Add(ReporterDeadline)
		if deadline.Before(attemptDeadline) {
			attemptDeadline = deadline
		}
		if value, err := claimBefore(home, locator, attemptDeadline); err == nil {
			return value, nil
		}
		remaining := time.Until(deadline)
		if remaining <= 0 {
			return "", errClaimUnavailable
		}
		time.Sleep(min(remaining, 50*time.Millisecond))
	}
}
