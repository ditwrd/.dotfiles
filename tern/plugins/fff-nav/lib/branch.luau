--!strict
-- Turns typed query text into a git-valid branch name for `wt switch -c`. Pure: no `tern` global.

local M = {}

-- Collapses runs that git forbids. Re-runs until stable because dropping a
-- character can create a new run (e.g. "a.~.b" → "a..b").
local function collapse(s: string): string
	while true do
		local t = string.gsub(s, "%.%.+", ".")
		t = string.gsub(t, "@{", "@")
		t = string.gsub(t, "/+", "/")
		if t == s then
			return s
		end
		s = t
	end
end

-- Strips edge characters git rejects. Re-runs until stable because removing
-- ".lock" can expose a "." before it ("x.lock." → "x").
local function strip_edges(s: string): string
	while true do
		local t = string.gsub(s, "^[%-%./]+", "")
		t = string.gsub(t, "[%./]+$", "")
		t = string.gsub(t, "%.lock$", "")
		if t == s then
			return s
		end
		s = t
	end
end

-- Returns nil when nothing valid is left. Whitespace is trimmed before runs
-- become "-", so "  add thing " gives "add-thing" rather than "-add-thing-".
function M.normalize(raw: string): string?
	local s = string.match(raw, "^%s*(.-)%s*$") or ""
	s = string.gsub(s, "%s+", "-")
	-- Characters git forbids in ref names, plus control characters.
	s = string.gsub(s, "[~%^:%?%*%[\\%c]", "")
	s = strip_edges(collapse(s))
	-- A lone "@" is also rejected by git.
	if s == "" or s == "@" then
		return nil
	end
	return s
end

M.TYPES = { "feat", "fix", "hotfix", "chore" }

-- Maps a Jira issue type to a branch type prefix. Unknown types become "feat".
function M.type_for(issue_type: string): string
	local t = string.lower(issue_type)
	if t == "bug" then
		return "fix"
	elseif t == "hotfix" then
		return "hotfix"
	end
	return "feat"
end

-- Returns the next entry of M.TYPES, wrapping; unknown input gives "feat".
function M.cycle(current: string): string
	for i, t in M.TYPES do
		if t == current then
			return M.TYPES[i % #M.TYPES + 1]
		end
	end
	return "feat"
end

local function trim_dashes(s: string): string
	local t = string.gsub(s, "^%-+", "")
	t = string.gsub(t, "%-+$", "")
	return t
end

-- Lower-cases the summary into a dash-separated slug of at most 40 chars.
local function slugify(summary: string): string
	local s = string.gsub(string.lower(summary), "[^a-z0-9]+", "-")
	s = trim_dashes(s)
	if #s <= 40 then
		return s
	end
	local head = string.sub(s, 1, 40)
	local last_dash: number? = nil
	local pos = string.find(head, "-", 1, true)
	while pos do
		last_dash = pos
		pos = string.find(head, "-", pos + 1, true)
	end
	if last_dash then
		head = string.sub(head, 1, last_dash - 1)
	end
	return trim_dashes(head)
end

-- Builds "type/KEY-slug" for `wt switch -c`. Falls back to "type/KEY" when the
-- full name is not a valid branch.
function M.name(type_: string, key: string, summary: string): string
	local base = type_ .. "/" .. key
	local slug = slugify(summary)
	local full = slug ~= "" and base .. "-" .. slug or base
	return M.normalize(full) or base
end

local function is_alnum(c: string): boolean
	return string.match(c, "^[A-Za-z0-9]$") ~= nil
end

-- Returns the 1-based index of the first worktree whose branch holds `key` as a
-- whole token, compared case-insensitively. A key digit run must not continue
-- into a longer number, and a letter or digit must not precede the key.
function M.find_worktree(worktrees: { { branch: string } }, key: string): number?
	local lkey = string.lower(key)
	for i, wt in worktrees do
		if wt.branch ~= "" then
			local lb = string.lower(wt.branch)
			local start = 1
			while true do
				local s, e = string.find(lb, lkey, start, true)
				if not s or not e then
					break
				end
				local before = if s > 1 then string.sub(lb, s - 1, s - 1) else ""
				local after = string.sub(lb, e + 1, e + 1)
				if (before == "" or not is_alnum(before)) and (after == "" or not string.match(after, "^%d$")) then
					return i
				end
				start = s + 1
			end
		end
	end
	return nil
end

return M
