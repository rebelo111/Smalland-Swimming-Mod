--[[
  SmallandFloatSwim  (UE4SS Lua mod for Smalland: Survive the Wilds)  v3

  What it does
    * When you get deep enough in water that the game would start drowning you,
      your character floats up with the head at the surface and stays there,
      keeping the game's swimming animation. You can swim around freely.
    * Stamina (the game's "Energy" stat) never runs out while you're in water.
    * Removes the game's deep-water effects (stamina drain, drowning, the
      999-damage drown tick) from your character.
    * Getting out: swim into the shore and keep pushing. If there's ground ahead
      you climb up onto it; on a sloping beach you start walking once the
      bottom comes up under your feet. Space hops you out of the water.

  How the game's water works (read from the game files with FModel + the exe):
    BP_BaseCharacter has a WaterSubmersionComp (SLActorWaterSubmersionComp).
    It sets CurrentDepth to None / Low / Medium / Full and applies the
    gameplay effects listed in WaterEffects_Low / _Medium / _Full.
    The player's animation blueprint listens for those level changes and plays
    the swimming animation at "Full". WaterEffects_Full also holds the stamina
    drain and drowning, so this mod empties that list and floats you just
    inside the "Full" line: swim animation, no drowning.

  Hotkeys (picked so they don't clash with SmallandNameDumper F6/F7 or
  SmallandRandomizer F8 / Ctrl+Shift+R/D/T):
    F9               turn the mod on/off
    Space            (while floating) hop up out of the water
    Ctrl+Shift+W     write a water/stamina report to UE4SS.log
]]

local Config = {
    Enabled = true,

    -- Float to the surface instead of sinking.
    Float = true,
    -- How fast you rise to the surface (cm/s).
    RiseSpeed = 250.0,
    -- How far below the "fully under" line to float (cm). Small = head higher.
    -- Staying just under that line keeps the game's swimming animation.
    FloatBelowLine = 25.0,
    -- How gently you settle at the surface (higher = snappier, lower = smoother).
    SettleStrength = 3.0,
    -- Swim speed on the surface, as a multiple of your walking speed.
    SwimSpeedMultiplier = 0.6,

    -- Getting out at the shore.
    ClimbOutSpeed = 350.0,     -- cm/s upward while climbing onto a bank
    MaxClimbHeight = 300.0,    -- highest bank (cm above your feet) you can climb
    ShoreCheckDistance = 60.0, -- how far ahead (cm, past your body) to look for ground
    LandGrace = 1.5,           -- seconds after getting out before floating can start again
    -- Press Space while floating to hop up out of the water.
    HopSpeed = 700.0,

    -- Keep stamina full while you're in water.
    InfiniteStaminaInWater = true,
    -- Also keep stamina full on land (off by default).
    InfiniteStaminaEverywhere = false,

    -- Remove the game's deep-water effects (stamina drain + drowning).
    -- Needed for floating with the swim animation; if you turn it off the mod
    -- floats you a bit higher instead (no swim animation, but no drowning).
    RemoveDrowningEffects = true,

    TickMs = 20,
    Debug = false,
}

local TAG = "[SmallandFloatSwim] "
local function log(msg) print(TAG .. tostring(msg) .. "\n") end
local function dbg(msg) if Config.Debug then log(msg) end end

local function valid(o)
    return o ~= nil and o.IsValid ~= nil and o:IsValid()
end

local function addr(o)
    local ok, a = pcall(function() return o:GetAddress() end)
    return ok and a or nil
end

local function clamp(v, lo, hi)
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

-- ESLWaterSubmersionLevel (order taken from the game exe)
local LEVEL_NONE, LEVEL_LOW, LEVEL_MEDIUM, LEVEL_FULL = 0, 1, 2, 3
local LEVEL_NAMES = { [0] = "None", "Low", "Medium", "Full" }

-- EMovementMode
local MOVE_FALLING, MOVE_FLYING = 3, 5

---------------------------------------------------------------------------
-- Helpers
---------------------------------------------------------------------------

local PropTypeCache = {}
local function propType(obj, name)
    local cls = obj:GetClass()
    local key = (cls:GetFullName() or "?") .. "." .. name
    if PropTypeCache[key] ~= nil then return PropTypeCache[key] or nil end
    local found = false
    pcall(function()
        local c, guard = cls, 0
        while valid(c) and guard < 10 and not found do
            guard = guard + 1
            c:ForEachProperty(function(prop)
                if not found and prop:GetFName():ToString() == name then
                    found = prop:GetClass():GetFName():ToString()
                end
            end)
            c = c:GetSuperStruct()
        end
    end)
    PropTypeCache[key] = found
    return found or nil
