package server

import "time"

func ensureServerWith(socketPath, stateDir, executable string, restart bool, check func(string, time.Time) error, launch func(string, string, time.Time) (string, bool, error), requireOwnedStorage ...bool) (string, bool, error) {
	return ensureServerForBuild(socketPath, stateDir, executable, buildID, restart, check, launch, requireOwnedStorage...)
}

func ensureServerForBuild(socketPath, stateDir, executable, expectedBuild string, restart bool, check func(string, time.Time) error, launch func(string, string, time.Time) (string, bool, error), requireOwnedStorage ...bool) (string, bool, error) {
	return ensureServerWithOptions(socketPath, stateDir, executable, expectedBuild, restart, check, launch,
		ensureOptions{requireOwnedStorage: len(requireOwnedStorage) > 0 && requireOwnedStorage[0]})
}
