--!strict
-- Locates and installs the fff-nav-match helper.
--
-- Lookup order: a dev build at <plugin.dir>/bin/fff-nav-match, then the cached
-- release download at <plugin.data>/helper/<V>/<target>/fff-nav-match.
-- `ensure` downloads the release tarball for this machine over https, checks
-- its SHA-256 against the digest pinned in PINS, extracts it and moves it into
-- the cache. Every step runs in a process callback: timers do not fire while
-- the UI is idle (notes/live-verify.md).
local once = require("./once")

local M = {}

local HELPER_VERSION = "0.1.0"
M.HELPER_VERSION = HELPER_VERSION

local BINARY = "fff-nav-match"
local DEV_SUBPATH = "/bin/" .. BINARY
local CACHE_SUBPATH = "/helper/" .. HELPER_VERSION
local RELEASE_BASE = "https://github.com/ditwrd/tern-fff/releases/download/v" .. HELPER_VERSION
-- SHA-256 of each release tarball, keyed by target. They pin helper release
-- v<HELPER_VERSION>. Copy each digest from that release's SHA256SUMS only after
-- `gh attestation verify` passes for its tarball. Update them together with
-- HELPER_VERSION in a follow-up commit made after the release exists, since a
-- release cannot contain its own hashes.
local PINS: { [string]: string } = {
	["aarch64-apple-darwin"] = "06cd1ea0911366b6e4d00f8bf34d3e74611029f13d06f303495c78d98fc63624",
	["x86_64-apple-darwin"] = "bb254290b2137b9e41f0212c9805209472da7c7d3462d792120ed37acf607114",
	["x86_64-unknown-linux-gnu"] = "5bbd3df9354766c4224971ad2ff2506697937d4bbacb56cbeede6c7278816eb3",
	["aarch64-unknown-linux-gnu"] = "06ed1931afbba4d0a59ba588651183f6312d5eb90dbd68a38b34a42e058325fa",
}
local QUICK_MS = 10000
local TRANSFER_MS = 130000
local TARGETS = { "aarch64-apple-darwin", "x86_64-apple-darwin", "x86_64-unknown-linux-gnu", "aarch64-unknown-linux-gnu" }

export type ProcessResult = { status: number?, stdout: string?, stderr: string?, timed_out: boolean? }
export type ProcOpts = { stdin: string?, timeout_ms: number? }
type Cont = (ProcessResult, any?) -> ()
type Runner = ({ string }, ProcOpts?, Cont) -> ()
export type Host = {
	fs: {
		exists: (string) -> boolean,
		mkdir: (string) -> (),
		remove: (string) -> (),
	},
	process: { run: Runner },
	plugin: { dir: string, data: string },
	now: () -> number,
}
-- cx is a window cx when the step ran in the window, nil on the host.
export type Callback = (path: string?, err: string?, cx: any?) -> ()

-- Test seam: replaces the tern table. Without an override and without a
-- global `tern` (plain luau runs), the helper reports itself absent.
local host_override: Host? = nil

function M._set_host(h: Host?)
	host_override = h
end

local function host(): Host?
	if host_override ~= nil then
		return host_override
	end
	local t: any = tern
	return t
end

local function trim(s: string): string
	local out = string.gsub(s, "^%s+", "")
	out = string.gsub(out, "%s+$", "")
	return out
end

-- Release asset name for a target, per the release contract.
function M.asset_name(target: string): string
	return BINARY .. "-" .. HELPER_VERSION .. "-" .. target .. ".tar.gz"
end

-- Pinned SHA-256 (lowercase hex) of the release tarball for `target`, or nil.
function M.pin_for(target: string): string?
	return PINS[target]
end

-- Maps `uname -s` and `uname -m` output to a release target, or nil.
function M.target_for(sysname: string, machine: string): string?
	local s = trim(sysname)
	local m = trim(machine)
	if s == "Darwin" then
		if m == "arm64" then
			return "aarch64-apple-darwin"
		end
		if m == "x86_64" then
			return "x86_64-apple-darwin"
		end
	elseif s == "Linux" then
		if m == "x86_64" then
			return "x86_64-unknown-linux-gnu"
		end
		if m == "aarch64" or m == "arm64" then
			return "aarch64-unknown-linux-gnu"
		end
	end
	return nil
end

