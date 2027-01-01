--!nonstrict
-- tern-sidepulse window observer.
--
-- Every Tern window runs one copy. It enumerates the agent sessions the window can see (OMP, agy and
-- Tern's other agent chats), projects them to a small status snapshot (host, pane id, agent, state,
-- outcome notice, optional label) and hands it to the Python helper, which forwards it to the one
-- local coordinator that talks to SidePulse. SECURITY.md lists every field it reads. Labels come only
-- from pane titles and user-given tab names, never cwd, model, messages or a typed command line. No
-- title-event subscription: labels refresh within one 5 s pass. A session that ends (its program
-- exits, its block closes, or the agent leaves a pane that stays open) is reported for 15 s as an
-- `exited` observation, so its row leaves SidePulse as a closed session. It never submits prompts,
-- approves anything, reads transcripts or changes layouts; it keeps only plain data between
-- callbacks, never a `cx`, a row or timer handle.

local VERSION = "0.4.0"
local DATA = tern.plugin.data
local BRIDGE = tern.plugin.dir .. "/bridge.py"
local COALESCE_MS = 75
local RECON_MS = 5000
local EXIT_REPORT_MS = 15000 -- how long an ended session is reported: three passes of every window
local HELPER_TIMEOUT_MS = 4000
local MAX_OBSERVATIONS = 512
local MAX_LABEL_BYTES = 256
local MAX_HOST_KEY_BYTES = 128
local MAX_SNAPSHOT_BYTES = 192 * 1024
local MAX_BACKOFF_MS = 30000
local SURFACE_OPTS = { nodes = 1, depth = 1 } -- the cheapest documented header query; never max_chars alone

local PYTHON_CANDIDATES = {
	"/opt/homebrew/bin/python3",
	"/usr/local/bin/python3",
	"/opt/homebrew/bin/python3.14",
	"/opt/homebrew/bin/python3.13",
	"/opt/homebrew/bin/python3.12",
	"/opt/homebrew/bin/python3.11",
	"/opt/homebrew/bin/python3.10",
	"/usr/local/bin/python3.14",
	"/usr/local/bin/python3.13",
	"/usr/local/bin/python3.12",
	"/usr/local/bin/python3.11",
	"/usr/local/bin/python3.10",
	"/Library/Frameworks/Python.framework/Versions/Current/bin/python3",
}
-- /usr/bin/python3 is a stub that opens an install dialog without the Command Line Tools.
local CLT_PYTHON = "/Library/Developer/CommandLineTools/usr/bin/python3"

local FENCE_ERRORS = {
	epoch_mismatch = true,
	expired_generation = true,
	stale_generation = true,
	unknown_token = true,
	seq_not_increasing = true,
	version_mismatch = true,
}

type Session = {
	host: string, -- host key of the pane
	agent: string, -- "omp", "agy", or "acp" for any other agent in a Tern chat
	state: string,
	own: boolean, -- agy's own interface in a shell, which Tern does not list as an agent
	old_alert: boolean?, -- own interface: something in its pane was already unseen before this turn
}

local S = {
	booted = false,
	inert = nil :: string?, -- a missing capability keeps the observer inert; doctor reports it
	window_key = "",
	python = nil :: string?,
	rejected = {} :: { [string]: boolean }, -- interpreters that answered python_too_old
	epoch = nil :: string?,
	generation = nil :: number?,
	seq = 0,
	ttl = { done = 20000, failed = 35000 }, -- notice_seconds * 1000 + 5000, refreshed on register
	in_flight = false,
	dirty = false,
	flush_armed = false,
	recon_armed = false,
	fail_count = 0, -- consecutive helper calls without an accepted snapshot; drives the backoff
	fence_errors = 0, -- consecutive fence rejections; three in a row back off instead of re-registering at once
	retry_at = 0,
	failing = false,
	sessions = {} :: { [number]: Session }, -- each pane last classified as an agent session; re-read every pass
	exits = {} :: { [number]: { host: string, at: number } }, -- sessions that ended, by pane
	notices = {} :: { [number]: { id: string, kind: string, at: number } },
	notice_seq = 0,
	diag = {} :: { [string]: number }, -- classification counts of the latest enumeration pass
	stats = {} :: { [string]: number }, -- cumulative for this VM: budget_pauses, helper_failures, encode_failed
}

