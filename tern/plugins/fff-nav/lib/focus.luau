--!strict
-- Moves focus to a pane in any session and tab, and the jump-back toggle.

local model = require("./model")
local state = require("./state")
local collect = require("./collect")

local M = {}

local function tab_by_id(cx: any, id: number?): any?
	if id == nil then
		return nil
	end
	for _, tab in ipairs(cx.session:tabs()) do
		if tab.id == id then
			return tab
		end
	end
	return nil
end

local function pane_alive(cx: any, pane: number): boolean
	for _, p in ipairs(cx.session:panes()) do
		if p.pane == pane then
			return true
		end
	end
	return false
end

local function find_by_pane(entries: { model.Entry }, pane: number?): model.Entry?
	if pane == nil then
		return nil
	end
	for _, entry in ipairs(entries) do
		if entry.pane == pane then
			return entry
		end
	end
	return nil
end

-- Verified chain (notes-fragments/S1-S3-S7.md, probe s2k/s2g): a plain
-- cx.layout:focus only reaches tab 1 of another session. Switching the
-- session, then goto_tab to the pane's tab position, then focus works for
-- any tab. All steps run in this one handler: no timers.
-- Returns false when the pane's tab is unknown. Returns false plus the error
-- text when switching or focusing raises, such as a session that cannot be
-- shown right now.
function M.go_to_pane(cx: any, pane: number): (boolean, string?)
	local tab = tab_by_id(cx, cx.session:tab_of(pane))
	if tab == nil then
		return false, nil
	end
	local ok, err = pcall(function()
		if tab.session ~= collect.current_session(cx) then
			cx.sessions:switch(tab.session)
			cx:action("goto_tab:" .. tostring(tab.position))
		end
		cx.layout:focus(pane)
	end)
	if not ok then
		return false, tostring(err)
	end
	return true, nil
end

-- Focuses `entry`. Records the origin as the previous pane and touches the
-- destination's recency, only when the focus succeeded and origin ~= dest.
-- The origin is looked up in `entries`; a focused pane that is not listed
-- (floating or parked) cannot be a jump-back target, so it is not recorded.
function M.navigate(cx: any, entry: model.Entry, entries: { model.Entry }): boolean
	local dest = entry.pane
	if dest == nil then
		return false
	end
	if entry.host_down ~= nil then
		cx:toast("warning", "That host is " .. entry.host_down .. ", not connected")
		return false
	end
	local origin = cx.session:focused()
	if not pane_alive(cx, dest) then
		cx:toast("error", "Terminal is gone")
		return false
	end
	local went, err = M.go_to_pane(cx, dest)
	if not went then
		if err ~= nil then
			cx:toast("error", "Could not switch to that terminal: " .. string.sub(err, 1, 120))
		else
			cx:toast("error", "Terminal is gone")
		end
		return false
	end
	if origin ~= nil and origin ~= dest then
		local from = find_by_pane(entries, origin)
		if from ~= nil then
			state.set_previous(origin, model.pin_key(from))
		end
		state.touch_recent(model.pin_key(entry))
	end
	return true
end

-- Focuses the stored previous pane. The origin becomes the new previous
-- pane, so repeated calls toggle between the two.
function M.jump_back(cx: any)
	local previous = state.get_previous()
	if previous == nil then
		cx:toast("info", "No previous terminal")
		return
	end
	local entries = collect.collect(cx)
	local dest = find_by_pane(entries, previous.pane)
	if dest == nil then
		state.clear_previous()
		cx:toast("info", "Previous terminal is gone")
		return
	end
	M.navigate(cx, dest, entries)
end

return M
