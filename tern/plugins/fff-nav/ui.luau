--!strict
-- Picker view for fff-nav. The window half owns all state. This file renders
-- the model it receives and forwards input back as events. Selectable row keys
-- are the row's index in the picker's visible list, and that index is the click
-- payload. Header and tab rows are never bound, so clicks on them do nothing.
type Seg = { text: string, hit: boolean }
type Row = {
	key: string,
	prefix: string,
	chip: string,
	kind: string,
	segs: { Seg },
	parent: { Seg },
	secondary: string,
	detail: string,
	status: string,
	busy: boolean,
	pinned: boolean,
	more: boolean,
	header: boolean,
	tab: boolean,
	current: boolean,
	crumb: string,
}

-- Footer hints, one kbd key and its label each.
local HINTS = {
	{ keys = "^v", label = "move" },
	{ keys = "↵", label = "open" },
	{ keys = "ctrl+b", label = "pin" },
	{ keys = "esc", label = "close" },
}

-- Shown when nothing matches. Each example uses a prefix the matcher parses:
-- `@` session, `!` program, `/` directory, and bare words fuzzy-match.
local TIPS = {
	{ keys = "nvim", note = "fuzzy match on name, program or path" },
	{ keys = "@work", note = "panes in the session named work" },
	{ keys = "!nvim", note = "panes running the program nvim" },
	{ keys = "/api", note = "panes whose directory matches api" },
}

local payloads: { [string]: string } = {}
local row_keys: { string } = {}

local function add_key(k: string)
	table.insert(row_keys, k)
end

local function render_segs(ui: any, parent: string, segs: { Seg })
	for j, seg in ipairs(segs) do
		local sk = parent .. tostring(j)
		ui.el(sk, parent, "span")
		if seg.hit then
			ui.classes(sk, "fff-hit")
		end
		ui.text(sk, seg.text)
	end
end

-- Group and tab header rows. Headers are not bound, so clicks do nothing.
local function render_header(ui: any, rk: string, row: Row)
	ui.el(rk, "list", "li")
	ui.classes(rk, if row.tab then "fff-tab" else "fff-group")
	ui.el(rk .. "g", rk, "span")
	ui.classes(rk .. "g", "fff-gut")
	if row.prefix ~= "" then
		ui.el(rk .. "p", rk, "span")
		ui.classes(rk .. "p", "fff-tree")
		ui.text(rk .. "p", row.prefix)
	end
	ui.el(rk .. "n", rk, "span")
	ui.classes(rk .. "n", if row.tab and row.current then "fff-name fff-name-cur" else "fff-name")
	ui.text(rk .. "n", row.segs[1].text)
	if row.detail ~= "" then
		ui.el(rk .. "c", rk, "span")
		ui.classes(rk .. "c", "fff-detail")
		ui.text(rk .. "c", row.detail)
	end
end

local function render_row(ui: any, rk: string, row: Row, selected: boolean)
	ui.el(rk, "list", "li")
	if row.more then
		ui.classes(rk, "fff-more")
		ui.el(rk .. "t", rk, "span")
		ui.text(rk .. "t", row.segs[1].text)
		return
	end
	payloads[rk] = row.key
	ui.classes(rk, if selected then "fff-row fff-sel" else "fff-row")
	ui.bind(rk, "click")
	ui.el(rk .. "g", rk, "span")
	ui.classes(rk .. "g", "fff-gut")
	if row.busy then
		ui.el(rk .. "b", rk .. "g", "span")
		ui.classes(rk .. "b", "fff-busy")
	end
	if row.prefix ~= "" then
		ui.el(rk .. "p", rk, "span")
		ui.classes(rk .. "p", "fff-tree")
		ui.text(rk .. "p", row.prefix)
	end
	if row.chip ~= "" then
		ui.el(rk .. "c", rk, "span")
		ui.classes(rk .. "c", "fff-chip fff-k-" .. row.kind)
		ui.text(rk .. "c", row.chip)
	end
	ui.el(rk .. "path", rk, "span")
	ui.classes(rk .. "path", "fff-path")
	if #row.parent > 0 then
		ui.el(rk .. "pp", rk .. "path", "span")
		ui.classes(rk .. "pp", "fff-parent")
		render_segs(ui, rk .. "pp", row.parent)
	end
	ui.el(rk .. "pb", rk .. "path", "span")
	ui.classes(rk .. "pb", "fff-base")
	render_segs(ui, rk .. "pb", row.segs)
	if row.secondary ~= "" then
		ui.el(rk .. "sec", rk, "span")
		ui.classes(rk .. "sec", "fff-sec")
		ui.text(rk .. "sec", row.secondary)
	end
	if row.status ~= "" then
		ui.el(rk .. "st", rk, "span")
		ui.classes(rk .. "st", "fff-status")
		ui.text(rk .. "st", row.status)
	end
	if row.pinned then
		ui.el(rk .. "pin", rk, "span")
		ui.classes(rk .. "pin", "fff-pin")
		ui.text(rk .. "pin", "pinned")
	end
	if row.current then
		ui.el(rk .. "cur", rk, "span")
		ui.classes(rk .. "cur", "fff-cur")
		ui.text(rk .. "cur", "current")
	end
	if row.crumb ~= "" then
		ui.el(rk .. "cr", rk, "span")
		ui.classes(rk .. "cr", "fff-crumb")
		ui.text(rk .. "cr", row.crumb)
	end
