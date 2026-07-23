package remotecwd

import (
	"bufio"
	"bytes"
	"fmt"
	"net"
	"path/filepath"
	"testing"
	"time"
)

func TestReporterHistoryBoundaryClearsWithoutReceiptAndRecoversAfterReplacement(t *testing.T) {
	home := t.TempDir()
	path := filepath.Join(socketDirectoryFixture(t), "cwd.sock")
	listener := listenUnixFixture(t, path)
	defer listener.Close()
	events := make(chan Event, MaximumRetiredReporters+3)
	service := NewService(DefaultNamespace(home), path, func(event Event) bool {
		events <- event
		return true
	})
	defer service.Close()
	if _, err := service.Configure(fixedChannel); err != nil {
		t.Fatal(err)
	}
	serveReporterConnections(t, listener, service)
	for index := 0; index <= MaximumRetiredReporters; index++ {
		input := reportInput(fixedChannel, "bash", fmt.Sprintf("reporter-%d", index), "0", fmt.Sprintf("/%d", index))
		if err := ReportFromStdin(bytes.NewReader(input), home); err != nil {
			t.Fatalf("rotation %d: %v", index, err)
		}
		if event := <-events; event.InvalidCurrent || event.Path != fmt.Sprintf("/%d", index) {
			t.Fatalf("rotation %d event=%+v", index, event)
		}
	}
	overflow := reportInput(fixedChannel, "bash", "reporter-overflow", "0", "/private/overflow")
	if err := ReportFromStdin(bytes.NewReader(overflow), home); err != ErrCurrentRejected {
		t.Fatalf("overflow error=%v", err)
	}
	if event := <-events; !event.InvalidCurrent || event.Path != "" {
		t.Fatalf("overflow event=%+v", event)
	}
	if err := ReportFromStdin(bytes.NewReader(reportInput(fixedChannel, "bash", "reporter-retry", "0", "/retry")), home); err == nil {
		t.Fatal("unchanged retry received receipt")
	}
	if err := ReportFromStdin(bytes.NewReader(reportInput(fixedChannel, "bash", "reporter-0", "0", "/old")), home); err == nil {
		t.Fatal("retired replay received receipt")
	}
	select {
	case event := <-events:
		t.Fatalf("retry or replay event=%+v", event)
	default:
	}
	replacement := "v1.AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE.ICEiIyQlJicoKSorLC0uLw"
	if _, err := service.Configure(replacement); err != nil {
		t.Fatal(err)
	}
	fresh := reportInput(replacement, "bash", "reporter-overflow", "0", "/fresh")
	if err := ReportFromStdin(bytes.NewReader(fresh), home); err != nil {
		t.Fatal(err)
	}
	if event := <-events; event.Path != "/fresh" || event.ReporterInstanceID != "reporter-overflow" {
		t.Fatalf("fresh event=%+v", event)
	}
}

func TestConfigureIssuesMonotonicGenerations(t *testing.T) {
	home := t.TempDir()
	socketPath := filepath.Join(socketDirectoryFixture(t), "cwd.sock")
	listener := listenUnixFixture(t, socketPath)
	defer listener.Close()
	service := NewService(DefaultNamespace(home), socketPath, func(Event) bool { return true })
	defer service.Close()
	first, err := service.Configure(fixedChannel)
	if err != nil {
		t.Fatal(err)
	}
	second, err := service.Configure("v1.AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE.ICEiIyQlJicoKSorLC0uLw")
	if err != nil {
		t.Fatal(err)
	}
	if first != 1 || second != 2 {
		t.Fatalf("generations=%d,%d", first, second)
	}
}

