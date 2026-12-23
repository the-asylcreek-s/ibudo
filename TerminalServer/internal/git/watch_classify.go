package git

import "strings"

// watchRole says what a filesystem event can have changed in a repository. The
// names are the wire values of git.watch's `roles`.
type watchRole string

const (
	roleHead        watchRole = "head"
	roleRefs        watchRole = "refs"
	rolePackedRefs  watchRole = "packedRefs"
	roleConfig      watchRole = "config"
	roleIndex       watchRole = "index"
	roleStash       watchRole = "stash"
	roleWorkingTree watchRole = "workingTree"

	// roleIgnored is an event no refresh depends on.
	roleIgnored watchRole = ""
	// roleUnclassifiable is a path outside every directory the watch knows; the
	// client must refresh everything.
	roleUnclassifiable watchRole = "?"
)

// watchClassifier maps an event path to a role. Every directory is spelled as
// FSEvents reports it. root is empty when the watch does not cover the working
// tree.
type watchClassifier struct {
	root, gitDir, commonDir string
	metadata                bool
}

func (c watchClassifier) classify(path string) watchRole {
	if rel, ok := relativePath(c.gitDir, path); ok {
		if rel == "" {
			return roleUnclassifiable
		}
		if strings.HasSuffix(rel, ".lock") {
			return roleIgnored
		}
		switch rel {
		case "HEAD":
			return roleHead
		case "config.worktree":
			return roleConfig
		case "index":
			if c.metadata {
				return roleIgnored
			}
			return roleIndex
		}
		// A linked worktree's git directory holds nothing else that matters; an
		// ordinary repository's is also the common directory.
		if c.gitDir != c.commonDir {
			return roleIgnored
		}
		return classifyShared(rel)
	}
	if rel, ok := relativePath(c.commonDir, path); ok {
		if rel == "" {
			return roleUnclassifiable
		}
		return classifyShared(rel)
	}
	if c.root != "" {
		if _, ok := relativePath(c.root, path); ok {
			return roleWorkingTree
		}
	}
	return roleUnclassifiable
}

// classifyShared classifies a path relative to the common directory.
func classifyShared(rel string) watchRole {
	if strings.HasSuffix(rel, ".lock") {
		return roleIgnored
	}
	switch {
	case rel == "config":
		return roleConfig
	case rel == "packed-refs":
		return rolePackedRefs
	// The branch list says which checkout holds each branch. Another checkout's switch is not this
	// one's head, and config reloads the branches with the least else.
	case rel == "HEAD", changesWorktrees(rel):
		return roleConfig
	case rel == "info/exclude":
		return roleWorkingTree
	case rel == "refs/stash", rel == "logs/refs/stash":
		return roleStash
	case isUnder(rel, "refs/heads"), isUnder(rel, "refs/remotes"):
		return roleRefs
	}
	return roleIgnored
}

// changesWorktrees reports whether rel, under the common directory, says which linked worktrees
// exist, where they are or what they have checked out. Their indexes and logs change constantly and
// say none of that.
func changesWorktrees(rel string) bool {
	parts := strings.Split(rel, "/")
	return parts[0] == "worktrees" &&
		(len(parts) <= 2 || len(parts) == 3 && (parts[2] == "HEAD" || parts[2] == "gitdir"))
}

// relativePath returns path relative to dir ("" for dir itself) when it is dir or inside it.
func relativePath(dir, path string) (string, bool) {
	if dir == "" {
		return "", false
	}
	if path == dir {
		return "", true
	}
	return strings.CutPrefix(path, strings.TrimSuffix(dir, "/")+"/")
}

func isUnder(rel, dir string) bool {
	return rel == dir || strings.HasPrefix(rel, dir+"/")
}
