--!strict
-- Worktrunk actions: types a `wt` command into the origin pane when it is an
-- idle shell, otherwise opens the command in a new Tern session. Takes `cx`
-- and never reads the `tern` global, so tests pass a fake.

local model = require("./model")
local kinds = require("./kinds")
local focus = require("./focus")
local wt = require("./wt")

local M = {}

export type Target = {
	repo: wt.Repo,
	branch: string,
	path: string?,
	command: string,
	session_name: string,
}

-- Test seam: the jump used when a worktree already has an open pane.
M._navigate = focus.navigate

local SEP = " · "
local ERROR_MAX = 120

-- Only an idle shell prompt reads typed text. Anything else (busy, editor,
-- remote host down, unknown prompt state) would receive the command as input.
function M.pane_ready(origin: model.Entry?): boolean
	if origin == nil then
		return false
	end
	if origin.host_down ~= nil or origin.busy or origin.at_prompt == false then
		return false
	end
	return kinds.classify(origin.program, origin.busy, origin.at_prompt) == "shell"
end

-- Error text cut for the toast; long Tern errors would wrap the footer.
local function short_error(err: any): string
	return string.sub(tostring(err), 1, ERROR_MAX)
end

-- A failing toast must not hide the action result, so it never raises.
local function toast(cx: any, level: string, text: string, sub: string?)
	pcall(function()
		cx:toast(level, text, sub)
	end)
end

function M.target_for(repo: wt.Repo, item: wt.Item): Target
	return {
		repo = repo,
		branch = item.branch,
		path = item.path,
		command = wt.switch_command(item),
		session_name = wt.session_name(repo, item),
	}
end

-- Commands without a worktree of their own (create, colon commands) get a
-- space named after the repo and the branch. An empty branch names the repo.
function M.target_for_command(repo: wt.Repo, command: string, branch: string): Target
	local name = repo.name
	if branch ~= "" then
		name = repo.name .. SEP .. branch
	end
	return {
		repo = repo,
		branch = branch,
		path = nil,
		command = command,
		session_name = name,
	}
end

-- Types the command into the origin pane when it is ready. Otherwise the
-- command opens in a new space, with an info toast saying why.
function M.switch_pane(cx: any, origin: model.Entry?, entries: { model.Entry }, target: Target): boolean
	local pane = if origin then origin.pane else nil
	if pane ~= nil and M.pane_ready(origin) then
		local ok, err = pcall(function()
			cx:run(pane, target.command .. "\r")
		end)
		if ok then
			return true
		end
		toast(cx, "error", "Could not type into the pane", short_error(err))
		return false
	end
	toast(cx, "info", "Pane busy: opened a new space")
	return M.new_space(cx, entries, target)
end

-- Jumps to a pane already inside the worktree. Otherwise creates a session at
-- the repo root and types the command into its first pane. The whole body is
-- guarded: a failure becomes an error toast and false, never a raised error.
function M.new_space(cx: any, entries: { model.Entry }, target: Target): boolean
	local ok, res = pcall(function(): boolean
		local existing = wt.entry_in(entries, target.path or "")
		if existing ~= nil then
			return M._navigate(cx, existing, entries)
		end
		cx.sessions:create({ name = target.session_name, cwd = target.repo.root })
		cx:run(cx.session:focused(), target.command .. "\r")
		return true
	end)
	if not ok then
		toast(cx, "error", "Could not open space", short_error(res))
		return false
	end
	return res
end

return M