-- Accepts a `tar -tzf` listing that holds exactly one member, `fff-nav-match`.
-- Returns the reason to reject, or nil.
function M.check_listing(stdout: string): string?
	local names: { string } = {}
	for line in string.gmatch(stdout, "[^\n]+") do
		table.insert(names, trim(line))
	end
	if #names ~= 1 or names[1] ~= BINARY then
		return "archive must hold exactly one " .. BINARY .. " member"
	end
	return nil
end

-- Returns the helper path, or nil when no helper is installed.
function M.path(): string?
	local h = host()
	if h == nil then
		return nil
	end
	local dev = h.plugin.dir .. DEV_SUBPATH
	if h.fs.exists(dev) then
		return dev
	end
	for _, t in TARGETS do
		local cached = h.plugin.data .. CACHE_SUBPATH .. "/" .. t .. "/" .. BINARY
		if h.fs.exists(cached) then
			return cached
		end
	end
	return nil
end

-- Install state machine. "Installed" is not a phase: it is read from disk by
-- M.path(), so a finished install returns to "idle" and `ensure` sees the file.
--
--   idle       --ensure, no binary on disk-->  installing
--   installing --ensure--------------------->  installing   (caller joins waiters)
--   installing --attempt succeeds----------->  idle
--   installing --attempt fails-------------->  failed       (carries the reason)
--   failed     --ensure--------------------->  failed       (calls back at once, no retry)
export type Phase = "idle" | "installing" | "failed"
type Status = { phase: Phase, reason: string? }

local status: Status = { phase = "idle", reason = nil }
local waiters: { Callback } = {}

-- Test seam: back to idle with no waiters.
function M._reset()
	status = { phase = "idle", reason = nil }
	waiters = {}
end

local function finish(path: string?, err: string?, cx: any?)
	if err ~= nil then
		status = { phase = "failed", reason = err }
	else
		status = { phase = "idle", reason = nil }
	end
	local list = waiters
	waiters = {}
	for _, cb in list do
		cb(path, err, cx)
	end
end

local function trimmed_detail(r: ProcessResult): string
	local first = trim(string.match(r.stderr or "", "([^\n]*)") or "")
	if first == "" then
		return ""
	end
	return ": " .. string.sub(first, 1, 160)
end

local function curl_argv(url: string, out: string): { string }
	return {
		"curl",
		"--fail",
		"--silent",
		"--show-error",
		"--location",
		"--proto",
		"=https",
		"--proto-redir",
		"=https",
		"--tlsv1.2",
		"--max-time",
		"120",
		"-o",
		out,
		url,
	}
end

