--!strict
-- fff-nav window half: palette commands and the live picker. The picker
-- matches every terminal pane by cwd, plus directories when the query has
-- fuzzy text or a `/` filter. With an empty query, rows form a tree (space,
-- tab, pane) unless the config turns `group` off. A query gives one flat list
-- ranked across every space and host. A focus hook records every focus change,
-- so recency follows native navigation too.
local collect = require("./lib/collect")
local dirs = require("./lib/dirs")
local focus = require("./lib/focus")
local kinds = require("./lib/kinds")
local helper = require("./lib/helper")
local match = require("./lib/match")
local model = require("./lib/model")
local tree = require("./lib/tree")
local state = require("./lib/state")
local once = require("./lib/once")

local MOUNT = "fff-nav"
local MAX_SHOWN = 200
local MIN_DIR_QUERY = 3
local FALLBACK_TEXT = "fff-nav: matcher helper unavailable, using built-in matcher"
local DIR_ERROR_TEXT = "fff-nav: directory search failed"
local HELPER_READY_TEXT = "fff-nav: matcher helper installed"
local NO_SPACE_LABEL = "(no space)"
local DIR_LABEL = "Directories"
-- Reserved group ids. NUL cannot appear in a session name, so they never clash.
local NO_SPACE_GROUP = "\0none"
local DIR_GROUP = "\0dir"

export type Seg = { text: string, hit: boolean }

-- One picker row as ui.luau renders it. Header rows name a space group and tab
-- rows name a tab; both are not selectable. Selectable rows use their visible
-- index as `key`. `depth` is the indent level; hierarchy is shown by indent alone.
export type Row = {
	key: string,
	depth: number, -- indent level, 0 in flat mode
	chip: string, -- program name, "dir" for directories, "" when none
	kind: string, -- kinds.classify tone, "" for group and tab rows
	segs: { Seg }, -- basename (group or tab title for headers), match-highlighted
	parent: { Seg }, -- directory part before the basename, may be empty
	secondary: string, -- muted line from kinds.secondary
	detail: string, -- group pane count or tab pane count
	status: string, -- "exit N" or "exited N", "" when none
	busy: boolean,
	offline: boolean, -- remote host not connected: row is dimmed
	pinned: boolean,
	more: boolean,
	header: boolean,
	tab: boolean,
	current: boolean, -- focused pane, or a tab holding it
	crumb: string, -- session · tab, flat mode only
}

type Model = { query: string, rows: { Row }, selected: number, shown: number, total: number }
type Toast = { level: string, text: string, sub: string? }

-- Picker lifecycle. `active` points at the one picker that is not closed.
--
--   opening --tern.ui.mount returns--------> open     (first push happens here)
--   opening --rank/dir callbacks-----------> opening  (push is a no-op: nothing mounted)
--   open    --Enter or click on a row------> closed   (activate unmounts first)
--   open    --Esc or outside click---------> closed   (Tern calls `closed`)
--   open    --another picker is opened-----> closed   (superseded, never unmounted)
-- Late callbacks from a closed picker see `phase ~= "open"` and do nothing.
type Phase = "opening" | "open" | "closed"

type Picker = {
	entries: { model.Entry },
	home: string?,
	dir_cfg: dirs.Config,
	query: string,
	parsed: match.Parsed,
	seq: number,
	selected: number,
	pane_hits: { match.Hit },
	dir_rows: { model.Entry },
	flat: { model.Entry },
	visible: { model.Entry },
	lines: { tree.Line },
	phase: Phase,
	dir_error: once.Latch, -- settles on the first directory-search error toast
	ui_font: number, -- Tern UI font size in px; 13 is the design size
}

-- Toasts raised from callbacks that carry no cx. The next event handler
-- that does have a cx flushes them.
local pending: { Toast } = {}
-- One-time notices, each a pending -> settled latch per plugin load.
local fallback_notice = once.new()
local active: Picker? = nil
-- Pane focused last. A native focus change sets it as the jump-back target.
local last_focused: { pane: number, key: string }? = nil

local function flush(cx: any)
	for _, t in pending do
		cx:toast(t.level, t.text, t.sub)
	end
	pending = {}
end

-- Ranking context. The focused pane's key is left out of the recency ranks and
-- demoted instead, so it does not take a boost for being where the user is.
local function ctx_for_rank(entries: { model.Entry }): match.Ctx
	local prev = state.get_previous()
	local previous_pane: number? = nil
	if prev ~= nil then
		previous_pane = prev.pane
	end
	local focused_key: string? = nil
	for _, e in entries do
		if e.focused then
			focused_key = model.pin_key(e)
		end
	end
	return {
		previous_pane = previous_pane,
		focused_key = focused_key,
		pins = state.pins(),
		recent = state.recent(),
		recent_sessions = state.recent_sessions(),
	}
