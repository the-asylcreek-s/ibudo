package ports

import (
	"context"
	"net"
	"os"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func TestHostPortsDiscoverOwnedListener(t *testing.T) {
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	result := Scan(context.Background())
	if result.Listeners.ExitCode != 0 {
		t.Fatalf("lsof failed: %d", result.Listeners.ExitCode)
	}
	port := strconv.Itoa(listener.Addr().(*net.TCPAddr).Port)
	if !strings.Contains(string(result.Listeners.Stdout), "n127.0.0.1:"+port+"\n") {
		t.Fatal("listener missing")
	}
	if !strings.Contains(string(result.Processes.Stdout), strconv.Itoa(os.Getpid())) {
		t.Fatal("listener process metadata missing")
	}
}

func TestHostListenerPIDsAreValidatedAndDeduplicated(t *testing.T) {
	pids := hostListenerPIDs([]byte("p12\np3\np12\np-1\np0\np3,4\np3;echo bad\ncnothing\n"))
	if strings.Join(pids, ",") != "3,12" {
		t.Fatalf("unexpected PIDs: %v", pids)
	}
}

func TestConcurrentScansShareOneRun(t *testing.T) {
	var runs atomic.Int32
	release := make(chan struct{})
	original := runScan
	runScan = func(context.Context) hostPortScan {
		runs.Add(1)
		<-release
		return hostPortScan{Listeners: hostPortProcessResult{Stdout: []byte("shared")}}
	}
	defer func() { runScan = original }()
	var wg sync.WaitGroup
	results := make([]string, 4)
	for i := range results {
		wg.Add(1)
		go func() {
			defer wg.Done()
			results[i] = string(Scan(context.Background()).Listeners.Stdout)
		}()
	}
	// Every caller must have joined the in-flight scan before it finishes.
	for {
		flight.Lock()
		joined := flight.call != nil && flight.call.waiters == len(results)
		flight.Unlock()
		if joined {
			break
		}
		time.Sleep(time.Millisecond)
	}
	close(release)
	wg.Wait()
	if runs.Load() != 1 {
		t.Fatalf("%d scans ran, want 1", runs.Load())
	}
	for _, result := range results {
		if result != "shared" {
			t.Fatalf("unexpected result %q", result)
		}
	}
}

func TestCancelledWaiterDoesNotStopSharedScan(t *testing.T) {
	release := make(chan struct{})
	original := runScan
	runScan = func(ctx context.Context) hostPortScan {
		select {
		case <-release:
			return hostPortScan{Listeners: hostPortProcessResult{Stdout: []byte("done")}}
		case <-ctx.Done():
			return hostPortScan{Listeners: hostPortProcessResult{Cancelled: true}}
		}
	}
	defer func() { runScan = original }()
	ctx, cancel := context.WithCancel(context.Background())
	cancelled := make(chan hostPortScan)
	go func() { cancelled <- Scan(ctx) }()
	other := make(chan hostPortScan)
	for {
		flight.Lock()
		started := flight.call != nil
		flight.Unlock()
		if started {
			break
		}
		time.Sleep(time.Millisecond)
	}
	go func() { other <- Scan(context.Background()) }()
	for {
		flight.Lock()
		joined := flight.call != nil && flight.call.waiters == 2
		flight.Unlock()
		if joined {
			break
		}
		time.Sleep(time.Millisecond)
	}
	cancel()
	if result := <-cancelled; !result.Listeners.Cancelled {
		t.Fatal("cancelled caller should report cancellation")
	}
	close(release)
	if result := <-other; string(result.Listeners.Stdout) != "done" {
		t.Fatalf("remaining waiter lost the scan: %+v", result.Listeners)
	}
}

func TestLastCancelledWaiterClearsFlightForNextCaller(t *testing.T) {
	firstCancelled := make(chan struct{})
	releaseFirst := make(chan struct{})
	var runs atomic.Int32
	original := runScan
	runScan = func(ctx context.Context) hostPortScan {
		if runs.Add(1) == 1 {
			<-ctx.Done()
			close(firstCancelled)
			<-releaseFirst
			return hostPortScan{Listeners: hostPortProcessResult{Cancelled: true}}
		}
		return hostPortScan{Listeners: hostPortProcessResult{Stdout: []byte("fresh")}}
	}
	defer func() { runScan = original }()
	ctx, cancel := context.WithCancel(context.Background())
	firstDone := make(chan hostPortScan)
	go func() { firstDone <- Scan(ctx) }()
	for {
		flight.Lock()
		started := flight.call != nil
		flight.Unlock()
		if started {
			break
		}
		time.Sleep(time.Millisecond)
	}
	cancel()
	if result := <-firstDone; !result.Listeners.Cancelled {
		t.Fatal("first caller should observe cancellation")
	}
	<-firstCancelled
	// First scan goroutine is still winding down, so a new caller must start a fresh scan.
	if result := Scan(context.Background()); result.Listeners.Cancelled || string(result.Listeners.Stdout) != "fresh" {
		t.Fatalf("second caller joined dying scan: %+v", result)
	}
	close(releaseFirst)
	if runs.Load() != 2 {
		t.Fatalf("%d scans ran, want 2", runs.Load())
	}
}
