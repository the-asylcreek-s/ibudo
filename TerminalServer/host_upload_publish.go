package main

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"unicode/utf8"
)

func publishHostUpload(root *os.Root, partial, name, policy string, staged bool) (string, string, string) {
	if policy == "replace" {
		info, err := root.Lstat(name)
		if err == nil && info.IsDir() {
			return "", "", "destination_is_directory"
		}
		if err != nil && !errors.Is(err, os.ErrNotExist) {
			return "", "", "publish_failed"
		}
		// Rename replaces a symlink entry itself and atomically refuses directories.
		if err := root.Rename(partial, name); err != nil {
			return "", "", "publish_failed"
		}
		return name, "published", ""
	}
	for attempt := 0; attempt < 10000; attempt++ {
		candidate := name
		if attempt > 0 {
			candidate = numberedHostUploadName(name, attempt)
		}
		// APFS names are case-insensitive by default, so a differently cased name would collide with the marker.
		if staged && strings.EqualFold(candidate, hostPasteMarker) {
			continue
		}
		err := root.Link(partial, candidate)
		if err != nil && !errors.Is(err, os.ErrExist) {
			// Volumes without hard links (exFAT, for example): rename only into a free name.
			if _, statErr := root.Lstat(candidate); errors.Is(statErr, os.ErrNotExist) {
				err = root.Rename(partial, candidate)
			} else if statErr == nil {
				err = os.ErrExist
			}
		}
		if err == nil {
			return candidate, "published", ""
		}
		if !errors.Is(err, os.ErrExist) {
			return "", "", "publish_failed"
		}
		if policy == "skip" {
			return name, "skipped", ""
		}
	}
	return "", "", "collision_limit"
}

func numberedHostUploadName(name string, number int) string {
	suffix := fmt.Sprintf(" (%d)", number)
	extension := filepath.Ext(name)
	stem := strings.TrimSuffix(name, extension)
	// Very long extensions are treated as part of the stem.
	if len(extension) > 64 {
		stem, extension = name, ""
	}
	limit := 255 - len(suffix) - len(extension)
	for len(stem) > limit {
		_, size := utf8.DecodeLastRuneInString(stem)
		stem = stem[:len(stem)-size]
	}
	return stem + suffix + extension
}