end

-- Space group of an entry: its session name, or a reserved id for dirs and
-- for panes without a space.
local function group_id(e: model.Entry): string
	if e.kind == "dir" then
		return DIR_GROUP
	end
	if e.session_name == "" then
		return NO_SPACE_GROUP
	end
	return e.session_name
end

local function group_label(e: model.Entry): string
	if e.kind == "dir" then
		return DIR_LABEL
	end
	if e.session_name == "" then
		return NO_SPACE_LABEL
	end
	return e.session_name
end

-- Tab of a pane entry, unique across sessions. Dirs and panes without a tab
-- have none, so they sit directly under their space group.
local function tab_key(e: model.Entry): string?
	if e.kind == "dir" or e.tab == nil then
		return nil
	end
	return tostring(e.session) .. ":" .. tostring(e.tab)
end

-- Splits a label into plain and matched spans. Helper indices address
-- model.haystack, not the label, so the highlight is recomputed here on the
-- label text with the fallback scorer. That scorer works on bytes, so a label
-- with non-ASCII bytes is shown plain rather than cut mid-character.
local function segments(label: string, fuzzy: string): { Seg }
	if fuzzy == "" then
		return { { text = label, hit = false } }
	end
	local score, indices = match.score_fallback(fuzzy, label)
	if score == nil then
		return { { text = label, hit = false } }
	end
	for _, i in indices do
		if string.byte(label, i) >= 128 then
			return { { text = label, hit = false } }
		end
	end
	local segs: { Seg } = {}
	local pos = 1
	for _, i in indices do
		if i > pos then
			table.insert(segs, { text = string.sub(label, pos, i - 1), hit = false })
		end
		table.insert(segs, { text = string.sub(label, i, i), hit = true })
		pos = i + 1
	end
	if pos <= #label then
		table.insert(segs, { text = string.sub(label, pos), hit = false })
	end
	return segs
end

-- Tree mode: an empty query with `group` on. Any query gives one flat list.
local function tree_mode(p: Picker): boolean
	return p.dir_cfg.group and p.query == ""
end

-- Splits segments at byte `cut`: spans before it go to the head, spans after it
-- to the tail. A span that straddles `cut` is split and keeps its hit flag.
local function split_segs(segs: { Seg }, cut: number): ({ Seg }, { Seg })
	local head: { Seg } = {}
	local tail: { Seg } = {}
	local pos = 0
	for _, seg in segs do
		local len = #seg.text
		if pos + len <= cut then
			table.insert(head, seg)
		elseif pos >= cut then
			table.insert(tail, seg)
		else
			local k = cut - pos
			table.insert(head, { text = string.sub(seg.text, 1, k), hit = seg.hit })
			table.insert(tail, { text = string.sub(seg.text, k + 1), hit = seg.hit })
		end
		pos += len
	end
	return head, tail
end

-- Byte offset of the last `/` in the label, ignoring trailing slashes. The
-- directory part is the label up to that offset, the basename is the rest.
local function base_cut(label: string): number
	local cut = 0
	local trimmed = string.gsub(label, "/+$", "")
	for i = 1, #trimmed do
		if string.byte(trimmed, i) == 47 then
			cut = i
		end
	end
	return cut
end

-- Status chip text for a leaf: a launched program that ended, else the exit
-- status of the last command when the pane is idle at a prompt.
local function status_text(e: model.Entry): string
	if e.host_down ~= nil then
		return "host " .. e.host_down
	end
	if e.exited ~= nil then
		return "exited " .. tostring(e.exited)
	end
	if e.last_status ~= nil then
		return "exit " .. tostring(e.last_status)
	end
	return ""
end

-- Longest directory text shown before the left side is cut. The cut keeps the
-- nearest path parts, which are the ones that tell panes apart.
local PARENT_MAX = 36

-- Drops the left side of a parent path past `max` bytes and marks the cut with
-- an ellipsis. Hit flags on the kept spans survive.
local function shorten_left(segs: { Seg }, max: number): { Seg }
	local total = 0
	for _, seg in segs do
		total += #seg.text
	end
	if total <= max then
		return segs
	end
	local _, tail = split_segs(segs, total - (max - 1))
	table.insert(tail, 1, { text = "…", hit = false })
	return tail
end

