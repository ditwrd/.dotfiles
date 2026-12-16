--!strict
-- Program -> kind (chip tone) and the muted secondary line of a row. Pure: no `tern` global.

local model = require("./model")

local M = {}

-- Program name (basename, lowercase, no leading dash) -> kind. Shells are not
-- here: they are "shell" only at an idle prompt, see classify.
local KIND_OF: { [string]: string } = {}

local function add(kind: string, names: { string })
	for _, name in ipairs(names) do
		KIND_OF[name] = kind
	end
end

add("editor", { "nvim", "vim", "vi", "view", "vimdiff", "helix", "hx", "emacs", "nano", "micro", "kak" })
add("agent", { "claude", "codex", "omp", "hermes", "gemini", "copilot", "cursor-agent", "opencode", "aider", "amp", "goose" })
add("build", { "cargo", "make", "gmake", "just", "ninja", "cmake", "meson", "gradle", "mvn", "bazel", "xcodebuild", "go", "rustc", "npm", "pnpm", "yarn" })
add("runtime", { "node", "bun", "deno", "python", "python3", "ruby", "java", "lua", "luau", "luajit", "php", "perl", "elixir", "iex", "irb", "ghci", "julia", "swift", "zig" })
add("remote", { "ssh", "mosh", "telnet", "et" })
add("infra", { "docker", "podman", "kubectl", "k9s", "helm", "terraform", "tofu", "ansible", "nix" })
add("git", { "git", "gh", "glab", "jj", "tig", "lazygit", "gitui" })
add("monitor", { "btop", "htop", "top", "glances", "gotop", "nvtop", "iotop" })
add("pager", { "less", "more", "most", "man", "bat" })
add("database", { "psql", "mysql", "sqlite3", "redis-cli", "mongosh", "pgcli", "mycli", "usql", "duckdb" })

-- Anything not listed is "other": tmux, screen, zellij, yazi, ranger, fzf, sleep,
-- and wrappers such as env, sudo, nohup, time and xargs.

local SHELLS: { [string]: boolean } = {
	zsh = true,
	bash = true,
	fish = true,
	sh = true,
	dash = true,
	ksh = true,
	nu = true,
	tcsh = true,
	csh = true,
}

local function trim(s: string): string
	return string.match(s, "^%s*(.-)%s*$") or ""
end

local function same(a: string, b: string): boolean
	return string.lower(trim(a)) == string.lower(trim(b))
end

-- Basename, lowercase, login-shell dash removed: "/bin/-zsh" -> "zsh".
local function name_of(program: string): string
	local base = string.match(trim(program), "([^/]*)$") or ""
	return (string.gsub(string.lower(base), "^%-+", ""))
end

-- Kind of a program. A shell is "shell" only when idle at a prompt; a shell
-- that runs something is a wrapper of unknown child, so "other".
function M.classify(program: string, busy: boolean, at_prompt: boolean?): string
	local name = name_of(program)
	if SHELLS[name] then
		if busy or at_prompt == false then
			return "other"
		end
		return "shell"
	end
	return KIND_OF[name] or "other"
end

-- Longest argument text shown in the secondary line; longer text ends with "…".
local ARGS_MAX = 60

-- `home` shortened to "~" wherever it starts a word.
local function tilde_in(text: string, home: string?): string
	local h = string.gsub(home or "", "/+$", "")
	if h == "" then
		return text
	end
	local out: { string } = {}
	local pos = 1
	while true do
		local s, e = string.find(text, h, pos, true)
		if s == nil or e == nil then
			break
		end
		local before = if s == 1 then " " else string.sub(text, s - 1, s - 1)
		local after = string.sub(text, e + 1, e + 1)
		if string.match(before, "%s") and (after == "" or after == "/" or string.match(after, "%s")) then
			table.insert(out, string.sub(text, pos, s - 1))
			table.insert(out, "~")
		else
			table.insert(out, string.sub(text, pos, e))
		end
		pos = e + 1
	end
	table.insert(out, string.sub(text, pos))
	return table.concat(out)
end

-- `text` cut to ARGS_MAX characters, ending in "…" when cut.
local function cut(text: string): string
	local n = utf8.len(text)
	if n == nil then
		if #text <= ARGS_MAX then
			return text
		end
		return string.sub(text, 1, ARGS_MAX) .. "…"
	end
	if n <= ARGS_MAX then
		return text
	end
	local at = utf8.offset(text, ARGS_MAX + 1)
	return string.sub(text, 1, (at or #text + 1) - 1) .. "…"
end

-- True when `text` names the cwd: its path, basename or `~` form. Needs a non-empty cwd.
local function names_cwd(text: string, cwd: string, home: string?): boolean
	return same(text, cwd) or same(text, model.basename(cwd)) or same(text, model.tilde(cwd, home))
end

-- Title rule: the title, unless empty, or it repeats the program or the cwd.
local function title_line(e: model.Entry, home: string?): string
	local program = trim(e.program)
	local title = trim(e.title)
	if title == "" or same(title, program) then
		return ""
	end
	local cwd = trim(e.cwd)
	if cwd ~= "" and names_cwd(title, cwd, home) then
		return ""
	end
	return title
end

-- Muted line under the chip. A command that starts with the program name shows
-- only its arguments, since the chip already names the program: `nvim a.txt`
-- gives `a.txt`, `cargo build` gives `build`. Arguments that are empty or name
-- the cwd fall back to the title rule. Any other command shows whole. `home`
-- makes the `~` forms match.
function M.secondary(e: model.Entry, home: string?): string
	local program = trim(e.program)
	local command = trim(e.command)
	local cwd = trim(e.cwd)
	if command ~= "" and not same(command, program) then
		local word = string.match(command, "^(%S+)") or ""
		if program == "" or name_of(word) ~= name_of(program) then
			return tilde_in(command, home)
		end
		local args = trim(string.match(command, "^%S+%s*(.-)$") or "")
		if args ~= "" then
			local shown = tilde_in(args, home)
			if cwd == "" or not (names_cwd(args, cwd, home) or names_cwd(shown, cwd, home)) then
				return cut(shown)
			end
		end
	end
	return title_line(e, home)
end

return M