end

local function getPlayer()
    local pawn
    pcall(function() pawn = FindFirstOf("PlayerController").Pawn end)
    if valid(pawn) then return pawn end
    return nil
end

local function readNumber(obj, name)
    local ok, v = pcall(function() return obj[name] end)
    if ok and type(v) == "number" then return v end
    return nil
end

-- KismetSystemLibrary for line traces (same way UE4SS's LineTraceMod does it)
local KSL = nil
local function kismet()
    if valid(KSL) then return KSL end
    pcall(function()
        local UEHelpers = require("UEHelpers")
        KSL = UEHelpers.GetKismetSystemLibrary()
    end)
    if not valid(KSL) then
        pcall(function() KSL = StaticFindObject("/Script/Engine.Default__KismetSystemLibrary") end)
    end
    return valid(KSL) and KSL or nil
end

local function hitActorName(hit)
    local name = ""
    pcall(function() name = hit.Actor:Get():GetClass():GetFName():ToString() end)
    return name
end

-- Straight line trace (Visibility). Skips water actors. Returns hit Z or nil.
local function traceGroundZ(pawn, from, to)
    local ksl = kismet()
    if not ksl then return nil end
    local ignore = {}
    for _ = 1, 3 do
        local hit = {}
        local ok, wasHit = pcall(function()
            return ksl:LineTraceSingle(pawn, from, to, 0, false, ignore, 0, hit, true,
                { R = 0, G = 0, B = 0, A = 0 }, { R = 0, G = 0, B = 0, A = 0 }, 0.0)
        end)
        if not ok or not wasHit then return nil end
        local cname = hitActorName(hit)
        if cname:find("Water", 1, true) then
            -- went through the water surface: ignore that actor and try again
            local a
            pcall(function() a = hit.Actor:Get() end)
            if not valid(a) then return nil end
            table.insert(ignore, a)
        else
            local z
            pcall(function() z = hit.ImpactPoint.Z end)
            if not z then pcall(function() z = hit.Location.Z end) end
            return z
        end
    end
    return nil
end

---------------------------------------------------------------------------
-- Per-character state
---------------------------------------------------------------------------

local S = {
    pawnAddr = nil,
    comp = nil, cm = nil, attrs = nil,
    depthIsLevel = true,
    effectsRemoved = false,
    floating = false,
    holdZ = nil,           -- height we float at
    lineZ = nil,           -- height where we last crossed the Full/Medium line
    origFlySpeed = nil,
    halfHeight = 90.0,
    radius = 30.0,
    landTimer = 0,         -- grace after getting out
    surfaced = false,      -- reached the surface since we started floating
}

local function setupForPawn(pawn)
    S.pawnAddr = addr(pawn)
    S.comp, S.cm, S.attrs = nil, nil, nil
    S.effectsRemoved, S.floating, S.holdZ, S.lineZ, S.origFlySpeed = false, false, nil, nil, nil
    S.landTimer = 0

    pcall(function() S.comp = pawn.WaterSubmersionComp end)
    pcall(function() S.cm = pawn.CharacterMovement end)
    pcall(function() S.attrs = pawn.AttributeSet end)
    if not valid(S.comp) then S.comp = nil end
    if not valid(S.cm) then S.cm = nil end
    if not valid(S.attrs) then S.attrs = nil end
    pcall(function()
        S.halfHeight = pawn.CapsuleComponent:GetScaledCapsuleHalfHeight()
        S.radius = pawn.CapsuleComponent:GetScaledCapsuleRadius()
    end)

    if S.comp then
        local t = propType(S.comp, "CurrentDepth")
        S.depthIsLevel = (t == nil) or t == "EnumProperty" or t == "ByteProperty"
        dbg("CurrentDepth type: " .. tostring(t))
    end

    log(("Player found. Water component: %s, movement: %s, stats: %s")
        :format(S.comp and "yes" or "NO", S.cm and "yes" or "NO", S.attrs and "yes" or "NO"))
end

---------------------------------------------------------------------------
-- Water state
---------------------------------------------------------------------------

local function waterLevel()
    if not S.comp then return LEVEL_NONE end
    local v = readNumber(S.comp, "CurrentDepth")
    if v == nil then return LEVEL_NONE end
    if S.depthIsLevel then return math.floor(v + 0.5) end
    local medium = readNumber(S.comp, "Depth_Medium") or 70
    local full = readNumber(S.comp, "Depth_Max") or (medium * 2)
    if v >= full then return LEVEL_FULL end
    if v >= medium then return LEVEL_MEDIUM end
    if v > 0 then return LEVEL_LOW end
    return LEVEL_NONE
end

local function swimAnimMode()
    return Config.RemoveDrowningEffects and S.effectsRemoved
end

---------------------------------------------------------------------------
-- Removing the drowning effects
---------------------------------------------------------------------------

local function removeDrowningEffects()
    if S.effectsRemoved or not S.comp or not Config.RemoveDrowningEffects then return end
    local ok, err = pcall(function() S.comp.WaterEffects_Full:Empty() end)
    if ok then
        log("Deep-water effects removed (no stamina drain, no drowning).")
        S.effectsRemoved = true
    else
        log("Couldn't remove deep-water effects (" .. tostring(err) .. ").")
        Config.RemoveDrowningEffects = false
    end
end

---------------------------------------------------------------------------
-- Stamina
---------------------------------------------------------------------------

local function refillEnergy()
    if not S.attrs then return end
    pcall(function()
        local maxE = S.attrs.MaxEnergy.CurrentValue
        if type(maxE) ~= "number" or maxE <= 0 then return end
        local e = S.attrs.Energy
        if e.CurrentValue < maxE then e.CurrentValue = maxE end
        if e.BaseValue < maxE then e.BaseValue = maxE end
    end)
end

---------------------------------------------------------------------------
-- Movement helpers
---------------------------------------------------------------------------

local function setMode(mode)
    pcall(function() S.cm:SetMovementMode(mode, 0) end)
end

local function setVerticalSpeed(vz)
    pcall(function()
        local v = S.cm.Velocity
        if math.abs(v.Z - vz) < 0.5 then return end
        S.cm.Velocity = { X = v.X, Y = v.Y, Z = vz }
    end)
end

-- Gentle pull toward a height, with a small dead zone so you don't jitter.
local function settleSpeed(target, z, maxDown, maxUp)
    local err = target - z
    if math.abs(err) < 3 then return 0 end
    return clamp(err * Config.SettleStrength, maxDown, maxUp)
end

-- Direction the player is steering (unit X/Y), or nil if not steering.
local function steerDirection(pawn)
    local dx, dy
    pcall(function()
        local a = S.cm:GetCurrentAcceleration()
        dx, dy = a.X, a.Y
    end)
    if dx then
        local len = math.sqrt(dx * dx + dy * dy)
        if len > 1 then return dx / len, dy / len end
    end
    return nil
end

local function startFloating()
    S.floating = true
    S.holdZ = nil
    S.surfaced = false
    pcall(function()
        S.origFlySpeed = S.origFlySpeed or S.cm.MaxFlySpeed
        local walk = S.cm.MaxWalkSpeed
        if type(walk) == "number" and walk > 0 then
            S.cm.MaxFlySpeed = walk * Config.SwimSpeedMultiplier
        end
    end)
    setMode(MOVE_FLYING)
    dbg("Floating")
end

local function stopFloating(why)
    S.floating = false
    S.holdZ = nil
    S.lineZ = nil
    S.surfaced = false
    if S.origFlySpeed then pcall(function() S.cm.MaxFlySpeed = S.origFlySpeed end) end
    setMode(MOVE_FALLING) -- lands and switches to walking by itself
    dbg("Back on foot (" .. tostring(why) .. ")")
end

---------------------------------------------------------------------------
-- Shore check: is there ground we can step or climb onto?
-- Returns "walk" (bottom is right under our feet), "climb" (a bank ahead we
-- can get onto), or nil.
---------------------------------------------------------------------------

local function shoreCheck(pawn, loc)
    local feetZ = loc.Z - S.halfHeight

    -- 1) Bottom right under our feet (sloping beach): just walk.
    local below = traceGroundZ(pawn,
        { X = loc.X, Y = loc.Y, Z = loc.Z },
        { X = loc.X, Y = loc.Y, Z = feetZ - 15 })
    if below and below >= feetZ - 10 then return "walk" end

    -- 2) A bank ahead in the direction we're steering.
    local dx, dy = steerDirection(pawn)
    if not dx then return nil end
    local ahead = S.radius + Config.ShoreCheckDistance
    local ax, ay = loc.X + dx * ahead, loc.Y + dy * ahead
    local topZ = feetZ + Config.MaxClimbHeight
    local groundZ = traceGroundZ(pawn,
        { X = ax, Y = ay, Z = topZ },
        { X = ax, Y = ay, Z = feetZ - 20 })
    if groundZ and groundZ > feetZ - 10 and groundZ < topZ - 5 then
        return "climb", groundZ
    end
    return nil
