//go:build !linux && !darwin

package toolpath

import "errors"

func processExecutable(int) (string, error) {
	return "", errors.New("toolpath: process executable unsupported on this OS")
}
