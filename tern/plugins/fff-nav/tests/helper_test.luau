--!strict
-- Run from repo root: mise exec -- luau tests/helper_test.luau

local helper = require("../lib/helper")

local failures = 0

local function eq(name: string, got: any, want: any)
	if got ~= want then
		failures += 1
		print("FAIL: " .. name .. " (got " .. tostring(got) .. ", want " .. tostring(want) .. ")")
	end
end

local function has(name: string, text: string?, sub: string)
	if text == nil or string.find(text, sub, 1, true) == nil then
		failures += 1
		print("FAIL: " .. name .. " (got " .. tostring(text) .. ", want text containing " .. sub .. ")")
	end
end

local function ran(runs: { string }, prefix: string): boolean
	for _, r in runs do
		if string.sub(r, 1, #prefix) == prefix then
			return true
		end
	end
	return false
end

local PLUGIN_DIR = "/fake/plugin"
local DATA_DIR = "/fake/data"
local DEV_PATH = PLUGIN_DIR .. "/bin/fff-nav-match"
local TARGET = "x86_64-unknown-linux-gnu"
local CACHE_PATH = DATA_DIR .. "/helper/" .. helper.HELPER_VERSION .. "/" .. TARGET .. "/fff-nav-match"
local TMP_DIR = DATA_DIR .. "/helper/" .. helper.HELPER_VERSION .. "/" .. TARGET .. "/.tmp-42"
local ASSET = "fff-nav-match-" .. helper.HELPER_VERSION .. "-" .. TARGET .. ".tar.gz"
local RELEASE_URL = "https://github.com/ditwrd/tern-fff/releases/download/v" .. helper.HELPER_VERSION .. "/" .. ASSET
local PIN: string = helper.pin_for(TARGET) or error("no pin for " .. TARGET)
local BAD = string.rep("b", 64)

type Result = { status: number?, stdout: string?, stderr: string?, timed_out: boolean? }
type Reply = ({ string }) -> Result?

-- Never answers: the process stays in flight.
local function pending(_argv: { string }): Result?
	return nil
end

-- Paths passed to fs.remove, in call order.
local removed: { string } = {}

-- Fake tern host. `reply` answers each process call; returning nil leaves it pending.
local function fake_host(present: { [string]: boolean }, reply: Reply, runs: { string }): any
	return {
		fs = {
			exists = function(p: string): boolean
				return present[p] == true
			end,
			mkdir = function(_p: string) end,
			remove = function(p: string)
				table.insert(removed, p)
			end,
		},
		process = {
			run = function(argv: { string }, _opts: any, cb: any)
				table.insert(runs, table.concat(argv, " "))
				local r = reply(argv)
				if r ~= nil then
					cb(r, nil)
				end
			end,
		},
		plugin = { dir = PLUGIN_DIR, data = DATA_DIR },
		now = function(): number
			return 42
		end,
	}
end

type Release = { actual: string, listing: string }

-- Answers every step of a successful x86_64 Linux install; `rel` sets the digest and listing.
local function release_reply(rel: Release): Reply
	return function(argv: { string }): Result?
		local cmd = argv[1]
		if cmd == "uname" then
			return { status = 0, stdout = if argv[2] == "-s" then "Linux\n" else "x86_64\n" }
		end
		if cmd == "sha256sum" then
			return { status = 0, stdout = rel.actual .. "  " .. argv[2] .. "\n" }
		end
		if cmd == "tar" and argv[2] == "-tzf" then
			return { status = 0, stdout = rel.listing }
		end
		if cmd == "test" then
			-- `test -L` must fail (not a symlink); `test -f` must pass.
			return { status = if argv[2] == "-L" then 1 else 0 }
		end
		return { status = 0 }
	end
end

local function setup(present: { [string]: boolean }, reply: Reply): { string }
	local runs: { string } = {}
	helper._reset()
	table.clear(removed)
	helper._set_host(fake_host(present, reply, runs))
	return runs
end

local function ensure_now(): (string?, string?, number)
	local got_path: string? = nil
	local got_err: string? = nil
	local calls = 0
	helper.ensure(function(p: string?, e: string?, _cx: any?)
		calls += 1
		got_path = p
		got_err = e
	end)
	return got_path, got_err, calls
end

-- Target detection.
local TARGET_CASES: { { sys: string, machine: string, want: string? } } = {
	{ sys = "Darwin", machine = "arm64", want = "aarch64-apple-darwin" },
	{ sys = "Darwin", machine = "x86_64", want = "x86_64-apple-darwin" },
	{ sys = "Linux", machine = "x86_64", want = "x86_64-unknown-linux-gnu" },
	{ sys = "Linux", machine = "aarch64", want = "aarch64-unknown-linux-gnu" },
	{ sys = "Linux", machine = "arm64\n", want = "aarch64-unknown-linux-gnu" },
	{ sys = "Windows", machine = "x86_64", want = nil },
	{ sys = "Linux", machine = "riscv64", want = nil },
	{ sys = "Darwin", machine = "i386", want = nil },
}
for _, c in TARGET_CASES do
	eq("target " .. c.sys .. "/" .. c.machine, helper.target_for(c.sys, c.machine), c.want)
end

-- Pinned checksums: every release target has a 64-char lowercase hex digest.
for _, t in { "aarch64-apple-darwin", "x86_64-apple-darwin", "x86_64-unknown-linux-gnu", "aarch64-unknown-linux-gnu" } do
	local pin = helper.pin_for(t)
	eq("pin is 64 lowercase hex: " .. t, pin ~= nil and #pin == 64 and string.find(pin, "^%x+$") ~= nil and string.find(pin, "%u") == nil, true)
end
eq("pin for unknown target", helper.pin_for("x86_64-pc-windows-msvc"), nil)

-- Archive listing.
eq("listing accepts one binary", helper.check_listing("fff-nav-match\n"), nil)
eq("listing rejects two members", helper.check_listing("fff-nav-match\nextra\n") ~= nil, true)
eq("listing rejects traversal", helper.check_listing("../fff-nav-match\n") ~= nil, true)
eq("listing rejects absolute path", helper.check_listing("/abs/fff-nav-match\n") ~= nil, true)

-- Lookup order.
do
	setup({ [DEV_PATH] = true, [CACHE_PATH] = true }, pending)
	eq("lookup prefers dev build over cache", helper.path(), DEV_PATH)
end
do
	setup({ [CACHE_PATH] = true }, pending)
	eq("lookup finds cached download", helper.path(), CACHE_PATH)
end
do
	setup({}, pending)
	eq("lookup reports absent helper", helper.path(), nil)
end

-- ensure: cached helper is used without a download.
do
	local runs = setup({ [CACHE_PATH] = true }, pending)
	local path, err, calls = ensure_now()
	eq("ensure uses cached helper", path, CACHE_PATH)
	eq("ensure cached has no error", err, nil)
	eq("ensure cached calls back once", calls, 1)
	eq("ensure cached starts no process", #runs, 0)
end

-- ensure: concurrent callers share one attempt.
do
	local runs = setup({}, pending)
	ensure_now()
	ensure_now()
	eq("single-flight starts one process", #runs, 1)
	eq("single-flight first step is uname", runs[1], "uname -s")
end

-- ensure: a failed attempt is remembered and not retried.
do
	local runs = setup({}, function(_argv: { string }): Result?
		return { status = 1, stderr = "boom\n" }
	end)
	local _, err1 = ensure_now()
	has("failure reported", err1, "uname -s failed: boom")
	local _, err2, calls = ensure_now()
	has("failure remembered", err2, "uname -s failed: boom")
	eq("failure calls back on retry", calls, 1)
	eq("failure does not retry the process", #runs, 1)
end

-- ensure: the tarball is the only download, over https only, with no http fallback.
do
	local runs = setup({}, release_reply({ actual = PIN, listing = "fff-nav-match\n" }))
	ensure_now()
	local curls: { string } = {}
	local sums_fetch = false
	for _, r in runs do
		if string.sub(r, 1, 5) == "curl " then
			table.insert(curls, r)
		end
		if string.find(r, "SHA256SUMS", 1, true) ~= nil then
			sums_fetch = true
		end
	end
	eq("install downloads exactly one file", #curls, 1)
	has("download is the tarball", curls[1], RELEASE_URL)
	has("download is https only", curls[1], "--proto =https ")
	has("redirects are https only", curls[1], "--proto-redir =https ")
	eq("download has no http fallback", string.find(curls[1] or "", "=http,", 1, true) == nil, true)
	eq("install never fetches SHA256SUMS", sums_fetch, false)
end

-- ensure: full install against the pinned digest.
do
	local runs = setup({}, release_reply({ actual = PIN, listing = "fff-nav-match\n" }))
	local path, err = ensure_now()
	eq("install returns cache path", path, CACHE_PATH)
	eq("install reports no error", err, nil)
	eq("install moves into cache", ran(runs, "mv -f "), true)
	eq("install removes temp dir", removed[1], TMP_DIR)
end

-- ensure: rejection paths.
do
	local runs = setup({}, release_reply({ actual = BAD, listing = "fff-nav-match\n" }))
	local path, err = ensure_now()
	eq("mismatch returns no path", path, nil)
	has("mismatch reason", err, "checksum mismatch for " .. ASSET)
	eq("mismatch never moves into cache", ran(runs, "mv "), false)
	eq("mismatch never extracts", ran(runs, "tar -xzf"), false)
	eq("mismatch removes temp dir", removed[1], TMP_DIR)
end
do
	local runs = setup({}, release_reply({ actual = PIN, listing = "fff-nav-match\nextra\n" }))
	local path, err = ensure_now()
	eq("two-member archive returns no path", path, nil)
	has("two-member archive reason", err, "exactly one")
	eq("two-member archive never extracts", ran(runs, "tar -xzf"), false)
end
do
	local runs = setup({}, release_reply({ actual = PIN, listing = "../fff-nav-match\n" }))
	local path, err = ensure_now()
	eq("traversal archive returns no path", path, nil)
	has("traversal archive reason", err, "exactly one")
	eq("traversal archive never extracts", ran(runs, "tar -xzf"), false)
end

if failures == 0 then
	print("ok")
else
	print("failures: " .. tostring(failures))
	error("helper tests failed")
end
