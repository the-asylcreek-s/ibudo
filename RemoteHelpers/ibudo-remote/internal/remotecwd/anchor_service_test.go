package remotecwd

import (
	"errors"
	"os"
	"path/filepath"
	"testing"
	"time"

	"ibudo-remote/procinfo"
)

const replacementChannel = "v1.AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE.ICEiIyQlJicoKSorLC0uLw"

func anchorServiceFixture(t *testing.T) (string, *Service, *fakeKernel) {
	t.Helper()
	home := t.TempDir()
	path := filepath.Join(socketDirectoryFixture(t), "cwd.sock")
	listener := listenUnixFixture(t, path)
	t.Cleanup(func() { listener.Close() })
	service := NewService(DefaultNamespace(home), path, func(Event) bool { return true })
	t.Cleanup(service.Close)
	kernel := newFakeKernel()
	kernel.attach(service.anchors)
	if _, err := service.Configure(fixedChannel); err != nil {
		t.Fatal(err)
	}
	serveReporterConnections(t, listener, service)
	return home, service, kernel
}

type anchorSigner func(channel Channel, challenge, serverChallenge []byte, pid int) []byte

func signAnchor(channel Channel, challenge, serverChallenge []byte, pid int) []byte {
	return channel.AnchorProof(challenge, serverChallenge, pid)
}

// submitAnchor does the handshake as fixedChannel and submits pid with a proof from sign.
func submitAnchor(t *testing.T, home string, pid int, sign anchorSigner, between func()) bool {
	t.Helper()
	channel, _ := ParseChannel(fixedChannel)
	connection, err := dialAuthenticated(home, channel, time.Now().Add(2*time.Second))
	if err != nil {
		t.Fatal(err)
	}
	defer connection.Close()
	if between != nil {
		between()
	}
	submission := reporterSubmission{ClientProof: sign(channel, connection.clientChallenge, connection.serverChallenge, pid), Anchor: &anchorSubmission{PID: pid}}
	if err := writeWire(connection, submission); err != nil {
		t.Fatal(err)
	}
	acknowledgement, err := connection.readAcknowledgement()
	return err == nil && acknowledgement.AnchorRegistered
}

func TestAnchorHandshakeRegistersAValidProcess(t *testing.T) {
	t.Parallel()
	home, service, kernel := anchorServiceFixture(t)
	kernel.set(shellProcess(4242))
	if err := RegisterAnchor(home, anchorLocator, 4242, time.Now().Add(5*time.Second)); err != nil {
		t.Fatal(err)
	}
	if record, _, err := service.anchors.load(anchorLocator); err != nil || record.PID != 4242 || record.TTYDev != 7 {
		t.Fatalf("record %+v: %v", record, err)
	}
	if err := RegisterAnchor(home, anchorLocator, 4242, time.Now().Add(5*time.Second)); err != nil {
		t.Fatalf("repeat registration: %v", err)
	}
	kernel.set(shellProcess(4343))
	if err := RegisterAnchor(home, anchorLocator, 4343, time.Now().Add(5*time.Second)); err == nil {
		t.Fatal("a live anchor was replaced")
	}
}

func TestAnchorHandshakeRejectsInvalidSubmissions(t *testing.T) {
	t.Parallel()
	wrongSecret, _ := ParseChannel(replacementChannel)
	otherUID := shellProcess(4242)
	otherUID.UID++
	otherEUID := shellProcess(4242)
	otherEUID.EUID++
	noTTY := shellProcess(4242)
	noTTY.TTY, noTTY.TPGID = 0, 0
	noForeground := shellProcess(4242)
	noForeground.TPGID = 0
	noStart := shellProcess(4242)
	noStart.Start = ""
	for name, test := range map[string]struct {
		process procinfo.Info
		pid     int
		sign    anchorSigner
		between func(*Service)
	}{
		"wrong secret": {shellProcess(4242), 4242, func(_ Channel, cc, sc []byte, pid int) []byte { return wrongSecret.AnchorProof(cc, sc, pid) }, nil},
		"report proof": {shellProcess(4242), 4242, func(channel Channel, cc, sc []byte, _ int) []byte { return channel.ClientProof(cc, sc) }, nil},
		"other pid":    {shellProcess(4242), 4242, func(channel Channel, cc, sc []byte, pid int) []byte { return channel.AnchorProof(cc, sc, pid+1) }, nil},
		"stale generation": {shellProcess(4242), 4242, signAnchor, func(service *Service) {
			if _, err := service.Configure(fixedChannel); err != nil {
				panic(err)
			}
		}},
		"other uid":     {otherUID, 4242, signAnchor, nil},
		"other euid":    {otherEUID, 4242, signAnchor, nil},
		"no tty":        {noTTY, 4242, signAnchor, nil},
		"no foreground": {noForeground, 4242, signAnchor, nil},
		"no start":      {noStart, 4242, signAnchor, nil},
		"unknown pid":   {shellProcess(1), 4242, signAnchor, nil},
		"pid zero":      {shellProcess(4242), 0, signAnchor, nil},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			home, service, kernel := anchorServiceFixture(t)
			kernel.set(test.process)
			var between func()
			if test.between != nil {
				between = func() { test.between(service) }
			}
			if submitAnchor(t, home, test.pid, test.sign, between) {
				t.Fatal("submission acknowledged")
			}
			if _, _, err := service.anchors.load(anchorLocator); !errors.Is(err, ErrNoAnchor) {
				t.Fatalf("record written: %v", err)
			}
		})
	}
}

