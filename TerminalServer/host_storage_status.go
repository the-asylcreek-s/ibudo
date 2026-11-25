package main

import (
	"context"
	"database/sql"
	"encoding/json"
	"time"
)

// Viewer caches remain in the host file for the one-time import. Their current
// counts come from the viewer database.
var hostStatusTables = [...]string{
	"schema_migrations", "storage_recovery_events", "session_windows", "session_workspaces",
	"session_workspace_tabs", "session_pane_tabs", "session_layout_snapshots", "snippets",
	"activity_events", "notification_records", "recent_locations", "git_repo_cache",
	"ssh_profiles", "ssh_profile_identity_files", "ssh_profile_tags", "ssh_profile_credential_links",
	"ssh_profile_set_env", "ssh_profile_provenance_spans", "ssh_credentials", "ssh_credential_pending_deletions",
}

type hostStorageStatus struct {
	DatabaseGeneration       string         `json:"databaseGeneration"`
	Recovered                bool           `json:"recovered"`
	SchemaVersion            int            `json:"schemaVersion"`
	AppliedMigrationVersions []int          `json:"appliedMigrationVersions"`
	TableCount               int            `json:"tableCount"`
	RowCounts                map[string]int `json:"rowCounts,omitempty"`
}

func (h *hostServices) storageStatus(ctx context.Context, payload json.RawMessage) (hostStorageStatus, string) {
	var req struct {
		IncludeRowCounts bool `json:"includeRowCounts"`
	}
	var status hostStorageStatus
	if decodeSSHRequest(payload, &req) != nil {
		return status, "invalid_request"
	}
	h.retryStorage(ctx)
	s := h.storage
	ctx, cancel := context.WithTimeout(ctx, 3*time.Second)
	defer cancel()
	err := s.withDatabase(ctx, func(db *sql.DB) error {
		status.DatabaseGeneration = s.generation
		status.Recovered = s.recovered
		versions, err := db.QueryContext(ctx, "SELECT version FROM schema_migrations ORDER BY version LIMIT ?", hostStorageSchemaVersion)
		if err != nil {
			return err
		}
		for versions.Next() {
			var version int
			if err := versions.Scan(&version); err != nil {
				versions.Close()
				return err
			}
			status.AppliedMigrationVersions = append(status.AppliedMigrationVersions, version)
			status.SchemaVersion = version
		}
		err = versions.Err()
		versions.Close()
		if err != nil {
			return err
		}

		if req.IncludeRowCounts {
			status.RowCounts = make(map[string]int, len(hostStatusTables))
		}
		for _, table := range hostStatusTables {
			var exists bool
			err := db.QueryRowContext(ctx, "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type='table' AND name=?)", table).Scan(&exists)
			if err != nil {
				return err
			}
			if !exists {
				continue
			}
			status.TableCount++
			if req.IncludeRowCounts {
				var count int
				if err := db.QueryRowContext(ctx, "SELECT COUNT(*) FROM "+table).Scan(&count); err != nil {
					return err
				}
				status.RowCounts[table] = count
			}
		}
		return nil
	})
	return status, activityErrorCode(err)
}

// The serving process holds owner.lock for its lifetime. Serialize attempts
// within that process and keep returning the last failure while one is running.
func (h *hostServices) retryStorage(ctx context.Context) {
	storage := h.storage
	if storage == nil || storage.startupFailure() == nil || ctx.Err() != nil || !h.storageRetry.TryLock() {
		return
	}
	defer h.storageRetry.Unlock()
	if storage.startupFailure() == nil {
		return
	}
	opened := openHostStorage(storage.databasePath)
	if opened.startupError != nil {
		storage.publishStartup(opened)
		return
	}
	a := h.activity
	a.mu.Lock()
	if err := a.repairStorage(ctx, opened); err != nil {
		a.recordFailure(err)
		opened.startupError = errStorageUnavailable
	}
	// Publish under the activity lock so events queued during startup are
	// flushed before the next producer can write.
	storage.publishStartup(opened)
	a.mu.Unlock()
	if opened.startupError == nil {
		h.recoverGitHubMutationsAtStartup()
		h.invalidate()
	}
}
