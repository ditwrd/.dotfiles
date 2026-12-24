--!strict
-- Worktrunk picker actions. Each one takes the picker state and the current
-- selection, then either types a `wt` command into the origin pane or opens a
-- new space. Takes `cx` and never reads the `tern` global, so tests pass a fake.

local model = require("./model")
local itemmodel = require("./itemmodel")
local itemview = require("./itemview")
local actions = require("./actions")
local branch = require("./branch")
local repo = require("./repo")
local wt = require("./wt")

local M = {}

type State = itemmodel.State
type Mode = itemmodel.Mode

-- Toast failures must not undo the action, so they never raise.
local function toast(cx: any, level: string, text: string)
	pcall(function()
		cx:toast(level, text)
	end)
end

-- Same row the picker selects for the mode and query, including the ":" and "#" queries.
local selected_item = itemmodel.selected_item

-- Both entry points share one tail: origin pane first, or a new space on request.
local function send(
	cx: any,
	origin: model.Entry?,
	entries: { model.Entry },
	target: actions.Target,
	in_new_space: boolean
): boolean
	if in_new_space then
		return actions.new_space(cx, entries, target)
	end
	return actions.switch_pane(cx, origin, entries, target)
end

-- Jira rows: Enter types `wt switch` for the worktree that holds the issue key,
-- or `wt switch -c` for the derived branch. A logged-out twg is typed as its login.
local function activate_jira(
	cx: any,
	st: State,
	found: wt.Repo,
	query: string,
	selected: number,
	origin: model.Entry?,
	entries: { model.Entry },
	new_space: boolean
): boolean
	local state = itemmodel.jira_state(st, query)
	if state == "logged_out" then
		return send(cx, origin, entries, actions.target_for_command(found, "twg login", ""), new_space)
	end
	if state ~= nil then
		toast(cx, "info", itemview.STATE_TEXT[state])
		return false
	end
	local iss = itemmodel.selected_issue(st, query, selected)
	if iss == nil then
		return false
	end
	local name, exists = itemmodel.jira_branch(st, iss)
	if exists then
		for _, item in wt.worktree_items(st.wts, st.prs) do
			if item.branch == name then
				return send(cx, origin, entries, actions.target_for(found, item), new_space)
			end
		end
	end
	return send(cx, origin, entries, actions.target_for_command(found, wt.create_command(name), name), new_space)
end

function M.activate(
	cx: any,
	st: State,
	mode: Mode,
	query: string,
	selected: number,
	origin: model.Entry?,
	entries: { model.Entry },
	new_space: boolean
): boolean
	local found = st.repo
	if found == nil then
		return false
	end
	if mode == "jira" then
		return activate_jira(cx, st, found, query, selected, origin, entries, new_space)
	end
	if mode == "worktrees" and string.sub(query, 1, 1) == ":" then
		local command = wt.colon_command(string.sub(query, 2))
		if command == nil then
			toast(cx, "info", "Type a worktrunk command after :")
			return false
		end
		return send(cx, origin, entries, actions.target_for_command(found, command, ""), new_space)
	end
	local item = selected_item(st, mode, query, selected)
	if item == nil then
		return false
	end
	return send(cx, origin, entries, actions.target_for(found, item), new_space)
end

-- The query is the branch name, so it is normalised first: an invalid name
-- must never reach `wt switch -c`.
function M.create(
	cx: any,
	st: State,
	query: string,
	origin: model.Entry?,
	entries: { model.Entry },
	new_space: boolean
): boolean
	if itemmodel.pr_query(query) ~= nil then
		toast(cx, "warning", "Clear the # search to name a branch")
		return false
	end
	local name = branch.normalize(query)
	if name == nil then
		toast(cx, "warning", "Type a valid branch name first")
		return false
	end
	local found = st.repo
	if found == nil then
		return false
	end
	return send(cx, origin, entries, actions.target_for_command(found, wt.create_command(name), name), new_space)
end

-- Only arms the confirm bar. The main worktree is refused here, before the
-- user is asked, so the bar never offers a removal that would fail.
function M.begin_remove(cx: any, st: State, mode: Mode, query: string, selected: number): boolean
	if mode ~= "worktrees" then
		return false
	end
	local item = selected_item(st, mode, query, selected)
	if item == nil then
		return false
	end
	if item.path == nil then
		toast(cx, "warning", "No worktree to remove")
		return false
	end
	if item.main then
		toast(cx, "warning", "Cannot remove the main worktree")
		return false
	end
	st.confirm = item
	return true
end

-- Clears the confirm bar on every call: whatever the user pressed, the bar
-- must not stay armed afterwards.
function M.confirm_remove(cx: any, st: State, origin: model.Entry?, entries: { model.Entry }): boolean
	local item = st.confirm
	st.confirm = nil
	if item == nil then
		return false
	end
	local found = st.repo
	if found == nil then
		return false
	end
	local target = actions.target_for_command(found, wt.remove_command(item), item.branch)
	return actions.switch_pane(cx, origin, entries, target)
end

local function open_issue(cx: any, st: State, query: string, selected: number): boolean
	local iss = itemmodel.selected_issue(st, query, selected)
	if iss == nil then
		return false
	end
	if iss.url == "" then
		toast(cx, "error", "No browse URL for " .. iss.key)
		return false
	end
	if repo.open_url(iss.url) then
		toast(cx, "success", "Opened " .. iss.key .. " in browser")
		return true
	end
	toast(cx, "error", "Could not open " .. iss.key .. " in browser")
	return false
end

function M.browser(cx: any, st: State, mode: Mode, query: string, selected: number): boolean
	if mode == "jira" then
		return open_issue(cx, st, query, selected)
	end
	if mode ~= "prs" then
		return false
	end
	local item = selected_item(st, mode, query, selected)
	if item == nil then
		return false
	end
	local pr = item.pr
	if pr == nil then
		return false
	end
	local label = "#" .. tostring(pr.number)
	if repo.open_url(pr.url) then
		toast(cx, "success", "Opened " .. label .. " in browser")
		return true
	end
	toast(cx, "error", "Could not open " .. label .. " in browser")
	return false
end

-- Cycles the branch type of the selected issue. Refused once a worktree holds
-- its key: the branch is then that worktree's own, so its name cannot change.
function M.jira_cycle_type(cx: any, st: State, mode: Mode, query: string, selected: number): boolean
	if mode ~= "jira" then
		return false
	end
	local iss = itemmodel.selected_issue(st, query, selected)
	if iss == nil then
		return false
	end
	local _, exists = itemmodel.jira_branch(st, iss)
	if exists then
		toast(cx, "info", "Worktree already exists: branch type unchanged")
		return false
	end
	local current = st.jira_types[iss.key] or branch.type_for(iss.type)
	local next_type = branch.cycle(current)
	st.jira_types[iss.key] = next_type
	toast(cx, "info", "Branch type: " .. next_type)
	return true
end

return M
