package main

import (
	"fmt"
	"ibudo-remote/gitrepository"
	"testing"
	"testing/synctest"
)

func TestAcknowledgedGitReceiptsDoNotStarveNewCommands(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		g := newHostGit()
		g.service.Close()
		g.service = capacityExecutor{}
		request := hostGitRequest{Owner: "viewer", Request: gitrepository.Request{
			Method: "git.run", Repository: "repo", Root: "/fixture", Arguments: []string{"status"},
		}}
		for i := 0; i < 4100; i++ {
			request.ID = fmt.Sprint(i)
			request.Owner = fmt.Sprintf("viewer-%d", i%2)
			request.Request.Root = fmt.Sprintf("/fixture-%d", i%2)
			if _, code := gitCall(g, "git.command.start", request); code != "" {
				t.Fatalf("command %d rejected after consumed receipts: %s", i, code)
			}
			synctest.Wait()
			ref := hostGitRequest{Owner: request.Owner, ID: request.ID, Repository: "repo", Root: request.Request.Root}
			if _, code := gitCall(g, "git.command.ack", ref); code != "" {
				t.Fatal(code)
			}
		}
		// Retaining the receipt must still prevent an acknowledged mutation from replaying.
		request.ID, request.Owner, request.Request.Root = "0", "viewer-0", "/fixture-0"
		value, code := gitCall(g, "git.command.start", request)
		if code != "" || value.(hostGitStatus).State != "completed" {
			t.Fatalf("lost receipt: %v %s", value, code)
		}
		request.Request.Arguments = []string{"diff"}
		if _, code := gitCall(g, "git.command.start", request); code != "operation_exists" {
			t.Fatal(code)
		}
	})
}

func TestUnconsumedGitReceiptsStillBoundAdmission(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		g := newHostGit()
		g.service.Close()
		g.service = capacityExecutor{}
		request := hostGitRequest{Owner: "viewer", Request: gitrepository.Request{
			Method: "git.run", Repository: "repo", Root: "/fixture", Arguments: []string{"status"},
		}}
		for i := 0; i < 128; i++ {
			request.ID = fmt.Sprint(i)
			if _, code := gitCall(g, "git.command.start", request); code != "" {
				t.Fatal(code)
			}
			synctest.Wait()
		}
		request.ID = "next"
		if _, code := gitCall(g, "git.command.start", request); code != "busy" {
			t.Fatal(code)
		}
		if _, code := gitCall(g, "git.command.ack", hostGitRequest{Owner: "viewer", ID: "0", Repository: "repo", Root: "/fixture"}); code != "" {
			t.Fatal(code)
		}
		if _, code := gitCall(g, "git.command.start", request); code != "" {
			t.Fatal(code)
		}
		synctest.Wait()
	})
}

type capacityExecutor struct{ expiryInputExecutor }

func (capacityExecutor) ValidateBinding(token, root string) bool {
	return token == "repo" && (root == "/fixture" || root == "/fixture-0" || root == "/fixture-1")
}
