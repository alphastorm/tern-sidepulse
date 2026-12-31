-- A1-A7: which agent a pane runs, and agy's own interface, on a Tern that passes on program status.
-- Each scenario uses its own panes and asserts on those panes only.
local function list(pane, fields)
	local row = { pane = pane, state = "idle", kind = "agent", program = "omp", host = 0, alive = true, busy = false }
	for key, value in pairs(fields or {}) do
		row[key] = value
	end
	table.insert(H.world.agents, row)
	table.insert(H.world.hosts[1].panes, pane)
	return row
end

-- A pane as cx.session:panes() gives it; agy typed into a shell is a terminal, not an agent.
local function terminal(pane, fields)
	local info = { pane = pane, kind = "terminal", program = "agy", title = "Fix the parser", busy = false, alert = false, status = { state = "idle" } }
	for key, value in pairs(fields or {}) do
		info[key] = value
	end
	table.insert(H.world.panes, info)
	table.insert(H.world.hosts[1].panes, pane)
	return info
end

local function drop(rows, pane)
	for i, row in ipairs(rows) do
		if row.pane == pane then
			table.remove(rows, i)
			return
		end
	end
end

local function settle(ms)
	H.advance(ms)
	local payload = nil
	while #H.runs > 0 do
		assert(H.op(H.runs[1]) == "snapshot", "only snapshots after boot")
		payload = H.payload(H.runs[1])
		H.complete(0, H.SNAP_OK)
	end
	return payload
end

local function pass()
	H.handlers.session_ended({}, H.cx)
	return assert(settle(75), "expected a snapshot")
end

local function find(payload, pane)
	local found = nil
	for _, row in ipairs(payload.observations) do
		if row.pane == pane then
			assert(found == nil, "two observations for pane " .. pane)
			found = row
		end
	end
	return found
end

H.boot()
H.complete(0, H.REG_OK)
settle(0)

-- A1: Tern draws every agent's chat with OMP's role. The session it names, else the chat's own surface, tells them apart.
list(1)
H.world.roles[1] = "omp.session"
list(2, { program = "tern", state = "waiting_input" })
H.world.surfaces[2] = { id = "acp", role = "omp.session", title = "Antigravity" }
list(3, { program = "tern", acp_session = "agy:3f0c" })
H.world.surfaces[3] = { id = "acp", role = "omp.session", title = "Google Antigravity" }
list(4, { program = "claude" })
H.world.surfaces[4] = { id = "acp", role = "omp.session", title = "Claude Code" }
list(5, { program = "tern", acp_session = "codex:77" })
H.world.surfaces[5] = { id = "acp", role = "omp.session", title = "Codex" }
local chats = pass()
assert(find(chats, 1).agent == "omp", "A1: an OMP session is OMP's")
assert(find(chats, 2).agent == "agy" and find(chats, 2).state == "waiting_input", "A1: an agy chat is agy's, with Tern's state")
assert(find(chats, 3).agent == "agy", "A1: the session Tern names decides before the title")
assert(find(chats, 4).agent == "acp" and find(chats, 5).agent == "acp", "A1: another agent's chat is never called OMP")
assert(chats.diag.omp == 1 and chats.diag.agy == 2 and chats.diag.acp == 2, "A1: one count per agent")
for _, row in ipairs(chats.observations) do
	for key in pairs(row) do
		assert(key == "pane" or key == "agent" or key == "state" or key == "host" or key == "label" or key == "notice", "A1: no session id leaves the window: " .. key)
	end
end
print("A1  OMP, agy and other agents' chats told apart; no session id sent")

-- A2: agy's own interface follows what the program reports, turn by turn, with its outcome.
local own = terminal(11)
assert(find(pass(), 11).state == "idle", "A2: an interface at its prompt is an idle session")
local function report(info, state, outcome)
	info.status = { state = state, outcome = outcome }
	info.busy = state ~= "idle"
	H.handlers.status_changed({ pane = info.pane, state = state, outcome = outcome }, H.cx)
	return assert(settle(75), "a status change is sent at once")