-- Runs one install. Each step continues in the process callback of the one
-- before; `fail` cleans the temp dir and ends the attempt once.
local function install(h: Host)
	local attempt = once.new()
	local tmp = ""
	local asset = ""
	local tar_path = ""
	local final = ""
	local bin_tmp = ""

	local function fail(reason: string, cx: any?)
		if not once.settle(attempt) then
			return
		end
		if tmp ~= "" then
			pcall(h.fs.remove, tmp)
		end
		finish(nil, reason, cx)
	end

	local function run(argv: { string }, opts: ProcOpts, k: Cont)
		local ok, err = pcall(h.process.run, argv, opts, function(r: ProcessResult, cx: any?)
			if not once.is_settled(attempt) then
				k(r, cx)
			end
		end)
		if not ok then
			fail(argv[1] .. " could not start: " .. tostring(err), nil)
		end
	end

	-- True when the process exited 0; otherwise fails the attempt.
	local function succeeded(r: ProcessResult, what: string, cx: any?): boolean
		if r.timed_out then
			fail(what .. " timed out", cx)
			return false
		end
		if r.status ~= 0 then
			fail(what .. " failed" .. trimmed_detail(r), cx)
			return false
		end
		return true
	end

	local function step_done(cx: any?)
		once.settle(attempt)
		pcall(h.fs.remove, tmp)
		finish(final, nil, cx)
	end

	local function step_move(cx: any?)
		run({ "mv", "-f", bin_tmp, final }, { timeout_ms = QUICK_MS }, function(r, cx1)
			if succeeded(r, "move into cache", cx1) then
				step_done(cx1)
			end
		end)
	end

	local function step_quarantine(sys: string, cx: any?)
		if sys ~= "Darwin" then
			step_move(cx)
			return
		end
		-- Quarantine is advisory; a missing attribute is not an error.
		run({ "xattr", "-d", "com.apple.quarantine", bin_tmp }, { timeout_ms = QUICK_MS }, function(_r, cx1)
			step_move(cx1)
		end)
	end

	local function step_mode(sys: string, cx: any?)
		run({ "chmod", "0755", bin_tmp }, { timeout_ms = QUICK_MS }, function(r, cx1)
			if succeeded(r, "chmod", cx1) then
				step_quarantine(sys, cx1)
			end
		end)
	end

	-- A symlink member could point outside the cache, so reject it before the move.
	local function step_member(sys: string, cx: any?)
		run({ "test", "-L", bin_tmp }, { timeout_ms = QUICK_MS }, function(rl, cx1)
			if rl.status == 0 then
				fail("archive member is a symlink", cx1)
				return
			end
			run({ "test", "-f", bin_tmp }, { timeout_ms = QUICK_MS }, function(rf, cx2)
				if rf.status ~= 0 then
					fail("archive member is not a regular file", cx2)
					return
				end
				step_mode(sys, cx2)
			end)
		end)
	end

	local function step_extract(sys: string, cx: any?)
		run({ "tar", "-xzf", tar_path, "-C", tmp }, { timeout_ms = QUICK_MS }, function(r, cx1)
			if succeeded(r, "extract", cx1) then
				step_member(sys, cx1)
			end
		end)
	end

	local function step_listing(sys: string, cx: any?)
		run({ "tar", "-tzf", tar_path }, { timeout_ms = QUICK_MS }, function(r, cx1)
			if not succeeded(r, "tar listing", cx1) then
				return
			end
			local bad = M.check_listing(r.stdout or "")
			if bad ~= nil then
				fail(bad, cx1)
				return
			end
			step_extract(sys, cx1)
		end)
	end

	local function step_verify(sys: string, target: string, cx: any?)
		local expected = M.pin_for(target)
		if expected == nil then
			fail("no pinned checksum for " .. asset, cx)
			return
		end
		local argv = { "sha256sum", tar_path }
		if sys == "Darwin" then
			argv = { "shasum", "-a", "256", tar_path }
		end
		run(argv, { timeout_ms = QUICK_MS }, function(r, cx1)
			if not succeeded(r, "checksum", cx1) then
				return
			end
			local got = string.match(r.stdout or "", "^(%x+)")
			if got == nil or string.lower(got) ~= expected then
				fail("checksum mismatch for " .. asset, cx1)
				return
			end
			step_listing(sys, cx1)
		end)
	end

	local function step_fetch(sys: string, target: string, cx: any?)
		asset = M.asset_name(target)
		local dir = h.plugin.data .. CACHE_SUBPATH .. "/" .. target
		final = dir .. "/" .. BINARY
		tmp = dir .. "/.tmp-" .. string.format("%d", math.floor(h.now()))
		local ok, err = pcall(h.fs.mkdir, tmp)
		if not ok then
			fail("could not create " .. tmp .. ": " .. tostring(err), cx)
			return
		end
		tar_path = tmp .. "/" .. asset
		bin_tmp = tmp .. "/" .. BINARY
		run(curl_argv(RELEASE_BASE .. "/" .. asset, tar_path), { timeout_ms = TRANSFER_MS }, function(r1, cx1)
			if not succeeded(r1, "tarball download", cx1) then
				return
			end
			step_verify(sys, target, cx1)
		end)
	end

	run({ "uname", "-s" }, { timeout_ms = QUICK_MS }, function(r1, cx1)
		if not succeeded(r1, "uname -s", cx1) then
			return
		end
		local sys = trim(r1.stdout or "")
		run({ "uname", "-m" }, { timeout_ms = QUICK_MS }, function(r2, cx2)
			if not succeeded(r2, "uname -m", cx2) then
				return
			end
			local machine = trim(r2.stdout or "")
			local target = M.target_for(sys, machine)
			if target == nil then
				fail("unsupported platform " .. sys .. "/" .. machine, cx2)
				return
			end
			step_fetch(sys, target, cx2)
		end)
	end)
end

-- Calls cb(path) at once when a helper is installed. Otherwise downloads it
-- (single-flight: concurrent callers share one attempt) and calls cb with the
-- new path, or with nil and the reason. A failed attempt is not retried.
function M.ensure(cb: Callback)
	local found = M.path()
	if found ~= nil then
		cb(found, nil, nil)
		return
	end
	if status.phase == "failed" then
		cb(nil, status.reason, nil)
		return
	end
	table.insert(waiters, cb)
	if status.phase == "installing" then
		return
	end
	local h = host()
	if h == nil then
		finish(nil, "no tern host", nil)
		return
	end
	status = { phase = "installing", reason = nil }
	install(h)
end

return M
