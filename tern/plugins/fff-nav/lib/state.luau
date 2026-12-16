--!strict
-- Navigator state, kept in tern.kv: the previous pane, pinned entries and
-- the recency of each navigation. Pins and recency are keyed by
-- model.pin_key, never by pane id, because pane ids do not survive a restart.

local M = {}

export type Previous = { pane: number, key: string }

function M.get_previous(): Previous?
	local value: Previous? = tern.kv.get("previous")
	return value
end

function M.set_previous(pane: number, key: string)
	tern.kv.set("previous", { pane = pane, key = key })
end

function M.clear_previous()
	tern.kv.set("previous", nil)
end

function M.pins(): { [string]: boolean }
	local value: { [string]: boolean }? = tern.kv.get("pins")
	return value or {}
end

function M.toggle_pin(key: string): boolean
	local pins = M.pins()
	if pins[key] then
		pins[key] = nil
	else
		pins[key] = true
	end
	tern.kv.set("pins", pins)
	return pins[key] == true
end

local RECENT_CAP = 200
local FOCUS_SEQ_KEY = "focus_seq"

function M.recent(): { [string]: number }
	local value: { [string]: number }? = tern.kv.get("recent")
	return value or {}
end

function M.recent_sessions(): { [string]: number }
	local value: { [string]: number }? = tern.kv.get("recent_sessions")
	return value or {}
end

local function top_value(map: { [string]: number }): number
	local top = 0
	for _, n in map do
		if n > top then
			top = n
		end
	end
	return top
end

-- Keeps the `cap` largest values. The maps are small, so sorting is cheap.
local function prune(map: { [string]: number }, cap: number)
	local keys: { string } = {}
	for key in map do
		table.insert(keys, key)
	end
	if #keys <= cap then
		return
	end
	table.sort(keys, function(a: string, b: string): boolean
		return map[a] > map[b]
	end)
	for i = cap + 1, #keys do
		map[keys[i]] = nil
	end
end

-- Each bump stores one more than the largest counter seen, so the order is
-- increasing without reading the clock. The sequence is also stored, so the
-- order survives pruning.
local function bump(key: string, session: string?)
	local recent = M.recent()
	local sessions = M.recent_sessions()
	local seq: number = tern.kv.get(FOCUS_SEQ_KEY) or 0
	seq = math.max(seq, top_value(recent), top_value(sessions)) + 1
	recent[key] = seq
	if session ~= nil and session ~= "" then
		sessions[session] = seq
	end
	prune(recent, RECENT_CAP)
	prune(sessions, RECENT_CAP)
	tern.kv.set("recent", recent)
	tern.kv.set("recent_sessions", sessions)
	tern.kv.set(FOCUS_SEQ_KEY, seq)
end

-- Records a focus on a pane (key is model.pin_key) and on its space. Called
-- for every focus change, native or ours. An empty session is not recorded.
function M.note_focus(key: string, session: string)
	bump(key, session)
end

function M.touch_recent(key: string)
	bump(key, nil)
end

return M
