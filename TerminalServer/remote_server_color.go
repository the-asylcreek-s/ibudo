package main

import (
	"encoding/hex"
	"strings"
)

var remoteServerPalette = [...]string{
	"#3B82F6", "#EA580C", "#A855F7", "#0D9488",
	"#DB2777", "#65A30D", "#B8860B", "#EF4444",
}

func validRemoteServerColor(color string) bool {
	if len(color) != 7 || color[0] != '#' {
		return false
	}
	_, err := hex.DecodeString(color[1:])
	return err == nil
}

// Call with the registry lock held. After all defaults are in use, reuse the least-used one.
func (r *remoteServers) nextColor() string {
	used := make(map[string]int, len(remoteServerPalette))
	for _, entry := range r.entries {
		used[entry.row.Color]++
	}
	next := remoteServerPalette[0]
	for _, color := range remoteServerPalette[1:] {
		if used[color] < used[next] {
			next = color
		}
	}
	return next
}

func (r *remoteServers) setColor(id, color string) string {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.unavailable || r.ctx.Err() != nil {
		return "registry_unavailable"
	}
	for _, entry := range r.entries {
		if entry.row.ID == strings.ToUpper(id) {
			if entry.row.Color == color {
				return ""
			}
			if err := r.saveColor(entry, color); err != nil {
				return "registry_unavailable"
			}
			r.invalidate()
			return ""
		}
	}
	return "registry_unavailable"
}

// Call with the registry lock held. Publish the preference only after it is durable.
func (r *remoteServers) saveColor(entry *remoteServerEntry, color string) error {
	rows := r.savedRows("")
	for i := range rows {
		if rows[i].ID == entry.row.ID {
			rows[i].Color = color
			break
		}
	}
	if err := saveRemoteServers(r.path, rows); err != nil {
		return err
	}
	entry.row.Color = color
	return nil
}
