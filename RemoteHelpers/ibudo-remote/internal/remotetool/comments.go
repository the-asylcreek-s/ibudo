package remotetool

import (
	"errors"
	"strings"
	"unicode/utf8"
)

// SetCommentForwarder is configured before accepting ingress connections.
func (s *Service) SetCommentForwarder(forward func(Request) (any, error)) { s.forwardComment = forward }

func (s *Service) SetOpenForwarder(forward func(Request) (any, error)) { s.forwardOpen = forward }

func (s *Service) forwardEditorRequest(r Request) (any, error) {
	s.mu.Lock()
	s.expire()
	e := s.entries[r.RegistrationID]
	if !s.configured || !validAddress(r.Address) || r.Address.SessionAddress != s.address || r.Address.ToolKind != "nvim" || e == nil || e.registration.Address != r.Address || e.registration.CapabilityID != r.CapabilityID || e.registration.RegistrationGeneration != r.RegistrationGeneration || r.Sequence != e.sequence+1 {
		s.mu.Unlock()
		return nil, errors.New("stale_tool_identity")
	}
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
	e.sequence = r.Sequence
	e.expires = s.now().Add(Lifetime)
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
