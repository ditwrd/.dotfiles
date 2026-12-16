--!strict
-- Builds one model.Entry per terminal pane, joined with its tab and session.
-- Pane ids are opaque: they are only used as join keys and passed through.

local model = require("./model")

local M = {}

type Row = {
	entry: model.Entry,
	srank: number, -- session order in sessions()
	tpos: number, -- tab position within its session
	pidx: number, -- pane order in panes()
}

local function is_target(pane: any): boolean
	return not (pane.parked == true or pane.floating == true)
end

-- Pane id -> name of the remote host serving it. Local panes are absent, so a
-- local space keeps its plain name. panes()/tabs()/sessions() already list
-- every host's panes; only hosts:list() says which host owns a pane.
local function remote_host_of(cx: any): { [number]: string }
	local out: { [number]: string } = {}
	local ok, hosts = pcall(function(): { any }
		return cx.hosts:list()
	end)
	if not ok then
		return out
	end
	for _, h in ipairs(hosts) do
		if h.kind ~= "local" then
			for _, pid in ipairs((h.panes or {}) :: { number }) do
				out[pid] = tostring(h.name)
			end
		end
	end
	return out
end

local function text(v: any): string
	if type(v) == "string" then
		return v
	end
	return ""
end

-- Numbers only: tern.json.null and other non-numbers read as absent.
local function number_of(v: any): number?
	if type(v) == "number" then
		return v
	end
	return nil
end

type Launch = {
	command: string, -- launch command line, "" for typed shells
	exited: number?, -- exit status once the program has ended
}

-- Pane id -> launch info from cx.agents:list(), which covers agent blocks and
-- shells running omp on every host. Empty when the list is unavailable.
local function launch_of(cx: any): { [number]: Launch }
	local out: { [number]: Launch } = {}
	local ok, agents = pcall(function(): any
		return cx.agents:list()
	end)
	if not ok or type(agents) ~= "table" then
		return out
	end
	for _, a in ipairs(agents :: { any }) do
		if type(a) == "table" and type(a.pane) == "number" then
			out[a.pane] = { command = text(a.command), exited = number_of(a.exited) }
		end
	end
	return out
end

-- What runs in a pane: the running command line, else its launch command, else "".
local function command_of(pane: any, launched: Launch?): string
	if type(pane.running) == "table" then
		local line = text(pane.running.line)
		if line ~= "" then
			return line
		end
	end
	if launched then
		return launched.command
	end
	return ""
end

-- Exit status of the last command. Shown only for an idle pane whose last command failed.
local function last_status_of(pane: any): number?
	if type(pane.last) ~= "table" or pane.at_prompt ~= true or pane.busy == true then
		return nil
	end
	local status = number_of(pane.last.status)
	if status == nil or status == 0 then
		return nil
	end
	return status
end

-- Order: sessions() order, then tab position, then pane order. Panes whose tab or
-- session is unknown come last, in pane order.
function M.collect(cx: any): { model.Entry }
	local panes: { any } = cx.session:panes()
	local tabs: { any } = cx.session:tabs()
	local sessions: { any } = cx.session:sessions()

	local tab_by_id: { [number]: any } = {}
	for _, tab in ipairs(tabs) do
		tab_by_id[tab.id] = tab
	end

	local session_by_id: { [number]: any } = {}
	local session_rank: { [number]: number } = {}
	for rank, session in ipairs(sessions) do
		session_by_id[session.id] = session
		session_rank[session.id] = rank
	end

	local remote = remote_host_of(cx)
	local launch = launch_of(cx)

	local rows: { Row } = {}
	for pidx, pane in ipairs(panes) do
		if is_target(pane) then
			local tab = tab_by_id[pane.tab]
			local session = if tab then session_by_id[tab.session] else nil

			-- A remote space is named "<host> · <space>" so it never merges with a
			-- local or other-host space of the same name.
			local space = if session then text(session.name) else ""
			local host = remote[pane.pane]
			if host ~= nil then
				space = if space ~= "" then host .. " · " .. space else host
			end

			local launched = launch[pane.pane]
			local entry: model.Entry = {
				kind = "pane",
				id = "p:" .. tostring(pane.pane),
				pane = pane.pane,
				session = if tab then tab.session else nil,
				session_name = space,
				tab = pane.tab,
				position = if tab then number_of(tab.position) else nil,
				tab_title = if tab then text(tab.title) else "",
				cwd = text(pane.cwd),
				program = text(pane.program),
				title = text(pane.title),
				focused = pane.focused == true,
				busy = pane.busy == true,
				at_prompt = if type(pane.at_prompt) == "boolean" then pane.at_prompt else nil,
				command = command_of(pane, launched),
				last_status = last_status_of(pane),
				exited = if launched then launched.exited else nil,
				index = 0,
			}

			table.insert(rows, {
				entry = entry,
				srank = if tab then session_rank[tab.session] or math.huge else math.huge,
				tpos = if tab then number_of(tab.position) or math.huge else math.huge,
				pidx = pidx,
			})
		end
	end

	table.sort(rows, function(a: Row, b: Row): boolean
		if a.srank ~= b.srank then
			return a.srank < b.srank
		end
		if a.tpos ~= b.tpos then
			return a.tpos < b.tpos
		end
		return a.pidx < b.pidx
	end)

	local out: { model.Entry } = {}
	for i, row in ipairs(rows) do
		row.entry.index = i
		table.insert(out, row.entry)
	end
	return out
end

-- Session id of the focused pane's tab, or nil.
function M.current_session(cx: any): number?
	local focused = cx.session:focused()
	if focused == nil then
		return nil
	end
	local tab_id = cx.session:tab_of(focused)
	if tab_id == nil then
		return nil
	end
	for _, tab in ipairs(cx.session:tabs()) do
		if tab.id == tab_id then
			return tab.session
		end
	end
	return nil
end

return M
