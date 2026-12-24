package git

import (
	"context"
	"errors"
	"ibudo-remote/gitrepository"
	"maps"
	"os"
	"path"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"time"

	"ibudo-terminal-server/internal/files"
)

// hostGitWatchResult answers one git.watch poll. Roles name what the events
// changed; DroppedDetail says the client cannot rely on them and must refresh
// everything.
type hostGitWatchResult struct {
	After         []uint64 `json:"after"`
	Changed       bool     `json:"changed"`
	DroppedDetail bool     `json:"droppedDetail"`
	Roles         []string `json:"roles"`
	// Paths names the repository-relative files the workingTree role covers (sorted, slash-separated).
	// Absent means anything may have changed; an empty list is never sent.
	Paths []string `json:"paths,omitempty"`
	// Watching is false when a remote repository cannot be watched (the helper has no watch for it, or
	// predates it): the client falls back to polling. Never set by a watch of the local disk.
	Watching *bool `json:"watching,omitempty"`
}

// RemoteChanges is what a helper's watch of a root reports after a cursor: the paths that changed,
// relative to the root. Rescan says the cursor could not be continued (After is then 0); Watching is
// false when the helper cannot watch the root.
type RemoteChanges struct {
	After    uint64
	Changed  bool
	Rescan   bool
	Watching bool
	Paths    []string
}

const (
	watchScopeAll      = "all"
	watchScopeMetadata = "metadata"
	// watchPollBound is how long one poll waits for a relevant event. It stays
	// under the client's 30 s timeout.
	watchPollBound = 22 * time.Second
	// codeUnwatchable is what a root's wait answers when it cannot be watched at all.
	codeUnwatchable = "unwatchable"
	// remoteLayoutTTL is how long a remote repository's directories are trusted without asking git again.
	remoteLayoutTTL = 10 * time.Second
	// maxWatchPaths is how many changed paths one reply names before it says "anything may have changed".
	maxWatchPaths = 256
)

// remoteLayouts remembers the directories of remote repositories: finding them costs a git process on the
// far side, and every poll would pay it twice.
type remoteLayouts struct {
	mu      sync.Mutex
	entries map[string]remoteLayout
}

type remoteLayout struct {
	gitDir, commonDir string
	expires           time.Time
}

// watchLayout is what one git.watch covers and how it reads the events.
type watchLayout struct {
	roots      []string
	classifier watchClassifier
}

// watchLayout lists the directories one git.watch covers. Scope "all" watches the
// working tree, plus the git directory and the common directory when the
// recursive watch of the working tree does not already reach them; a linked
// worktree keeps both outside its root, an ordinary repository keeps both inside
// it. Scope "metadata" watches only the git directory and the common directory.
func (g *Service) watchLayout(ctx context.Context, repository, root, scope string) (watchLayout, string) {
	if !g.Executor.ValidateBinding(repository, root) {
		return watchLayout{}, "invalid_repository"
	}
	gitDir, commonDir, ok := g.gitDirectories(ctx, repository, root)
	if !ok {
		return watchLayout{}, "invalid_repository"
	}
	covered := root
	if g.RemoteWatch == nil {
		if canonical, err := filepath.EvalSymlinks(root); err == nil {
			covered = canonical
		}
	}
	layout := watchLayout{classifier: watchClassifier{
		gitDir: g.diskPath(gitDir), commonDir: g.diskPath(commonDir), metadata: scope == watchScopeMetadata,
	}}
	switch {
	case scope == watchScopeMetadata && gitDir == commonDir:
		layout.roots = []string{gitDir}
	case scope == watchScopeMetadata && isWithin(commonDir, gitDir):
		layout.roots = []string{commonDir}
	case scope == watchScopeMetadata:
		layout.roots = []string{gitDir, commonDir}
	default:
		layout.classifier.root = g.diskPath(covered)
		layout.roots = []string{root}
		watchesCommon := commonDir != gitDir && !isWithin(covered, commonDir)
		// A linked worktree's git directory usually sits inside the common one.
		if !isWithin(covered, gitDir) && !(watchesCommon && isWithin(commonDir, gitDir)) {
			layout.roots = append(layout.roots, gitDir)
		}
		if watchesCommon {
			layout.roots = append(layout.roots, commonDir)
		}
	}
	return layout, ""
}

