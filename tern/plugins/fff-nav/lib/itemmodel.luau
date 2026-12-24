--!strict
-- View model for the worktrunk picker modes (worktrees and PRs). Holds what
-- `wt` and `gh` returned and turns it into the rows, hints and bar text the
-- picker shows. Process calls go through lib/repo.luau's seam, so this module
-- stays free of the `tern` global.

local branch = require("./branch")
local issue = require("./issue")
local itemview = require("./itemview")
local repo = require("./repo")
local wt = require("./wt")

local M = {}

export type Mode = "worktrees" | "prs" | "jira"
export type JiraStatus = "idle" | "loading" | "ready" | "logged_out" | "missing" | "error"
export type JiraSearch = {
	query: string,
	issues: { issue.Issue },
	loading: boolean,
	error: string?,
}
export type State = {
	repo: wt.Repo?,
	wts: { wt.Worktree },
	prs: { wt.Pr },
	loading: boolean,
	loaded: boolean,
	load_error: string?,
	gh_error: string?,
	confirm: wt.Item?,
	jira_issues: { issue.Issue },
	jira_status: JiraStatus,
	jira_error: string?,
	jira_search: JiraSearch?,
	jira_types: { [string]: string },
}
export type View = {
	rows: { itemview.ItemRow },
	selected: number,
	shown: number,
	total: number,
	placeholder: string,
	hints: { { keys: string, label: string } },
	empty: string,
	bar_text: string,
	bar_kind: string,
}

-- Rows past this cap are not built, so a repo with many PRs costs the same per keystroke.
local MAX_ROWS = 200
local NOT_A_REPO = "not a git repo"

local WORKTREE_PLACEHOLDER = "worktrunk branch, #pr, or :command"
local PR_PLACEHOLDER = "pull request title, #number, branch"
local JIRA_PLACEHOLDER = "Jira issue, /search text, or KEY-123"
local WORKTREE_HINTS = {
	{ keys = "↵", label = "switch" },
	{ keys = "⇧↵", label = "new space" },
	{ keys = "ctrl+n", label = "create" },
	{ keys = "ctrl+x", label = "remove" },
	{ keys = "esc", label = "close" },
}
local PR_HINTS = {
	{ keys = "↵", label = "switch" },
	{ keys = "⇧↵", label = "new space" },
	{ keys = "ctrl+b", label = "browser" },
	{ keys = "esc", label = "close" },
}

local JIRA_HINTS = {
	{ keys = "↵", label = "worktree" },
	{ keys = "⇧↵", label = "new space" },
	{ keys = "ctrl+b", label = "browser" },
	{ keys = "ctrl+r", label = "refresh" },
	{ keys = "ctrl+y", label = "branch type" },
	{ keys = "esc", label = "close" },
}

function M.new(): State
	return {
		repo = nil,
		wts = {},
		prs = {},
		loading = false,
		loaded = false,
		load_error = nil,
		gh_error = nil,
		confirm = nil,
		jira_issues = {},
		jira_status = "idle",
		jira_error = nil,
		jira_search = nil,
		jira_types = {},
	}
end

-- wt words "not a git repo" several ways; the picker shows one short form.
local function load_failure(err: string?): string
	local text = err or "worktrunk (wt) failed"
	if string.find(text, "not a git", 1, true) ~= nil then
		return NOT_A_REPO
	end
	return text
end

-- Loads worktrees for `cwd`, then PRs in the background. Runs once per state.
-- `loading` stays set until the PRs settle, so the PR mode can tell "still
-- fetching" from "fetched, none open".
function M.load(st: State, cwd: string?, on_change: () -> ())
	if st.loaded or st.loading then
		return
	end
	if cwd == nil or cwd == "" then
		st.load_error = NOT_A_REPO
		st.loaded = true
		on_change()
		return
	end
	st.loading = true
	repo.load_worktrees(cwd, function(wts, r, err)
		if r == nil then
			st.load_error = load_failure(err)
			st.loaded = true
			st.loading = false
			on_change()
			return
		end
		st.repo = r
		st.wts = wts
		st.prs = repo.cached_prs(r.root) or {}
		st.loaded = true
		on_change()
		repo.load_prs(r, function(prs, perr)
			-- A failed refresh keeps the cached list; only the error is recorded.
			if perr ~= nil then
				st.gh_error = perr
			else
				st.prs = prs
				st.gh_error = nil
			end
			st.loading = false
			on_change()
		end)
	end)
end

