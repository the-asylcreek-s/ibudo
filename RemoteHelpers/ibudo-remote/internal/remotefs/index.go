package remotefs

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"time"
	"unicode"
	"unicode/utf8"
)

// Index is the file search records of one root, kept current from change reports instead of
// rescanned. It applies the rules of a fresh scan (hidden and noise names, .gitignore, symlink
// containment, the caps), so a root that changed converges to what a fresh scan would find.
//
// The index does not watch anything. A caller starts its watch first, scans with Build, then feeds
// every path the watch reports to Apply. Change reports are hints: Apply decides from the disk, so
// an event the scan already saw, or one that arrives twice, does no harm.
//
// One goroutine writes (Build, Rebuild, Apply); any number may read (Snapshot, Since).
type Index struct {
	root       string // canonical
	limits     IndexLimits
	globalPath string
	noise      []string
	generation string

	writer sync.Mutex // serializes Build, Rebuild and Apply

	mu      sync.Mutex // guards what follows; the writer reads it without, but mutates only with it
	top     *node
	count   int
	limited map[string]bool
	skipped int
	depth   int
	elapsed time.Duration
	global  *ignoreSet
	stamps  excludeStamps
	seq     uint64
	floor   uint64 // the highest sequence number the ring dropped
	ring    []indexBatch
	ringLen int
	wake    chan struct{}

	// directoryHook hears of each directory just before a scan lists it. Set before the first scan.
	directoryHook func(rel string)
}

type IndexLimits struct {
	Records int
	Depth   int
	// Scan bounds one scan: the first one, a rebuild, or a subtree re-read.
	Scan time.Duration
}

// DefaultIndexLimits are the caps of the search scan.
var DefaultIndexLimits = IndexLimits{Records: 50000, Depth: 32, Scan: 5 * time.Second}

type IndexOptions struct {
	Limits IndexLimits
	// GlobalExcludes is the git global excludes file; empty means git's default location.
	GlobalExcludes string
	// Noise names the files and folders the index leaves out wherever they are.
	Noise []string
}

// IndexRecord is one entry. Path is relative to the root.
type IndexRecord struct {
	Path     string  `json:"p"`
	Kind     string  `json:"k"`
	Size     int64   `json:"s"`
	Modified float64 `json:"m"`
}

// IndexChanges is what a watch reported, as paths relative to the root ("" is the root).
type IndexChanges struct {
	// Reconcile lists entries that may have been created, changed or removed.
	Reconcile []string
	// Rescan lists directories whose whole subtree is read again: a directory that was created,
	// removed or renamed, or one whose ignore rules changed.
	Rescan []string
	// Reread lists directories whose permissions or owner changed: one that was never listed in
	// full (it was unreadable) is read again; any other is left alone.
	Reread []string
	// Relist lists directories whose entries changed, without saying which: a watch that reports
	// the directory only. The names the disk and the index disagree on are reconciled; nothing else
	// under the directory is read.
	Relist []string
}

type IndexSnapshot struct {
	Generation string
	Cursor     uint64
	Records    []IndexRecord
	Limited    []string
	Skipped    int
	Depth      int
	Elapsed    time.Duration
}

// IndexDelta is what changed after a cursor. Reset says the cursor cannot be continued from.
type IndexDelta struct {
	Generation string
	Cursor     uint64
	Upserts    []IndexRecord
	Removes    []string
	Limited    []string
	Reset      bool
}

const (
	// indexRingEntries bounds the history that serves cursors; an older cursor resets.
	indexRingEntries = 8192
	// MaxIndexDelta is the most changes one delta carries; a bigger one resets, because the
	// client is then cheaper off with a fresh snapshot.
	MaxIndexDelta = 4096
)

type node struct {
	rec      IndexRecord
	isDir    bool
	scanned  bool // the directory was listed in full; events under an unscanned one are dropped
	children map[string]*node
	// folds counts the children by lowercase name, to see whether a name has a differently cased
	// sibling. Built on first use, kept by reconcile, dropped by a rescan's diff.
	folds map[string]int
}

func (n *node) foldedCount(folded string) int {
	if n.folds == nil {
		n.folds = make(map[string]int, len(n.children))
		for name := range n.children {
			n.folds[strings.ToLower(name)]++
		}
	}
	return n.folds[folded]
}

