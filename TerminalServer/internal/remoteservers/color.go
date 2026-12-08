package remoteservers

import (
	"encoding/hex"
	"strings"
)

var Palette = [...]string{
	"#3B82F6", "#EA580C", "#A855F7", "#0D9488",
	"#DB2777", "#65A30D", "#B8860B", "#EF4444",
}

func ValidColor(color string) bool {
	if len(color) != 7 || color[0] != '#' {
		return false
	}
	_, err := hex.DecodeString(color[1:])
	return err == nil
}

// Call with the registry lock held. After all defaults are in use, reuse the least-used one.
func (r *Registry) nextColor() string {
	used := make(map[string]int, len(Palette))
	for _, entry := range r.entries {
		used[entry.row.Color]++
	}
	next := Palette[0]
	for _, color := range Palette[1:] {
		if used[color] < used[next] {
			next = color
		}
	}
	return next
}

func (r *Registry) SetColor(id, color string) string {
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
func (r *Registry) saveColor(entry *remoteServerEntry, color string) error {
	rows := r.savedRows("")
	for i := range rows {
		if rows[i].ID == entry.row.ID {
			rows[i].Color = color
			break
		}
	}
	if err := Save(r.path, rows); err != nil {
		return err
	}
	entry.row.Color = color
	return nil
}
