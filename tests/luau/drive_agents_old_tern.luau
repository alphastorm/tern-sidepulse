-- O1: agy's own interface on Tern 1.0.8 and older, which refuse `status_changed` and give no program status: only
-- whether the program is mid-work, and whether something in the pane is unseen.
local info = { pane = 41, kind = "terminal", program = "agy", title = "agy", busy = true, alert = false }
H.world.panes = { info }
H.world.hosts[1].panes = { 41 }

local function settle(ms)
	H.advance(ms)
	local payload = nil
	while #H.runs > 0 do
		payload = H.payload(H.runs[1])
		H.complete(0, H.SNAP_OK)
	end
	return payload
end

local function pass()
	H.handlers.session_ended({}, H.cx)
	return assert(settle(75), "expected a snapshot").observations[1]
end

assert(H.handlers.status_changed == nil, "O1: this Tern has no status events")
H.boot()
H.complete(0, H.REG_OK)
settle(0)
assert(pass() == nil, "O1: busy from its start is not yet a session (`agy update`)")
info.busy = false
assert(pass().state == "idle", "O1: at its prompt it is one")
info.busy = true
assert(pass().state == "working", "O1: mid-work")
info.alert = true
H.handlers.pane_alert_changed({ pane = 41, alert = true }, H.cx)
local waiting = assert(settle(75), "O1: something unseen is sent at once").observations[1]
assert(waiting.state == "waiting_input", "O1: busy with something unseen is waiting")
info.busy, info.alert = false, false
local rested = pass()
assert(rested.state == "idle" and rested.notice.kind == "done", "O1: back at rest after work reads as done")
H.advance(21000)
settle(0)
assert(pass().notice == nil, "O1: the notice ages out")
info.program = "zsh"
assert(pass().state == "exited", "O1: quitting ends it")
H.handlers.pane_alert_changed({ pane = 99, alert = true }, H.cx)
print("O1  own interface without program status")

-- O2: a typed agy chat that exits mid-turn leaves the agent list before its pane is back at the shell. That is not a
-- finished turn.
info.program = "agy"
H.world.agents = { { pane = 41, state = "working", kind = "agent", program = "agy", host = 0, alive = true, busy = true } }
H.world.surfaces[41] = { id = "acp", role = "omp.session", title = "Antigravity" }
info.busy = true
H.advance(15000)
settle(0)
assert(pass().state == "working", "O2: the chat works")
H.world.agents, H.world.surfaces[41] = {}, nil
info.busy = false
local leaving = pass()
assert(leaving.state ~= "working" and leaving.notice == nil, "O2: no done notice for a chat that left")
info.program = "zsh"
assert(pass().state == "exited", "O2: it ended")
print("O2  a chat that exits mid-turn is not done")

-- O3: this Tern names a program as it was typed, so agy started through an alias (`agyy`) is known by a name that
-- starts with agy's.
local function start(program, busy)
	info.program, info.busy = "zsh", false
	H.world.agents = {}
	H.advance(15000)
	settle(0)
	info.program, info.busy = program, busy
	return pass()
end
assert(start("agyy", true) == nil, "O3: busy from its start is not yet a session")
info.busy = false
local aliased = pass()
assert(aliased ~= nil and aliased.agent == "agy" and aliased.state == "idle", "O3: at its prompt it is one, and it is agy's")
info.program = "zsh"
assert(pass().state == "exited", "O3: quitting ends it")
assert(start("lazyagy", false) == nil, "O3: another program that rests while it runs is not agy")
start("zsh", false)
H.world.agents = { { pane = 41, state = "idle", kind = "agent", program = "agyy", host = 0, alive = true, busy = false } }
local asleep = pass()
assert(asleep ~= nil and asleep.agent == "agy", "O3: nor does a sleeping chat need more than that name")
print("O3  agy under an alias")

-- O4: something still unseen from an earlier turn is not this turn's approval.
start("agy", false)
info.alert = true
assert(pass().state == "idle", "O4: at rest, unseen")
info.busy = true
assert(pass().state == "working" and pass().state == "working", "O4: a turn that starts with an old alert is working")
info.alert = false
assert(pass().state == "working", "O4: looked at")
info.alert = true
assert(pass().state == "waiting_input" and pass().state == "waiting_input", "O4: one raised during the turn is waiting")
info.busy = false
assert(pass().state == "idle", "O4: finished, not looked at")
info.busy = true
assert(pass().state == "working", "O4: and the next turn is working again")
print("O4  an old alert is not an approval")
print("OK")
