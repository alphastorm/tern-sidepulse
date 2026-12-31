"""Whether SidePulse's own hook reports the agy (Antigravity CLI) sessions of this Mac.

SidePulse can install a hook group named ``sidepulse`` in agy's ``hooks.json``. While that group is on, SidePulse
already shows a row per agy conversation, so the coordinator leaves this Mac's agy sessions to it. The hook only hears
agy's turns and tools: it cannot see an approval, a turn stopped with Escape or a closed chat, and it shows every
subagent as a session. Tern sees all of that, so with the group off (``"enabled": false``, which SidePulse's installer
keeps) the plugin reports agy instead.
"""
from __future__ import annotations

import json
import os
from pathlib import Path

GROUP = "sidepulse"
MAX_BYTES = 1024 * 1024


class AgyHook:
    """The group's state, read again only when the file changes."""

    def __init__(self, path: Path) -> None:
        self.path = path
        self._signature: tuple[int, int, int] | None = None
        self._active = False

    def active(self) -> bool:
        try:
            info = os.stat(self.path)
        except OSError:
            self._signature, self._active = None, False
            return False
        signature = (info.st_ino, info.st_mtime_ns, info.st_size)
        if signature != self._signature and info.st_size <= MAX_BYTES:
            try:
                groups = json.loads(self.path.read_text(encoding="utf-8"))
            except (OSError, ValueError):
                return self._active  # caught mid-write: keep the last answer and read it again next time
            group = groups.get(GROUP) if isinstance(groups, dict) else None
            self._active = (
                isinstance(group, dict)
                and group.get("enabled") is not False
                and any(isinstance(handlers, list) and handlers for handlers in group.values())
            )
            self._signature = signature
        return self._active
