package git

import (
	"context"
	"ibudo-remote/gitrepository"
	"os"
	"testing"
	"testing/synctest"
	"time"
)

func TestAbandonedGitInputExpiresAfterLastChunk(t *testing.T) {
	t.Parallel()
	g, repo := gitFixture(t)
	synctest.Test(t, func(t *testing.T) {
		input := Request{Owner: "viewer", ID: "abandoned", Repository: repo.Token, Root: repo.Root, Data: []byte("first")}
		if _, code := gitCall(g, "git.command.input", input); code != "" {
			t.Fatal(code)
		}
		time.Sleep(59 * time.Second)
		input.Offset, input.Data = 5, []byte("second")
		if _, code := gitCall(g, "git.command.input", input); code != "" {
			t.Fatal(code)
		}
		time.Sleep(2 * time.Second)
		synctest.Wait()
		g.mu.Lock()
		_, live := g.inputs[input.ID]
		g.mu.Unlock()
		if !live {
			t.Fatal("input expired before one minute after its last chunk")
		}
		time.Sleep(59 * time.Second)
		synctest.Wait()
		g.mu.Lock()
		_, retained := g.inputs[input.ID]
		g.mu.Unlock()
		if retained {
			t.Fatal("abandoned Git input retained without another request")
		}
	})
}

type expiryInputExecutor struct{}

func (expiryInputExecutor) ValidateBinding(token, root string) bool {
	return token == "repo" && root == "/fixture"
}
func (expiryInputExecutor) Execute(context.Context, gitrepository.Request, *os.File, func(gitrepository.Event) error) gitrepository.Result {
	return gitrepository.Result{DidStart: true}
}
func (expiryInputExecutor) Close() {}

func TestGitInputReplacementSurvivesConsumedInputTimer(t *testing.T) {
	t.Parallel()
	synctest.Test(t, func(t *testing.T) {
		g := New()
		g.Executor.Close()
		g.Executor = expiryInputExecutor{}
		g.ReceiptTTL = time.Second
		input := Request{Owner: "viewer", ID: "reused", Repository: "repo", Root: "/fixture", Data: []byte("x")}
		if _, code := gitCall(g, "git.command.input", input); code != "" {
			t.Fatal(code)
		}
		command := Request{Owner: input.Owner, ID: input.ID, Request: gitrepository.Request{Method: "git.run", Repository: input.Repository, Root: input.Root, Arguments: []string{"cat-file", "--batch"}, InputBytes: 1}}
		if _, code := gitCall(g, "git.command.start", command); code != "" {
			t.Fatal(code)
		}
		synctest.Wait()
		if _, code := gitCall(g, "git.command.ack", Request{Owner: input.Owner, ID: input.ID, Repository: input.Repository, Root: input.Root}); code != "" {
			t.Fatal(code)
		}
		time.Sleep(2 * time.Second)
		synctest.Wait()
		if _, code := gitCall(g, "git.command.input", input); code != "" {
			t.Fatal(code)
		}
		time.Sleep(59 * time.Second)
		synctest.Wait()
		g.mu.Lock()
		replacement := g.inputs[input.ID]
		g.mu.Unlock()
		if replacement == nil {
			t.Fatal("old consumed-input timer deleted its replacement early")
		}
		time.Sleep(2 * time.Second)
		synctest.Wait()
		g.mu.Lock()
		retained := g.inputs[input.ID] != nil
		g.mu.Unlock()
		if retained {
			t.Fatal("replacement outlived its own idle lifetime")
		}
	})
}
