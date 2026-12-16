--!strict
-- Lays out picker rows as a tree: space header, then tab lines, then pane
-- leaves. Pure: no `tern` global and no model types, so tests drive it with
-- plain tables.

local M = {}

export type Item = {
	group: string, -- items with the same group share one header
	tab: string?, -- items with the same tab share one tab line; nil = leaf under the group
}

export type Line = {
	kind: "header" | "tab" | "leaf",
	prefix: string, -- connector text; "" for headers and flat rows
	first: number, -- position in `order` of the line's first item
	count: number, -- items under a header or tab line; 1 for a leaf
}

M.BRANCH = "├─"
M.LAST = "└─"
M.PIPE = "│  "
M.SPACE = "   "

type Child = { tab: string?, members: { number } }
type Group = { children: { Child }, by_tab: { [string]: Child }, size: number }

local function line(kind: "header" | "tab" | "leaf", prefix: string, first: number, count: number): Line
	return { kind = kind, prefix = prefix, first = first, count = count }
end

-- Returns `order`, a permutation of the input indices, and `lines` in display
-- order. With `tree` on, every group and every tab in `order` is contiguous.
-- Groups and tabs keep first-appearance order, and members keep input order,
-- so callers that pass rank order get recency order. With `tree` off, the
-- order is unchanged and every item is a leaf with no prefix.
function M.layout(items: { Item }, tree: boolean): ({ number }, { Line })
	local order: { number } = {}
	local lines: { Line } = {}
	if not tree then
		for i = 1, #items do
			order[i] = i
			table.insert(lines, line("leaf", "", i, 1))
		end
		return order, lines
	end

	local group_order: { string } = {}
	local groups: { [string]: Group } = {}
	for i, item in items do
		local g = groups[item.group]
		if g == nil then
			g = { children = {}, by_tab = {}, size = 0 }
			groups[item.group] = g
			table.insert(group_order, item.group)
		end
		g.size += 1
		local existing = if item.tab ~= nil then g.by_tab[item.tab] else nil
		local child: Child
		if existing ~= nil then
			child = existing
		else
			child = { tab = item.tab, members = {} }
			table.insert(g.children, child)
			if item.tab ~= nil then
				g.by_tab[item.tab] = child
			end
		end
		table.insert(child.members, i)
	end

	local pos = 0
	for _, id in group_order do
		local g = groups[id]
		table.insert(lines, line("header", "", pos + 1, g.size))
		for c, child in g.children do
			local last_child = c == #g.children
			local branch = if last_child then M.LAST else M.BRANCH
			if child.tab == nil then
				pos += 1
				order[pos] = child.members[1]
				table.insert(lines, line("leaf", branch, pos, 1))
			else
				table.insert(lines, line("tab", branch, pos + 1, #child.members))
				local guide = if last_child then M.SPACE else M.PIPE
				for m, idx in child.members do
					pos += 1
					order[pos] = idx
					local leaf_branch = if m == #child.members then M.LAST else M.BRANCH
					table.insert(lines, line("leaf", guide .. leaf_branch, pos, 1))
				end
			end
		end
	end
	return order, lines
end

return M
