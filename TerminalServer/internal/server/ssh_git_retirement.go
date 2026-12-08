package server

import "ibudo-remote/sshclient"

func (g *sshRemoteGit) retire(client *sshclient.Client) bool {
	g.mu.Lock()
	defer g.mu.Unlock()
	if g.closed {
		return false
	}
	if g.client != client {
		return true
	}
	if len(g.retired) >= 2 {
		return false
	}
	if g.retired == nil {
		g.retired = map[*sshclient.Client]bool{}
	}
	g.client = nil
	g.retired[client] = true
	client.Retire()
	go func() {
		<-client.Done()
		g.mu.Lock()
		delete(g.retired, client)
		g.mu.Unlock()
	}()
	return true
}
