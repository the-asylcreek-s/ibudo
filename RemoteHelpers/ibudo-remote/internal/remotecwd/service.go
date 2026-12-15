package remotecwd

import (
	"bufio"
	"bytes"
	"crypto/rand"
	"encoding/json"
	"errors"
	"io"
	"net"
	"sync"
)

const wireVersion = 1
const maximumWireBytes = 16 * 1024

type Service struct {
	mu            sync.Mutex
	namespace     string
	socketPath    string
	channel       Channel
	configured    bool
	generation    uint64
	publication   *Publication
	admission     *Admission
	enqueue       func(Event) bool
	beforeReceipt func()
	anchors       *anchorStore
}

func NewService(namespace, socketPath string, enqueue func(Event) bool) *Service {
	return &Service{namespace: namespace, socketPath: socketPath, admission: NewAdmission(), enqueue: enqueue, anchors: newAnchorStore(namespace)}
}

func (service *Service) Configure(encodedChannel string) (uint64, error) {
	channel, err := ParseChannel(encodedChannel)
	if err != nil {
		return 0, err
	}
	publication, err := Publish(service.namespace, channel.LocatorHex(), service.socketPath)
	if err != nil {
		return 0, err
	}
	service.mu.Lock()
	old := service.publication
	service.channel = channel
	service.configured = true
	service.generation++
	service.publication = publication
	service.admission.Reset()
	generation := service.generation
	service.mu.Unlock()
	if old != nil {
		_ = old.Close()
	}
	service.anchors.revalidate(channel.LocatorHex())
	return generation, nil
}

func (service *Service) Close() {
	service.mu.Lock()
	service.configured = false
	service.generation++
	publication := service.publication
	service.publication = nil
	service.admission.Reset()
	service.mu.Unlock()
	if publication != nil {
		_ = publication.Close()
	}
}

func (service *Service) Handle(connection *net.UnixConn, firstLine []byte, reader *bufio.Reader) bool {
	if service.handleClaim(connection, firstLine) {
		return true
	}
	var hello reporterHello
	if decodeWire(firstLine, &hello) != nil || hello.ProtocolVersion != wireVersion || len(hello.ClientChallenge) != 32 || !locatorPattern.MatchString(hello.Locator) {
		return false
	}
	service.mu.Lock()
	if !service.configured || !service.channel.EqualLocator(hello.Locator) {
		service.mu.Unlock()
		return true
	}
	channel := service.channel
	generation := service.generation
	service.mu.Unlock()
	serverChallenge := make([]byte, 32)
	if _, err := rand.Read(serverChallenge); err != nil {
		return true
	}
	response := reporterChallenge{ProtocolVersion: wireVersion, ServerChallenge: serverChallenge, ServerProof: channel.ServerProof(hello.ClientChallenge, serverChallenge)}
	if writeWire(connection, response) != nil {
		return true
	}
	line, err := readWireLine(reader)
	if err != nil {
		return true
	}
	var submission reporterSubmission
	if decodeWire(line, &submission) != nil || len(submission.ClientProof) != 32 || (submission.Report == nil) == (submission.Anchor == nil) {
		return true
	}
	if submission.Anchor != nil {
		if channel.VerifyAnchorProof(hello.ClientChallenge, serverChallenge, submission.Anchor.PID, submission.ClientProof) {
			service.handleAnchor(connection, generation, hello.Locator, submission.Anchor.PID)
		}
		return true
	}
	if !channel.VerifyClientProof(hello.ClientChallenge, serverChallenge, submission.ClientProof) {
		return true
	}
	service.mu.Lock()
	if !service.configured || service.generation != generation || !service.channel.EqualLocator(hello.Locator) {
		service.mu.Unlock()
		return true
	}
	result := service.admission.AcceptWithCommit(*submission.Report, func(event Event) bool {
		event.ConfigurationGeneration = generation
		return service.enqueue(event)
	})
	beforeReceipt := service.beforeReceipt
	service.mu.Unlock()
	if beforeReceipt != nil {
		beforeReceipt()
	}
	service.mu.Lock()
	defer service.mu.Unlock()
	if !service.configured || service.generation != generation || !service.channel.EqualLocator(hello.Locator) {
		return true
	}
	_ = writeWire(connection, reporterAcknowledgement{
		ProtocolVersion: wireVersion, ConfigurationGeneration: generation,
		Receipt: result.Receipt, CurrentRejected: result.Kind == AdmittedInvalidCurrent,
		ReporterReplacementRequired: result.ReporterReplacementRequired,
	})
	return true
}

type reporterHello struct {
	ProtocolVersion uint16 `json:"protocolVersion"`
	Locator         string `json:"locator"`
	ClientChallenge []byte `json:"clientChallenge"`
}

type reporterChallenge struct {
	ProtocolVersion uint16 `json:"protocolVersion"`
	ServerChallenge []byte `json:"serverChallenge"`
	ServerProof     []byte `json:"serverProof"`
}

// A submission carries exactly one of Report or Anchor.
type reporterSubmission struct {
	ClientProof []byte            `json:"clientProof"`
	Report      *Report           `json:"report,omitempty"`
	Anchor      *anchorSubmission `json:"anchor,omitempty"`
}

type reporterAcknowledgement struct {
	ProtocolVersion             uint16 `json:"protocolVersion"`
	ConfigurationGeneration     uint64 `json:"configurationGeneration"`
	Receipt                     bool   `json:"receipt"`
	CurrentRejected             bool   `json:"currentRejected,omitempty"`
	ReporterReplacementRequired bool   `json:"reporterReplacementRequired,omitempty"`
	AnchorRegistered            bool   `json:"anchorRegistered,omitempty"`
}

func decodeWire(data []byte, value any) error {
	if len(data) == 0 || len(data) > maximumWireBytes {
		return errors.New("invalid cwd message")
	}
	decoder := json.NewDecoder(bytes.NewReader(data))
	decoder.DisallowUnknownFields()
	if err := decoder.Decode(value); err != nil {
		return errors.New("invalid cwd message")
	}
	if err := decoder.Decode(&struct{}{}); !errors.Is(err, io.EOF) {
		return errors.New("invalid cwd message")
	}
	return nil
}

func writeWire(writer io.Writer, value any) error {
	return json.NewEncoder(writer).Encode(value)
}

func readWireLine(reader *bufio.Reader) ([]byte, error) {
	line, err := reader.ReadSlice('\n')
	if err != nil || len(line) > maximumWireBytes {
		return nil, errors.New("invalid cwd message")
	}
	return line, nil
}
