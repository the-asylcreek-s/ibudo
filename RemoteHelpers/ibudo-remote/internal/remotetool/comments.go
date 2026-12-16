package remotetool

import (
	"errors"
	"strings"
	"unicode/utf8"
)

// SetCommentForwarder is configured before accepting ingress connections.
func (s *Service) SetCommentForwarder(forward func(Request) (any, error)) { s.forwardComment = forward }

func (s *Service) SetOpenForwarder(forward func(Request) (any, error)) { s.forwardOpen = forward }

// EditorRequest forwards a comment or open request of the discovered nvim entry regID, called by
// the helper that owns it: the identity comes from the entry, so r carries only the method and
// its payload.
func (s *Service) EditorRequest(regID string, r Request) (any, error) {
	s.mu.Lock()
	e := s.entries[regID]
	if !s.configured || e == nil || e.registration.Address.ToolKind != "nvim" {
		s.mu.Unlock()
		return nil, errors.New("stale_tool_identity")
	}
	r.RegistrationID = regID
	r.Address = e.registration.Address
	r.CapabilityID = e.registration.CapabilityID
	r.RegistrationGeneration = e.registration.RegistrationGeneration
	return s.forwardEntryRequest(e, r)
}

// forwardEntryRequest validates r against e and forwards it. s.mu is held on
// entry and released here.
func (s *Service) forwardEntryRequest(e *entry, r Request) (any, error) {
	path, forward, err := s.editorRequestPayload(r)
	if err != nil {
		s.mu.Unlock()
		return nil, err
	}
	matches := e.registration.CurrentFile != nil && *e.registration.CurrentFile == path
	for _, p := range e.registration.Buffers {
		matches = matches || p == path
	}
	if !matches {
		s.mu.Unlock()
		return nil, errors.New("stale_tool_context")
	}
	r.CWD = e.registration.CWD
	s.mu.Unlock()
	if forward == nil {
		return nil, errors.New("tool_unavailable")
	}
	return forward(r)
}

func (s *Service) editorRequestPayload(r Request) (string, func(Request) (any, error), error) {
	if r.CWD != nil || r.CurrentFile != nil || len(r.Buffers) != 0 || r.Tmux != nil || r.ProcessID != 0 || r.ForegroundProcessID != 0 || r.TmuxPaneID != "" || r.ClientID != "" || r.SocketPath != "" || r.RPCPath != "" || r.TargetID != "" || r.TargetKind != "" || r.OpenMode != "" {
		return "", nil, errors.New("invalid_tool_message")
	}
	if r.Method == OpenInIbudoMethod {
		if r.Comment != nil || !validPath(r.AbsoluteRemotePath) || r.AbsoluteRemotePath == "/" {
			return "", nil, errors.New("invalid_remote_path")
		}
		return r.AbsoluteRemotePath, s.forwardOpen, nil
	}
	c := r.Comment
	if r.AbsoluteRemotePath != "" || c == nil || c.CommentID == "" || len(c.CommentID) > 128 || !utf8.ValidString(c.CommentID) || strings.ContainsRune(c.CommentID, 0) || !validPath(c.Path) || c.Path == "/" || c.StartLine < 1 || c.EndLine < c.StartLine || len(c.SelectedText) > 65540 || !utf8.ValidString(c.SelectedText) || len(c.CommentText) > 8192 || !utf8.ValidString(c.CommentText) || strings.TrimSpace(c.CommentText) == "" {
		return "", nil, errors.New("invalid_comment")
	}
	return c.Path, s.forwardComment, nil
}