-- ":" in worktrees mode runs a worktrunk command instead of filtering rows.
local function is_command(query: string): boolean
	return string.sub(query, 1, 1) == ":"
end

-- "#" in worktrees mode searches open pull requests instead of worktrees: "#123"
-- by number, "#auth" by title, branch or author, a bare "#" lists them all.
-- Returns the text to rank PRs by, or nil when the query is not a PR search.
function M.pr_query(query: string): string?
	if string.sub(query, 1, 1) ~= "#" then
		return nil
	end
	local rest = string.match(string.sub(query, 2), "^%s*(.-)%s*$") or ""
	if string.match(rest, "^%d+$") ~= nil then
		return "#" .. rest
	end
	return rest
end

-- The text rows are ranked and highlighted by.
local function needle(mode: Mode, query: string): string
	if mode == "worktrees" then
		return M.pr_query(query) or query
	end
	return query
end

function M.items(st: State, mode: Mode, query: string): { wt.Item }
	if mode == "worktrees" then
		if is_command(query) then
			return {}
		end
		if M.pr_query(query) ~= nil then
			return itemview.rank(wt.pr_items(st.prs, st.wts), needle(mode, query))
		end
		return itemview.rank(wt.worktree_items(st.wts, st.prs), query)
	end
	if mode == "jira" then
		return {}
	end
	return itemview.rank(wt.pr_items(st.prs, st.wts), query)
end

local function clamp_selected(selected: number, shown: number): number
	return math.clamp(selected, 1, math.max(shown, 1))
end

-- A Jira query is "/text" for a server search, a bare KEY-123 for one issue,
-- and anything else for the local filter over the cached issues.
function M.jira_query(query: string): ("local" | "search" | "key", string)
	if string.sub(query, 1, 1) == "/" then
		return "search", string.match(string.sub(query, 2), "^%s*(.-)%s*$") or ""
	end
	local trimmed = string.match(query, "^%s*(.-)%s*$") or ""
	if string.match(trimmed, "^%a[%w]*%-%d+$") ~= nil then
		return "key", string.upper(trimmed)
	end
	return "local", query
end

-- The issue rows for `query`. A key shows the cached issue with that key, else the
-- server result for it; a search shows the server result for its text.
function M.jira_issues(st: State, query: string): { issue.Issue }
	local kind, text = M.jira_query(query)
	if kind == "local" then
		return itemview.rank_issues(st.jira_issues, text)
	end
	if kind == "key" then
		local found: { issue.Issue } = {}
		for _, iss in itemview.rank_issues(st.jira_issues, text) do
			if iss.key == text then
				table.insert(found, iss)
			end
		end
		if #found > 0 then
			return found
		end
	end
	local search = st.jira_search
	if search ~= nil and search.query == text then
		return search.issues
	end
	return {}
end

-- The state row shown in place of issue rows, or nil when issue rows exist.
function M.jira_state(st: State, query: string): itemview.JiraState?
	if #M.jira_issues(st, query) > 0 then
		return nil
	end
	local status = st.jira_status
	if status == "logged_out" then
		return "logged_out"
	end
	if status == "missing" then
		return "missing"
	end
	if status == "error" then
		return "error"
	end
	if #st.jira_issues == 0 and (status == "loading" or status == "idle") then
		return "loading"
	end
	local kind, text = M.jira_query(query)
	if kind ~= "local" then
		local search = st.jira_search
		if search == nil or search.query ~= text or search.loading then
			return "loading"
		end
		if search.error ~= nil then
			return "error"
		end
	end
	return "empty"
end

-- The text under an error state: the cache's error, else the search's.
function M.jira_message(st: State, query: string): string?
	if st.jira_status == "error" then
		return st.jira_error
	end
	local kind, text = M.jira_query(query)
	local search = st.jira_search
	if kind ~= "local" and search ~= nil and search.query == text then
		return search.error
	end
	return nil
end

