--!strict
-- Run from the repo root: mise exec -- luau tests/once_test.luau

local once = require("../lib/once")

local function eq(got: any, want: any, what: string)
	if got ~= want then
		error(string.format("FAIL: %s\n  got:  %q\n  want: %q", what, tostring(got), tostring(want)), 2)
	end
end

local l = once.new()
eq(once.is_settled(l), false, "a new latch is pending")
eq(once.settle(l), true, "first settle claims the move")
eq(once.is_settled(l), true, "settled after settle")
eq(once.settle(l), false, "second settle does not claim")
eq(once.is_settled(l), true, "settled is final")

local other = once.new()
eq(once.is_settled(other), false, "latches are independent")

print("ok")
