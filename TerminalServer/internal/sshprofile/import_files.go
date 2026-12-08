package sshprofile

import (
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"syscall"
	"unicode/utf8"
)

func sshImportFileIdentity(path string) string {
	info, err := os.Stat(path)
	if err == nil {
		if stat, ok := info.Sys().(*syscall.Stat_t); ok {
			return fmt.Sprintf("resource:%d:%d", stat.Dev, stat.Ino)
		}
	}
	return "path:" + filepath.Clean(path)
}
func (e *sshImporter) readFile(path, identity string) (string, error) {
	if cached, ok := e.cache[identity]; ok {
		return cached, nil
	}
	info, err := os.Stat(path)
	if err != nil {
		return "", errors.New("unreadable_root")
	}
	if !info.Mode().IsRegular() {
		return "", errors.New("invalid_root")
	}
	if info.Size() > 8*1024*1024 {
		return "", errors.New("resource_limit_exceeded")
	}
	file, err := os.Open(path)
	if err != nil {
		return "", errors.New("unreadable_root")
	}
	defer file.Close()
	data := []byte{}
	buffer := make([]byte, 64*1024)
	for {
		if err = e.ctx.Err(); err != nil {
			return "", err
		}
		n, err := file.Read(buffer)
		data = append(data, buffer[:n]...)
		if len(data) > 8*1024*1024 {
			return "", errors.New("resource_limit_exceeded")
		}
		if err == io.EOF {
			break
		}
		if err != nil {
			return "", errors.New("unreadable_root")
		}
	}
	text := string(data)
	if strings.ContainsRune(text, 0) || !utf8.ValidString(text) {
		return "", errors.New("invalid_root")
	}
	e.cache[identity] = text
	return text, nil
}
func (e *sshImporter) resolve(pattern, directory string) []string {
	expanded := pattern
	if strings.HasPrefix(pattern, "~/") {
		expanded = filepath.Join(e.home, pattern[2:])
	}
	if !filepath.IsAbs(expanded) {
		expanded = filepath.Join(directory, expanded)
	}
	absolute := filepath.Clean(expanded)
	if !strings.ContainsAny(absolute, "*?") {
		if _, err := os.Stat(absolute); err == nil {
			return []string{absolute}
		}
		return nil
	}
	components := strings.Split(strings.TrimPrefix(absolute, "/"), "/")
	matches := []string{}
	e.expandGlob("/", components, 0, &matches)
	sort.Strings(matches)
	return matches
}
func (e *sshImporter) globVisit() bool {
	e.globVisits++
	if e.globVisits > 256 {
		e.globExceeded = true
		return false
	}
	return true
}
func (e *sshImporter) expandGlob(directory string, components []string, index int, matches *[]string) {
	if len(*matches) > 256 || index >= len(components) {
		return
	}
	component := components[index]
	var candidates []string
	if strings.ContainsAny(component, "*?") {
		pattern := "^" + regexp.QuoteMeta(component) + "$"
		pattern = strings.ReplaceAll(strings.ReplaceAll(pattern, `\*`, ".*"), `\?`, ".")
		expression, err := regexp.Compile(pattern)
		if err != nil {
			return
		}
		// Read one entry at a time: a directory with millions of names must not
		// bypass the same total traversal budget used by the native importer.
		file, err := os.Open(directory)
		if err != nil {
			return
		}
		defer file.Close()
		for {
			entries, err := file.Readdirnames(1)
			for _, name := range entries {
				if !e.globVisit() {
					return
				}
				if expression.MatchString(name) {
					candidates = append(candidates, filepath.Join(directory, name))
				}
			}
			if err != nil {
				break
			}
		}
		sort.Strings(candidates)
	} else {
		if !e.globVisit() {
			return
		}
		candidates = []string{filepath.Join(directory, component)}
	}
	for _, candidate := range candidates {
		if len(*matches) > 256 {
			return
		}
		if index == len(components)-1 {
			if _, err := os.Stat(candidate); err == nil {
				*matches = append(*matches, filepath.Clean(candidate))
			}
		} else {
			e.expandGlob(candidate, components, index+1, matches)
		}
	}
}