local function now_ms(): number
	return tern.now()
end

local function count(key: string)
	S.diag[key] = (S.diag[key] or 0) + 1
end

local function tally(key: string)
	S.stats[key] = (S.stats[key] or 0) + 1
end

-- Evidence that a pane's agent session ended (its program exited or its block closed). Only a pane
-- classified as a session counts, with the host key of that classification: the pane may already
-- have left its host's pane list.
local function mark_exit(pane: number)
	local session = S.sessions[pane]
	if session ~= nil then
		S.exits[pane] = { host = session.host, at = now_ms() }
	end
end

local function add_notice(pane: number, kind: string)
	S.notice_seq += 1
	S.notices[pane] = { id = tostring(S.notice_seq), kind = kind, at = now_ms() }
end

local function diag_report(): { [string]: number }
	local merged = {}
	for key, value in pairs(S.diag) do
		merged[key] = value
	end
	for key, value in pairs(S.stats) do
		merged[key] = value
	end
	return merged
end

local function warn_once(code: string, detail: string?)
	-- One line when delivery starts failing, one when it recovers; never per retry. Both at warn:
	-- Tern's default log filter drops info.
	if not S.failing then
		S.failing = true
		tern.log.warn("tern-sidepulse helper failing", code, detail or "")
	end
end

local function recovered()
	if S.failing then
		S.failing = false
		tern.log.warn("tern-sidepulse helper recovered")
	end
end

local function backoff(code: string, detail: string?)
	S.fail_count += 1
	S.retry_at = now_ms() + math.min(MAX_BACKOFF_MS, 500 * 2 ^ S.fail_count)
	tally("helper_failures")
	warn_once(code, detail)
end

-- ---- Python resolution --------------------------------------------------------------------

local function read_config(): { [string]: any }
	local ok, text = pcall(tern.fs.read, DATA .. "/config.json", 65536)
	if not ok then
		return {}
	end
	local ok2, decoded = pcall(tern.json.decode, text)
	if ok2 and type(decoded) == "table" then
		return decoded
	end
	return {}
end

local function resolve_python()
	local config = read_config()
	local override = config.python
	if type(override) == "string" and override:sub(1, 1) == "/" and not S.rejected[override] and tern.fs.exists(override) then
		S.python = override
		return
	end
	for _, candidate in ipairs(PYTHON_CANDIDATES) do
		if not S.rejected[candidate] and tern.fs.exists(candidate) then
			S.python = candidate
			return
		end
	end
	if not S.rejected["/usr/bin/python3"] and tern.fs.exists(CLT_PYTHON) then
		S.python = "/usr/bin/python3"
		return
	end
	S.python = nil
end

-- ---- enumeration ---------------------------------------------------------------------------

local function is_disabled(): boolean
	return tern.fs.exists(DATA .. "/disabled")
end

local function num(value: any): number?
	if type(value) == "number" then
		return value
	end
	return nil
end

local function str(value: any): string?
	if type(value) == "string" then
		return value
	end
	return nil
end

local function cut_utf8(text: string, max_bytes: number): string
	if #text <= max_bytes then
		return text
	end
	local cut = max_bytes + 1
	local byte = text:byte(cut)
	while cut > 1 and byte ~= nil and byte >= 0x80 and byte <= 0xBF do
		cut -= 1
		byte = text:byte(cut)
	end
	return text:sub(1, cut - 1)
end

local function key_ok(key: string?): boolean
	return key ~= nil
		and #key > 0
		and #key <= MAX_HOST_KEY_BYTES
		and utf8.len(key) ~= nil
		and key:find("%c") == nil
		and key:find("\194[\128-\159]") == nil
end

local function host_key(host: any, id: number): string
	if host.kind == "local" then
		return "local"
	end
	local address = str(host.address)
	if key_ok(address) then
		return address :: string
	end
	local name = str(host.name)
	if key_ok(name) then
		return name :: string
	end
	count("host_fallback")
	return "id:" .. tostring(id)
end

