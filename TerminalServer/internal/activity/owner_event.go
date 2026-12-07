package activity

import (
	"crypto/sha256"
	"encoding/hex"
	"strings"
)

func OwnerEventID(kind string, parts ...string) string {
	sum := sha256.Sum256([]byte(strings.Join(parts, "\x00")))
	return kind + "/" + hex.EncodeToString(sum[:])
}

func OwnerEvent(id, operationID, category, kind, status string, metadata map[string]any) Event {
	severity := "info"
	if status == "failed" || status == "blocked" {
		severity = "warning"
	}
	if operationID == "" {
		operationID = id
	}
	if !activityCode.MatchString(operationID) {
		operationID = OwnerEventID("operation", operationID)
	}
	return Event{ID: id, OperationID: operationID, Category: category, EventType: kind, Severity: severity, Status: status, Metadata: metadata}
}
