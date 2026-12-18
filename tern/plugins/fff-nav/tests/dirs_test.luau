--!strict
-- Run from repo root: mise exec -- luau tests/dirs_test.luau

local dirs = require("../lib/dirs")
local model = require("../lib/model")

local failures = 0

local function check(name: string, cond: boolean, detail: string?)
	if not cond then
		failures += 1
		print("FAIL: " .. name .. (if detail then " (" .. detail .. ")" else ""))
	end
end

local function eq(name: string, got: any, want: any)
	check(name, got == want, "got " .. tostring(got) .. " want " .. tostring(want))
end

local function pane(cwd: string): model.Entry
	return {
		kind = "pane",
		command = "",
		id = "p:" .. cwd,
		session_name = "",
		tab_title = "",
		cwd = cwd,
		program = "zsh",
		title = "",
		focused = false,
		busy = false,
		index = 0,
	}
end

local function dir(path: string): model.Entry
	return {
		kind = "dir",
		command = "",
		id = "d:" .. path,
		session_name = "",
		tab_title = "",
		cwd = path,
		program = "",
		title = "",
		focused = false,
		busy = false,
		index = 0,
	}
end

local function cwds(list: { model.Entry }): string
	local out: { string } = {}
	for _, e in list do
		table.insert(out, e.cwd)
	end
	return table.concat(out, ",")
end

-- merge
do
	eq("merge: dir equal to pane cwd is dropped", cwds(dirs.merge({ pane("/a/b") }, { dir("/a/b"), dir("/a/c") })), "/a/c")
	eq("merge: dir above pane cwd is dropped", cwds(dirs.merge({ pane("/a/b/c") }, { dir("/a/b"), dir("/x") })), "/x")
	eq(
		"merge: shared string prefix is kept",
		cwds(dirs.merge({ pane("/a/bc") }, { dir("/a/b") })),
		"/a/b"
	)
	eq(
		"merge: unrelated pane keeps dir",
		cwds(dirs.merge({ pane("/home/u/x") }, { dir("/home/u/projects") })),
		"/home/u/projects"
	)
	eq("merge: order of dirs preserved", cwds(dirs.merge({}, { dir("/3"), dir("/1"), dir("/2") })), "/3,/1,/2")
	eq("merge: panes are not returned", cwds(dirs.merge({ pane("/p") }, { dir("/d") })), "/d")
	eq("merge: empty pane cwd covers nothing", cwds(dirs.merge({ pane("") }, { dir("/d") })), "/d")
end

-- map_hits
do
	local out = dirs.map_hits({ { path = "/a/x", score = 10 }, { path = "/b", score = 5 } })
	eq("map_hits: count", #out, 2)
	eq("map_hits: order", cwds(out), "/a/x,/b")
	eq("map_hits: kind", out[1].kind, "dir")
	eq("map_hits: id", out[1].id, "d:/a/x")
	eq("map_hits: index first", out[1].index, 1)
	eq("map_hits: index second", out[2].index, 2)
	eq("map_hits: not focused", out[1].focused, false)
	eq("map_hits: no program", out[1].program, "")

	local skipped = dirs.map_hits({ { path = "", score = 1 }, { path = "/c", score = 2 } })
	eq("map_hits: empty path skipped", cwds(skipped), "/c")
	eq("map_hits: index contiguous after skip", skipped[1].index, 1)

	eq("map_hits: empty input", #dirs.map_hits({}), 0)
end

if failures == 0 then
	print("ok")
else
	print("failures: " .. tostring(failures))
	error("dirs tests failed")
end
