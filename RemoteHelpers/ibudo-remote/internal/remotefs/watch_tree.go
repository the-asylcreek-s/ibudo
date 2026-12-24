package remotefs

import (
	"context"
	"os"
	"path"
	"path/filepath"
)

// startTreeWatch starts the platform's watch of root, whose reports go into log, and answers how to
// stop it. A watch that cannot cover the root (the budget, a platform without one) answers an error:
// the root is then served as unwatched. The watch draws on budget as the index's does.
type startTreeWatch func(ctx context.Context, root string, noise []string, budget *watchBudget, log *changeLog) (stop func(), err error)

// notifySink is where a notifier reports what it saw: the index's batcher, or a treeSink.
type notifySink interface {
	addReconcile(rel string)
	addRescan(rel string)
	addReread(rel string)
	fail(err error)
}

// treeSink turns a notifier's reports into the log of an fs.watch root. A directory that appeared is
// walked: watched first, then listed, so what was made between the two is found and what is made
// after is heard.
type treeSink struct {
	ctx      context.Context
	root     string
	noise    []string
	log      *changeLog
	notifier notifier // set before the notifier's reader can report
}

func (s *treeSink) addReconcile(rel string) {
	if !insideSkipped(s.root, rel, s.noise) {
		s.log.add(watchChange{rel, changeFile})
	}
}

func (s *treeSink) addRescan(rel string) {
	if insideSkipped(s.root, rel, s.noise) {
		return
	}
	s.log.add(watchChange{rel, changeDirEntry})
	if skippedWatchPath(s.root, rel, s.noise) {
		return
	}
	if err := walkWatch(s.ctx, s.root, s.noise, s.notifier, s.log, rel, true); err != nil && s.ctx.Err() == nil {
		s.log.fail(err)
	}
}

func (s *treeSink) addReread(rel string) {
	if !insideSkipped(s.root, rel, s.noise) {
		s.log.add(watchChange{rel, changeDirMeta})
	}
}

func (s *treeSink) fail(err error) { s.log.fail(err) }

// insideSkipped reports whether rel is below a directory the watch leaves out. The skipped directory
// itself is reported to the client (it appeared); what is in it is not.
func insideSkipped(root, rel string, noise []string) bool {
	parent := path.Dir(rel)
	return parent != "." && skippedWatchPath(root, parent, noise)
}

// walkWatch watches the directory at rel and every directory below it that is not skipped, each before
// it is listed. report logs the entries it finds, for a directory that appeared while the watch ran.
// Symlinks are not followed. An error means the watch cannot cover the tree: the budget ran out.
func walkWatch(ctx context.Context, root string, noise []string, n notifier, log *changeLog, rel string, report bool) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	if err := n.watch(rel); err != nil {
		return err
	}
	entries, err := os.ReadDir(filepath.Join(root, rel))
	if err != nil {
		return nil // gone or unreadable: a later event, or the client's refresh, finds out
	}
	for _, entry := range entries {
		child := joinRelative(rel, entry.Name())
		if report {
			kind := changeFile
			if entry.IsDir() {
				kind = changeDirEntry
			}
			log.add(watchChange{child, kind})
		}
		if entry.IsDir() && !skippedWatchPath(root, child, noise) {
			if err := walkWatch(ctx, root, noise, n, log, child, report); err != nil {
				return err
			}
		}
	}
	return nil
}
