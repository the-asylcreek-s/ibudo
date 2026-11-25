package main

import "strings"

const remoteServerNameLimit = 255

func (r *remoteServers) rename(id, name string) string {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.unavailable || r.ctx.Err() != nil {
		return "registry_unavailable"
	}
	id = strings.ToUpper(id)
	for _, entry := range r.entries {
		if entry.row.ID != id {
			continue
		}
		if entry.row.DisplayName == name {
			return ""
		}
		rows := r.savedRows("")
		for i := range rows {
			if rows[i].ID == id {
				rows[i].DisplayName = name
				break
			}
		}
		if err := saveRemoteServers(r.path, rows); err != nil {
			return "registry_unavailable"
		}
		entry.row.DisplayName = name
		r.invalidate()
		return ""
	}
	return "registry_unavailable"
}