func (n *node) noteChild(name string, change int) {
	if n.folds != nil {
		n.folds[strings.ToLower(name)] += change
	}
}

type indexBatch struct {
	seq     uint64
	ups     []IndexRecord
	removes []string
}

// excludeStamps are the states of the two exclude files a change to which may arrive with no event.
type excludeStamps struct{ global, repository fileStamp }

type fileStamp struct {
	exists bool
	size   int64
	mtime  time.Time
}

// NewIndex returns an empty index of root. Build fills it.
func NewIndex(root string, options IndexOptions) (*Index, string) {
	canonical, _, err := LocalPath(root, root)
	if err != nil {
		return nil, errorCode(err)
	}
	var token [8]byte
	_, _ = rand.Read(token[:])
	limits := options.Limits
	if limits.Records <= 0 {
		limits.Records = DefaultIndexLimits.Records
	}
	if limits.Depth <= 0 {
		limits.Depth = DefaultIndexLimits.Depth
	}
	if limits.Scan <= 0 {
		limits.Scan = DefaultIndexLimits.Scan
	}
	global := options.GlobalExcludes
	if global == "" {
		global = globalIgnoreFile()
	}
	return &Index{
		root: canonical, limits: limits, noise: options.Noise, globalPath: global, generation: hex.EncodeToString(token[:]),
		top: &node{isDir: true, children: map[string]*node{}}, limited: map[string]bool{},
		wake: make(chan struct{}),
	}, ""
}

func (ix *Index) Root() string       { return ix.root }
func (ix *Index) Noise() []string    { return ix.noise }
func (ix *Index) Generation() string { return ix.generation }

// SetDirectoryHook makes every scan, the first one and each later read of a subtree, call hook with
// the path of each directory it is about to list (relative to the root, "" for the root itself).
// A watch that starts watching a directory there, before the listing, loses nothing: what is
// created afterwards is either in the listing or reported. Call it before Build.
func (ix *Index) SetDirectoryHook(hook func(rel string)) { ix.directoryHook = hook }

// Build scans the root into an empty index. It publishes nothing: the snapshot is the baseline.
func (ix *Index) Build(ctx context.Context) error {
	ix.writer.Lock()
	defer ix.writer.Unlock()
	global, stamps := ix.loadExcludes()
	result, err := ix.scan(ctx, "", ix.limits.Records, global)
	if err != nil {
		return err
	}
	ix.mu.Lock()
	defer ix.mu.Unlock()
	ix.top = result.top
	ix.global, ix.stamps = global, stamps
	ix.count = result.count
	ix.limited, ix.skipped, ix.depth, ix.elapsed = result.reasons, result.skipped, result.depth, result.elapsed
	return nil
}

// Rebuild scans the root again and publishes the difference as one delta, so clients keep their
// cursor. A failed scan leaves the index as it was.
func (ix *Index) Rebuild(ctx context.Context) error {
	ix.writer.Lock()
	defer ix.writer.Unlock()
	global, stamps := ix.loadExcludes()
	result, err := ix.scan(ctx, "", ix.limits.Records, global)
	if err != nil {
		return err
	}
	b := newBatch()
	ix.mu.Lock()
	ix.count += ix.diff(b, "", ix.top, result.top)
	ix.top.scanned = result.top.scanned
	ix.global, ix.stamps = global, stamps
	ix.limited, ix.skipped, ix.depth, ix.elapsed = result.reasons, result.skipped, result.depth, result.elapsed
	ix.mu.Unlock()
	ix.publish(b)
	return nil
}

// ExcludeFilesChanged reports whether the git global excludes file, or the info/exclude of the
// root's repository, differs from the one the scan read. No event reports a file outside the root:
// the global one, and the shared one of a linked worktree.
func (ix *Index) ExcludeFilesChanged() bool {
	ix.mu.Lock()
	defer ix.mu.Unlock()
	return ix.excludeStamps() != ix.stamps
}

func (ix *Index) excludeStamps() excludeStamps {
	return excludeStamps{statFile(ix.globalPath), statFile(containingExcludeFile(ix.root))}
}

func (ix *Index) loadExcludes() (*ignoreSet, excludeStamps) {
	stamps := ix.excludeStamps()
	return loadIgnoreSet(ix.globalPath), stamps
}

