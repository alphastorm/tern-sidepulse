"""Tern observations → per-pane rows (agent + mode + label)."""
from __future__ import annotations

import re
from dataclasses import dataclass
from typing import Iterable

# SidePulse modes this bridge emits, highest priority first.
BLOCKED_ERROR = "blocked_error"
WAITING_FOR_INPUT = "waiting_for_input"
WORKING = "working"
COMPLETED = "completed"
IDLE_READY = "idle_ready"

MODE_PRIORITY = {BLOCKED_ERROR: 0, WAITING_FOR_INPUT: 1, WORKING: 2, COMPLETED: 3, IDLE_READY: 4}
MODES = tuple(MODE_PRIORITY)

# Tern agent states the observer forwards.
STATE_WORKING = "working"
STATE_WAITING = "waiting_input"
STATE_IDLE = "idle"
# The session itself ended (its program exited, its block closed, or OMP left a pane that stays open): a window
# reports such a pane for a short while, so its row leaves with a SessionClosed clear. ``unknown`` only withdraws.
ENDED_STATES = frozenset({"exited", "closed"})
WITHDRAWN_STATES = ENDED_STATES | {"unknown"}
KNOWN_STATES = frozenset({STATE_WORKING, STATE_WAITING, STATE_IDLE}) | WITHDRAWN_STATES

# The agent a session runs, as the window names it; an observation without one is OMP's.
AGENT_OMP = "omp"
AGENT_AGY = "agy"
AGENT_ACP = "acp"  # any other agent Tern shows as a chat
AGENTS = frozenset({AGENT_OMP, AGENT_AGY, AGENT_ACP})

NOTICE_DONE = "done"
NOTICE_FAILED = "failed"
NOTICE_KINDS = frozenset({NOTICE_DONE, NOTICE_FAILED})

RowKey = tuple[str, str]
LABEL_MAX_CHARS = 96
_LABEL_DROPPED = re.compile("[\x00-\x1f\x7f-\x9f\ud800-\udfff\ue000-\uf8ff\U000f0000-\U0010ffff]")


@dataclass(frozen=True)
class Observation:
    pane: str
    state: str
    notice_id: str | None = None
    notice_kind: str | None = None
    host: str = "local"
    label: str | None = None
    agent: str = AGENT_OMP

    @property
    def key(self) -> RowKey:
        return self.host, self.pane


@dataclass(frozen=True)
class Row:
    host: str
    pane: str
    mode: str
    label: str | None
    agent: str = AGENT_OMP


def sanitize_label(raw: str) -> str | None:
    """Keep bounded display text without status glyphs, controls or lone surrogates."""
    text = _LABEL_DROPPED.sub("", " ".join(raw.split()))
    text = " ".join(text.split())[:LABEL_MAX_CHARS].rstrip()
    return text or None


def reduce_rows(contributions: Iterable[tuple[Observation, str, int]]) -> tuple[Row, ...]:
    """Deduplicate row keys, keeping the highest mode, the newest agent and the newest non-empty label.

    Each contribution is an observation, its mode and the order its snapshot was applied in."""
    modes: dict[RowKey, str] = {}
    agents: dict[RowKey, tuple[int, str]] = {}
    labels: dict[RowKey, tuple[int, str]] = {}
    for obs, mode, order in contributions:
        key = obs.key
        if key not in modes or MODE_PRIORITY[mode] < MODE_PRIORITY[modes[key]]:
            modes[key] = mode
        if key not in agents or order > agents[key][0]:
            agents[key] = order, obs.agent
        if obs.label is not None and (key not in labels or order > labels[key][0]):
            labels[key] = order, obs.label
    return tuple(Row(*key, modes[key], labels[key][1] if key in labels else None, agents[key][1]) for key in sorted(modes))


def pane_mode(state: str, active_notice_kind: str | None) -> str | None:
    """The mode one pane contributes, or None when it is withdrawn.

    ``active_notice_kind`` is the outcome notice that is still within its deadline; the
    coordinator decides that, the reducer only applies it. Notices never outrank live work.
    """
    if state == STATE_WORKING:
        return WORKING
    if state == STATE_WAITING:
        return WAITING_FOR_INPUT
    if state == STATE_IDLE:
        if active_notice_kind == NOTICE_FAILED:
            return BLOCKED_ERROR
        if active_notice_kind == NOTICE_DONE:
            return COMPLETED
        return IDLE_READY
    return None


def notice_clears(state: str) -> bool:
    """Working or waiting states clear a pane's outcome notice at once."""
    return state in (STATE_WORKING, STATE_WAITING)
