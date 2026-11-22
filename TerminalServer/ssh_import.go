package main

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
)

type sshImportPreview struct {
	Outcomes    []sshImportOutcome `json:"outcomes"`
	RootFailure string             `json:"rootFailure,omitempty"`
}
type sshImportCandidate struct {
	Profile  sshProfile `json:"profile"`
	Selected bool       `json:"selectedByDefault"`
	Reasons  []string   `json:"reasonCodes,omitempty"`
}
type sshImportRejection struct {
	Location sshSourceSpan `json:"location"`
	Reasons  []string      `json:"reasonCodes"`
}
type sshImportOutcome struct {
	Accepted *struct {
		Value sshImportCandidate `json:"_0"`
	} `json:"accepted,omitempty"`
	Warned *struct {
		Value sshImportCandidate `json:"_0"`
	} `json:"warned,omitempty"`
	Rejected *struct {
		Value sshImportRejection `json:"_0"`
	} `json:"rejected,omitempty"`
}
type sshImportLine struct {
	keyword   string
	values    []string
	remainder string
	span      sshSourceSpan
}
type sshImportBlock struct {
	declaration sshImportLine
	end         int64
	directives  []sshImportLine
	reasons     []string
}
type sshImporter struct {
	ctx                                                context.Context
	home                                               string
	cache                                              map[string]string
	active, distinct                                   map[string]bool
	occurrences, evaluatedBytes, globVisits            int
	globExceeded, globalDependency, selectorDependency bool
	outcomes                                           []sshImportOutcome
	ordinal                                            uint64
}