func statFile(path string) fileStamp {
	if path == "" {
		return fileStamp{}
	}
	info, err := os.Stat(path)
	if err != nil {
		return fileStamp{}
	}
	return fileStamp{exists: true, size: info.Size(), mtime: info.ModTime()}
}

// Apply brings the index up to date with what the disk now shows at the reported paths.
func (ix *Index) Apply(ctx context.Context, changes IndexChanges) {
	ix.writer.Lock()
	defer ix.writer.Unlock()
	b := newBatch()
	if len(changes.Relist) > 0 {
		changes.Reconcile = append(slices.Clone(changes.Reconcile), ix.listingDifferences(changes.Relist)...)
	}
	rescans := coveringPaths(changes.Rescan)
	covered := map[string]bool{}
	for _, rel := range rescans {
		covered[rel] = true
	}
	cache := newApplyCache(changes)
	// Shallow first, so a new directory exists before the entries inside it are looked at.
	for _, rel := range rescans {
		ix.reconcile(ctx, b, rel, true, cache)
	}
	cache.reset() // a rescan may have read a changed .gitignore
	paths := slices.Clone(changes.Reconcile)
	slices.SortFunc(paths, compareDepth)
	var turnedAway []string
	for i, rel := range paths {
		if i > 0 && paths[i-1] == rel || ctx.Err() != nil || hasCoveredPrefix(covered, rel) {
			continue
		}
		if ix.reconcile(ctx, b, rel, false, cache) {
			turnedAway = append(turnedAway, rel)
		}
	}
	// A removal later in the batch may have made room for an entry the cap turned away.
	for _, rel := range turnedAway {
		ix.reconcile(ctx, b, rel, false, cache)
	}
	for _, rel := range changes.Reread {
		if n := ix.lookup(rel); n != nil && n.isDir && !n.scanned && ctx.Err() == nil {
			ix.rescanContents(ctx, b, rel, n)
		}
	}
	ix.publish(b)
}

// listingDifferences lists the entries of each directory whose name is on the disk or in the index
// but not both: what a changed directory gained or lost. Hidden and noise names the index never
// held are left out. It runs on the writer, which owns the tree.
func (ix *Index) listingDifferences(directories []string) []string {
	var paths []string
	for _, rel := range directories {
		n := ix.lookup(rel)
		if n == nil || !n.isDir {
			continue // the directory is gone or not indexed: its parent's report covers it
		}
		file, err := os.Open(filepath.Join(ix.root, rel))
		if err != nil {
			continue
		}
		names, _ := file.Readdirnames(-1)
		_ = file.Close()
		onDisk := make(map[string]struct{}, len(names))
		for _, name := range names {
			onDisk[name] = struct{}{}
			if n.children[name] == nil && !strings.HasPrefix(name, ".") && !slices.Contains(ix.noise, name) {
				paths = append(paths, joinRelative(rel, name))
			}
		}
		for name := range n.children {
			if _, found := onDisk[name]; !found {
				paths = append(paths, joinRelative(rel, name))
			}
		}
	}
	return paths
}

// Snapshot returns every record with the cursor that continues it.
func (ix *Index) Snapshot() IndexSnapshot {
	ix.mu.Lock()
	defer ix.mu.Unlock()
	records := make([]IndexRecord, 0, ix.count)
	var walk func(*node)
	walk = func(n *node) {
		for _, child := range n.children {
			records = append(records, child.rec)
			if child.isDir {
				walk(child)
			}
		}
	}
	walk(ix.top)
	return IndexSnapshot{
		Generation: ix.generation, Cursor: ix.seq, Records: records, Limited: ix.limitedLocked(),
		Skipped: ix.skipped, Depth: ix.depth, Elapsed: ix.elapsed,
	}
}

