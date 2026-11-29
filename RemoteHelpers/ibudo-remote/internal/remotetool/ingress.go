package remotetool

import (
	"bufio"
	"crypto/rand"
	"encoding/json"
	"errors"
	"net"
	"time"
)

type Hello struct {
	ProtocolVersion uint16 `json:"protocolVersion"`
	ToolBridge      bool   `json:"toolBridge"`
	Locator         string `json:"locator"`
	ClientChallenge []byte `json:"clientChallenge"`
}
type Challenge struct {
	Address         SessionAddress `json:"address"`
	ServerChallenge []byte         `json:"serverChallenge"`
	ServerProof     []byte         `json:"serverProof"`
}
type Submission struct {
	ClientProof []byte  `json:"clientProof"`
	Request     Request `json:"request"`
}
type Reply struct {
	Result any    `json:"result,omitempty"`
	Code   string `json:"code,omitempty"`
}

func (s *Service) Handle(c *net.UnixConn, line []byte, reader *bufio.Reader) bool {
	var hello Hello
	if Decode(line, &hello) != nil || !hello.ToolBridge {
		return false
	}
	if hello.ProtocolVersion != 1 || len(hello.ClientChallenge) != 32 {
		return true
	}
	s.mu.Lock()
	if !s.configured || !s.channel.EqualLocator(hello.Locator) {
		s.mu.Unlock()
		return true
	}
	channel, address := s.channel, s.address
	s.mu.Unlock()
	_ = c.SetDeadline(time.Now().Add(time.Second))
	challenge := make([]byte, 32)
	if _, err := rand.Read(challenge); err != nil {
		return true
	}
	if json.NewEncoder(c).Encode(Challenge{address, challenge, channel.ServerProof(hello.ClientChallenge, challenge)}) != nil {
		return true
	}
	line, err := readSubmission(reader)
	if err != nil {
		return true
	}
	var submission Submission
	if Decode(line, &submission) != nil || len(submission.ClientProof) != 32 || !channel.VerifyClientProof(hello.ClientChallenge, challenge, submission.ClientProof) {
		return true
	}
	var raw struct {
		ClientProof []byte          `json:"clientProof"`
		Request     json.RawMessage `json:"request"`
	}
	if Decode(line, &raw) != nil || validateKeys(raw.Request, submission.Request.Method, false) != nil {
		return true
	}
	if submission.Request.Address.SessionAddress != address {
		return true
	}
	if submission.Request.Method == CommentMethod {
		_ = c.SetDeadline(time.Now().Add(6 * time.Second))
	}
	result, err := s.Apply(submission.Request)
	reply := Reply{Result: result}
	if err != nil {
		reply = Reply{Code: err.Error()}
	}
	_ = json.NewEncoder(c).Encode(reply)
	return true
}

func readSubmission(reader *bufio.Reader) ([]byte, error) {
	var line []byte
	for {
		fragment, err := reader.ReadSlice('\n')
		if len(line)+len(fragment) > MaximumCommentBytes {
			return nil, errors.New("invalid_tool_message")
		}
		line = append(line, fragment...)
		if err == nil {
			return line, nil
		}
		if err != bufio.ErrBufferFull {
			return nil, err
		}
	}
}
