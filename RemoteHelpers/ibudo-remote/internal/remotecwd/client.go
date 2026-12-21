package remotecwd

import (
	"bufio"
	"crypto/rand"
	"errors"
	"io"
	"net"
	"os"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"
)

const ReporterDeadline = 50 * time.Millisecond
const maximumReporterInputBytes = MaximumChannelBytes + 16 + 256 + 20 + 4096 + 6

var ErrCurrentRejected = errors.New("current cwd rejected")
var ErrReporterReplacementRequired = errors.New("reporter replacement required")

var errReportUnavailable = errors.New("cwd report unavailable")

// authenticatedConnection is a connection that finished the hello/challenge handshake.
type authenticatedConnection struct {
	net.Conn
	reader          *bufio.Reader
	clientChallenge []byte
	serverChallenge []byte
}

// dialAuthenticated resolves the channel's ingress, connects and verifies the server proof.
func dialAuthenticated(home string, channel Channel, deadline time.Time) (*authenticatedConnection, error) {
	socketPath, err := Resolve(DefaultNamespace(home), channel.LocatorHex())
	if err != nil || time.Now().After(deadline) {
		return nil, errReportUnavailable
	}
	connection, err := net.DialTimeout("unix", socketPath, time.Until(deadline))
	if err != nil {
		return nil, errReportUnavailable
	}
	_ = connection.SetDeadline(deadline)
	clientChallenge := make([]byte, 32)
	if _, err := rand.Read(clientChallenge); err != nil {
		connection.Close()
		return nil, errReportUnavailable
	}
	if writeWire(connection, reporterHello{ProtocolVersion: wireVersion, Locator: channel.LocatorHex(), ClientChallenge: clientChallenge}) != nil {
		connection.Close()
		return nil, errReportUnavailable
	}
	reader := bufio.NewReaderSize(connection, maximumWireBytes)
	line, err := readWireLine(reader)
	if err != nil {
		connection.Close()
		return nil, errReportUnavailable
	}
	var challenge reporterChallenge
	if decodeWire(line, &challenge) != nil || challenge.ProtocolVersion != wireVersion || len(challenge.ServerChallenge) != 32 || !channel.VerifyServerProof(clientChallenge, challenge.ServerChallenge, challenge.ServerProof) {
		connection.Close()
		return nil, errReportUnavailable
	}
	return &authenticatedConnection{Conn: connection, reader: reader, clientChallenge: clientChallenge, serverChallenge: challenge.ServerChallenge}, nil
}

func (connection *authenticatedConnection) readAcknowledgement() (reporterAcknowledgement, error) {
	line, err := readWireLine(connection.reader)
	if err != nil {
		return reporterAcknowledgement{}, errReportUnavailable
	}
	var acknowledgement reporterAcknowledgement
	if decodeWire(line, &acknowledgement) != nil || acknowledgement.ProtocolVersion != wireVersion || acknowledgement.ConfigurationGeneration == 0 {
		return reporterAcknowledgement{}, errReportUnavailable
	}
	return acknowledgement, nil
}

func ReportFromStdin(input io.Reader, home string) error {
	return ReportFromStdinWithin(input, home, ReporterDeadline)
}

// ReportFromStdinWithin lets tests widen the shell hook's budget so a loaded machine cannot expire it.
func ReportFromStdinWithin(input io.Reader, home string, budget time.Duration) error {
	deadline := time.Now().Add(budget)
	report, channelValue, err := readReporterInput(input)
	if err != nil {
		return errReportUnavailable
	}
	channel, err := ParseChannel(channelValue)
	if err != nil {
		return errReportUnavailable
	}
	connection, err := dialAuthenticated(home, channel, deadline)
	if err != nil {
		return err
	}
	defer connection.Close()
	if writeWire(connection, reporterSubmission{ClientProof: channel.ClientProof(connection.clientChallenge, connection.serverChallenge), Report: &report}) != nil {
		return errReportUnavailable
	}
	acknowledgement, err := connection.readAcknowledgement()
	if err != nil {
		return err
	}
	if acknowledgement.CurrentRejected && !acknowledgement.Receipt {
		return ErrCurrentRejected
	}
	if acknowledgement.ReporterReplacementRequired && !acknowledgement.Receipt {
		return ErrReporterReplacementRequired
	}
	if !acknowledgement.Receipt {
		return errReportUnavailable
	}
	return nil
}

