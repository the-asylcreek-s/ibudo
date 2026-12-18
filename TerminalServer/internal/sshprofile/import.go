package sshprofile

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"slices"
	"strings"
)

const (
	importMaxAliases = 1024
	importMaxDepth   = 16
	importMaxFiles   = 256
	importMaxBytes   = 32 * 1024 * 1024
)

// The error text is the wire value of ImportPreview.RootFailure.
var (
	errImportUnreadable = errors.New("unreadable_root")
	errImportInvalid    = errors.New("invalid_root")
	errImportLimit      = errors.New("resource_limit_exceeded")
)

type ImportAlias struct {
	Alias           string `json:"alias"`
	SourceFile      string `json:"sourceFile"`
	Line            int64  `json:"line"`
	AlreadyImported bool   `json:"alreadyImported"`
	// Settings from the alias's own Host blocks, for display only. Host * and
	// Match blocks are not applied.
	HostName     string `json:"hostName,omitempty"`
	User         string `json:"user,omitempty"`
	Port         string `json:"port,omitempty"`
	IdentityFile string `json:"identityFile,omitempty"`
	ProxyJump    string `json:"proxyJump,omitempty"`
}
type ImportPreview struct {
	Aliases     []ImportAlias `json:"aliases"`
	RootFailure string        `json:"rootFailure,omitempty"`
}
type sshImporter struct {
	ctx                         context.Context
	home, base                  string
	existing                    map[string]bool
	index                       map[string]int
	cache                       map[string]string
	active, distinct            map[string]bool
	occurrences, evaluatedBytes int
	globVisits                  int
	globExceeded                bool
	aliases                     []ImportAlias
}

// PreviewImport lists the concrete Host aliases that plain `ssh` would read from
// <home>/.ssh/config and the files it includes. existing holds lowercased
// aliases that already have a profile.
func PreviewImport(ctx context.Context, home string, existing map[string]bool) ImportPreview {
	empty := ImportPreview{Aliases: []ImportAlias{}}
	base := filepath.Join(home, ".ssh")
	root := filepath.Join(base, "config")
	if _, err := os.Stat(root); os.IsNotExist(err) {
		return empty
	}
	importer := sshImporter{ctx: ctx, home: home, base: base, existing: existing, index: map[string]int{}, cache: map[string]string{}, active: map[string]bool{}, distinct: map[string]bool{}, aliases: empty.Aliases}
	err := importer.evaluateFile(root, 1, true)
	switch {
	case err == nil:
		return ImportPreview{Aliases: importer.aliases}
	case ctx.Err() != nil:
		return empty
	case errors.Is(err, errImportUnreadable), errors.Is(err, errImportInvalid), errors.Is(err, errImportLimit):
		empty.RootFailure = err.Error()
	default:
		empty.RootFailure = errImportInvalid.Error()
	}
	return empty
}

// evaluateFile reads path and collects its aliases. Problems with an included
// file skip that file; only the root file or an alias overflow fails the preview.
func (e *sshImporter) evaluateFile(path string, depth int, root bool) error {
	if err := e.ctx.Err(); err != nil {
		return err
	}
	skip := func(err error) error {
		if root {
			return err
		}
		return nil
	}
	if depth > importMaxDepth || e.occurrences >= importMaxFiles {
		return skip(errImportLimit)
	}
	e.occurrences++
	identity := sshImportFileIdentity(path)
	if e.active[identity] {
		return nil
	}
	e.distinct[identity] = true
	if len(e.distinct) > importMaxFiles {
		return skip(errImportLimit)
	}
	text, err := e.readFile(path, identity)
	if err != nil {
		if e.ctx.Err() != nil {
			return e.ctx.Err()
		}
		return skip(err)
	}
	e.evaluatedBytes += len(text)
	if e.evaluatedBytes > importMaxBytes {
		return skip(errImportLimit)
	}
	e.active[identity] = true
	defer delete(e.active, identity)
	return e.parse(text, path, depth)
}

func (e *sshImporter) parse(text, path string, depth int) error {
	// ssh reads an Include only when its enclosing block matches the alias being
	// resolved, which is certain only at top level or under Host *.
	followIncludes := true
	var block []int
	for offset, raw := range sshImportLines(text) {
		if err := e.ctx.Err(); err != nil {
			return err
		}
		line := tokenizeSSHImport(raw)
		if line == nil {
			continue
		}
		switch line.keyword {
		case "match":
			followIncludes = false
			block = nil
		case "host":
			followIncludes = slices.Contains(line.values, "*")
			block = nil
			for _, alias := range line.values {
				if err := e.add(alias, path, int64(offset+1)); err != nil {
					return err
				}
				if i, ok := e.index[strings.ToLower(alias)]; ok && !slices.Contains(block, i) {
					block = append(block, i)
				}
			}
		case "hostname", "user", "port", "identityfile", "proxyjump":
			if len(line.values) == 0 {
				continue
			}
			for _, i := range block {
				e.aliases[i].setFirst(line.keyword, line.values[0])
			}
		case "include":
			if !followIncludes {
				continue
			}
			for _, pattern := range line.values {
				if sshImportExpansion(pattern) {
					continue
				}
				// Relative includes resolve against ~/.ssh, even when nested.
				for _, match := range e.resolve(pattern, e.base) {
					if err := e.evaluateFile(match, depth+1, false); err != nil {
						return err
					}
				}
			}
		}
	}
	return nil
}

func (e *sshImporter) add(alias, path string, line int64) error {
	key := strings.ToLower(alias)
	if _, seen := e.index[key]; seen || strings.ContainsAny(alias, "*?!") || !importableAlias(alias, path, line) {
		return nil
	}
	if len(e.aliases) >= importMaxAliases {
		return errImportLimit
	}
	e.index[key] = len(e.aliases)
	e.aliases = append(e.aliases, ImportAlias{Alias: alias, SourceFile: path, Line: line, AlreadyImported: e.existing[key]})
	return nil
}

// setFirst keeps the first value, as ssh does.
func (a *ImportAlias) setFirst(keyword, value string) {
	field := map[string]*string{"hostname": &a.HostName, "user": &a.User, "port": &a.Port, "identityfile": &a.IdentityFile, "proxyjump": &a.ProxyJump}[keyword]
	if *field == "" {
		*field = value
	}
}

// importableAlias keeps aliases that would later fail profile validation out of
// the preview.
func importableAlias(alias, path string, line int64) bool {
	probe := ImportedProfile(ImportAlias{Alias: alias, SourceFile: path, Line: line}, "00000000-0000-0000-0000-000000000000", 0)
	return ValidateAddress(alias) == nil && Validate(probe) == ""
}
