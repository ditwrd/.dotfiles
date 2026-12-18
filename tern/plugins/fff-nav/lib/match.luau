--!strict
-- Query parsing, filtering and ranking for fff-nav.
--
-- The fuzzy part of a query is split on whitespace. Every token must match
-- model.haystack as an ordered subsequence, with no typos, and an entry survives
-- only if all tokens match. A token may match across fields of the haystack.
-- The entry score is the mean of its token scores. The matcher's score decides:
-- no word-start, basename or recency bonuses are added here.
--
-- Fuzzy order: pinned, score, recent, index.
-- Empty query order: previous pane, pinned, recent, session recent, index.
--
-- Hit.indices are 0-based char positions into model.haystack, merged across
-- tokens. The helper reports them that way; the Luau fallback converts its
-- 1-based byte positions to match. The fallback works on bytes, so it is exact
-- for ASCII only.
local model = require("./model")
local helper = require("./helper")
local once = require("./once")

local M = {}
M.NOT_INSTALLED = "helper not installed"

export type Parsed = { fuzzy: string, cwd: { string }, session: { string }, program: { string } }
export type Ctx = { previous_pane: number?, focused_key: string?, pins: { [string]: boolean }, recent: { [string]: number }, recent_sessions: { [string]: number } }
export type Hit = { entry: model.Entry, score: number, indices: { number }, exact: boolean }
export type Info = { fallback: boolean, reason: string? }
export type Options = { limit: number?, home: string? }

type ProcessResult = { status: number?, stdout: string?, stderr: string?, timed_out: boolean? }
type Runner = ({ string }, { stdin: string, timeout_ms: number }, (ProcessResult) -> ()) -> ()
type Scored = { hit: Hit, previous: boolean, pinned: boolean, recent: number, session_recent: number }
-- One token against one entry.
type TokenHit = { score: number, indices: { number }, exact: boolean }
-- Token results keyed by slot index.
type TokenMap = { [number]: TokenHit }
-- An entry prepared for matching: its haystack text.
type Slot = { entry: model.Entry, text: string }

local DEFAULT_LIMIT = 200
local HELPER_TIMEOUT_MS = 1500

local BOUNDARY: { [string]: boolean } = { [" "] = true, ["/"] = true, ["-"] = true, ["_"] = true, ["."] = true }

type Host = { json: { encode: (any) -> string, decode: (string) -> any }, process: { run: Runner } }

-- Test seam: replaces the tern table (json, process.run).
local host_override: Host? = nil

local function host(): Host
	if host_override then
		return host_override
	end
	return tern :: any
end

-- Test seam: replaces tern.process.run.
function M._set_runner(fn: Runner)
	host_override = {
		json = host().json,
		process = { run = fn },
	}
end

-- Test seam: replaces the whole tern table used by this module.
function M._set_host(h: Host)
	host_override = h
end

function M.parse_query(q: string): Parsed
	local parsed: Parsed = { fuzzy = "", cwd = {}, session = {}, program = {} }
	local words: { string } = {}
	for token in string.gmatch(string.lower(q), "%S+") do
		local sigil = string.sub(token, 1, 1)
		local value = string.sub(token, 2)
		if sigil == "/" or sigil == "@" or sigil == "!" then
			if value ~= "" then
				local bucket = if sigil == "/" then parsed.cwd elseif sigil == "@" then parsed.session else parsed.program
				table.insert(bucket, value)
			end
		else
			table.insert(words, token)
		end
	end
	parsed.fuzzy = table.concat(words, " ")
	return parsed
end

local function contains(haystack: string, needle: string): boolean
	return string.find(haystack, needle, 1, true) ~= nil
end

local function cwd_matches(e: model.Entry, needle: string, home: string?): boolean
	if contains(string.lower(e.cwd), needle) then
		return true
	end
	return home ~= nil and contains(string.lower(model.tilde(e.cwd, home)), needle)
end

