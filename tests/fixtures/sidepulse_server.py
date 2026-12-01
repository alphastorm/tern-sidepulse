"""Runs SidePulse's own program-status server for the contract test, under a SidePulse interpreter.

    <python> -I sidepulse_server.py <socket path> [<sidepulse src dir>]

Only ``ProgramState`` and ``ProgramServer``: no devices, relays, phone links or the user's publisher id.
Prints one JSON line, ``{"listening": <path>, "session_closed": <bool>}`` (whether this SidePulse keeps a
``SessionClosed`` clear in its recent sessions) or ``{"error": …}`` when this SidePulse predates program
status, then serves until stdin closes.
"""
import json
import sys
from pathlib import Path

if len(sys.argv) > 2:
    sys.path.insert(0, sys.argv[2])
try:
    from sidepulse.program_status import ProgramState
    from sidepulse.program_transport import ProgramServer
except ImportError as exc:  # reported to the test, which skips
    print(json.dumps({"error": f"import: {exc}"}), flush=True)
    sys.exit(0)
try:
    from sidepulse.program_status import SESSION_CLOSED_EVENT
except ImportError:  # before inteliwear/sidepulse 9a649c0 (2026-11-18), a SessionClosed clear is a plain clear
    SESSION_CLOSED_EVENT = None

server = ProgramServer(ProgramState(publisher="00000000-0000-4000-8000-0000000000aa"), path=Path(sys.argv[1]))
server.start()
print(json.dumps({"listening": sys.argv[1], "session_closed": SESSION_CLOSED_EVENT == "SessionClosed"}), flush=True)
sys.stdin.read()
server.stop()