// diskPath spells a local path the way FSEvents reports it. A remote path is already spelled as its
// helper reports it.
func (g *Service) diskPath(p string) string {
	if g.RemoteWatch != nil {
		return p
	}
	return files.DiskPath(p)
}

func isWithin(root, path string) bool {
	return strings.HasPrefix(path, strings.TrimSuffix(root, "/")+"/")
}

// gitDirectories returns the canonical git directory and common directory. An
// ordinary repository (a .git directory that is not a linked worktree's) and a
// linked worktree or submodule (a .git file naming its git directory) need no
// git process; anything unusual asks one git for both.
func (g *Service) gitDirectories(ctx context.Context, repository, root string) (gitDir, commonDir string, ok bool) {
	if g.RemoteWatch != nil {
		return g.remoteGitDirectories(ctx, repository, root)
	}
	dotGit := filepath.Join(root, ".git")
	if info, err := os.Lstat(dotGit); err == nil && info.IsDir() {
		if _, err := os.Lstat(filepath.Join(dotGit, "commondir")); errors.Is(err, os.ErrNotExist) {
			canonical, err := filepath.EvalSymlinks(dotGit)
			return canonical, canonical, err == nil
		}
	} else if err == nil && info.Mode().IsRegular() {
		if gitDir, commonDir, ok := linkedGitDirectories(root, dotGit, info.Size()); ok {
			return gitDir, commonDir, true
		}
	}
	lines, ok := g.revParseDirectories(ctx, repository, root)
	if !ok {
		return "", "", false
	}
	gitDir, err := filepath.EvalSymlinks(lines[0])
	if err != nil {
		return "", "", false
	}
	commonDir, err = filepath.EvalSymlinks(lines[1])
	return gitDir, commonDir, err == nil
}

// revParseDirectories asks git for the absolute git directory and common directory.
func (g *Service) revParseDirectories(ctx context.Context, repository, root string) ([]string, bool) {
	var output strings.Builder
	result := g.Executor.Execute(ctx, gitrepository.Request{Method: "git.run", Repository: repository, Root: root, Arguments: []string{"rev-parse", "--path-format=absolute", "--absolute-git-dir", "--git-common-dir"}, TimeoutMS: 5000, StdoutLimit: 16384}, nil, func(e gitrepository.Event) error {
		if e.Kind == "stdout" {
			output.Write(e.Data)
		}
		return nil
	})
	lines := strings.Split(strings.TrimSuffix(output.String(), "\n"), "\n")
	if result.ExitCode != 0 || result.Code != "" || result.StdoutTruncated || len(lines) != 2 ||
		!filepath.IsAbs(lines[0]) || !filepath.IsAbs(lines[1]) {
		return nil, false
	}
	return lines, true
}

// remoteGitDirectories is gitDirectories for a repository behind a helper: the directories are the paths
// git reports there, which this machine's disk cannot confirm, and they are remembered briefly.
func (g *Service) remoteGitDirectories(ctx context.Context, repository, root string) (gitDir, commonDir string, ok bool) {
	key := repository + "\x00" + root
	now := time.Now()
	g.layouts.mu.Lock()
	cached, found := g.layouts.entries[key]
	g.layouts.mu.Unlock()
	if found && now.Before(cached.expires) {
		return cached.gitDir, cached.commonDir, true
	}
	lines, ok := g.revParseDirectories(ctx, repository, root)
	if !ok {
		return "", "", false
	}
	ttl := g.RemoteLayoutTTL
	if ttl == 0 {
		ttl = remoteLayoutTTL
	}
	g.layouts.mu.Lock()
	if g.layouts.entries == nil {
		g.layouts.entries = map[string]remoteLayout{}
	}
	if len(g.layouts.entries) >= 64 {
		clear(g.layouts.entries)
	}
	g.layouts.entries[key] = remoteLayout{lines[0], lines[1], now.Add(ttl)}
	g.layouts.mu.Unlock()
	return lines[0], lines[1], true
}