-- Labels by pane, from the pane list the pass already read.
local function read_labels(cx: WindowCx, panes: { any }): { [number]: { text: string, from_tab: boolean } }
	local ok_tabs, tabs = pcall(function()
		return cx.session:tabs()
	end)
	local tab_names: { [string]: string } = {}
	if ok_tabs and type(tabs) == "table" then
		for _, tab in ipairs(tabs :: { any }) do
			local name = str(tab.name)
			if name ~= nil and name:find("%S") then
				tab_names[tostring(tab.id)] = name
			end
		end
	else
		count("labels_unavailable")
	end
	local labels = {}
	for _, info in ipairs(panes) do
		local pane = num(info.pane)
		if pane ~= nil then
			local name = if info.tab ~= nil then tab_names[tostring(info.tab)] else nil
			local title = str(info.title)
			if type(info.running) == "table" and title == info.running.line then
				title = nil -- until a program sets a title, Tern shows the typed command line, which can hold a prompt
			end
			if name ~= nil then
				labels[pane] = { text = name, from_tab = true }
			elseif title ~= nil and title:find("%S") then
				labels[pane] = { text = title, from_tab = false }
			end
		end
	end
	return labels
end

-- Whether a program is agy: its command, an alias that starts with it (Tern names a program as it was typed), or the
-- executable its launcher starts.
local function names_agy(program: any): boolean
	local name = str(program) or ""
	return name:sub(1, 3) == "agy" or name == "antigravity"
end

