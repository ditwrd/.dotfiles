--!strict
-- One-shot latch with two named states. Replaces the loose `done`/`finished`
-- booleans that guard "run this exactly once" jobs and one-time notices.
--
--   pending --settle()--> settled      (settled is final; there is no reset)
--
-- settle() returns true only for the call that made the move, so a caller can
-- write `if not once.settle(l) then return end` to claim the one run.

local M = {}

export type State = "pending" | "settled"
export type Latch = { state: State }

function M.new(): Latch
	return { state = "pending" }
end

function M.is_settled(l: Latch): boolean
	return l.state == "settled"
end

-- Moves pending to settled. True when this call did the move.
function M.settle(l: Latch): boolean
	if l.state == "settled" then
		return false
	end
	l.state = "settled"
	return true
end

return M
