package sshprofile

import (
	"errors"
	"strings"
	"unicode"
	"unicode/utf8"

	"github.com/rivo/uniseg"
)

func sshImportCharacters(value string) []string {
	result := []string{}
	graphemes := uniseg.NewGraphemes(value)
	for graphemes.Next() {
		result = append(result, graphemes.Str())
	}
	return result
}
func sshImportCharacterWhitespace(value string) bool {
	r, _ := utf8.DecodeRuneInString(value)
	return unicode.IsSpace(r)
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
func tokenizeSSHImport(raw, source string, number int64) (*sshImportLine, error) {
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
	span := sshSourceSpan{source, number, number}
	if quoted != "" || escaped {
		first := current.String()
		if len(tokens) > 0 {
			first = tokens[0]
		}
		keyword := "__invalid__"
		if strings.ToLower(strings.SplitN(first, "=", 2)[0]) == "host" {
			keyword = "__invalid_host__"
		}
		if !sshImportSpanValid(span) {
			return nil, errors.New("invalid_root")
		}
		return &sshImportLine{keyword: keyword, values: []string{}, span: span}, nil
	}
	if current.Len() != 0 {
		tokens = append(tokens, current.String())
	}
	if len(tokens) == 0 {
		return nil, nil
	}
	first := tokens[0]
	keyword := first
	values := tokens[1:]
	if equals := strings.IndexByte(first, '='); equals >= 0 {
		keyword = first[:equals]
		attached := first[equals+1:]
		if attached != "" || len(values) == 0 {
			values = append([]string{attached}, values...)
		}
	}
	if !sshImportSpanValid(span) {
		return nil, errors.New("invalid_root")
	}
	if keyword == "" {
		return &sshImportLine{keyword: "__invalid__", values: []string{}, span: span}, nil
	}
	return &sshImportLine{strings.ToLower(keyword), values, sshImportRemainder(raw), span}, nil
}
func sshImportRemainder(raw string) string {
	chars := sshImportCharacters(raw)
	index := 0
	for index < len(chars) && sshImportCharacterWhitespace(chars[index]) {
		index++
	}
	for index < len(chars) && !sshImportCharacterWhitespace(chars[index]) && chars[index] != "=" {
		index++
	}
	for index < len(chars) && sshImportCharacterWhitespace(chars[index]) {
		index++
	}
	if index < len(chars) && chars[index] == "=" {
		index++
		for index < len(chars) && sshImportCharacterWhitespace(chars[index]) {
			index++
		}
	}
	var result strings.Builder
	quote := ""
	escaped := false
	for ; index < len(chars); index++ {
		char := chars[index]
		if escaped {
			result.WriteString(char)
			escaped = false
		} else if char == "\\" {
			result.WriteString(char)
			escaped = true
		} else if quote != "" {
			result.WriteString(char)
			if char == quote {
				quote = ""
			}
		} else if char == "\"" || char == "'" {
			quote = char
			result.WriteString(char)
		} else if char == "#" {
			break
		} else {
			result.WriteString(char)
		}
	}
	return strings.TrimFunc(result.String(), func(r rune) bool {
		return sshWhitespace(r) && r != '\n' && r != '\r' && r != '\v' && r != '\f' && r != '\u0085' && r != '\u2028' && r != '\u2029'
	})
}
func sshImportExpansion(value string) bool { return strings.ContainsAny(value, "%$") }
func sshImportLocalExpansion(value string) bool {
	quote := ""
	escaped := false
	for _, char := range sshImportCharacters(value) {
		if escaped {
			escaped = false
			continue
		}
		if char == "\\" {
			escaped = true
			continue
		}
		if quote != "" {
			if char == quote {
				quote = ""
			} else if quote == "\"" && (char == "$" || char == "%") {
				return true
			}
			continue
		}
		if char == "'" || char == "\"" {
			quote = char
			continue
		}
		if char == "$" || char == "%" {
			return true
		}
	}
	return false
}
func sshUnsupportedSelector(values []string) bool {
	return len(values) != 1 || strings.ContainsAny(values[0], "*?") || strings.HasPrefix(values[0], "!")
}
func sshImportUnique(values []string) []string {
	result := []string{}
	seen := map[string]bool{}
	for _, value := range values {
		if !seen[value] {
			result = append(result, value)
			seen[value] = true
		}
	}
	return result
}
func sshImportSpanValid(span sshSourceSpan) bool {
	return sshCleanText(span.SourceID, 1024) && sshTrimSpace(span.SourceID) == span.SourceID && span.StartLine > 0 && span.EndLine >= span.StartLine && span.EndLine <= 1000000000
}