end

-- Empty list: the no-results message with tips, or a plain note when the
-- query is empty and there are no panes at all.
local function render_empty(ui: any, query: string)
	ui.el("empty", "list", "li")
	ui.classes("empty", "fff-empty")
	add_key("empty")
	if query == "" then
		ui.text("empty", "No panes to show")
		return
	end
	ui.text("empty", "No matches")
	ui.el("tiphead", "list", "li")
	ui.classes("tiphead", "fff-tiphead")
	ui.text("tiphead", "Try")
	add_key("tiphead")
	for i, tip in ipairs(TIPS) do
		local tk = "tip" .. tostring(i)
		ui.el(tk, "list", "li")
		ui.classes(tk, "fff-tip")
		ui.el(tk .. "k", tk, "span")
		ui.classes(tk .. "k", "fff-kbd")
		ui.text(tk .. "k", tip.keys)
		ui.el(tk .. "n", tk, "span")
		ui.classes(tk .. "n", "fff-tipnote")
		ui.text(tk .. "n", tip.note)
		add_key(tk)
	end
end

local function sync(ui: any, model: any)
	ui.field("q", model.query or "")
	ui.text("count", string.format("%d/%d", model.shown or 0, model.total or 0))
	for _, k in row_keys do
		ui.remove(k)
	end
	row_keys = {}
	payloads = {}
	local rows: { Row } = model.rows or {}
	if #rows == 0 then
		render_empty(ui, model.query or "")
		return
	end
	for i, row in rows do
		local rk = "r" .. row.key
		add_key(rk)
		if row.header or row.tab then
			render_header(ui, rk, row)
		else
			render_row(ui, rk, row, i == model.selected)
		end
	end
end

return {
	mount = function(ui: any, model: any)
		row_keys = {}
		payloads = {}
		ui.el("root", "", "section")
		ui.classes("root", "fff-root")
		ui.el("card", "root", "div")
		ui.classes("card", "fff-card")
		ui.el("head", "card", "div")
		ui.classes("head", "fff-head")
		ui.el("glass", "head", "span")
		ui.classes("glass", "fff-search")
		ui.el("q", "head", "input")
		ui.classes("q", "fff-input")
		ui.attr("q", "placeholder", "terminal name, /cwd, @session, !program")
		ui.bind("q", "input")
		ui.shortcut("q", "up", "up")
		ui.shortcut("q", "down", "down")
		ui.shortcut("q", "enter", "activate")
		ui.shortcut("q", "ctrl+b", "ctrlb", { label = "Pin/unpin selected terminal", category = "fff-nav" })
		ui.el("count", "head", "span")
		ui.classes("count", "fff-count")
		ui.el("list", "card", "ul")
		ui.classes("list", "fff-list")
		ui.el("foot", "card", "div")
		ui.classes("foot", "fff-foot")
		for i, hint in ipairs(HINTS) do
			local hk = "h" .. tostring(i)
			ui.el(hk, "foot", "span")
			ui.classes(hk, "fff-hint")
			ui.el(hk .. "k", hk, "span")
			ui.classes(hk .. "k", "fff-kbd")
			ui.text(hk .. "k", hint.keys)
			ui.el(hk .. "l", hk, "span")
			ui.text(hk .. "l", hint.label)
		end
		sync(ui, model)
		ui.after(0, function(u: any)
			u.focus("q")
		end, "q")
	end,
	update = function(ui: any, model: any)
		sync(ui, model)
	end,
	event = function(ui: any, ev: any)
		if ev.ev == "input" then
			ui.send("q", "input", ev.value)
		elseif ev.ev == "shortcut" then
			ui.send("q", "shortcut", ev.value)
		elseif ev.ev == "click" then
			ui.send(ev.key, "click", payloads[ev.key] or "")
		end
	end,
}
