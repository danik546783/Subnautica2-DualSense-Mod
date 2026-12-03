local source = debug.getinfo(1, "S").source
local scriptsDirectory = source:match("^@(.*[/\\])")
local function log(message)
    print("[Subnautica2DualSense] " .. message .. "\n")
end

if not scriptsDirectory then
    log("Could not locate the mod's scripts directory.")
    return
end

local dllPath = scriptsDirectory .. "DSXBridgeImpact.dll"
local effects = {}
for name, symbol in pairs({
    tool = "SendDSXResistanceLua",
    debugResistance = "SendDSXDebugResistanceLua",
    ability = "SendDSXAbilityVibrationLua",
    rightPulse = "SendDSXInteractionPulseLua",
    driveLeft = "SendDSXLeftResistanceLua",
    detent = "SendDSXGasDetentLua",
    impact = "SendDSXImpactKickLua",
    roarLeft = "SendDSXRoarLeftLua",
    roarRight = "SendDSXRoarRightLua",
    dialogueLeft = "SendDSXDialogueLeftLua",
    dialogueRight = "SendDSXDialogueRightLua",
    melee = "SendDSXMeleeResistanceLua",
    clearLeft = "ClearDSXLeftTriggerLua",
    clearRight = "ClearDSXTriggerLua",
    clearBoth = "ClearDSXTriggersLua",
    reload = "ReloadDSXSettingsLua",
    consumeApply = "ConsumeDSXSettingsApplyLua",
    toggleSettings = "ToggleDSXSettingsLua",
    isSettingsOpen = "IsSettingsWindowOpenLua",
    closeSettings = "CloseDSXSettingsLua",
}) do
    local callback, loadError = package.loadlib(dllPath, symbol)
    if not callback then
        log("Could not load " .. symbol .. " from " .. dllPath .. ": " .. tostring(loadError))
        return
    end
    effects[name] = callback
end

local loadProfile = assert(loadfile(scriptsDirectory .. "config.lua"))()(scriptsDirectory)
effects.reload()
local settings, settingsError = loadProfile(true)
if not settings then
    log(settingsError or "Could not load the settings schema.")
    return
elseif settingsError then
    log(settingsError)
end

local UEHelpers = require("UEHelpers")
local vehicleClass = "/Script/Subnautica2.SN2PossessableVehicle"
local playerClass = "/Script/Subnautica2.SN2PlayerCharacter"
local abilityClass = "/Script/GameplayAbilities.GameplayAbility"
local tadpoleClass = "/Script/Subnautica2.SN2Tadpole"
local dialogueSpeakerClass = "/Script/UWEDialogue.UWEDialogueSpeakerComponent"
local toolKinds = {
    BP_Scanner_C = "scanner",
    BP_Builder_C = "builder",
    BP_SonicResonator_C = "resonator",
    BP_SonicResonatorV2_C = "resonator",
    BP_SurvivalMultiTool_C = "multitool",
    BP_Wakemaker_C = "wakemaker",
}
local abilityKinds = {
    GA_Scan_C = "scanner",
    GA_BioScan_C = "scanner",
    GA_Builder_Construct_C = "builder",
    GA_Builder_Deconstruct_C = "builder",
    GA_SonicResonator_Blast_C = "resonator",
    GA_SonicResonator_AxumProjectile_C = "resonator",
    GA_SurvivalMultiTool_Cut_C = "multitool",
    GA_Wakemaker_C = "wakemaker",
}
local continuousTools = {scanner = true, builder = true, resonator = true}
local briefAbilityMs = 85
local interactionPulseMs = 85
-- GetInputAnalogKeyState takes an Unreal FKey, whereas UE4SS Key entries are virtual-key codes.
local rightTriggerKey = {KeyName = FName("Gamepad_RightTriggerAxis")}
local leftTriggerKey = {KeyName = FName("Gamepad_LeftTriggerAxis")}
local triggerDeadZone = 0.05
local builderReleaseThreshold = 0.15
local kickdownThreshold = 0.75
local tadpoleFullPressThreshold = 0.98
local impactDurationMs = 220
local minImpactSpeed = 200 -- Centimeters per second into the hit surface.
local stickMasks = {
    Gamepad_LeftY = {X = 0, Y = 0, Z = 0},
    Gamepad_Left2D = {X = 1, Y = 0, Z = 1},
}
local speedCaps = {"MaxWalkSpeed", "MaxSwimSpeed", "MaxFlySpeed"}
local boostMultiplier = 1.25
local feedbackAction = {start = 0, update = 1, stop = 2}
local noCallback = FName("None")
local nextFeedbackID = 0x44530000
local roarRangeSquared = 10000 * 10000
local predatorNames = {
    "leviathan", "predator", "marrowbreach", "needlershark", "needleshark", "tareel", "twineels",
}
local combatCues = {"roar", "scream", "screech", "aggro", "bite"}
local ambientCues = {"ambien", "rustl", "footstep", "foley", "idle", "aura", "music", "loop", "splash", "bubble"}
local knownPredatorEvents = {
    collector_leviathan_roar = true,
    collector_leviathan_agitated_vo = true,
    collector_leviathan_angry_vo = true,
    collector_leviathan_eat_player_vocals = true,
    collector_leviathan_nest_protect_attack_vo = true,
    generic_shark_warning_roar = true,
}
local predatorShakes = {
    BP_LeviathanRoarCameraShake_C = true,
    BP_MarrowbreachRoarCameraShake_C = true,
    BP_LeviathanShockwaveCameraShake_C = true,
}
local predatorCues = {
    GC_CollectorLeviathan_Attack_C = true,
    GC_CollectorLeviathan_Angry_Looping_C = true,
}
local fearRoarEffect = "GE_CollectorFearRoarStimulus_C"
local localController
local nextControllerLookup = 0
local heldTool
local heldToolKind
local scanAbilityAddress
local activeAbilities = {}
local builderActive
local builderReleased = false
local builderReleaseLoop
local pollBuilderRelease
local lastAbilityLog = {}
local previousHealth = {}
local bIsPiloting = false
local drivingVehicle
local drivingTadpole = false
local drivingPilotAddress
local departingVehicleAddress
local throttleLoop
local movementLoop
local tadpoleThrottle = 0
local lastVehicleVelocity
local tadpoleHum
local stickFilter
local stickFilterErrorLogged = false
local boosting = false
local speedOverride
local inputErrorLogged = false
local roarCooldown
local lastRoarLog = {}
local lastFearRoarStart
local abilitySystemLibrary
local voiceCooldowns = {}
local dialogueCooldown
local lastSubtitle
local wakemakerActive = false
local wakemakerStopping = false
local wakemakerInputSeen = false
local gripRumble
local mutedGrip
local feedbackErrorLogged = false
local gripBursts = {}
local activeTest
local pulses = {}
local appliedLeft = effects.clearLeft
local appliedRight
local clearBothPending = false
local updatePending = false
local unloading = false
local worldLoading = false
local menuGameState
local menuStateKey = "Subnautica2DualSense.Settings."
local syncVehiclePossession
local observedPawnAddress

local function isValid(object)
    return object and object:IsValid()
end

local function getObject(parameter)
    local object = parameter and parameter:get()
    if isValid(object) then
        return object
    end
end

local function sameObject(first, second)
    return isValid(first) and isValid(second) and first:GetAddress() == second:GetAddress()
end

local function isLocalController(controller)
    return isValid(controller) and controller:IsLocalPlayerController()
end

local function getLocalPlayer()
    if not isValid(localController) then
        local now = os.time()
        if now < nextControllerLookup then
            return nil
        end
        nextControllerLookup = now + 1
        local controller = UEHelpers:GetPlayerController()
        if isLocalController(controller) then
            localController = controller
        else
            -- UEHelpers can encounter a remote controller first on a listen server.
            for _, candidate in ipairs(FindAllOf("PlayerController") or {}) do
                if isLocalController(candidate) then
                    localController = candidate
                    break
                end
            end
        end
    end
    local pawn = isValid(localController) and localController:K2_GetPawn()
    return isValid(pawn) and pawn or nil