// Since returns what changed after cursor, and a channel that closes when something changes
// again, read together so no change falls between them.
func (ix *Index) Since(cursor uint64) (IndexDelta, <-chan struct{}) {
	ix.mu.Lock()
	defer ix.mu.Unlock()
	delta := IndexDelta{Generation: ix.generation, Cursor: ix.seq, Limited: ix.limitedLocked()}
	if cursor > ix.seq || cursor < ix.floor {
		delta.Reset = true
		return delta, ix.wake
	}
	// The latest word on a path wins, so an entry that came and went is a removal.
	latest := map[string]*IndexRecord{}
	for _, batch := range ix.ring {
		if batch.seq <= cursor {
			continue
		}
		for i := range batch.ups {
			latest[batch.ups[i].Path] = &batch.ups[i]
		}
		for _, path := range batch.removes {
			latest[path] = nil
		}
	}
	if len(latest) > MaxIndexDelta {
		delta.Reset = true
		return delta, ix.wake
	}
	for path, record := range latest {
		if record == nil {
			delta.Removes = append(delta.Removes, path)
		} else {
			delta.Upserts = append(delta.Upserts, *record)
		}
	}
	return delta, ix.wake
}

// LimitedBy reports whether the last scan stopped for the reason ("depth", "recordCount" or "elapsedTime").
func (ix *Index) LimitedBy(reason string) bool {
	ix.mu.Lock()
	defer ix.mu.Unlock()
	return ix.limited[reason]
}

func (ix *Index) limitedLocked() []string {
	var reasons []string
	for _, reason := range []string{"depth", "recordCount", "elapsedTime"} {
		if ix.limited[reason] {
			reasons = append(reasons, reason)
		}
	}
	return reasons
}

func (ix *Index) publish(b *batch) {
	if len(b.ups) == 0 && len(b.removes) == 0 {
		return
	}
	ix.mu.Lock()
	defer ix.mu.Unlock()
	ix.seq++
	entry := indexBatch{seq: ix.seq}
	for _, record := range b.ups {
		entry.ups = append(entry.ups, record)
	}
	for path := range b.removes {
		entry.removes = append(entry.removes, path)
	}
	ix.ring = append(ix.ring, entry)
	ix.ringLen += len(entry.ups) + len(entry.removes)
	for ix.ringLen > indexRingEntries && len(ix.ring) > 0 {
		dropped := ix.ring[0]
		ix.ringLen -= len(dropped.ups) + len(dropped.removes)
		ix.floor = dropped.seq
		ix.ring[0] = indexBatch{}
		ix.ring = ix.ring[1:]
	}
	close(ix.wake)
	ix.wake = make(chan struct{})
}

// batch gathers one Apply's changes; the last word on a path wins.
type batch struct {
	ups     map[string]IndexRecord
	removes map[string]struct{}
}

func newBatch() *batch {
	return &batch{ups: map[string]IndexRecord{}, removes: map[string]struct{}{}}
}

func (b *batch) upsert(record IndexRecord) {
	b.ups[record.Path] = record
	delete(b.removes, record.Path)
}

func (b *batch) remove(path string) {
	delete(b.ups, path)
	b.removes[path] = struct{}{}
}

type scanOutput struct {
	top     *node
	count   int
	skipped int
	depth   int
	reasons map[string]bool
	elapsed time.Duration
}

