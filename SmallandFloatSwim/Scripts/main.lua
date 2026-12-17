--[[
  SmallandFloatSwim  (UE4SS Lua mod for Smalland: Survive the Wilds)  v5

  What it does
    * Deep water: you float up with your head at the surface and stay there,
      keeping the game's swimming animation. Swim around freely.
    * Diving: hold Left Ctrl to dive, hold Space to swim up. Let go and you
      float back up to the surface. Space at the surface hops you out.
    * No drowning, no stamina drain, unlimited stamina in water.
    * No screen shake in water (the game's drowning camera shake is stopped).
    * Animals no longer die in water: their water components get the deadly
      effects removed and never count as "fully under".
    * Getting out: swim into the shore. On a sloping beach you walk out as
      soon as the bottom comes up under your feet; at a steeper bank you climb
      up onto it. Or press Space at the surface to hop out.

  How the game's water works (read from the game files with FModel + the exe):
    Every character (player and animals, SLBaseCharacter) has a
    WaterSubmersionComp (SLActorWaterSubmersionComp). It sets CurrentDepth to
    None / Low / Medium / Full and applies the gameplay effects in
    WaterEffects_Low / _Medium / _Full. For the player, Full = GE_Water_Full +
    GE_Drown_StaminaDrain + GE_TryApplyDrowning (Weakness, then GE_Drown: 999
    damage every 5 s). At Full the game also plays its drowning/swim animation
    and the BP_CS_Drown camera shake.

  Hotkeys / controls:
    Left Ctrl (hold)   dive
    Space (hold)       swim up; at the surface: hop out of the water
    F9                 turn the mod on/off
    Ctrl+Shift+W       write a water report to UE4SS.log
]]

local Config = {
    Enabled = true,

    -- Floating -----------------------------------------------------------
    Float = true,
    RiseSpeed = 250.0,        -- how fast you float back up (cm/s)
    FloatBelowLine = 25.0,    -- how far under the "fully under" line you float (cm)
    SettleStrength = 3.0,     -- how firmly you're held at the surface
    SwimSpeedMultiplier = 0.6,-- surface swim speed vs. walking speed
    -- Ignore animation-driven movement while floating (the drowning animation
    -- otherwise drags you down).
    IgnoreRootMotionInWater = true,

    -- Diving ---------------------------------------------------------------
    DiveKey = "LeftControl",  -- Unreal key name; e.g. "C", "LeftShift", "Q"
    SwimUpKey = "SpaceBar",
    DiveSpeed = 250.0,        -- cm/s down while holding the dive key
    SwimUpSpeed = 350.0,      -- cm/s up while holding the swim-up key underwater

    -- Getting out ------------------------------------------------------------
    ClimbOutSpeed = 350.0,
    MaxClimbHeight = 300.0,
    ShoreCheckDistance = 60.0,
    LandGrace = 1.5,
    HopSpeed = 700.0,

    -- Stamina / drowning -------------------------------------------------------
    InfiniteStaminaInWater = true,
    InfiniteStaminaEverywhere = false,
    RemoveDrowningEffects = true,
    -- Once you're out of the water, remove any water effects the game left on
    -- you (they block stamina regen: "Character.Status.StaminaRegenBlocked").
    CleanUpLeftoverWaterEffects = true,

    -- Screen shake --------------------------------------------------------------
    StopDrownShake = true,          -- stop the game's BP_CS_Drown shake in water
    StopAllShakesInWater = false,   -- stop every camera shake while in water

    -- Animals ---------------------------------------------------------------------
    AnimalsSurviveWater = true,

    TickMs = 20,
    -- Logs what the mod does in water (start/stop floating and why, diving,
    -- shakes stopped, animals fixed) to UE4SS.log. Handy if something's off.
    Debug = true,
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

local LEVEL_NONE, LEVEL_LOW, LEVEL_MEDIUM, LEVEL_FULL = 0, 1, 2, 3
local LEVEL_NAMES = { [0] = "None", "Low", "Medium", "Full" }
local MOVE_FALLING, MOVE_FLYING = 3, 5
local MODE_NAMES = { [0] = "None", "Walking", "NavWalking", "Falling", "Swimming", "Flying", "Custom" }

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

local function getController()
    local pc
    pcall(function() pc = FindFirstOf("PlayerController") end)
    if valid(pc) then return pc end
    return nil
end

local function readNumber(obj, name)
    local ok, v = pcall(function() return obj[name] end)
    if ok and type(v) == "number" then return v end
    return nil
end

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
        if hitActorName(hit):find("Water", 1, true) then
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
-- Held keys (PlayerController:IsInputKeyDown)
---------------------------------------------------------------------------

local KeyStructs = {}
local KeyCheckWorks = nil   -- nil = not tested yet
local function keyDown(pc, keyName)
    if not pc or KeyCheckWorks == false then return false end
    local key = KeyStructs[keyName]
    if not key then
        local ok, k = pcall(function() return { KeyName = FName(keyName) } end)
        if not ok then KeyCheckWorks = false; log("Held-key check unavailable; using toggle keys") return false end
        key = k
        KeyStructs[keyName] = key
    end
    local ok, down = pcall(function() return pc:IsInputKeyDown(key) end)
    if not ok or type(down) ~= "boolean" then
        if KeyCheckWorks == nil then
            KeyCheckWorks = false
            log("Held-key check unavailable (" .. tostring(down) .. "); using toggle keys")
        end
        return false
    end
    if KeyCheckWorks == nil then KeyCheckWorks = true; dbg("Held-key check works") end
    return down
end

-- Fallback when held keys can't be read: press the dive key to toggle diving.
local DiveToggle = false

---------------------------------------------------------------------------
-- Per-character state
---------------------------------------------------------------------------

local S = {
    pawnAddr = nil,
    comp = nil, cm = nil, attrs = nil, anim = nil,
    depthIsLevel = true,
    effectsRemoved = false,
    floating = false,
    holdZ = nil, lineZ = nil,
    origFlySpeed = nil, origRootMotion = nil,
    halfHeight = 90.0, radius = 30.0,
    landTimer = 0,
    surfaced = false,
    diving = false,
    lastMode = nil,
    spaceWasDown = false,
}

local function setupForPawn(pawn)
    S.pawnAddr = addr(pawn)
    S.comp, S.cm, S.attrs, S.anim = nil, nil, nil, nil
    S.effectsRemoved, S.floating, S.holdZ, S.lineZ = false, false, nil, nil
    S.origFlySpeed, S.origRootMotion = nil, nil
    S.landTimer, S.surfaced, S.diving, S.lastMode = 0, false, false, nil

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
    end
    log(("Player found. Water component: %s, movement: %s, stats: %s")
        :format(S.comp and "yes" or "NO", S.cm and "yes" or "NO", S.attrs and "yes" or "NO"))
end

local function animInstance(pawn)
    if valid(S.anim) then return S.anim end
    pcall(function() S.anim = pawn.Mesh:GetAnimInstance() end)
    if not valid(S.anim) then S.anim = nil end
    return S.anim
end

---------------------------------------------------------------------------
-- Water state
---------------------------------------------------------------------------

local function waterLevelOf(comp, depthIsLevel)
    local v = readNumber(comp, "CurrentDepth")
    if v == nil then return LEVEL_NONE end
    if depthIsLevel then return math.floor(v + 0.5) end
    local medium = readNumber(comp, "Depth_Medium") or 70
    local full = readNumber(comp, "Depth_Max") or (medium * 2)
    if v >= full then return LEVEL_FULL end
    if v >= medium then return LEVEL_MEDIUM end
    if v > 0 then return LEVEL_LOW end
    return LEVEL_NONE
end

local function waterLevel()
    if not S.comp then return LEVEL_NONE end
    return waterLevelOf(S.comp, S.depthIsLevel)
end

local function swimAnimMode()
    return Config.RemoveDrowningEffects and S.effectsRemoved
end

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
-- Leftover water effects (stamina regen fix)
-- GE_Water_Medium and GE_Water_Full add Character.Status.StaminaRegenBlocked.
-- With the level flipping Medium/Full at the surface, a copy can get left on
-- you after you leave the water, and then stamina never regenerates.
---------------------------------------------------------------------------

local WATER_GE_PATHS = {
    "/Game/AbilitySystem/Effects/Water/GE_Water_Medium.GE_Water_Medium_C",
    "/Game/AbilitySystem/Effects/Water/GE_Water_Full.GE_Water_Full_C",
    "/Game/AbilitySystem/Effects/Water/GE_Drown_StaminaDrain.GE_Drown_StaminaDrain_C",
    "/Game/AbilitySystem/Effects/Water/GE_TryApplyDrowning.GE_TryApplyDrowning_C",
    "/Game/AbilitySystem/Effects/Water/GE_Drowning.GE_Drowning_C",
}
local REGEN_GE_PATH = "/Game/AbilitySystem/CharStats/GE_CharStats_StaminaRegeneration.GE_CharStats_StaminaRegeneration_C"
local GEClassCache = {}
local function geClass(path)
    local c = GEClassCache[path]
    if valid(c) then return c end
    pcall(function() c = StaticFindObject(path) end)
    if valid(c) then GEClassCache[path] = c return c end
    return nil
end

local ASLib = nil
local function abilitySystem(pawn)
    if not valid(ASLib) then
        pcall(function() ASLib = StaticFindObject("/Script/GameplayAbilities.Default__AbilitySystemBlueprintLibrary") end)
    end
    if not valid(ASLib) then return nil end
    local asc
    pcall(function() asc = ASLib:GetAbilitySystemComponent(pawn) end)
    if valid(asc) then return asc end
    return nil
end

local function effectCount(asc, cls)
    local n = nil
    pcall(function() n = asc:GetGameplayEffectCount(cls, nil, false) end)
    return n
end

local function shortName(path) return path:match("%.([%w_]+)$") or path end

local function cleanUpLeftovers(pawn)
    local asc = abilitySystem(pawn)
    if not asc then return end
    for _, path in ipairs(WATER_GE_PATHS) do
        local cls = geClass(path)
        if cls then
            local n = effectCount(asc, cls)
            if n and n > 0 then
                local ok = pcall(function() asc:RemoveActiveGameplayEffectBySourceEffect(cls, nil, -1) end)
                log(("Removed leftover %s x%d after leaving the water%s (it blocks stamina regen)")
                    :format(shortName(path), n, ok and "" or " - FAILED"))
            end
        end
    end
end

---------------------------------------------------------------------------
-- Screen shake
---------------------------------------------------------------------------

local DrownShake = nil
local shakeLogged = false
local function stopShakes(pc)
    if not pc then return end
    local cam
    pcall(function() cam = pc.PlayerCameraManager end)
    if not valid(cam) then return end
    if Config.StopAllShakesInWater then
        pcall(function() cam:StopAllCameraShakes(true) end)
        return
    end
    if not Config.StopDrownShake then return end
    if not valid(DrownShake) then
        pcall(function()
            DrownShake = StaticFindObject("/Game/Collections/Animations/Athletics/BP_CS_Drown.BP_CS_Drown_C")
        end)
        if not valid(DrownShake) then DrownShake = nil return end
        if not shakeLogged then dbg("Found BP_CS_Drown shake; stopping it in water"); shakeLogged = true end
    end
    pcall(function() cam:StopAllInstancesOfCameraShake(DrownShake, true) end)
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

local function settleSpeed(target, z, maxDown, maxUp)
    local err = target - z
    if math.abs(err) < 3 then return 0 end
    return clamp(err * Config.SettleStrength, maxDown, maxUp)
end

local function steerDirection()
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

local function setRootMotionIgnored(pawn, ignore)
    if not Config.IgnoreRootMotionInWater then return end
    local anim = animInstance(pawn)
    if not anim then return end
    pcall(function()
        if ignore then
            if S.origRootMotion == nil then S.origRootMotion = anim.RootMotionMode end
            if anim.RootMotionMode ~= 1 then anim.RootMotionMode = 1 end -- IgnoreRootMotion
        elseif S.origRootMotion ~= nil then
            anim.RootMotionMode = S.origRootMotion
            S.origRootMotion = nil
        end
    end)
end

local function startFloating(pawn, why)
    S.floating = true
    S.holdZ = nil
    S.surfaced = false
    S.diving = false
    pcall(function()
        S.origFlySpeed = S.origFlySpeed or S.cm.MaxFlySpeed
        local walk = S.cm.MaxWalkSpeed
        if type(walk) == "number" and walk > 0 then
            S.cm.MaxFlySpeed = walk * Config.SwimSpeedMultiplier
        end
    end)
    setRootMotionIgnored(pawn, true)
    setMode(MOVE_FLYING)
    dbg("Floating (" .. tostring(why) .. ")")
end

local function stopFloating(pawn, why)
    S.floating = false
    S.holdZ = nil
    S.lineZ = nil
    S.surfaced = false
    S.diving = false
    DiveToggle = false
    if S.origFlySpeed then pcall(function() S.cm.MaxFlySpeed = S.origFlySpeed end) end
    setRootMotionIgnored(pawn, false)
    setMode(MOVE_FALLING)
    dbg("Back on foot (" .. tostring(why) .. ")")
end

---------------------------------------------------------------------------
-- Shore check
---------------------------------------------------------------------------

local function shoreCheck(pawn, loc)
    local feetZ = loc.Z - S.halfHeight
    local below = traceGroundZ(pawn,
        { X = loc.X, Y = loc.Y, Z = loc.Z },
        { X = loc.X, Y = loc.Y, Z = feetZ - 15 })
    if below and below >= feetZ - 10 then return "walk" end

    local dx, dy = steerDirection()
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
-- Floating, diving, surfacing
---------------------------------------------------------------------------

local climbTarget = nil

local function updateFloat(pawn, pc, level, dt)
    if S.landTimer > 0 then S.landTimer = S.landTimer - dt end

    local diveHeld = keyDown(pc, Config.DiveKey) or DiveToggle
    local upHeld = keyDown(pc, Config.SwimUpKey)
    local upPressed = upHeld and not S.spaceWasDown
    S.spaceWasDown = upHeld

    if not S.floating then
        if level >= LEVEL_FULL and S.landTimer <= 0 then startFloating(pawn, "deep water") end
        if not S.floating then return end
    end

    local loc
    pcall(function() loc = pawn:K2_GetActorLocation() end)
    if not loc then return end
    local z = loc.Z

    -- Notice if the game switched us out of flying (logged once per change).
    local mode = readNumber(S.cm, "MovementMode")
    if mode ~= S.lastMode then
        if S.lastMode ~= nil and mode ~= MOVE_FLYING then
            dbg("Game changed movement mode to " .. tostring(MODE_NAMES[mode] or mode) .. "; switching back")
        end
        S.lastMode = mode
    end
    if mode ~= nil and mode ~= MOVE_FLYING then setMode(MOVE_FLYING) end
    setRootMotionIgnored(pawn, true)

    -- Climbing onto a bank.
    if climbTarget then
        if not steerDirection() then
            climbTarget = nil
        elseif z - S.halfHeight >= climbTarget + 5 then
            climbTarget = nil
            S.landTimer = Config.LandGrace
            stopFloating(pawn, "climbed out")
            return
        else
            setVerticalSpeed(Config.ClimbOutSpeed)
            return
        end
    end

    if level <= LEVEL_LOW then
        S.landTimer = Config.LandGrace
        stopFloating(pawn, "left water")
        return
    end

    local atSurface = S.surfaced and S.holdZ and math.abs(z - S.holdZ) < 30

    -- Space at the surface: hop out.
    if upPressed and atSurface and not diveHeld then
        climbTarget = nil
        S.landTimer = 0.4
        stopFloating(pawn, "hop")
        setVerticalSpeed(Config.HopSpeed)
        return
    end

    -- Diving.
    if diveHeld then
        if not S.diving then dbg("Diving"); S.diving = true end
        setVerticalSpeed(-Config.DiveSpeed)
        return
    end
    if S.diving and not (S.holdZ and z < S.holdZ - 30) then
        dbg("Back at the surface")
        S.diving = false
    end

    -- Swimming up from under water.
    if upHeld and not atSurface then
        if S.holdZ and z >= S.holdZ then
            setVerticalSpeed(0)
        else
            setVerticalSpeed(Config.SwimUpSpeed)
        end
        return
    end

    -- Near the shore? Only when floating at the surface (not on the way up).
    if atSurface and not S.diving then
        local shore, groundZ = shoreCheck(pawn, loc)
        if shore == "walk" then
            S.landTimer = Config.LandGrace
            stopFloating(pawn, "touched bottom")
            return
        elseif shore == "climb" then
            dbg("Climbing out")
            climbTarget = groundZ
            setVerticalSpeed(Config.ClimbOutSpeed)
            return
        end
    end

    -- Float at the surface.
    local vz
    if swimAnimMode() then
        if level >= LEVEL_FULL then
            if S.lineZ and S.lineZ > z and S.lineZ - z < 1000 then
                S.holdZ = S.lineZ - Config.FloatBelowLine
            end
            if not S.holdZ then
                vz = Config.RiseSpeed
            else
                vz = settleSpeed(S.holdZ, z, -Config.RiseSpeed, Config.RiseSpeed)
            end
        else
            if not S.lineZ or z > S.lineZ or not S.surfaced then S.lineZ = z end
            S.holdZ = S.lineZ - Config.FloatBelowLine
            if not S.surfaced then dbg(("Reached the surface (line at Z %.0f)"):format(S.lineZ)) end
            S.surfaced = true
            vz = settleSpeed(S.holdZ, z, -Config.RiseSpeed, 0)
        end
    else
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
-- Animals: no dying in water
---------------------------------------------------------------------------

local AnimalDone = {}         -- comp address -> true
local AnimalClassLogged = {}
local DEADLY = { "Drown", "Kill", "Death", "Die", "Damage" }

local function effectNames(arr)
    local names = {}
    pcall(function()
        arr:ForEach(function(_, elem)
            local e = elem:get()
            local n = "?"
            pcall(function() n = e.GameplayEffectClass:GetFName():ToString() end)
            names[#names + 1] = n
        end)
    end)
    return names
end

local function hasDeadly(names)
    for _, n in ipairs(names) do
        for _, w in ipairs(DEADLY) do
            if n:find(w, 1, true) then return true end
        end
    end
    return false
end

local function fixAnimals()
    if not Config.AnimalsSurviveWater then return end
    local comps
    pcall(function() comps = FindAllOf("SLActorWaterSubmersionComp") end)
    if not comps then return end
    for _, comp in ipairs(comps) do
        local a = addr(comp)
        if a and not AnimalDone[a] and valid(comp) then
            local owner
            pcall(function() owner = comp:GetOwner() end)
            if valid(owner) and addr(owner) ~= S.pawnAddr then
                AnimalDone[a] = true
                local cname = "?"
                pcall(function() cname = owner:GetClass():GetFName():ToString() end)
                -- Never count as "fully under" (or medium): no drowning state at all.
                pcall(function() comp.Depth_Max = 1000000.0 end)
                pcall(function() comp.Depth_Medium = 1000000.0 end)
                local removed = {}
                for _, listName in ipairs({ "WaterEffects_Low", "WaterEffects_Medium", "WaterEffects_Full" }) do
                    local arr
                    pcall(function() arr = comp[listName] end)
                    if arr then
                        local names = effectNames(arr)
                        if listName == "WaterEffects_Full" or hasDeadly(names) then
                            if #names > 0 and pcall(function() arr:Empty() end) then
                                removed[#removed + 1] = listName:gsub("WaterEffects_", "") .. "[" .. table.concat(names, ",") .. "]"
                            end
                        end
                    end
                end
                if not AnimalClassLogged[cname] then
                    AnimalClassLogged[cname] = true
                    dbg("Animal made water-safe: " .. cname ..
                        (#removed > 0 and (" (removed " .. table.concat(removed, " ") .. ")") or ""))
                end
            end
        end
    end
end

---------------------------------------------------------------------------
-- Main loop
---------------------------------------------------------------------------

local lastLevel = -1
local animalTimer = 0
local dryTime = 0
local cleanupTimer = 0

local function tick()
    local dt = Config.TickMs / 1000
    local pc = getController()
    local pawn
    if pc then pcall(function() pawn = pc.Pawn end) end
    if not valid(pawn) then return end
    if addr(pawn) ~= S.pawnAddr then setupForPawn(pawn) end
    if not Config.Enabled then return end

    removeDrowningEffects()

    animalTimer = animalTimer - dt
    if animalTimer <= 0 then
        animalTimer = 1.0
        pcall(fixAnimals)
    end

    local level = waterLevel()
    if level ~= lastLevel then
        dbg("Water level: " .. tostring(LEVEL_NAMES[level] or level))
        lastLevel = level
    end

    if Config.Float and S.cm then updateFloat(pawn, pc, level, dt) end

    local inWater = level >= LEVEL_LOW or S.floating
    if inWater then stopShakes(pc) end

    -- Out of the water (or ankle deep) for a second: clear leftover water effects.
    if level <= LEVEL_LOW and not S.floating then
        dryTime = dryTime + dt
        cleanupTimer = cleanupTimer - dt
        if Config.CleanUpLeftoverWaterEffects and dryTime >= 1.0 and cleanupTimer <= 0 then
            cleanupTimer = 1.0
            cleanUpLeftovers(pawn)
        end
    else
        dryTime = 0
    end
    if Config.InfiniteStaminaEverywhere or (inWater and Config.InfiniteStaminaInWater) then
        refillEnergy()
    end
end

LoopInGameThreadWithDelay(Config.TickMs, function()
    local ok, err = pcall(tick)
    if not ok then dbg("tick error: " .. tostring(err)) end
    return false
end)

---------------------------------------------------------------------------
-- Hotkeys
---------------------------------------------------------------------------

RegisterKeyBind(Key.F9, function()
    ExecuteInGameThread(function()
        Config.Enabled = not Config.Enabled
        if not Config.Enabled and S.floating and S.cm then
            local pc = getController()
            local pawn
            if pc then pcall(function() pawn = pc.Pawn end) end
            stopFloating(pawn, "mod off")
        end
        log("Mod " .. (Config.Enabled and "ON" or "OFF"))
    end)
end)

-- Fallbacks if held keys can't be read: Left Ctrl toggles diving, Space hops.
pcall(RegisterKeyBind, Key.LEFT_CONTROL or Key.CONTROL, function()
    ExecuteInGameThread(function()
        if KeyCheckWorks == false and S.floating then
            DiveToggle = not DiveToggle
            dbg("Dive toggle " .. (DiveToggle and "on" or "off"))
        end
    end)
end)
pcall(RegisterKeyBind, Key.SPACE, function()
    ExecuteInGameThread(function()
        if KeyCheckWorks ~= false or not Config.Enabled or not S.floating or not S.cm then return end
        local pc = getController()
        local pawn
        if pc then pcall(function() pawn = pc.Pawn end) end
        climbTarget = nil
        S.landTimer = 0.4
        stopFloating(pawn, "hop")
        setVerticalSpeed(Config.HopSpeed)
    end)
end)

RegisterKeyBind(Key.W, { ModifierKey.CONTROL, ModifierKey.SHIFT }, function()
    ExecuteInGameThread(function()
        local pc = getController()
        local pawn
        if pc then pcall(function() pawn = pc.Pawn end) end
        if not valid(pawn) then log("Report: no player found") return end
        if addr(pawn) ~= S.pawnAddr then setupForPawn(pawn) end
        log("===== water report (v5.1) =====")
        local loc
        pcall(function() loc = pawn:K2_GetActorLocation() end)
        if loc then log(("  Location Z = %.1f, half height = %.1f, radius = %.1f"):format(loc.Z, S.halfHeight, S.radius)) end
        if S.comp then
            for _, n in ipairs({ "CurrentDepth", "Depth_Medium", "Depth_Max" }) do
                log(("  %s = %s"):format(n, tostring(readNumber(S.comp, n))))
            end
            pcall(function() log("  WaterEffects_Full entries: " .. tostring(#S.comp.WaterEffects_Full)) end)
        end
        if S.cm then
            local m = readNumber(S.cm, "MovementMode")
            log("  MovementMode = " .. tostring(MODE_NAMES[m] or m))
            pcall(function() log(("  Velocity Z = %.1f"):format(S.cm.Velocity.Z)) end)
        end
        local anim = animInstance(pawn)
        if anim then pcall(function() log("  Anim RootMotionMode = " .. tostring(anim.RootMotionMode)) end) end
        log("  held keys work = " .. tostring(KeyCheckWorks) .. ", dive held = " .. tostring(keyDown(pc, Config.DiveKey)))
        log("  drown shake class found = " .. tostring(DrownShake ~= nil))
        local asc = abilitySystem(pawn)
        log("  ability system found = " .. tostring(asc ~= nil))
        if asc then
            for _, path in ipairs(WATER_GE_PATHS) do
                local cls = geClass(path)
                log(("  active %s = %s"):format(shortName(path), cls and tostring(effectCount(asc, cls)) or "(class not loaded)"))
            end
            local regen = geClass(REGEN_GE_PATH)
            log("  active stamina regen effect = " .. (regen and tostring(effectCount(asc, regen)) or "(class not loaded)"))
        end
        if loc then
            local shore, gz = shoreCheck(pawn, loc)
            log("  shore check = " .. tostring(shore) .. (gz and (" (ground Z %.1f)"):format(gz) or ""))
        end
        log(("  floating = %s, surfaced = %s, diving = %s, holdZ = %s, lineZ = %s")
            :format(tostring(S.floating), tostring(S.surfaced), tostring(S.diving), tostring(S.holdZ), tostring(S.lineZ)))
        local n = 0
        for _ in pairs(AnimalDone) do n = n + 1 end
        log("  animals made water-safe so far: " .. n)
        log("===== end of report =====")
    end)
end)

log("Loaded v5.1. Hold Left Ctrl = dive, hold Space = swim up / hop out, F9 = on/off, Ctrl+Shift+W = report")
