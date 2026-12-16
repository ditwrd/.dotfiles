--!strict
-- Run from the repo root: mise exec -- luau tests/model_test.luau

local model = require("../lib/model")

local function check(cond: boolean, what: string)
	if not cond then
		error("FAIL: " .. what, 2)
	end
end

local function eq(got: string, want: string, what: string)
	if got ~= want then
		error(string.format("FAIL: %s\n  got:  %q\n  want: %q", what, got, want), 2)
	end
end

local HOME = "/Users/me"

local function pane(overrides: { [string]: any }): model.Entry
	local e: model.Entry = {
		kind = "pane",
		id = "p:1",
		pane = 1,
		session = 1,
		session_name = "Work",
		tab = 2,
		position = 1,
		tab_title = "Shell",
		cwd = "/Users/me/projects/personal/tern-fff",
		program = "zsh",
		title = "tern-fff",
		focused = false,
		busy = false,
		index = 1,
	}
	for k, v in pairs(overrides) do
		(e :: any)[k] = v
	end
	return e
end

-- haystack
do
	local hs = model.haystack(pane({}), HOME)
	check(string.find(hs, "/users/me/projects/personal/tern-fff", 1, true) ~= nil, "haystack has full cwd")
	check(string.find(hs, "tern-fff", 1, true) ~= nil, "haystack has basename")
	check(string.find(hs, "~/projects/personal/tern-fff", 1, true) ~= nil, "haystack has tilde cwd")
	check(string.find(hs, "work", 1, true) ~= nil, "haystack has session name")
	check(hs == string.lower(hs), "haystack is lowercase")

	local no_cwd = model.haystack(pane({ cwd = "" }), HOME)
	check(string.find(no_cwd, "~", 1, true) == nil, "cwd '' adds no tilde part")
	check(string.find(no_cwd, "users", 1, true) == nil, "cwd '' adds no path part")
	check(string.find(no_cwd, "  ", 1, true) == nil, "cwd '' leaves no empty part")
	check(string.find(no_cwd, "work", 1, true) ~= nil, "cwd '' keeps other parts")
end

-- tilde
do
	eq(model.tilde("/Users/me/a/b", HOME), "~/a/b", "tilde under home")
	eq(model.tilde("/Users/me", HOME), "~", "tilde home itself")
	eq(model.tilde("/Users/mex/a", HOME), "/Users/mex/a", "tilde ignores prefix sibling")
	eq(model.tilde("/tmp/x", HOME), "/tmp/x", "tilde outside home")
	eq(model.tilde("/Users/me/a", nil), "/Users/me/a", "tilde without home")
	eq(model.tilde("/Users/me/a", "/Users/me/"), "~/a", "tilde trailing slash in home")
end

-- truncate_left
do
	eq(model.truncate_left("/a/b/c/leaf", 10), "…/c/leaf", "truncate keeps whole segments")
	eq(model.truncate_left("/a/b/c/leaf", 11), "/a/b/c/leaf", "truncate leaves fitting path alone")
	local cut = model.truncate_left("/very/long/path/to/some/deep/leaf-directory", 20)
	local n = utf8.len(cut)
	check(n ~= nil and n <= 20, "truncate result fits max")
	check(string.sub(cut, -14) == "leaf-directory", "truncate keeps the leaf")
	check(string.sub(cut, 1, 4) == "…/", "truncate prefixes ellipsis slash")
	eq(model.truncate_left("abcdefgh", 4), "…/gh", "truncate leaf without slash")
end

-- label
do
	eq(model.label(pane({}), HOME), "Work › Shell · ~/projects/personal/tern-fff", "label full")
	eq(model.label(pane({}), HOME, true), "~/projects/personal/tern-fff", "label drops session and tab in tree")
	eq(model.label(pane({ cwd = "", program = "vim" }), HOME, true), "vim", "label in tree falls back to program")
	eq(
		model.label(pane({ session_name = "" }), HOME),
		"Shell · ~/projects/personal/tern-fff",
		"label drops empty session"
	)
	eq(
		model.label(pane({ tab_title = "" }), HOME),
		"Work · ~/projects/personal/tern-fff",
		"label drops empty tab"
	)
	eq(
		model.label(pane({ session_name = "", tab_title = "" }), HOME),
		"~/projects/personal/tern-fff",
		"label drops both names"
	)
	eq(model.label(pane({ cwd = "", tab_title = "" }), HOME), "Work", "label drops empty cwd")
	eq(
		model.label(
			pane({ kind = "dir", id = "d:/Users/me/projects", session_name = "", tab_title = "", cwd = "/Users/me/projects" }),
			HOME
		),
		"~/projects",
		"label dir entry is its path"
	)
end

-- pin_key
do
	eq(model.pin_key(pane({})), "Work\t/Users/me/projects/personal/tern-fff", "pin_key session and cwd")
	eq(model.pin_key(pane({ cwd = "" })), "Work\t", "pin_key with unknown cwd")
	check(
		model.pin_key(pane({ id = "p:9", pane = 9, tab = 9, position = 4 })) == model.pin_key(pane({})),
		"pin_key ignores ids and position"
	)
end

-- basename and detail
do
	eq(model.basename("/a/b/c"), "c", "basename leaf")
	eq(model.basename("/a/b/c/"), "c", "basename trailing slash")
	eq(model.basename("/"), "", "basename root")
	eq(model.detail(pane({ busy = true })), "zsh (busy)", "detail busy marker")
	eq(model.detail(pane({})), "zsh", "detail idle")
end

print("ok")
