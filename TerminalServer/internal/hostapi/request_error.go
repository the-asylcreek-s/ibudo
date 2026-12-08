package hostapi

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

func FieldProblem(field, problem string) error {
	return &requestError{fmt.Sprintf("field %q %s", field, problem)}
}

// UUIDFieldProblem returns nil for a valid UUID.
func UUIDFieldProblem(field, value string) error {
	if value == "" {
		return FieldProblem(field, "is required")
	}
	if !ValidUUID(value) {
		return FieldProblem(field, "must be a UUID")
	}
	return nil
}

var TerminalIDProblem = FieldProblem("terminalID", "must be a non-empty terminal ID")

func decodeRequestProblem(err error) error {
	if name, ok := strings.CutPrefix(err.Error(), "json: unknown field "); ok {
		if name, unquoteErr := strconv.Unquote(name); unquoteErr == nil && len(name) <= 64 {
			return FieldProblem(name, "is not allowed")
		}
		return &requestError{"the request has an unknown field"}
	}
	var typeErr *json.UnmarshalTypeError
	if errors.As(err, &typeErr) {
		if typeErr.Field == "" {
			return &requestError{"the request must be a JSON object"}
		}
		return FieldProblem(typeErr.Field, "has the wrong type")
	}
	return &requestError{"the request is not valid JSON"}
}

func RequestErrorDetail(err error) string {
	var problem *requestError
	if errors.As(err, &problem) {
		return problem.detail
	}
	return ""
}

func InvalidRequestMessage(prefix, code, detail string) string {
	if code == "invalid_request" && detail != "" {
		return prefix + code + ": " + detail
	}
	return prefix + code
}

// Staged exchange problems. Only the inner method name the caller sent is
// echoed; payload bytes, digests and IDs never are.
var (
	ExchangeDigestProblem  = FieldProblem("digest", "must be a 64-character SHA-256 hex digest")
	ExchangeDigestMismatch = FieldProblem("digest", "does not match the staged payload")
	ExchangeIncomplete     = &requestError{"the staged payload is shorter than its declared size"}
	ExchangeNotStaging     = &requestError{"append requires an exchange that is still staging"}
	ExchangeRunning        = &requestError{"a running exchange cannot be released"}
)

func ExchangeMethodProblem(method, hint string) error {
	if method == "" {
		return FieldProblem("method", "is required")
	}
	if len(method) > 64 {
		return FieldProblem("method", "is not allowed in this exchange")
	}
	return &requestError{fmt.Sprintf("method %q is not allowed in this exchange; %s", method, hint)}
}

func ExchangeBeginOnlyFields(method string, hasSize bool, digest string) error {
	for _, field := range []struct {
		name    string
		present bool
	}{{"method", method != ""}, {"size", hasSize}, {"digest", digest != ""}} {
		if field.present {
			return FieldProblem(field.name, "is only allowed on begin")
		}
	}
	return nil
}

func ExchangeUnexpectedChunk(operation string, offset int64, dataLength int) error {
	if offset != 0 {
		return FieldProblem("offset", "is not allowed on "+operation)
	}
	if dataLength != 0 {
		return FieldProblem("data", "is not allowed on "+operation)
	}
	return nil
}

func ExchangeChunkProblem(dataLength, chunkLimit int, remaining int64) error {
	switch {
	case dataLength == 0:
		return FieldProblem("data", "is required")
	case dataLength > chunkLimit:
		return FieldProblem("data", fmt.Sprintf("exceeds the %d-byte chunk limit", chunkLimit))
	case int64(dataLength) > remaining:
		return FieldProblem("data", "extends past the declared size")
	}
	return nil
}

func ExchangePageProblem(dataLength int, state, failure string, offset, size int64) error {
	switch {
	case dataLength != 0:
		return FieldProblem("data", "is not allowed on page")
	case state != "completed":
		return &requestError{"page requires a completed exchange"}
	case failure != "":
		return &requestError{"the exchange failed; read its error with status"}
	case offset < 0 || offset > size:
		return FieldProblem("offset", "is outside the result")
	}
	return nil
}
