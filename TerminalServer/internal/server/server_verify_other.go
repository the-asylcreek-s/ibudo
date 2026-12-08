//go:build !darwin

package server

import "errors"

func verifyBundleSignature(string, string) error {
	return errors.New("code signature checks are only available on macOS")
}
