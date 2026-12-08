package server

import (
	"context"
	"encoding/json"
	"errors"

	"ibudo-remote/sshclient"

	"ibudo-terminal-server/internal/linktarget"
)

// checkSSHLink ports IbudoCore/SSH/SSHLinkCheck.swift. The helper's stat does
// not follow links and its reads refuse them, so a link is resolved first and
// the preview opens at its target: in the same root when the target is inside
// it, otherwise rooted at the target's own folder. It returns the path and root
// to open, or a refusal.
//
// sessionRoot is the root the requests go through: the pane's folder, or "/".
// A path under it is statted, so a plain file keeps its root even when the
// folder is itself reached through a link; its resolve goes out with the stat,
// which makes a link cost one round trip instead of two. Any other path is only
// resolved. The root is resolved alongside, since the helper's answers have
// every link followed.
func checkSSHLink(ctx context.Context, files sshFileRequester, file, root, sessionRoot string) (string, string, error) {
	if root != sessionRoot {
		return followSSHLink(ctx, files, file, root, sessionRoot, false)
	}
	ctx, cancel := context.WithCancel(ctx)
	defer cancel() // a stat that decides leaves the resolves unneeded
	resolution, rootResolution := startSSHResolve(ctx, files, file, sessionRoot), startSSHResolve(ctx, files, root, sessionRoot)
	link, err := statSSHLink(ctx, files, file, root)
	if err != nil || !link {
		return file, root, err
	}
	return decideSSHLink(<-resolution, <-rootResolution, file, root, true)
}

// followSSHLink resolves file and root. isLink: the host already said the path
// is a link, so a failure to resolve it refuses the open instead of letting a
// read that cannot succeed go on.
func followSSHLink(ctx context.Context, files sshFileRequester, file, root, sessionRoot string, isLink bool) (string, string, error) {
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	resolution, rootResolution := startSSHResolve(ctx, files, file, sessionRoot), startSSHResolve(ctx, files, root, sessionRoot)
	return decideSSHLink(<-resolution, <-rootResolution, file, root, isLink)
}

// sshFSRequest returns the response payload, or the helper's error code, or a
// transport error.
func sshFSRequest(ctx context.Context, files sshFileRequester, method, root, path string) (body json.RawMessage, code string, err error) {
	payload, _ := json.Marshal(map[string]string{"method": method, "root": root, "path": path})
	frame, err := files.Request(ctx, sshclient.FilesystemChannel, payload)
	switch {
	case err != nil:
		return nil, "", err
	case frame.MessageKind == "response":
		return frame.Payload, "", nil
	case frame.MessageKind == "error":
		var failure struct {
			Code string `json:"code"`
		}
		if json.Unmarshal(frame.Payload, &failure) != nil || failure.Code == "" {
			failure.Code = "internal_error"
		}
		return nil, failure.Code, nil
	}
	return nil, "", errors.New("invalid filesystem reply")
}

// statSSHLink reports whether the path is a link to resolve. A file ends the
// check (nil, false), as does a stat that cannot be answered: a host that
// cannot answer changes nothing about the open.
func statSSHLink(ctx context.Context, files sshFileRequester, file, root string) (link bool, err error) {
	body, code, failure := sshFSRequest(ctx, files, "fs.stat", root, file)
	switch {
	case failure != nil:
		return false, nil
	case code == "not_found" || code == "not_directory":
		return false, sessionRefusal("link_not_found")
	case code == "invalid_path":
		// A parent folder that is a link leaving the root fails the stat the same way.
		return true, nil
	case code != "":
		return false, nil
	}
	var metadata struct {
		Kind string `json:"kind"`
	}
	if json.Unmarshal(body, &metadata) != nil {
		return false, nil
	}
	switch metadata.Kind {
	case "directory":
		return false, sessionRefusal("link_is_directory")
	case "other":
		return false, sessionRefusal("link_not_regular")
	}
	return metadata.Kind == "symlink", nil
}

type sshResolution struct {
	path, kind string
	code       string // the helper's error code
	err        error  // a transport error
}

func startSSHResolve(ctx context.Context, files sshFileRequester, path, sessionRoot string) <-chan sshResolution {
	result := make(chan sshResolution, 1)
	go func() {
		defer func() {
			if p := recover(); p != nil {
				logHandlerPanic("ssh link resolve", p)
				result <- sshResolution{err: errors.New("resolve panicked")}
			}
		}()
		body, code, err := sshFSRequest(ctx, files, "fs.resolve", sessionRoot, path)
		r := sshResolution{code: code, err: err}
		if err == nil && code == "" {
			var resolved struct{ Path, Kind string }
			if json.Unmarshal(body, &resolved) != nil {
				r.code = "internal_error" // a reply the helper got wrong, not a lost helper
			}
			r.path, r.kind = resolved.Path, resolved.Kind
		}
		result <- r
	}()
	return result
}

// decideSSHLink judges the resolved path against the resolved root, so a root
// reached through a link does not make every target look like it escapes. A
// target inside keeps the root as written.
func decideSSHLink(resolution, rootResolution sshResolution, file, root string, isLink bool) (string, string, error) {
	switch {
	case resolution.err == nil && resolution.code == "":
		switch resolution.kind {
		case "directory":
			return "", "", sessionRefusal("link_is_directory")
		case "file":
			resolvedRoot := root
			if rootResolution.err == nil && rootResolution.code == "" {
				resolvedRoot = rootResolution.path
			}
			if target, folder, escaped := linktarget.Escaped(resolution.path, resolvedRoot); escaped {
				return target, folder, nil
			}
			return rebasedLinkPath(resolution.path, resolvedRoot, root), root, nil
		}
		return "", "", sessionRefusal("link_not_regular")
	case resolution.code == "not_found" || resolution.code == "not_directory":
		return "", "", sessionRefusal("link_not_found")
	case resolution.code == "invalid_path":
		return "", "", sessionRefusal("link_loop")
	case !isLink:
		// Not known to be a link: a host that cannot answer changes nothing about the open.
		return file, root, nil
	case resolution.err != nil:
		return "", "", sessionRefusal("helper_unavailable")
	}
	// A helper too old to resolve, or one that refused.
	return "", "", sessionRefusal("link_unresolvable")
}

// rebasedLinkPath expresses a path under the resolved root in terms of the root as written.
func rebasedLinkPath(path, resolvedRoot, root string) string {
	if resolvedRoot == "/" {
		if root == "/" {
			return path
		}
		return root + path
	}
	relative := path[len(resolvedRoot):]
	switch {
	case root != "/":
		return root + relative
	case relative == "":
		return "/"
	}
	return relative
}
