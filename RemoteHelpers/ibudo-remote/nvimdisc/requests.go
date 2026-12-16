package nvimdisc

import (
	"errors"

	"ibudo-remote/internal/remotetool"
)

const (
	commentMethod = "ibudo.comment"
	openMethod    = "ibudo.open_in_ibudo"
)

// onRequest answers the editor's own rpcrequests on its ibudo_channel. It runs off the reader
// goroutine. Nothing the editor sends is trusted: remotetool checks identity and paths, and the
// error text is the code Neovim's caller sees.
func (e *editor) onRequest(method string, args []any) (any, error) {
	id := e.regID.Load()
	if id == nil {
		return nil, errors.New("not_attached")
	}
	var request remotetool.Request
	switch method {
	case commentMethod:
		comment, ok := commentFrom(args)
		if !ok {
			return nil, errors.New("invalid_comment")
		}
		request = remotetool.Request{Method: remotetool.CommentMethod, Comment: &comment}
	case openMethod:
		path, ok := pathFrom(args)
		if !ok {
			return nil, errors.New("invalid_remote_path")
		}
		request = remotetool.Request{Method: remotetool.OpenInIbudoMethod, AbsoluteRemotePath: path}
	default:
		return nil, errors.New("unsupported_method")
	}
	if _, err := e.d.s.EditorRequest(*id, request); err != nil {
		return nil, err
	}
	return map[string]any{"status": "ok"}, nil
}

func pathFrom(args []any) (string, bool) {
	if len(args) != 1 {
		return "", false
	}
	path, ok := args[0].(string)
	return path, ok
}

func commentFrom(args []any) (remotetool.Comment, bool) {
	if len(args) != 1 {
		return remotetool.Comment{}, false
	}
	fields, ok := args[0].(map[string]any)
	if !ok {
		return remotetool.Comment{}, false
	}
	id, ok1 := fields["comment_id"].(string)
	path, ok2 := fields["path"].(string)
	source, ok3 := fields["selected_text"].(string)
	text, ok4 := fields["comment_text"].(string)
	start, ok5 := fields["start_line"].(int64)
	end, ok6 := fields["end_line"].(int64)
	const maxLine = 1 << 31
	if !(ok1 && ok2 && ok3 && ok4 && ok5 && ok6) || start < 0 || start > maxLine || end < 0 || end > maxLine {
		return remotetool.Comment{}, false
	}
	return remotetool.Comment{CommentID: id, Path: path, StartLine: int(start), EndLine: int(end), SelectedText: source, CommentText: text}, true
}
