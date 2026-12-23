package portscan

import (
	"context"
	"errors"
	"net"
	"os"
	"reflect"
	"slices"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func TestScanListsAnOwnedListener(t *testing.T) {
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	result, err := Scan(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	port := listener.Addr().(*net.TCPAddr).Port
	index := slices.IndexFunc(result.Listeners, func(row Listener) bool { return row.Port == port })
	if index < 0 {
		t.Fatal("listener missing")
	}
	row := result.Listeners[index]
	if row.PID != os.Getpid() || row.Command == "" || !reflect.DeepEqual(row.Addresses, []Address{{Address: "127.0.0.1"}}) {
		t.Fatalf("unexpected row: %+v", row)
	}
}

func TestLsofOutputIsGroupedByPortAndProcess(t *testing.T) {
	output := "p12\ncnode\n" +
		"f1\ntIPv4\nn*:3000\n" +
		"f2\ntIPv6\nn*:3000\n" +
		"f3\ntIPv6\nn[::1]:3000\n" +
		"f4\ntIPv6\nn[::1]:3000\n" +
		"f5\ntIPv6\nn[::ffff:127.0.0.1]:80\n" +
		"p13\ncother\n" +
		"f6\ntIPv4\nn127.0.0.1:3000\n" +
		"f7\ntIPv4\nnlocalhost:70000\n"
	want := []Listener{
		{Port: 80, PID: 12, Command: "node", Addresses: []Address{{Address: "127.0.0.1"}}},
		{Port: 3000, PID: 12, Command: "node", Addresses: []Address{{Address: "*"}, {Address: "*", IPv6: true}, {Address: "::1", IPv6: true}}},
		{Port: 3000, PID: 13, Command: "other", Addresses: []Address{{Address: "127.0.0.1"}}},
	}
	if got := parseLsof([]byte(output)).Listeners; !reflect.DeepEqual(got, want) {
		t.Fatalf("got %+v", got)
	}
}

func scanned(port int) Result {
	return Result{Listeners: []Listener{{Port: port}}}
}

func waitForWaiters(count int) {
	for {
		flight.Lock()
		joined := flight.call != nil && flight.call.waiters == count
		flight.Unlock()
		if joined {
			return
		}
		time.Sleep(time.Millisecond)
	}
}

func TestConcurrentScansShareOneRun(t *testing.T) {
	var runs atomic.Int32
	release := make(chan struct{})
	original := runScan
	runScan = func(context.Context) (Result, error) {
		runs.Add(1)
		<-release
		return scanned(1), nil
	}
	defer func() { runScan = original }()
	var wg sync.WaitGroup
	results := make([]Result, 4)
	for i := range results {
		wg.Add(1)
		go func() {
			defer wg.Done()
			results[i], _ = Scan(context.Background())
		}()
	}
	// Every caller must have joined the in-flight scan before it finishes.
	waitForWaiters(len(results))
	close(release)
	wg.Wait()
	if runs.Load() != 1 {
		t.Fatalf("%d scans ran, want 1", runs.Load())
	}
	for _, result := range results {
		if !reflect.DeepEqual(result, scanned(1)) {
			t.Fatalf("unexpected result %+v", result)
		}
	}
}

func TestCancelledWaiterDoesNotStopSharedScan(t *testing.T) {
	release := make(chan struct{})
	original := runScan
	runScan = func(ctx context.Context) (Result, error) {
		select {
		case <-release:
			return scanned(1), nil
		case <-ctx.Done():
			return Result{}, ctx.Err()
		}
	}
	defer func() { runScan = original }()
	ctx, cancel := context.WithCancel(context.Background())
	cancelled := make(chan error)
	go func() {
		_, err := Scan(ctx)
		cancelled <- err
	}()
	waitForWaiters(1)
	other := make(chan Result)
	go func() {
		result, _ := Scan(context.Background())
		other <- result
	}()
	waitForWaiters(2)
	cancel()
	if err := <-cancelled; !errors.Is(err, context.Canceled) {
		t.Fatalf("cancelled caller got %v", err)
	}
	close(release)
	if result := <-other; !reflect.DeepEqual(result, scanned(1)) {
		t.Fatalf("remaining waiter lost the scan: %+v", result)
	}
}

func TestLastCancelledWaiterClearsFlightForNextCaller(t *testing.T) {
	firstCancelled := make(chan struct{})
	releaseFirst := make(chan struct{})
	var runs atomic.Int32
	original := runScan
	runScan = func(ctx context.Context) (Result, error) {
		if runs.Add(1) == 1 {
			<-ctx.Done()
			close(firstCancelled)
			<-releaseFirst
			return Result{}, ctx.Err()
		}
		return scanned(2), nil
	}
	defer func() { runScan = original }()
	ctx, cancel := context.WithCancel(context.Background())
	firstDone := make(chan error)
	go func() {
		_, err := Scan(ctx)
		firstDone <- err
	}()
	waitForWaiters(1)
	cancel()
	if err := <-firstDone; !errors.Is(err, context.Canceled) {
		t.Fatalf("first caller got %v", err)
	}
	<-firstCancelled
	// First scan goroutine is still winding down, so a new caller must start a fresh scan.
	if result, err := Scan(context.Background()); err != nil || !reflect.DeepEqual(result, scanned(2)) {
		t.Fatalf("second caller joined dying scan: %+v %v", result, err)
	}
	close(releaseFirst)
	if runs.Load() != 2 {
		t.Fatalf("%d scans ran, want 2", runs.Load())
	}
}