-- Builds the rows for ui.luau from the lines. In tree mode each space gets a
-- group header row, each tab a tab row, and panes are leaves under them. Flat
-- rows are leaves that also carry the session and tab crumb. `selected` indexes
-- `rows`, so it counts header and tab rows too.
local function build_model(p: Picker): Model
	local pins = state.pins()
	local grouped = tree_mode(p)
	local rows: { Row } = {}
	local selected_row = 1
	for _, line in p.lines do
		local e = p.visible[line.first]
		if line.kind == "header" then
			table.insert(rows, {
				key = "h" .. tostring(#rows + 1),
				depth = 0,
				chip = "",
				kind = "",
				segs = tern.json.array({ { text = group_label(e), hit = false } }),
				parent = tern.json.array({}),
				secondary = "",
				detail = tostring(line.count),
				status = "",
				busy = false,
				offline = false,
				pinned = false,
				more = false,
				header = true,
				tab = false,
				current = false,
				crumb = "",
			})
		elseif line.kind == "tab" then
			local focused_here = false
			for j = line.first, line.first + line.count - 1 do
				if p.visible[j].focused then
					focused_here = true
				end
			end
			local detail = ""
			if line.count > 1 then
				detail = string.format("%d panes", line.count)
			end
			table.insert(rows, {
				key = "t" .. tostring(#rows + 1),
				depth = line.depth,
				chip = "",
				kind = "",
				segs = tern.json.array({ { text = e.tab_title, hit = false } }),
				parent = tern.json.array({}),
				secondary = "",
				detail = detail,
				status = "",
				busy = false,
				offline = false,
				pinned = false,
				more = false,
				header = false,
				tab = true,
				current = focused_here,
				crumb = "",
			})
		else
			if line.first == p.selected then
				selected_row = #rows + 1
			end
			local label = model.label(e, p.home, true)
			local head, tail = split_segs(segments(label, p.parsed.fuzzy), base_cut(label))
			head = shorten_left(head, PARENT_MAX)
			local dir = e.kind == "dir"
			table.insert(rows, {
				key = tostring(line.first),
				depth = line.depth,
				chip = if dir then "dir" else e.program,
				kind = if dir then "dir" else kinds.classify(e.program, e.busy, e.at_prompt),
				segs = tern.json.array(tail),
				parent = tern.json.array(head),
				secondary = kinds.secondary(e, p.home),
				detail = "",
				status = status_text(e),
				busy = e.busy,
				offline = e.host_down ~= nil,
				pinned = pins[model.pin_key(e)] == true,
				more = false,
				header = false,
				tab = false,
				current = e.focused,
				crumb = if grouped then "" else model.crumb(e),
			})
		end
	end
	local total = #p.pane_hits + #p.dir_rows
	if total > #p.visible then
		table.insert(rows, {
			key = "more",
			depth = 0,
			chip = "",
			kind = "",
			segs = tern.json.array({ { text = string.format("%d more...", total - #p.visible), hit = false } }),
			parent = tern.json.array({}),
			secondary = "",
			detail = "",
			status = "",
			busy = false,
			offline = false,
			pinned = false,
			more = true,
			header = false,
			tab = false,
			current = false,
			crumb = "",
		})
	end
	return { ui_font = p.ui_font, query = p.query, rows = tern.json.array(rows), selected = selected_row, shown = #p.visible, total = total }
end

local function push(p: Picker)
	if p.phase == "open" then
		tern.ui.update(MOUNT, build_model(p))
	end
end

-- Pane hits first, then directories, capped at MAX_SHOWN. `flat` keeps rank
-- order. `visible` is the list shown, in tree order in tree mode, and `lines`
-- lays it out as headers, tabs and leaves.
local function rebuild_visible(p: Picker)
	local combined: { model.Entry } = {}
	for _, h in p.pane_hits do
		table.insert(combined, h.entry)
	end
	for _, d in p.dir_rows do
		table.insert(combined, d)
	end
	local flat: { model.Entry } = {}
	for i = 1, math.min(#combined, MAX_SHOWN) do
		flat[i] = combined[i]
	end
	p.flat = flat
	local items: { tree.Item } = {}
	for i, e in flat do
		items[i] = { group = group_id(e), tab = tab_key(e) }
	end
	local order, lines = tree.layout(items, tree_mode(p))
	local visible: { model.Entry } = {}
	for i, idx in order do
		visible[i] = flat[idx]
	end
	p.visible = visible
	p.lines = lines
	if p.selected > #p.visible then
		p.selected = math.max(1, #p.visible)
	end
end

-- Empty query: the first entry in rank order that is not the focused pane, so
-- Enter goes to the previous hot spot and arrows walk the MRU list. Otherwise
-- the first row. Returns an index into `visible`.
local function initial_selection(p: Picker): number
	if p.query == "" then
		for _, e in p.flat do
			if not e.focused then
				for i, v in p.visible do
					if v == e then
						return i
					end
				end
			end
		end
	end
	return 1
end

local function schedule_dirs(p: Picker, my: number)
	local parsed = p.parsed
	if #parsed.session > 0 or #parsed.program > 0 then
		return
	end
	local dir_query = parsed.fuzzy
	if dir_query == "" then
		dir_query = table.concat(parsed.cwd, " ")
	end
	-- Two-character queries match nearly every path; wait for a third.
	if #dir_query < MIN_DIR_QUERY then
		return
	end
	-- Runs at once: a tern.timer scheduled from a mounted-UI event does not fire
	-- until the next UI event (notes/live-verify.md), process callbacks do.
	dirs.search(dir_query, p.dir_cfg, function(found: { model.Entry }, err: string?)
		if p.seq ~= my then
			return
		end
		if err ~= nil and helper.path() ~= nil and once.settle(p.dir_error) then
			table.insert(pending, { level = "warning", text = DIR_ERROR_TEXT, sub = err })
		end
		p.dir_rows = match.filter(dirs.merge(p.entries, found), parsed, p.home)
		rebuild_visible(p)
		push(p)
	end)
end

local function refresh(p: Picker, value: string)
	p.query = value
	p.parsed = match.parse_query(value)
	p.seq += 1
	local my = p.seq
	p.selected = 1
	p.dir_rows = {}
	match.rank(
		p.entries,
		value,
		ctx_for_rank(p.entries),
		{ limit = math.max(#p.entries, 1), home = p.home },
		function(hits: { match.Hit }, info: match.Info)
			if info.fallback and info.reason ~= match.NOT_INSTALLED and once.settle(fallback_notice) then
				table.insert(pending, { level = "info", text = FALLBACK_TEXT, sub = info.reason })
			end
			if p.seq ~= my then
				return
			end
			p.pane_hits = hits
			rebuild_visible(p)
			p.selected = initial_selection(p)
			push(p)
		end
	)
	schedule_dirs(p, my)
end

-- Moves over visible entries only, so header and tab rows are skipped.
local function move(p: Picker, delta: number)
	local n = #p.visible
	if n == 0 then
		return
	end
	p.selected = math.clamp(p.selected + delta, 1, n)
	push(p)
end

local function toggle_pin(p: Picker, index: number)
	local e = p.visible[index]
	if e == nil then
		return
	end
	state.toggle_pin(model.pin_key(e))
	push(p)
end

-- Removes the mount before acting. tern.ui.unmount does not call `closed`,
-- so the picker state is torn down here.
local function activate(p: Picker, cx: any, index: number)
	local e = p.visible[index]
	if e == nil then
		return
	end
	p.phase = "closed"
	tern.ui.unmount(MOUNT)
	if active == p then
		active = nil
	end
	if e.kind == "pane" then
		focus.navigate(cx, e, p.entries)
	else
		dirs.open(cx, e)
	end
end

local function on_event(p: Picker, ev: any, cx: any)
	if ev.ev == "input" then
		refresh(p, ev.value)
	elseif ev.ev == "shortcut" then
		if ev.value == "up" then
			move(p, -1)
		elseif ev.value == "down" then
			move(p, 1)
		elseif ev.value == "activate" then
			activate(p, cx, p.selected)
		elseif ev.value == "ctrlb" then
			toggle_pin(p, p.selected)
		end
	elseif ev.ev == "click" then
		local i = tonumber(ev.value)
		if i ~= nil then
			activate(p, cx, i)
		end
	end
	flush(cx)
end

local helper_notice = once.new()

local function helper_failed_text(reason: string): string
	return "fff-nav: helper download failed (" .. string.sub(reason, 1, 120) .. "); using built-in matcher"
end

-- Runs when a helper download settles. Success re-ranks an open picker onto the
-- helper. Failure toasts once per plugin load.
local function on_helper(path: string?, err: string?, cx: any?)
	if not once.settle(helper_notice) then
		return
	end
	if path ~= nil then
		table.insert(pending, { level = "info", text = HELPER_READY_TEXT })
		if active ~= nil and active.phase == "open" then
			refresh(active, active.query)
		end
	else
		table.insert(pending, { level = "warning", text = helper_failed_text(err or "unknown error") })
	end
	if cx ~= nil then
		flush(cx)
	end
end

-- Window mounts sit outside Tern's zoomed regions, so the picker scales itself.
-- The UI font size follows the terminal font size until `ui_font_size` is set.
local function setting_size(cx: any, key: string): number?
	local ok, size = pcall(function()
		return cx.settings:get(key)
	end)
	if ok and type(size) == "number" and size > 0 then
		return size
	end
	return nil
end

local function ui_font_size(cx: any): number
	local size = setting_size(cx, "ui_font_size") or setting_size(cx, "terminal.font_size") or 13
	return math.clamp(math.floor(size + 0.5), 8, 40)
end

local function open(cx: any)
	local previous = active
	if previous ~= nil then
		previous.phase = "closed"
	end
	local entries = collect.collect(cx)
	local p: Picker = {
		entries = entries,
		home = tern.getenv("HOME"),
		dir_cfg = dirs.load_config(),
		query = "",
		parsed = match.parse_query(""),
		seq = 0,
		selected = 1,
		pane_hits = {},
		dir_rows = {},
		flat = {},
		visible = {},
		lines = {},
		phase = "opening",
		dir_error = once.new(),
		ui_font = ui_font_size(cx),
	}
	active = p
	refresh(p, "")
	tern.ui.mount(MOUNT, {
		ui = "main",
		slot = "overlay.modal",
		model = build_model(p),
		event = function(ev: any, ecx: any)
			on_event(p, ev, ecx)
		end,
		closed = function(_reason: any)
			p.phase = "closed"
			if active == p then
				active = nil
			end
		end,
	})
	p.phase = "open"
	if helper.path() == nil then
		helper.ensure(on_helper)
	end
	flush(cx)
end

-- Runs on every focus change, native ones included. Records the focused pane's
-- recency and makes the pane focused before it the jump-back target. Panes that
-- are not listed (parked, floating) are skipped.
local function on_focus(ev: any, cx: any)
	local found = collect.locate(cx, ev.pane)
	if found == nil then
		return
	end
	local key = found.key
	local last = last_focused
	if last ~= nil and last.pane ~= ev.pane then
		state.set_previous(last.pane, last.key)
	end
	last_focused = { pane = ev.pane, key = key }
	state.note_focus(key, found.session_name)
end

tern.on("focus", function(ev: any, cx: any)
	local ok, err = pcall(on_focus, ev, cx)
	if not ok then
		tern.log.info("fff-nav focus: " .. tostring(err))
	end
end)

-- A closed pane cannot be a jump-back target: forget it right away instead
-- of waiting for the next jump to find it gone.
tern.on("pane_closed", function(ev: any, _cx: any)
	local previous = state.get_previous()
	if previous ~= nil and previous.pane == ev.pane then
		state.clear_previous()
	end
	if last_focused ~= nil and last_focused.pane == ev.pane then
		last_focused = nil
	end
end)

-- A hook that runs over its budget is paused by Tern and goes quiet. Say so,
-- so a dead-looking picker is not a mystery.
tern.on("budget", function(ev: any, cx: any)
	if ev.state ~= "paused" then
		return
	end
	local secs = math.max(1, math.floor((ev.paused_ms or 0) / 1000 + 0.5))
	cx:toast("warning", "fff-nav: " .. tostring(ev.hook) .. " ran over budget, paused for " .. tostring(secs) .. " s")
end)

tern.command({
	id = "open",
	title = "Go to terminal (by cwd)...",
	available = function(_cx: any): boolean
		return true
	end,
	keys = { "ctrl+alt+shift+m" },
	run = function(cx: any)
		open(cx)
	end,
})

tern.command({
	id = "jump-back",
	title = "Jump back to previous terminal",
	available = function(_cx: any): boolean
		return true
	end,
	keys = { "ctrl+alt+shift+i" },
	run = function(cx: any)
		focus.jump_back(cx)
	end,
})

tern.command({
	id = "toggle-pin",
	title = "Pin/unpin focused terminal",
	available = function(_cx: any): boolean
		return true
	end,
	run = function(cx: any)
		local focused: model.Entry? = nil
		for _, e in collect.collect(cx) do
			if e.focused then
				focused = e
			end
		end
		if focused == nil then
			cx:toast("info", "No focused terminal")
			return
		end
		local pinned = state.toggle_pin(model.pin_key(focused))
		local verb = "Unpinned terminal"
		if pinned then
			verb = "Pinned terminal"
		end
		cx:toast("success", verb, model.label(focused, tern.getenv("HOME")))
	end,
})
