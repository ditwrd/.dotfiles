--!strict
-- Worktrunk (`wt`) worktrees and GitHub PRs as plain tables, plus the rows and
-- shell commands the picker needs. Pure: takes decoded JSON, never runs a process.

local model = require("./model")

local M = {}

export type Worktree = {
	branch: string,
	path: string,
	main: boolean,
	current: boolean,
	previous: boolean,
	detached: boolean,
	subject: string,
}
export type Pr = {
	number: number,
	title: string,
	branch: string,
	author: string,
	draft: boolean,
	url: string,
	cross_repo: boolean,
}
export type Repo = { root: string, name: string, default_branch: string }
export type Item = {
	id: string, -- "w:<branch or path>" | "pr:<number>"
	kind: "worktree" | "pr",
	branch: string, -- "" for a detached worktree
	path: string?, -- worktree path if a worktree exists
	pr: Pr?, -- attached PR, if any
	main: boolean,
	current: boolean,
}

local function text(v: any): string
	if type(v) == "string" then
		return v
	end
	return ""
end

local function basename(path: string): string
	return string.match(path, "([^/]+)/*$") or ""
end

-- Bare when every character is safe for the shell. Empty input must still
-- become '' or the shell drops the argument.
local function quote(s: string): string
	if s ~= "" and not string.find(s, "[^A-Za-z0-9_@%%+=:,./%-]") then
		return s
	end
	return "'" .. (string.gsub(s, "'", "'\\''")) .. "'"
end

-- Returns no repo on failure: a missing main worktree means we cannot tell
-- which repo the rows belong to.
function M.parse_list(doc: any): ({ Worktree }, Repo?, string?)
	-- Fields are read through `any` locals: narrowing the decoded document in place
	-- would leave only the keys the type() checks mention.
	local items: any = if type(doc) == "table" then doc.items else nil
	if type(items) ~= "table" then
		return {}, nil, "malformed wt output"
	end
	local wts: { Worktree } = {}
	local root: string? = nil
	for _, entry in ipairs(items) do
		local item: any = entry
		local wtd: any = if type(item) == "table" then item.worktree else nil
		local path: any = if type(wtd) == "table" then wtd.path else nil
		if type(path) == "string" and path ~= "" then
			local head: any = if type(item.head) == "table" then item.head else {}
			local w: Worktree = {
				branch = text(item.branch),
				path = path,
				main = wtd.main == true,
				current = wtd.current == true,
				previous = wtd.previous == true,
				detached = wtd.detached == true,
				subject = text(head.subject),
			}
			table.insert(wts, w)
			if w.main and root == nil then
				root = w.path
			end
		end
	end
	if root == nil then
		return {}, nil, "no main worktree"
	end
	local repo_doc: any = if type(doc) == "table" then doc.repo else nil
	local default_branch: any = if type(repo_doc) == "table" then repo_doc.default_branch else nil
	local repo: Repo = {
		root = root,
		name = basename(root),
		default_branch = text(default_branch),
	}
	return wts, repo, nil
end

-- Malformed entries are skipped one by one; only a non-array document is an error.
function M.parse_prs(doc: any): ({ Pr }, string?)
	if type(doc) ~= "table" then
		return {}, "malformed gh output"
	end
	local prs: { Pr } = {}
	for _, entry in ipairs(doc) do
		local p: any = entry
		local number: any = if type(p) == "table" then p.number else nil
		local branch: any = if type(p) == "table" then p.headRefName else nil
		if type(number) == "number" and type(branch) == "string" then
			local author: any = if type(p.author) == "table" then p.author else {}
			local pr: Pr = {
				number = number,
				title = text(p.title),
				branch = branch,
				author = text(author.login),
				draft = p.isDraft == true,
				url = text(p.url),
				cross_repo = p.isCrossRepository == true,
			}
			table.insert(prs, pr)
		end
	end
	return prs, nil
end

-- A fork PR can share a branch name with a local worktree, so cross-repo PRs
-- never attach.
function M.worktree_items(wts: { Worktree }, prs: { Pr }): { Item }
	local items: { Item } = {}
	for _, w in ipairs(wts) do
		local attached: Pr? = nil
		if w.branch ~= "" then
			for _, p in ipairs(prs) do
				if p.branch == w.branch and not p.cross_repo then
					attached = p
					break
				end
			end
		end
		local item: Item = {
			id = if w.branch ~= "" then "w:" .. w.branch else "w:" .. w.path,
			kind = "worktree",
			branch = w.branch,
			path = w.path,
			pr = attached,
			main = w.main,
			current = w.current,
		}
		table.insert(items, item)
	end
	return items
end

-- PR items are never the main worktree: the "main" chip belongs to worktree rows.
function M.pr_items(prs: { Pr }, wts: { Worktree }): { Item }
	local items: { Item } = {}
	for _, p in ipairs(prs) do
		local path: string? = nil
		local current = false
		if not p.cross_repo then
			for _, w in ipairs(wts) do
				if w.branch ~= "" and w.branch == p.branch then
					path = w.path
					current = w.current
					break
				end
			end
		end
		local item: Item = {
			id = "pr:" .. tostring(p.number),
			kind = "pr",
			branch = p.branch,
			path = path,
			pr = p,
			main = false,
			current = current,
		}
		table.insert(items, item)
	end
	return items
end

-- Lowercase text the picker fuzzy-matches against, in a fixed order.
function M.haystack(item: Item): string
	local parts: { string } = {}
	if item.branch ~= "" then
		table.insert(parts, item.branch)
	end
	local pr = item.pr
	if pr then
		table.insert(parts, "#" .. tostring(pr.number))
		if pr.title ~= "" then
			table.insert(parts, pr.title)
		end
		if pr.author ~= "" then
			table.insert(parts, pr.author)
		end
	end
	if item.path then
		local name = basename(item.path)
		if name ~= "" then
			table.insert(parts, name)
		end
	end
	return string.lower(table.concat(parts, " "))
end

M.quote = quote

-- PRs without a worktree have no branch on disk, so `wt switch` takes the PR
-- number and worktrunk checks it out. Detached worktrees have no branch, so the path is used.
function M.switch_command(item: Item): string
	if item.kind == "pr" and item.path == nil and item.pr then
		return "wt switch pr:" .. tostring(item.pr.number)
	end
	if item.branch == "" then
		return "wt switch " .. quote(item.path or "")
	end
	return "wt switch " .. quote(item.branch)
end

function M.create_command(branch: string): string
	return "wt switch -c " .. quote(branch)
end

function M.remove_command(item: Item): string
	local target = if item.branch ~= "" then item.branch else (item.path or "")
	return "wt remove " .. quote(target)
end

function M.colon_command(rest: string): string?
	local trimmed = string.match(rest, "^%s*(.-)%s*$") or ""
	if trimmed == "" then
		return nil
	end
	return "wt " .. trimmed
end

function M.session_name(repo: Repo, item: Item): string
	local label = if item.branch ~= "" then item.branch else basename(item.path or "")
	return repo.name .. " · " .. label
end

-- Match on a path boundary: "/a/b" must not claim a pane in "/a/bc".
function M.entry_in(entries: { model.Entry }, path: string): model.Entry?
	if path == "" then
		return nil
	end
	local prefix = if string.sub(path, -1) == "/" then path else path .. "/"
	for _, e in ipairs(entries) do
		if e.kind == "pane" and e.host_down == nil then
			if e.cwd == path or string.sub(e.cwd, 1, #prefix) == prefix then
				return e
			end
		end
	end
	return nil
end

return M
