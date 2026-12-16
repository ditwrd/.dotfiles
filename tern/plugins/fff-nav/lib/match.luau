--!strict
-- Query parsing, filtering and ranking for fff-nav.
--
-- The fuzzy part of a query is split on whitespace. Each token is matched on
-- its own against model.haystack (one helper call per token, or the Luau
-- fallback scorer), and an entry survives only if every token matches.
--
-- Hit.indices are 0-based char positions into model.haystack, merged across
-- tokens. The helper reports them that way; the Luau fallback converts its
-- 1-based positions to match. The fallback works on bytes, so it is exact for
-- ASCII only.
local model = require("./model")
local helper = require("./helper")

local M = {}
M.NOT_INSTALLED = "helper not installed"

export type Parsed = { fuzzy: string, cwd: { string }, session: { string }, program: { string } }
export type Ctx = { previous_pane: number?, focused_key: string?, pins: { [string]: boolean }, recent: { [string]: number }, recent_sessions: { [string]: number } }
export type Hit = { entry: model.Entry, score: number, indices: { number }, exact: boolean }
export type Info = { fallback: boolean, reason: string? }
export type Options = { max_typos: number?, limit: number?, home: string? }

type ProcessResult = { status: number?, stdout: string?, stderr: string?, timed_out: boolean? }
type Runner = ({ string }, { stdin: string, timeout_ms: number }, (ProcessResult) -> ()) -> ()
type Scored = { hit: Hit, previous: boolean, pinned: boolean, focused: boolean, recent: number, session_recent: number, adjusted: number, base_len: number }
-- One token against one entry. The score already includes the token bonuses.
type TokenHit = { score: number, indices: { number }, exact: boolean, in_base: boolean }
-- Token results keyed by slot index.
type TokenMap = { [number]: TokenHit }
-- An entry prepared for matching: its haystack, the codepoints of that text,
-- and the 0-based char range [base_from, base_to) of the cwd basename.
type Slot = { entry: model.Entry, text: string, cps: { number }, base_from: number?, base_to: number?, base_text: string? }

local DEFAULT_LIMIT = 200
local HELPER_TIMEOUT_MS = 1500
local BOUNDARY_BONUS = 12
local BASENAME_BONUS = 20

-- Typos tolerated by token length: none up to 3 chars, one up to 6, two beyond.
local function typos_for(len: number): number
	if len <= 3 then
		return 0
	elseif len <= 6 then
		return 1
	end
	return 2
end

-- Typo budget for one token. opts.max_typos caps it, and a token never
-- tolerates more than len - 2 typos.
local function budget(len: number, cap: number?): number
	local b = typos_for(len)
	if cap ~= nil and cap < b then
		b = cap
	end
	return math.min(b, math.max(len - 2, 0))
end

local BOUNDARY: { [string]: boolean } = { [" "] = true, ["/"] = true, ["-"] = true, ["_"] = true, ["."] = true }
-- Codepoints that start a word for the token boundary bonus.
local WORD_START: { [number]: boolean } = {}
for _, c in { " ", "-", "_", ".", "/", ":", "+" } do
	WORD_START[string.byte(c)] = true
end
local SPACE = 32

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

-- Recency boosts added to fuzzy scores. Frizbee scores are about 16 per
-- matched char, so a pane boost of 45 is worth about three chars. Each step
-- back in recency multiplies the boost by its decay. The focused pane takes
-- FOCUS_DEMOTE off instead of a boost: it is where the user already is, but it
-- still shows, and an exact match elsewhere beats it.
local PANE_BONUS = 45
local PANE_DECAY = 0.85
local FOCUS_DEMOTE = 30

local function scored(e: model.Entry, ctx: Ctx, hit: Hit, previous: boolean): Scored
	local key = model.pin_key(e)
	return {
		hit = hit,
		previous = previous,
		pinned = ctx.pins[key] == true,
		focused = e.focused,
		recent = ctx.recent[key] or 0,
		session_recent = ctx.recent_sessions[e.session_name] or 0,
		adjusted = hit.score,
		base_len = #model.basename(e.cwd),
	}
end

-- Maps each positive counter to its rank: 0 for the largest, then 1, and so on.
local function rank_map(values: { number }): { [number]: number }
	table.sort(values, function(a: number, b: number): boolean
		return a > b
	end)
	local ranks: { [number]: number } = {}
	local next_rank = 0
	for _, v in values do
		if v > 0 and ranks[v] == nil then
			ranks[v] = next_rank
			next_rank += 1
		end
	end
	return ranks
end