end
local working = find(report(own, "working"), 11)
assert(working.agent == "agy" and working.state == "working" and working.label == "Fix the parser", "A2: working, with the pane's title")
assert(find(report(own, "waiting_input"), 11).state == "waiting_input", "A2: an approval or a question waits")
report(own, "working")
local done = find(report(own, "idle", "done"), 11)
assert(done.state == "idle" and done.notice.kind == "done", "A2: a finished turn carries a done notice")
report(own, "working")
local stopped = find(report(own, "idle"), 11)
assert(stopped.state == "idle" and stopped.notice == nil, "A2: a stopped turn is idle at once, with no outcome")
report(own, "working")
assert(find(report(own, "idle", "error"), 11).notice.kind == "failed", "A2: a failed turn carries a failed notice")
print("A2  own interface: idle, working, waiting, done, stopped, failed")

-- A3: a one-shot agy command never rests while it runs, so it is no session; nor is another program that reports.
terminal(12, { busy = true })
terminal(13, { program = "cargo", foreground_program = "cargo", busy = true, status = { state = "working" } })
terminal(14, { program = "uv", foreground_program = "antigravity" })
local once = pass()
assert(find(once, 12) == nil, "A3: `agy update` is not a session")
assert(find(once, 13) == nil, "A3: another program's status is not a session")
assert(find(once, 14).agent == "agy", "A3: a wrapped agy is known by the program in front")
print("A3  one-shot commands and other programs stay out; a wrapped agy does not")

-- A4: only agy's own interface needs status events: others spawn no helper.
H.handlers.status_changed({ pane = 13, state = "idle", outcome = "done" }, H.cx)
H.handlers.status_changed({ pane = 1, state = "working" }, H.cx)
assert(settle(75) == nil, "A4: no snapshot for another program or for an agent Tern lists")
print("A4  status of other programs and listed agents sends nothing")

-- A5: quitting back to the shell, or closing the pane, ends the session; a failed pane list ends nothing.
own.program = "zsh"
assert(find(pass(), 11).state == "exited", "A5: agy left a pane that stays open")
local closing = terminal(15)
assert(find(pass(), 15).state == "idle", "A5: shown")
drop(H.world.panes, 15)
H.handlers.pane_closed({ pane = 15 }, H.cx)
assert(find(assert(settle(75)), 15).state == "exited", "A5: a closed pane ended")
terminal(16)
assert(find(pass(), 16).state == "idle", "A5: shown")
H.world.fail.panes = true
local blind = pass()
assert(blind.coverage == "complete" and find(blind, 1).state == "idle", "A5: listed agents do not need the pane list")
assert(find(blind, 16) == nil, "A5: a session the window cannot see is withdrawn, not ended")
H.world.fail.panes = false
assert(find(pass(), 16).state == "idle" and closing ~= nil, "A5: and shown again")
print("A5  quit, closed pane, and a failed pane list")

-- A6: after a reload the last answer is gone. A sleeping chat out of sight has no surface, so its program decides.
list(21)
list(22, { busy = true, state = "working" })
list(23, { program = "agy", state = "waiting_input", busy = true, command = "agy" })
list(24, { program = "tern", acp_session = "agy:9" })
list(25, { program = "uv" })
local asleep = pass()
assert(find(asleep, 21).agent == "omp", "A6: a sleeping OMP chat keeps its row")
assert(find(asleep, 22) == nil, "A6: `omp update` is not a session")
assert(find(asleep, 23).agent == "agy" and find(asleep, 23).state == "waiting_input", "A6: agy started as an agent block has Tern's own state")
assert(find(asleep, 24).agent == "agy", "A6: a sleeping agy chat is known by its session")
assert(find(asleep, 25) == nil, "A6: an unknown agent without a surface stays out")
print("A6  no surface and no memory: the program or the named session decides")

-- A7: one pane, one session after another: OMP, then agy's own interface.
local shell = list(31)
H.world.roles[31] = "omp.session"
assert(find(pass(), 31).agent == "omp", "A7: OMP first")
drop(H.world.agents, 31)
assert(shell ~= nil and find(pass(), 31).state == "exited", "A7: OMP ended")
terminal(31, { status = { state = "working" }, busy = true })
local next_session = find(pass(), 31)
assert(next_session.agent == "agy" and next_session.state == "working", "A7: then agy, with no exit beside it")
print("A7  the next agent in a pane is a new session")
print("OK")
