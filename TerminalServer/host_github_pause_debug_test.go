//go:build ibudo_debug

package main

import (
	"context"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"testing"
	"time"
)

func TestGitHubAcceptancePause(t *testing.T) {
	t.Run("file removal", func(t *testing.T) { testGitHubAcceptancePause(t, true) })
	t.Run("restart", func(t *testing.T) { testGitHubAcceptancePause(t, false) })
}

func testGitHubAcceptancePause(t *testing.T, release bool) {
	f := newGitHubWorkflowFixture(t)
	marker := filepath.Join(f.state, "close-accepted")
	blocker := filepath.Join(f.state, "pause-close")
	if err := os.WriteFile(blocker, nil, 0600); err != nil {
		t.Fatal(err)
	}
	observer, _ := f.host("observer", false)
	child := exec.Command(os.Args[0], "-test.run=^TestGitHubDebugCloseProcess$")
	child.Env = append(os.Environ(),
		"IBUDO_DEBUG_PAUSE_AFTER_GITHUB_CLOSE="+blocker,
		"IBUDO_FIXTURE_ACCEPTED_CLOSE="+marker,
		"FIXTURE_ROOT="+f.root, "FIXTURE_SHA="+f.oid,
		"FIXTURE_STATE="+f.state, "FIXTURE_BIN="+f.binaryDir,
	)
	if err := child.Start(); err != nil {
		t.Fatal(err)
	}
	waited := false
	defer func() {
		if !waited {
			_ = child.Process.Kill()
			_ = child.Wait()
		}
	}()
	deadline := time.Now().Add(10 * time.Second)
	for {
		if _, err := os.Stat(marker); err == nil {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("fixture GitHub did not accept the close")
		}
		time.Sleep(10 * time.Millisecond)
	}
	// Give the accepted HTTP response time to reach a worker that would finish
	// immediately if the debug flag were ignored.
	for range 10 {
		row, err := gitHubMutationReceipt(context.Background(), observer.storage, "debug-close")
		if err != nil || row.Phase != githubMutationDispatch || row.Result != nil {
			t.Fatalf("close did not stay at dispatch: %+v %v", row, err)
		}
		time.Sleep(20 * time.Millisecond)
	}
	if release {
		if err := os.Remove(blocker); err != nil {
			t.Fatal(err)
		}
		if err := child.Wait(); err != nil {
			t.Fatalf("child stayed paused after deleting the file: %v", err)
		}
		waited = true
		row, err := gitHubMutationReceipt(context.Background(), observer.storage, "debug-close")
		if err != nil || row.Result == nil || row.Result.Outcome != "applied" {
			t.Fatalf("released close receipt: %+v %v", row.Result, err)
		}
		return
	}
	if err := child.Process.Kill(); err != nil {
		t.Fatal(err)
	}
	_ = child.Wait()
	waited = true

	f.transport = func(r *http.Request) (*http.Response, error) {
		if r.URL.Path != "/graphql" || r.Method != "POST" {
			t.Errorf("restart replayed close: %s %s", r.Method, r.URL.Path)
			return fixtureHTTP(500, "{}")
		}
		return fixtureHTTP(200, f.fixturePR("CLOSED"))
	}
	restarted, repo := f.host("restarted", true)
	receipt := fixtureAwait(t, restarted, githubMutationScope{repo.Root, repo.Token, "debug-close"},
		func(status githubMutationStatus) bool { return status.Result != nil })
	if receipt.Result.Outcome != "applied" || receipt.Result.PullRequestNumber != 7 {
		t.Fatalf("recovered close: %+v", receipt.Result)
	}
}

func TestGitHubDebugCloseProcess(t *testing.T) {
	marker := os.Getenv("IBUDO_FIXTURE_ACCEPTED_CLOSE")
	if marker == "" {
		return
	}
	f := &githubWorkflowFixture{t: t, root: os.Getenv("FIXTURE_ROOT"), oid: os.Getenv("FIXTURE_SHA"),
		state: os.Getenv("FIXTURE_STATE"), binaryDir: os.Getenv("FIXTURE_BIN")}
	f.transport = func(r *http.Request) (*http.Response, error) {
		if r.Method == "PATCH" && r.URL.Path == "/repos/fixture/project/pulls/7" {
			if err := os.WriteFile(marker, nil, 0600); err != nil {
				return nil, err
			}
			return fixtureHTTP(200, `{"number":7,"state":"closed"}`)
		}
		return fixtureHTTP(200, f.fixturePR("OPEN"))
	}
	h, repo := f.host("original", false)
	scope := githubMutationScope{repo.Root, repo.Token, "debug-close"}
	input := f.closeInput()
	fixtureStatus(t, fixtureMutationRPC(t, h, context.Background(), "begin", scope, input))
	fixtureAwait(t, h, scope, func(s githubMutationStatus) bool { return s.Result != nil })
}

func TestGitHubClosePersistsAfterPauseCancellation(t *testing.T) {
	f := newGitHubWorkflowFixture(t)
	blocker := filepath.Join(f.state, "pause-close")
	if err := os.WriteFile(blocker, nil, 0600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("IBUDO_DEBUG_PAUSE_AFTER_GITHUB_CLOSE", blocker)
	h, _ := f.host("epoch", false)
	f.seed(h, "close", "close", githubMutationIntent{Version: 1, PullRequestNumber: 7}, githubMutationDispatch)
	ctx, cancel := context.WithCancel(context.Background())
	row, err := gitHubMutationReceipt(ctx, h.storage, "close")
	if err != nil {
		t.Fatal(err)
	}
	cancel()
	worker := githubMutationWorker{host: h, record: row}
	worker.completeGitHubClose(ctx, 7)
	row, err = gitHubMutationReceipt(context.Background(), h.storage, "close")
	if err != nil || row.Result == nil || row.Result.Outcome != "applied" {
		t.Fatalf("pause cancellation prevented receipt: %+v %v", row.Result, err)
	}
}
