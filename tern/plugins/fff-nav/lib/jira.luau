--!strict
-- Jira issues from Atlassian's `twg` CLI (Teamwork Graph). Runs `twg` through
-- tern.process and hands the decoded JSON to the parsers below. Pure parsers
-- take decoded tables; only the run functions touch the host.

local issue = require("./issue")
local once = require("./once")

local M = {}

export type Status = "ok" | "logged_out" | "missing" | "error"
export type Result = { status: Status, issues: { issue.Issue }, err: string? }

type ProcessResult = { status: number?, stdout: string?, stderr: string?, timed_out: boolean? }
type RunOptions = { timeout_ms: number, cwd: string? }
type Runner = ({ string }, RunOptions, (ProcessResult) -> ()) -> ()
type Host = {
	process: { run: Runner },
	json: { decode: (string) -> any },
	getenv: ((string) -> string?)?,
}
type Parser = (doc: any) -> ({ issue.Issue }, string?)

M.LIST_LIMIT = 50
M.SEARCH_LIMIT = 20

local TIMEOUT_MS = 20000
local NOT_FOUND = "twg not found"
local UNEXPECTED = "unexpected twg output"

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

-- Field of a decoded table, or nil when `v` is not a table.
local function child(v: any, key: string): any
	if type(v) == "table" then
		return v[key]
	end
	return nil
end

local function text(v: any): string
	if type(v) == "string" then
		return v
	end
	return ""
end

-- Absent, JSON null, or an empty or non-string name all read as nil.
local function name_or_nil(v: any): string?
	if type(v) == "string" and v ~= "" then
		return v
	end
	return nil
end

-- Maps one raw twg issue. `type_field` differs by command: query and search
-- print issueType, get prints issuetype. nil when the row has no key.
local function to_issue(raw: any, type_field: string): issue.Issue?
	local key = child(raw, "key")
	if type(key) ~= "string" then
		return nil
	end
	local status: any = child(raw, "status")
	return {
		key = key,
		summary = text(child(raw, "summary")),
		status = text(child(status, "name")),
		status_category = text(child(child(status, "statusCategory"), "key")),
		type = text(child(child(raw, type_field), "name")),
		priority = name_or_nil(child(child(raw, "priority"), "name")),
		assignee = name_or_nil(child(child(raw, "assignee"), "displayName")),
		project = text(child(child(raw, "project"), "key")),
		updated = text(child(raw, "updated")),
		url = text(child(raw, "url")),
	}
end

-- Maps `data.issues` of a query or search. Rows without a key are skipped.
function M.parse_list(doc: any): ({ issue.Issue }, string?)
	local items: any = child(child(doc, "data"), "issues")
	if type(items) ~= "table" then
		return {}, UNEXPECTED
	end
	local out: { issue.Issue } = {}
	for _, raw in ipairs(items) do
		local row = to_issue(raw, "issueType")
		if row then
			table.insert(out, row)
		end
	end
	return out, nil
end

-- Maps the single issue `workitem get` prints as the first element of `data`.
function M.parse_get(doc: any): (issue.Issue?, string?)
	local data: any = child(doc, "data")
	local row = if type(data) == "table" then to_issue(data[1], "issuetype") else nil
	if row == nil then
		return nil, UNEXPECTED
	end
	return row, nil
end

-- Argv builders. Only these three commands are ever run. `twg login` is never
-- spawned: it is interactive, so a logged-out state is reported and the user
-- runs it themselves.
function M.list_argv(limit: number): { string }
	return {
		"twg",
		"jira",
		"workitem",
		"query",
		"assignee = currentUser() AND statusCategory != Done ORDER BY updated DESC",
		"-n",
		tostring(limit),
		"-o",
		"json",
		"--output-summary",
		"none",
	}
end

function M.search_argv(query: string, limit: number): { string }
	return {
		"twg",
		"jira",
		"workitem",
		"search",
		query,
		"-n",
		tostring(limit),
		"-o",
		"json",
		"--output-summary",
		"none",
	}
end

function M.get_argv(key: string): { string }
	return { "twg", "jira", "workitem", "get", key, "-o", "json", "--output-summary", "none" }
end

-- Exit 77 means logged out. A nil exit code means the process never ran.
function M.classify(exit_code: number?, _stderr: string?): Status
	if exit_code == nil then
		return "missing"
	end
	if exit_code == 0 then
		return "ok"
	end
	if exit_code == 77 then
		return "logged_out"
	end
	return "error"
end

-- First non-empty stderr line, trimmed. nil when stderr has nothing to show.
local function first_line(stderr: string?): string?
	if stderr == nil then
		return nil
	end
	for line in string.gmatch(stderr, "[^\n]+") do
		local trimmed = string.match(line, "^%s*(.-)%s*$") or ""
		if trimmed ~= "" then
			return trimmed
		end
	end
	return nil
end

-- Maps one finished process to a Result. Exit status decides first; stdout is
-- only read on exit 0, so stderr is shown only on failure.
local function to_result(res: ProcessResult, parse: Parser): Result
	if res.timed_out then
		return { status = "error", issues = {}, err = "twg timed out" }
	end
	local status = M.classify(res.status, res.stderr)
	if status == "logged_out" then
		return { status = "logged_out", issues = {} }
	end
	if status == "missing" then
		return { status = "missing", issues = {}, err = NOT_FOUND }
	end
	if status == "error" then
		local err = first_line(res.stderr) or ("twg exited with status " .. tostring(res.status))
		return { status = "error", issues = {}, err = err }
	end
	local stdout = res.stdout or ""
	if stdout == "" then
		return { status = "error", issues = {}, err = "twg printed no output" }
	end
	local ok, doc = pcall(host().json.decode, stdout)
	if not ok then
		return { status = "error", issues = {}, err = "twg printed malformed JSON" }
	end
	local issues, err = parse(doc)
	if err ~= nil then
		return { status = "error", issues = {}, err = err }
	end
	return { status = "ok", issues = issues, err = nil }
end

-- Runs one argv and passes `cb` its Result, exactly once. A raise before the
-- runner calls back means twg could not start.
local function run(argv: { string }, parse: Parser, cb: (Result) -> ())
	local job = once.new()
	local function finish(result: Result)
		if once.settle(job) then
			cb(result)
		end
	end
	local ok, run_err = pcall(function()
		-- twg is a mise shim. Run from HOME: the plugin's own directory can hold a
		-- mise.toml that is not trusted, which makes the shim fail.
		local h = host()
		local getenv = h.getenv
		h.process.run(argv, { timeout_ms = TIMEOUT_MS, cwd = if getenv ~= nil then getenv("HOME") else nil }, function(res: ProcessResult)
			finish(to_result(res, parse))
		end)
	end)
	if not ok then
		-- Once `cb` has run, a failure must surface, not trigger a second call.
		if once.is_settled(job) then
			error(run_err, 0)
		end
		finish({ status = "missing", issues = {}, err = NOT_FOUND })
	end
end

-- Maps the single-issue `get` document to the list shape run() expects.
local function parse_one(doc: any): ({ issue.Issue }, string?)
	local row, err = M.parse_get(doc)
	if row == nil then
		return {}, err
	end
	return { row }, nil
end

-- The user's open issues, most recently updated first.
function M.list(limit: number, cb: (Result) -> ())
	run(M.list_argv(limit), M.parse_list, cb)
end

function M.search(query: string, limit: number, cb: (Result) -> ())
	run(M.search_argv(query, limit), M.parse_list, cb)
end

function M.get(key: string, cb: (Result) -> ())
	run(M.get_argv(key), parse_one, cb)
end

return M
