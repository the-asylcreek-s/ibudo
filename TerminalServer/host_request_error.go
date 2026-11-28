package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"strconv"
	"strings"
)

// requestError explains an invalid_request by field name only. Field values may
// hold secrets or user data and never appear in the detail. Error() stays the
// wire code so existing code switches and exchange receipts are unchanged.
type requestError struct{ detail string }

func (e *requestError) Error() string { return "invalid_request" }

func fieldProblem(field, problem string) error {
	return &requestError{fmt.Sprintf("field %q %s", field, problem)}
}

// uuidFieldProblem returns nil for a valid UUID.
func uuidFieldProblem(field, value string) error {
	if value == "" {
		return fieldProblem(field, "is required")
	}
	if !sshUUID(value) {
		return fieldProblem(field, "must be a UUID")
	}
	return nil
}

var terminalIDProblem = fieldProblem("terminalID", "must be a non-empty terminal ID")

func decodeRequestProblem(err error) error {
	if name, ok := strings.CutPrefix(err.Error(), "json: unknown field "); ok {
		if name, unquoteErr := strconv.Unquote(name); unquoteErr == nil && len(name) <= 64 {
			return fieldProblem(name, "is not allowed")
		}
		return &requestError{"the request has an unknown field"}
	}
	var typeErr *json.UnmarshalTypeError
	if errors.As(err, &typeErr) {
		if typeErr.Field == "" {
			return &requestError{"the request must be a JSON object"}
		}
		return fieldProblem(typeErr.Field, "has the wrong type")
	}
	return &requestError{"the request is not valid JSON"}
}

func requestErrorDetail(err error) string {
	var problem *requestError
	if errors.As(err, &problem) {
		return problem.detail
	}
	return ""
}

func invalidRequestMessage(prefix, code, detail string) string {
	if code == "invalid_request" && detail != "" {
		return prefix + code + ": " + detail
	}
	return prefix + code
}

// Staged exchange problems. Only the inner method name the caller sent is
// echoed; payload bytes, digests and IDs never are.
var (
	exchangeDigestProblem  = fieldProblem("digest", "must be a 64-character SHA-256 hex digest")
	exchangeDigestMismatch = fieldProblem("digest", "does not match the staged payload")
	exchangeIncomplete     = &requestError{"the staged payload is shorter than its declared size"}
	exchangeNotStaging     = &requestError{"append requires an exchange that is still staging"}
	exchangeRunning        = &requestError{"a running exchange cannot be released"}
)

func exchangeMethodProblem(method, hint string) error {
	if method == "" {
		return fieldProblem("method", "is required")
	}
	if len(method) > 64 {
		return fieldProblem("method", "is not allowed in this exchange")
	}
	return &requestError{fmt.Sprintf("method %q is not allowed in this exchange; %s", method, hint)}
}

func exchangeBeginOnlyFields(method string, hasSize bool, digest string) error {
	for _, field := range []struct {
		name    string
		present bool
	}{{"method", method != ""}, {"size", hasSize}, {"digest", digest != ""}} {
		if field.present {
			return fieldProblem(field.name, "is only allowed on begin")
		}
	}
	return nil
}

func exchangeUnexpectedChunk(operation string, offset int64, dataLength int) error {
	if offset != 0 {
		return fieldProblem("offset", "is not allowed on "+operation)
	}
	if dataLength != 0 {
		return fieldProblem("data", "is not allowed on "+operation)
	}
	return nil
}

func exchangeChunkProblem(dataLength, chunkLimit int, remaining int64) error {
	switch {
	case dataLength == 0:
		return fieldProblem("data", "is required")
	case dataLength > chunkLimit:
		return fieldProblem("data", fmt.Sprintf("exceeds the %d-byte chunk limit", chunkLimit))
	case int64(dataLength) > remaining:
		return fieldProblem("data", "extends past the declared size")
	}
	return nil
}

func exchangePageProblem(dataLength int, state, failure string, offset, size int64) error {
	switch {
	case dataLength != 0:
		return fieldProblem("data", "is not allowed on page")
	case state != "completed":
		return &requestError{"page requires a completed exchange"}
	case failure != "":
		return &requestError{"the exchange failed; read its error with status"}
	case offset < 0 || offset > size:
		return fieldProblem("offset", "is outside the result")
	}
	return nil
}
