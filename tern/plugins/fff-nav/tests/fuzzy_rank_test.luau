--!strict
-- Run from repo root: mise exec -- luau tests/fuzzy_rank_test.luau
-- Token semantics of match.rank. A fake helper records each request and
-- answers with greedy subsequence matches. Requests carry max_typos 0, so
-- the fake skips nothing.
local match = require("../lib/match")
local model = require("../lib/model")
local helper = require("../lib/helper")

local plugin_dir = "/fake/plugin"
helper._set_host({
	fs = {
		exists = function(p: string): boolean
			return p == plugin_dir .. "/bin/fff-nav-match"
		end,
		mkdir = function(_p: string) end,
		remove = function(_p: string) end,
	},
	process = {
		run = function(_argv: any, _opts: any, _cb: any)
			error("helper install must not run in match tests")
		end,
	},
	plugin = { dir = plugin_dir, data = "/fake/data" },
	now = function(): number
		return 0
	end,
})

local seq = 0
local function next_key(prefix: string): string
	seq += 1
	return prefix .. tostring(seq)
end

-- encode stores each request under a key; decode returns the reply for it.
local sent: { [string]: any } = {}
local replies: { [string]: any } = {}
match._set_host({
	json = {
		encode = function(v: any): string
			local k = next_key("req")
			sent[k] = v
			return k
		end,
		decode = function(s: string): any
			local v = replies[s]
			if v == nil then
				error("no reply for " .. s)
			end
			return v
		end,
	},
	process = {
		run = function(_argv: any, _opts: any, _cb: any)
			error("real process.run must not be used in tests")
		end,
	},
})

-- 0-based char indices of `needle` greedily matched in `text`, skipping at
-- most `max_typos` needle chars. nil when more are skipped or nothing matched.
local function greedy(needle: string, text: string, max_typos: number): { number }?
	local out: { number } = {}
	local pos = 1
	local typos = 0
	for i = 1, #needle do
		local at = string.find(text, string.sub(needle, i, i), pos, true)
		if at == nil then
			typos += 1
			if typos > max_typos then
				return nil
			end
		else
			table.insert(out, at - 1)
			pos = at + 1
		end
	end
	if #out == 0 then
		return nil
	end
	return out
end

