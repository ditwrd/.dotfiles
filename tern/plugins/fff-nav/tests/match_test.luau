--!strict
-- Run from repo root: mise exec -- luau tests/match_test.luau

local canned: { [string]: any } = {}
local plugin_dir = "/fake/plugin"

-- The luau CLI sandboxes each module's globals, so the stub goes through
-- match._set_host instead of a global `tern`.
local match = require("../lib/match")
local model = require("../lib/model")
local helper = require("../lib/helper")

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
match._set_host({
	json = {
		encode = function(_v: any): string
			return "{}"
		end,
		decode = function(s: string): any
			local v = canned[s]
			if v == nil then
				error("no canned json for " .. s)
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

local function entry(over: { [string]: any }): model.Entry
	local e: model.Entry = {
		kind = "pane",
		command = "",
		id = "p:" .. tostring(over.pane or 0),
		pane = 0,
		session = 1,
		session_name = "",
		tab = 1,
		position = 1,
		tab_title = "",
		cwd = "",
		program = "zsh",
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

-- parse_query ---------------------------------------------------------------
do
	local p = match.parse_query("/projects/work")
	eq("parse cwd", join(p.cwd), "projects/work")
	eq("parse cwd fuzzy empty", p.fuzzy, "")

	p = match.parse_query("@api")
	eq("parse session", join(p.session), "api")

	p = match.parse_query("!nvim")
	eq("parse program", join(p.program), "nvim")

	p = match.parse_query("tern /work @api !nvim")
	eq("parse combined fuzzy", p.fuzzy, "tern")
	eq("parse combined cwd", join(p.cwd), "work")
	eq("parse combined session", join(p.session), "api")
	eq("parse combined program", join(p.program), "nvim")

	p = match.parse_query("/ @ !")
	eq("lone sigils ignored cwd", #p.cwd, 0)
	eq("lone sigils ignored session", #p.session, 0)
	eq("lone sigils ignored program", #p.program, 0)
	eq("lone sigils ignored fuzzy", p.fuzzy, "")

	p = match.parse_query("  Foo   BAR ")
	eq("parse lowercases and joins fuzzy", p.fuzzy, "foo bar")
end

-- filter --------------------------------------------------------------------
do
	local pane_api = entry({ pane = 1, session_name = "api", cwd = "/home/u/work/api", program = "nvim" })
	local pane_web = entry({ pane = 2, session_name = "web", cwd = "/home/u/work/web", program = "zsh" })
	local dir_api = entry({ kind = "dir", cwd = "/home/u/work/api", session_name = "", program = "" })
	local all = { pane_api, pane_web, dir_api }

	local got = match.filter(all, match.parse_query("@api"), "/home/u")
	eq("filter @api keeps pane", #got, 1)
	eq("filter @api drops dir", got[1] and got[1].pane, 1)

	got = match.filter(all, match.parse_query("!nvim"), "/home/u")
	eq("filter !nvim count", #got, 1)
	eq("filter !nvim pane", got[1] and got[1].pane, 1)

	got = match.filter(all, match.parse_query("/work/api"), "/home/u")
	eq("filter /work/api matches pane and dir", #got, 2)

	got = match.filter(all, match.parse_query("/web"), "/home/u")
	eq("filter /web only web pane", #got, 1)
	eq("filter /web pane", got[1] and got[1].pane, 2)

	got = match.filter(all, match.parse_query("tern"), "/home/u")
	eq("filter fuzzy-only keeps all", #got, 3)

	got = match.filter(all, match.parse_query("/~/work/api"), "/home/u")
	eq("filter cwd matches tilde form", #got, 2)
end

-- score_fallback --------------------------------------------------------------
do
	local boundary = match.score_fallback("api", "work/api")
	local scattered = match.score_fallback("api", "xaxpxi")
	local contiguous = match.score_fallback("api", "xxapi")
	check("boundary beats scattered", boundary ~= nil and scattered ~= nil and boundary > scattered, tostring(boundary) .. " vs " .. tostring(scattered))
	check("contiguous beats scattered", contiguous ~= nil and scattered ~= nil and contiguous > scattered, tostring(contiguous) .. " vs " .. tostring(scattered))

	local none = match.score_fallback("xyz", "api")
	check("non-subsequence is nil", none == nil)

	local ok, idx = match.score_fallback("ap", "xxapxx")
	check("subsequence scores", ok ~= nil)
	eq("indices count", #idx, 2)
	check("indices ascending", idx[1] < idx[2], join({ tostring(idx[1]), tostring(idx[2]) }))
	eq("indices 1-based positions", idx[1], 3)

	local s2, idx2 = match.score_fallback("ABC", "a_b_c")
	check("case-insensitive subsequence", s2 ~= nil)
	eq("case-insensitive indices", join({ tostring(idx2[1]), tostring(idx2[2]), tostring(idx2[3]) }), "1,3,5")
end

-- rank: empty query ordering --------------------------------------------------
do
	local e1 = entry({ pane = 10, session_name = "a", cwd = "/x/1", index = 0 })
	local e2 = entry({ pane = 20, session_name = "b", cwd = "/x/2", index = 1 })
	local e3 = entry({ pane = 30, session_name = "c", cwd = "/x/3", index = 2 })
	local e4 = entry({ pane = 40, session_name = "d", cwd = "/x/4", index = 3 })
	local entries = { e1, e2, e3, e4 }

	local got: { match.Hit } = {}
	local info: match.Info? = nil
	local calls = 0
	match.rank(entries, "", {
		previous_pane = 30,
		pins = { [model.pin_key(e4)] = true },
		recent = { [model.pin_key(e2)] = 5 },
		recent_sessions = {},
	}, { home = "/home/u" }, function(hits, i)
		calls += 1
		got = hits
		info = i
	end)
	eq("empty query callback once", calls, 1)
	eq("empty query not fallback", info ~= nil and info.fallback, false)
	-- previous (pane 30) first, then pinned (pane 40), then recent (pane 20), then index (pane 10)
	eq("empty order length", #got, 4)
	eq("empty order 1 previous", got[1] and got[1].entry.pane, 30)
	eq("empty order 2 pinned", got[2] and got[2].entry.pane, 40)
	eq("empty order 3 recent", got[3] and got[3].entry.pane, 20)
	eq("empty order 4 index", got[4] and got[4].entry.pane, 10)

	-- focused is not forced first
	local focused = entry({ pane = 50, session_name = "f", cwd = "/x/f", focused = true, index = 4 })
	local with_focus = { e1, focused }
	local first: number? = nil
	match.rank(with_focus, "", { previous_pane = nil, pins = {}, recent = {}, recent_sessions = {} }, { home = "/home/u" }, function(hits, _i)
		first = if hits[1] then hits[1].entry.pane else nil
	end)
	eq("focused not forced first", first, 10)

	-- empty entries still calls back
	local empty_calls = 0
	match.rank({}, "", { pins = {}, recent = {}, recent_sessions = {} }, {}, function(hits)
		empty_calls += 1
		eq("empty entries no hits", #hits, 0)
	end)
	eq("empty entries callback once", empty_calls, 1)
end

-- rank: helper success path --------------------------------------------------
do
	local a = entry({ pane = 1, session_name = "alpha", cwd = "/w/a", index = 0 })
	local b = entry({ pane = 2, session_name = "beta", cwd = "/w/b", index = 1 })
	local c = entry({ pane = 3, session_name = "gamma", cwd = "/w/c", index = 2 })
	local entries = { a, b, c }

	-- helper returns b with the best score, c with the same score as a
	canned["helper-ok"] = {
		hits = {
			{ id = "p:1", score = 10, indices = { 0, 1 }, exact = false },
			{ id = "p:2", score = 50, indices = { 3, 4 }, exact = true },
			{ id = "p:3", score = 10, indices = { 0, 1 }, exact = false },
		},
	}
	local seen_argv: { string } = {}
	match._set_runner(function(argv, opts, cb)
		seen_argv = argv
		check("helper stdin provided", opts.stdin ~= nil and opts.timeout_ms == 1500)
		cb({ status = 0, stdout = "helper-ok", stderr = "", timed_out = false })
	end)

	local got: { match.Hit } = {}
	local info: match.Info? = nil
	local calls = 0
	match.rank(entries, "al", { pins = {}, recent = {}, recent_sessions = {} }, { home = "/home/u" }, function(hits, i)
		calls += 1
		got = hits
		info = i
	end)
	eq("helper path called once", calls, 1)
	eq("helper path argv", seen_argv[1], plugin_dir .. "/bin/fff-nav-match")
	eq("helper not fallback", info ~= nil and info.fallback, false)
	eq("helper ordered by score first", got[1] and got[1].entry.pane, 2)
	eq("helper score tie keeps index order a before c", got[2] and got[2].entry.pane, 1)
	eq("helper third", got[3] and got[3].entry.pane, 3)
	eq("helper indices pass through", got[1] and got[1].indices[1], 3)
	eq("helper exact passes through", got[1] and got[1].exact, true)

	-- pinned beats a higher score
	canned["helper-pin"] = {
		hits = {
			{ id = "p:1", score = 10, indices = { 0, 1 }, exact = false },
			{ id = "p:2", score = 50, indices = { 0, 1 }, exact = false },
		},
	}
	match._set_runner(function(_argv, _opts, cb)
		cb({ status = 0, stdout = "helper-pin", stderr = "", timed_out = false })
	end)
	match.rank(entries, "al", { pins = { [model.pin_key(a)] = true }, recent = {}, recent_sessions = {} }, { home = "/home/u" }, function(hits, _i)
		eq("pinned beats higher score", hits[1] and hits[1].entry.pane, 1)
	end)
end

-- rank: fallback paths ---------------------------------------------------------
do
	local a = entry({ pane = 1, session_name = "alpha", cwd = "/w/alpha", index = 0 })
	local b = entry({ pane = 2, session_name = "zeta", cwd = "/w/zeta", index = 1 })
	local entries = { a, b }

	-- runner raises (binary missing)
	match._set_runner(function(_argv, _opts, _cb)
		error("spawn failed: no such file")
	end)
	local calls = 0
	local got: { match.Hit } = {}
	local info: match.Info? = nil
	match.rank(entries, "alp", { pins = {}, recent = {}, recent_sessions = {} }, { home = "/home/u" }, function(hits, i)
		calls += 1
		got = hits
		info = i
	end)
	eq("raise: callback once", calls, 1)
	eq("raise: fallback true", info ~= nil and info.fallback, true)
	check("raise: reason set", info ~= nil and info.reason ~= nil)
	check("raise: still returns hits", #got >= 1)
	eq("raise: fallback top hit is alpha", got[1] and got[1].entry.pane, 1)

	-- exit status 2
	match._set_runner(function(_argv, _opts, cb)
		cb({ status = 2, stdout = "", stderr = "boom", timed_out = false })
	end)
	calls = 0
	info = nil
	got = {}
	match.rank(entries, "alp", { pins = {}, recent = {}, recent_sessions = {} }, { home = "/home/u" }, function(hits, i)
		calls += 1
		got = hits
		info = i
	end)
	eq("status 2: callback once", calls, 1)
	eq("status 2: fallback true", info ~= nil and info.fallback, true)
	check("status 2: reason mentions status", info ~= nil and info.reason ~= nil and string.find(info.reason, "2", 1, true) ~= nil)
	check("status 2: still returns hits", #got >= 1)

	-- bad json
	match._set_runner(function(_argv, _opts, cb)
		cb({ status = 0, stdout = "not-canned", stderr = "", timed_out = false })
	end)
	calls = 0
	info = nil
	match.rank(entries, "alp", { pins = {}, recent = {}, recent_sessions = {} }, { home = "/home/u" }, function(hits, i)
		calls += 1
		info = i
	end)
	eq("bad json: callback once", calls, 1)
	eq("bad json: fallback true", info ~= nil and info.fallback, true)

	-- timeout
	match._set_runner(function(_argv, _opts, cb)
		cb({ status = nil, stdout = nil, stderr = nil, timed_out = true })
	end)
	calls = 0
	info = nil
	match.rank(entries, "alp", { pins = {}, recent = {}, recent_sessions = {} }, { home = "/home/u" }, function(hits, i)
		calls += 1
		info = i
	end)
	eq("timeout: callback once", calls, 1)
	eq("timeout: fallback true", info ~= nil and info.fallback, true)

	-- callback raises after delivery: the error propagates and the callback is not run twice
	match._set_runner(function(_argv, _opts, cb)
		cb({ status = 2, stdout = "", stderr = "boom", timed_out = false })
	end)
	calls = 0
	local ok, err = pcall(function()
		match.rank(entries, "alp", { pins = {}, recent = {}, recent_sessions = {} }, { home = "/home/u" }, function(_hits, _i)
			calls += 1
			error("cb-boom")
		end)
	end)
	eq("cb raises: rank raises", ok, false)
	check("cb raises: error not swallowed", string.find(tostring(err), "cb-boom", 1, true) ~= nil, tostring(err))
	eq("cb raises: callback once", calls, 1)
end

-- rank: recency only breaks equal scores ------------------------------------
do
	local a = entry({ pane = 1, session_name = "alpha", cwd = "/w/a", index = 0 })
	local b = entry({ pane = 2, session_name = "beta", cwd = "/w/b", index = 1 })
	local c = entry({ pane = 3, session_name = "gamma", cwd = "/w/c", index = 2 })
	local entries = { a, b, c }

	-- a scores higher than the recently used b, so a stays first
	canned["recency-higher"] = {
		hits = {
			{ id = "p:1", score = 30, indices = { 0, 1 }, exact = false },
			{ id = "p:2", score = 25, indices = { 0, 1 }, exact = false },
			{ id = "p:3", score = 5, indices = { 0, 1 }, exact = false },
		},
	}
	match._set_runner(function(_argv, _opts, cb)
		cb({ status = 0, stdout = "recency-higher", stderr = "", timed_out = false })
	end)
	match.rank(entries, "al", { pins = {}, recent = { [model.pin_key(b)] = 9 }, recent_sessions = {} }, { home = "/home/u" }, function(hits, _i)
		eq("higher score beats recent pane", hits[1] and hits[1].entry.pane, 1)
		eq("recent pane with lower score follows", hits[2] and hits[2].entry.pane, 2)
	end)

	-- equal scores: a recently used pane wins the tie
	canned["equal-30"] = {
		hits = {
			{ id = "p:1", score = 30, indices = { 0, 1 }, exact = false },
			{ id = "p:2", score = 30, indices = { 0, 1 }, exact = false },
		},
	}
	match._set_runner(function(_argv, _opts, cb)
		cb({ status = 0, stdout = "equal-30", stderr = "", timed_out = false })
	end)
	match.rank(entries, "al", { pins = {}, recent = { [model.pin_key(b)] = 9 }, recent_sessions = {} }, { home = "/home/u" }, function(hits, _i)
		eq("recent pane wins equal score", hits[1] and hits[1].entry.pane, 2)
	end)

	-- equal scores: a recent session does not reorder fuzzy matches
	match.rank(entries, "al", { pins = {}, recent = {}, recent_sessions = { beta = 9 } }, { home = "/home/u" }, function(hits, _i)
		eq("session recency ignored for equal score", hits[1] and hits[1].entry.pane, 1)
	end)
end

-- rank: empty query space order ----------------------------------------------
do
	local x1 = entry({ pane = 61, session_name = "sa", cwd = "/y/1", index = 0 })
	local x2 = entry({ pane = 62, session_name = "sb", cwd = "/y/2", index = 1 })
	local x3 = entry({ pane = 63, session_name = "sb", cwd = "/y/3", index = 2 })

	local got: { match.Hit } = {}
	match.rank({ x1, x2, x3 }, "", { pins = {}, recent = {}, recent_sessions = { sa = 3, sb = 7 } }, {}, function(hits)
		got = hits
	end)
	eq("space order 1 most recent space, index first", got[1] and got[1].entry.pane, 62)
	eq("space order 2 same space", got[2] and got[2].entry.pane, 63)
	eq("space order 3 older space", got[3] and got[3].entry.pane, 61)
end

-- rank: focus has no effect on fuzzy order ---------------------------------
do
	local f = entry({ pane = 4, session_name = "alpha", cwd = "/w/f", focused = true, index = 0 })
	local b = entry({ pane = 2, session_name = "beta", cwd = "/w/b", index = 1 })
	local entries = { b, f }

	canned["focus-equal"] = {
		hits = {
			{ id = "p:4", score = 30, indices = { 0, 1 }, exact = false },
			{ id = "p:2", score = 30, indices = { 0, 1 }, exact = false },
		},
	}
	canned["focus-lower"] = {
		hits = {
			{ id = "p:4", score = 25, indices = { 0, 1 }, exact = false },
			{ id = "p:2", score = 30, indices = { 0, 1 }, exact = false },
		},
	}
	local got: { match.Hit } = {}
	match._set_runner(function(_argv, _opts, cb)
		cb({ status = 0, stdout = "focus-equal", stderr = "", timed_out = false })
	end)
	match.rank(entries, "al", { pins = {}, recent = {}, recent_sessions = {} }, { home = "/home/u" }, function(hits, _i)
		got = hits
	end)
	eq("focused pane not demoted on equal score", got[1] and got[1].entry.pane, 4)

	match._set_runner(function(_argv, _opts, cb)
		cb({ status = 0, stdout = "focus-lower", stderr = "", timed_out = false })
	end)
	match.rank(entries, "al", { pins = {}, recent = {}, recent_sessions = {} }, { home = "/home/u" }, function(hits, _i)
		got = hits
	end)
	eq("focused pane gets no boost on lower score", got[1] and got[1].entry.pane, 2)
end

-- rank: fuzzy queries rank globally across spaces and hosts -----------------
do
	local s1 = entry({ pane = 1, session_name = "alpha", cwd = "/g/1", focused = true, index = 0 })
	local s2 = entry({ pane = 2, session_name = "beta", cwd = "/g/2", index = 1 })
	local s3 = entry({ pane = 3, session_name = "gamma", cwd = "/g/3", index = 2 })
	local r1 = entry({ pane = 4, session_name = "devbox · work", cwd = "/g/4", index = 3 })
	canned["global"] = {
		hits = {
			{ id = "p:1", score = 30, indices = { 0 }, exact = false },
			{ id = "p:2", score = 40, indices = { 0 }, exact = false },
			{ id = "p:3", score = 30, indices = { 0 }, exact = false },
			{ id = "p:4", score = 35, indices = { 0 }, exact = false },
		},
	}
	match._set_runner(function(_argv, _opts, cb)
		cb({ status = 0, stdout = "global", stderr = "", timed_out = false })
	end)
	local got: { match.Hit } = {}
	match.rank({ s1, s2, s3, r1 }, "g", { pins = {}, recent = {}, recent_sessions = { alpha = 9 } }, { home = "/home/u" }, function(hits, _i)
		got = hits
	end)
	eq("global count", #got, 4)
	eq("global 1 best score anywhere", got[1] and got[1].entry.pane, 2)
	eq("global 2 remote host", got[2] and got[2].entry.pane, 4)
eq("global 3 equal score, lower index first", got[3] and got[3].entry.pane, 1)
eq("global 4 equal score, higher index last", got[4] and got[4].entry.pane, 3)
end

if failures == 0 then
	print("ok")
else
	print("failures: " .. tostring(failures))
	error("match tests failed")
end
