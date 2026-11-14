package main

import (
	"testing"
	"testing/synctest"
	"time"
)

func TestAbandonedGitInputExpiresAfterLastChunk(t *testing.T) {
	g, repo := gitFixture(t)
	synctest.Test(t, func(t *testing.T) {
		input := hostGitRequest{Owner: "viewer", ID: "abandoned", Repository: repo.Token, Root: repo.Root, Data: []byte("first")}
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