// scan reads the directory rel (the root when empty) and everything below it into a tree of its
// own, breadth first, so a limited scan covers every top-level folder before any goes deep. It
// takes no lock: the tree is the writer's until it is attached.
func (ix *Index) scan(ctx context.Context, rel string, budget int, global *ignoreSet) (*scanOutput, error) {
	handle, err := os.OpenRoot(ix.root)
	if err != nil {
		return nil, err
	}
	defer handle.Close()
	started := time.Now()
	out := &scanOutput{top: &node{isDir: true, children: map[string]*node{}}, reasons: map[string]bool{}}
	type queued struct {
		node   *node
		rel    string
		level  int
		ignore *ignoreStack
	}
	queue := []queued{{out.top, rel, relativeDepth(rel), containingIgnoreStack(filepath.Join(ix.root, rel), global)}}
	stopped := false
	expired := func() bool {
		if time.Since(started) > ix.limits.Scan {
			out.reasons["elapsedTime"] = true
			stopped = true
		}
		return stopped
	}
	scanDirectory := func(entry queued) error {
		if ix.directoryHook != nil {
			ix.directoryHook(entry.rel)
		}
		name := entry.rel
		if name == "" {
			name = "."
		}
		file, err := openLocalDirectory(handle, name)
		if err != nil {
			return err
		}
		defer file.Close()
		directory := filepath.Join(ix.root, entry.rel)
		ignore := entry.ignore
		if entry.level > 0 && pathExists(filepath.Join(directory, ".git")) {
			ignore = repositoryIgnoreStack(directory, global)
		}
		ignore = ignore.withGitignore(directory)
		for {
			if err := ctx.Err(); err != nil {
				return err
			}
			if expired() {
				return nil
			}
			children, err := file.ReadDir(64)
			if err != nil && !errors.Is(err, io.EOF) {
				return err
			}
			for _, child := range children {
				if err := ctx.Err(); err != nil {
					return err
				}
				if expired() {
					return nil
				}
				childName := child.Name()
				if strings.HasPrefix(childName, ".") || slices.Contains(ix.noise, childName) {
					out.skipped++
					continue
				}
				if entry.level+1 > ix.limits.Depth {
					out.reasons["depth"] = true
					out.skipped++
					continue
				}
				if out.count >= budget {
					out.reasons["recordCount"] = true
					stopped = true
					return nil
				}
				relative := filepath.Join(entry.rel, childName)
				found, ok := searchEntry(ix.root, relative, child.IsDir(), child.Info, ignore)
				if !ok {
					out.skipped++
					continue
				}
				added := &node{rec: IndexRecord{Path: relative, Kind: found.Kind, Size: found.Size, Modified: found.Modified}}
				entry.node.children[childName] = added
				out.count++
				out.depth = max(out.depth, entry.level+1)
				if found.Kind == "directory" {
					added.isDir = true
					added.children = map[string]*node{}
					queue = append(queue, queued{added, relative, entry.level + 1, ignore.entering(childName)})
				}
			}
			if errors.Is(err, io.EOF) {
				entry.node.scanned = true
				return nil
			}
		}
	}
	for i := 0; i < len(queue) && !stopped; i++ {
		if err := scanDirectory(queue[i]); err != nil {
			if i == 0 || ctx.Err() != nil {
				return nil, err
			}
			out.skipped++
		}
	}
	out.elapsed = time.Since(started)
	return out, nil
}

// reconcile makes the entry at rel match the disk. With deep set a directory's contents are read
// again, not just its own record.
// It reports whether the record cap turned a new entry away.
func (ix *Index) reconcile(ctx context.Context, b *batch, rel string, deep bool, cache *applyCache) (turnedAway bool) {
	if rel == "" {
		if deep {
			ix.rescanContents(ctx, b, "", ix.top)
		}
		return false
	}
	parentRel, name := splitRelative(rel)
	parent := ix.lookup(parentRel)
	if parent == nil || !parent.isDir {
		return false
	}
	existing := parent.children[name]
	if existing == nil && !parent.scanned {
		return false // a directory that is only partly listed takes no additions, but still removals and updates
	}
	record, ok := ix.entryRecord(rel, parentRel, parent, cache)
	if !ok {
		if existing != nil {
			ix.drop(b, parent, name, existing)
		}
		return false
	}
	isDir := record.Kind == "directory"
	if existing != nil && existing.isDir == isDir {
		if existing.rec != record {
			ix.mu.Lock()
			existing.rec = record
			ix.mu.Unlock()
			b.upsert(record)
		}
		if isDir && deep {
			ix.rescanContents(ctx, b, rel, existing)
		}
		return false
	}
	if existing != nil {
		ix.drop(b, parent, name, existing)
	}
	if ix.count >= ix.limits.Records {
		ix.addLimited("recordCount")
		return true
	}
	added := &node{rec: record, isDir: isDir}
	if isDir {
		added.children = map[string]*node{}
	}
	ix.mu.Lock()
	parent.children[name] = added
	parent.noteChild(name, 1)
	ix.count++
	ix.mu.Unlock()
	b.upsert(record)
	if isDir {
		ix.rescanContents(ctx, b, rel, added)
	}
	return false
}

// applyCache is what one Apply learns once and reuses: ignore rules per directory, the exact names
// a directory lists (for volumes that match names without regard to case), and how many of the
// batch's paths share a lowercase spelling.
type applyCache struct {
	stacks      map[string]*ignoreStack
	names       map[string]map[string]bool
	batchFolded map[string]int
}

