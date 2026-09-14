package remotecwd

import (
	"path/filepath"
	"testing"
	"time"
)

func TestClaimResolvesOnlyConfiguredLocatorAndRejectsStale(t *testing.T) {
	home := t.TempDir()
	path := filepath.Join(socketDirectoryFixture(t), "claim.sock")
	listener := listenUnixFixture(t, path)
	defer listener.Close()
	service := NewService(DefaultNamespace(home), path, func(Event) bool { return true })
	defer service.Close()
	serveReporterConnections(t, listener, service)
	channel, _ := ParseChannel(fixedChannel)
	if _, err := Claim(home, channel.LocatorHex()); err == nil {
		t.Fatal("unconfigured claim accepted")
	}
	if _, err := service.Configure(fixedChannel); err != nil {
		t.Fatal(err)
	}
	value, err := Claim(home, channel.LocatorHex())
	if err != nil || value != fixedChannel {
		t.Fatalf("claim failed: %v", err)
	}
	if _, err := Claim(home, "00000000000000000000000000000000"); err == nil {
		t.Fatal("different locator accepted")
	}
	service.Close()
	if _, err := Claim(home, channel.LocatorHex()); err == nil {
		t.Fatal("stale claim accepted")
	}
}

func TestClaimWaitHandlesLateConfigurationAndIsBounded(t *testing.T) {
	home := t.TempDir()
	path := filepath.Join(socketDirectoryFixture(t), "claim.sock")
	listener := listenUnixFixture(t, path)
	defer listener.Close()
	service := NewService(DefaultNamespace(home), path, func(Event) bool { return true })
	defer service.Close()
	serveReporterConnections(t, listener, service)
	channel, _ := ParseChannel(fixedChannel)
	go func() { time.Sleep(100 * time.Millisecond); _, _ = service.Configure(fixedChannel) }()
	if value, err := ClaimWithWait(home, channel.LocatorHex(), time.Second); err != nil || value != fixedChannel {
		t.Fatalf("late claim: %v", err)
	}
	start := time.Now()
	if _, err := ClaimWithWait(home, "00000000000000000000000000000000", 100*time.Millisecond); err == nil {
		t.Fatal("missing claim accepted")
	}
	if time.Since(start) > 500*time.Millisecond {
		t.Fatal("claim wait exceeded bound")
	}
}

func TestTwoConfiguredLocatorsClaimTheirOwnChannels(t *testing.T) {
	home := t.TempDir()
	channels := []string{fixedChannel, "v1.AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE.MDEyMzQ1Njc4OTo7PD0-Pw"}
	for index, value := range channels {
		path := filepath.Join(socketDirectoryFixture(t), "claim.sock")
		listener := listenUnixFixture(t, path)
		defer listener.Close()
		service := NewService(DefaultNamespace(home), path, func(Event) bool { return true })
		defer service.Close()
		if _, err := service.Configure(value); err != nil {
			t.Fatal(err)
		}
		serveReporterConnections(t, listener, service)
		channel, _ := ParseChannel(value)
		actual, err := Claim(home, channel.LocatorHex())
		if err != nil || actual != channels[index] {
			t.Fatalf("wrong session claim: %v", err)
		}
	}
	for _, value := range channels {
		channel, _ := ParseChannel(value)
		actual, err := Claim(home, channel.LocatorHex())
		if err != nil || actual != value {
			t.Fatalf("wrong session claim after both configured: %v", err)
		}
	}
}

func TestClaimAttemptCannotOutliveRemainingReadinessBudget(t *testing.T) {
	home := t.TempDir()
	path := filepath.Join(socketDirectoryFixture(t), "slow.sock")
	listener := listenUnixFixture(t, path)
	defer listener.Close()
	channel, _ := ParseChannel(fixedChannel)
	publication, err := Publish(DefaultNamespace(home), channel.LocatorHex(), path)
	if err != nil {
		t.Fatal(err)
	}
	defer publication.Close()
	finished := make(chan struct{})
	go func() {
		defer close(finished)
		connection, err := listener.Accept()
		if err == nil {
			defer connection.Close()
			time.Sleep(100 * time.Millisecond)
		}
	}()
	start := time.Now()
	_, err = ClaimWithWait(home, channel.LocatorHex(), 10*time.Millisecond)
	elapsed := time.Since(start)
	<-finished
	if err == nil {
		t.Fatal("unresponsive service accepted")
	}
	if elapsed >= 40*time.Millisecond {
		t.Fatalf("attempt exceeded remaining budget: %s", elapsed)
	}
}
