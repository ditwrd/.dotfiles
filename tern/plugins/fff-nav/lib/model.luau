--!strict
-- Entry model shared by collect, match and the picker. Pure: no `tern` global.

local M = {}

export type Entry = {
	kind: "pane" | "dir",
	id: string, -- "p:<pane>" for panes, "d:<path>" for dirs
	pane: number?, -- opaque, pass back unchanged
	session: number?,
	session_name: string, -- "" if none
	tab: number?,
	position: number?,
	tab_title: string,
	cwd: string, -- "" = unknown
	program: string,
	title: string,
	focused: boolean,
	busy: boolean,
	host_down: string?, -- connection state of a remote host that is not "connected"; nil otherwise
	remote: boolean?, -- pane lives on another host, so its cwd is not a path on this machine
	at_prompt: boolean?, -- nil = unknown (dir entries, or no shell integration)
	command: string, -- what runs in the pane: running line, else launch command; "" if none
	last_status: number?, -- exit status of the last command, when idle at a prompt and not 0
	exited: number?, -- exit status of a launched program that ended
	index: number, -- original order
}

local LABEL_CWD_MAX = 48
local ELLIPSIS_SLASH = "…/"

-- Replaces a leading `home` with "~". Returns `path` unchanged when home is unset.
function M.tilde(path: string, home: string?): string
	if home == nil then
		return path
	end
	local h = string.gsub(home, "/+$", "")
	if h == "" then
		return path
	end
	if path == h then
		return "~"
	end
	if string.sub(path, 1, #h + 1) == h .. "/" then
		return "~" .. string.sub(path, #h + 1)
	end
	return path
end

local function char_count(s: string): number
	return utf8.len(s) or #s
end

-- Byte index where the last `k` characters of `s` start.
local function tail_start(s: string, k: number): number
	if utf8.len(s) then
		return utf8.offset(s, -k) or 1
	end
	return math.max(1, #s - k + 1)
end

-- Keeps the leaf of a path: when cut, the result starts with "…/" and is at most `max` chars.
function M.truncate_left(s: string, max: number): string
	if char_count(s) <= max then
		return s
	end
	if max <= 0 then
		return ""
	end
	local keep = max - 2
	if keep < 1 then
		return "…"
	end
	local tail = string.sub(s, tail_start(s, keep))
	local slash = string.find(tail, "/", 1, true)
	if slash then
		tail = string.sub(tail, slash + 1)
	end
	return ELLIPSIS_SLASH .. tail
end

-- Lowercase search text: session, tab, program, title, then cwd in three forms.
function M.haystack(e: Entry, home: string?): string
	local parts: { string } = {}
	for _, s in ipairs({ e.session_name, e.tab_title, e.program, e.title }) do
		if s ~= "" then
			table.insert(parts, s)
		end
	end
	if e.cwd ~= "" then
		table.insert(parts, e.cwd)
		table.insert(parts, M.basename(e.cwd))
		table.insert(parts, M.tilde(e.cwd, home))
	end
	return string.lower(table.concat(parts, " "))
end

-- Session name and tab title of an entry, empty parts dropped.
local function session_tab(e: Entry): { string }
	local parts: { string } = {}
	for _, s in ipairs({ e.session_name, e.tab_title }) do
		if s ~= "" then
			table.insert(parts, s)
		end
	end
	return parts
end

-- Row label: "<session> › <tab> · <~/short/cwd>", empty parts dropped. With `in_tree`, the tree lines already show the session and tab, so only the cwd (or program) is left. Dir entries: "<~path>".
function M.label(e: Entry, home: string?, in_tree: boolean?): string
	local loc = ""
	if e.cwd ~= "" then
		loc = M.truncate_left(M.tilde(e.cwd, home), LABEL_CWD_MAX)
	end
	if e.kind == "dir" then
		return loc
	end
	local left = ""
	if in_tree ~= true then
		left = table.concat(session_tab(e), " › ")
	end
	if left ~= "" and loc ~= "" then
		return left .. " · " .. loc
	end
	if left ~= "" then
		return left
	end
	if loc ~= "" then
		return loc
	end
	if e.program ~= "" then
		return e.program
	end
	return "terminal"
end

-- Tab tiers of the crumb: a tab title repeating the pane (title, cwd, program) or
-- too long to help is dropped. Auto-derived titles carry a " (/path)" or " - Nvim"
-- suffix, which is stripped before comparing.
local TAB_CRUMB_MAX = 32

local function trim_ws(s: string): string
	return string.match(s, "^%s*(.-)%s*$") or ""
end

-- Drops a trailing " (/path…)" and " - Nvim" from a tab or pane title.
local function strip_title(s: string): string
	local t = trim_ws(s)
	local at = string.find(t, " (/", 1, true)
	if at then
		t = string.sub(t, 1, at - 1)
	end
	t = string.gsub(t, " %- [Nn][Vv][Ii][Mm]$", "")
	return trim_ws(t)
end

-- Tab part of the crumb, or "" when it is dropped.
local function crumb_tab(e: Entry): string
	local tab = strip_title(e.tab_title)
	if tab == "" then
		return ""
	end
	local lt = string.lower(tab)
	local title = string.lower(strip_title(e.title))
	if title ~= "" and (lt == title or string.find(lt, title, 1, true) ~= nil) then
		return ""
	end
	for _, ref in ipairs({ e.cwd, M.basename(e.cwd), e.program }) do
		if ref ~= "" and lt == string.lower(trim_ws(ref)) then
			return ""
		end
	end
	if char_count(tab) > TAB_CRUMB_MAX then
		return ""
	end
	return tab
end

-- Flat-list context of a pane: "<session> · <tab>", empty parts dropped. A
-- remote session is already "<host> · <space>" (collect.luau), so its host
-- shows too. Dir entries have none.
function M.crumb(e: Entry): string
	if e.kind == "dir" then
		return ""
	end
	local parts: { string } = {}
	if e.session_name ~= "" then
		table.insert(parts, e.session_name)
	end
	local tab = crumb_tab(e)
	if tab ~= "" then
		table.insert(parts, tab)
	end
	return table.concat(parts, " · ")
end

-- Secondary text: program, plus "(busy)" when busy. Dir entries: "dir".
function M.detail(e: Entry): string
	if e.kind == "dir" then
		return "dir"
	end
	local parts: { string } = {}
	if e.program ~= "" then
		table.insert(parts, e.program)
	end
	if e.busy then
		table.insert(parts, "(busy)")
	end
	return table.concat(parts, " ")
end

-- Stable across restarts: session name and cwd, not ids.
function M.key_of(session_name: string, cwd: string): string
	return session_name .. "\t" .. cwd
end

function M.pin_key(e: Entry): string
	return M.key_of(e.session_name, e.cwd)
end

-- Last path component; trailing slashes ignored. "/" gives "".
function M.basename(path: string): string
	local trimmed = string.gsub(path, "/+$", "")
	return string.match(trimmed, "([^/]*)$") or ""
end

return M
