--!strict
-- Run from the repo root: mise exec -- luau tests/tree_test.luau

local tree = require("../lib/tree")

local function eq(got: any, want: any, what: string)
	if got ~= want then
		error(string.format("FAIL: %s\n  got:  %q\n  want: %q", what, tostring(got), tostring(want)), 2)
	end
end

-- One line per entry: kind, prefix, first, count.
local function summary(lines: { tree.Line }): { string }
	local out: { string } = {}
	for _, l in lines do
		table.insert(out, string.format("%s|%s|%d|%d", l.kind, l.prefix, l.first, l.count))
	end
	return out
end

local function joined(lines: { tree.Line }): string
	return table.concat(summary(lines), "\n")
end

local function eq_lines(lines: { tree.Line }, want: { string }, what: string)
	eq(joined(lines), table.concat(want, "\n"), what)
end

local function eq_order(order: { number }, want: { number }, what: string)
	eq(table.concat(order, ","), table.concat(want, ","), what)
end

local DIR = "\0dir"

-- A single-pane tab is not collapsed: it gets its own tab line and a leaf.
do
	local order, lines = tree.layout({ { group = "Work", tab = "1" } }, true)
	eq_order(order, { 1 }, "single pane order")
	eq_lines(lines, {
		"header||1|1",
		"tab|└─|1|1",
		"leaf|   └─|1|1",
	}, "single-pane tab stays a tab line")
end

-- Last tab takes "└─"; earlier tabs take "├─" and their leaves carry "│  ".
do
	local items: { tree.Item } = {
		{ group = "Work", tab = "1" },
		{ group = "Work", tab = "1" },
		{ group = "Work", tab = "2" },
		{ group = "Work", tab = "3" },
		{ group = "Work", tab = "3" },
	}
	local order, lines = tree.layout(items, true)
	eq_order(order, { 1, 2, 3, 4, 5 }, "tabs already contiguous keep order")
	eq_lines(lines, {
		"header||1|5",
		"tab|├─|1|2",
		"leaf|│  ├─|1|1",
		"leaf|│  └─|2|1",
		"tab|├─|3|1",
		"leaf|│  └─|3|1",
		"tab|└─|4|2",
		"leaf|   ├─|4|1",
		"leaf|   └─|5|1",
	}, "last tab uses └─, non-last tabs use │")
end

-- Directories root: leaves sit directly under the header, no tab level.
do
	local items: { tree.Item } = {
		{ group = DIR, tab = nil },
		{ group = DIR, tab = nil },
		{ group = DIR, tab = nil },
	}
	local order, lines = tree.layout(items, true)
	eq_order(order, { 1, 2, 3 }, "dir order")
	eq_lines(lines, {
		"header||1|3",
		"leaf|├─|1|1",
		"leaf|├─|2|1",
		"leaf|└─|3|1",
	}, "dirs have no tab level")
end

-- A tabless item among tabbed ones is a leaf at group level: no guide column
-- is added for it, and it counts as a sibling of the tabs.
do
	local items: { tree.Item } = {
		{ group = "Work", tab = "1" },
		{ group = "Work", tab = nil },
	}
	local _, lines = tree.layout(items, true)
	eq_lines(lines, {
		"header||1|2",
		"tab|├─|1|1",
		"leaf|│  └─|1|1",
		"leaf|└─|2|1",
	}, "tabless leaf sits at group level")
end

-- Tabs and groups are ordered by their first item; members keep input order.
-- Rank order therefore gives tabs ordered by their hottest pane.
do
	local items: { tree.Item } = {
		{ group = "Work", tab = "2" },
		{ group = "Home", tab = "9" },
		{ group = "Work", tab = "1" },
		{ group = "Work", tab = "2" },
	}
	local order, lines = tree.layout(items, true)
	eq_order(order, { 1, 4, 3, 2 }, "groups and tabs by first appearance")
	eq_lines(lines, {
		"header||1|3",
		"tab|├─|1|2",
		"leaf|│  ├─|1|1",
		"leaf|│  └─|2|1",
		"tab|└─|3|1",
		"leaf|   └─|3|1",
		"header||4|1",
		"tab|└─|4|1",
		"leaf|   └─|4|1",
	}, "headers and tabs appear in first-appearance order")
end

-- A tab with no items (all filtered out) has no line.
do
	local items: { tree.Item } = {
		{ group = "Work", tab = "2" },
	}
	local _, lines = tree.layout(items, true)
	eq(#lines, 3, "only the present tab is laid out")
	eq(lines[2].kind, "tab", "remaining tab line")
	eq(lines[2].count, 1, "tab count is its visible panes")
end

-- Flat mode: identity order, leaves only, no prefix.
do
	local items: { tree.Item } = {
		{ group = "Work", tab = "1" },
		{ group = "Home", tab = "9" },
		{ group = "Work", tab = "1" },
	}
	local order, lines = tree.layout(items, false)
	eq_order(order, { 1, 2, 3 }, "flat keeps order")
	eq_lines(lines, {
		"leaf||1|1",
		"leaf||2|1",
		"leaf||3|1",
	}, "flat has no headers, tabs or prefixes")
end

print("ok")
