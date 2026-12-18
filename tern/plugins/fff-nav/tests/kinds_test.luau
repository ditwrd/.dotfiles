--!strict
-- Run from the repo root: mise exec -- luau tests/kinds_test.luau

local kinds = require("../lib/kinds")
local model = require("../lib/model")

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
		cwd = "/Users/me/proj",
		program = "zsh",
		title = "",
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

-- classify: names, wrappers and path/login-shell forms
do
	eq(kinds.classify("nvim", false), "editor", "nvim is editor")
	eq(kinds.classify("vim", false), "editor", "vim is editor")
	eq(kinds.classify("/usr/bin/nvim", false), "editor", "absolute path is stripped")
	eq(kinds.classify("NVIM", false), "editor", "name is case-insensitive")
	eq(kinds.classify("claude", false), "agent", "claude is agent")
	eq(kinds.classify("omp", false), "agent", "omp is agent")
	eq(kinds.classify("cargo", true), "build", "cargo is build")
	eq(kinds.classify("go", true), "build", "go is build")
	eq(kinds.classify("node", true), "runtime", "node is runtime")
	eq(kinds.classify("python3", true), "runtime", "python3 is runtime")
	eq(kinds.classify("ssh", true), "remote", "ssh is remote")
	eq(kinds.classify("docker", true), "infra", "docker is infra")
	eq(kinds.classify("kubectl", true), "infra", "kubectl is infra")
	eq(kinds.classify("git", false), "git", "git is git")
	eq(kinds.classify("lazygit", false), "git", "lazygit is git")
	eq(kinds.classify("btop", false), "monitor", "btop is monitor")
	eq(kinds.classify("less", false), "pager", "less is pager")
	eq(kinds.classify("psql", false), "database", "psql is database")
	eq(kinds.classify("tmux", false), "other", "tmux is other")
	eq(kinds.classify("zellij", false), "other", "zellij is other")
	eq(kinds.classify("yazi", false), "other", "yazi is other")
	eq(kinds.classify("fzf", false), "other", "fzf is other")
	eq(kinds.classify("env", true), "other", "wrapper env is other")
	eq(kinds.classify("sleep", true), "other", "sleep is other")
	eq(kinds.classify("", false), "other", "empty program is other")
	eq(kinds.classify("zsh", false, true), "shell", "idle zsh at prompt is shell")
	eq(kinds.classify("-zsh", false, true), "shell", "login shell -zsh is shell")
	eq(kinds.classify("/bin/-bash", false), "shell", "login shell with path is shell")
	eq(kinds.classify("fish", false), "shell", "fish without prompt info is shell when idle")
	eq(kinds.classify("sh", true), "other", "busy sh is other")
	eq(kinds.classify("zsh", true), "other", "busy zsh is other")
	eq(kinds.classify("sh", false, false), "other", "sh not at prompt is other")
end

-- secondary: command wins, title hidden when it repeats something
do
	eq(
		kinds.secondary(pane({ program = "cargo", command = "cargo build", title = "x", busy = true }), HOME),
		"build",
		"command arguments replace the program name"
	)
	eq(
		kinds.secondary(pane({ program = "zsh", command = "zsh", title = "tern-fff" }), HOME),
		"tern-fff",
		"command equal to program is ignored"
	)
	eq(
		kinds.secondary(pane({ program = "Claude", command = "claude", title = "t" }), HOME),
		"t",
		"command equal to program ignores case"
	)
	eq(
		kinds.secondary(pane({ program = "nvim", title = "a.txt (/Users/me/proj) - Nvim", cwd = "/Users/me/proj" }), HOME),
		"a.txt (/Users/me/proj) - Nvim",
		"nvim title is kept"
	)
	eq(kinds.secondary(pane({ title = "" }), HOME), "", "empty title hides")
	eq(kinds.secondary(pane({ title = "zsh", program = "zsh" }), HOME), "", "title equal to program hides")
	eq(kinds.secondary(pane({ title = "ZSH", program = "zsh" }), HOME), "", "title equal to program ignores case")
	eq(kinds.secondary(pane({ title = "/Users/me/proj" }), HOME), "", "title equal to cwd hides")
	eq(kinds.secondary(pane({ title = "  /Users/me/proj  " }), HOME), "", "cwd match trims whitespace")
	eq(kinds.secondary(pane({ title = "proj" }), HOME), "", "title equal to cwd basename hides")
	eq(kinds.secondary(pane({ title = "PROJ" }), HOME), "", "basename match ignores case")
	eq(kinds.secondary(pane({ title = "~/proj" }), HOME), "", "title equal to tilde cwd hides")
	eq(kinds.secondary(pane({ title = "~/proj" }), nil), "~/proj", "tilde form needs home to match")
	eq(kinds.secondary(pane({ title = "tern-fff", cwd = "" }), HOME), "tern-fff", "no cwd keeps title")
	eq(kinds.secondary(pane({ title = "build step", command = "" }), HOME), "build step", "useful title shown")
	eq(kinds.secondary(pane({ title = "x", command = "   " }), HOME), "x", "blank command is not a command")
	eq(kinds.secondary(pane({ program = "node", command = "npm run dev", title = "t" }), HOME), "npm run dev", "other command shown whole")
	eq(
		kinds.secondary(pane({ program = "nvim", command = "nvim /Users/me/proj/main.go", title = "main.go (/Users/me/proj/main.go) - Nvim" }), HOME),
		"~/proj/main.go",
		"nvim path shortened with home"
	)
	eq(kinds.secondary(pane({ program = "nvim", command = "/usr/bin/nvim main.go" }), HOME), "main.go", "program path stripped from command")
	eq(
		kinds.secondary(pane({ program = "nvim", command = "nvim --cmd 'set notitle' main.go" }), HOME),
		"--cmd 'set notitle' main.go",
		"nvim flags kept"
	)
	eq(
		kinds.secondary(pane({ program = "nvim", command = "nvim " .. string.rep("a", 70) }), HOME),
		string.rep("a", 60) .. "…",
		"long arguments cut to 60 characters"
	)
	eq(kinds.secondary(pane({ program = "nvim", command = "nvim /Users/me/proj", title = "" }), HOME), "", "arguments equal to cwd fall back to empty title")
	eq(kinds.secondary(pane({ program = "nvim", command = "nvim /Users/me/proj", title = "x" }), HOME), "x", "arguments equal to cwd fall back to title")
	eq(kinds.secondary(pane({ program = "nvim", command = "nvim proj", title = "" }), HOME), "", "arguments equal to cwd basename fall back")
	eq(kinds.secondary(pane({ program = "nvim", command = "nvim ~/proj", title = "" }), HOME), "", "tilde arguments equal to cwd fall back")
	eq(kinds.secondary(pane({ program = "claude", command = "claude", title = "" }), HOME), "", "claude with no arguments shows nothing")
	eq(
		kinds.secondary(pane({ program = "nvim", command = "nvim", title = "a.txt (/Users/me/proj) - Nvim" }), HOME),
		"a.txt (/Users/me/proj) - Nvim",
		"bare nvim keeps title"
	)
end

print("ok")
