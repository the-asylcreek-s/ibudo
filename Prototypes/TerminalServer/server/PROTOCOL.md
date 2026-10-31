# Local terminal server protocol

Private Unix socket, newline-delimited JSON. Byte payloads (`data`) use base64.
Each viewer connection attaches to one terminal. A dropped connection only
detaches the viewer; it does not terminate the shell.

- `attach`: `backend: "ghostty"`, stable `terminalID`, `cols`, `rows`, optional
  `cwd`, `environment` string dictionary, and `appearance`. A new ID creates a
  PTY; an existing ID reattaches the same PTY. Startup cwd/environment
  apply only on creation. Appearance defaults refresh before each attachment
  snapshot, preserving application cursor overrides. Supplying environment launches interactive `/bin/zsh`
  with that complete environment, preserving shell-integration variables.
  The server records created IDs in `terminals.json` in its state directory
  until they are terminated. A replacement server treats every recorded ID as
  lost: attaching one returns `lost` (with `terminalID`) and spawns nothing,
  unless the request sets `recreate: true`, which starts a fresh shell under
  that ID. Terminating a lost ID forgets it.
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
  `terminated` when termination was requested, or `missing`. Missing IDs are
  reserved as cancelled so a delayed first attach cannot create a closed pane.
  The control client
  closes after receiving its acknowledgement. `terminated` does not assert that
  wait/reaping has completed.
- `detach`: close the viewer connection.
- `list`: no attachment required; returns `terminals`, an array of status objects.

Events `snapshot`, `output`, `status`, and `exited` include `terminalID`, `backend`,
`pid`, `serverPID`, `sequence`, `cols`, `rows`, `busy`, and `exited`. An `exited`
event includes `exitCode` (negative signal number for signal exit, e.g. -9 for SIGKILL). Exited IDs remain tombstones
until server shutdown, so restoration cannot accidentally launch a replacement.
Errors use `type: "error"` and `message`.

Omitting terminalID retains legacy backend-as-ID behavior. The tmux comparison
backend remains a single legacy `tmux` terminal; named terminals use Ghostty.
