--!strict
-- Lays out picker rows as a tree: space header, then tab lines, then pane
-- leaves. Hierarchy is carried by `depth` only; callers indent, no glyphs. Pure: no `tern` global and no model types, so tests drive it with
-- plain tables.

local M = {}

export type Item = {
	group: string, -- items with the same group share one header
	tab: string?, -- items with the same tab share one tab line; nil = leaf under the group
}

export type Line = {
	kind: "header" | "tab" | "leaf",
	depth: number, -- indent level: header 0, tab and group-level leaf 1, leaf under a tab 2; 0 in flat mode
	first: number, -- position in `order` of the line's first item
	count: number, -- items under a header or tab line; 1 for a leaf
}

type Child = { tab: string?, members: { number } }
type Group = { children: { Child }, by_tab: { [string]: Child }, size: number }

local function line(kind: "header" | "tab" | "leaf", depth: number, first: number, count: number): Line
	return { kind = kind, depth = depth, first = first, count = count }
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
			table.insert(lines, line("leaf", 0, i, 1))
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
		table.insert(lines, line("header", 0, pos + 1, g.size))
		for _, child in g.children do
			if child.tab == nil then
				pos += 1
				order[pos] = child.members[1]
				table.insert(lines, line("leaf", 1, pos, 1))
			else
				table.insert(lines, line("tab", 1, pos + 1, #child.members))
				for _, idx in child.members do
					pos += 1
					order[pos] = idx
					table.insert(lines, line("leaf", 2, pos, 1))
				end
			end
		end
	end
	return order, lines
end

return M