end

local function saveMenuGameState(state)
    if not ModRef.SetSharedVariable then
        return
    end
    if state then
        ModRef:SetSharedVariable(menuStateKey .. "World", state.world)
        ModRef:SetSharedVariable(menuStateKey .. "Controller", state.controller)
        ModRef:SetSharedVariable(menuStateKey .. "Pause", state.pausedByMod == true)
        ModRef:SetSharedVariable(menuStateKey .. "Cursor", state.cursorChanged)
    end
    ModRef:SetSharedVariable(menuStateKey .. "Pending", state ~= nil)
end

local function restoreMenuGameState()
    local state = menuGameState
    if not state then
        return
    end
    menuGameState = nil
    if isValid(state.world) then
        if state.pausedByMod then
            local gameplay = UEHelpers:GetGameplayStatics()
            if isValid(gameplay) and gameplay:IsGamePaused(state.world) then
                gameplay:SetGamePaused(state.world, false)
            end
        end
        if state.cursorChanged and isValid(state.controller)
            and sameObject(state.controller:GetWorld(), state.world) and state.controller.bShowMouseCursor then
            state.controller.bShowMouseCursor = false
        end
    end
    saveMenuGameState(nil)
end

local function restoreMenuAfterReload()
    if not ModRef.GetSharedVariable or not ModRef:GetSharedVariable(menuStateKey .. "Pending") then
        return
    end
    local world = ModRef:GetSharedVariable(menuStateKey .. "World")
    if isValid(world) then
        menuGameState = {
            world = world,
            controller = ModRef:GetSharedVariable(menuStateKey .. "Controller"),
            pausedByMod = ModRef:GetSharedVariable(menuStateKey .. "Pause"),
            cursorChanged = ModRef:GetSharedVariable(menuStateKey .. "Cursor"),
        }
        restoreMenuGameState()
    else
        saveMenuGameState(nil)
    end
end

local function syncSettingsWindow()
    if unloading then
        return
    end
    if worldLoading or not effects.isSettingsOpen(true) then
        restoreMenuGameState()
        return
    end
    if menuGameState then
        return
    end

    getLocalPlayer()
    local controller = localController
    local world = isValid(controller) and controller:GetWorld()
    if not isValid(world) then
        return
    end
    local gameplay = UEHelpers:GetGameplayStatics()
    if not isValid(gameplay) then
        return
    end
    local state = {world = world, controller = controller, cursorChanged = not controller.bShowMouseCursor}
    menuGameState = state
    if not gameplay:IsGamePaused(world) then
        state.pausedByMod = gameplay:SetGamePaused(world, true) == true
    end
    if state.cursorChanged then
        controller.bShowMouseCursor = true
    end
    saveMenuGameState(state)
end

local function readTrigger(key)
    if not isValid(localController) then
        return 0
    end
    local ok, value = pcall(localController.GetInputAnalogKeyState, localController, key)
    if not ok or type(value) ~= "number" then
        if not inputErrorLogged then
            inputErrorLogged = true
            log("Could not read the trigger axis " .. key.KeyName:ToString() .. " (" .. tostring(value) .. ").")
        end
        return 0
    end
    return value > triggerDeadZone and math.min(value, 1) or 0
end

local function playGripFeedback(rumble, action, intensity, smallMotors)
    local controller = rumble.controller
    if not isValid(controller) then
        return false
    end
    local ok, err = pcall(controller.PlayDynamicForceFeedback, controller, intensity, -1,
        true, smallMotors, true, smallMotors, action, rumble.latentInfo)
    if not ok and not feedbackErrorLogged then
        feedbackErrorLogged = true
        log("PlayDynamicForceFeedback failed (" .. tostring(err) .. ").")
    end
    return ok
end

local function stopGripFeedback()
    if gripRumble then
        playGripFeedback(gripRumble, feedbackAction.stop, 0, false)
        gripRumble = nil
    end
end

local function restoreGripScale()
    local muted = mutedGrip
    mutedGrip = nil
    if muted and isValid(muted.controller) and muted.controller.ForceFeedbackScale == 0 then
        muted.controller.ForceFeedbackScale = muted.scale
    end
end

local function muteAmbientGrip(mute)
    if mutedGrip and (not mute or not sameObject(mutedGrip.controller, localController)) then
        restoreGripScale()
    end
    if mute then
        -- Scope this to the local controller's live output. The game's other effects share these motors.
        local scale = localController.ForceFeedbackScale
        if type(scale) == "number" and scale > 0 then
            mutedGrip = {controller = localController, scale = scale}
            localController.ForceFeedbackScale = 0
        end
    end
end

local function updateGripFeedback()
    local burst = settings.enable_damage_rumble and settings.damage_rumble > 0 and gripBursts.damage and settings.damage_rumble
        or settings.enable_predator_roars and settings.roar_rumble > 0 and gripBursts.roar and settings.roar_rumble
    local intensity = burst
        or settings.enable_tadpole_engine_hum and tadpoleHum
        or settings.enable_aquaglider_rumble and wakemakerActive and settings.aquaglider_rumble > 0 and settings.aquaglider_rumble
    local pawn = not unloading and not worldLoading and not bIsPiloting and getLocalPlayer()
    muteAmbientGrip(not intensity and pawn and pawn:IsA(playerClass))
    if unloading or worldLoading or not intensity or not isValid(localController) then
        stopGripFeedback()
        return
    end
    if gripRumble and not sameObject(gripRumble.controller, localController) then
        stopGripFeedback()
    end

    -- One latent action keeps the hum and impacts on the same motors across updates.
    local smallMotors = type(burst) == "number"
    if gripRumble then
        if (gripRumble.intensity ~= intensity or gripRumble.smallMotors ~= smallMotors)
            and playGripFeedback(gripRumble, feedbackAction.update, intensity, smallMotors) then
            gripRumble.intensity = intensity
            gripRumble.smallMotors = smallMotors
        end
    elseif not feedbackErrorLogged then
        nextFeedbackID = nextFeedbackID + 1
        local rumble = {
            controller = localController,
            intensity = intensity,
            smallMotors = smallMotors,
            latentInfo = {
                CallbackTarget = localController,
                ExecutionFunction = noCallback,
                Linkage = -1,
                UUID = nextFeedbackID,
            },
        }
        if playGripFeedback(rumble, feedbackAction.start, intensity, smallMotors) then
            gripRumble = rumble
        end
    end
end

local function pulseGripFeedback(kind, duration)
    if unloading or worldLoading then
        return
    end
    local burst = {}
    gripBursts[kind] = burst
    updateGripFeedback()
    ExecuteInGameThreadWithDelay(duration, function()
        if gripBursts[kind] == burst then
            gripBursts[kind] = nil
            updateGripFeedback()
        end
    end)
end

local function setEquippedTool(tool)
    if (not heldTool and not tool) or sameObject(heldTool, tool) then
        return
    end
    heldTool = tool
    local class = tool and tool:GetClass()
    heldToolKind = isValid(class) and toolKinds[class:GetFName():ToString()] or nil
    scanAbilityAddress = nil
    activeAbilities = {}
    builderActive = nil
    builderReleased = false
    if builderReleaseLoop then
        CancelDelayedAction(builderReleaseLoop)
        builderReleaseLoop = nil
    end
    if heldToolKind == "builder" and EngineTickAvailable then
        builderReleaseLoop = LoopInGameThreadAfterFrames(1, pollBuilderRelease)
    end
    pulses.ability = nil
    pulses.right = nil
    pulses.melee = nil
    pulses.meleeVibration = nil
    wakemakerStopping = false
    wakemakerInputSeen = false
    if wakemakerActive then
        wakemakerActive = false
        updateGripFeedback()
    end
    if tool then
        log("Equipped " .. tool:GetFullName())
    end
end