-- Which agent a listed row runs, or nil when it is not a session. Tern draws every other agent's chat (`tern acp`)
-- with OMP's surface role, so those are told apart first: by the session Tern names in the row (`<agent>:<session>`,
-- newer than 1.0.8; only the agent is used), else by the chat's own surface id, whose title is the agent's name. Any
-- other `omp.` role is OMP: its rewind, debug and setup pages cover the session with a surface of their own role.
-- Without a surface (a sleeping chat Tern does not show, agy's own interface, or a query that fails) the last answer
-- stands. After a reload there is none, and the program decides; OMP only at rest, since `omp update` is no session.
local function classify(row: any, surface: any, known: Session?): string?
	local named = str(row.acp_session)
	if named ~= nil then
		return if named:sub(1, 4) == "agy:" then "agy" else "acp"
	end
	if surface ~= nil then
		if surface.id == "acp" then
			return if surface.title == "Antigravity" then "agy" else "acp"
		end
		local role = str(surface.role)
		return if role ~= nil and role:sub(1, 4) == "omp." then "omp" else nil
	end
	if known ~= nil then
		return known.agent
	end
	if names_agy(row.program) then
		return "agy"
	end
	return if row.program == "omp" and row.busy == false then "omp" else nil
end

local function runs_agy(info: any): boolean
	return names_agy(info.program) or names_agy(info.foreground_program)
end

-- What agy's own interface is doing, or nil while its pane holds no session. Tern does not list an agy typed into a
-- shell as an agent; it passes on what the program reports about itself (OSC 7501). Only a program that reports can
-- rest while it runs, so a one-shot `agy update` or `agy -p`, busy until it exits, never becomes a session.
local function own_state(info: any, before: Session?): string?
	local status = if type(info.status) == "table" then str(info.status.state) else nil
	if before == nil and info.busy ~= false and (status == nil or status == "idle") then
		return nil
	end
	if status ~= nil then
		return status
	end
	-- Tern 1.0.8 and older say only that the program is mid-work, and that something in its pane is unseen. That is
	-- an open approval, unless it was unseen before this turn: then it is an earlier turn's end.
	if info.busy == false then
		return "idle"
	end
	return if info.alert == true and not (before ~= nil and before.old_alert) then "waiting_input" else "working"
end

-- Returns coverage ("complete" | "unknown") and the observation list. Everything read is named in SECURITY.md; labels
-- use only pane titles and user-given tab names, and refresh on the 5 s pass, not title events.
local function enumerate(cx: WindowCx): (string, { any })
	S.diag = {}
	local ok_agents, agents = pcall(function()
		return cx.agents:list()
	end)
	local ok_hosts, hosts = pcall(function()
		return cx.hosts:list()
	end)
	if not ok_agents or type(agents) ~= "table" or not ok_hosts or type(hosts) ~= "table" then
		return "unknown", tern.json.array({})
	end
	local ok_panes, listed = pcall(function()
		return cx.session:panes()
	end)
	local panes: { any }? = if ok_panes and type(listed) == "table" then listed :: { any } else nil
	if panes == nil then
		count("labels_unavailable")
	end

	local host_state: { [number]: string } = {}
	local connected: { [string]: boolean } = {}
	local host_keys: { [number]: string } = {}
	local pane_host: { [number]: number } = {}
	local only_host: number? = nil
	local host_count = 0
	for _, host in ipairs(hosts :: { any }) do
		local id = num(host.id)
		if id ~= nil then
			host_count += 1
			host_state[id] = str(host.state) or "unknown"
			host_keys[id] = host_key(host, id)
			if host_state[id] == "connected" then
				connected[host_keys[id]] = true
			end
			if type(host.panes) == "table" then
				for _, pane in ipairs(host.panes) do
					local pid = num(pane)
					if pid ~= nil then
						pane_host[pid] = id
					end
				end
			end
			if host.kind == "local" then
				only_host = id
			end
		end
	end
	if host_count ~= 1 then
		only_host = nil
	end

	local seen: { [number]: boolean } = {}
	local live: { [number]: boolean } = {}
	local observations = {}

	-- The host key of a pane whose session can be shown now; without one its outcome notice is void.
	local function shown_host(pane: number, host: number?): string?
		local id = host or pane_host[pane] or only_host
		if id ~= nil and host_state[id] == "connected" then
			return host_keys[id]
		end
		count(if id == nil then "unmapped" else "host_unavailable")
		S.notices[pane] = nil
		return nil
	end

	local function observe(pane: number, host: string, agent: string, state: string, own: boolean)
		count(agent)
		if state ~= "idle" and state ~= "working" and state ~= "waiting_input" then
			count("unknown_state")
			state = "unknown"
		end
		S.sessions[pane] = { host = host, agent = agent, state = state, own = own }
		local notice = S.notices[pane]
		local sent_notice = nil
		if notice ~= nil then
			if now_ms() - notice.at > (S.ttl[notice.kind] or S.ttl.done) then
				S.notices[pane] = nil
			elseif state == "working" or state == "waiting_input" then
				S.notices[pane] = nil
			elseif state == "idle" then
				sent_notice = { id = notice.id, kind = notice.kind }
			end
		end
		table.insert(observations, { pane = pane, agent = agent, state = state, notice = sent_notice, host = host })
		live[pane] = true
	end

	for _, row in ipairs(agents :: { any }) do
		local pane = num(row.pane)
		if pane ~= nil then
			seen[pane] = true
			local kind = str(row.kind)
			local program = str(row.program)
			if kind ~= nil and kind ~= "agent" then
				count("non_omp")
			end
			if program == nil then
				count("program_missing")
			end
			local state = str(row.state) or "unknown"
			if row.alive == false then
				state = "exited"
			end
			if state == "exited" or state == "closed" then
				count("exited")
				mark_exit(pane)
				S.sessions[pane] = nil
				S.notices[pane] = nil
			else
				local host = shown_host(pane, num(row.host))
				if host ~= nil then
					-- Re-read the surface every pass (0.01–0.1 ms per pane): a pane that stops being a session
					-- without an invalidating event drops out at the next reconciliation.
					local ok_surface, tree = pcall(function()
						return cx.session:surface(pane, SURFACE_OPTS)
					end)
					local surface = if ok_surface and type(tree) == "table" and type(tree.surface) == "table" then tree.surface else nil
					local agent = classify(row, surface, S.sessions[pane])
					if agent == nil then
						S.sessions[pane] = nil
						count("unclassified")
					else
						if agent == "omp" and program ~= nil and program ~= "omp" then
							count("wrapped") -- `tern new tab -- env … omp` reports `program = "env"`
						end
						observe(pane, host, agent, state, false)
					end
				end
			end
		end
	end
	for _, info in ipairs(panes or {}) do
		local pane = num(info.pane)
		if pane ~= nil and not seen[pane] and runs_agy(info) then
			local before = S.sessions[pane]
			if before ~= nil and not before.own then
				before = nil -- another session, or agy's chat, was in this pane
			end
			local state = own_state(info, before)
			if state ~= nil then
				seen[pane] = true
				local host = shown_host(pane, nil)
				if host ~= nil then
					if info.status == nil and state == "idle" and before ~= nil and before.state ~= "idle" then
						add_notice(pane, "done") -- Tern 1.0.8 and older do not say how a turn ended
					end
					observe(pane, host, "agy", state, true)
					S.sessions[pane].old_alert = info.alert == true and (state == "idle" or (before ~= nil and before.old_alert == true))
				end
			end
		end
	end
	for pane, session in pairs(S.sessions) do
		if not seen[pane] then
			-- The agent left a pane that is still open on a connected host (it was typed into a shell and exited
			-- back to it; Tern sends no event for that): its session ended. A pane that left with its host, or that
			-- is gone itself, is only gone, and so is one that a failed pane list could not show.
			local host = pane_host[pane]
			if host ~= nil and host_state[host] == "connected" and (panes ~= nil or not session.own) then
				mark_exit(pane)
			end
			S.sessions[pane] = nil
		end
	end
	for pane in pairs(S.notices) do
		if not seen[pane] then
			S.notices[pane] = nil
		end
	end
	if #observations > MAX_OBSERVATIONS then
		count("too_many")
		return "unknown", tern.json.array({})
	end
	if #observations > 0 then
		local labels = if panes ~= nil then read_labels(cx, panes) else nil
		for _, observation in ipairs(observations) do
			local entry = if labels ~= nil then labels[observation.pane] else nil
			if entry ~= nil then
				observation.label = cut_utf8(entry.text, MAX_LABEL_BYTES)
				count(if entry.from_tab then "label_tab" else "label_title")
			else
				count("label_none")
			end
		end
	end
	-- Ended sessions go after every live observation (the coordinator keeps the first per row key),
	-- never for a pane observed live in this pass, and only while their host is connected: a host that
	-- disconnects or is forgotten takes its panes with a plain clear.
	local now = now_ms()
	for pane, exit in pairs(S.exits) do
		if now - exit.at > EXIT_REPORT_MS then
			S.exits[pane] = nil
		elseif not live[pane] and connected[exit.host] and #observations < MAX_OBSERVATIONS then
			table.insert(observations, { pane = pane, state = "exited", host = exit.host })
		end
	end
	return "complete", tern.json.array(observations)
end

-- ---- helper invocation -----------------------------------------------------------------------

local function parse_result(result: ProcessResult): (any, string?)
	if result.timed_out then
		return nil, "helper_timeout"
	end
	local text = (result.stdout or ""):match("^%s*(.-)%s*$")
	if text == "" then
		return nil, "helper_failed"
	end
	local last = text:match("([^\n]*)$") or text
	local ok, decoded = pcall(tern.json.decode, last)
	if not ok or type(decoded) ~= "table" then
		return nil, "helper_failed"
	end
	return decoded, nil
end

local function run_helper_text(op: string, stdin_text: string, cb: (any, string?, WindowCx?) -> ()): boolean
	if S.python == nil then
		resolve_python()
	end
	if S.python == nil then
		cb(nil, "python_unavailable", nil)
		return false
	end
	-- Mirrors tern_sidepulse.paths.python_flags: isolated, no site-packages, bytecode cached under
	-- the data directory (the plugin directory is watched for reloads).
	local python = S.python
	local argv = { python, "-I", "-S", "-X", "pycache_prefix=" .. DATA .. "/pycache", BRIDGE, op, "--data-dir", DATA }
	local opts = { stdin = stdin_text, timeout_ms = HELPER_TIMEOUT_MS }
	local ok, _err = pcall(tern.process.run, argv, opts, function(result: ProcessResult, cx: WindowCx?)
		local decoded, code = parse_result(result)
		local too_old = result.status == 3 or (type(decoded) == "table" and decoded.error == "python_too_old")
		if too_old then
			-- bridge.py answers with JSON and exit status 3 under an old interpreter: refuse the
			-- interpreter that answered (a concurrent command's callback may already have moved
			-- S.python on) and look again; the next attempt uses the replacement.
			S.rejected[python] = true
			if S.python == python then
				resolve_python()
			end
			decoded, code = nil, "python_too_old"
		end
		cb(decoded, code, cx)
	end)
	if not ok then
		cb(nil, "spawn", nil)
		return false
	end
	return true
end

local function run_helper(op: string, payload: any, cb: (any, string?, WindowCx?) -> ()): boolean
	local ok, text = pcall(tern.json.encode, payload)
	if not ok then
		cb(nil, "encode_failed", nil)
		return false
	end
	return run_helper_text(op, text, cb)
end

local function encode_snapshot(payload: any): string?
	local ok, text = pcall(tern.json.encode, payload)
	if ok and #text <= MAX_SNAPSHOT_BYTES then
		return text
	end
	local dropped = false
	for _, observation in ipairs(payload.observations) do
		if observation.label ~= nil then
			observation.label = nil
			dropped = true
		end
	end
	if dropped then
		count("labels_dropped")
		payload.diag = diag_report()
		ok, text = pcall(tern.json.encode, payload)
		if ok and #text <= MAX_SNAPSHOT_BYTES then
			return text
		end
	end
	return nil
end

-- ---- pump: one call in flight, one newest snapshot ---------------------------------------

local pump

local function request_flush()
	if S.flush_armed then
		return
	end
	S.flush_armed = true
	tern.timer(COALESCE_MS, function(cx: WindowCx?)
		S.flush_armed = false
		S.dirty = true
		if cx then
			pump(cx)
		end
	end)
end

-- Leaving a generation (a fence, a command, the latch) also drops the pending outcome notices:
-- a new generation starts a fresh notice track at the coordinator, so replaying one would show
-- an old completion or failure again.
local function drop_generation()
	S.generation, S.epoch = nil, nil
	S.notices = {}
end

local function handle_error(code: string, body: any)
	if code == "disabled" then
		drop_generation()
		S.dirty = false
		recovered()
		return
	end
	if FENCE_ERRORS[code] then
		drop_generation()
		S.fence_errors += 1
		if S.fence_errors >= 3 then
			backoff(code, nil)
		else
			S.dirty = true
		end
		return
	end
	local detail = nil
	if type(body) == "table" and type(body.detail) == "string" then
		detail = body.detail
	end
	backoff(code, detail)
end

-- Counters reset only on an accepted snapshot: a register that succeeds while every snapshot is
-- fenced (a shim interpreter changing the helper's parent pid) or a helper that keeps answering
-- coordinator_unavailable must reach the 30 s backoff, not retry every second for ever.
local function on_register(body: any, code: string?, cx: WindowCx?)
	S.in_flight = false
	if body == nil then
		backoff(code or "helper_failed", nil)
	elseif body.ok == true and type(body.generation) == "number" and type(body.epoch) == "string" then
		S.epoch, S.generation, S.seq = body.epoch, body.generation, 0
		if type(body.notice_seconds) == "table" then
			S.ttl.done = (num(body.notice_seconds.done) or 15) * 1000 + 5000
			S.ttl.failed = (num(body.notice_seconds.failed) or 30) * 1000 + 5000
		end
		S.dirty = true -- the activating snapshot is a separate call
	else
		handle_error(str(body.error) or "helper_failed", body)
	end
	if cx and S.dirty then
		pump(cx)
	end
end

local function on_snapshot(body: any, code: string?, cx: WindowCx?)
	S.in_flight = false
	if body == nil then
		backoff(code or "helper_failed", nil)
	elseif body.ok == true then
		S.fail_count, S.fence_errors = 0, 0
		recovered()
	else
		handle_error(str(body.error) or "helper_failed", body)
	end
	if cx and S.dirty then
		pump(cx)
	end
end

local function start_register(cx: WindowCx)
	S.in_flight = true
	run_helper("register", { observer = { window_key = S.window_key }, plugin_version = VERSION }, on_register)
end

local function start_snapshot(cx: WindowCx)
	local coverage, observations = enumerate(cx)
	S.seq += 1
	local payload = {
		observer = { window_key = S.window_key },
		epoch = S.epoch,
		generation = S.generation,
		seq = S.seq,
		coverage = coverage,
		observations = observations,
		diag = diag_report(),
	}
	local text = encode_snapshot(payload)
	if text == nil then
		backoff("encode_failed", nil)
		tally("encode_failed")
		return
	end
	S.in_flight = true
	run_helper_text("snapshot", text, on_snapshot)
end

pump = function(cx: WindowCx)
	if not S.booted or S.inert or S.in_flight or not S.dirty then
		return
	end
	if is_disabled() then
		-- The latch was set outside this window (bridge.py disable, another window): the coordinator
		-- revoked every generation, and a notice observed meanwhile must not surface after enable.
		drop_generation()
		S.dirty = false
		return
	end
	local wait = S.retry_at - now_ms()
	if wait > 0 then
		if not S.flush_armed then
			S.flush_armed = true
			tern.timer(wait, function(cx2: WindowCx?)
				S.flush_armed = false
				S.dirty = true
				if cx2 then
					pump(cx2)
				end
			end)
		end
		return
	end
	S.dirty = false
	if S.generation == nil then
		start_register(cx)
	else
		start_snapshot(cx)
	end
end

local function arm_recon()
	if S.recon_armed then
		return
	end
	S.recon_armed = true
	tern.timer(RECON_MS, function(cx: WindowCx?)
		S.recon_armed = false
		arm_recon()
		S.dirty = true
		if cx then
			pump(cx)
		end
	end)
end

-- ---- events ----------------------------------------------------------------------------------

tern.on("agent_state", function(ev, _cx)
	local pane = num(ev.pane)
	if pane ~= nil then
		if ev.old == nil then
			S.sessions[pane] = nil -- a new agent: classify again
			S.exits[pane] = nil
		elseif ev.old == "exited" and ev.new ~= "exited" then
			S.exits[pane] = nil -- the agent started again in place
		elseif ev.new == "exited" then
			mark_exit(pane)
		end
		if ev.new == "working" or ev.new == "waiting_input" then
			S.notices[pane] = nil
		end
	end
	request_flush()
end)

tern.on("agent_finished", function(ev, _cx)
	local pane = num(ev.pane)
	if pane ~= nil then
		if ev.result == "done" or ev.result == "failed" then
			add_notice(pane, ev.result)
		else
			if ev.result == "exited" or ev.result == "closed" then
				mark_exit(pane)
			end
			S.notices[pane] = nil
			S.sessions[pane] = nil
		end
	end
	request_flush()
end)

tern.on("pane_closed", function(ev, _cx)
	local pane = num(ev.pane)
	if pane ~= nil then
		mark_exit(pane)
		S.notices[pane] = nil
		S.sessions[pane] = nil
	end
	request_flush()
end)

-- An event only a newer Tern knows; an older one refuses the name.
local function on_newer(name: string, handler: (any, any) -> ()): boolean
	return (pcall(function()
		(tern.on :: any)(name, handler)
	end))
end

-- agy's own interface has no agent events. What it reports about itself takes their place, on Tern newer than 1.0.8;
-- there the only hint before the next pass is that something in its pane became unseen.
local has_status = on_newer("status_changed", function(ev, cx)
	local pane = num(ev.pane)
	if pane == nil then
		return
	end
	local session = S.sessions[pane]
	if session ~= nil and not session.own then
		return -- an agent Tern lists: agent_state and agent_finished say more
	end
	if session == nil then
		local ok, info = pcall(function()
			return cx.session:pane(pane)
		end)
		if not ok or type(info) ~= "table" or not runs_agy(info) then
			return
		end
	end
	if ev.outcome == "done" or ev.outcome == "error" then
		add_notice(pane, if ev.outcome == "done" then "done" else "failed")
	else
		S.notices[pane] = nil
	end
	request_flush()
end)
if not has_status then
	on_newer("pane_alert_changed", function(ev, _cx)
		local pane = num(ev.pane)
		local session = if pane ~= nil then S.sessions[pane] else nil
		if session ~= nil and session.own then
			request_flush()
		end
	end)
end

tern.on("session_ended", function(_ev, _cx)
	request_flush()
end)

tern.on("budget", function(ev, _cx)
	if ev.state == "paused" then
		tally("budget_pauses")
	else
		request_flush()
	end
end)

-- ---- commands --------------------------------------------------------------------------------

-- A helper that fails before it spawns (no interpreter, process API missing) calls back
-- synchronously with a nil cx; the command's own cx is still live then, so toast through it.
local function toast(cx: WindowCx?, tone: ToastLevel, title: string, body: string)
	if cx then
		pcall(function()
			cx:toast(tone, title, body)
		end)
	end
end

local function toast_result(cx: WindowCx?, title: string, body: any, code: string?)
	if body == nil then
		toast(cx, "error", title, code or "helper failed")
	elseif body.ok == true then
		toast(cx, "success", title, str(body.summary) or "ok")
	else
		toast(cx, "error", title, str(body.error) or "error")
	end
end

tern.command({
	id = "doctor",
	title = "tern-sidepulse: doctor",
	icon = "sparkle",
	run = function(cx)
		run_helper("doctor", { window_key = S.window_key, diag = diag_report(), inert = S.inert }, function(body, code, cx2)
			local target = cx2 or cx
			local prefix = ""
			if S.inert then
				prefix = "window: " .. S.inert .. " · "
			elseif S.python == nil then
				prefix = "window: no python found · "
			end
			if body == nil then
				toast(target, "error", "tern-sidepulse doctor", prefix .. (code or "helper failed"))
				return
			end
			local level = str(body.level) or "error"
			local tone = if level == "ok" then "success" elseif level == "warn" then "info" else "error"
			local sub = prefix .. (str(body.summary) or "")
			if type(body.report) == "string" then
				sub = sub .. " · " .. body.report
			end
			toast(target, tone, "tern-sidepulse doctor", sub)
		end)
	end,
})

tern.command({
	id = "resync",
	title = "tern-sidepulse: resync",
	icon = "sparkle",
	run = function(cx)
		drop_generation() -- fresh registration and a fresh complete snapshot
		run_helper("resync", {}, function(body, code, cx2)
			toast_result(cx2 or cx, "tern-sidepulse resync", body, code)
			request_flush()
		end)
	end,
})

tern.command({
	id = "disable",
	title = "tern-sidepulse: disable",
	icon = "sparkle",
	run = function(cx)
		drop_generation()
		run_helper("disable", {}, function(body, code, cx2)
			toast_result(cx2 or cx, "tern-sidepulse disabled", body, code)
		end)
	end,
})

tern.command({
	id = "enable",
	title = "tern-sidepulse: enable",
	icon = "sparkle",
	run = function(cx)
		drop_generation()
		run_helper("enable", {}, function(body, code, cx2)
			toast_result(cx2 or cx, "tern-sidepulse enabled", body, code)
			request_flush()
		end)
	end,
})

-- ---- bootstrap -------------------------------------------------------------------------------

local boot_tries = 0

local function bootstrap(cx: WindowCx?)
	if S.booted then
		return
	end
	if not cx then
		-- The timer's cx is optional: retry for a while rather than never booting; window_start can
		-- still boot a first window later.
		boot_tries += 1
		if boot_tries <= 40 then
			tern.timer(250, bootstrap)
		end
		return
	end
	S.booted = true
	local missing = {}
	if tern.runtime.os == "ios" then
		table.insert(missing, "processes")
	end
	-- Probing a member a Tern build lacks must not throw out of bootstrap and leave the window
	-- neither observing nor marked inert.
	local probes = {
		{ name = "cx.agents:list", present = function()
			return cx.agents and cx.agents.list
		end },
		{ name = "cx.hosts:list", present = function()
			return cx.hosts and cx.hosts.list
		end },
		{ name = "cx.session:surface", present = function()
			return cx.session and cx.session.surface
		end },
		{ name = "tern.process.run", present = function()
			return tern.process and tern.process.run
		end },
	}
	for _, probe in ipairs(probes) do
		local ok, present = pcall(probe.present)
		if not ok or not present then
			table.insert(missing, probe.name)
		end
	end
	if #missing > 0 then
		S.inert = "missing " .. table.concat(missing, ", ")
		tern.log.error("tern-sidepulse inert:", S.inert)
		return
	end
	local ok, key = pcall(function()
		return cx:window_key()
	end)
	S.window_key = if ok and type(key) == "string" then key else ""
	resolve_python()
	arm_recon()
	request_flush()
end

tern.timer(50, bootstrap) -- a reload runs the entry again but not window_start
tern.on("window_start", function(cx)
	bootstrap(cx)
end)
