--!strict
-- Repo data for the worktrunk and PR modes. Runs `wt` and `gh` through
-- tern.process and hands their decoded output to lib/wt.luau. Open PRs are
-- cached per repo root so reopening the picker can show the last list while a
-- fresh one loads.

local wt = require("./wt")
local once = require("./once")

local M = {}

type ProcessResult = { status: number?, stdout: string?, stderr: string?, timed_out: boolean? }
type RunOptions = { timeout_ms: number, cwd: string? }
type Runner = ({ string }, RunOptions, (ProcessResult) -> ()) -> ()
type Host = {
	process: { run: Runner },
	json: { decode: (string) -> any },
	getenv: ((string) -> string?)?,
}

local WT_LABEL = "worktrunk (wt)"
local GH_LABEL = "gh"
local WT_TIMEOUT_MS = 8000
local GH_TIMEOUT_MS = 20000
local OPEN_TIMEOUT_MS = 5000
local PR_LIMIT = "100"
local PR_FIELDS = "number,title,headRefName,author,isDraft,url,isCrossRepository"

-- Test seam: replaces the tern table used by this module.
local host_override: Host? = nil

local function host(): Host
	if host_override then
		return host_override
	end
	return tern :: any
end

-- Test seam: replaces the whole tern table used by this module.
function M._set_host(h: Host)
	host_override = h
end

-- Test seam: replaces tern.process.run only.
function M._set_runner(fn: Runner)
	local h = host()
	host_override = { process = { run = fn }, json = h.json, getenv = h.getenv }
end

-- wt is a mise shim. It runs from HOME, not the plugin directory (which holds a
-- mise.toml the shim may refuse to trust). `wt -C` already targets the repo.
local function home(): string?
	local getenv = host().getenv
	if getenv == nil then
		return nil
	end
	return getenv("HOME")
end

-- Open PRs per repo root. Written only by a successful load_prs.
local prs_cache: { [string]: { wt.Pr } } = {}

-- Test seam: empties the PR cache.
function M._reset_cache()
	prs_cache = {}
end

-- Last PR list loaded for `root`, or nil when none was loaded yet.
function M.cached_prs(root: string): { wt.Pr }?
	return prs_cache[root]
end

-- The error text of a failed run, trimmed. wt prefixes every run with "▲"
-- config warnings and spreads a failure over several lines ("✗ ..." then the
-- git detail), so warnings are dropped and the rest is joined. nil when
-- nothing is left.
local function first_line(text: string?): string?
	if text == nil then
		return nil
	end
	local kept: { string } = {}
	for line in string.gmatch(text, "[^\n]+") do
		local trimmed = string.match(line, "^%s*(.-)%s*$") or ""
		if trimmed ~= "" and string.sub(trimmed, 1, 3) ~= "▲" then
			table.insert(kept, trimmed)
		end
	end
	if #kept == 0 then
		return nil
	end
	return table.concat(kept, " ")
end

-- Maps one finished run to its decoded stdout, or to the error to show. Exit
-- status and non-empty stdout decide success: wt can warn on stderr and still
-- succeed, so stderr is only shown on failure.
local function decode_result(label: string, result: ProcessResult): (any?, string?)
	if result.timed_out then
		return nil, label .. " timed out"
	end
	if result.status ~= 0 then
		return nil, first_line(result.stderr) or (label .. " exited with status " .. tostring(result.status))
	end
	local stdout = result.stdout or ""
	if stdout == "" then
		return nil, first_line(result.stderr) or (label .. " printed no output")
	end
	local ok, doc = pcall(host().json.decode, stdout)
	if not ok then
		return nil, label .. " printed malformed JSON"
	end
	return doc, nil
end

-- Runs one CLI and passes `done` its decoded stdout or an error. `done` runs
-- exactly once. A raise before the runner calls back means the binary could not
-- start, so that is reported as "not found".
local function run_json(label: string, argv: { string }, opts: RunOptions, done: (doc: any?, err: string?) -> ())
	local job = once.new()
	local function finish(doc: any?, err: string?)
		if once.settle(job) then
			done(doc, err)
		end
	end
	local ok, run_err = pcall(function()
		host().process.run(argv, opts, function(result: ProcessResult)
			finish(decode_result(label, result))
		end)
	end)
	if not ok then
		-- Once `done` has run, a failure must surface, not trigger a second call.
		if once.is_settled(job) then
			error(run_err, 0)
		end
		finish(nil, label .. " not found")
	end
end

-- Worktrees of the repo that holds `cwd`. `cb` runs exactly once. On error the
-- list is empty and repo is nil. `--minimal` skips slow status work, but wt
-- before 0.85 rejects it, so that one failure retries without the flag.
function M.load_worktrees(cwd: string, cb: (wts: { wt.Worktree }, repo: wt.Repo?, err: string?) -> ())
	local function attempt(minimal: boolean)
		local argv = { "wt", "-C", cwd, "list", "--format", "json" }
		if minimal then
			table.insert(argv, "--minimal")
		end
		run_json(WT_LABEL, argv, { timeout_ms = WT_TIMEOUT_MS, cwd = home() }, function(doc: any?, err: string?)
			if err ~= nil then
				if minimal and string.find(err, "unexpected argument", 1, true) ~= nil then
					attempt(false)
					return
				end
				cb({}, nil, err)
				return
			end
			local wts, repo, perr = wt.parse_list(doc)
			cb(wts, repo, perr)
		end)
	end
	attempt(true)
end

-- Open PRs of `repo`, run from its root. `cb` runs exactly once. On success the
-- list also replaces the cache entry. On failure the cache keeps its old value,
-- so a refresh that fails does not wipe the list the picker already shows.
function M.load_prs(repo: wt.Repo, cb: (prs: { wt.Pr }, err: string?) -> ())
	local root = repo.root
	local argv = { "gh", "pr", "list", "--state", "open", "--limit", PR_LIMIT, "--json", PR_FIELDS }
	run_json(GH_LABEL, argv, { timeout_ms = GH_TIMEOUT_MS, cwd = root }, function(doc: any?, err: string?)
		if err ~= nil then
			cb({}, err)
			return
		end
		local prs, perr = wt.parse_prs(doc)
		if perr ~= nil then
			cb({}, perr)
			return
		end
		prs_cache[root] = prs
		cb(prs, nil)
	end)
end

-- Opens `url` in the system browser (macOS `open`). Detached: the result is not
-- read. False when the binary could not be started.
function M.open_url(url: string): boolean
	local ok = pcall(function()
		host().process.run({ "open", url }, { timeout_ms = OPEN_TIMEOUT_MS }, function(_: ProcessResult) end)
	end)
	return ok
end

return M
