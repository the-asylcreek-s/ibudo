module ibudo-terminal-server

go 1.26.0

toolchain go1.26.5

require github.com/creack/pty v1.1.24

require ibudo-remote v0.0.0

require (
	github.com/coder/websocket v1.8.17
	github.com/mattn/go-sqlite3 v1.14.32
	github.com/rivo/uniseg v0.4.7
	golang.org/x/net v0.61.0
	golang.org/x/text v0.43.0 // indirect
)

replace ibudo-remote => ../RemoteHelpers/ibudo-remote
