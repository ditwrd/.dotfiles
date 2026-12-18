--!strict
-- Directory search for fff-nav. Runs the helper's `dirs` subcommand over the
-- configured roots and turns its hits into dir entries. Also merges dir hits
-- with pane entries and opens a directory in a new tab.

local model = require("./model")
local helper = require("./helper")
local once = require("./once")

local M = {}

export type Config = { roots: { string }, max_depth: number, group: boolean }
export type Hit = { path: string, score: number }

type ProcessResult = { status: number?, stdout: string?, stderr: string?, timed_out: boolean? }
type Runner = ({ string }, { timeout_ms: number }, (ProcessResult) -> ()) -> ()
type Host = {
	fs: { read: (string, number?) -> string },
	json: { decode: (string) -> any },
	getenv: (string) -> string?,
	plugin: { data: string },
	process: { run: Runner },
}

local DEFAULT_ROOT = "~/projects"
local DEFAULT_MAX_DEPTH = 4
local CONFIG_FILE = "/config.json"
local CONFIG_MAX_BYTES = 64 * 1024
local SEARCH_LIMIT = "12"
local SEARCH_TIMEOUT_MS = 1500

-- Test seam: replaces the tern table (fs, json, getenv, plugin, process).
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
	host_override = {
		fs = h.fs,
		json = h.json,
		getenv = h.getenv,
		plugin = h.plugin,
		process = { run = fn },
	}
end

-- Replaces a leading `~` with `home`. Returns `path` unchanged when home is unset.
local function expand_home(path: string, home: string?): string
	if home == nil or home == "" then
		return path
	end
	local h = string.gsub(home, "/+$", "")
	if path == "~" then
		return h
	end
	if string.sub(path, 1, 2) == "~/" then
		return h .. string.sub(path, 2)
	end
	return path
end

-- Decoded config file, or nil when it is missing or not valid JSON.
local function read_config(h: Host): any
	local ok, raw = pcall(h.fs.read, h.plugin.data .. CONFIG_FILE, CONFIG_MAX_BYTES)
	if not ok then
		return nil
	end
	local decoded_ok, decoded = pcall(h.json.decode, raw)
	if not decoded_ok then
		return nil
	end
	return decoded
end

-- Keeps only non-empty strings. Invalid entries are dropped, not reported.
local function parse_roots(value: any): { string }
	local roots: { string } = {}
	if type(value) == "table" then
		for _, r in value do
			if type(r) == "string" and r ~= "" then
				table.insert(roots, r)
			end
		end
	end
	return roots
end

local function parse_depth(value: any): number
	if type(value) == "number" and value >= 1 and value < math.huge then
		return math.floor(value)
	end
	return DEFAULT_MAX_DEPTH
end

-- Anything but a boolean means the default: grouping on.
local function parse_group(value: any): boolean
	if type(value) == "boolean" then
		return value
	end
	return true
end
-- Loads config from plugin data. Missing or invalid input falls back to defaults.
function M.load_config(): Config
	local h = host()
	local home = h.getenv("HOME")
	local roots: { string } = {}
	local depth = DEFAULT_MAX_DEPTH
	local group = true
	local decoded = read_config(h)
	if type(decoded) == "table" then
		roots = parse_roots(decoded.roots)
		depth = parse_depth(decoded.max_depth)
		group = parse_group(decoded.group)
	end
	if #roots == 0 then
		roots = { DEFAULT_ROOT }
	end
	for i, r in roots do
		roots[i] = expand_home(r, home)
	end
	return { roots = roots, max_depth = depth, group = group }
end

-- Turns helper hits into dir entries, keeping hit order. Invalid hits are skipped.
function M.map_hits(hits: { Hit }): { model.Entry }
	local out: { model.Entry } = {}
	for _, hit in hits do
		if type(hit) == "table" and type(hit.path) == "string" and hit.path ~= "" then
			local i = #out + 1
			out[i] = {
				kind = "dir",
				id = "d:" .. hit.path,
				cwd = hit.path,
				session_name = "",
				tab_title = "",
				program = "",
				title = "",
				command = "",
				focused = false,
				busy = false,
				index = i,
			}
		end
	end
	return out