local function updateTriggers()
    if unloading or updatePending then
        return
    end

    updatePending = true
    ExecuteInGameThread(function()
        updatePending = false
        if unloading then
            return
        end

        if clearBothPending then
            clearBothPending = false
            effects.clearBoth()
            appliedLeft = effects.clearLeft
            appliedRight = effects.clearRight
        end
        if worldLoading then
            return
        end

        if pulses.impact and settings.impact_trigger_force > 0 then
            if appliedLeft ~= effects.impact or appliedRight ~= effects.impact then
                effects.impact()
                appliedLeft, appliedRight = effects.impact, effects.impact
            end
            return
        end

        local driving = bIsPiloting and not drivingTadpole or wakemakerActive
        local roar = settings.enable_predator_roars and pulses.roar
        local dialogue = settings.enable_dialogue_pulse and settings.dialogue_pulse > 0 and pulses.dialogue
        local toolRight
        if settings.enable_tools_feedback and settings.tools_trigger_intensity > 0 then
            local toolVibrating = heldToolKind == "builder" and builderActive
                or heldToolKind ~= "builder" and continuousTools[heldToolKind] and (pulses.ability or next(activeAbilities))
            toolRight = pulses.melee and (pulses.meleeVibration and effects.rightPulse or effects.melee)
                or toolVibrating and effects.ability
                or pulses.right and effects.rightPulse
                or continuousTools[heldToolKind] and effects.tool
        end
        local left = roar and effects.roarLeft
            or dialogue and effects.dialogueLeft
            or driving and effects.driveLeft or effects.clearLeft
        local right = roar and effects.roarRight
            or activeTest and effects.debugResistance
            or dialogue and effects.dialogueRight
            or driving and effects.detent
            or toolRight
            or effects.clearRight
        if appliedLeft == effects.impact and left == effects.clearLeft and right == effects.clearRight then
            effects.clearBoth()
            appliedLeft, appliedRight = left, right
            return
        end
        if left ~= appliedLeft then
            left()
            appliedLeft = left
        end
        if right ~= appliedRight then
            right()
            appliedRight = right
        end
    end)
end

local function pulse(kind, duration)
    if unloading or pulses[kind] then
        return
    end

    local token = {}
    pulses[kind] = token
    updateTriggers()
    ExecuteInGameThreadWithDelay(duration, function()
        if pulses[kind] == token then
            pulses[kind] = nil
            updateTriggers()
        end
    end)
end

local function playImpact()
    if unloading or worldLoading or pulses.impact or gripBursts.damage then
        return
    end
    -- The collision and its health reduction can both report the same hit.
    if settings.impact_trigger_force > 0 then
        pulse("impact", impactDurationMs)
    end
    if settings.enable_damage_rumble and settings.damage_rumble > 0 then
        pulseGripFeedback("damage", impactDurationMs)
    end
end

local function strikeWithMultitool()
    if pulses.melee or unloading then
        return
    end
    pulses.meleeVibration = nil
    pulse("melee", 120)
    local token = pulses.melee
    ExecuteWithDelay(55, function()
        if pulses.melee == token then
            pulses.meleeVibration = true
            updateTriggers()
        end
    end)
end

local function logDialogue(source, detail)
    if voiceCooldowns[source] or unloading then
        return
    end
    local token = {}
    voiceCooldowns[source] = token
    log("Dialogue " .. source .. (detail and " (" .. detail .. ")" or ""))
    if not dialogueCooldown and not worldLoading and settings.enable_dialogue_pulse and settings.dialogue_pulse > 0 then
        dialogueCooldown = token
        pulse("dialogue", 95)
        ExecuteInGameThreadWithDelay(750, function()
            if dialogueCooldown == token then
                dialogueCooldown = nil
            end
        end)
    end
    ExecuteWithDelay(700, function()
        if voiceCooldowns[source] == token then
            voiceCooldowns[source] = nil
        end
    end)
end

local function isLocalDialogueSource(source)
    if not isValid(source) then
        return false
    end
    local player = getLocalPlayer()
    return player and sameObject(source:GetWorld(), player:GetWorld())
end

local function dialogueLineDetail(line)
    if not line then
        return nil
    end
    local detail = line.EventKey
    if type(detail) == "string" and detail ~= "" then
        return detail
    end
    local text = line.SpokenText
    if text then
        local value = type(text) == "string" and text or text:ToString()
        if value and value ~= "" then
            return (value:gsub("%s+", " "))
        end
    end
end

local function sampleSubtitle()
    local state = isValid(localController) and localController.PlayerState
    local speaker = isValid(state) and state.DialoguePDASpeakerComponent
    local view = isValid(speaker) and speaker.DialogueViewModel
    local line = isValid(view) and view.ShouldDisplay and view.LineText
    local text = type(line) == "string" and line or (line and line:ToString() or nil)
    if text ~= lastSubtitle then
        lastSubtitle = text
        if text and text ~= "" then
            logDialogue("PDA subtitle", text:gsub("%s+", " "))
        end
    end
end

local function roarAt(source, location, kind, eventName)
    if not settings.enable_predator_roars or unloading or worldLoading or not eventName or not isValid(source) or not location then
        return
    end

    local player = getLocalPlayer()
    if not player or not sameObject(source:GetWorld(), player:GetWorld()) then
        return
    end
    local position = player:K2_GetActorLocation()
    if not position or type(location.X) ~= "number" or type(location.Y) ~= "number"
        or type(location.Z) ~= "number" then
        return
    end
    local dx, dy, dz = location.X - position.X, location.Y - position.Y, location.Z - position.Z
    if dx * dx + dy * dy + dz * dz > roarRangeSquared then
        return
    end

    local now = os.time()
    local logKey = kind .. " " .. eventName
    if not lastRoarLog[logKey] or now - lastRoarLog[logKey] >= 5 then
        lastRoarLog[logKey] = now
        log("Nearby predator " .. logKey)
    end
    if roarCooldown then
        return
    end

    local token = {}
    roarCooldown = token
    pulseGripFeedback("roar", 550)
    pulse("roar", 120)
    ExecuteInGameThreadWithDelay(1500, function()
        if roarCooldown == token then
            roarCooldown = nil
        end
    end)
end

local function containsAny(name, fragments)
    for _, fragment in ipairs(fragments) do
        if name:find(fragment, 1, true) then
            return true
        end
    end
end

local function className(object)
    local class = isValid(object) and object:GetClass()
    return isValid(class) and class:GetFName():ToString() or nil
end

local function isPredatorActor(actor)
    local name = className(actor)
    return name and containsAny(name:lower():gsub("_", ""), predatorNames)
end

local function predatorEventName(asset, component)
    if not isValid(asset) then
        return nil
    end
    local eventName = asset:GetFName():ToString()
    local name = eventName:lower()
    if containsAny(name, ambientCues) then
        return nil
    end
    if knownPredatorEvents[name] or name == "roar" or name:match("^creature_roar") then
        return eventName
    end
    if not containsAny(name, combatCues) then
        return nil
    end

    -- Names on attached cues can be generic when the emitting actor identifies the creature.
    local compactName = name:gsub("_", "")
    if compactName:find("collector", 1, true) or containsAny(compactName, predatorNames) then
        return eventName
    end
    local owner = component and component:GetOwner()
    if isPredatorActor(owner) then
        return eventName
    end
end

local function predatorShakeName(shake)
    if isValid(shake) then
        local name = shake:GetFName():ToString()
        return predatorShakes[name] and name or predatorEventName(shake)
    end
end

local function roarFromComponent(component, asset, kind)
    local eventName = predatorEventName(asset, component)
    if eventName then
        roarAt(component, component:K2_GetComponentLocation(), kind, eventName)
    end
end