func readReporterInput(input io.Reader) (Report, string, error) {
	reader := bufio.NewReaderSize(input, 512)
	channel, err := readBoundedNULField(reader, MaximumChannelBytes)
	if err != nil {
		return Report{}, "", err
	}
	shell, err := readBoundedNULField(reader, 16)
	if err != nil {
		return Report{}, "", err
	}
	reporter, err := readBoundedNULField(reader, 256)
	if err != nil {
		return Report{}, "", err
	}
	sequenceValue, err := readBoundedNULField(reader, 20)
	if err != nil {
		return Report{}, "", err
	}
	sequence, err := strconv.ParseUint(string(sequenceValue), 10, 64)
	if err != nil {
		return Report{}, "", err
	}
	report := Report{ReporterInstanceID: string(reporter), ReportSequence: sequence, Shell: Shell(shell)}
	if !validReporterID(report.ReporterInstanceID) || (report.Shell != Bash && report.Shell != Zsh) {
		return Report{}, "", errors.New("invalid cwd controls")
	}
	path, valid := readRawPath(reader)
	if valid {
		report.Path = string(path)
	}
	return report, string(channel), nil
}

func readBoundedNULField(reader *bufio.Reader, maximum int) ([]byte, error) {
	field := make([]byte, 0, maximum)
	for {
		fragment, err := reader.ReadSlice(0)
		content := fragment
		if err == nil {
			content = fragment[:len(fragment)-1]
		}
		if len(field)+len(content) > maximum {
			return nil, errors.New("invalid cwd controls")
		}
		field = append(field, content...)
		if err == nil {
			return field, nil
		}
		if !errors.Is(err, bufio.ErrBufferFull) {
			return nil, errors.New("invalid cwd controls")
		}
	}
}

func readRawPath(reader *bufio.Reader) ([]byte, bool) {
	path := make([]byte, 0, maximumPathBytes)
	for {
		fragment, err := reader.ReadSlice(0)
		content := fragment
		if err == nil {
			content = fragment[:len(fragment)-1]
		}
		if len(path)+len(content) > maximumPathBytes {
			return nil, false
		}
		path = append(path, content...)
		if err == nil {
			if _, trailing := reader.ReadByte(); !errors.Is(trailing, io.EOF) {
				return nil, false
			}
			return path, utf8.Valid(path) && validPath(string(path))
		}
		if !errors.Is(err, bufio.ErrBufferFull) {
			return nil, false
		}
	}
}

func readNULFields(input io.Reader, expected int) ([]string, error) {
	data, err := io.ReadAll(io.LimitReader(input, maximumReporterInputBytes+1))
	if err != nil || len(data) == 0 || len(data) > maximumReporterInputBytes || data[len(data)-1] != 0 {
		return nil, errors.New("invalid cwd input")
	}
	parts := strings.Split(string(data[:len(data)-1]), "\x00")
	if len(parts) != expected {
		return nil, errors.New("invalid cwd input")
	}
	return parts, nil
}

func RenderFromStdin(input io.Reader) ([]byte, error) {
	fields, err := readNULFields(input, 2)
	if err != nil {
		return nil, errors.New("shell integration unavailable")
	}
	if fields[0] == "session" {
		return RenderSession(fields[1])
	}
	return RenderScript(Shell(fields[0]), fields[1])
}

func UserHome() (string, error) {
	home := os.Getenv("HOME")
	if !strings.HasPrefix(home, "/") || len(home) > 4096 || strings.ContainsAny(home, "\x00\n\r") {
		return "", errors.New("cwd report unavailable")
	}
	return home, nil
}