-- The issue under the selection, nil when the state row shows.
function M.selected_issue(st: State, query: string, selected: number): issue.Issue?
	local issues = M.jira_issues(st, query)
	local shown = math.min(#issues, MAX_ROWS)
	if shown == 0 then
		return nil
	end
	return issues[clamp_selected(selected, shown)]
end

-- How many selectable rows the mode shows, so arrow keys know where the list ends.
-- A Jira state row is not selectable, so it counts as none.
function M.count(st: State, mode: Mode, query: string): number
	if mode == "jira" then
		return math.min(#M.jira_issues(st, query), MAX_ROWS)
	end
	return #M.items(st, mode, query)
end

-- The branch a Jira issue maps to, and whether a worktree already holds it.
function M.jira_branch(st: State, iss: issue.Issue): (string, boolean)
	-- Cast: Worktree has more fields than find_worktree reads, and Luau tables are invariant.
	local idx = branch.find_worktree(st.wts :: any, iss.key)
	if idx ~= nil then
		return st.wts[idx].branch, true
	end
	local type_ = st.jira_types[iss.key] or branch.type_for(iss.type)
	return branch.name(type_, iss.key, iss.summary), false
end

local function empty_text(st: State, mode: Mode, shown: number): string
	if shown > 0 then
		return ""
	end
	if st.load_error ~= nil then
		return st.load_error
	end
	if mode == "worktrees" then
		return if st.loading then "Loading worktrunk..." else "No matches"
	end
	if st.gh_error ~= nil and #st.prs == 0 then
		return "gh: " .. st.gh_error
	end
	return if st.loading then "Loading pull requests..." else "No matches"
end

-- Confirm wins over everything. Only worktrees mode has a create hint or a command line.
local function bar_for(st: State, mode: Mode, query: string, selected: number): (string, string)
	local confirm = st.confirm
	if confirm ~= nil then
		local label = if confirm.branch ~= "" then confirm.branch else (confirm.path or "")
		return "Remove " .. label .. "?  ↵ yes, any other key cancels", "confirm"
	end
	if mode == "jira" then
		local iss = M.selected_issue(st, query, selected)
		if iss == nil then
			return "", ""
		end
		local name, exists = M.jira_branch(st, iss)
		return (if exists then "↵ switch to " else "↵ create ") .. name, "info"
	end
	if mode ~= "worktrees" or query == "" then
		return "", ""
	end
	if M.pr_query(query) ~= nil then
		return "Pull requests: ↵ switches to the selected one", "info"
	end
	if is_command(query) then
		local command = wt.colon_command(string.sub(query, 2))
		if command == nil then
			return "Type a worktrunk command after :", "info"
		end
		return "↵ run: " .. command, "info"
	end
	return "ctrl+n create: " .. (branch.normalize(query) or "invalid name"), "info"
end

-- The Jira list: issue rows, or one state row in their place.
local function jira_view(st: State, query: string, selected: number): View
	local kind, text = M.jira_query(query)
	local rows: { itemview.ItemRow } = {}
	local total = 0
	local shown = 1
	local state = M.jira_state(st, query)
	if state ~= nil then
		rows[1] = itemview.state_row(state, M.jira_message(st, query), 1)
	else
		local issues = M.jira_issues(st, query)
		total = #issues
		shown = math.min(total, MAX_ROWS)
		local needle_text = if kind == "local" then text else ""
		for i = 1, shown do
			rows[i] = itemview.jira_row(issues[i], needle_text, i)
		end
	end
	local bar_text, bar_kind = bar_for(st, "jira", query, selected)
	return {
		rows = rows,
		selected = clamp_selected(selected, shown),
		shown = shown,
		total = total,
		placeholder = JIRA_PLACEHOLDER,
		hints = JIRA_HINTS,
		empty = "",
		bar_text = bar_text,
		bar_kind = bar_kind,
	}
end

function M.view(st: State, mode: Mode, query: string, selected: number): View
	if mode == "jira" then
		return jira_view(st, query, selected)
	end
	local items = M.items(st, mode, query)
	local total = #items
	local shown = math.min(total, MAX_ROWS)
	local rows: { itemview.ItemRow } = {}
	for i = 1, shown do
		rows[i] = itemview.row(items[i], needle(mode, query), i)
	end
	local text, kind = bar_for(st, mode, query, selected)
	local worktrees = mode == "worktrees"
	return {
		rows = rows,
		selected = clamp_selected(selected, shown),
		shown = shown,
		total = total,
		placeholder = if worktrees then WORKTREE_PLACEHOLDER else PR_PLACEHOLDER,
		hints = if worktrees then WORKTREE_HINTS else PR_HINTS,
		empty = empty_text(st, mode, shown),
		bar_text = text,
		bar_kind = kind,
	}
end

-- The item behind the row `selected` points at in M.view, or nil with no rows.
function M.selected_item(st: State, mode: Mode, query: string, selected: number): wt.Item?
	local items = M.items(st, mode, query)
	local shown = math.min(#items, MAX_ROWS)
	if shown == 0 then
		return nil
	end
	return items[clamp_selected(selected, shown)]
end

return M