end

-- True when a pane sits at `dir` or below it.
local function covers_pane(dir: string, panes: { model.Entry }): boolean
	local prefix = dir .. "/"
	for _, p in panes do
		local cwd = p.cwd
		if cwd ~= "" and (cwd == dir or string.sub(cwd, 1, #prefix) == prefix) then
			return true
		end
	end
	return false
end

-- Drops dirs that a pane already covers, keeping the order of the surviving dirs.
function M.merge(panes: { model.Entry }, dirs: { model.Entry }): { model.Entry }
	local out: { model.Entry } = {}
	for _, d in dirs do
		if not covers_pane(d.cwd, panes) then
			table.insert(out, d)
		end
	end
	return out
end

local function decode_hits(h: Host, text: string): { Hit }
	local decoded = h.json.decode(text)
	if type(decoded) ~= "table" or type(decoded.hits) ~= "table" then
		error("hits missing", 0)
	end
	return decoded.hits
end

-- Searches the configured roots. `cb` runs exactly once.
function M.search(query: string, cfg: Config, cb: (dirs: { model.Entry }, err: string?) -> ())
	if string.match(query, "%S") == nil then
		cb({}, nil)
		return
	end
	if #cfg.roots == 0 then
		cb({}, "no search roots")
		return
	end
	local bin = helper.path()
	if bin == nil then
		cb({}, "helper unavailable")
		return
	end

	local job = once.new()
	local function deliver(dirs: { model.Entry }, err: string?)
		once.settle(job)
		cb(dirs, err)
	end

	local function on_result(h: Host, result: ProcessResult)
		if result.timed_out then
			deliver({}, "search timed out")
			return
		end
		if result.status ~= 0 then
			deliver({}, "helper exited with status " .. tostring(result.status))
			return
		end
		local ok, hits = pcall(decode_hits, h, result.stdout or "")
		if not ok then
			deliver({}, "bad helper output")
			return
		end
		deliver(M.map_hits(hits), nil)
	end

	-- pcall covers a missing binary (tern.process.run raises at the call).
	-- Once cb has run, a failure must surface, not trigger a second cb.
	local ok, err = pcall(function()
		local h = host()
		local argv: { string } = { bin, "dirs" }
		for _, root in cfg.roots do
			table.insert(argv, "--root")
			table.insert(argv, root)
		end
		table.insert(argv, "--query")
		table.insert(argv, query)
		table.insert(argv, "--limit")
		table.insert(argv, SEARCH_LIMIT)
		table.insert(argv, "--max-depth")
		table.insert(argv, tostring(cfg.max_depth))
		h.process.run(argv, { timeout_ms = SEARCH_TIMEOUT_MS }, function(result: ProcessResult)
			on_result(h, result)
		end)
	end)
	if not ok then
		if once.is_settled(job) then
			error(err, 0)
		end
		deliver({}, "helper unavailable: " .. tostring(err))
	end
end

-- Opens a new tab at the entry's cwd and focuses it. Returns false and toasts on failure.
function M.open(cx: any, entry: model.Entry): boolean
	local ok, pane = pcall(function()
		return cx.layout:new_tab({ cwd = entry.cwd })
	end)
	if not ok then
		cx:toast("error", "Could not open tab", tostring(pane))
		return false
	end
	if pane == nil then
		cx:toast("error", "Could not open tab", "no pane returned")
		return false
	end
	local focused, ferr = pcall(function()
		cx.layout:focus(pane)
	end)
	if not focused then
		cx:toast("warning", "Opened tab but could not focus it", tostring(ferr))
	end
	return true
end

return M
