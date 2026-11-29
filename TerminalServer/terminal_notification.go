package main

import (
	"crypto/rand"
	"strings"
	"unicode/utf8"
)

const terminalNotificationEvent = "terminal.notification"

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

type terminalNotificationParser struct {
	mode    int
	payload []byte
	discard bool

	// Only tmux control-mode output may unwrap passthrough DCS strings.
	passthrough    *terminalNotificationParser
	dcsPrefixBytes int
}

func (p *terminalNotificationParser) consume(data []byte, emit func(title, body string)) {
	for _, b := range data {
		switch p.mode {
		case notificationGround:
			if b == 0x1b {
				p.mode = notificationEscape
			}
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
				p.passthrough.consume([]byte{b}, emit)
			}
		case notificationPassthroughEscape:
			switch b {
			case 0x1b:
				p.mode = notificationPassthrough
				p.passthrough.consume([]byte{b}, emit)
			case '\\':
				p.mode = notificationGround
				*p.passthrough = terminalNotificationParser{}
			default:
				p.mode = notificationString
				*p.passthrough = terminalNotificationParser{}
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

func (p *terminalNotificationParser) finish(emit func(title, body string)) {
	payload := p.payload
	discard := p.discard
	p.mode, p.payload, p.discard = notificationGround, p.payload[:0], false
	if discard || !utf8.Valid(payload) {
		return
	}
	command, value, _ := strings.Cut(string(payload), ";")
	switch command {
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

func (s *server) recordTerminalNotification(t *terminal, title, body string, metadata map[string]any) {
	event := ownerEvent("notification/"+rand.Text(), "", "terminal", terminalNotificationEvent, "succeeded", metadata)
	event.Summary, event.Message = title, body
	event.Context = t.activityContext
	event.Context.PaneKind = activityText("terminal")
	event.Context.PaneID = activityText(t.id)
	event.Context.ScopeType = activityText("pane")
	event.Context.ScopeID = activityText(t.id)
	s.host.recordOwnerEvent(event)
}
