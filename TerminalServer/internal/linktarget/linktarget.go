package linktarget

import (
	"net/url"
	"path"
	"path/filepath"
	"strconv"
	"strings"
	"unicode"
)

// The link rules port IbudoCore/Terminal/TerminalLinkTarget.swift and
// IbudoCore/FilePreview/FilePreviewSymlinkTarget.swift case for case.

// Colon-only schemes from Ghostty's link pattern. Other schemes need "://".
var linkColonSchemes = []string{"mailto:", "ssh:", "tel:", "magnet:", "news:"}

// Parse returns the path a clicked text names, and its line (0 when
// the text carried none). ok is false for text that is no file: empty text,
// control characters, an external URL, or a file: URL without an absolute path.
// The column is parsed and dropped.
func Parse(text string) (file string, line int, ok bool) {
	// Cc and Cf, as Swift's CharacterSet.controlCharacters.
	if text == "" || strings.IndexFunc(text, func(r rune) bool { return unicode.In(r, unicode.Cc, unicode.Cf) }) >= 0 {
		return "", 0, false
	}
	lowercased := strings.ToLower(text)
	if strings.HasPrefix(lowercased, "file:") {
		// The host names the machine that printed the link, which is the pane's own host.
		u, err := url.Parse(text)
		if err != nil || !strings.HasPrefix(u.Path, "/") || strings.ContainsRune(u.Path, 0) {
			return "", 0, false
		}
		file, line = splitLineAndColumn(u.Path)
		return file, line, true
	}
	if hasLinkURLScheme(text, lowercased) {
		return "", 0, false
	}
	file, line = splitLineAndColumn(text)
	if file == "" {
		return "", 0, false
	}
	return file, line, true
}

func splitLineAndColumn(text string) (file string, line int) {
	var numbers []int
	for len(numbers) < 2 {
		colon := strings.LastIndexByte(text, ':')
		if colon < 0 {
			break
		}
		digits := text[colon+1:]
		number, err := strconv.Atoi(digits)
		if digits == "" || strings.Trim(digits, "0123456789") != "" || err != nil || number < 1 {
			break
		}
		numbers = append([]int{number}, numbers...)
		text = text[:colon]
	}
	if len(numbers) > 0 {
		line = numbers[0]
	}
	return text, line
}

func hasLinkURLScheme(text, lowercased string) bool {
	for _, scheme := range linkColonSchemes {
		if strings.HasPrefix(lowercased, scheme) {
			return true
		}
	}
	i := strings.Index(text, "://")
	if i <= 0 {
		return false
	}
	scheme := text[:i]
	for n, r := range scheme {
		if !unicode.IsLetter(r) && (n == 0 || !(unicode.IsNumber(r) || strings.ContainsRune("+-.", r))) {
			return false
		}
	}
	return true
}

// ResolvePath returns an absolute, clean path, or false when the text has
// no known expansion here. Pass home for local panes only: ~ and $VAR text on a
// remote host stays unresolved.
func ResolvePath(p, cwd, home string) (string, bool) {
	if p == "" || strings.ContainsRune(p, 0) {
		return "", false
	}
	var joined string
	switch {
	case strings.HasPrefix(p, "/"):
		joined = p
	case p == "~" || strings.HasPrefix(p, "~/"):
		if !strings.HasPrefix(home, "/") {
			return "", false
		}
		joined = home + p[1:]
	case strings.HasPrefix(p, "~") || strings.HasPrefix(p, "$"):
		return "", false
	default:
		if !strings.HasPrefix(cwd, "/") {
			return "", false
		}
		joined = cwd + "/" + p
	}
	return path.Clean(joined), true
}

// Root is the Neovim open rule: the cwd when it contains the file,
// otherwise the file's folder.
func Root(file, cwd string) string {
	if strings.HasPrefix(cwd, "/") {
		cwd = path.Clean(cwd)
		if cwd != file && Contained(file, cwd) {
			return cwd
		}
	}
	return path.Dir(file)
}

// Escaped returns the target and its folder for a link that leaves
// root, and false when the resolved path stays inside the resolved root.
func Escaped(resolvedPath, resolvedRoot string) (target, root string, escaped bool) {
	if Contained(resolvedPath, resolvedRoot) {
		return "", "", false
	}
	return resolvedPath, path.Dir(resolvedPath), true
}

// LocalEscape is Escaped for real paths on this machine. A path
// or root that cannot be resolved is not an escape.
func LocalEscape(file, root string) (target, folder string, escaped bool) {
	resolvedPath, err := filepath.EvalSymlinks(file)
	if err != nil {
		return "", "", false
	}
	resolvedRoot, err := filepath.EvalSymlinks(root)
	if err != nil {
		return "", "", false
	}
	return Escaped(resolvedPath, resolvedRoot)
}

func Contained(p, root string) bool {
	return root == "/" || p == root || strings.HasPrefix(p, root+"/")
}
