--!strict
-- Run from the repo root: mise exec -- luau tests/model_test.luau

local model = require("../lib/model")
local collect = require("../lib/collect")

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
		command = "",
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

-- crumb: flat-list context, empty parts dropped
do
	eq(model.crumb(pane({})), "Work · Shell", "crumb local")
	eq(model.crumb(pane({ session_name = "devbox · Work" })), "devbox · Work · Shell", "crumb remote keeps host in session name")
	eq(model.crumb(pane({ tab_title = "" })), "Work", "crumb missing tab")
	eq(model.crumb(pane({ session_name = "" })), "Shell", "crumb missing session")
	eq(model.crumb(pane({ session_name = "", tab_title = "" })), "", "crumb no session and tab")
	eq(
		model.crumb(pane({ kind = "dir", id = "d:/Users/me/projects", cwd = "/Users/me/projects" })),
		"",
		"crumb dir entry is empty"
	)
end

-- crumb: tab part dropped when it repeats the pane, cwd, basename or program, or is too long
do
	eq(model.crumb(pane({ title = "main.go", tab_title = "main.go" })), "Work", "crumb tab equal to pane title drops")
	eq(model.crumb(pane({ title = "main.go", tab_title = "MAIN.GO" })), "Work", "crumb tab title match ignores case")
	eq(model.crumb(pane({ title = "main", tab_title = "work · main.go" })), "Work", "crumb tab containing pane title drops")
	eq(
		model.crumb(pane({ title = "other", tab_title = "/Users/me/projects/personal/tern-fff" })),
		"Work",
		"crumb tab equal to cwd drops"
	)
	eq(model.crumb(pane({ title = "other", tab_title = "tern-fff" })), "Work", "crumb tab equal to cwd basename drops")
	eq(model.crumb(pane({ title = "x", tab_title = "zsh" })), "Work", "crumb tab equal to program drops")
	eq(
		model.crumb(pane({ title = "x", tab_title = string.rep("w", 33) })),
		"Work",
		"crumb tab over 32 characters drops"
	)
	eq(
		model.crumb(pane({ title = "x", tab_title = string.rep("w", 32) })),
		"Work · " .. string.rep("w", 32),
		"crumb tab of 32 characters is kept"
	)
	eq(
		model.crumb(pane({ title = "other", tab_title = "main.go (/private/tmp/x/main.go)" })),
		"Work · main.go",
		"crumb tab strips trailing path suffix"
	)
	eq(model.crumb(pane({ title = "other", tab_title = "notes - Nvim" })), "Work · notes", "crumb tab strips trailing - Nvim")
	eq(
		model.crumb(pane({ title = "main.go", tab_title = "main.go (/private/tmp/x) - Nvim" })),
		"Work",
		"crumb stripped tab equal to pane title drops"
	)
	eq(
		model.crumb(pane({ title = "x", tab_title = "main.go (/private/tmp/x) - Nvim" })),
		"Work · main.go",
		"crumb strips both suffixes"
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

-- collect: command, last status and exit come from pane fields and cx.agents:list()
do
	local NULL: any = {} -- stands for tern.json.null: a table, never a string or number
	local cx: any = {
		session = {
			panes = function(_self: any): { any }
				return {
					{ pane = 1, tab = 10, cwd = "/Users/me/proj", program = "nvim", title = "a.txt (/Users/me/proj) - Nvim", focused = true, busy = true, at_prompt = false, running = { line = "nvim a.txt", ms = 5 }, parked = false, floating = false },
					{ pane = 2, tab = 10, cwd = "/Users/me/proj", program = "zsh", title = "/Users/me/proj", focused = false, busy = false, at_prompt = true, last = { line = "ssh x", status = 255, took_ms = 119 }, parked = false, floating = false },
					{ pane = 3, tab = 11, cwd = "/tmp", program = "sh", title = "sh", focused = false, busy = false, at_prompt = false, parked = false, floating = false },
					{ pane = 4, tab = 11, cwd = NULL, program = NULL, title = NULL, focused = false, busy = NULL, at_prompt = NULL, parked = false, floating = false },
				}
			end,
			tabs = function(_self: any): { any }
				return {
					{ id = 10, session = 1, title = "Shell", position = 1 },
					{ id = 11, session = 1, title = "Build", position = 2 },
				}
			end,
			sessions = function(_self: any): { any }
				return { { id = 1, name = "Work" } }
			end,
		},
		agents = {
			list = function(_self: any): { any }
				return {
					{ pane = 2, command = NULL, state = "idle" },
					{ pane = 3, command = "sh -c 'sleep 200'", state = "exited", exited = 255 },
				}
			end,
		},
	}
	local entries = collect.collect(cx)
	check(#entries == 4, "collect keeps every pane in order")

	-- locate() is the cheap path of the focus hook: same pin key and space name as collect()
	for _, e in entries do
		local found = collect.locate(cx, e.pane :: number)
		check(found ~= nil, "locate finds pane " .. tostring(e.pane))
		if found ~= nil then
			eq(found.key, model.pin_key(e), "locate key matches collect for pane " .. tostring(e.pane))
			eq(found.session_name, e.session_name, "locate space matches collect for pane " .. tostring(e.pane))
		end
	end
	check(collect.locate(cx, 99) == nil, "locate: unknown pane is nil")
	cx.hosts = {
		list = function(_self: any): { any }
			return { { kind = "ssh", name = "box", state = "connected", panes = { 3 } } }
		end,
	}
	local remote = collect.locate(cx, 3)
	check(remote ~= nil and remote.session_name == "box · Work", "locate prefixes a remote host's space")
	local remote_entries = collect.collect(cx)
	check(remote ~= nil and remote.key == model.pin_key(remote_entries[3]), "locate key matches collect for a remote pane")
	cx.hosts = nil

	local running = entries[1]
	eq(running.command, "nvim a.txt", "running line is the command")
	check(running.busy and running.at_prompt == false, "running pane is busy, not at prompt")
	check(running.last_status == nil and running.exited == nil, "running pane has no status")

	local failed = entries[2]
	eq(failed.command, "", "typed shell has no command")
	eq(failed.session_name, "Work", "collect joins session name")
	eq(failed.tab_title, "Shell", "collect joins tab title")
	check(failed.last_status == 255, "idle pane shows failed last status")
	check(failed.at_prompt == true, "idle pane is at prompt")

	local launched = entries[3]
	eq(launched.command, "sh -c 'sleep 200'", "launch command from agents list")
	check(launched.exited == 255, "launched pane shows exit status")
	check(launched.last_status == nil, "launched pane not at prompt has no last status")

	local nulls = entries[4]
	eq(nulls.program, "", "null program reads as empty")
	eq(nulls.cwd, "", "null cwd reads as empty")
	eq(nulls.title, "", "null title reads as empty")
	check(nulls.at_prompt == nil, "null at_prompt reads as unknown")
	check(nulls.busy == false, "null busy reads as not busy")
	eq(nulls.command, "", "pane missing from agents list has no command")
end

print("ok")
