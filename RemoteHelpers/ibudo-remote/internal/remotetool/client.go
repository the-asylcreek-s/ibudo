package remotetool

import (
	"bufio"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"ibudo-remote/internal/remotecwd"
	"io"
	"net"
	"strings"
	"time"
)

var ErrDuplicateOwner = errors.New("duplicate_tool_owner")

func DeriveChannel(value string) (string, error) {
	if _, err := remotecwd.ParseChannel(value); err != nil {
		return "", err
	}
	parts := strings.Split(value, ".")
	hash := sha256.Sum256([]byte("ibudo.remote-tool.v1\x00" + value))
	return "v1." + base64.RawURLEncoding.EncodeToString(hash[:]) + "." + parts[2], nil
}
func Report(input io.Reader, output io.Writer, home, channelValue string) error {
	data, err := io.ReadAll(io.LimitReader(input, MaximumCommentBytes+1))
	if err != nil {
		return errors.New("tool_unavailable")
	}
	var request Request
	if Decode(data, &request) != nil {
		return errors.New("invalid_tool_message")
	}
	result, err := Send(home, channelValue, request)
	if err != nil {
		return err
	}
	return json.NewEncoder(output).Encode(result)
}
func Send(home, channelValue string, request Request) (json.RawMessage, error) {
	channel, err := remotecwd.ParseChannel(channelValue)
	if err != nil {
		return nil, errors.New("tool_unavailable")
	}
	socket, err := remotecwd.Resolve(remotecwd.DefaultNamespace(home), channel.LocatorHex())
	if err != nil {
		return nil, errors.New("tool_unavailable")
	}
	c, err := net.DialTimeout("unix", socket, time.Second)
	if err != nil {
		return nil, errors.New("tool_unavailable")
	}
	defer c.Close()
	_ = c.SetDeadline(time.Now().Add(time.Second))
	challenge := make([]byte, 32)
	if _, err := rand.Read(challenge); err != nil {
		return nil, err
	}
	if json.NewEncoder(c).Encode(Hello{1, true, channel.LocatorHex(), challenge}) != nil {
		return nil, errors.New("tool_unavailable")
	}
	reader := bufio.NewReaderSize(c, MaximumBytes)
	line, err := reader.ReadSlice('\n')
	if err != nil {
		return nil, errors.New("tool_unavailable")
	}
	var server Challenge
	if Decode(line, &server) != nil || !channel.VerifyServerProof(challenge, server.ServerChallenge, server.ServerProof) {
		return nil, errors.New("tool_unavailable")
	}
	if request.Address.SessionAddress == (SessionAddress{}) {
		request.Address.SessionAddress = server.Address
	}
	if request.Method == CommentMethod {
		_ = c.SetDeadline(time.Now().Add(7 * time.Second))
	}
	if json.NewEncoder(c).Encode(Submission{channel.ClientProof(challenge, server.ServerChallenge), request}) != nil {
		return nil, errors.New("tool_unavailable")
	}
	line, err = reader.ReadSlice('\n')
	if err != nil {
		return nil, errors.New("tool_unavailable")
	}
	var reply struct {
		Result json.RawMessage `json:"result"`
		Code   string          `json:"code"`
	}
	if Decode(line, &reply) != nil {
		return nil, errors.New("tool_unavailable")
	}
	if reply.Code == "duplicate_tool_owner" {
		return nil, ErrDuplicateOwner
	}
	if reply.Code != "" {
		return nil, errors.New(reply.Code)
	}

	return reply.Result, nil
}
