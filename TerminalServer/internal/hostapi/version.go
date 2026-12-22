package hostapi

// ServerVersion is the server's release version, separate from the app's. Raise it when anything
// in the server bundle changes after a release; scripts/check-server-version.sh enforces it. It is
// kept in the sources, not taken from git, because a commit alone must not change the server's
// code hash: a new hash makes the app ask for a server restart.
const ServerVersion = "0.1.0"