func newApplyCache(changes IndexChanges) *applyCache {
	c := &applyCache{
		stacks: map[string]*ignoreStack{}, names: map[string]map[string]bool{}, batchFolded: map[string]int{},
	}
	seen := map[string]bool{}
	for _, list := range [][]string{changes.Rescan, changes.Reconcile} {
		for _, rel := range list {
			if !seen[rel] {
				seen[rel] = true
				c.batchFolded[strings.ToLower(rel)]++
			}
		}
	}
	return c
}

func (c *applyCache) reset() {
	clear(c.stacks)
	clear(c.names)
}

// spelledOtherwise reports whether rel only exists on disk under another capitalization. A
// case-insensitive volume answers a stat of a.txt with A.txt, so after a case-only rename both
// names would stay in the index; only the directory listing tells which spelling exists. That
// listing is read only when a differently cased sibling is known: one the index already holds under
// parent, or one named in the same batch.
func (ix *Index) spelledOtherwise(rel, parentRel string, parent *node, info os.FileInfo, cache *applyCache) bool {
	name := strings.TrimPrefix(rel[len(parentRel):], "/")
	held := 0
	if parent.children[name] != nil {
		held = 1
	}
	if parent.foldedCount(strings.ToLower(name)) <= held && cache.batchFolded[strings.ToLower(rel)] <= 1 {
		return false
	}
	flipped := flipCase(name)
	if flipped == name {
		return false
	}
	other, err := os.Lstat(filepath.Join(ix.root, parentRel, flipped))
	if err != nil || !os.SameFile(info, other) {
		return false // this volume tells the two spellings apart
	}
	// The cached listing may predate this entry, so only a listing read now can say it is missing.
	listed, cached := cache.names[parentRel]
	if cached && listed[name] {
		return false
	}
	listed = map[string]bool{}
	if file, err := os.Open(filepath.Join(ix.root, parentRel)); err == nil {
		names, _ := file.Readdirnames(-1)
		_ = file.Close()
		for _, n := range names {
			listed[n] = true
		}
	}
	cache.names[parentRel] = listed
	return len(listed) > 0 && !listed[name]
}

// flipCase swaps the case of the first letter of name; a name without one comes back unchanged.
func flipCase(name string) string {
	for i, r := range name {
		if lower := unicode.ToLower(r); lower != r {
			return name[:i] + string(lower) + name[i+utf8.RuneLen(r):]
		}
		if upper := unicode.ToUpper(r); upper != r {
			return name[:i] + string(upper) + name[i+utf8.RuneLen(r):]
		}
	}
	return name
}

// entryRecord is the record the disk gives rel, if a scan would keep it.
func (ix *Index) entryRecord(rel, parentRel string, parent *node, cache *applyCache) (IndexRecord, bool) {
	if name := rel[len(parentRel):]; strings.HasPrefix(strings.TrimPrefix(name, "/"), ".") || slices.Contains(ix.noise, strings.TrimPrefix(name, "/")) {
		return IndexRecord{}, false
	}
	if relativeDepth(rel) > ix.limits.Depth {
		ix.addLimited("depth")
		return IndexRecord{}, false
	}
	info, err := os.Lstat(filepath.Join(ix.root, rel))
	if err != nil {
		return IndexRecord{}, false
	}
	if ix.spelledOtherwise(rel, parentRel, parent, info, cache) {
		return IndexRecord{}, false
	}
	stack, known := cache.stacks[parentRel]
	if !known {
		directory := filepath.Join(ix.root, parentRel)
		ix.mu.Lock()
		global := ix.global
		ix.mu.Unlock()
		stack = containingIgnoreStack(directory, global).withGitignore(directory)
		cache.stacks[parentRel] = stack
	}
	found, ok := searchEntry(ix.root, rel, info.IsDir(), func() (os.FileInfo, error) { return info, nil }, stack)
	if !ok {
		return IndexRecord{}, false
	}
	return IndexRecord{Path: rel, Kind: found.Kind, Size: found.Size, Modified: found.Modified}, true
}

// rescanContents reads the directory at rel again and applies the difference to n.
func (ix *Index) rescanContents(ctx context.Context, b *batch, rel string, n *node) {
	ix.mu.Lock()
	budget := max(0, ix.limits.Records-(ix.count-countBelow(n)))
	global := ix.global
	ix.mu.Unlock()
	result, err := ix.scan(ctx, rel, budget, global)
	if err != nil {
		return // gone or unreadable: the event for its removal follows, or the next rebuild finds out
	}
	ix.mu.Lock()
	defer ix.mu.Unlock()
	ix.count += ix.diff(b, rel, n, result.top)
	n.scanned = result.top.scanned
	for reason := range result.reasons {
		ix.limited[reason] = true
	}
}