local function onFmodPlay(context)
    local component = getObject(context)
    if component and not voiceCooldowns["FMOD dialogue speaker"]
        and component:IsA(dialogueSpeakerClass) and isLocalDialogueSource(component) then
        local owner = component:GetOwner()
        local player = getLocalPlayer()
        local playerState = isValid(localController) and localController.PlayerState
        if not isValid(owner) or sameObject(owner, playerState) or sameObject(owner, localController)
            or sameObject(owner, player) then
            local sound = component.Event
            logDialogue("FMOD dialogue speaker", isValid(sound) and sound:GetFName():ToString()
                or dialogueLineDetail(component.PlayingDialogueLine))
        end
    end
    if component then
        roarFromComponent(component, component.Event, "FMOD")
    end
end

local function onFmodVoice2D(_, worldContext, event, autoPlay)
    local sound = getObject(event)
    if voiceCooldowns["FMOD PlayEvent2D"] or not sound or not autoPlay or not autoPlay:get()
        or not isLocalDialogueSource(getObject(worldContext)) then
        return
    end
    local eventName = sound:GetFName():ToString()
    local name = eventName:lower()
    if not name:match("^pda_ui_") and (name:find("dialogue", 1, true) or name:find("voice", 1, true)
        or name:match("^vo_") or name:find("_vo_", 1, true)) then
        logDialogue("FMOD PlayEvent2D", eventName)
    end
end

local function onPdaAlert(context, dialogueInfo)
    local component = getObject(context)
    if component and getLocalPlayer() and isValid(localController)
        and sameObject(component:GetOwner(), localController.PlayerState) then
        local info = dialogueInfo and dialogueInfo:get()
        local dialogue = info and info.Dialogue
        logDialogue("PDA PlayAlert", isValid(dialogue) and dialogue:GetFName():ToString())
    end
end

local function onDialogueReplay(context, worldContext)
    if isLocalDialogueSource(getObject(worldContext)) then
        local view = getObject(context)
        logDialogue("journal PlaySound", view and dialogueLineDetail(view.Line))
    end
end

local function onFmodAttached(_, event, attachTo, _, _, _, _, autoPlay)
    if not autoPlay or not autoPlay:get() then
        return
    end
    local component = getObject(attachTo)
    if component then
        roarFromComponent(component, getObject(event), "FMOD")
    end
end

local function onFmodAtLocation(_, worldContext, event, transform, autoPlay)
    local eventName = autoPlay and autoPlay:get() and predatorEventName(getObject(event))
    if eventName then
        local location = transform and transform:get()
        roarAt(getObject(worldContext), location and location.Translation, "FMOD", eventName)
    end
end

local function onRoarWorldShake(_, worldContext, shakeClass, epicenter)
    local eventName = predatorShakeName(getObject(shakeClass))
    if eventName and epicenter then
        roarAt(getObject(worldContext), epicenter:get(), "camera shake", eventName)
    end
end

local function onRoarSourceShake(context, shakeClass)
    local source = getObject(context)
    local eventName = source and predatorShakeName(getObject(shakeClass) or source.CameraShake)
    if eventName then
        roarAt(source, source:K2_GetComponentLocation(), "camera shake", eventName)
    end
end

local function roarFromActor(actor, kind, eventName)
    if isValid(actor) then
        roarAt(actor, actor:K2_GetActorLocation(), kind, eventName)
    end
end

local function onPredatorCue(context, targetParameter, parameters)
    local name = className(getObject(context))
    if not name or not predatorCues[name] then
        return
    end
    local target = getObject(targetParameter)
    local data = parameters and parameters:get()
    local weakInstigator = data and data.Instigator
    local instigator = weakInstigator and weakInstigator:Get()
    if isPredatorActor(target) then
        roarFromActor(target, "gameplay cue", name)
    elseif isPredatorActor(instigator) then
        roarFromActor(instigator, "gameplay cue", name)
    else
        local location = data and data.Location
        if location and type(location.X) == "number" and type(location.Y) == "number"
            and type(location.Z) == "number" and (location.X ~= 0 or location.Y ~= 0 or location.Z ~= 0) then
            roarAt(target or instigator, location, "gameplay cue", name)
        else
            roarFromActor(target, "gameplay cue", name)
        end
    end
end

local function getAbilitySystemLibrary()
    if not isValid(abilitySystemLibrary) then
        abilitySystemLibrary = StaticFindObject("/Script/GameplayAbilities.Default__AbilitySystemBlueprintLibrary")
    end
    return isValid(abilitySystemLibrary) and abilitySystemLibrary or nil
end

local function isFearRoarEffect(effect)
    local name = isValid(effect) and effect:GetFName():ToString()
    return name == fearRoarEffect or name == "Default__" .. fearRoarEffect
end

local function roarFromEffectContext(context)
    local library = context and getAbilitySystemLibrary()
    if library and library:EffectContextIsValid(context) then
        local source = library:EffectContextGetInstigatorActor(context)
        if not isPredatorActor(source) then
            local causer = library:EffectContextGetEffectCauser(context)
            if isValid(causer) then
                source = causer
            end
        end
        roarFromActor(source, "gameplay effect", fearRoarEffect)
    end
end

local function onFearRoarAbilityEffect(context, effect)
    if isFearRoarEffect(getObject(effect)) then
        local ability = getObject(context)
        roarFromActor(ability and ability:GetAvatarActorFromActorInfo(), "gameplay effect", fearRoarEffect)
    end
end

local function onFearRoarAbilitySpec(context, specHandle)
    local ability = getObject(context)
    local source = ability and ability:GetAvatarActorFromActorInfo()
    if not isPredatorActor(source) then
        return
    end
    local spec = specHandle and specHandle:get()
    local library = spec and getAbilitySystemLibrary()
    if library and isFearRoarEffect(library:GetGameplayEffectFromSpecHandle(spec)) then
        roarFromActor(source, "gameplay effect", fearRoarEffect)
    end
end

local function sampleFearRoar(pawn)
    local asc = pawn and pawn.UWEAbilitySystemComponent
    local container = isValid(asc) and asc.ActiveGameplayEffects
    local activeEffects = container and container.GameplayEffects_Internal
    local start
    if activeEffects then
        activeEffects:ForEach(function(_, element)
            local effect = element:get()
            local spec = effect and effect.Spec
            if spec and not effect.bIsInhibited and isFearRoarEffect(spec.Def) then
                start = effect.StartWorldTime
                if start ~= lastFearRoarStart then
                    roarFromEffectContext(spec.EffectContext)
                end
                return true
            end
        end)
    end
    lastFearRoarStart = start
end

local function onTridentBite(context, _, tagCount)
    if tagCount and tagCount:get() > 0 then
        roarFromActor(getObject(context), "impact", "SN2Trident:OnDealLeviathanBite")
    end
end

local function selectedAbilityName(ability)
    if not isValid(ability) then
        return nil
    end
    local class = ability:GetClass()
    local name = isValid(class) and class:GetFName():ToString()
    if name and heldToolKind and abilityKinds[name] == heldToolKind then
        return name
    end
end

local function reportAbility(name)
    local now = os.time()
    if not lastAbilityLog[name] or now - lastAbilityLog[name] >= 2 then
        lastAbilityLog[name] = now
        log("Ability " .. name)
    end
end

local function sampleHealth(player)
    local current = {}
    local damaged = false
    local function readHealth(actor)
        if not isValid(actor) then
            return
        end
        local address = actor:GetAddress()
        if current[address] ~= nil then
            return
        end
        local healthSet = actor.HealthSetComponent
        local health = isValid(healthSet) and healthSet:GetHealth()
        if type(health) == "number" then
            current[address] = health
            damaged = damaged or (previousHealth[address] ~= nil and health < previousHealth[address])
        end
    end

    readHealth(player)
    if bIsPiloting and isValid(drivingVehicle) then
        readHealth(drivingVehicle)
        local pilot = drivingVehicle.Pilot
        if isValid(pilot) and pilot:GetAddress() == drivingPilotAddress then
            readHealth(pilot)
        end
    end
    previousHealth = current
    if damaged then
        playImpact()
    end
end

local function onDamageApplied(_, _, _, receiver)
    local target = getObject(receiver)
    local player = getLocalPlayer()
    if sameObject(target, player) or sameObject(target, drivingVehicle)
        or (target and bIsPiloting and target:GetAddress() == drivingPilotAddress) then
        sampleHealth(player)
    end
