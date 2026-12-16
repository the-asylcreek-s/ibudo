package terminalnotification

import (
	"bytes"
	"strconv"
	"strings"
	"unicode/utf8"
)

const (
	notificationGround = iota
	notificationEscape
	notificationOSC
	notificationOSCEscape
	notificationString
	notificationStringEscape
	notificationDCSPrefix
	notificationPassthrough
	notificationPassthroughEscape
)

type Parser struct {
	mode    int
	payload []byte
	discard bool

	// A tmux control stream can also contain OSC wrapped in tmux passthrough.
	passthrough    *Parser
	dcsPrefixBytes int

	// commandFinished, when set, runs for each OSC 133;D (the shell's command-finished mark).
	commandFinished func()
}

// NewTmuxParser unwraps tmux passthrough. A zero-value Parser reads plain OSC. commandFinished,
// if not nil, runs once per OSC 133;D found, in order with the notifications.
func NewTmuxParser(commandFinished func()) *Parser {
	return &Parser{commandFinished: commandFinished, passthrough: &Parser{commandFinished: commandFinished}}
}

// reset drops a half-read passthrough sequence and keeps what the parser was built with.
func (p *Parser) reset() { *p = Parser{commandFinished: p.commandFinished} }

func (p *Parser) Idle() bool { return p.mode == notificationGround }

func (p *Parser) Consume(data []byte, emit func(title, body string)) {
	for len(data) > 0 {
		if p.mode == notificationGround {
			// Plain output holds no ESC; skip to the next one with SIMD instead of a byte loop.
			i := bytes.IndexByte(data, 0x1b)
			if i < 0 {
				return
			}
			data = data[i+1:]
			p.mode = notificationEscape
			continue
		}
		b := data[0]
		data = data[1:]
		switch p.mode {
		case notificationEscape:
			switch b {
			case ']':
				p.mode = notificationOSC
			case 'P':
				p.mode = notificationString
				if p.passthrough != nil {
					p.dcsPrefixBytes = 0
					p.mode = notificationDCSPrefix
				}
			case 'X', '^', '_':
				p.mode = notificationString
			case 0x1b:
			default:
				p.mode = notificationGround
			}
		case notificationDCSPrefix:
			const prefix = "tmux;"
			switch {
			case b == 0x1b:
				p.mode = notificationStringEscape
			case b != prefix[p.dcsPrefixBytes]:
				p.mode = notificationString
			default:
				p.dcsPrefixBytes++
				if p.dcsPrefixBytes == len(prefix) {
					p.mode = notificationPassthrough
				}
			}
		case notificationPassthrough:
			if b == 0x1b {
				p.mode = notificationPassthroughEscape
			} else {
				p.passthrough.Consume([]byte{b}, emit)
			}
		case notificationPassthroughEscape:
			switch b {
			case 0x1b:
				p.mode = notificationPassthrough
				p.passthrough.Consume([]byte{b}, emit)
			case '\\':
				p.mode = notificationGround
				p.passthrough.reset()
			default:
				p.mode = notificationString
				p.passthrough.reset()
			}
		case notificationString:
			if b == 0x1b {
				p.mode = notificationStringEscape
			}
		case notificationStringEscape:
			p.mode = notificationString
			if b == '\\' {
				p.mode = notificationGround
			}
		case notificationOSC:
			switch b {
			case 0x07:
				p.finish(emit)
			case 0x1b:
				p.mode = notificationOSCEscape
			default:
				if len(p.payload) == 4096 {
					p.discard = true
				}
				if !p.discard {
					p.payload = append(p.payload, b)
				}
			}
		case notificationOSCEscape:
			p.discard = p.discard || b != '\\'
			if b == '\\' || b == 0x07 {
				p.finish(emit)
			} else if b != 0x1b {
				p.mode = notificationOSC
			}
		}
	}
}

func (p *Parser) finish(emit func(title, body string)) {
	payload := p.payload
	discard := p.discard
	p.mode, p.payload, p.discard = notificationGround, p.payload[:0], false
	if discard || !utf8.Valid(payload) {
		return
	}
	command, value, _ := strings.Cut(string(payload), ";")
	switch command {
	case "133":
		if mark, _, _ := strings.Cut(value, ";"); mark == "D" && p.commandFinished != nil {
			p.commandFinished()
		}
	case "9":
		first, _, _ := strings.Cut(value, ";")
		if value != "" && first != "4" {
			emit("", value)
		}
	case "777":
		action, rest, _ := strings.Cut(value, ";")
		title, body, ok := strings.Cut(rest, ";")
		if action == "notify" && ok && (title != "" || body != "") {
			emit(title, body)
		}
	}
}

func DecodeTmuxOutput(escaped string) []byte {
	out := make([]byte, 0, len(escaped))
	for i := 0; i < len(escaped); i++ {
		if escaped[i] == '\\' && i+3 < len(escaped) {
			if value, err := strconv.ParseUint(escaped[i+1:i+4], 8, 8); err == nil {
				out = append(out, byte(value))
				i += 3
				continue
			}
		}
		out = append(out, escaped[i])
	}
	return out
}
