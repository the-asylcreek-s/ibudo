package remotegithub

import (
	"context"
	"net/url"
	"strconv"
	"strings"

	"ibudo-remote/internal/remotegit"
)

func (s *Service) readRepositories(ctx context.Context, w *workflow) (map[string]remotegit.GitHubRepository, remotegit.GitHubRepository, string) {
	var base remotegit.GitHubRepository
	output, ok := s.readGit(ctx, w, false, "remote")
	if !ok {
		return nil, base, "repositoryUnresolved"
	}
	remotes := map[string]remotegit.GitHubRepository{}
	var names []string
	for _, name := range strings.Split(output, "\n") {
		if name == "" {
			continue
		}
		raw, ok := s.readGit(ctx, w, false, "remote", "get-url", "--", name)
		if !ok {
			return nil, base, "repositoryUnresolved"
		}
		repo, ok := s.readRemote(ctx, w, raw)
		if !ok {
			continue
		}
		remotes[name] = repo
		names = append(names, name)
		selection, ok := s.readGit(ctx, w, true, "config", "--get", "remote."+name+".gh-resolved")
		if !ok {
			return nil, base, "repositoryUnresolved"
		}
		if selection == "" {
			continue
		}
		if selection != "base" {
			if strings.Count(selection, "/") == 2 {
				var host string
				host, selection, _ = strings.Cut(selection, "/")
				if !strings.EqualFold(host, repo.Host) {
					return nil, base, "repositoryAmbiguous"
				}
			}
			if !validRepositoryName(selection) {
				return nil, base, "repositoryUnresolved"
			}
			repo.NameWithOwner = strings.ToLower(selection)
		}
		if base.Host != "" && base != repo {
			return nil, base, "repositoryAmbiguous"
		}
		base = repo
	}
	if base.Host != "" {
		return remotes, base, ""
	}
	for _, preferred := range []string{"upstream", "github", "origin"} {
		for _, name := range names {
			if strings.EqualFold(name, preferred) {
				return remotes, remotes[name], ""
			}
		}
	}
	for _, name := range names {
		repo := remotes[name]
		if base.Host != "" && base != repo {
			return nil, base, "repositoryAmbiguous"
		}
		base = repo
	}
	if base.Host == "" {
		return nil, base, "repositoryUnresolved"
	}
	return remotes, base, ""
}

func (s *Service) readRemote(ctx context.Context, w *workflow, remote string) (remotegit.GitHubRepository, bool) {
	var repo remotegit.GitHubRepository
	var path, user string
	var port int
	var ssh bool
	if strings.Contains(remote, "://") {
		u, err := url.Parse(remote)
		if err != nil || u.RawQuery != "" || u.Fragment != "" || u.Host == "" {
			return repo, false
		}
		repo.Host, path, ssh = strings.ToLower(u.Hostname()), u.Path, u.Scheme == "ssh"
		switch u.Scheme {
		case "ssh":
			if u.User != nil {
				user = u.User.Username()
			}
			if u.Port() != "" {
				var err error
				port, err = strconv.Atoi(u.Port())
				if err != nil || port < 1 || port > 65535 {
					return repo, false
				}
			}
		case "http", "https", "git":
			if u.Port() != "" {
				return repo, false
			}
		default:
			return repo, false
		}
	} else {
		login, tail, ok := strings.Cut(remote, "@")
		host, remotePath, found := strings.Cut(tail, ":")
		if !ok || !found {
			return repo, false
		}
		user, repo.Host, path, ssh = login, strings.ToLower(host), remotePath, true
	}
	repo.NameWithOwner = strings.ToLower(strings.TrimSuffix(strings.Trim(path, "/"), ".git"))
	if !validHost(repo.Host) || !validRepositoryName(repo.NameWithOwner) {
		return repo, false
	}
	// Keep SSH alias resolution and enterprise host recognition aligned with the helper.
	inspection := s.inspect(ctx, w, remotegit.Request{Host: repo.Host, ResolveSSH: ssh && !cloudHost(repo.Host), SSHUser: user, SSHPort: port})
	repo.Host = inspection.Hostname
	return repo, repo.Host != "" && (cloudHost(repo.Host) || repo.Host == inspection.ConfiguredHost ||
		inspection.HasStoredLogin != nil && *inspection.HasStoredLogin)
}

func validRepositoryName(value string) bool {
	owner, name, ok := strings.Cut(value, "/")
	if !ok || len(owner) > 100 || len(name) > 100 {
		return false
	}
	for _, part := range []string{owner, name} {
		if part == "" || strings.HasPrefix(part, ".") || strings.HasSuffix(part, ".") {
			return false
		}
		for _, c := range part {
			if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || strings.ContainsRune("-_.", c)) {
				return false
			}
		}
	}
	return true
}

func (s *Service) readGit(ctx context.Context, w *workflow, optional bool, args ...string) (string, bool) {
	var output strings.Builder
	result := s.git.Execute(ctx, remotegit.Request{
		Method: "git.run", Repository: w.repository, Root: w.root, Arguments: args,
		Snapshot: w.environment, TimeoutMS: 5000, StdoutLimit: 65536,
	}, nil, func(event remotegit.Event) error {
		if event.Kind == "stdout" {
			output.Write(event.Data)
		}
		return nil
	})
	ok := result.DidStart && result.Code == "" && !result.StdoutTruncated && !result.Cancelled &&
		!result.TimedOut && (result.ExitCode == 0 || optional && result.ExitCode == 1)
	return strings.TrimSpace(output.String()), ok
}

func headRef(ref string) bool {
	short, ok := strings.CutPrefix(ref, "refs/heads/")
	if !ok || len(ref) > 1024 || strings.Contains(ref, "..") || strings.Contains(ref, "@{") ||
		strings.HasSuffix(ref, ".") || strings.ContainsAny(ref, " ~^:?*[\\") {
		return false
	}
	for _, c := range ref {
		if c < 32 || c == 127 {
			return false
		}
	}
	for _, part := range strings.Split(short, "/") {
		if part == "" || strings.HasPrefix(part, ".") || strings.HasSuffix(part, ".lock") {
			return false
		}
	}
	return true
}