end

local function checkVehicleHit(vehicle, otherComponent, normal)
    if not bIsPiloting or unloading or worldLoading or not normal or not sameObject(vehicle, drivingVehicle)
        or not sameObject(vehicle, getLocalPlayer()) then
        return
    end

    -- Current velocity can already have been clipped by the collision.
    local function normalSpeed(velocity)
        return velocity and (velocity.X * normal.X + velocity.Y * normal.Y + velocity.Z * normal.Z) or 0
    end
    local obstacleSpeed = isValid(otherComponent) and normalSpeed(otherComponent:GetComponentVelocity()) or 0
    local approachSpeed = obstacleSpeed - math.min(normalSpeed(vehicle:GetVelocity()), normalSpeed(lastVehicleVelocity))
    if approachSpeed >= minImpactSpeed then
        playImpact()
    end
end

local function onVehicleComponentHit(context, _, _, other, _, hitParameter)
    if not bIsPiloting then
        return
    end
    local component = getObject(context)
    local vehicle = component and component:GetOwner()
    if sameObject(vehicle, drivingVehicle) then
        local hit = hitParameter:get()
        checkVehicleHit(vehicle, getObject(other), hit and hit.ImpactNormal)
    end
end

local function onActorHit(context, _, _, other, _, _, hitNormal)
    if bIsPiloting then
        local vehicle = getObject(context)
        if sameObject(vehicle, drivingVehicle) then
            checkVehicleHit(vehicle, getObject(other), hitNormal:get())
        end
    end
end

local function hasWakemakerThrust(spec)
    local thrust = false
    local function checkInstances(instances)
        if instances then
            instances:ForEach(function(_, element)
                local instance = getObject(element)
                if instance then
                    local boost = instance.SwimBoostEffect
                    local handle = boost and boost.Handle
                    thrust = thrust or instance.HasSwimBoost == true or (type(handle) == "number" and handle >= 0)
                    return thrust
                end
            end)
        end
    end
    checkInstances(spec.NonReplicatedInstances)
    if not thrust then
        checkInstances(spec.ReplicatedInstances)
    end
    return thrust
end

local function setBuilding(active)
    if active and readTrigger(rightTriggerKey) < builderReleaseThreshold then
        return
    end
    if active ~= builderActive then
        if builderActive and not active then
            log("Builder vibration stopped.")
        end
        builderActive = active
        if active then
            builderReleased = false
        end
        updateTriggers()
    end
end

pollBuilderRelease = function()
    if readTrigger(rightTriggerKey) < builderReleaseThreshold then
        if builderActive then
            setBuilding(false)
        end
        builderReleased = true
        return true
    end
end

local function sampleBuilder(wasActive, hasSpec)
    if pollBuilderRelease() then
        if not hasSpec then
            builderActive = nil
        end
    elseif builderActive == nil and hasSpec then
        setBuilding(true)
    elseif builderActive and wasActive and not hasSpec then
        setBuilding(false)
    end
end

local function vectorLengthSquared(vector)
    return vector and (vector.X * vector.X + vector.Y * vector.Y + vector.Z * vector.Z) or 0
end

local function wakemakerHasInput(player, movement)
    local input = vectorLengthSquared(player:GetLastMovementInputVector()) > 0.0025
        or isValid(movement) and vectorLengthSquared(movement:GetCurrentAcceleration()) > 1
    wakemakerInputSeen = wakemakerInputSeen or input
    return input or not wakemakerInputSeen
end

local function sampleLocalPlayer()
    if unloading or worldLoading then
        return
    end

    local player = getLocalPlayer()
    syncVehiclePossession(player)
    local isPlayerCharacter = player and player:IsA(playerClass)
    local previousToolKind = heldToolKind
    local wasWakemakerActive = wakemakerActive
    local hadWakemakerSpec = activeAbilities.GA_Wakemaker_C
    local wasActive = next(activeAbilities) ~= nil
    if isPlayerCharacter and not bIsPiloting then
        local equipment = player.EquippedItemsComponent
        if isValid(equipment) then
            local tool = equipment:GetEquippedTool()
            setEquippedTool(isValid(tool) and tool or nil)
        end
    elseif not bIsPiloting then
        setEquippedTool(nil)
    end

    local observed = {}
    local wakemakerThrust = false
    if isPlayerCharacter and heldToolKind and not bIsPiloting then
        local abilitySystem = player:GetASC()
        local abilities = isValid(abilitySystem) and abilitySystem.ActivatableAbilities
        local items = abilities and abilities.Items
        if items then
            items:ForEach(function(_, element)
                local spec = element:get()
                local name = spec and type(spec.ActiveCount) == "number" and spec.ActiveCount > 0
                    and selectedAbilityName(spec.Ability)
                if name then
                    if not activeAbilities[name] and not observed[name] then
                        reportAbility(name)
                        if heldToolKind == "multitool" then
                            strikeWithMultitool()
                        end
                    end
                    observed[name] = true
                    if heldToolKind == "wakemaker" then
                        wakemakerThrust = wakemakerThrust or hasWakemakerThrust(spec)
                    end
                end
            end)
        end
    end

    activeAbilities = observed
    if heldToolKind == "builder" then
        sampleBuilder(wasActive, next(observed) ~= nil)
    end
    if observed.GA_Wakemaker_C and not hadWakemakerSpec then
        wakemakerStopping = false
    end
    local movement = isPlayerCharacter and player.CharacterMovement
    -- R2 controls the lights. Velocity is the fallback until this pawn exposes swim input.
    wakemakerActive = heldToolKind == "wakemaker" and isPlayerCharacter and isValid(heldTool) and not wakemakerStopping
        and heldTool.IsEnergyEmpty ~= true and vectorLengthSquared(player:GetVelocity()) > 100
        and wakemakerHasInput(player, movement)
        and (wakemakerThrust or isValid(movement) and movement:IsSwimming()) or false
    if wakemakerActive and not wasWakemakerActive then
        log("Wakemaker propulsion rumble started.")
    end
    sampleHealth(player)
    sampleFearRoar(player)
    sampleSubtitle()
    updateGripFeedback()
    if previousToolKind ~= heldToolKind or wasActive ~= (next(activeAbilities) ~= nil)
        or wasWakemakerActive ~= wakemakerActive then
        updateTriggers()
    end
end

local function observeAbility(ability, ending)
    local name = selectedAbilityName(ability)
    if not name or bIsPiloting or not ability:IsA(abilityClass)
        or not sameObject(ability:GetAvatarActorFromActorInfo(), getLocalPlayer()) then
        return
    end

    reportAbility(name)
    if heldToolKind == "multitool" then
        if not ending then
            strikeWithMultitool()
        end
    elseif heldToolKind == "builder" then
        if ending or builderActive == nil or builderReleased then
            setBuilding(not ending)
        end
    elseif continuousTools[heldToolKind] then
        if not activeAbilities[name] then
            pulse("ability", briefAbilityMs)
        elseif ending then
            pulses.ability = nil
        end
    end
    return ability
end

local function onAbilityStarted(context)
    local ability = getObject(context)
    local class = ability and ability:GetClass()
    if isValid(class) and class:GetFName():ToString() == "GA_AI_Roar_Collector_C" then
        local creature = ability:GetAvatarActorFromActorInfo()
        if isValid(creature) then
            roarAt(creature, creature:K2_GetActorLocation(), "ability", "GA_AI_Roar_Collector_C")
        end
        return
    end
    if observeAbility(ability) and heldToolKind == "wakemaker" then
        wakemakerStopping = false
    end
end

local function onAbilityEnded(context)
    if observeAbility(getObject(context), true) then
        if heldToolKind == "wakemaker" then
            wakemakerStopping = true
            if wakemakerActive then
                wakemakerActive = false
                updateGripFeedback()
                updateTriggers()
            end
        end
        ExecuteInGameThread(sampleLocalPlayer)
    end