local function fake_hits(req: any): { any }
	local hits: { any } = {}
	for _, item in req.items do
		local idx = greedy(req.query, item.text, req.max_typos)
		if idx ~= nil then
			table.insert(hits, { id = item.id, score = 10 * #idx, indices = idx, exact = false })
		end
	end
	return hits
end

local responder: (any) -> { any } = fake_hits
local reqs_seen: { any } = {}

match._set_runner(function(_argv, opts, cb)
	local req = sent[opts.stdin]
	if req == nil then
		error("runner got an unknown request")
	end
	table.insert(reqs_seen, req)
	local k = next_key("resp")
	replies[k] = { hits = responder(req) }
	cb({ status = 0, stdout = k, stderr = "", timed_out = false })
end)

local failures = 0
local function check(name: string, cond: boolean, detail: string?)
	if not cond then
		failures += 1
		print("FAIL: " .. name .. (if detail then " (" .. detail .. ")" else ""))
	end
end

local function eq(name: string, got: any, want: any)
	check(name, got == want, "got " .. tostring(got) .. " want " .. tostring(want))
end

local function join(t: { string }): string
	return table.concat(t, ",")
end

local function join_nums(t: { number }): string
	local out: { string } = {}
	for i, n in t do
		out[i] = tostring(n)
	end
	return table.concat(out, ",")
end

local function ids(hits: { any }): { string }
	local out: { string } = {}
	for _, h in hits do
		table.insert(out, h.entry.id)
	end
	table.sort(out)
	return out
end

local function by_id(hits: { any }): { [string]: any }
	local m: { [string]: any } = {}
	for _, h in hits do
		m[h.entry.id] = h
	end
	return m
end

local function entry(over: { [string]: any }): model.Entry
	local e: model.Entry = {
		kind = "pane",
		command = "",
		id = "",
		pane = 0,
		session = 1,
		session_name = "",
		tab = 1,
		position = 1,
		tab_title = "",
		cwd = "",
		program = "",
		title = "",
		focused = false,
		busy = false,
		index = 0,
	}
	for k, v in over do
		(e :: any)[k] = v
	end
	e.id = if e.kind == "dir" then "d:" .. e.cwd else "p:" .. tostring(e.pane)
	return e
end

-- Runs match.rank synchronously. Returns hits, info, and the helper requests.
-- ctx_over replaces the default ctx fields (pins, recent, recent_sessions).
local function rank(entries: { model.Entry }, query: string, ctx_over: { [string]: any }?): ({ any }, any, { any })
	reqs_seen = {}
	local ctx: { [string]: any } = { pins = {}, recent = {}, recent_sessions = {} }
	if ctx_over ~= nil then
		for k, v in ctx_over do
			ctx[k] = v
		end
	end
	local out: { any } = {}
	local info: any = nil
	match.rank(entries, query, ctx :: any, { home = "/home/u" }, function(hits, i)
		out = hits
		info = i
	end)
	return out, info, reqs_seen
end

local A = entry({ pane = 1, session_name = "work-x", cwd = "/home/u/projects/work-x/jarvis-platform", program = "zsh" })
local B = entry({ pane = 2, session_name = "work-x", cwd = "/home/u/projects/work-x/jarvis-api", program = "zsh" })
local C = entry({ kind = "dir", cwd = "/home/u/projects/work-x/platform-tools" })

-- AND semantics: a token that matches nothing drops the entry. Dir entries
-- go through the same path as panes.
do
	local hits, info = rank({ A, B, C }, "jr pl")
	eq("and: helper path", info.fallback, false)
	eq("and: survivors", join(ids(hits)), "d:/home/u/projects/work-x/platform-tools,p:1")
end

-- Token order does not change the result.
do
	local h1 = rank({ A, B, C }, "jr pl")
	local h2 = rank({ A, B, C }, "pl jr")
	eq("order: same survivors", join(ids(h1)), join(ids(h2)))
	local m2 = by_id(h2)
	for _, h in h1 do
		local o = m2[h.entry.id]
		check("order: " .. h.entry.id .. " present in reversed query", o ~= nil)
		if o ~= nil then
			eq("order: score " .. h.entry.id, h.score, o.score)
			eq("order: indices " .. h.entry.id, join_nums(h.indices), join_nums(o.indices))
		end
	end
end

-- A token may match across fields: "b" from the session, "c" from the cwd.
-- The order of the chars is still enforced.
do
	local S = entry({ pane = 5, session_name = "ab", cwd = "/w/cd" })
	eq("cross-field: token spans session and cwd", #rank({ S }, "bc"), 1)
	eq("cross-field: char order kept", #rank({ S }, "cb"), 0)
end

-- No typo tolerance: every request asks for max_typos 0, and a miss rejects.
do
	local S = entry({ pane = 6, cwd = "/w/qwe" })
	for _, tok in { "qwe", "qwer", "qwerty", "qwertyuiop" } do
		local _, _, reqs = rank({ S }, tok)
		eq("no typos: request " .. tok, reqs[1].max_typos, 0)
	end

	local Q1 = entry({ pane = 7, cwd = "/w/qwery" })
	eq("typo: 6-char token, one miss, rejected", #rank({ Q1 }, "qwerty"), 0)
	local Q2 = entry({ pane = 8, cwd = "/w/qwrxy" })
	eq("typo: 6-char token, two misses, rejected", #rank({ Q2 }, "qwerty"), 0)
	local Q4 = entry({ pane = 10, cwd = "/w/abxd" })
	eq("typo: 4-char token, one miss, rejected", #rank({ Q4 }, "abcd"), 0)
	local Q5 = entry({ pane = 11, cwd = "/w/xqwerty" })
	eq("subsequence: chars in order accepted", #rank({ Q5 }, "qwerty"), 1)
end

-- The helper's claim is checked too: 4 of 6 chars is short of the budget.
do
	local R = entry({ pane = 11, cwd = "/w/rust-playground" })
	responder = function(_req: any): { any }
		return { { id = "p:11", score = 50, indices = { 0, 1, 2, 3 }, exact = false } }
	end
	local hits = rank({ R }, "claude")
	responder = fake_hits
	eq("guard: claude vs rust-playground", #hits, 0)
end

-- Each request carries one token, never a needle with a space.
do
	local _, _, reqs = rank({ A, B, C }, "jr   pl")
	eq("needle: request count", #reqs, 2)
	eq("needle: first token", reqs[1].query, "jr")
	eq("needle: second token", reqs[2].query, "pl")
	for _, r in reqs do
		check("needle: no space in " .. r.query, string.find(r.query, " ", 1, true) == nil)
	end
end

-- Highlights are the union of the token indices, ascending, no duplicates.
do
	local J = entry({ pane = 12, cwd = "/w/jarvis-platform" })
	local ja = rank({ J }, "ja")
	local ar = rank({ J }, "ar")
	local both = rank({ J }, "ja ar")
	eq("union: survivor count", #both, 1)
	if #both == 1 then
		local seen: { [number]: boolean } = {}
		for _, h in ja do
			for _, p in h.indices do
				seen[p] = true
			end
		end
		for _, h in ar do
			for _, p in h.indices do
				seen[p] = true
			end
		end
		local want: { number } = {}
		for p in pairs(seen) do
			table.insert(want, p)
		end
		table.sort(want)
		eq("union: indices", join_nums(both[1].indices), join_nums(want))
		for i = 2, #both[1].indices do
			check("union: ascending and unique", both[1].indices[i - 1] < both[1].indices[i])
		end
	end
end

-- Entry score is the mean of the token scores.
do
	local sj = rank({ A }, "jr")[1].score
	local sp = rank({ A }, "pl")[1].score
	local both = rank({ A }, "jr pl")[1].score
	eq("mean: entry score", both, (sj + sp) / 2)
end

-- Every request is one token with no typos, and carries no basename items.
do
	local _, _, reqs = rank({ A, B, C }, "jr")
	eq("request: max_typos 0", reqs[1].max_typos, 0)
	for _, item in reqs[1].items do
		check("request: no basename item " .. item.id, string.sub(item.id, 1, 2) ~= "b:")
	end
end

-- Scores come from a fixed table keyed by entry id. Queries are one char.
local function scores_by_id(m: { [string]: number }): (any) -> { any }
	return function(req: any): { any }
		local hits: { any } = {}
		for _, item in req.items do
			local s = m[item.id]
			if s ~= nil then
				table.insert(hits, { id = item.id, score = s, indices = { 0 }, exact = false })
			end
		end
		return hits
	end
end

-- Equal scores: pinned first, then recent, then index.
do
	local X = entry({ pane = 21, session_name = "x", cwd = "/o/x", index = 0 })
	local Y = entry({ pane = 22, session_name = "y", cwd = "/o/y", index = 1 })
	local Z = entry({ pane = 23, session_name = "z", cwd = "/o/z", index = 2 })
	responder = scores_by_id({ ["p:21"] = 10, ["p:22"] = 10, ["p:23"] = 10 })
	local hits = rank({ X, Y, Z }, "a", { pins = { [model.pin_key(Z)] = true }, recent = { [model.pin_key(Y)] = 5 }, recent_sessions = {} })
	eq("tie: pinned first", hits[1] and hits[1].entry.pane, 23)
	eq("tie: recent second", hits[2] and hits[2].entry.pane, 22)
	eq("tie: index last", hits[3] and hits[3].entry.pane, 21)
	responder = fake_hits
end

-- A recent entry with a lower score stays below a higher score.
do
	local X = entry({ pane = 21, session_name = "x", cwd = "/o/x", index = 1 })
	local Y = entry({ pane = 22, session_name = "y", cwd = "/o/y", index = 0 })
	responder = scores_by_id({ ["p:21"] = 20, ["p:22"] = 10 })
	local hits = rank({ X, Y }, "a", { recent = { [model.pin_key(Y)] = 9 } })
	eq("recent lower score stays below", hits[1] and hits[1].entry.pane, 21)
	responder = fake_hits
end

if failures == 0 then
	print("ok")
else
	print("failures: " .. tostring(failures))
	error("fuzzy rank tests failed")
end
