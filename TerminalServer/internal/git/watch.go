package git

import (
	"context"
	"errors"
	"ibudo-remote/gitrepository"
	"os"
	"path/filepath"
	"slices"
	"strings"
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
}

const (
	watchScopeAll      = "all"
	watchScopeMetadata = "metadata"
	// watchPollBound is how long one poll waits for a relevant event. It stays
	// under the client's 30 s timeout.
	watchPollBound = 22 * time.Second
)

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
	if canonical, err := filepath.EvalSymlinks(root); err == nil {
		covered = canonical
	}
	layout := watchLayout{classifier: watchClassifier{
		gitDir: files.DiskPath(gitDir), commonDir: files.DiskPath(commonDir), metadata: scope == watchScopeMetadata,
	}}
	switch {
	case scope == watchScopeMetadata && gitDir == commonDir:
		layout.roots = []string{gitDir}
	case scope == watchScopeMetadata && isWithin(commonDir, gitDir):
		layout.roots = []string{commonDir}
	case scope == watchScopeMetadata:
		layout.roots = []string{gitDir, commonDir}
	default:
		layout.classifier.root = files.DiskPath(covered)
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

func isWithin(root, path string) bool {
	return strings.HasPrefix(path, strings.TrimSuffix(root, "/")+"/")
}

// gitDirectories returns the canonical git directory and common directory. An
// ordinary repository (a .git directory that is not a linked worktree's) and a
// linked worktree or submodule (a .git file naming its git directory) need no
// git process; anything unusual asks one git for both.
func (g *Service) gitDirectories(ctx context.Context, repository, root string) (gitDir, commonDir string, ok bool) {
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
		return "", "", false
	}
	gitDir, err := filepath.EvalSymlinks(lines[0])
	if err != nil {
		return "", "", false
	}
	commonDir, err = filepath.EvalSymlinks(lines[1])
	return gitDir, commonDir, err == nil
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
	after   uint64
	roles   map[watchRole]bool
	dropped bool
	code    string
}

func (o rootOutcome) woke() bool { return o.dropped || len(o.roles) > 0 }

// waitRoot reads events from the cursor until one has a role a client refreshes
// for, or until ctx ends, so noise never answers a poll. It returns the cursor it
// reached either way.
func (g *Service) waitRoot(ctx context.Context, root string, after uint64, classifier watchClassifier) rootOutcome {
	wait := g.waitEvents
	if wait == nil {
		wait = files.WaitEvents
	}
	outcome := rootOutcome{after: after, roles: map[watchRole]bool{}}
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
			default:
				outcome.roles[role] = true
			}
		}
		if outcome.woke() {
			return outcome
		}
	}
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
		go func(cursor uint64) {
			responses <- response{index, g.waitRoot(waitCtx, root, cursor, layout.classifier)}
		}(cursors[index])
	}
	roles := map[watchRole]bool{}
	for range roots {
		reply := <-responses
		outcome := reply.outcome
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
			cancel()
		}
	}
	if ctx.Err() != nil {
		return nil, "cancelled"
	}
	if code != "" {
		return nil, code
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
	return result, ""
}