-- Adds the pane boost and the focus demotion to adjusted. Ranks run over every
-- pane in ctx.recent except the focused one, so a pane's boost does not depend
-- on what else matched or on where the focused pane sits in recency.
local function apply_recency(list: { Scored }, ctx: Ctx)
	local values: { number } = {}
	for key, n in ctx.recent do
		if key ~= ctx.focused_key then
			table.insert(values, n)
		end
	end
	local ranks = rank_map(values)
	for _, s in list do
		if s.focused then
			s.adjusted -= FOCUS_DEMOTE
		else
			local rank = ranks[s.recent]
			if rank ~= nil then
				s.adjusted += PANE_BONUS * PANE_DECAY ^ rank
			end
		end
	end
end

-- Fuzzy queries: pinned, adjusted score, recent, index.
-- Empty queries: previous, pinned, recent, session recent, index.
local function sort_scored(list: { Scored }, by_score: boolean)
	table.sort(list, function(a: Scored, b: Scored): boolean
		if by_score then
			if a.pinned ~= b.pinned then
				return a.pinned
			end
			if a.adjusted ~= b.adjusted then
				return a.adjusted > b.adjusted
			end
			-- Equal scores: the shorter directory name is the tighter match.
			if a.base_len ~= b.base_len then
				return a.base_len < b.base_len
			end
		else
			if a.previous ~= b.previous then
				return a.previous
			end
			if a.pinned ~= b.pinned then
				return a.pinned
			end
		end
		if a.recent ~= b.recent then
			return a.recent > b.recent
		end
		if not by_score and a.session_recent ~= b.session_recent then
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
	sort_scored(list, false)
	return list
end

local function split_tokens(fuzzy: string): { string }
	local out: { string } = {}
	for tok in string.gmatch(fuzzy, "%S+") do
		table.insert(out, tok)
	end
	return out
end

local function codepoints(s: string): { number }
	local out: { number } = {}
	if utf8.len(s) == nil then
		for i = 1, #s do
			out[i] = string.byte(s, i)
		end
		return out
	end
	for _, c in utf8.codes(s) do
		table.insert(out, c)
	end
	return out
end

-- Char range of the cwd basename inside model.haystack. The haystack ends with
-- `<basename> <tilde-cwd>`, both lowercased. Luau's lower() keeps byte length,
-- so these counts line up with the char positions the helper reports.
local function basename_range(e: model.Entry, n: number, home: string?): (number?, number?)
	if e.cwd == "" then
		return nil, nil
	end
	local base = string.lower(model.basename(e.cwd))
	local tail = string.lower(model.tilde(e.cwd, home))
	local nbase = utf8.len(base) or #base
	local ntail = utf8.len(tail) or #tail
	local from = n - ntail - 1 - nbase
	if from < 0 then
		return nil, nil
	end
	return from, from + nbase
end

-- Text of the 0-based char range [from, to) of cps.
local function chars(cps: { number }, from: number, to: number): string
	local out: { string } = {}
	for k = from + 1, to do
		table.insert(out, utf8.char(cps[k]))
	end
	return table.concat(out)
end

local function build_slots(filtered: { model.Entry }, home: string?): { Slot }
	local slots: { Slot } = {}
	for i, e in filtered do
		local text = model.haystack(e, home)
		local cps = codepoints(text)
		local from, to = basename_range(e, #cps, home)
		local base_text: string? = nil
		if from ~= nil and to ~= nil and to > from and utf8.len(text) ~= nil then
			base_text = chars(cps, from, to)
		end
		slots[i] = { entry = e, text = text, cps = cps, base_from = from, base_to = to, base_text = base_text }
	end
	return slots
end

-- Checks one token's match against its slot and scores it. indices are 0-based
-- char positions in ascending order. Returns nil when the match is rejected.
-- The score adds the word-start bonus, and the basename bonus when every
-- matched char lies inside the cwd basename.
local function token_hit(slot: Slot, len: number, typos: number, raw: number, indices: { number }, exact: boolean): TokenHit?
	if #indices == 0 or #indices < len - typos then
		return nil
	end
	local cps = slot.cps
	-- A token matches inside one field. A space between two matched chars means
	-- the match crossed a field boundary.
	for i = 2, #indices do
		for p = indices[i - 1] + 1, indices[i] - 1 do
			if cps[p + 1] == SPACE then
				return nil
			end
		end
	end
	local score = raw
	local first = indices[1]
	-- cps is 1-based, so cps[first] is the char just before the first match.
	if first == 0 or WORD_START[cps[first]] then
		score += BOUNDARY_BONUS
	end
	local in_base = false
	local bf, bt = slot.base_from, slot.base_to
	if bf ~= nil and bt ~= nil then
		in_base = true
		for _, p in indices do
			if p < bf or p >= bt then
				in_base = false
				break
			end
		end
	end
	if in_base then
		score += BASENAME_BONUS
	end
	return { score = score, indices = indices, exact = exact, in_base = in_base }
end

-- Keeps the higher-scoring candidate for a slot. On a tie, a basename match wins.
local function keep_best(map: TokenMap, si: number, th: TokenHit)
	local cur = map[si]
	if cur == nil or th.score > cur.score or (th.score == cur.score and th.in_base and not cur.in_base) then
		map[si] = th
	end
end

-- One fallback candidate: tok as a subsequence of text. offset shifts the
-- positions into the full haystack.
local function fallback_candidate(slot: Slot, tok: string, text: string, offset: number): TokenHit?
	local raw, at = M.score_fallback(tok, text)
	if raw == nil then
		return nil
	end
	local indices: { number } = {}
	for j, pos in at do
		indices[j] = pos - 1 + offset
	end
	return token_hit(slot, #tok, 0, raw, indices, contains(text, tok))
end

-- Fallback token results: exact subsequence, so no typos.
local function fallback_map(slots: { Slot }, tok: string): TokenMap
	local map: TokenMap = {}
	for i, slot in slots do
		local th = fallback_candidate(slot, tok, slot.text, 0)
		if th ~= nil then
			map[i] = th
		end
		if slot.base_text ~= nil and slot.base_from ~= nil then
			local bh = fallback_candidate(slot, tok, slot.base_text, slot.base_from)
			if bh ~= nil then
				keep_best(map, i, bh)
			end
		end
	end
	return map
end

-- Helper token results: best occurrence, basename or full haystack.
-- Throws on malformed output or an unknown id; the caller falls back.
local function helper_map(stdout: string, slot_of: { [string]: number }, slots: { Slot }, tok: string, cap: number?): TokenMap
	local data: any = host().json.decode(stdout)
	local typos = budget(#tok, cap)
	local map: TokenMap = {}
	for _, h in data.hits do
		local id: string = h.id
		local on_base = string.sub(id, 1, 2) == "b:"
		local key = if on_base then string.sub(id, 3) else id
		local si = slot_of[key]
		if si == nil then
			error("unknown id " .. id)
		end
		local slot = slots[si]
		local indices: { number } = h.indices
		if on_base then
			local from = slot.base_from
			if from == nil then
				error("basename hit without basename " .. id)
			end
			local shifted: { number } = {}
			for j, p in indices do
				shifted[j] = p + from
			end
			indices = shifted
		end
		local th = token_hit(slot, #tok, typos, h.score, indices, h.exact == true)
		if th ~= nil then
			keep_best(map, si, th)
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
	local slots = build_slots(filtered, opts.home)

	local done = false
	local function deliver(list: { Scored }, info: Info)
		done = true
		cb(to_hits(list, limit), info)
	end
	local function fall_back(reason: string)
		local maps: { TokenMap } = {}
		for ti, tok in tokens do
			maps[ti] = fallback_map(slots, tok)
		end
		local list = combine(slots, maps, ctx)
		apply_recency(list, ctx)
		sort_scored(list, true)
		deliver(list, { fallback = true, reason = reason })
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
		if slot.base_text ~= nil then
			table.insert(items, { id = "b:" .. slot.entry.id, text = slot.base_text })
		end
	end

	-- One helper call per token, all issued up front. The last reply combines.
	local maps: { TokenMap } = {}
	local pending = #tokens
	local function on_result(ti: number, tok: string, result: ProcessResult)
		if done then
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
		local ok, map = pcall(helper_map, result.stdout or "", slot_of, slots, tok, opts.max_typos)
		if not ok then
			fall_back("bad helper output: " .. tostring(map))
			return
		end
		maps[ti] = map
		pending -= 1
		if pending == 0 then
			local list = combine(slots, maps, ctx)
			apply_recency(list, ctx)
			sort_scored(list, true)
			deliver(list, { fallback = false })
		end
	end

	-- pcall covers a missing binary (tern.process.run raises at the call).
	-- Once cb has run, a failure must surface, not trigger a second cb.
	local ok, err = pcall(function()
		for ti, tok in tokens do
			if done then
				return
			end
			local body = host().json.encode({
				query = tok,
				max_typos = budget(#tok, opts.max_typos),
				limit = #items,
				items = items,
			})
			host().process.run({ bin }, { stdin = body, timeout_ms = HELPER_TIMEOUT_MS }, function(r)
				on_result(ti, tok, r)
			end)
		end
	end)
	if not ok then
		if done then
			error(err, 0)
		end
		fall_back("helper unavailable: " .. tostring(err))
	end
end

return M
