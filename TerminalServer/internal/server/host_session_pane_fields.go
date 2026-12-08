package server

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"time"
)

type previewMetadataArguments struct {
	PaneID   string          `json:"paneID"`
	Metadata json.RawMessage `json:"metadata"`
}

type previewSharedMetadata struct {
	DisplayName           string  `json:"displayName"`
	DetectedType          string  `json:"detectedType"`
	ByteCount             *int64  `json:"byteCount"`
	ContentTypeIdentifier *string `json:"contentTypeIdentifier"`
}

type previewLocationArguments struct {
	PaneID            string              `json:"paneID"`
	ExpectedSSHPaneID string              `json:"expectedSSHPaneID"`
	Location          *paneCreateLocation `json:"location"`
}

type diffSourceArguments struct {
	PaneID string          `json:"paneID"`
	Source json.RawMessage `json:"source"`
}

func previewSetMetadata(ctx context.Context, _ *hostServices, tx *sql.Tx, arguments json.RawMessage, now time.Time) (*sessionEffect, error) {
	args := decodeSessionRequest[previewMetadataArguments](bytes.NewReader(arguments))
	if args == nil || args.PaneID == "" {
		return nil, sessionRefusal("invalid_request")
	}
	metadata := decodeSessionRequest[previewSharedMetadata](bytes.NewReader(args.Metadata))
	if metadata == nil || metadata.DisplayName == "" || metadata.DetectedType == "" {
		return nil, sessionRefusal("invalid_preview_metadata")
	}
	pane, fields, err := readPaneContextFields(ctx, tx, args.PaneID, "filePreview", "filePreviewContext")
	if err != nil {
		return nil, err
	}
	return setNestedPayloadField(ctx, tx, pane, fields, "filePreviewContext", "metadata", args.Metadata, now)
}

func previewSetLocation(ctx context.Context, _ *hostServices, tx *sql.Tx, arguments json.RawMessage, now time.Time) (*sessionEffect, error) {
	args := decodeSessionRequest[previewLocationArguments](bytes.NewReader(arguments))
	if args == nil || args.PaneID == "" || args.ExpectedSSHPaneID == "" {
		return nil, sessionRefusal("invalid_request")
	}
	if args.Location == nil || args.Location.SSHPaneID == "" {
		return nil, sessionRefusal("invalid_location")
	}
	pane, fields, err := readPaneContextFields(ctx, tx, args.PaneID, "filePreview", "filePreviewContext")
	if err != nil {
		return nil, err
	}
	var stored struct {
		Remote *struct {
			SourcePaneContentID string `json:"sourcePaneContentID"`
			Path                string `json:"path"`
		} `json:"remote"`
	}
	if json.Unmarshal(fields["location"], &stored) != nil || stored.Remote == nil {
		return nil, sessionRefusal("invalid_location")
	}
	if stored.Remote.SourcePaneContentID != args.ExpectedSSHPaneID {
		return nil, sessionRefusal("stale_context")
	}
	if stored.Remote.Path != args.Location.Path {
		return nil, sessionRefusal("invalid_location")
	}
	location, _, err := previewLocation(ctx, tx, args.Location)
	if err != nil {
		return nil, err
	}
	raw, err := encodeJSON(location)
	if err != nil {
		return nil, sessionRefusal("internal_error")
	}
	return setNestedPayloadField(ctx, tx, pane, fields, "filePreviewContext", "location", raw, now)
}

func diffSetSource(ctx context.Context, _ *hostServices, tx *sql.Tx, arguments json.RawMessage, now time.Time) (*sessionEffect, error) {
	args := decodeSessionRequest[diffSourceArguments](bytes.NewReader(arguments))
	if args == nil || args.PaneID == "" {
		return nil, sessionRefusal("invalid_request")
	}
	if !validCapturedDiffSource(args.Source) {
		return nil, sessionRefusal("invalid_diff_source")
	}
	pane, fields, err := readPaneContextFields(ctx, tx, args.PaneID, "diff", "diffContext")
	if err != nil {
		return nil, err
	}
	return setNestedPayloadField(ctx, tx, pane, fields, "diffContext", "capturedSource", args.Source, now)
}

func readPaneContextFields(ctx context.Context, tx *sql.Tx, paneID, kind, parentKey string) (sessionPaneTab, map[string]json.RawMessage, error) {
	pane, err := readSessionPane(ctx, tx, paneID)
	if err != nil {
		return pane, nil, err
	}
	if pane.Kind != kind {
		return pane, nil, sessionRefusal("invalid_pane_kind")
	}
	var payload, fields map[string]json.RawMessage
	if json.Unmarshal([]byte(pane.Payload), &payload) != nil || payload == nil {
		return pane, nil, sessionRefusal("internal_error")
	}
	if json.Unmarshal(payload[parentKey], &fields) != nil || fields == nil {
		return pane, nil, sessionRefusal("invalid_pane_kind")
	}
	return pane, fields, nil
}

func setNestedPayloadField(ctx context.Context, tx *sql.Tx, pane sessionPaneTab, fields map[string]json.RawMessage, parentKey, key string, raw json.RawMessage, now time.Time) (*sessionEffect, error) {
	if sameJSON(fields[key], raw) {
		return nil, nil
	}
	fields[key] = raw
	parent := json.RawMessage(encodePayloadFields(fields))
	payload, err := setRawPayloadField(pane.Payload, parentKey, parent)
	if err != nil {
		return nil, sessionRefusal("internal_error")
	}
	return writePanePayload(ctx, tx, pane, payload, now)
}
