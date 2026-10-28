"""Read-only inventory/layout evidence for the isolated full-app run."""
import json
from pathlib import Path
import socket
import sqlite3
import sys

root = Path.home() / "Library/Application Support/IbudoServerLab"
with socket.socket(socket.AF_UNIX) as connection:
    connection.connect(str(root / "server/server.sock"))
    connection.sendall(b'{"op":"list"}\n')
    result = json.loads(connection.makefile("rb").readline())
database = sqlite3.connect(f"file:{root}/ibudo.sqlite?mode=ro", uri=True)
database.row_factory = sqlite3.Row
for table in ("session_workspace_tabs", "session_pane_tabs"):
    result[table] = [dict(row) for row in database.execute(f"SELECT * FROM {table}")]
database.close()
Path(sys.argv[1]).write_text(json.dumps(result, indent=2) + "\n")
print(json.dumps({
    "serverPID": result["serverPID"],
    "terminals": [{key: value for key, value in terminal.items()
                   if key in {"terminalID", "pid", "exited", "exitCode", "cols", "rows", "busy"}}
                  for terminal in result["terminals"]],
    "tabs": len(result["session_workspace_tabs"]),
    "panes": len(result["session_pane_tabs"]),
}, indent=2))
