-- X1-X7: an OMP session that ends is reported as an `exited` observation for 15 s after the evidence,
-- only for a pane classified as OMP, never beside a live observation of the same pane, and only while
-- its host is connected. Each scenario uses its own panes and asserts on those panes only.
local function omp_pane(pane, host, state)
	table.insert(H.world.agents, { pane = pane, state = state or "working", kind = "agent", program = "omp", host = host or 0, alive = true })
	H.world.roles[pane] = "omp.session"
end

local function agent(pane)
	for _, row in ipairs(H.world.agents) do
		if row.pane == pane then
			return row
		end
	end
	error("no agent row for pane " .. pane)
end

local function remove(pane)
	for i, row in ipairs(H.world.agents) do
		if row.pane == pane then
			table.remove(H.world.agents, i)
			return
		end
	end
end

-- Run every pass that is due and return the newest snapshot; passes in one call see the same world.
local function settle(ms)
	H.advance(ms)
	local payload = nil
	while #H.runs > 0 do
		assert(H.op(H.runs[1]) == "snapshot", "only snapshots after boot")
		payload = H.payload(H.runs[1])
		assert(payload.coverage == "complete", "exits never degrade coverage")
		H.complete(0, H.SNAP_OK)
	end
	assert(payload ~= nil, "expected a snapshot")
	return payload
end

local function pass()
	H.handlers.session_ended({}, H.cx)
	return settle(75)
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

local function is_exit(row, host)
	return row ~= nil and row.state == "exited" and row.host == host and row.label == nil and row.notice == nil
end