// linkedGitDirectories reads a `.git` file ("gitdir: <path>", relative to the
// root when not absolute) and the `commondir` file inside that directory, the
// way git does. Anything malformed reports !ok so git itself decides.
func linkedGitDirectories(root, dotGit string, size int64) (gitDir, commonDir string, ok bool) {
	text, ok := readSmallFile(dotGit, size)
	if !ok {
		return "", "", false
	}
	line, _, _ := strings.Cut(text, "\n")
	target, found := strings.CutPrefix(strings.TrimSpace(line), "gitdir:")
	target = strings.TrimSpace(target)
	if !found || target == "" {
		return "", "", false
	}
	if !filepath.IsAbs(target) {
		resolvedRoot, err := filepath.EvalSymlinks(root)
		if err != nil {
			return "", "", false
		}
		target = filepath.Join(resolvedRoot, target)
	}
	gitDir, err := filepath.EvalSymlinks(target)
	if err != nil {
		return "", "", false
	}
	if info, err := os.Stat(gitDir); err != nil || !info.IsDir() {
		return "", "", false
	}
	if _, err := os.Stat(filepath.Join(gitDir, "HEAD")); err != nil {
		return "", "", false
	}
	commonDir = gitDir
	commonFile := filepath.Join(gitDir, "commondir")
	info, err := os.Lstat(commonFile)
	if errors.Is(err, os.ErrNotExist) {
		return gitDir, commonDir, true
	}
	if err != nil || !info.Mode().IsRegular() {
		return "", "", false
	}
	text, ok = readSmallFile(commonFile, info.Size())
	common := strings.TrimSpace(text)
	if !ok || common == "" {
		return "", "", false
	}
	if !filepath.IsAbs(common) {
		common = filepath.Join(gitDir, common)
	}
	commonDir, err = filepath.EvalSymlinks(common)
	return gitDir, commonDir, err == nil
}

// readSmallFile refuses anything larger than a path-sized file.
func readSmallFile(path string, size int64) (string, bool) {
	if size > 8192 {
		return "", false
	}
	data, err := os.ReadFile(path)
	return string(data), err == nil && len(data) <= 8192
}

// rootOutcome is what one root's wait loop learned.
type rootOutcome struct {
	after uint64
	roles map[watchRole]bool
	// paths are the working tree paths that changed, relative to the root; allPaths says a working
	// tree change could not be named (or there were too many to).
	paths    map[string]struct{}
	allPaths bool
	dropped  bool
	code     string
}

func (o rootOutcome) woke() bool { return o.dropped || len(o.roles) > 0 }

// addPath records a working tree event. A path outside the root (info/exclude) or the root itself
// cannot be named, and past maxWatchPaths naming them is not worth it. A .gitattributes change
// alters how other files diff, so it cannot be named either.
func (o *rootOutcome) addPath(root, eventPath string) {
	rel, ok := relativePath(root, eventPath)
	if !ok || rel == "" || filepath.Base(rel) == ".gitattributes" {
		o.allPaths = true
	} else if _, seen := o.paths[rel]; !seen {
		o.paths[rel] = struct{}{}
	}
	if len(o.paths) > maxWatchPaths {
		o.allPaths = true
	}
	if o.allPaths {
		clear(o.paths)
	}
}

// waitRoot reads events from the cursor until one has a role a client refreshes
// for, or until ctx ends, so noise never answers a poll. It returns the cursor it
// reached either way.
func (g *Service) waitRoot(ctx context.Context, root string, after uint64, classifier watchClassifier, noise []string) rootOutcome {
	wait := g.eventWaiter(noise)
	outcome := rootOutcome{after: after, roles: map[watchRole]bool{}, paths: map[string]struct{}{}}
	for {
		value, code := wait(ctx, root, outcome.after)
		if code != "" {
			outcome.code = code
			return outcome
		}
		outcome.after = value.After
		if after == 0 { // the baseline cursor
			return outcome
		}
		if value.Rescan {
			outcome.dropped = true
			return outcome
		}
		for _, event := range value.Events {
			switch role := classifier.classify(event.Path); role {
			case roleIgnored:
			case roleUnclassifiable:
				outcome.dropped = true
			case roleWorkingTree:
				outcome.roles[role] = true
				outcome.addPath(classifier.root, event.Path)
			default:
				outcome.roles[role] = true
			}
		}
		if outcome.woke() {
			return outcome
		}
	}
}

