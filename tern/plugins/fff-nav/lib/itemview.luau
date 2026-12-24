--!strict
-- Ranking and row building for the worktrunk picker modes (worktrees and PRs).
-- Pure: no `tern` global. Split out of window.luau so the picker stays small.
-- Highlights reuse match.score_fallback, which works on bytes, so a hit on a
-- non-ASCII byte leaves the label plain rather than cutting a character.

local match = require("./match")
local wt = require("./wt")
local issue = require("./issue")

local M = {}

export type Seg = { text: string, hit: boolean }
export type ItemRow = {
	key: string,
	depth: number,
	chip: string,
	kind: string,
	segs: { Seg },
	parent: { Seg },
	secondary: string,
	detail: string,
	status: string,
	busy: boolean,
	offline: boolean,
	pinned: boolean,
	more: boolean,
	header: boolean,
	tab: boolean,
	current: boolean,
	crumb: string,
}

type Scored<T> = { item: T, score: number, index: number }

-- Whitespace-separated query words. Each word must match on its own.
local function words(query: string): { string }
	local out: { string } = {}
	for word in string.gmatch(query, "%S+") do
		table.insert(out, word)
	end
	return out
end

-- Last path component. Trailing slashes are ignored; "" for a missing path.
local function basename(path: string?): string
	if path == nil then
		return ""
	end
	return string.match(path, "([^/]+)/*$") or ""
end

-- Every word must match the haystack. Ranked by summed score; ties keep input
-- order, so the list does not shuffle while the user types.
local function rank_by<T>(items: { T }, query: string, haystack: (T) -> string): { T }
	local terms = words(query)
	if #terms == 0 then
		return items
	end
	local hits: { Scored<T> } = {}
	for index, item in items do
		local hay = haystack(item)
		local total = 0
		local all = true
		for _, term in terms do
			local score = match.score_fallback(term, hay)
			if score == nil then
				all = false
				break
			end
			total += score
		end
		if all then
			table.insert(hits, { item = item, score = total, index = index })
		end
	end
	table.sort(hits, function(a: Scored<T>, b: Scored<T>): boolean
		if a.score ~= b.score then
			return a.score > b.score
		end
		return a.index < b.index
	end)
	local out: { T } = {}
	for i, hit in hits do
		out[i] = hit.item
	end
	return out
end

function M.rank(items: { wt.Item }, query: string): { wt.Item }
	return rank_by(items, query, wt.haystack)
end

function M.rank_issues(issues: { issue.Issue }, query: string): { issue.Issue }
	return rank_by(issues, query, function(it: issue.Issue): string
		return it.key .. " " .. it.summary .. " " .. it.status .. " " .. it.type .. " " .. it.project
	end)
end

-- Splits `label` into plain and matched spans. A hit on a non-ASCII byte makes
-- the whole label plain, as window.luau's segments does, so no character is cut.
local function segments(label: string, terms: { string }): { Seg }
	local plain: { Seg } = { { text = label, hit = false } }
	local marked: { [number]: boolean } = {}
	local any = false
	for _, term in terms do
		local score, indices = match.score_fallback(term, label)
		if score ~= nil then
			for _, i in indices do
				if string.byte(label, i) >= 128 then
					return plain
				end
				marked[i] = true
				any = true
			end
		end
	end
	if not any then
		return plain
	end
	-- Runs of equal hit flags. Hits are ASCII, so every cut lands between characters.
	local segs: { Seg } = {}
	local i = 1
	while i <= #label do
		local hit = marked[i] == true
		local j = i
		while j < #label and (marked[j + 1] == true) == hit do
			j += 1
		end
		table.insert(segs, { text = string.sub(label, i, j), hit = hit })
		i = j + 1
	end
	return segs
end

-- One picker row. The chip names the item kind; the kind picks the tone, so a
-- worktree with an open PR shows its PR tone while keeping the "wt" chip.
function M.row(item: wt.Item, query: string, index: number): ItemRow
	local pr = item.pr
	local chip = if item.kind == "pr" and pr ~= nil then "#" .. tostring(pr.number) elseif item.main then "main" else "wt"
	local kind = if pr ~= nil then (if pr.draft then "pr-draft" else "pr") elseif item.main then "main" else "wt"
	local label = item.branch
	if label == "" then
		-- Detached worktrees have no branch; the directory name stands in.
		label = basename(item.path)
	end
	return {
		key = tostring(index),
		depth = 0,
		chip = chip,
		kind = kind,
		segs = segments(label, words(query)),
		parent = {},
		secondary = if pr ~= nil then pr.title else basename(item.path),
		detail = "",
		status = if pr ~= nil and pr.draft then "draft" else "",
		busy = false,
		offline = false,
		pinned = false,
		more = false,
		header = false,
		tab = false,
		current = item.current,
		crumb = "",
	}
end

-- One Jira issue row. The label is "KEY summary"; the status is the secondary text.
function M.jira_row(it: issue.Issue, query: string, index: number): ItemRow
	local label = it.key .. " " .. it.summary
	return {
		key = tostring(index),
		depth = 0,
		chip = string.lower(it.type),
		kind = if string.lower(it.type) == "bug" then "jira-bug" else "jira",
		segs = segments(label, words(query)),
		parent = {},
		secondary = it.status,
		detail = it.priority or "",
		status = "",
		busy = false,
		offline = false,
		pinned = false,
		more = false,
		header = false,
		tab = false,
		current = false,
		crumb = "",
	}
end

export type JiraState = "loading" | "logged_out" | "missing" | "error" | "empty"

local STATE_TEXT: { [string]: string } = {
	loading = "Loading Jira issues...",
	logged_out = "Not logged in. Press Enter to run twg login",
	missing = "twg not found. Install the Teamwork Graph CLI (twg), then run twg login",
	error = "Jira request failed",
	empty = "No open issues assigned to you",
}
M.STATE_TEXT = STATE_TEXT

-- A non-issue row for the Jira list. An error keeps the command's message when it has one.
function M.state_row(state: JiraState, message: string?, index: number): ItemRow
	local label = if state == "error" and message ~= nil and message ~= "" then message else M.STATE_TEXT[state]
	return {
		key = tostring(index),
		depth = 0,
		chip = "",
		kind = "jira-state",
		segs = { { text = label, hit = false } },
		parent = {},
		secondary = "",
		detail = "",
		status = "",
		busy = false,
		offline = false,
		pinned = false,
		more = false,
		header = false,
		tab = false,
		current = false,
		crumb = "",
	}
end

return M