-- X1: agent_finished `exited`, then pane_closed, for a shown OMP pane: one exit and no label lookup.
omp_pane(21)
H.boot()
H.complete(0, H.REG_OK)
assert(find(settle(0), 21).state == "working", "X1: the session is shown first")
remove(21)
local panes_before, tabs_before = H.calls.panes, H.calls.tabs
H.handlers.agent_finished({ pane = 21, result = "exited" }, H.cx)
H.handlers.pane_closed({ pane = 21 }, H.cx)
local ended = settle(75)
assert(#ended.observations == 1 and is_exit(find(ended, 21), "local"), "X1: one exited observation for the ended session")
assert(H.calls.panes == panes_before and H.calls.tabs == tabs_before, "X1: an exit needs no label lookup")
print("X1  program exit reported as exited, no label lookup")

-- X2: list evidence without agent_finished: a listed row that is no longer alive, and agent_state `exited`.
omp_pane(22)
omp_pane(23, 0, "idle")
local shown = pass()
assert(find(shown, 22) ~= nil and find(shown, 23) ~= nil, "X2: both sessions shown")
agent(22).alive = false
assert(is_exit(find(pass(), 22), "local"), "X2: a listed row that is no longer alive is an ended session")
H.handlers.agent_state({ pane = 23, old = "idle", new = "exited" }, H.cx)
remove(23)
assert(is_exit(find(settle(75), 23), "local"), "X2: agent_state exited marks the session ended")
print("X2  alive = false and agent_state exited")

-- X3: no exit for a pane that was never OMP, nor while its host is not connected; a closed block on a
-- connected remote host keeps the host key it was shown with after leaving the host's pane list.
H.world.hosts = {
	{ id = 0, kind = "local", state = "connected", panes = {} },
	{ id = 1, kind = "remote", state = "connected", address = "studio.example", panes = { 25 } },
	{ id = 2, kind = "remote", state = "connected", address = "other.example", panes = { 26 } },
}
table.insert(H.world.agents, { pane = 24, state = "idle", kind = "agent", program = "zsh", host = 0, alive = true })
omp_pane(25, 1)
omp_pane(26, 2)
local remote = pass()
assert(find(remote, 24) == nil, "X3: a shell pane is not an OMP session")
assert(find(remote, 25).host == "studio.example" and find(remote, 26).host == "other.example", "X3: remote sessions shown")
remove(24)
H.handlers.pane_closed({ pane = 24 }, H.cx)
H.world.hosts[2].state = "reconnecting"
remove(25)
H.handlers.pane_closed({ pane = 25 }, H.cx)
local gated = settle(75)
assert(find(gated, 24) == nil, "X3: a pane never classified as OMP has no session to end")
assert(find(gated, 25) == nil, "X3: a host that is not connected takes its panes with a plain clear")
remove(26)
H.world.hosts[3].panes = {}
H.handlers.agent_finished({ pane = 26, result = "closed" }, H.cx)
assert(is_exit(find(settle(75), 26), "other.example"), "X3: a closed block keeps the host key it was shown with")
print("X3  never-OMP and disconnected-host panes stay plain; remote host key kept")

-- X4: a new agent in the same pane cancels the exit; a pane that then vanishes without evidence is just absent.
omp_pane(27)
assert(find(pass(), 27).state == "working", "X4: shown")
H.handlers.agent_finished({ pane = 27, result = "exited" }, H.cx)
agent(27).state = "idle"
H.handlers.agent_state({ pane = 27, old = nil, new = "idle" }, H.cx)
assert(find(settle(75), 27).state == "idle", "X4: the new session in the pane is shown, without an exit beside it")
remove(27)
assert(find(pass(), 27) == nil, "X4: a pane that vanishes without evidence is simply absent")
print("X4  new agent cancels the exit; a silent disappearance stays plain")

-- X5: evidence before the list catches up: the pane is still shown live, with no exit beside it; once it
-- is gone, every pass within 15 s of the evidence reports the exit and the first pass after does not.
omp_pane(28)
assert(find(pass(), 28).state == "working", "X5: shown")
local marked_at = H.now
H.handlers.agent_finished({ pane = 28, result = "exited" }, H.cx)
assert(find(settle(75), 28).state == "working", "X5: a stale list still shows the session, so no exit goes beside it")
remove(28)
local carried, gone_at = 0, nil
while gone_at == nil do
	local payload = pass()
	local age = H.now - marked_at
	if age <= 15000 then
		assert(is_exit(find(payload, 28), "local"), "X5: exit reported " .. age .. " ms after the evidence")
		carried += 1
		H.advance(925)
	else
		assert(find(payload, 28) == nil, "X5: exit no longer reported " .. age .. " ms after the evidence")
		gone_at = age
	end
end
assert(carried >= 3, "X5: every pass within 15 s carries the exit")
print(string.format("X5  stale list holds the exit back; %d passes carry it; gone at %d ms", carried, gone_at))

-- X6: OMP typed into a shell exits back to it: Tern drops the agent row with no event while the pane
-- stays in its host's pane list, so that departure is an exit. A forgotten host takes its panes with it.
H.world.hosts = {
	{ id = 0, kind = "local", state = "connected", panes = { 29 } },
	{ id = 3, kind = "remote", state = "connected", address = "forgotten.example", panes = { 30 } },
}
omp_pane(29)
omp_pane(30, 3)
local both = pass()
assert(find(both, 29) ~= nil and find(both, 30).host == "forgotten.example", "X6: shown")
remove(29)
remove(30)
table.remove(H.world.hosts, 2)
local after = pass()
assert(is_exit(find(after, 29), "local"), "X6: an agent that left a pane still open on its host ended")
assert(find(after, 30) == nil, "X6: a forgotten host's pane is only gone")
print("X6  an agent leaving an open pane is an exit; a forgotten host's pane is not")

-- X7: a session that ends while one of OMP's pages covers it, or while it sleeps out of sight, still ended.
omp_pane(31)
omp_pane(32, 0, "idle")
pass()
H.world.roles[31] = "omp.rewind"
H.world.roles[32] = nil
local covered = pass()
assert(find(covered, 31).state == "working" and find(covered, 32).state == "idle", "X7: both sessions stay shown")
remove(31)
remove(32)
H.handlers.pane_closed({ pane = 31 }, H.cx)
H.handlers.pane_closed({ pane = 32 }, H.cx)
local closed = settle(75)
assert(is_exit(find(closed, 31), "local") and is_exit(find(closed, 32), "local"), "X7: both sessions ended")
print("X7  a covered or sleeping session that closes is an exit")
print("OK")