func TestReporterAuthenticatesAndReceivesOnlyQueueAdmissionReceipt(t *testing.T) {
	home := t.TempDir()
	directory := socketDirectoryFixture(t)
	path := filepath.Join(directory, "cwd.sock")
	listener := listenUnixFixture(t, path)
	defer listener.Close()
	events := make(chan Event, 1)
	service := NewService(DefaultNamespace(home), path, func(event Event) bool {
		events <- event
		return true
	})
	defer service.Close()
	if _, err := service.Configure(fixedChannel); err != nil {
		t.Fatal(err)
	}
	serveReporterConnections(t, listener, service)
	input := reportInput(fixedChannel, "bash", "reporter-1", "0", "/srv/app")
	if err := ReportFromStdin(bytes.NewReader(input), home); err != nil {
		t.Fatal(err)
	}
	select {
	case event := <-events:
		if event.Path != "/srv/app" || event.ReportSequence != 0 {
			t.Fatalf("event=%+v", event)
		}
	case <-time.After(time.Second):
		t.Fatal("report was not admitted")
	}
	if err := ReportFromStdin(bytes.NewReader(input), home); err != nil {
		t.Fatal("exact current receipt was not confirmed")
	}
	select {
	case event := <-events:
		t.Fatalf("unchanged receipt re-enqueued event=%+v", event)
	default:
	}
}

func TestReporterWrongSecretAndQueueRefusalFailWithinDeadline(t *testing.T) {
	home := t.TempDir()
	directory := socketDirectoryFixture(t)
	path := filepath.Join(directory, "cwd.sock")
	listener := listenUnixFixture(t, path)
	defer listener.Close()
	service := NewService(DefaultNamespace(home), path, func(Event) bool { return false })
	defer service.Close()
	if _, err := service.Configure(fixedChannel); err != nil {
		t.Fatal(err)
	}
	serveReporterConnections(t, listener, service)
	wrongSecret := "v1.AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE.ICEiIyQlJicoKSorLC0uLw"
	for _, channel := range []string{wrongSecret, fixedChannel} {
		start := time.Now()
		err := ReportFromStdin(bytes.NewReader(reportInput(channel, "zsh", "reporter", "0", "/srv")), home)
		if err == nil {
			t.Fatalf("channel accepted: %s", channel)
		}
		if elapsed := time.Since(start); elapsed > 150*time.Millisecond {
			t.Fatalf("deadline exceeded: %s", elapsed)
		}
	}
}

func TestInvalidCurrentRejectionAllowsNextSequenceToRecover(t *testing.T) {
	home := t.TempDir()
	directory := socketDirectoryFixture(t)
	path := filepath.Join(directory, "cwd.sock")
	listener := listenUnixFixture(t, path)
	defer listener.Close()
	events := make(chan Event, 3)
	service := NewService(DefaultNamespace(home), path, func(event Event) bool {
		events <- event
		return true
	})
	defer service.Close()
	if _, err := service.Configure(fixedChannel); err != nil {
		t.Fatal(err)
	}
	serveReporterConnections(t, listener, service)
	if err := ReportFromStdin(bytes.NewReader(reportInput(fixedChannel, "bash", "active", "0", "/one")), home); err != nil {
		t.Fatal(err)
	}
	<-events
	if err := ReportFromStdin(bytes.NewReader(reportInput(fixedChannel, "bash", "active", "1", "relative")), home); err != ErrCurrentRejected {
		t.Fatalf("invalid error=%v", err)
	}
	invalid := <-events
	if !invalid.InvalidCurrent || invalid.Path != "" {
		t.Fatalf("invalid event=%+v", invalid)
	}
	if err := ReportFromStdin(bytes.NewReader(reportInput(fixedChannel, "bash", "active", "2", "/two")), home); err != nil {
		t.Fatal(err)
	}
	recovered := <-events
	if recovered.Path != "/two" || recovered.ReportSequence != 2 {
		t.Fatalf("recovered=%+v", recovered)
	}
}

