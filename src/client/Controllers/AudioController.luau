--!strict
--[[
	AudioController (owner: karton-presentation)

	Tiny local SFX layer. Build 02: shot, hit marker, kill, reward, grapple fire/attach/release, land, slide.
	Music (high-energy pop, the Sin-activation music drop) comes later and will live here too.

	Public API:
	  AudioController.Play(name: string, playbackSpeed: number?, volumeScale: number?)
	      Plays a cue from SOUNDS. Unknown names, cues without a path and sounds that fail to load are
	      silent (never an error, never a retry storm).
	  AudioController.SetVolume(scale: number)  -- 0..1 master for these cues (future settings menu)
	  AudioController.Sounds                    -- the TEMP cue table below

	Sources: ONLY built-in client content paths (rbxasset://sounds/...) that ship with every Roblox client.
	These are the default character sounds the stock RbxCharacterSounds script uses, re-pitched as clearly
	labelled placeholders. No asset ids. A cue with Path = nil stays silent until an authorized sound exists.

	Wiring (made once in Start; nothing rebinds on respawn):
	  WeaponController.Fired        -> Shot
	  WeaponController.HitConfirmed -> Hit / Kill (destructible props: silent, like the HUD marker)
	  MovementController.GrappleChanged -> GrappleFire (Deploying), GrappleAttach (Attached),
	                                       GrappleRelease (Attached -> anything else)
	  MovementController.Landed (if present) -> Land, scaled by downward speed
	  MovementController.StateChanged -> Slide (entering Slide)
	  HudController plays RewardTick / RewardBig / RewardTotal while it reveals a reward card.
]]

local SoundService = game:GetService("SoundService")

type Cue = {
	Path: string?, -- rbxasset://sounds/... shipped with the client, or nil = silent placeholder
	Volume: number,
	Speed: number, -- PlaybackSpeed (pitch)
	MinGap: number, -- seconds; the same cue never restarts faster than this (rapid fire, stacked events)
}

-- Built-in client sounds (default character sounds). Placeholder use, TEMP until real SFX are approved.
local JUMP = "rbxasset://sounds/action_jump.mp3"
local LAND = "rbxasset://sounds/action_jump_land.mp3"
local GET_UP = "rbxasset://sounds/action_get_up.mp3"

-- TEMP cue table. Every value is provisional; swap paths for authorized assets later.
local SOUNDS: { [string]: Cue } = {
	Shot = { Path = nil, Volume = 0, Speed = 1, MinGap = 0.03 }, -- TEMP silent: no reliable built-in gunshot
	Hit = { Path = LAND, Volume = 0.35, Speed = 2.6, MinGap = 0.04 }, -- TEMP placeholder tick
	Kill = { Path = LAND, Volume = 0.7, Speed = 1.5, MinGap = 0.08 }, -- TEMP placeholder thump
	RewardTick = { Path = JUMP, Volume = 0.25, Speed = 1.8, MinGap = 0.03 }, -- TEMP one per reward line
	RewardBig = { Path = GET_UP, Volume = 0.6, Speed = 1.3, MinGap = 0.1 }, -- TEMP the trickshot highlight
	RewardTotal = { Path = LAND, Volume = 0.45, Speed = 1.9, MinGap = 0.1 }, -- TEMP total lands
	GrappleFire = { Path = JUMP, Volume = 0.45, Speed = 1.6, MinGap = 0.05 }, -- TEMP
	GrappleAttach = { Path = LAND, Volume = 0.55, Speed = 2.2, MinGap = 0.05 }, -- TEMP
	GrappleRelease = { Path = JUMP, Volume = 0.4, Speed = 0.8, MinGap = 0.05 }, -- TEMP
	Land = { Path = LAND, Volume = 0.5, Speed = 0.9, MinGap = 0.12 }, -- TEMP (on top of the stock land sound)
	Slide = { Path = GET_UP, Volume = 0.35, Speed = 0.7, MinGap = 0.25 }, -- TEMP
}

local TUNING = {
	Voices = 3, -- Sound instances per cue (overlap without cutting off)
	LandMinSpeed = 25, -- TEMP downward studs/s for the extra land sound (softer landings: stock sound only)
	LandFullSpeed = 90, -- TEMP downward studs/s for full volume
}

local AudioController = {
	Priority = 15, -- after Movement (10), before Weapon/HUD; Play is safe to call any time
	Sounds = SOUNDS,
	Tuning = TUNING,
}

local MovementController: any = nil
local WeaponController: any = nil

type Voice = { sounds: { Sound }, nextIndex: number, lastAt: number, failed: boolean }

local folder: Folder? = nil
local voices: { [string]: Voice } = {}
local master = 1
local started = false

local function getFolder(): Folder
	local f = folder
	if f and f.Parent then
		return f
	end
	local nf = Instance.new("Folder")
	nf.Name = "KartonSfx"
	nf.Parent = SoundService -- 2D (non-positional) local playback
	folder = nf
	return nf
end

local function voiceFor(name: string, cue: Cue): Voice?
	local v = voices[name]
	if v then
		return if v.failed then nil else v
	end
	local path = cue.Path
	if path == nil or path == "" then
		return nil
	end
	local created: Voice = { sounds = {}, nextIndex = 1, lastAt = -math.huge, failed = false }
	local ok = pcall(function()
		for i = 1, TUNING.Voices do
			local s = Instance.new("Sound")
			s.Name = `{name}{i}`
			s.SoundId = path
			s.Volume = cue.Volume
			s.PlaybackSpeed = cue.Speed
			s.Parent = getFolder()
			table.insert(created.sounds, s)
		end
	end)
	if not ok then
		created.failed = true
	end
	voices[name] = created
	return if created.failed then nil else created
end

function AudioController.Play(name: string, playbackSpeed: number?, volumeScale: number?)
	local cue = SOUNDS[name]
	if not cue or master <= 0 then
		return
	end
	local v = voiceFor(name, cue)
	if not v then
		return
	end
	local now = os.clock()
	if now - v.lastAt < cue.MinGap then
		return
	end
	v.lastAt = now
	local s = v.sounds[v.nextIndex]
	v.nextIndex = v.nextIndex % #v.sounds + 1
	if not s or not s.Parent then
		return
	end
	-- pcall: a missing or unloadable file must stay silent.
	pcall(function()
		s.PlaybackSpeed = cue.Speed * (playbackSpeed or 1)
		s.Volume = cue.Volume * master * math.clamp(volumeScale or 1, 0, 2)
		s.TimePosition = 0
		s:Play()
	end)
end

function AudioController.SetVolume(scale: number)
	if type(scale) == "number" and scale == scale then
		master = math.clamp(scale, 0, 1)
	end
end

local function onHitConfirmed(payload: unknown)
	if type(payload) ~= "table" then
		return
	end
	local data = payload :: { [string]: any }
	if data.Target == "Destructible" then
		return -- props get no combat marker in the HUD, so no marker sound either
	end
	if data.Kill == true then
		AudioController.Play("Kill")
	elseif data.Headshot == true then
		AudioController.Play("Hit", 1.15)
	else
		AudioController.Play("Hit")
	end
end

function AudioController.Init(registry: { [string]: any })
	MovementController = registry.MovementController
	WeaponController = registry.WeaponController
end

function AudioController.Start()
	if started then
		return
	end
	started = true

	if WeaponController then
		if WeaponController.Fired then
			WeaponController.Fired:Connect(function()
				AudioController.Play("Shot")
			end)
		end
		if WeaponController.HitConfirmed then
			WeaponController.HitConfirmed:Connect(onHitConfirmed)
		end
	end

	local m = MovementController
	if m then
		if m.GrappleChanged then
			local last = if m.Grapple then m.Grapple.Phase else "Idle"
			m.GrappleChanged:Connect(function(phase: string)
				if phase == "Deploying" then
					AudioController.Play("GrappleFire")
				elseif phase == "Attached" then
					AudioController.Play("GrappleAttach")
				elseif last == "Attached" then
					AudioController.Play("GrappleRelease")
				end
				last = phase
			end)
		end
		if m.StateChanged then
			m.StateChanged:Connect(function(new: string, old: string)
				if new == "Slide" and old ~= "Slide" then
					AudioController.Play("Slide")
				end
			end)
		end
		if m.Landed then
			m.Landed:Connect(function(downSpeed: number?)
				if type(downSpeed) ~= "number" then
					return
				end
				local span = math.max(1, TUNING.LandFullSpeed - TUNING.LandMinSpeed)
				local t = (downSpeed - TUNING.LandMinSpeed) / span
				if t > 0 then
					AudioController.Play("Land", 1, 0.4 + 0.6 * math.min(t, 1))
				end
			end)
		end
	end
end

return AudioController
