# Local terminal server protocol

Private Unix socket, newline-delimited JSON. Byte payloads (`data`) use base64.
Each viewer connection attaches to one terminal. A dropped connection only
detaches the viewer; it does not terminate the shell.

- `attach`: `backend: "ghostty"`, stable `terminalID`, `cols`, `rows` (missing sizes
  default to 100×30; larger ones are clamped to 4096×2048), optional
  `cwd`, `environment` string dictionary, and `appearance`. A new ID creates a
  PTY; an existing ID reattaches the same PTY. Startup cwd/environment
  apply only on creation, as does optional `scrollbackLimit`: Ghostty's
  `scrollback-limit` in bytes for the headless emulator, defaulting to Ghostty's
  10,000,000. Appearance defaults refresh before each attachment
  snapshot, preserving application cursor overrides. Supplying environment launches its `SHELL`
  as a login shell with that complete environment, preserving shell-integration variables,
  except that a supplied `IBUDO_APP_BOOT_ID` is replaced with the server ID.
  The server records created IDs in `terminals.json` in its state directory
  until they are terminated, adding `exitCode` once a shell exits. A
  replacement server treats every recorded ID without an exit code as lost:
  attaching one returns `lost` (with `terminalID`) and spawns nothing, unless
  the request sets `recreate: true`, which starts a fresh shell under that ID.
  Attaching a recorded exited ID returns `exited` with its `exitCode` and spawns
  nothing. Terminating a lost or exited ID forgets it.
- `input`: base64 `data`, delivered to the attached PTY.
- `resize`: `cols`, `rows`, scoped to the attached terminal.
- `snapshot`: canonical screen, scrollback, modes, cwd, title and current cursor shape/blink reconstruction.
- `status`: current identity, dimensions, process state, and `busy` (foreground
  process group differs from shell group). This is an observation, not a lock
  against a job starting after the response.
- `configure`: `appearance` with `colors` (foreground/background/cursor-color
  RGB hex), `palette` (string indices to RGB hex), `cursorStyle` and `cursorBlink`.
- `terminate`: attached terminal, or an unattached control connection with an
  existing `terminalID`. The latter never creates a terminal and returns
  `terminated` when termination was requested, or `missing`. Either way the ID
  is closed: it leaves `list` and the ledger, and a later attach returns an
  error instead of creating a closed pane. The app sends `terminate` both when
  it closes a pane and to acknowledge `exited`.
  The control client
  closes after receiving its acknowledgement. `terminated` does not assert that
  wait/reaping has completed: the shell's and the foreground job's process groups
  get SIGHUP, as when a terminal window closes, then SIGKILL two seconds later.
- `detach`: close the viewer connection.
- `list`: no attachment required; returns `terminals`, an array of status objects.
- `hello`: no attachment required; returns `protocolVersion` (2), `serverPID`, and
  `serverID`, random per server process. `--ensure` prints the ID of the server it
  found or started.

Events `snapshot`, `output`, `status`, and `exited` include `terminalID`, `backend`,
`pid`, `serverPID`, `sequence`, `cols`, `rows`, `busy`, and `exited`. An `exited`
event includes `exitCode` (negative signal number for signal exit, e.g. -9 for SIGKILL). An exited ID remains a
tombstone, in memory and in the ledger, until it is terminated, so restoration
cannot accidentally launch a replacement.
Errors use `type: "error"` and `message`.

Omitting terminalID retains legacy backend-as-ID behavior. The tmux comparison
backend remains a single legacy `tmux` terminal; named terminals use Ghostty.