func TestAuthenticatedInvalidRawPathsClearCurrentWithoutReceipt(t *testing.T) {
	home := t.TempDir()
	directory := socketDirectoryFixture(t)
	path := filepath.Join(directory, "cwd.sock")
	listener := listenUnixFixture(t, path)
	defer listener.Close()
	events := make(chan Event, 4)
	service := NewService(DefaultNamespace(home), path, func(event Event) bool {
		events <- event
		return true
	})
	defer service.Close()
	if _, err := service.Configure(fixedChannel); err != nil {
		t.Fatal(err)
	}
	serveReporterConnections(t, listener, service)
	if err := ReportFromStdin(bytes.NewReader(reportInput(fixedChannel, "bash", "raw-path", "0", "/current")), home); err != nil {
		t.Fatal(err)
	}
	<-events

	invalidUTF8 := append([]byte{'/', 0xff}, 0)
	if err := ReportFromStdin(bytes.NewReader(reportInputBytes(fixedChannel, "bash", "raw-path", "1", invalidUTF8)), home); err != ErrCurrentRejected {
		t.Fatalf("invalid UTF-8 error=%v", err)
	}
	assertInvalidCurrentEvent(t, <-events, 1)

	oversized := append(bytes.Repeat([]byte{'x'}, maximumReporterInputBytes*8), 0)
	if err := ReportFromStdin(bytes.NewReader(reportInputBytes(fixedChannel, "bash", "raw-path", "2", oversized)), home); err != ErrCurrentRejected {
		t.Fatalf("oversized path error=%v", err)
	}
	assertInvalidCurrentEvent(t, <-events, 2)

	if err := ReportFromStdin(bytes.NewReader(reportInputBytes(fixedChannel, "bash", "raw-path", "1", invalidUTF8)), home); err == nil {
		t.Fatal("stale invalid report received a receipt")
	}
	wrongSecret := "v1.AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE.ICEiIyQlJicoKSorLC0uLw"
	if err := ReportFromStdin(bytes.NewReader(reportInputBytes(wrongSecret, "bash", "raw-path", "3", invalidUTF8)), home); err == nil {
		t.Fatal("unauthenticated invalid report succeeded")
	}
	select {
	case event := <-events:
		t.Fatalf("stale or unauthenticated invalid event=%+v", event)
	default:
	}
}

func assertInvalidCurrentEvent(t *testing.T, event Event, sequence uint64) {
	t.Helper()
	if !event.InvalidCurrent || event.Path != "" || event.ReportSequence != sequence || event.ReporterInstanceID != "raw-path" {
		t.Fatalf("invalid event=%+v", event)
	}
}

func TestReplacementInvalidatesOldReceiptAndAcceptsSamePathFromNewChannel(t *testing.T) {
	home := t.TempDir()
	directory := socketDirectoryFixture(t)
	path := filepath.Join(directory, "cwd.sock")
	listener := listenUnixFixture(t, path)
	defer listener.Close()
	events := make(chan Event, 2)
	service := NewService(DefaultNamespace(home), path, func(event Event) bool {
		events <- event
		return true
	})
	defer service.Close()
	if _, err := service.Configure(fixedChannel); err != nil {
		t.Fatal(err)
	}
	serveReporterConnections(t, listener, service)
	first := reportInput(fixedChannel, "zsh", "first", "0", "/same")
	if err := ReportFromStdin(bytes.NewReader(first), home); err != nil {
		t.Fatal(err)
	}
	<-events
	replacement := "v1.AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE.ICEiIyQlJicoKSorLC0uLw"
	if _, err := service.Configure(replacement); err != nil {
		t.Fatal(err)
	}
	advanced := reportInput(replacement, "zsh", "first", "1", "/same")
	if err := ReportFromStdin(bytes.NewReader(advanced), home); err != ErrReporterReplacementRequired {
		t.Fatalf("replacement error=%v", err)
	}
	second := reportInput(replacement, "zsh", "second", "0", "/same")
	if err := ReportFromStdin(bytes.NewReader(second), home); err != nil {
		t.Fatal(err)
	}
	if event := <-events; event.ReporterInstanceID != "second" || event.Path != "/same" {
		t.Fatalf("event=%+v", event)
	}
}

