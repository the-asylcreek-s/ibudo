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