// eventWaiter is how a root's events are waited for: the local disk's watch, or the helper's for a
// remote repository.
func (g *Service) eventWaiter(noise []string) func(context.Context, string, uint64) (files.WatchResult, string) {
	switch {
	case g.RemoteWatch != nil:
		return func(ctx context.Context, root string, after uint64) (files.WatchResult, string) {
			return g.waitRemoteEvents(ctx, root, after, noise)
		}
	case g.waitEvents != nil:
		return g.waitEvents
	}
	return files.WaitEvents
}

func (g *Service) waitRemoteEvents(ctx context.Context, root string, after uint64, noise []string) (files.WatchResult, string) {
	changes, code := g.RemoteWatch(ctx, root, after, noise)
	switch {
	case code == "unsupported_method":
		return files.WatchResult{}, codeUnwatchable // a helper that predates the watch
	case code != "":
		return files.WatchResult{}, code
	case !changes.Watching:
		return files.WatchResult{}, codeUnwatchable
	}
	result := files.WatchResult{After: changes.After, Changed: changes.Changed, Rescan: changes.Rescan}
	for _, rel := range changes.Paths {
		result.Events = append(result.Events, files.WatchEvent{Path: path.Join(root, rel)})
	}
	return result, ""
}

func (g *Service) watch(ctx context.Context, r Request) (any, string) {
	scope := r.Scope
	if scope == "" {
		scope = watchScopeAll
	}
	if scope != watchScopeAll && scope != watchScopeMetadata {
		return nil, "invalid_request"
	}
	layout, code := g.watchLayout(ctx, r.Repository, r.Root, scope)
	if code != "" {
		return nil, code
	}
	roots := layout.roots
	if len(r.After) != 0 && len(r.After) != len(roots) {
		return nil, "stale_cursor"
	}
	cursors := make([]uint64, len(roots))
	copy(cursors, r.After)
	result := hostGitWatchResult{After: cursors, Roles: []string{}}
	type response struct {
		index   int
		outcome rootOutcome
	}
	responses := make(chan response, len(roots))
	bound := g.pollBound
	if bound == 0 {
		bound = watchPollBound
	}
	boundedCtx, stop := context.WithTimeout(ctx, bound)
	defer stop()
	waitCtx, cancel := context.WithCancel(boundedCtx)
	defer cancel()
	for index, root := range roots {
		// Noise names files of the working tree; in a git directory, build may be part of a branch name.
		// A bare repository can hold the working tree, and then needs the list too.
		var noise []string
		if root == r.Root || isWithin(root, r.Root) {
			noise = r.Noise
		}
		go func(cursor uint64) {
			responses <- response{index, g.waitRoot(waitCtx, root, cursor, layout.classifier, noise)}
		}(cursors[index])
	}
	roles := map[watchRole]bool{}
	paths := map[string]struct{}{}
	allPaths := false
	unwatchable := false
	for range roots {
		reply := <-responses
		outcome := reply.outcome
		if outcome.code == codeUnwatchable {
			unwatchable = true
			cancel()
			continue
		}
		if outcome.code != "" && outcome.code != "cancelled" {
			cancel()
			code = outcome.code
			continue
		}
		// A cancelled root keeps the cursor it reached.
		result.After[reply.index] = outcome.after
		if outcome.woke() {
			result.Changed = true
			result.DroppedDetail = result.DroppedDetail || outcome.dropped
			for role := range outcome.roles {
				roles[role] = true
			}
			allPaths = allPaths || outcome.allPaths
			for rel := range outcome.paths {
				paths[rel] = struct{}{}
			}
			cancel()
		}
	}
	if ctx.Err() != nil {
		return nil, "cancelled"
	}
	if code != "" {
		return nil, code
	}
	if unwatchable {
		notWatching := false
		return hostGitWatchResult{Roles: []string{}, Watching: &notWatching}, ""
	}
	current, code := g.watchLayout(ctx, r.Repository, r.Root, scope)
	if code != "" {
		return nil, code
	}
	if !slices.Equal(current.roots, roots) {
		result.Changed = true
		result.DroppedDetail = true
		result.After = nil
	}
	for role := range roles {
		result.Roles = append(result.Roles, string(role))
	}
	slices.Sort(result.Roles)
	if !result.DroppedDetail && !allPaths && len(paths) > 0 && len(paths) <= maxWatchPaths {
		result.Paths = slices.Sorted(maps.Keys(paths))
	}
	return result, ""
}