end

---------------------------------------------------------------------------
-- Floating
---------------------------------------------------------------------------

local climbTarget = nil

local function updateFloat(pawn, level, dt)
    if S.landTimer > 0 then S.landTimer = S.landTimer - dt end

    if not S.floating then
        if level >= LEVEL_FULL and S.landTimer <= 0 then startFloating() end
        if not S.floating then return end
    end

    local loc
    pcall(function() loc = pawn:K2_GetActorLocation() end)
    if not loc then return end
    local z = loc.Z

    -- Climbing onto a bank: go up until our feet clear it, then walk off.
    if climbTarget then
        if not steerDirection(pawn) then
            climbTarget = nil        -- let go: back to floating
        elseif z - S.halfHeight >= climbTarget + 5 then
            climbTarget = nil
            S.landTimer = Config.LandGrace
            stopFloating("climbed out")
            return
        else
            setMode(MOVE_FLYING)
            setVerticalSpeed(Config.ClimbOutSpeed)
            return
        end
    end

    -- Out of the water (or only ankle deep): walk.
    if level <= LEVEL_LOW then
        S.landTimer = Config.LandGrace
        stopFloating("left water")
        return
    end

    -- Near the shore? Only once we're up at the surface, otherwise standing
    -- on the bottom when we start floating would count as "touched bottom".
    local shore, groundZ = nil, nil
    if S.surfaced then shore, groundZ = shoreCheck(pawn, loc) end
    if shore == "walk" then
        S.landTimer = Config.LandGrace
        stopFloating("touched bottom")
        return
    elseif shore == "climb" then
        climbTarget = groundZ
        setMode(MOVE_FLYING)
        setVerticalSpeed(Config.ClimbOutSpeed)
        return
    end

    -- The game can switch the mode back (e.g. after a hit); keep flying.
    local mode = readNumber(S.cm, "MovementMode")
    if mode ~= nil and mode ~= MOVE_FLYING then setMode(MOVE_FLYING) end

    local vz
    if swimAnimMode() then
        -- Float with the head at the surface, just inside the "Full" line so the
        -- game keeps playing the swim animation.
        if level >= LEVEL_FULL then
            if S.lineZ and S.lineZ > z and S.lineZ - z < 1000 then
                S.holdZ = S.lineZ - Config.FloatBelowLine
            end
            if not S.holdZ then
                vz = Config.RiseSpeed           -- don't know where the surface is yet: rise
            else
                vz = settleSpeed(S.holdZ, z, -Config.RiseSpeed, Config.RiseSpeed)
            end
        else
            -- Poked out of "Full": that's the water line. Settle back under it.
            -- Only move the line up (waves can't drag it down step by step).
            if not S.lineZ or z > S.lineZ or not S.surfaced then S.lineZ = z end
            S.holdZ = S.lineZ - Config.FloatBelowLine
            S.surfaced = true
            vz = settleSpeed(S.holdZ, z, -Config.RiseSpeed, 0)
        end
    else
        -- Drowning effects still on: float just above the "Full" line instead.
        if level >= LEVEL_FULL then
            vz = Config.RiseSpeed
        else
            if not S.holdZ then S.holdZ = z + 20 end
            S.surfaced = true
            vz = settleSpeed(S.holdZ, z, -Config.RiseSpeed, Config.RiseSpeed)
        end
    end
    setVerticalSpeed(vz)
end

---------------------------------------------------------------------------
-- Main loop
---------------------------------------------------------------------------

local lastLevel = -1

local function tick()
    local pawn = getPlayer()
    if not pawn then return end
    if addr(pawn) ~= S.pawnAddr then setupForPawn(pawn) end
    if not Config.Enabled then return end

    removeDrowningEffects()

    local level = waterLevel()
    if level ~= lastLevel then
        dbg("Water level: " .. tostring(LEVEL_NAMES[level] or level))
        lastLevel = level
    end

    if Config.Float and S.cm then updateFloat(pawn, level, Config.TickMs / 1000) end

    local inWater = level >= LEVEL_LOW or S.floating
    if Config.InfiniteStaminaEverywhere or (inWater and Config.InfiniteStaminaInWater) then
        refillEnergy()
    end
end

LoopInGameThreadWithDelay(Config.TickMs, function()
    local ok, err = pcall(tick)
    if not ok then dbg("tick error: " .. tostring(err)) end
    return false -- keep looping
end)

---------------------------------------------------------------------------
-- Hotkeys
---------------------------------------------------------------------------

RegisterKeyBind(Key.F9, function()
    ExecuteInGameThread(function()
        Config.Enabled = not Config.Enabled
        if not Config.Enabled and S.floating and S.cm then stopFloating("mod off") end
        log("Mod " .. (Config.Enabled and "ON" or "OFF"))
    end)
end)

-- Space while floating: hop up out of the water.
RegisterKeyBind(Key.SPACE, function()
    ExecuteInGameThread(function()
        if not Config.Enabled or not S.floating or not S.cm then return end
        climbTarget = nil
        S.landTimer = 0.4
        stopFloating("hop")
        setVerticalSpeed(Config.HopSpeed)
    end)
end)

RegisterKeyBind(Key.W, { ModifierKey.CONTROL, ModifierKey.SHIFT }, function()
    ExecuteInGameThread(function()
        local pawn = getPlayer()
        if not pawn then log("Report: no player found") return end
        if addr(pawn) ~= S.pawnAddr then setupForPawn(pawn) end
        log("===== water report =====")
        log("Character: " .. tostring(pawn:GetClass():GetFName():ToString()))
        local loc
        pcall(function() loc = pawn:K2_GetActorLocation() end)
        if loc then log(("  Location Z = %.1f, capsule half height = %.1f, radius = %.1f"):format(loc.Z, S.halfHeight, S.radius)) end
        if S.comp then
            log("  CurrentDepth type: " .. tostring(propType(S.comp, "CurrentDepth")))
            for _, n in ipairs({ "CurrentDepth", "Depth_Medium", "Depth_Max",
                                 "TraceStartZLocationOffset", "TraceEndZLocationOffset" }) do
                log(("  %s = %s"):format(n, tostring(readNumber(S.comp, n))))
            end
            pcall(function() log("  WaterEffects_Full entries: " .. tostring(#S.comp.WaterEffects_Full)) end)
        else
            log("  No WaterSubmersionComp on the character!")
        end
        if S.cm then
            for _, n in ipairs({ "MovementMode", "MaxWalkSpeed", "MaxFlySpeed" }) do
                log(("  %s = %s"):format(n, tostring(readNumber(S.cm, n))))
            end
            local dx, dy = steerDirection(pawn)
            log("  steering = " .. (dx and ("%.2f, %.2f"):format(dx, dy) or "none"))
        end
        if S.attrs then
            pcall(function()
                log(("  Energy = %s / %s"):format(tostring(S.attrs.Energy.CurrentValue),
                                                  tostring(S.attrs.MaxEnergy.CurrentValue)))
            end)
        end
        log("  line trace available = " .. tostring(kismet() ~= nil))
        if loc then
            local shore, gz = shoreCheck(pawn, loc)
            log("  shore check = " .. tostring(shore) .. (gz and (" (ground Z %.1f)"):format(gz) or ""))
            local below = traceGroundZ(pawn, { X = loc.X, Y = loc.Y, Z = loc.Z },
                                             { X = loc.X, Y = loc.Y, Z = loc.Z - 5000 })
            log("  ground below Z = " .. tostring(below))
        end
        log(("  floating = %s, holdZ = %s, lineZ = %s, climbing = %s")
            :format(tostring(S.floating), tostring(S.holdZ), tostring(S.lineZ), tostring(climbTarget)) .. ", surfaced = " .. tostring(S.surfaced))
        log("===== end of report =====")
    end)
end)

log("Loaded v4. F9 = on/off, Space = hop out, Ctrl+Shift+W = water report in UE4SS.log")
