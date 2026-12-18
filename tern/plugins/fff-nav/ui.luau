--!strict
-- Picker view for fff-nav. The window half owns all state. This file renders
-- the model it receives and forwards input back as events. Selectable row keys
-- are the row's index in the picker's visible list, and that index is the click
-- payload. Header and tab rows are never bound, so clicks on them do nothing.
type Seg = { text: string, hit: boolean }
type Row = {
	key: string,
	depth: number,
	chip: string,
	kind: string,
	segs: { Seg },
	parent: { Seg },
	secondary: string,
	detail: string,
	status: string,
	busy: boolean,
	offline: boolean,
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

-- What the last sync drew. Moving the selection leaves every row's content
-- alone, so that case only restyles the two rows that changed.
local last_rows: { Row } = {}
local last_sigs: { string } = {}
local last_sel = 0
local last_query: string? = nil
local last_count: string? = nil

local function segs_sig(segs: { Seg }): string
	local out: { string } = {}
	for _, seg in ipairs(segs) do
		table.insert(out, (if seg.hit then "1" else "0") .. seg.text)
	end
	return table.concat(out, "\1")
end

local function row_sig(row: Row): string
	return table.concat({
		row.key, tostring(row.depth), row.chip, row.kind, segs_sig(row.segs), segs_sig(row.parent),
		row.secondary, row.detail, row.status, tostring(row.busy), tostring(row.offline),
		tostring(row.pinned), tostring(row.more), tostring(row.header), tostring(row.tab),
		tostring(row.current), row.crumb,
	}, "\2")
end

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
	ui.attr(rk, "role", "presentation")
	ui.classes(rk, (if row.tab then "fff-tab" else "fff-group") .. " fff-d" .. tostring(row.depth))
	ui.el(rk .. "g", rk, "span")
	ui.classes(rk .. "g", "fff-gut")
	ui.el(rk .. "n", rk, "span")
	ui.classes(rk .. "n", if row.tab and row.current then "fff-name fff-name-cur" else "fff-name")
	ui.text(rk .. "n", row.segs[1].text)
	if row.detail ~= "" then
		ui.el(rk .. "c", rk, "span")
		ui.classes(rk .. "c", "fff-detail")
		ui.text(rk .. "c", row.detail)
	end
end

local function row_class(row: Row, selected: boolean): string
	return (if selected then "fff-row fff-sel" else "fff-row") .. (if row.offline then " fff-off" else "") .. " fff-d" .. tostring(row.depth)
end

local function render_row(ui: any, rk: string, row: Row, selected: boolean)
	ui.el(rk, "list", "li")
	if row.more then
		ui.attr(rk, "role", "presentation")
		ui.classes(rk, "fff-more")
		ui.el(rk .. "t", rk, "span")
		ui.text(rk .. "t", row.segs[1].text)
		return
	end
	payloads[rk] = row.key
	ui.classes(rk, row_class(row, selected))
	ui.attr(rk, "role", "option")
	ui.attr(rk, "aria-selected", if selected then "true" else "false")
	if row.offline then
		ui.attr(rk, "aria-disabled", "true")
	end
	ui.bind(rk, "click")
	ui.el(rk .. "g", rk, "span")
	ui.classes(rk .. "g", "fff-gut")
	if row.busy then
		ui.el(rk .. "b", rk .. "g", "span")
		ui.classes(rk .. "b", "fff-busy")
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
	ui.attr("empty", "role", "presentation")
	ui.classes("empty", "fff-empty")
	add_key("empty")
	if query == "" then
		ui.text("empty", "No panes to show")
		return
	end
	ui.text("empty", "No matches")
	ui.el("tiphead", "list", "li")
	ui.attr("tiphead", "role", "presentation")
	ui.classes("tiphead", "fff-tiphead")
	ui.text("tiphead", "Try")
	add_key("tiphead")
	for i, tip in ipairs(TIPS) do
		local tk = "tip" .. tostring(i)
		ui.el(tk, "list", "li")
		ui.attr(tk, "role", "presentation")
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

local function scroll_to(ui: any, target: string)
	-- After the rebuild, so layout has settled.
	ui.after(0, function(u: any)
		u.scroll_into_view(target, "nearest")
	end, "scroll")
end

local function sync(ui: any, model: any)
	local query: string = model.query or ""
	if query ~= last_query then
		ui.field("q", query)
		last_query = query
	end
	local count = string.format("%d/%d", model.shown or 0, model.total or 0)
	if count ~= last_count then
		ui.text("count", count)
		last_count = count
	end
	local rows: { Row } = model.rows or {}
	local sigs: { string } = {}
	local same = #rows > 0 and #rows == #last_rows
	for i, row in rows do
		sigs[i] = row_sig(row)
		if same and sigs[i] ~= last_sigs[i] then
			same = false
		end
	end
	if same then
		-- Selection only. Restyle the old and new selected rows.
		local sel: number = model.selected
		if sel ~= last_sel then
			for _, i in { last_sel, sel } do
				local row = rows[i]
				if row ~= nil and not (row.header or row.tab or row.more) then
					local rk = "r" .. row.key
					ui.classes(rk, row_class(row, i == sel))
					ui.attr(rk, "aria-selected", if i == sel then "true" else "false")
				end
			end
			last_sel = sel
		end
		local cur = rows[sel]
		if cur ~= nil then
			scroll_to(ui, "r" .. cur.key)
		end
		return
	end
	for _, k in row_keys do
		ui.remove(k)
	end
	row_keys = {}
	payloads = {}
	last_rows = rows
	last_sigs = sigs
	last_sel = model.selected
	if #rows == 0 then
		last_rows = {}
		render_empty(ui, query)
		return
	end
	local selected_key: string? = nil
	for i, row in rows do
		local rk = "r" .. row.key
		add_key(rk)
		if row.header or row.tab then
			render_header(ui, rk, row)
		else
			render_row(ui, rk, row, i == model.selected)
			if i == model.selected then
				selected_key = rk
			end
		end
	end
	if selected_key ~= nil then
		scroll_to(ui, selected_key)
	end
end

return {
	mount = function(ui: any, model: any)
		row_keys = {}
		payloads = {}
		last_rows = {}
		last_sigs = {}
		last_sel = 0
		last_query = nil
		last_count = nil
		ui.el("root", "", "section")
		ui.classes("root", "fff-root")
		ui.el("card", "root", "div")
		ui.classes("card", "fff-card fff-z" .. tostring(model.ui_font or 13))
		ui.el("head", "card", "div")
		ui.classes("head", "fff-head")
		ui.el("glass", "head", "span")
		ui.classes("glass", "fff-search")
		ui.el("q", "head", "input")
		ui.classes("q", "fff-input")
		ui.attr("q", "placeholder", "terminal name, /cwd, @session, !program")
		ui.attr("q", "aria-label", "Find a terminal")
		ui.bind("q", "input")
		ui.shortcut("q", "up", "up")
		ui.shortcut("q", "down", "down")
		ui.shortcut("q", "enter", "activate")
		ui.shortcut("q", "ctrl+b", "ctrlb", { label = "Pin/unpin selected terminal", category = "fff-nav" })
		ui.el("count", "head", "span")
		ui.classes("count", "fff-count")
		ui.attr("count", "aria-live", "polite")
		ui.el("list", "card", "ul")
		ui.attr("list", "role", "listbox")
		ui.attr("list", "aria-label", "Terminals")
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