func TestAnchorSubmissionMustCarryExactlyOneOfReportOrAnchor(t *testing.T) {
	t.Parallel()
	home, service, kernel := anchorServiceFixture(t)
	kernel.set(shellProcess(4242))
	channel, _ := ParseChannel(fixedChannel)
	for name, build := range map[string]func(cc, sc []byte) reporterSubmission{
		"both": func(cc, sc []byte) reporterSubmission {
			return reporterSubmission{ClientProof: channel.AnchorProof(cc, sc, 4242), Report: &Report{ReporterInstanceID: "r", Shell: Bash, Path: "/"}, Anchor: &anchorSubmission{PID: 4242}}
		},
		"neither": func(cc, sc []byte) reporterSubmission {
			return reporterSubmission{ClientProof: channel.ClientProof(cc, sc)}
		},
	} {
		connection, err := dialAuthenticated(home, channel, time.Now().Add(2*time.Second))
		if err != nil {
			t.Fatal(err)
		}
		if err := writeWire(connection, build(connection.clientChallenge, connection.serverChallenge)); err != nil {
			t.Fatal(err)
		}
		if _, err := connection.readAcknowledgement(); err == nil {
			t.Fatalf("%s: acknowledged", name)
		}
		connection.Close()
	}
	if _, _, err := service.anchors.load(anchorLocator); !errors.Is(err, ErrNoAnchor) {
		t.Fatalf("record written: %v", err)
	}
}

func TestAnchorSurvivesHelperReplacementAndNeedsNoReport(t *testing.T) {
	t.Parallel()
	home, first, kernel := anchorServiceFixture(t)
	anchor := shellProcess(4242)
	kernel.set(anchor)
	if err := RegisterAnchor(home, anchorLocator, 4242, time.Now().Add(5*time.Second)); err != nil {
		t.Fatal(err)
	}
	first.Close()
	if _, err := os.Lstat(first.anchors.path(anchorLocator)); err != nil {
		t.Fatalf("Close removed the anchor: %v", err)
	}
	deadLocator := "000102030405060708090a0b0c0d0e0f"
	deadProcess := shellProcess(900)
	kernel.set(deadProcess)
	if err := first.anchors.register(deadLocator, deadProcess); err != nil {
		t.Fatal(err)
	}
	kernel.kill(deadProcess.PID)

	socket := filepath.Join(socketDirectoryFixture(t), "second.sock")
	listener := listenUnixFixture(t, socket)
	t.Cleanup(func() { listener.Close() })
	second := NewService(DefaultNamespace(home), socket, func(Event) bool { return true })
	t.Cleanup(second.Close)
	kernel.attach(second.anchors)
	if _, err := second.Configure(fixedChannel); err != nil {
		t.Fatal(err)
	}
	kernel.groups[4242] = []procinfo.Info{anchor}
	foreground, err := second.Foreground(anchorLocator)
	if err != nil || foreground.PID != 4242 {
		t.Fatalf("foreground after replacement: %+v %v", foreground, err)
	}
	if _, err := os.Lstat(second.anchors.path(deadLocator)); !os.IsNotExist(err) {
		t.Fatalf("dead record survived Configure: %v", err)
	}
}
