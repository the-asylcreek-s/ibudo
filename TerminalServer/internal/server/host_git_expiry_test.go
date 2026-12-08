package server

import (
	"bytes"
	"os"
	"os/exec"
	"path/filepath"
	"testing"
	"time"

	"ibudo-remote/gitrepository"

	"ibudo-terminal-server/internal/git"
)

func TestHostGitAbandonedOutputExpiresWithoutAnotherRequest(t *testing.T) {
	t.Parallel()
	for _, transport := range []string{"local", "disconnected-ssh"} {
		t.Run(transport, func(t *testing.T) {
			var g *git.Service
			var repo gitrepository.Repository
			var disconnect func()
			if transport == "local" {
				g, repo = gitFixture(t)
				disconnect = func() {}
			} else {
				var remote *sshRemoteGit
				g, remote, repo = sshGitFixture(t)
				disconnect = remote.Close
			}
			g.ReceiptTTL = 150 * time.Millisecond
			content := bytes.Repeat([]byte("abandoned-output\n"), 128*1024)
			if err := os.WriteFile(filepath.Join(repo.Root, "large.txt"), content, 0600); err != nil {
				t.Fatal(err)
			}
			if output, err := exec.Command("git", "-C", repo.Root, "add", "large.txt").CombinedOutput(); err != nil {
				t.Fatal(string(output), err)
			}
			r := git.Request{Owner: "gone-viewer", ID: "large-output", Request: gitrepository.Request{
				Method: "git.run", Repository: repo.Token, Root: repo.Root,
				Arguments: []string{"cat-file", "-p", ":large.txt"}, TimeoutMS: 5000,
				StdoutLimit: 4 * 1024 * 1024, StderrLimit: 4096,
			}}
			r.Lease = gitLease(t, g, repo, r.Owner)
			if _, code := gitCall(g, "git.command.start", r); code != "" {
				t.Fatal(code)
			}
			status := gitWait(t, g, r)
			if status.Result.ExitCode != 0 || status.StdoutBytes != len(content) {
				t.Fatalf("large-output command: %+v result=%+v", status, status.Result)
			}
			disconnect()
			ref := git.Request{Owner: r.Owner, ID: r.ID, Repository: repo.Token, Root: repo.Root, Stream: "stdout"}
			if _, code := gitCall(g, "git.command.page", ref); code != "" {
				t.Fatalf("receipt lost before TTL after disconnect: %s", code)
			}
			// Observe the map directly: another service request would hide lazy expiry.
			deadline := time.Now().Add(2 * time.Second)
			for {
				jobs, _, retained := g.Counts()
				if jobs == 0 && retained == 0 {
					break
				}
				if time.Now().After(deadline) {
					t.Fatalf("abandoned output retained without new requests: jobs=%d bytes=%d", jobs, retained)
				}
				time.Sleep(5 * time.Millisecond)
			}
		})
	}
}