// diff turns old into nw, the same directory read again, and records the difference in b. It
// returns how many records the tree gained. The caller holds mu.
func (ix *Index) diff(b *batch, rel string, old, nw *node) int {
	gained := 0
	old.folds = nil
	for name, was := range old.children {
		if now := nw.children[name]; now == nil || now.isDir != was.isDir {
			gained -= removeTree(b, was)
			delete(old.children, name)
		}
	}
	for name, now := range nw.children {
		was := old.children[name]
		if was == nil {
			old.children[name] = now
			gained += addTree(b, now)
			continue
		}
		if was.rec != now.rec {
			was.rec = now.rec
			b.upsert(now.rec)
		}
		if was.isDir {
			was.scanned = now.scanned
			gained += ix.diff(b, joinRelative(rel, name), was, now)
		}
	}
	return gained
}

func removeTree(b *batch, n *node) int {
	removed := 1
	b.remove(n.rec.Path)
	for _, child := range n.children {
		removed += removeTree(b, child)
	}
	return removed
}

func addTree(b *batch, n *node) int {
	added := 1
	b.upsert(n.rec)
	for _, child := range n.children {
		added += addTree(b, child)
	}
	return added
}

func countBelow(n *node) int {
	total := 0
	for _, child := range n.children {
		total += 1 + countBelow(child)
	}
	return total
}

func (ix *Index) drop(b *batch, parent *node, name string, n *node) {
	ix.mu.Lock()
	defer ix.mu.Unlock()
	ix.count -= removeTree(b, n)
	delete(parent.children, name)
	parent.noteChild(name, -1)
}

func (ix *Index) addLimited(reason string) {
	ix.mu.Lock()
	ix.limited[reason] = true
	ix.mu.Unlock()
}

func (ix *Index) lookup(rel string) *node {
	n := ix.top
	if rel == "" {
		return n
	}
	for _, name := range strings.Split(rel, "/") {
		if n = n.children[name]; n == nil || !n.isDir {
			return nil
		}
	}
	return n
}

func splitRelative(rel string) (parent, name string) {
	if i := strings.LastIndexByte(rel, '/'); i >= 0 {
		return rel[:i], rel[i+1:]
	}
	return "", rel
}

func joinRelative(parent, name string) string {
	if parent == "" {
		return name
	}
	return parent + "/" + name
}

func relativeDepth(rel string) int {
	if rel == "" {
		return 0
	}
	return strings.Count(rel, "/") + 1
}

func compareDepth(a, b string) int {
	if d := relativeDepth(a) - relativeDepth(b); d != 0 {
		return d
	}
	return strings.Compare(a, b)
}

// coveringPaths drops every path that lies under another of the list, and sorts the rest shallow first.
func coveringPaths(paths []string) []string {
	sorted := slices.Clone(paths)
	slices.SortFunc(sorted, compareDepth)
	kept := map[string]bool{}
	var result []string
	for _, rel := range sorted {
		if kept[rel] || hasCoveredPrefix(kept, rel) {
			continue
		}
		kept[rel] = true
		result = append(result, rel)
	}
	return result
}

// hasCoveredPrefix reports whether rel or one of its ancestors is in set; "" is every path's ancestor.
func hasCoveredPrefix(set map[string]bool, rel string) bool {
	if set[""] || set[rel] {
		return true
	}
	for i := 0; i < len(rel); i++ {
		if rel[i] == '/' && set[rel[:i]] {
			return true
		}
	}
	return false
}

// RefillNeeded reports whether the record cap once cut the index off and deletions have since left
// real room, so that a rebuild would add what was turned away. A bit of slack keeps a root that is
// still over the cap from rebuilding after every removal.
func (ix *Index) RefillNeeded() bool {
	ix.mu.Lock()
	defer ix.mu.Unlock()
	return ix.limited["recordCount"] && ix.count <= ix.limits.Records-ix.limits.Records/10
}
