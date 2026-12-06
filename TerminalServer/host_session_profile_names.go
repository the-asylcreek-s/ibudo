package main

import (
	"cmp"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"strings"
	"time"
)

func (h *hostServices) updateProfilePaneNames(ctx context.Context, profileID string) string {
	_, code := h.writeSession(ctx, false, func(tx *sql.Tx, now time.Time) (*sessionEffect, error) {
		// Another profile update may have committed before we took sessionMu.
		var name string
		err := tx.QueryRowContext(ctx, "SELECT display_name FROM ssh_profiles WHERE id = ?", profileID).Scan(&name)
		if errors.Is(err, sql.ErrNoRows) {
			return nil, nil
		}
		if err != nil {
			return nil, err
		}
		panes, err := sessionRows(ctx, tx, `SELECT id, workspace_tab_id, position, kind, payload, updated_at
			FROM session_pane_tabs WHERE kind IN ('sshTerminal', 'filePreview') ORDER BY id`,
			func(p *sessionPaneTab) []any {
				return []any{&p.ID, &p.WorkspaceTabID, &p.Position, &p.Kind, &p.Payload, &p.UpdatedAt}
			})
		if err != nil {
			return nil, err
		}
		effect := &sessionEffect{}
		label := cmp.Or(name, "SSH")
		var sourceName *string
		if name != "" {
			sourceName = &name
		}
		for _, pane := range panes {
			var payload string
			if pane.Kind == "sshTerminal" {
				payload, err = renameProfilePaneField(pane.Payload, profileID, []string{"sshTerminalContext"}, "resolvedDisplayLabel", &label)
			} else {
				payload, err = renameProfilePaneField(pane.Payload, profileID, []string{"filePreviewContext", "location", "remote"}, "sourceName", sourceName)
			}
			if err != nil {
				return nil, err
			}
			change, err := writePanePayload(ctx, tx, pane, payload, now)
			if err != nil {
				return nil, err
			}
			if change != nil {
				effect.upserts.PaneTabs = append(effect.upserts.PaneTabs, change.upserts.PaneTabs...)
			}
		}
		return effect, nil
	})
	return code
}

func renameProfilePaneField(payload, profileID string, parents []string, key string, value *string) (string, error) {
	var fields map[string]json.RawMessage
	if json.Unmarshal([]byte(payload), &fields) != nil || fields == nil {
		return payload, nil
	}
	if len(parents) != 0 {
		before := string(fields[parents[0]])
		after, err := renameProfilePaneField(before, profileID, parents[1:], key, value)
		if err != nil || before == after {
			return payload, err
		}
		return setRawPayloadField(payload, parents[0], json.RawMessage(after))
	}
	var identity sshLaunchIdentity
	if json.Unmarshal(fields["launchIdentity"], &identity) != nil ||
		identity.Kind != "profile" || !strings.EqualFold(identity.ProfileID, profileID) {
		return payload, nil
	}
	var current string
	if value == nil && fields[key] == nil ||
		value != nil && json.Unmarshal(fields[key], &current) == nil && current == *value {
		return payload, nil
	}
	return setPayloadField(payload, key, value)
}