end

local function pulseInteraction()
    if heldToolKind ~= "builder" and continuousTools[heldToolKind] then
        pulse("right", interactionPulseMs)
    end
end

local function onPickup(_, player, item)
    if getObject(item) and sameObject(getObject(player), getLocalPlayer()) then
        pulseInteraction()
    end
end

local function onPickupConfirmed(context, item)
    local inventory, player = getObject(context), getLocalPlayer()
    if inventory and player and getObject(item)
        and (sameObject(inventory:GetOwner(), player)
            or (player:IsA(playerClass) and sameObject(inventory, player:GetInventory()))) then
        pulseInteraction()
    end
end

local function onInteract(context)
    local component, player = getObject(context), getLocalPlayer()
    if component and player then
        local owner = component:GetOwner()
        if sameObject(owner, player) or sameObject(owner, localController) then
            pulseInteraction()
        end
    end
end

local function onHarvest(_, owningAbility)
    local ability = getObject(owningAbility)
    if heldToolKind == "multitool" and ability and sameObject(ability:GetAvatarActorFromActorInfo(), getLocalPlayer()) then
        strikeWithMultitool()
    end
end

local function isLocalToolbar(context)
    local toolbar = getObject(context)
    return toolbar and sameObject(toolbar:GetOwner(), getLocalPlayer())
end

local function onToolChanged(context, _, newTool)
    if not isLocalToolbar(context) then
        return
    end

    local tool = getObject(newTool)
    setEquippedTool(tool)
    updateTriggers()
end

local function onUnequip(context)
    if isLocalToolbar(context) then
        setEquippedTool(nil)
        updateTriggers()
    end
end

local function onBuilderBegan(context)
    if heldToolKind == "builder" and sameObject(getObject(context), heldTool) then
        setBuilding(true)
    end
end

local function onBuilderEnded(context)
    if heldToolKind == "builder" and sameObject(getObject(context), heldTool) then
        setBuilding(false)
    end
end

local function onBuilderTaskFinished(context)
    local task = getObject(context)
    local ability = task and task.Ability
    if heldToolKind == "builder" and selectedAbilityName(ability)
        and sameObject(ability:GetAvatarActorFromActorInfo(), getLocalPlayer()) then
        setBuilding(false)
    end
end

local function onBuilderTaskStarted(_, owningAbility)
    local ability = getObject(owningAbility)
    if heldToolKind == "builder" and selectedAbilityName(ability)
        and sameObject(ability:GetAvatarActorFromActorInfo(), getLocalPlayer()) then
        setBuilding(true)
    end
end

local function onBuilderUnequipped(context)
    if heldToolKind == "builder" and sameObject(getObject(context), heldTool) then
        setEquippedTool(nil)
        updateTriggers()
    end
end

local function onScanStart(_, owningAbility)
    local ability = observeAbility(getObject(owningAbility))
    if not ability then
        return
    end

    scanAbilityAddress = ability:GetAddress()
    updateTriggers()
end

local function onScanStop(context, cancelled)
    local task = getObject(context)
    local ability = task and task.Ability
    -- The start hook recorded this ability only after verifying its local avatar.
    if not scanAbilityAddress or not isValid(ability) or ability:GetAddress() ~= scanAbilityAddress then
        return
    end

    scanAbilityAddress = nil
    log(cancelled and cancelled:get() and "Scan cancelled." or "Scan stopped.")
    ExecuteInGameThread(sampleLocalPlayer)
end

