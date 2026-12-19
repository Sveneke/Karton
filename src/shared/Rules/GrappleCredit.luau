--!strict
--[[
	GrappleCredit (pure, no Roblox APIs; unit-tested in tests/)

	Server-side bookkeeping of "did this player just release a validated grapple?".
	Times are plain numbers (seconds) passed in by the caller, so tests are deterministic.

	Rules:
	  - Attach(t) only counts if the server validated the anchor.
	  - Release(t) earns credit if the pull was attached for at least minAttachTime.
	  - Landing, death, recovery, round reset or a new attach clears credit.
	  - Credit expires `window` seconds after the release.
]]

export type Credit = {
	attachedAt: number?,
	releasedAt: number?,
}

local GrappleCredit = {}

function GrappleCredit.new(): Credit
	return { attachedAt = nil, releasedAt = nil }
end

function GrappleCredit.Attach(c: Credit, t: number)
	c.attachedAt = t
	c.releasedAt = nil
end

-- Returns true if this release earned credit.
function GrappleCredit.Release(c: Credit, t: number, minAttachTime: number): boolean
	local attachedAt = c.attachedAt
	c.attachedAt = nil
	if attachedAt == nil or t - attachedAt < minAttachTime then
		c.releasedAt = nil
		return false
	end
	c.releasedAt = t
	return true
end

-- Landing, death, recovery, round reset.
function GrappleCredit.Clear(c: Credit)
	c.attachedAt = nil
	c.releasedAt = nil
end

function GrappleCredit.IsAttached(c: Credit): boolean
	return c.attachedAt ~= nil
end

-- Seconds since a still-valid release, or nil when there is no credit.
function GrappleCredit.SinceRelease(c: Credit, now: number, window: number): number?
	local releasedAt = c.releasedAt
	if releasedAt == nil then
		return nil
	end
	local since = now - releasedAt
	if since < 0 or since > window then
		return nil
	end
	return since
end

return GrappleCredit