func TestReplacementBetweenAdmissionAndReceiptSuppressesOldAcknowledgement(t *testing.T) {
	home := t.TempDir()
	directory := socketDirectoryFixture(t)
	path := filepath.Join(directory, "cwd.sock")
	listener := listenUnixFixture(t, path)
	defer listener.Close()
	events := make(chan Event, 1)
	service := NewService(DefaultNamespace(home), path, func(event Event) bool {
		events <- event
		return true
	})
	defer service.Close()
	if _, err := service.Configure(fixedChannel); err != nil {
		t.Fatal(err)
	}
	serveReporterConnections(t, listener, service)
	reached := make(chan struct{})
	release := make(chan struct{})
	service.beforeReceipt = func() {
		close(reached)
		<-release
	}
	reported := make(chan error, 1)
	go func() {
		reported <- ReportFromStdin(bytes.NewReader(reportInput(fixedChannel, "bash", "old", "0", "/old")), home)
	}()
	<-reached
	replacement := "v1.AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE.ICEiIyQlJicoKSorLC0uLw"
	if _, err := service.Configure(replacement); err != nil {
		t.Fatal(err)
	}
	close(release)
	if err := <-reported; err == nil {
		t.Fatal("old generation received a receipt")
	}
	event := <-events
	if event.ConfigurationGeneration != 1 || event.Path != "/old" {
		t.Fatalf("event=%+v", event)
	}
}

func TestReporterDeadlineCanExpireAfterQueueAdmissionWithoutReceipt(t *testing.T) {
	home := t.TempDir()
	directory := socketDirectoryFixture(t)
	path := filepath.Join(directory, "cwd.sock")
	listener := listenUnixFixture(t, path)
	defer listener.Close()
	events := make(chan Event, 1)
	service := NewService(DefaultNamespace(home), path, func(event Event) bool {
		events <- event
		return true
	})
	defer service.Close()
	if _, err := service.Configure(fixedChannel); err != nil {
		t.Fatal(err)
	}
	serveReporterConnections(t, listener, service)
	reached := make(chan struct{})
	release := make(chan struct{})
	service.beforeReceipt = func() {
		close(reached)
		<-release
	}
	started := time.Now()
	reported := make(chan error, 1)
	go func() {
		reported <- ReportFromStdin(bytes.NewReader(reportInput(fixedChannel, "zsh", "slow", "0", "/queued")), home)
	}()
	<-reached
	var reportError error
	select {
	case reportError = <-reported:
	case <-time.After(150 * time.Millisecond):
		t.Fatal("reporter exceeded bounded deadline")
	}
	elapsed := time.Since(started)
	if reportError == nil || elapsed < 35*time.Millisecond || elapsed > 150*time.Millisecond {
		t.Fatalf("error=%v elapsed=%s", reportError, elapsed)
	}
	event := <-events
	if event.Path != "/queued" || event.ConfigurationGeneration != 1 {
		t.Fatalf("event=%+v", event)
	}
	close(release)
}

func serveReporterConnections(t *testing.T, listener *net.UnixListener, service *Service) {
	t.Helper()
	done := make(chan struct{})
	t.Cleanup(func() { close(done) })
	go func() {
		for {
			connection, err := listener.AcceptUnix()
			if err != nil {
				return
			}
			go func() {
				defer connection.Close()
				reader := bufio.NewReaderSize(connection, maximumWireBytes)
				line, err := readWireLine(reader)
				if err == nil {
					service.Handle(connection, line, reader)
				}
			}()
		}
	}()
}

func reportInput(channel, shell, reporter, sequence, path string) []byte {
	return []byte(channel + "\x00" + shell + "\x00" + reporter + "\x00" + sequence + "\x00" + path + "\x00")
}

func reportInputBytes(channel, shell, reporter, sequence string, path []byte) []byte {
	input := []byte(channel + "\x00" + shell + "\x00" + reporter + "\x00" + sequence + "\x00")
	return append(input, path...)
}
