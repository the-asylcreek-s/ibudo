package sshprofile

import (
	"strings"
	"unicode"
	"unicode/utf8"

	"github.com/rivo/uniseg"
)

func sshImportCharacterWhitespace(value string) bool {
	r, _ := utf8.DecodeRuneInString(value)
	return unicode.IsSpace(r)
}

type sshImportLine struct {
	keyword string
	values  []string
}

func sshImportLines(text string) []string {
	// Swift's Character split treats CRLF as one grapheme, not a lone LF.
	lines := []string{}
	start := 0
	graphemes := uniseg.NewGraphemes(text)
	for graphemes.Next() {
		if graphemes.Str() == "\n" {
			from, to := graphemes.Positions()
			lines = append(lines, text[start:from])
			start = to
		}
	}
	return append(lines, text[start:])
}

// tokenizeSSHImport returns nil for blank and comment-only lines. A line with
// broken quoting keeps its keyword but no values, so a malformed Match still
// opens a Match block.
func tokenizeSSHImport(raw string) *sshImportLine {
	var tokens []string
	var current strings.Builder
	quoted := ""
	escaped := false
	consumedSeparatedEquals := false
	graphemes := uniseg.NewGraphemes(raw)
	for graphemes.Next() {
		char := graphemes.Str()
		if escaped {
			current.WriteString(char)
			escaped = false
			continue
		}
		if char == "\\" {
			escaped = true
			continue
		}
		if quoted != "" {
			if char == quoted {
				quoted = ""
			} else {
				current.WriteString(char)
			}
			continue
		}
		if char == "\"" || char == "'" {
			quoted = char
			continue
		}
		if char == "#" {
			break
		}
		if char == "=" && current.Len() == 0 && len(tokens) == 1 &&
			!consumedSeparatedEquals && !strings.Contains(tokens[0], "=") {
			consumedSeparatedEquals = true
			continue
		}
		if sshImportCharacterWhitespace(char) {
			if current.Len() != 0 {
				tokens = append(tokens, current.String())
				current.Reset()
			}
		} else {
			current.WriteString(char)
		}
	}
	broken := quoted != "" || escaped
	if current.Len() != 0 {
		tokens = append(tokens, current.String())
	}
	if len(tokens) == 0 {
		return nil
	}
	keyword := tokens[0]
	values := tokens[1:]
	if equals := strings.IndexByte(keyword, '='); equals >= 0 {
		attached := keyword[equals+1:]
		keyword = keyword[:equals]
		if attached != "" || len(values) == 0 {
			values = append([]string{attached}, values...)
		}
	}
	if keyword == "" {
		return nil
	}
	if broken {
		values = nil
	}
	return &sshImportLine{keyword: strings.ToLower(keyword), values: values}
}
func sshImportExpansion(value string) bool { return strings.ContainsAny(value, "%$") }