local function passes(e: model.Entry, p: Parsed, home: string?): boolean
	if e.kind == "dir" and (#p.session > 0 or #p.program > 0) then
		return false
	end
	for _, needle in p.cwd do
		if not cwd_matches(e, needle, home) then
			return false
		end
	end
	for _, needle in p.session do
		if not contains(string.lower(e.session_name), needle) then
			return false
		end
	end
	for _, needle in p.program do
		if not contains(string.lower(e.program), needle) then
			return false
		end
	end
	return true
end

-- Prefix filters only. The fuzzy part is applied by rank.
function M.filter(entries: { model.Entry }, parsed: Parsed, home: string?): { model.Entry }
	local out: { model.Entry } = {}
	for _, e in entries do
		if passes(e, parsed, home) then
			table.insert(out, e)
		end
	end
	return out
end

-- Case-insensitive ordered-subsequence scorer. Returns nil when the query is
-- not a subsequence of text. Indices are 1-based byte positions.
function M.score_fallback(query: string, text: string): (number?, { number })
	local q = string.lower(query)
	local t = string.lower(text)
	local indices: { number } = {}
	local score = 0
	local prev: number? = nil
	local from = 1
	for qi = 1, #q do
		local at = string.find(t, string.sub(q, qi, qi), from, true)
		if at == nil then
			return nil, {}
		end
		local gain = 1
		if prev ~= nil then
			if at == prev + 1 then
				gain += 4
			else
				score -= at - prev - 1
			end
		end
		local before = if at == 1 then " " else string.sub(t, at - 1, at - 1)
		if BOUNDARY[before] then
			gain += 6
		end
		score += gain
		table.insert(indices, at)
		prev = at
		from = at + 1
	end
	return score, indices
end

local function scored(e: model.Entry, ctx: Ctx, hit: Hit, previous: boolean): Scored
	local key = model.pin_key(e)
	return {
		hit = hit,
		previous = previous,
		pinned = ctx.pins[key] == true,
		recent = ctx.recent[key] or 0,
		session_recent = ctx.recent_sessions[e.session_name] or 0,
	}
end

-- Fuzzy queries: pinned, score, recent, index.
local function sort_by_score(list: { Scored })
	table.sort(list, function(a: Scored, b: Scored): boolean
		if a.pinned ~= b.pinned then
			return a.pinned
		end
		if a.hit.score ~= b.hit.score then
			return a.hit.score > b.hit.score
		end
		if a.recent ~= b.recent then
			return a.recent > b.recent
		end
		return a.hit.entry.index < b.hit.entry.index
	end)
end

-- Empty queries: previous, pinned, recent, session recent, index.
local function sort_empty(list: { Scored })
	table.sort(list, function(a: Scored, b: Scored): boolean
		if a.previous ~= b.previous then
			return a.previous
		end
		if a.pinned ~= b.pinned then
			return a.pinned
		end
		if a.recent ~= b.recent then
			return a.recent > b.recent
		end
		if a.session_recent ~= b.session_recent then
			return a.session_recent > b.session_recent
		end
		return a.hit.entry.index < b.hit.entry.index
	end)
end

local function to_hits(list: { Scored }, limit: number): { Hit }
	local hits: { Hit } = {}
	for i = 1, math.min(#list, limit) do
		hits[i] = list[i].hit
	end
	return hits
end

local function empty_query_list(filtered: { model.Entry }, ctx: Ctx): { Scored }
	local list: { Scored } = {}
	for _, e in filtered do
		local hit: Hit = { entry = e, score = 0, indices = {}, exact = false }
		local previous = ctx.previous_pane ~= nil and e.pane == ctx.previous_pane
		table.insert(list, scored(e, ctx, hit, previous))
	end
	sort_empty(list)
	return list
end

local function split_tokens(fuzzy: string): { string }
	local out: { string } = {}
	for tok in string.gmatch(fuzzy, "%S+") do
		table.insert(out, tok)
	end
	return out
end

-- Fallback token results: the scorer's subsequence match on each entry's text.
local function fallback_map(slots: { Slot }, tok: string): TokenMap
	local map: TokenMap = {}
	for i, slot in slots do
		local raw, at = M.score_fallback(tok, slot.text)
		if raw ~= nil then
			local indices: { number } = {}
			for j, pos in at do
				indices[j] = pos - 1
			end
			map[i] = { score = raw, indices = indices, exact = contains(slot.text, tok) }
		end
	end
	return map
end

-- Helper token results. Throws on malformed output or an unknown id; the
-- caller falls back. A token may not tolerate typos, so a hit must carry one
-- index per char of the token. Anything else is dropped.
local function helper_map(stdout: string, slot_of: { [string]: number }, tok: string): TokenMap
	local data: any = host().json.decode(stdout)
	local chars = utf8.len(tok) or #tok
	local map: TokenMap = {}
	for _, h in data.hits do
		local id: string = h.id
		local si = slot_of[id]
		if si == nil then
			error("unknown id " .. id)
		end
		local indices: { number } = h.indices
		if #indices == chars then
			map[si] = { score = h.score, indices = indices, exact = h.exact == true }
		end
	end
	return map
end

-- An entry's score is the mean of its token scores. It survives only if every
-- token matched. Highlights are the union of the token indices.
local function combine(slots: { Slot }, maps: { TokenMap }, ctx: Ctx): { Scored }
	local list: { Scored } = {}
	for i, slot in slots do
		local total = 0
		local exact = true
		local marks: { [number]: boolean } = {}
		local all = true
		for _, map in maps do
			local th = map[i]
			if th == nil then
				all = false
				break
			end
			total += th.score
			exact = exact and th.exact
			for _, p in th.indices do
				marks[p] = true
			end
		end
		if all then
			local indices: { number } = {}
			for p in pairs(marks) do
				table.insert(indices, p)
			end
			table.sort(indices)
			local hit: Hit = { entry = slot.entry, score = total / #maps, indices = indices, exact = exact }
			table.insert(list, scored(slot.entry, ctx, hit, false))
		end
	end
	sort_by_score(list)
	return list
end

function M.rank(
	entries: { model.Entry },
	query: string,
	ctx: Ctx,
	opts: Options,
	cb: (hits: { Hit }, info: Info) -> ()
)
	local parsed = M.parse_query(query)
	local filtered = M.filter(entries, parsed, opts.home)
	local limit = opts.limit or DEFAULT_LIMIT

	if parsed.fuzzy == "" then
		cb(to_hits(empty_query_list(filtered, ctx), limit), { fallback = false })
		return
	end
	if #filtered == 0 then
		cb({}, { fallback = false })
		return
	end

	local tokens = split_tokens(parsed.fuzzy)
	local slots: { Slot } = {}
	for i, e in filtered do
		slots[i] = { entry = e, text = model.haystack(e, opts.home) }
	end

	local job = once.new()
	local function deliver(list: { Scored }, info: Info)
		once.settle(job)
		cb(to_hits(list, limit), info)
	end
	local function fall_back(reason: string)
		local maps: { TokenMap } = {}
		for ti, tok in tokens do
			maps[ti] = fallback_map(slots, tok)
		end
		deliver(combine(slots, maps, ctx), { fallback = true, reason = reason })
	end

	local bin = helper.path()
	if bin == nil then
		fall_back(M.NOT_INSTALLED)
		return
	end

	local slot_of: { [string]: number } = {}
	local items: { { id: string, text: string } } = {}
	for i, slot in slots do
		slot_of[slot.entry.id] = i
		table.insert(items, { id = slot.entry.id, text = slot.text })
	end

	-- One helper call per token, all issued up front. The last reply combines.
	local maps: { TokenMap } = {}
	local pending = #tokens
	local function on_result(ti: number, tok: string, result: ProcessResult)
		if once.is_settled(job) then
			return
		end
		if result.timed_out then
			fall_back("helper timed out")
			return
		end
		if result.status ~= 0 then
			fall_back("helper exited with status " .. tostring(result.status))
			return
		end
		local ok, map = pcall(helper_map, result.stdout or "", slot_of, tok)
		if not ok then
			fall_back("bad helper output: " .. tostring(map))
			return
		end
		maps[ti] = map
		pending -= 1
		if pending == 0 then
			deliver(combine(slots, maps, ctx), { fallback = false })
		end
	end

	-- pcall covers a missing binary (tern.process.run raises at the call).
	-- Once cb has run, a failure must surface, not trigger a second cb.
	local ok, err = pcall(function()
		for ti, tok in tokens do
			if once.is_settled(job) then
				return
			end
			local body = host().json.encode({
				query = tok,
				max_typos = 0,
				limit = #items,
				items = items,
			})
			host().process.run({ bin }, { stdin = body, timeout_ms = HELPER_TIMEOUT_MS }, function(r)
				on_result(ti, tok, r)
			end)
		end
	end)
	if not ok then
		if once.is_settled(job) then
			error(err, 0)
		end
		fall_back("helper unavailable: " .. tostring(err))
	end
end

return M