func previewSSHImport(ctx context.Context, root, home string) sshImportPreview {
	empty := sshImportPreview{Outcomes: []sshImportOutcome{}}
	if !filepath.IsAbs(root) {
		empty.RootFailure = "invalid_root"
		return empty
	}
	root = filepath.Clean(root)
	if _, err := os.Stat(root); os.IsNotExist(err) {
		return empty
	}
	importer := sshImporter{ctx: ctx, home: home, cache: map[string]string{}, active: map[string]bool{}, distinct: map[string]bool{}, outcomes: []sshImportOutcome{}}
	err := importer.evaluateFile(root, 1, true)
	if errors.Is(err, context.Canceled) || errors.Is(err, context.DeadlineExceeded) {
		return empty
	}
	if err != nil {
		if _, statErr := os.Stat(root); os.IsNotExist(statErr) {
			return empty
		}
		switch err.Error() {
		case "unreadable_root", "invalid_root", "resource_limit_exceeded":
			empty.RootFailure = err.Error()
		default:
			empty.RootFailure = "invalid_root"
		}
		return empty
	}
	if len(importer.outcomes) > 256 {
		empty.RootFailure = "invalid_root"
		return empty
	}
	ids := map[string]bool{}
	for _, outcome := range importer.outcomes {
		var id string
		if outcome.Accepted != nil {
			id = outcome.Accepted.Value.Profile.ID
		}
		if outcome.Warned != nil {
			id = outcome.Warned.Value.Profile.ID
		}
		if id != "" {
			if ids[id] {
				empty.RootFailure = "invalid_root"
				return empty
			}
			ids[id] = true
		}
	}
	return sshImportPreview{Outcomes: importer.outcomes}
}
func (e *sshImporter) evaluateFile(path string, depth int, root bool) error {
	if err := e.ctx.Err(); err != nil {
		return err
	}
	fail := func(reason string) error {
		if root {
			return errors.New("resource_limit_exceeded")
		}
		return e.reject(sshSourceSpan{path, 1, 1}, []string{reason})
	}
	if depth > 16 || e.occurrences >= 256 {
		return fail("resource_limit_exceeded")
	}
	e.occurrences++
	identity := sshImportFileIdentity(path)
	if e.active[identity] {
		return fail("include_unavailable")
	}
	e.distinct[identity] = true
	if len(e.distinct) > 256 {
		return fail("resource_limit_exceeded")
	}
	text, err := e.readFile(path, identity)
	if err != nil {
		if e.ctx.Err() != nil {
			return e.ctx.Err()
		}
		if root {
			return err
		}
		reason := "include_unavailable"
		if err.Error() == "resource_limit_exceeded" {
			reason = err.Error()
		}
		return e.reject(sshSourceSpan{path, 1, 1}, []string{reason})
	}
	e.evaluatedBytes += len(text)
	if e.evaluatedBytes > 32*1024*1024 {
		return fail("resource_limit_exceeded")
	}
	e.active[identity] = true
	defer delete(e.active, identity)
	return e.parse(text, path, depth)
}
func (e *sshImporter) parse(text, path string, depth int) error {
	var block *sshImportBlock
	insideMatch, rejectedHost := false, false
	lines := sshImportLines(text)
	if strings.HasSuffix(text, "\n") && len(lines) > 0 && lines[len(lines)-1] == "" {
		lines = lines[:len(lines)-1]
	}
	for offset, raw := range lines {
		if err := e.ctx.Err(); err != nil {
			return err
		}
		number := int64(offset + 1)
		line, err := tokenizeSSHImport(raw, path, number)
		if err != nil {
			return err
		}
		if line == nil {
			if block != nil && block.declaration.span.SourceID == path {
				block.end = number
			}
			continue
		}
		switch line.keyword {
		case "host", "__invalid_host__":
			if block != nil {
				block.end = max(block.declaration.span.StartLine, number-1)
				if err = e.finish(*block); err != nil {
					return err
				}
			}
			insideMatch = false
			rejectedHost = line.keyword == "__invalid_host__"
			if rejectedHost {
				if err = e.reject(line.span, []string{"unsupported_option"}); err != nil {
					return err
				}
				block = nil
				continue
			}
			block = &sshImportBlock{declaration: *line, end: number}
			if e.globalDependency || e.selectorDependency {
				block.reasons = []string{"unsupported_option"}
			}
		case "match":
			if block != nil {
				block.end = max(block.declaration.span.StartLine, number-1)
				if err = e.finish(*block); err != nil {
					return err
				}
			}
			block = nil
			insideMatch = true
			rejectedHost = false
		case "include":
			if rejectedHost {
				continue
			}
			if insideMatch {
				if err = e.reject(line.span, []string{"unsupported_option"}); err != nil {
					return err
				}
				continue
			}
			if block != nil && block.declaration.span.SourceID == path {
				block.end = number
			}
			addReason := func(reason string) error {
				if block != nil {
					block.reasons = append(block.reasons, reason)
					return nil
				}
				return e.reject(line.span, []string{reason})
			}
			if len(line.values) == 0 {
				if err = addReason("include_unavailable"); err != nil {
					return err
				}
				continue
			}
			if block != nil {
				block.directives = append(block.directives, *line)
			}
			for _, pattern := range line.values {
				if sshImportExpansion(pattern) {
					if err = addReason("include_unavailable"); err != nil {
						return err
					}
					continue
				}
				matches := e.resolve(pattern, filepath.Dir(path))
				if e.globExceeded {
					if err = addReason("resource_limit_exceeded"); err != nil {
						return err
					}
					continue
				}
				if len(matches) == 0 {
					if err = addReason("include_unavailable"); err != nil {
						return err
					}
					continue
				}
				for _, match := range matches {
					if block != nil {
						err = e.mergeInclude(match, depth+1, block)
					} else {
						err = e.evaluateFile(match, depth+1, false)
					}
					if err != nil {
						return err
					}
				}
			}
		default:
			if block == nil {
				if !insideMatch && !rejectedHost {
					e.globalDependency = true
				}
				continue
			}
			if block.declaration.span.SourceID == path {
				block.end = number
			}
			block.directives = append(block.directives, *line)
		}
	}
	if block != nil {
		return e.finish(*block)
	}
	return nil
}
func (e *sshImporter) mergeInclude(path string, depth int, block *sshImportBlock) error {
	if err := e.ctx.Err(); err != nil {
		return err
	}
	fail := func(reason string) error { block.reasons = append(block.reasons, reason); return nil }
	if depth > 16 || e.occurrences >= 256 {
		return fail("resource_limit_exceeded")
	}
	e.occurrences++
	identity := sshImportFileIdentity(path)
	if e.active[identity] {
		return fail("include_unavailable")
	}
	e.distinct[identity] = true
	if len(e.distinct) > 256 {
		return fail("resource_limit_exceeded")
	}
	text, err := e.readFile(path, identity)
	if err != nil {
		if e.ctx.Err() != nil {
			return e.ctx.Err()
		}
		if err.Error() == "resource_limit_exceeded" {
			return fail(err.Error())
		}
		return fail("include_unavailable")
	}
	e.evaluatedBytes += len(text)
	if e.evaluatedBytes > 32*1024*1024 {
		return fail("resource_limit_exceeded")
	}
	e.active[identity] = true
	defer delete(e.active, identity)
	for offset, raw := range sshImportLines(text) {
		if err = e.ctx.Err(); err != nil {
			return err
		}
		line, err := tokenizeSSHImport(raw, path, int64(offset+1))
		if err != nil {
			return err
		}
		if line == nil {
			continue
		}
		switch line.keyword {
		case "host", "match":
			if line.keyword == "host" && sshUnsupportedSelector(line.values) {
				e.selectorDependency = true
			}
			block.reasons = append(block.reasons, "unsupported_option")
		case "include":
			if len(line.values) == 0 {
				block.reasons = append(block.reasons, "include_unavailable")
				continue
			}
			for _, pattern := range line.values {
				if sshImportExpansion(pattern) {
					block.reasons = append(block.reasons, "include_unavailable")
					continue
				}
				matches := e.resolve(pattern, filepath.Dir(path))
				if e.globExceeded {
					block.reasons = append(block.reasons, "resource_limit_exceeded")
					continue
				}
				if len(matches) == 0 {
					block.reasons = append(block.reasons, "include_unavailable")
					continue
				}
				for _, match := range matches {
					if err = e.mergeInclude(match, depth+1, block); err != nil {
						return err
					}
				}
			}
		default:
			block.directives = append(block.directives, *line)
		}
	}
	return nil
}
func (e *sshImporter) reject(span sshSourceSpan, reasons []string) error {
	if !sshImportSpanValid(span) {
		return errors.New("invalid_root")
	}
	reasons = sshImportUnique(reasons)
	if len(reasons) == 0 || len(reasons) > 16 {
		return errors.New("invalid_root")
	}
	e.outcomes = append(e.outcomes, sshImportOutcome{Rejected: &struct {
		Value sshImportRejection `json:"_0"`
	}{sshImportRejection{span, reasons}}})
	return nil
}
