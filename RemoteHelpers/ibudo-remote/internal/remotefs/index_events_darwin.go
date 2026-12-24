//go:build darwin && cgo

package remotefs

import (
	"slices"
	"strings"

	"ibudo-remote/fsevents"
)

// MapFSEvents turns watch events into what the search index must re-read. Paths come in as the
// stream spells them (diskRoot is the root's on-disk spelling) and go out relative to the root.
// rebuild asks for a full rescan: the log cannot be trusted, or the change is one no single path
// describes (.git/info/exclude).
//
// The events are only hints about where to look. The index decides from the disk, so an event that
// says too much, arrives twice, or arrives after the scan already saw its file does no harm.
func MapFSEvents(events []fsevents.WatchEvent, diskRoot string, exclusions, noise []string) (changes IndexChanges, rebuild bool) {
	prefix := strings.TrimSuffix(diskRoot, "/") + "/"
	for _, event := range events {
		if event.Flags&fsevents.PoisonFlags != 0 {
			return changes, true
		}
		if !strings.HasPrefix(event.Path, prefix) || underAny(event.Path, exclusions) {
			continue // the root itself, or something outside it
		}
		relative := event.Path[len(prefix):]
		components := strings.Split(relative, "/")
		entryChanged := event.Flags&(fsevents.FlagItemCreated|fsevents.FlagItemRemoved|fsevents.FlagItemRenamed|fsevents.FlagItemCloned) != 0
		parent := ""
		if i := strings.LastIndexByte(relative, '/'); i >= 0 {
			parent = relative[:i]
		}

		// Git's own files are hidden from the search, but they decide what it shows.
		if git := slices.Index(components, ".git"); git >= 0 {
			switch {
			case !searchable(components[:git], noise):
			case len(components) == git+1 && entryChanged:
				// A repository appeared, went or moved: its folder's rules change with it.
				changes.Rescan = append(changes.Rescan, parent)
			case len(components) == git+3 && components[git+1] == "info" && components[git+2] == "exclude":
				return changes, true
			}
			continue
		}
		last := len(components) - 1
		if components[last] == ".gitignore" && searchable(components[:last], noise) {
			changes.Rescan = append(changes.Rescan, parent)
			continue
		}
		if !searchable(components, noise) {
			continue
		}
		if event.Flags&fsevents.FlagItemIsDir != 0 && entryChanged {
			changes.Rescan = append(changes.Rescan, relative)
		} else {
			changes.Reconcile = append(changes.Reconcile, relative)
			if event.Flags&fsevents.FlagItemIsDir != 0 && event.Flags&(fsevents.FlagItemInodeMeta|fsevents.FlagItemChangeOwner) != 0 {
				changes.Reread = append(changes.Reread, relative) // it may have become readable
			}
		}
	}
	return changes, false
}

// searchable reports whether the search can list entries with these path components: none is
// hidden or noise.
func searchable(components, noise []string) bool {
	for _, name := range components {
		if strings.HasPrefix(name, ".") || slices.Contains(noise, name) {
			return false
		}
	}
	return true
}

func underAny(path string, directories []string) bool {
	for _, directory := range directories {
		if path == directory || strings.HasPrefix(path, directory+"/") {
			return true
		}
	}
	return false
}
