package main

import (
	"testing"
	"testing/synctest"
	"time"
)

func TestAbandonedFilePagesExpireWithoutAnotherRequest(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		token, count, code := storeFilePages([]string{"abandoned search result"}, "/fixture", hostIdentity{"owner", "epoch"})
		if code != "" || count != 1 {
			t.Fatalf("store: %s, %d", code, count)
		}
		defer func() { fileSearchPages.Lock(); delete(fileSearchPages.values, token); fileSearchPages.Unlock() }()
		time.Sleep(59 * time.Second)
		synctest.Wait()
		fileSearchPages.Lock()
		_, live := fileSearchPages.values[token]
		fileSearchPages.Unlock()
		if !live {
			t.Fatal("cursor released before its one-minute lifetime")
		}
		time.Sleep(2 * time.Second)
		synctest.Wait()
		fileSearchPages.Lock()
		_, retained := fileSearchPages.values[token]
		fileSearchPages.Unlock()
		if retained {
			t.Fatal("expired abandoned file pages retained without another request")
		}
	})
}
