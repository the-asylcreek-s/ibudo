package server

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"net/url"
	"strconv"
	"strings"
	"time"
	"unicode"

	"ibudo-terminal-server/internal/activity"
)

// A browser pane's shared row holds the pane and its profile, plus the page it
// was last pointed at (currentURL). Each Mac keeps its own live page, title and
// history, so the server never stores them.

const (
	// SessionBrowserPaneContextPayloadV1.maximumURLLength. Room for signed and login links, within
	// the 64 KB a session command may take.
	browserURLMaximumBytes  = 32 * 1024
	browserProfileMaximum   = 128
	browserDefaultProfileID = "default"
)

type paneCreateBrowser struct {
	URL       string  `json:"url"`
	ProfileID *string `json:"profileID"`
	SSHPaneID string  `json:"sshPaneID"`
}

// check validates a browser pane.create. A nil receiver is an empty pane in the
// default profile.
func (b *paneCreateBrowser) check() error {
	if b == nil {
		return nil
	}
	if b.URL != "" && !validBrowserURL(b.URL) {
		return sessionRefusal("invalid_url")
	}
	if b.ProfileID != nil {
		if profile := strings.TrimSpace(*b.ProfileID); profile == "" || len(profile) > browserProfileMaximum {
			return sessionRefusal("invalid_profile")
		}
	}
	return nil
}

// browserPaneContext is the browserContext of a new browser pane. check passed.
func browserPaneContext(b *paneCreateBrowser) map[string]any {
	paneContext := map[string]any{"profileID": browserDefaultProfileID}
	if b == nil {
		return paneContext
	}
	if b.URL != "" {
		paneContext["currentURL"] = b.URL
	}
	if b.ProfileID != nil {
		paneContext["profileID"] = strings.TrimSpace(*b.ProfileID)
	}
	return paneContext
}

// browserSSHIdentity is the launch identity of sshPaneID, which must be an
// sshTerminal pane in the same workspace as tabID. The browser pane keeps it to
// name its host after the SSH pane closes.
func browserSSHIdentity(ctx context.Context, tx *sql.Tx, tabID, sshPaneID string) (json.RawMessage, error) {
	var payload string
	err := tx.QueryRowContext(ctx, `
		SELECT p.payload
		FROM session_pane_tabs p
		JOIN session_workspace_tabs pt ON pt.id = p.workspace_tab_id
		JOIN session_workspace_tabs target ON target.id = ?
		WHERE p.id = ? AND p.kind = 'sshTerminal' AND pt.workspace_id = target.workspace_id`,
		tabID, sshPaneID).Scan(&payload)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return nil, err
	}
	identity := sshPaneLaunchIdentity(payload)
	if identity == nil {
		return nil, sessionRefusal("invalid_request")
	}
	return identity, nil
}

// validBrowserURL accepts an absolute http or https URL with a host, no
// whitespace or control characters and a port in range.
func validBrowserURL(raw string) bool {
	if raw == "" || len(raw) > browserURLMaximumBytes ||
		strings.IndexFunc(raw, func(r rune) bool { return unicode.IsSpace(r) || unicode.IsControl(r) }) >= 0 {
		return false
	}
	u, err := url.Parse(raw)
	if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Hostname() == "" ||
		strings.HasSuffix(u.Host, ":") {
		return false
	}
	if port := u.Port(); port != "" {
		n, err := strconv.Atoi(port)
		return err == nil && n >= 1 && n <= 65535
	}
	return true
}

type browserSetURLArguments struct {
	PaneID string `json:"paneID"`
	URL    string `json:"url"`
}

func browserSetURL(ctx context.Context, _ *hostServices, tx *sql.Tx, arguments json.RawMessage, now time.Time) (*sessionEffect, error) {
	args := decodeSessionRequest[browserSetURLArguments](bytes.NewReader(arguments))
	if args == nil || args.PaneID == "" {
		return nil, sessionRefusal("invalid_request")
	}
	pane, err := readSessionPane(ctx, tx, args.PaneID)
	if err != nil {
		return nil, err
	}
	if pane.Kind != "browser" {
		return nil, sessionRefusal("not_a_browser_pane")
	}
	if !validBrowserURL(args.URL) {
		return nil, sessionRefusal("invalid_url")
	}
	payload, changed, err := setBrowserCurrentURL(pane.Payload, args.URL)
	if err != nil {
		return nil, sessionRefusal("internal_error")
	}
	if !changed {
		return nil, nil
	}
	pane.Payload, pane.UpdatedAt = payload, activity.Timestamp(now)
	if _, err := tx.ExecContext(ctx, "UPDATE session_pane_tabs SET payload = ?, updated_at = ? WHERE id = ?",
		pane.Payload, pane.UpdatedAt, pane.ID); err != nil {
		return nil, err
	}
	return &sessionEffect{upserts: sessionSnapshot{PaneTabs: []sessionPaneTab{pane}}}, nil
}

// browserPayloadFields splits a browser pane's payload, keeping each value's bytes.
func browserPayloadFields(payload string) (fields, browser map[string]json.RawMessage, err error) {
	if json.Unmarshal([]byte(payload), &fields) != nil || fields == nil ||
		json.Unmarshal(fields["browserContext"], &browser) != nil || browser == nil {
		return nil, nil, errPanePayloadNotObject
	}
	return fields, browser, nil
}

func encodeBrowserPayload(fields, browser map[string]json.RawMessage) (string, error) {
	var err error
	if fields["browserContext"], err = encodeJSON(browser); err != nil {
		return "", err
	}
	out, err := encodeJSON(fields)
	return string(out), err
}

// setBrowserCurrentURL sets browserContext.currentURL and clears the
// droppedCurrentURL flag, keeping every other value's bytes. changed is false
// when the stored URL already decodes to target: Swift escapes "/" and Go does not.
func setBrowserCurrentURL(payload, target string) (updated string, changed bool, err error) {
	fields, browser, err := browserPayloadFields(payload)
	if err != nil {
		return "", false, err
	}
	var stored string
	var dropped bool
	// Swift writes the flag as false on every row, so only a true one counts.
	_ = json.Unmarshal(browser["droppedCurrentURL"], &dropped)
	if !dropped && json.Unmarshal(browser["currentURL"], &stored) == nil && stored == target {
		return payload, false, nil
	}
	encoded, err := encodeJSON(target)
	if err != nil {
		return "", false, err
	}
	browser["currentURL"] = encoded
	delete(browser, "droppedCurrentURL")
	updated, err = encodeBrowserPayload(fields, browser)
	return updated, true, err
}