local function restoreTadpoleStick()
    local filter = stickFilter
    stickFilter = nil
    if not filter or not isValid(filter.input) then
        return
    end

    -- Neutralize our modifiers first, even if an input rebuild has replaced their mappings.
    for _, modifier in pairs(filter.modifiers) do
        if isValid(modifier) then
            modifier.Scalar = {X = 1, Y = 1, Z = 1}
        end
    end
    local mappings = filter.input.EnhancedActionMappings
    for i = 1, #mappings do
        local modifiers = mappings[i].Modifiers
        local kept = {}
        for j = 1, #modifiers do
            local modifier = modifiers[j]
            local owned = false
            for _, ours in pairs(filter.modifiers) do
                if sameObject(modifier, ours) then
                    owned = true
                    break
                end
            end
            if not owned then
                kept[#kept + 1] = modifier
            end
        end
        if #kept < #modifiers then
            modifiers:Empty()
            for j, modifier in ipairs(kept) do
                modifiers[j] = modifier
            end
        end
    end
end

local function filterTadpoleStick()
    local input = localController.PlayerInput
    if stickFilter and not sameObject(stickFilter.input, input) then
        restoreTadpoleStick()
    end
    if not isValid(input) or not input:IsA("/Script/EnhancedInput.EnhancedPlayerInput") then
        return
    end
    stickFilter = stickFilter or {input = input, modifiers = {}, reportedKeys = {}}

    -- Use the active player mappings so a rebuild or rebind never edits a shared input asset.
    local mappings = input.EnhancedActionMappings
    for i = 1, #mappings do
        local mapping = mappings[i]
        local key = mapping.Key.KeyName:ToString()
        local action = mapping.Action
        if stickMasks[key] and isValid(action) and action:GetFName():ToString() == "IA_Move" then
            local modifier = stickFilter.modifiers[key]
            if not isValid(modifier) then
                local class = StaticFindObject("/Script/EnhancedInput.InputModifierScalar")
                if not isValid(class) then
                    return
                end
                modifier = StaticConstructObject(class, input)
                if not isValid(modifier) then
                    return
                end
                modifier.Scalar = stickMasks[key]
                stickFilter.modifiers[key] = modifier
            end
            local modifiers = mapping.Modifiers
            local alreadyFiltered = false
            for j = 1, #modifiers do
                if sameObject(modifiers[j], modifier) then
                    alreadyFiltered = true
                    break
                end
            end
            if not alreadyFiltered then
                -- Mask the physical axis before any stock swizzle or response curve.
                for j = #modifiers, 1, -1 do
                    modifiers[j + 1] = modifiers[j]
                end
                modifiers[1] = modifier
                if not stickFilter.reportedKeys[key] then
                    stickFilter.reportedKeys[key] = true
                    log("Tadpole forward stick axis filtered on " .. key .. ".")
                end
            end
        end
    end
end

local function changeTadpoleStick(callback)
    local ok, err = pcall(callback)
    if not ok and not stickFilterErrorLogged then
        stickFilterErrorLogged = true
        log("Could not update the Tadpole stick filter (" .. tostring(err) .. ").")
    end
end

local function restoreVehicleSpeed()
    local saved = speedOverride
    speedOverride = nil
    if saved and isValid(saved.component) then
        for property, cap in pairs(saved.caps) do
            -- Preserve chassis updates that changed the cap while boost was active.
            if saved.component[property] == cap.applied then
                saved.component[property] = cap.base
            end
        end
    end
end

local function boostVehicleSpeed()
    if not drivingVehicle:HasAuthority() then
        return
    end
    local movement = drivingVehicle.CharacterMovement
    if not isValid(movement) then
        return
    end

    local caps = {}
    speedOverride = {component = movement, caps = caps}
    for _, property in ipairs(speedCaps) do
        local base = movement[property]
        if type(base) == "number" and base > 0 and base < math.huge then
            movement[property] = base * boostMultiplier
            caps[property] = {base = base, applied = movement[property]}
        end
    end
end

local function stopVehiclePolling()
    bIsPiloting = false
    changeTadpoleStick(restoreTadpoleStick)
    if throttleLoop then
        CancelDelayedAction(throttleLoop)
        throttleLoop = nil
    end
    if movementLoop then
        CancelDelayedAction(movementLoop)
        movementLoop = nil
    end
    tadpoleThrottle = 0
    lastVehicleVelocity = nil
    tadpoleHum = nil
    restoreVehicleSpeed()
    boosting = false
    drivingVehicle = nil
    drivingTadpole = false
    drivingPilotAddress = nil
end

local function exitVehicle()
    stopVehiclePolling()
    setEquippedTool(nil)
    scanAbilityAddress = nil
    activeTest = nil
    activeAbilities = {}
    pulses = {impact = not worldLoading and pulses.impact or nil}
    clearBothPending = true
    updateTriggers()
    updateGripFeedback()
end

local function tickVehicleMovement()
    if not bIsPiloting or unloading or not sameObject(drivingVehicle, getLocalPlayer()) then
        return
    end
    lastVehicleVelocity = drivingVehicle:GetVelocity()
    if drivingTadpole and settings.enable_tadpole_triggers and not menuGameState and tadpoleThrottle ~= 0 then
        drivingVehicle:AddMovementInput(drivingVehicle:GetActorForwardVector(), tadpoleThrottle, false)
    end
end

local function pollVehicleThrottle()
    if not bIsPiloting or unloading then
        return
    end

    local pawn = getLocalPlayer()
    if not sameObject(pawn, drivingVehicle) then
        exitVehicle()
        return
    end

    local gas = readTrigger(rightTriggerKey)
    local brake = readTrigger(leftTriggerKey)
    local driveAllowed = not menuGameState and not localController:IsMoveInputIgnored()
        and (not drivingTadpole or not drivingVehicle.bBroken and drivingVehicle:GetIsPowered() ~= false)
    if not driveAllowed then
        gas, brake = 0, 0
    end
    local kickdown = gas >= kickdownThreshold
    if drivingTadpole then
        local controls = settings.enable_tadpole_triggers
        if controls then
            changeTadpoleStick(filterTadpoleStick)
            tadpoleThrottle = gas - brake
        end
        local throttle = math.max(gas, brake)
        kickdown = controls and throttle >= tadpoleFullPressThreshold
        tadpoleHum = nil
        local ceiling = settings.tadpole_engine_rumble
        if settings.enable_tadpole_engine_hum and driveAllowed and ceiling > 0 then
            local speedSquared = vectorLengthSquared(drivingVehicle:GetVelocity())
            if speedSquared > 100 then
                if not controls then
                    throttle = math.min(math.sqrt(speedSquared) / 500, 1)
                end
                local travel = math.max(0, (throttle - triggerDeadZone) / (1 - triggerDeadZone))
                tadpoleHum = throttle > 0 and ceiling * (1 + 8 * travel * travel) / 9 or nil
            end
        end
    end
    if not movementLoop then
        tickVehicleMovement()
    end
    if kickdown ~= boosting then
        boosting = kickdown
        if boosting then
            boostVehicleSpeed()
        else
            restoreVehicleSpeed()
        end
    end
    updateGripFeedback()
end

local function enterVehicle(vehicle, pilot)
    if unloading or worldLoading then
        return
    end
    if not sameObject(vehicle, drivingVehicle) then
        stopVehiclePolling()
        drivingVehicle = vehicle
        drivingTadpole = vehicle:IsA(tadpoleClass)
        bIsPiloting = true
        lastVehicleVelocity = vehicle:GetVelocity()
        inputErrorLogged = false
        setEquippedTool(nil)
        throttleLoop = LoopInGameThreadWithDelay(40, pollVehicleThrottle)
        if EngineTickAvailable then
            -- Character movement consumes its input every frame. Reuse the sampled axes until the next poll.
            movementLoop = LoopInGameThreadAfterFrames(1, tickVehicleMovement)
        end
        clearBothPending = clearBothPending or drivingTadpole
        if drivingTadpole and settings.enable_tadpole_triggers then
            changeTadpoleStick(filterTadpoleStick)
            log("Tadpole input active on " .. vehicle:GetFName():ToString() .. ".")
        end
    end
    if isValid(pilot) then
        drivingPilotAddress = pilot:GetAddress()
    end
    sampleHealth(getLocalPlayer())
    updateTriggers()
    updateGripFeedback()
end

local function ReloadConfig(force)
    if unloading then
        return
    end
    local updated, err = loadProfile(force)
    if err then
        log(err)
    end
    if not updated then
        return
    end
    effects.reload()
    local old = settings
    settings = updated
    if not settings.enable_tadpole_triggers and old.enable_tadpole_triggers and drivingTadpole then
        tadpoleThrottle = 0
        boosting = false
        restoreVehicleSpeed()
        changeTadpoleStick(restoreTadpoleStick)
    end
    if not settings.enable_damage_rumble then
        gripBursts.damage = nil
    end
    if not settings.enable_predator_roars then
        gripBursts.roar = nil
        pulses.roar = nil
    end
    if not settings.enable_dialogue_pulse or settings.dialogue_pulse == 0 then
        pulses.dialogue = nil
    end
    appliedLeft, appliedRight = nil, nil
    updateGripFeedback()
    updateTriggers()
end

syncVehiclePossession = function(pawn)
    local address = pawn and pawn:GetAddress()
    if departingVehicleAddress and address == departingVehicleAddress then
        return
    end
    departingVehicleAddress = nil
    if address ~= observedPawnAddress then
        observedPawnAddress = address
        if pawn then
            log("Local pawn " .. pawn:GetFName():ToString() .. ".")
        end
    end
    if pawn and pawn:IsA(vehicleClass) then
        if not sameObject(pawn, drivingVehicle) then
            enterVehicle(pawn, pawn.Pilot)
        end
    elseif bIsPiloting then
        exitVehicle()
    end
end

local function isLocalPilot(vehicle, pilot)
    local pawn = getLocalPlayer()
    return sameObject(pilot, pawn) or (sameObject(vehicle, pawn) and sameObject(pilot, vehicle.Pilot))
end

local function onPilotEntered(context, pilotActor)
    local vehicle, pilot = getObject(context), getObject(pilotActor)
    if vehicle and pilot and isLocalPilot(vehicle, pilot) then
        departingVehicleAddress = nil
        enterVehicle(vehicle, pilot)
    end
end

local function onPilotExited(context, pilotActor)
    local vehicle, pilot = getObject(context), getObject(pilotActor)
    if not vehicle then
        return
    end

    if sameObject(vehicle, drivingVehicle) then
        if not pilot or not drivingPilotAddress or pilot:GetAddress() == drivingPilotAddress then
            departingVehicleAddress = vehicle:GetAddress()
            exitVehicle()
        end
    elseif not bIsPiloting and pilot and isLocalPilot(vehicle, pilot) then
        -- The possession hook may have cleared driving before the Blueprint exit arrives.
        clearBothPending = true
        updateTriggers()
    end
end

local function onPossessedPawnChanged(context, oldPawn, newPawn)
    local controller = getObject(context)
    if not isLocalController(controller) then
        return
    end
    localController = controller

    -- Vehicle Blueprints can override the base pilot events without calling them.
    local pawn = getObject(newPawn)
    if pawn and pawn:IsA(vehicleClass) then
        departingVehicleAddress = nil
        local pilot = getObject(oldPawn)
        if not pilot or pilot:IsA(vehicleClass) then
            pilot = pawn.Pilot
        end
        enterVehicle(pawn, pilot)
    elseif bIsPiloting then
        exitVehicle()
    end
end

local pendingHooks = {
    ["/Script/UWEInventory.UWEToolbarComponent:OnToolChanged"] = onToolChanged,
    ["/Script/UWEInventory.UWEToolbarComponent:UnEquipEquippedTool"] = onUnequip,
    ["/Script/Subnautica2.SN2BuilderTool:BeginConstruction"] = onBuilderBegan,
    ["/Script/Subnautica2.SN2BuilderTool:BeginDeconstruction"] = onBuilderBegan,
    ["/Script/Subnautica2.SN2BuilderTool:EndConstruction"] = onBuilderEnded,
    ["/Script/Subnautica2.SN2BuilderTool:OnTargetDestroyed"] = onBuilderEnded,
    ["/Script/Subnautica2.SN2BuilderTool:OnGhostRemoved"] = onBuilderEnded,
    ["/Script/Subnautica2.SN2AbilityTask_WaitGhostConstruction:ConstructionFinished"] = onBuilderTaskFinished,
    ["/Script/Subnautica2.SN2AbilityTask_WaitGhostConstruction:WaitGhostConstruction"] = onBuilderTaskStarted,
    ["/Script/Subnautica2.SN2AbilityTask_ScanHoverActor:ScanHoverActor"] = onScanStart,
    ["/Script/Subnautica2.SN2AbilityTask_ScanHoverActor:StopTask"] = onScanStop,
    [vehicleClass .. ":OnPilotEntered_BP"] = onPilotEntered,
    [vehicleClass .. ":OnPilotExited_BP"] = onPilotExited,
    ["/Script/UWEPhysics.UWECollisionImpactComponent:OnHitCallback"] = onVehicleComponentHit,
    ["/Script/Engine.Actor:ReceiveHit"] = onActorHit,
    ["/Script/Subnautica2.SN2PlayerController:OnPossessedPawnChangedFunction"] = onPossessedPawnChanged,
    [abilityClass .. ":K2_EndAbility"] = onAbilityEnded,
    [abilityClass .. ":K2_CancelAbility"] = onAbilityEnded,
    [abilityClass .. ":BP_ApplyGameplayEffectToOwner"] = onFearRoarAbilityEffect,
    [abilityClass .. ":BP_ApplyGameplayEffectToTarget"] = function(context, _, effect)
        onFearRoarAbilityEffect(context, effect)
    end,
    [abilityClass .. ":K2_ApplyGameplayEffectSpecToOwner"] = onFearRoarAbilitySpec,
    [abilityClass .. ":K2_ApplyGameplayEffectSpecToTarget"] = onFearRoarAbilitySpec,
    ["/Script/UWEAbilitySystem.UWEGameplayAbility:UWEEndAbility"] = onAbilityEnded,
    ["/Script/UWEAbilitySystem.UWEGameplayAbility:UWECancelAbility"] = onAbilityEnded,
    ["/Script/UWEAbilitySystem.UWEGameplayAbility:HandleEndAbilityOnInputRelease"] = onAbilityEnded,
    ["/Script/UWEAbilitySystem.UWEAbilitySystemComponent:UWEApplyDamage"] = {function() end, onDamageApplied},
    ["/Script/Subnautica2.SN2Statics:PlayerPickupActor"] = onPickup,
    ["/Script/UWEInventory.UWEInventoryComponent:ItemPickedUpClientNotify"] = onPickupConfirmed,
    ["/Script/UWEInteract.UWEInteractComponent:Interact_Internal"] = onInteract,
    ["/Script/Subnautica2.SN2AbilityTask_WaitForHarvest:WaitForHarvest"] = onHarvest,
    ["/Script/FMODStudio.FMODAudioComponent:Play"] = onFmodPlay,
    ["/Script/FMODStudio.FMODBlueprintStatics:PlayEventAttached"] = onFmodAttached,
    ["/Script/FMODStudio.FMODBlueprintStatics:PlayEventAtLocation"] = onFmodAtLocation,
    ["/Script/FMODStudio.FMODBlueprintStatics:PlayEvent2D"] = onFmodVoice2D,
    ["/Script/UWEDialogue.UWEPDAVOPlaybackPlayerStateComponent:PlayAlert"] = onPdaAlert,
    ["/Script/Subnautica2.SN2DialogueEntryLineViewModel:PlaySound"] = onDialogueReplay,
    ["/Script/Engine.GameplayStatics:PlayWorldCameraShake"] = onRoarWorldShake,
    ["/Script/Engine.CameraShakeSourceComponent:StartCameraShake"] = onRoarSourceShake,
    ["/Script/UWEGameplayCues.UWEGameplayCueNotify_Burst:OnBurst"] = onPredatorCue,
    ["/Script/UWEGameplayCues.UWEGameplayCueNotify_Looping:OnLoopingStart"] = onPredatorCue,
    ["/Script/GameplayAbilities.GameplayCueNotify_Static:OnExecute"] = onPredatorCue,
    ["/Script/GameplayAbilities.GameplayCueNotify_Actor:OnActive"] = onPredatorCue,
    ["/Script/Subnautica2.SN2Trident:OnDealLeviathanBite"] = onTridentBite,
}

local function registerHooks()
    for path, callback in pairs(pendingHooks) do
        local callbacks = type(callback) == "table" and callback or {callback}
        local ok, result = pcall(RegisterHook, path, table.unpack(callbacks))
        if ok then
            pendingHooks[path] = nil
        else
            log("Could not hook " .. path .. ": " .. tostring(result))
        end
    end
end

ModRef.OnUnload = function()
    unloading = true
    effects.closeSettings()
    -- UE4SS can unload off-thread and discard this mod's queued callbacks.
    -- In that case the shared snapshot is restored on the new state's first game tick.
    if not IsInGameThread or IsInGameThread() then
        restoreMenuGameState()
    end
    if builderReleaseLoop then
        CancelDelayedAction(builderReleaseLoop)
    end
    stopVehiclePolling()
    stopGripFeedback()
    restoreGripScale()
    effects.clearBoth()
end

ExecuteInGameThread(function()
    restoreMenuAfterReload()
    registerHooks()
end)
RegisterCustomEvent("K2_ActivateAbility", onAbilityStarted)
RegisterCustomEvent("K2_ActivateAbilityFromEvent", onAbilityStarted)
RegisterCustomEvent("K2_OnEndAbility", onAbilityEnded)
RegisterCustomEvent("BPOnUnequipped", onBuilderUnequipped)
LoopInGameThreadWithDelay(50, sampleLocalPlayer)
if EngineTickAvailable then
    LoopInGameThreadAfterFrames(1, syncSettingsWindow)
else
    LoopInGameThreadWithDelay(25, syncSettingsWindow)
end
LoopInGameThreadWithDelay(400, function()
    ReloadConfig(effects.consumeApply(true))
end)
if RegisterConsoleCommandHandler then
    RegisterConsoleCommandHandler("DualSense.ReloadConfig", function()
        ExecuteInGameThread(function() ReloadConfig(true) end)
        return true
    end)
end
if RegisterLoadMapPreHook then
    RegisterLoadMapPreHook(function()
        worldLoading = true
        effects.closeSettings()
        restoreMenuGameState()
        gripBursts = {}
        stopGripFeedback()
        restoreGripScale()
        if bIsPiloting then
            exitVehicle()
        else
            clearBothPending = true
            updateTriggers()
        end
    end)
end
if RegisterLoadMapPostHook then
    RegisterLoadMapPostHook(function()
        restoreMenuGameState()
        stopGripFeedback()
        restoreGripScale()
        worldLoading = false
        localController = nil
        nextControllerLookup = 0
        observedPawnAddress = nil
        departingVehicleAddress = nil
        previousHealth = {}
        activeTest = nil
        roarCooldown = nil
        lastRoarLog = {}
        lastFearRoarStart = nil
        voiceCooldowns = {}
        dialogueCooldown = nil
        lastSubtitle = nil
        gripBursts = {}
        if bIsPiloting then
            exitVehicle()
        else
            activeAbilities = {}
            setEquippedTool(nil)
            scanAbilityAddress = nil
            pulses = {}
            updateTriggers()
        end
        registerHooks()
    end)
end

RegisterKeyBind(Key.F1, { ModifierKey.CONTROL }, function()
    if unloading or activeTest then
        return
    end

    local test = {}
    activeTest = test
    log("DSX R2 test started.")
    updateTriggers()
    ExecuteInGameThreadWithDelay(1000, function()
        if activeTest == test then
            activeTest = nil
            updateTriggers()
        end
    end)
end)

RegisterKeyBind(Key.F2, { ModifierKey.CONTROL }, function()
    if not unloading then
        effects.toggleSettings()
        ExecuteInGameThread(syncSettingsWindow)
    end
end)

log("Ctrl+F1 tests R2 resistance. Ctrl+F2 toggles the settings window.")
