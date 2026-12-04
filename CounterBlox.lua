--[[
    Cool Hub | BloxStrike (PlaceId: 114234929420007)
    UI: WindUI
    Safety architecture:
      - Zero calls to Shared.Raycast.cast / castThrough or InventoryController.getCurrentEquipped
        (those inspect debug.info/getfenv 1..10 and poison modules if executor globals exist on stack).
      - Zero mutations to weapon.Properties (Components.Weapon:shoot freezes client if modified).
      - Zero BasePart.Size hitbox modifications (avoids size > (3, 4.2, 3) checks).
      - Uses Drawing API overlay, direct Workspace:Raycast wallcheck, Bullet._performRaycast /
        getMovementSpreadForConfig hooks, CameraController recoil spring hooks, and Classes.Character
        SampleInput hooks aligned with MovementV2.
]]

if typeof(getgenv) == "function" then
    local prevUnload = getgenv().__CoolHubUnload
    if type(prevUnload) == "function" then
        pcall(prevUnload)
    end
end

--// Services
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")
local GuiService = game:GetService("GuiService")
local Lighting = game:GetService("Lighting")
local HttpService = game:GetService("HttpService")

local LocalPlayer = Players.LocalPlayer

--// Game Modules (verified safe to require without triggering getfenv checks)
local function safeRequire(inst)
    if not inst then
        return nil
    end
    local ok, mod = pcall(require, inst)
    if ok then
        return mod
    end
    return nil
end

local Controllers = ReplicatedStorage:WaitForChild("Controllers", 10)
local Components = ReplicatedStorage:WaitForChild("Components", 10)
local Common = Components and Components:FindFirstChild("Common")
local Shared = ReplicatedStorage:FindFirstChild("Shared")
local Classes = ReplicatedStorage:FindFirstChild("Classes")

local Participants = safeRequire(Common and Common:FindFirstChild("Participants"))
local CharacterResolver = safeRequire(Common and Common:FindFirstChild("CharacterResolver"))
local GetRayIgnore = safeRequire(Common and Common:FindFirstChild("GetRayIgnore"))
local HordeProtocol = safeRequire(Common and Common:FindFirstChild("HordeProtocol"))
local IsSurvivalMode = safeRequire(Common and Common:FindFirstChild("IsSurvivalMode"))
local GetWeaponProperties = safeRequire(Common and Common:FindFirstChild("GetWeaponProperties"))
local FlashEffect = safeRequire(Common and Common:FindFirstChild("VFXLibary") and Common.VFXLibary:FindFirstChild("FlashEffect"))
local CreateVoxelSmoke = safeRequire(Common and Common:FindFirstChild("VFXLibary") and Common.VFXLibary:FindFirstChild("CreateVoxelSmoke"))

local CameraController = safeRequire(Controllers and Controllers:FindFirstChild("CameraController"))
local CharacterController = safeRequire(Controllers and Controllers:FindFirstChild("CharacterController"))
local InventoryController = safeRequire(Controllers and Controllers:FindFirstChild("InventoryController"))
local DataController = safeRequire(Controllers and Controllers:FindFirstChild("DataController"))
local Database = ReplicatedStorage:FindFirstChild("Database")
local GameState = safeRequire(Database and Database:FindFirstChild("Components") and Database.Components:FindFirstChild("GameState"))
local StockLib = safeRequire(Database and Database:FindFirstChild("Components") and Database.Components:FindFirstChild("Libraries") and Database.Components.Libraries:FindFirstChild("Stock"))
local GameRemotes = safeRequire(Database and Database:FindFirstChild("Security") and Database.Security:FindFirstChild("Remotes"))
local InterfaceFolder = ReplicatedStorage:FindFirstChild("Interface")
local RadarMod = safeRequire(
    InterfaceFolder
    and InterfaceFolder:FindFirstChild("Screens")
    and InterfaceFolder.Screens:FindFirstChild("Gameplay")
    and InterfaceFolder.Screens.Gameplay:FindFirstChild("Middle")
    and InterfaceFolder.Screens.Gameplay.Middle:FindFirstChild("Radar")
)

local MovementV2 = ReplicatedStorage:FindFirstChild("MovementV2")
local MV2Buttons = safeRequire(MovementV2 and MovementV2:FindFirstChild("Buttons"))

local RaycastMod = safeRequire(Shared and Shared:FindFirstChild("Raycast"))
local CharacterClass = safeRequire(Classes and Classes:FindFirstChild("Character"))
local SoundClass = safeRequire(Classes and Classes:FindFirstChild("Sound"))
local WeaponComponentMod = Classes and Classes:FindFirstChild("WeaponComponent")
local ViewmodelClass = safeRequire(WeaponComponentMod and WeaponComponentMod:FindFirstChild("Classes") and WeaponComponentMod.Classes:FindFirstChild("Viewmodel"))
local WeaponMod = Components and Components:FindFirstChild("Weapon")
local BulletClass = safeRequire(WeaponMod and WeaponMod:FindFirstChild("Classes") and WeaponMod.Classes:FindFirstChild("Bullet"))

--// State & Configuration
local State = {
    Unloaded = false,
    HooksActive = true,
    MenuOpen = true,

    -- ESP
    ESPEnabled = false,
    ESPTeamCheck = true,
    ESPShowTeammates = false,
    ESPShowPVS = false,
    ESPSoundEnabled = true,
    ESPSoundTeamCheck = true,
    ESPSoundDuration = 1.6,
    ESPFOWSpawn = false,
    ESPZombies = false,
    ESPBox = true,
    ESPBoxStyle = "Corner", -- "Corner" | "Full"
    ESPName = true,
    ESPHealth = true,
    ESPDistance = true,
    ESPWeapon = true,
    ESPHeadDot = false,
    ESPTracers = false,
    ESPTracerOrigin = "Bottom", -- "Bottom" | "Center" | "Top"
    ESPSkeleton = false,
    ESPOffscreenArrows = false,
    ESPArrowRadius = 190,
    ESPArrowSize = 14,
    RadarReveal = false,
    ESPWallbangInfo = false,
    ESPMaxDistance = 750,
    ESPEnemyColor = Color3.fromRGB(255, 75, 75),
    ESPVisibleColor = Color3.fromRGB(115, 255, 115),
    ESPWallbangColor = Color3.fromRGB(255, 200, 60),
    ESPSoundColor = Color3.fromRGB(255, 210, 85),
    ESPTeammateColor = Color3.fromRGB(85, 175, 255),
    ESPZombieColor = Color3.fromRGB(255, 170, 50),
    ESPVisibleOverride = false,

    -- Aimbot
    AimbotEnabled = false,
    AimbotMethod = "Camera CFrame", -- "Camera CFrame" | "Mouse (mousemoverel)"
    AimbotKeyMode = "Hold Right Click", -- "Hold Right Click" | "Hold Left Click" | "Custom Key" | "Always On"
    AimbotKey = Enum.KeyCode.E,
    AimbotTargetPart = "Head", -- "Head" | "UpperTorso" | "HumanoidRootPart" | "Closest"
    AimbotTeamCheck = true,
    AimbotVisibleCheck = true,
    AimbotMultiPoint = true,
    AimbotBodyFallback = true,
    AimbotWallbang = false,
    AimbotWallbangMode = "Any Damage", -- "Any Damage" | "Lethal Only"
    AimbotTargetZombies = false,
    AimbotFOV = 160,
    AimbotShowFOV = true,
    AimbotFOVColor = Color3.fromRGB(255, 255, 255),
    AimbotSmoothness = 6,
    AimbotPrediction = false,
    AimbotPredictionScale = 0.06,

    -- Silent Aim
    SilentAimEnabled = false,
    SilentAimTargetPart = "Head",
    SilentAimTeamCheck = true,
    SilentAimVisibleCheck = true,
    SilentAimMultiPoint = true,
    SilentAimBodyFallback = true,
    SilentAimWallbang = false,
    SilentAimWallbangMode = "Any Damage", -- "Any Damage" | "Lethal Only"
    SilentAimTargetZombies = false,
    SilentAimFOV = 140,
    SilentAimShowFOV = false,
    SilentAimFOVColor = Color3.fromRGB(255, 110, 220),
    SilentAimHitchance = 100,

    -- Weapon Mods
    NoRecoil = false,
    NoSpread = false,
    NoJumpSpread = false,
    NoMoveSpread = false,
    NoFlash = false,
    NoSmoke = false,
    TriggerbotEnabled = false,
    TriggerWithSilent = false,
    TriggerbotKeyMode = "Always On", -- "Always On" | "Hold Key" | "Toggle Key" | "Hold Right Click"
    TriggerbotKey = Enum.KeyCode.X,
    TriggerbotDelayMs = 35,
    TriggerbotTeamCheck = true,
    TriggerbotWallbang = false,
    TriggerbotWallbangMode = "Lethal Only", -- "Any Damage" | "Lethal Only"
    TriggerbotZombies = false,

    -- Movement
    BhopEnabled = false,
    AutoStrafeEnabled = false,
    FastStopEnabled = false,
    EdgeJumpEnabled = false,
    AutoSprintEnabled = false,
    CrouchJumpAssist = false,

    -- Visuals
    FOVEnabled = false,
    CustomFOV = 90,
    KeepScopeFOV = true,
    ThirdPersonEnabled = false,
    ThirdPersonDistance = 8,
    ThirdPersonKey = Enum.KeyCode.V,

    SkyColorEnabled = false,
    SkyColor = Color3.fromRGB(115, 175, 255),
    AmbientEnabled = false,
    AmbientColor = Color3.fromRGB(165, 145, 235),
    FogEnabled = false,
    FogColor = Color3.fromRGB(185, 200, 225),
    FogEnd = 450,
    NoFog = false,
    TimeEnabled = false,
    ClockTime = 14,
    Fullbright = false,
    TintEnabled = false,
    TintColor = Color3.fromRGB(255, 235, 235),
    Saturation = 0,

    EnemyMatEnabled = false,
    EnemyMaterial = "ForceField",
    EnemyColor = Color3.fromRGB(255, 80, 80),
    EnemyChamsEnabled = false,
    EnemyChamsWall = true,
    EnemyChamsFill = Color3.fromRGB(255, 65, 65),
    EnemyChamsOutline = Color3.fromRGB(255, 255, 255),
    EnemyChamsTransp = 0.45,

    TeamMatEnabled = false,
    TeamMaterial = "ForceField",
    TeamColor = Color3.fromRGB(85, 175, 255),
    TeamChamsEnabled = false,
    TeamChamsWall = false,
    TeamChamsFill = Color3.fromRGB(70, 165, 255),
    TeamChamsOutline = Color3.fromRGB(255, 255, 255),
    TeamChamsTransp = 0.5,

    LocalMatEnabled = false,
    LocalMaterial = "ForceField",
    LocalColor = Color3.fromRGB(170, 120, 255),
    LocalChamsEnabled = false,
    LocalChamsFill = Color3.fromRGB(170, 120, 255),
    LocalChamsOutline = Color3.fromRGB(255, 255, 255),
    LocalChamsTransp = 0.45,

    ViewmodelMatEnabled = false,
    ViewmodelMaterial = "ForceField",
    ViewmodelColor = Color3.fromRGB(130, 190, 255),
    ViewmodelTransp = 0,

    -- Skin Changer (Client-Side)
    SkinChangerEnabled = false,
    SkinOwnWeaponsOnly = true,
    SkinStatTrack = true,
    SkinFloat = 0.001,
    SelectedSkinWeapon = "AK-47",
    SelectedSkinName = "Stock",
    SelectedKnife = "Default",
    SelectedKnifeSkin = "Vanilla",
    SelectedGlove = "Default",
    SelectedGloveSkin = "Taped",
    SkinOverrides = {},

    -- Menu UI
    MenuCursorEnabled = true,
}

local Runtime = {
    Connections = {},
    HookOriginals = {},
    ESPPools = {},
    ArrowPool = {},
    SoundEvents = {},
    SoundDrawPool = {},
    FOWSpawnDrawPool = {},
    FOVCircleAim = nil,
    FOVCircleSilent = nil,
    WatermarkText = nil,
    LastAirYawByChar = setmetatable({}, { __mode = "k" }),
    AirStrafeFlip = 1,
    LastTriggerShot = 0,
    TriggerHoverSince = 0,
    TriggerToggled = false,
    Window = nil,
    ScreenGui = nil,
    LastSyncedMenuOpen = nil,
    SavedMouseBehavior = nil,
    SavedMouseIconEnabled = nil,
    ModalCaptureButton = nil,
    InjectedSkinsCount = 0,
    LastPickupAt = 0,
    ThirdPersonRayParams = nil,
    VisualOrigLighting = nil,
    VisualOrigSky = nil,
    VisualOrigAtmos = nil,
    VisualOrigCC = nil,
    VisualLastSky = nil,
    VisualLastAtmos = nil,
    VisualLastCC = nil,
    VisualCreatedAtmos = nil,
    VisualCreatedCC = nil,
    VisualBackupFolder = nil,
    VisualPartBackups = {},
    VisualSABackups = {},
    VisualHighlights = {},
    VisualAppliedModels = {},
    LastVisualScanAt = 0,
    NeedRestoreFirstPerson = false,
    LastThirdPersonActive = false,
    HiddenViewmodelParts = {},
    CursorOuterRing = nil,
    CursorInnerRing = nil,
    CursorCenterOutline = nil,
    CursorCenterDot = nil,
    UIControls = {},
    AimKeybind = nil,
    TriggerKeybind = nil,
    ThirdPersonKeybind = nil,
    MenuKeybind = nil,
    ConfigName = "default",
    SelectedConfig = "default",
    LastMenuKeyStr = "RightShift",
}

--// Utility Helpers
local function addConnection(conn)
    table.insert(Runtime.Connections, conn)
    return conn
end

local function isFiniteNumber(n)
    return type(n) == "number" and n == n and math.abs(n) < math.huge
end

local function isFiniteVector3(v)
    return typeof(v) == "Vector3"
        and isFiniteNumber(v.X)
        and isFiniteNumber(v.Y)
        and isFiniteNumber(v.Z)
end

local function fireDataControllerListeners(key, value)
    if not DataController or type(DataController.CreateListener) ~= "function" then
        return 0
    end
    if type(debug) ~= "table" or type(debug.getupvalue) ~= "function" then
        return 0
    end
    local ok, listenerMap = pcall(debug.getupvalue, DataController.CreateListener, 2)
    if not ok or type(listenerMap) ~= "table" then
        return 0
    end
    local playerMap = listenerMap[LocalPlayer]
    if type(playerMap) ~= "table" then
        return 0
    end
    local keyListeners = playerMap[key]
    if type(keyListeners) ~= "table" then
        return 0
    end
    local fired = 0
    for _, cb in pairs(keyListeners) do
        if type(cb) == "function" then
            fired += 1
            task.defer(function()
                pcall(cb, value)
            end)
        end
    end
    return fired
end

local function isLocalPlayerOwnerRef(owner)
    if owner == nil then
        return nil
    end
    if typeof(owner) == "Instance" then
        return owner == LocalPlayer
    end
    if type(owner) == "number" then
        return LocalPlayer ~= nil and owner == LocalPlayer.UserId
    end
    if type(owner) == "string" then
        if owner == "" then
            return nil
        end
        return LocalPlayer ~= nil and (owner == LocalPlayer.Name or owner == tostring(LocalPlayer.UserId))
    end
    return false
end

local function isOwnWeaponSpawn(itemData)
    if not State.SkinOwnWeaponsOnly then
        return true
    end
    if type(itemData) ~= "table" then
        return false
    end

    local ownerCheck = isLocalPlayerOwnerRef(itemData.OriginalOwner)
    if ownerCheck ~= nil then
        return ownerCheck
    end

    if (os.clock() - (Runtime.LastPickupAt or 0)) <= 1.5 then
        return false
    end

    local itemId = itemData._id
    local skinName = itemData.skin
    if type(itemId) == "string"
        and itemId ~= ""
        and itemId ~= "Stock"
        and itemId ~= "Default"
        and string.sub(itemId, 1, 8) ~= "CoolHub_"
        and type(skinName) == "string"
        and skinName ~= ""
        and skinName ~= "Stock"
        and skinName ~= "Vanilla"
        and skinName ~= "Default"
        and DataController
        and type(DataController.Get) == "function"
    then
        local okInv, inv = pcall(DataController.Get, LocalPlayer, "Inventory")
        if okInv and type(inv) == "table" and next(inv) ~= nil then
            for _, entry in pairs(inv) do
                if type(entry) == "table"
                    and type(entry._id) == "string"
                    and string.sub(entry._id, 1, 8) ~= "CoolHub_"
                    and entry._id == itemId
                then
                    return true
                end
            end
            return false
        end
    end

    return true
end

local function isDeathmatch()
    return Workspace:GetAttribute("Gamemode") == "Deathmatch"
end

local function isEnemyParticipant(participant)
    if not participant or participant == LocalPlayer then
        return false
    end
    if isDeathmatch() then
        return true
    end
    local myTeam = LocalPlayer and LocalPlayer:GetAttribute("Team")
    local targetTeam = participant:GetAttribute("Team")
    if myTeam ~= nil and targetTeam ~= nil then
        return myTeam ~= targetTeam
    end
    return true
end

local function getLocalCharacterModel()
    if CharacterResolver and CharacterResolver.getLocalCharacter then
        local ok, res = pcall(CharacterResolver.getLocalCharacter)
        if ok and res then
            return res
        end
    end
    if LocalPlayer and LocalPlayer.Character then
        return LocalPlayer.Character
    end
    local chars = Workspace:FindFirstChild("Characters")
    if chars and LocalPlayer then
        return chars:FindFirstChild(LocalPlayer.Name)
    end
    return nil
end

local function getCharacterPart(model, partName)
    if not model then
        return nil
    end
    local part = model:FindFirstChild(partName)
    if part and part:IsA("BasePart") then
        return part
    end
    return nil
end

local function getRootPart(model)
    if not model then
        return nil
    end
    return getCharacterPart(model, "HumanoidRootPart")
        or model.PrimaryPart
        or getCharacterPart(model, "UpperTorso")
        or getCharacterPart(model, "Torso")
end

local function isModelAlive(model)
    if not model or not model.Parent then
        return false
    end
    if model:GetAttribute("Dead") == true then
        return false
    end
    local hp = model:GetAttribute("Health")
    if type(hp) == "number" and hp <= 0 then
        return false
    end
    return true
end

local function isModelActiveInWorld(model)
    if not model or not model:IsA("Model") or not model.Parent then
        return false
    end
    local pvs = ReplicatedStorage:FindFirstChild("_PVS_CulledCharacters")
    if pvs and (model.Parent == pvs or model:IsDescendantOf(pvs)) then
        return false
    end
    if not model:IsDescendantOf(Workspace) then
        return false
    end
    local chars = Workspace:FindFirstChild("Characters")
    if chars and not model:IsDescendantOf(chars) then
        return false
    end
    if model:GetAttribute("ClientCharacterPresentationVisible") == false then
        return false
    end
    return isModelAlive(model)
end

local function getModelHealth(model, participant)
    local hp = model and model:GetAttribute("Health")
    local maxHp = model and model:GetAttribute("MaxHealth")
    if type(hp) ~= "number" and participant then
        hp = participant:GetAttribute("Health")
    end
    if type(maxHp) ~= "number" and participant then
        maxHp = participant:GetAttribute("MaxHealth")
    end
    if type(hp) ~= "number" then
        hp = 100
    end
    if type(maxHp) ~= "number" or maxHp <= 0 then
        maxHp = 100
    end
    return math.clamp(hp, 0, maxHp), maxHp
end

local function getEquippedWeaponLabel(model, participant)
    local attrs = { "EquippedWeapon", "CurrentWeapon", "WeaponName", "Weapon" }
    for _, attr in ipairs(attrs) do
        local v = (model and model:GetAttribute(attr)) or (participant and participant:GetAttribute(attr))
        if type(v) == "string" and v ~= "" then
            return v
        end
    end
    if model then
        for _, child in ipairs(model:GetChildren()) do
            if child:IsA("Tool") or child:GetAttribute("WeaponType") ~= nil then
                return child.Name
            end
        end
    end
    return nil
end

local function resolveParticipantCharacter(participant)
    if not participant then
        return nil, false
    end
    local char = nil
    if Participants and Participants.Character then
        local ok, res = pcall(Participants.Character, participant)
        if ok and res then
            char = res
        end
    end
    if not char and participant:IsA("Player") then
        char = participant.Character
    end
    if not char then
        local chars = Workspace:FindFirstChild("Characters")
        if chars then
            local pname = Participants and Participants.Name and Participants.Name(participant) or participant.Name
            char = chars:FindFirstChild(pname)
            if not char and participant:GetAttribute("CombatantId") ~= nil then
                local cid = participant:GetAttribute("CombatantId")
                for _, c in ipairs(chars:GetChildren()) do
                    if c:IsA("Model") and c:GetAttribute("CombatantId") == cid then
                        char = c
                        break
                    end
                end
            end
        end
    end
    if isModelActiveInWorld(char) then
        return char, false
    end
    if State.ESPShowPVS then
        local pvs = ReplicatedStorage:FindFirstChild("_PVS_CulledCharacters")
        if pvs then
            local pname = Participants and Participants.Name and Participants.Name(participant) or participant.Name
            local culled = pvs:FindFirstChild(pname)
            if not culled and participant:GetAttribute("CombatantId") ~= nil then
                local cid = participant:GetAttribute("CombatantId")
                for _, c in ipairs(pvs:GetChildren()) do
                    if c:IsA("Model") and c:GetAttribute("CombatantId") == cid then
                        culled = c
                        break
                    end
                end
            end
            if culled then
                return culled, true
            end
        end
    end
    return nil, false
end

--// Safe Wallcheck (direct Workspace:Raycast replicating GetRayIgnore + Shared.Raycast part filtering)
local function buildRayIgnoreList(extraModel)
    local ignore = {}
    if GetRayIgnore then
        local ok, list = pcall(GetRayIgnore)
        if ok and type(list) == "table" then
            ignore = list
        end
    end
    if #ignore == 0 then
        local cam = Workspace.CurrentCamera
        if cam then
            table.insert(ignore, cam)
        end
        local debris = Workspace:FindFirstChild("Debris")
        if debris then
            table.insert(ignore, debris)
        end
        local map = Workspace:FindFirstChild("Map")
        if map then
            for _, folderName in ipairs({ "Cameras", "Barriers", "Ambience" }) do
                local f = map:FindFirstChild(folderName)
                if f then
                    table.insert(ignore, f)
                end
            end
            local zones = map:FindFirstChild("Zones")
            if zones then
                for _, zName in ipairs({ "Spawns", "Sites" }) do
                    local z = zones:FindFirstChild(zName)
                    if z then
                        table.insert(ignore, z)
                    end
                end
            end
        end
        local lc = getLocalCharacterModel()
        if lc then
            table.insert(ignore, lc)
        end
    end
    local shells = Workspace:FindFirstChild("HordeShells")
    if shells and extraModel and not extraModel:IsDescendantOf(shells) then
        table.insert(ignore, shells)
    end
    return ignore
end

local function isPartTransparentOrAccessory(part)
    if not part then
        return true
    end
    if part:FindFirstAncestorWhichIsA("Accessory") ~= nil then
        return true
    end
    if part:HasTag("CharacterAccessory") then
        return true
    end
    if part.Name == "CollisionCapsule" or part.Name == "HumanoidRootPart" then
        return true
    end
    return false
end

local function isPositionVisible(origin, targetPos, targetModel)
    if not (isFiniteVector3(origin) and isFiniteVector3(targetPos)) then
        return false
    end
    local delta = targetPos - origin
    local dist = delta.Magnitude
    if dist < 0.05 then
        return true
    end

    local filter = buildRayIgnoreList(targetModel)
    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    params.IgnoreWater = true
    params.CollisionGroup = "Bullet"
    params.FilterDescendantsInstances = filter

    local curOrigin = origin
    local dir = delta.Unit
    local remaining = dist

    for _ = 1, 8 do
        if remaining <= 0.05 then
            return true
        end
        local result = Workspace:Raycast(curOrigin, dir * remaining, params)
        if not result then
            return true
        end
        local hitPart = result.Instance
        if targetModel and hitPart:IsDescendantOf(targetModel) then
            return true
        end
        if isPartTransparentOrAccessory(hitPart) or not hitPart.CanCollide and hitPart.Transparency >= 0.9 then
            table.insert(filter, hitPart)
            params.FilterDescendantsInstances = filter
            local step = (result.Position - curOrigin).Magnitude + 0.02
            remaining = remaining - step
            curOrigin = result.Position + dir * 0.02
        else
            return false
        end
    end
    return false
end

--// Wallbang & Weapon Property Helpers
local function getCurrentWeaponWallbangInfo()
    local eq = nil
    if InventoryController and type(InventoryController.peekCurrentEquippedForMovement) == "function" then
        local ok, res = pcall(InventoryController.peekCurrentEquippedForMovement)
        if ok then
            eq = res
        end
    end
    local props = eq and eq.Properties
    if not props and eq and type(eq.Name) == "string" and GetWeaponProperties then
        local ok, p = pcall(GetWeaponProperties, eq.Name)
        if ok then
            props = p
        end
    end
    if type(props) ~= "table" then
        return nil
    end
    return {
        Penetration = tonumber(props.Penetration) or 0,
        Range = tonumber(props.Range) or 1200,
        WallbangMultiplier = tonumber(props.WallbangMultiplier) or 0.75,
        RangeModifier = tonumber(props.RangeModifier) or 0.98,
        ArmorPenetration = tonumber(props.ArmorPenetration) or 0.75,
        DamagePerPart = type(props.DamagePerPart) == "table" and props.DamagePerPart or nil,
    }
end

local function partToDamageGroup(partName)
    if partName == "Head" then
        return "Head"
    elseif partName == "UpperTorso" or partName == "LowerTorso" or partName == "Torso" or partName == "HumanoidRootPart" then
        return "Torso"
    elseif partName and (string.find(partName, "Leg", 1, true) or string.find(partName, "Foot", 1, true)) then
        return "Legs"
    end
    return "Arms"
end

local function estimateHitDamage(weaponInfo, partName, dist, wallCount, targetModel, targetParticipant)
    local dmgTable = weaponInfo and weaponInfo.DamagePerPart
    local group = partToDamageGroup(partName)
    local baseDmg = (dmgTable and (dmgTable[group] or dmgTable.Torso)) or (group == "Head" and 100 or 35)
    local rangeFalloff = (weaponInfo and weaponInfo.RangeModifier or 0.98) ^ (dist / 100)
    local wbScale = (wallCount > 0) and ((weaponInfo and weaponInfo.WallbangMultiplier or 0.75) ^ wallCount) or 1
    local est = baseDmg * rangeFalloff * wbScale
    local armor = (targetModel and targetModel:GetAttribute("Armor")) or (targetParticipant and targetParticipant:GetAttribute("Armor"))
    if type(armor) == "number" and armor > 0 and (group == "Head" or group == "Torso") then
        local hasHelmet = (targetModel and targetModel:GetAttribute("Helmet")) or (targetParticipant and targetParticipant:GetAttribute("Helmet"))
        if group ~= "Head" or hasHelmet ~= false then
            est = est * math.clamp(weaponInfo and weaponInfo.ArmorPenetration or 0.75, 0.35, 1)
        end
    end
    return est
end

-- Returns: canHit (boolean), isWallbang (boolean), estDamage (number), isLethal (boolean)
local function evaluateShotToPart(origin, targetPos, targetModel, partName, targetParticipant, allowWallbang, wallbangMode)
    if not (isFiniteVector3(origin) and isFiniteVector3(targetPos) and targetModel) then
        return false, false, 0, false
    end
    if isPositionVisible(origin, targetPos, targetModel) then
        local dist = (targetPos - origin).Magnitude
        local wInfo = getCurrentWeaponWallbangInfo()
        local dmg = estimateHitDamage(wInfo, partName, dist, 0, targetModel, targetParticipant)
        local hp = select(1, getModelHealth(targetModel, targetParticipant))
        return true, false, dmg, dmg >= hp
    end
    if not allowWallbang or not RaycastMod or type(RaycastMod.castThroughDistance) ~= "function" then
        return false, false, 0, false
    end

    local wInfo = getCurrentWeaponWallbangInfo()
    local pen = wInfo and wInfo.Penetration or 0
    local maxRange = wInfo and wInfo.Range or 1200
    local delta = targetPos - origin
    local dist = delta.Magnitude
    if pen <= 0 or dist < 0.1 or dist > maxRange then
        return false, false, 0, false
    end

    local ignore = buildRayIgnoreList(nil)
    local rawHits = RaycastMod.castThroughDistance(origin, delta.Unit * math.min(dist + 2, maxRange), pen, ignore)
    if type(rawHits) ~= "table" or #rawHits == 0 then
        return false, false, 0, false
    end

    local wallCount = 0
    local lastWall = nil
    local reachedTarget = false
    local hitPartName = partName

    for _, h in ipairs(rawHits) do
        local inst = h.instance
        if inst then
            if inst:IsDescendantOf(targetModel) then
                reachedTarget = true
                hitPartName = inst.Name
                break
            elseif inst ~= lastWall and not isPartTransparentOrAccessory(inst) then
                lastWall = inst
                wallCount = wallCount + 1
            end
        end
    end

    if not reachedTarget then
        return false, false, 0, false
    end

    local estDmg = estimateHitDamage(wInfo, hitPartName, dist, math.max(1, wallCount), targetModel, targetParticipant)
    local hp = select(1, getModelHealth(targetModel, targetParticipant))
    local isLethal = estDmg >= hp
    if wallbangMode == "Lethal Only" and not isLethal then
        return false, true, estDmg, false
    end
    return estDmg >= 1, true, estDmg, isLethal
end

--// No Smoke Helper
local function clearActiveSmokes()
    if CreateVoxelSmoke and type(CreateVoxelSmoke.DestroyAll) == "function" then
        task.spawn(pcall, CreateVoxelSmoke.DestroyAll)
    end
    local debris = Workspace:FindFirstChild("Debris")
    if debris then
        for _, child in ipairs(debris:GetChildren()) do
            if string.sub(child.Name, 1, 11) == "VoxelSmoke_" then
                pcall(function()
                    for _, desc in ipairs(child:GetDescendants()) do
                        if desc:IsA("ParticleEmitter") then
                            desc.Enabled = false
                            desc:Clear()
                        end
                    end
                    child:Destroy()
                end)
            end
        end
    end
end

--// Collect Target Candidates (Players, Bots, Zombies)
local function collectTargets(includeTeammates, includeZombies, allowPVS)
    local out = {}
    local cam = Workspace.CurrentCamera
    local camPos = cam and cam.CFrame.Position

    local allParticipants = {}
    if Participants and Participants.GetAll then
        local ok, list = pcall(Participants.GetAll)
        if ok and type(list) == "table" then
            allParticipants = list
        end
    else
        allParticipants = Players:GetPlayers()
    end

    for _, p in ipairs(allParticipants) do
        if p ~= LocalPlayer then
            local alive = p:GetAttribute("Dead") ~= true
            if alive and Participants and Participants.IsAlive then
                local ok, res = pcall(Participants.IsAlive, p)
                if ok then
                    alive = res
                end
            end
            if alive then
                local enemy = isEnemyParticipant(p)
                if enemy or includeTeammates then
                    local model, isPVS = resolveParticipantCharacter(p)
                    if model and ((not isPVS and isModelActiveInWorld(model)) or (allowPVS and isPVS and isModelAlive(model))) then
                        local root = getRootPart(model)
                        if root and isFiniteVector3(root.Position) then
                            local dist = camPos and (root.Position - camPos).Magnitude or 0
                            local name = (Participants and Participants.DisplayName and Participants.DisplayName(p)) or p.Name
                            local isBot = (Participants and Participants.IsBot and Participants.IsBot(p)) or not p:IsA("Player")
                            table.insert(out, {
                                Kind = isBot and "Bot" or "Player",
                                Participant = p,
                                Model = model,
                                Root = root,
                                Head = getCharacterPart(model, "Head"),
                                Name = name,
                                IsEnemy = enemy,
                                IsBot = isBot,
                                IsPVS = isPVS,
                                Distance = dist,
                            })
                        end
                    end
                end
            end
        end
    end

    if includeZombies then
        local zombieFolder = Workspace:FindFirstChild(HordeProtocol and HordeProtocol.SHELL_FOLDER or "HordeShells")
        local hitboxFolder = Workspace:FindFirstChild(HordeProtocol and HordeProtocol.HITBOX_FOLDER or "Horde")
        local seenNames = {}

        local function pushZombiesFrom(folder)
            if not folder then
                return
            end
            for _, z in ipairs(folder:GetChildren()) do
                if z:IsA("Model") and not seenNames[z.Name] and isModelAlive(z) then
                    local root = getRootPart(z)
                    if root and isFiniteVector3(root.Position) then
                        seenNames[z.Name] = true
                        local dist = camPos and (root.Position - camPos).Magnitude or 0
                        table.insert(out, {
                            Kind = "Zombie",
                            Participant = nil,
                            Model = z,
                            Root = root,
                            Head = getCharacterPart(z, "Head"),
                            Name = "Zombie",
                            IsEnemy = true,
                            IsBot = false,
                            IsPVS = false,
                            Distance = dist,
                        })
                    end
                end
            end
        end

        pushZombiesFrom(hitboxFolder)
        pushZombiesFrom(zombieFolder)
    end

    return out
end

local TARGET_PART_FALLBACKS = {
    Head = { "Head", "UpperTorso", "Torso", "LowerTorso", "RightUpperArm", "LeftUpperArm", "RightLowerArm", "LeftLowerArm", "RightUpperLeg", "LeftUpperLeg", "HumanoidRootPart" },
    UpperTorso = { "UpperTorso", "Torso", "Head", "LowerTorso", "RightUpperArm", "LeftUpperArm", "HumanoidRootPart", "RightUpperLeg", "LeftUpperLeg" },
    HumanoidRootPart = { "HumanoidRootPart", "UpperTorso", "Torso", "Head", "LowerTorso", "RightUpperArm", "LeftUpperArm" },
}
local CLOSEST_PART_NAMES = {
    "Head", "UpperTorso", "Torso", "LowerTorso",
    "RightUpperArm", "LeftUpperArm", "RightLowerArm", "LeftLowerArm",
    "RightUpperLeg", "LeftUpperLeg", "RightLowerLeg", "LeftLowerLeg",
    "HumanoidRootPart",
}

local function getOrderedTargetParts(model, mode, bodyFallback, cam, vpCenter)
    local out = {}
    if not model then
        return out
    end
    if mode == "Closest" then
        local ranked = {}
        for _, name in ipairs(CLOSEST_PART_NAMES) do
            local part = getCharacterPart(model, name)
            if part and isFiniteVector3(part.Position) then
                local dist2d = math.huge
                if cam and vpCenter then
                    local sp, onScreen = cam:WorldToViewportPoint(part.Position)
                    if onScreen and sp.Z > 0.1 then
                        dist2d = (Vector2.new(sp.X, sp.Y) - vpCenter).Magnitude
                    end
                end
                table.insert(ranked, { Part = part, Dist = dist2d })
            end
        end
        table.sort(ranked, function(a, b)
            return a.Dist < b.Dist
        end)
        for i, item in ipairs(ranked) do
            table.insert(out, item.Part)
            if bodyFallback == false and i >= 1 then
                break
            end
        end
        if #out == 0 then
            local root = getRootPart(model)
            if root then
                table.insert(out, root)
            end
        end
        return out
    end

    local order = TARGET_PART_FALLBACKS[mode] or TARGET_PART_FALLBACKS.Head
    for _, name in ipairs(order) do
        local p = getCharacterPart(model, name)
        if p and isFiniteVector3(p.Position) then
            table.insert(out, p)
            if bodyFallback == false then
                return out
            end
        end
    end
    if #out == 0 then
        local root = getRootPart(model)
        if root then
            table.insert(out, root)
        end
    end
    return out
end

-- Generates center + OBB-safe edge/peek sample positions strictly inside part hitbox bounds
local function buildPartSamplePositions(part, includeEdges)
    local center = part.Position
    local points = { center }
    if not includeEdges then
        return points
    end
    local sz = part.Size
    if not isFiniteVector3(sz) or sz.Magnitude < 0.1 then
        return points
    end
    local cf = part.CFrame
    local hx = sz.X * 0.40
    local hy = sz.Y * 0.40
    local hz = sz.Z * 0.40
    local offsets = {
        Vector3.new(0, hy, 0),
        Vector3.new(hx, 0, 0),
        Vector3.new(-hx, 0, 0),
        Vector3.new(0, 0, hz),
        Vector3.new(0, 0, -hz),
        Vector3.new(hx * 0.78, hy * 0.78, 0),
        Vector3.new(-hx * 0.78, hy * 0.78, 0),
        Vector3.new(0, hy * 0.78, hz * 0.78),
        Vector3.new(0, hy * 0.78, -hz * 0.78),
        Vector3.new(0, -hy * 0.80, 0),
    }
    for _, off in ipairs(offsets) do
        table.insert(points, cf:PointToWorldSpace(off))
    end
    return points
end

local function findBestTarget(opts)
    local cam = Workspace.CurrentCamera
    if not cam then
        return nil, nil, nil
    end

    local vpCenter = cam.ViewportSize * 0.5
    local origin = cam.CFrame.Position
    local maxFov = opts.FOV or 150
    local multiPoint = opts.MultiPoint ~= false
    local bodyFallback = opts.BodyFallback ~= false
    local targets = collectTargets(not opts.TeamCheck, opts.TargetZombies, false)

    local bestEntry, bestPart, bestPos, bestFovDist = nil, nil, nil, maxFov

    for _, t in ipairs(targets) do
        local root = t.Root or t.Head
        if root and isFiniteVector3(root.Position) then
            local rsp, ron = cam:WorldToViewportPoint(root.Position)
            local coarseDist = (ron and rsp.Z > 0.1) and (Vector2.new(rsp.X, rsp.Y) - vpCenter).Magnitude or math.huge
            if coarseDist <= maxFov + 280 or rsp.Z <= 0.1 then
                local parts = getOrderedTargetParts(t.Model, opts.TargetPart, bodyFallback, cam, vpCenter)
                local foundPart, foundPos, foundFovDist = nil, nil, math.huge

                if not opts.VisibleCheck and not opts.Wallbang then
                    local p = parts[1]
                    if p then
                        local sp, onScreen = cam:WorldToViewportPoint(p.Position)
                        if onScreen and sp.Z > 0.1 then
                            local fd = (Vector2.new(sp.X, sp.Y) - vpCenter).Magnitude
                            if fd < bestFovDist then
                                foundPart, foundPos, foundFovDist = p, p.Position, fd
                            end
                        end
                    end
                else
                    -- Pass 1: Direct visibility with Multi-Point + Body Fallback
                    for _, part in ipairs(parts) do
                        local samples = buildPartSamplePositions(part, multiPoint)
                        for _, pt in ipairs(samples) do
                            local sp, onScreen = cam:WorldToViewportPoint(pt)
                            if onScreen and sp.Z > 0.1 then
                                local fd = (Vector2.new(sp.X, sp.Y) - vpCenter).Magnitude
                                if fd < bestFovDist then
                                    if isPositionVisible(origin, pt, t.Model) then
                                        foundPart, foundPos, foundFovDist = part, pt, fd
                                        break
                                    end
                                end
                            end
                        end
                        if foundPart then
                            break
                        end
                    end

                    -- Pass 2: Wallbang fallback if no exposed point was directly visible
                    if not foundPart and opts.Wallbang then
                        local wbLimit = math.min(#parts, 2)
                        for i = 1, wbLimit do
                            local part = parts[i]
                            local pt = part.Position
                            local sp, onScreen = cam:WorldToViewportPoint(pt)
                            if onScreen and sp.Z > 0.1 then
                                local fd = (Vector2.new(sp.X, sp.Y) - vpCenter).Magnitude
                                if fd < bestFovDist then
                                    if evaluateShotToPart(origin, pt, t.Model, part.Name, t.Participant, true, opts.WallbangMode) then
                                        foundPart, foundPos, foundFovDist = part, pt, fd
                                        break
                                    end
                                end
                            end
                        end
                    end
                end

                if foundPart and foundPos and foundFovDist < bestFovDist then
                    bestFovDist = foundFovDist
                    bestEntry = t
                    bestPart = foundPart
                    bestPos = foundPos
                end
            end
        end
    end

    if bestEntry and bestPart and bestPos then
        return bestEntry, bestPart, bestPos
    end
    return nil, nil, nil
end

--// ESP Drawing System
local HAS_DRAWING = typeof(Drawing) == "table" and type(Drawing.new) == "function"
local SKELETON_LINKS = {
    { "Head", "UpperTorso" },
    { "UpperTorso", "LowerTorso" },
    { "UpperTorso", "LeftUpperArm" },
    { "LeftUpperArm", "LeftLowerArm" },
    { "LeftLowerArm", "LeftHand" },
    { "UpperTorso", "RightUpperArm" },
    { "RightUpperArm", "RightLowerArm" },
    { "RightLowerArm", "RightHand" },
    { "LowerTorso", "LeftUpperLeg" },
    { "LeftUpperLeg", "LeftLowerLeg" },
    { "LeftLowerLeg", "LeftFoot" },
    { "LowerTorso", "RightUpperLeg" },
    { "RightUpperLeg", "RightLowerLeg" },
    { "RightLowerLeg", "RightFoot" },
}

local function newDrawing(kind, props)
    if not HAS_DRAWING then
        return nil
    end
    local ok, obj = pcall(Drawing.new, kind)
    if not ok or not obj then
        return nil
    end
    for k, v in pairs(props) do
        pcall(function()
            obj[k] = v
        end)
    end
    return obj
end

local function removeDrawing(obj)
    if obj then
        pcall(function()
            obj.Visible = false
            obj:Remove()
        end)
    end
end

local function createESPPool()
    local pool = {
        BoxOutline = newDrawing("Square", { Visible = false, Filled = false, Thickness = 3, Color = Color3.new(0, 0, 0), Transparency = 0.8 }),
        Box = newDrawing("Square", { Visible = false, Filled = false, Thickness = 1.5, Color = Color3.new(1, 1, 1), Transparency = 1 }),
        Corners = {},
        CornerOutlines = {},
        Name = newDrawing("Text", { Visible = false, Center = true, Outline = true, Size = 13, Font = 2, Color = Color3.new(1, 1, 1) }),
        Info = newDrawing("Text", { Visible = false, Center = true, Outline = true, Size = 12, Font = 2, Color = Color3.fromRGB(215, 215, 215) }),
        HealthBG = newDrawing("Square", { Visible = false, Filled = true, Thickness = 1, Color = Color3.fromRGB(15, 15, 15), Transparency = 0.85 }),
        HealthFill = newDrawing("Square", { Visible = false, Filled = true, Thickness = 1, Color = Color3.fromRGB(70, 255, 90), Transparency = 1 }),
        TracerOutline = newDrawing("Line", { Visible = false, Thickness = 3, Color = Color3.new(0, 0, 0), Transparency = 0.7 }),
        Tracer = newDrawing("Line", { Visible = false, Thickness = 1.2, Color = Color3.new(1, 1, 1), Transparency = 1 }),
        HeadDotOutline = newDrawing("Circle", { Visible = false, Filled = false, Thickness = 2.5, NumSides = 16, Radius = 4, Color = Color3.new(0, 0, 0) }),
        HeadDot = newDrawing("Circle", { Visible = false, Filled = true, Thickness = 1, NumSides = 16, Radius = 3, Color = Color3.new(1, 1, 1) }),
        Skeleton = {},
    }
    for i = 1, 8 do
        pool.CornerOutlines[i] = newDrawing("Line", { Visible = false, Thickness = 3, Color = Color3.new(0, 0, 0), Transparency = 0.8 })
        pool.Corners[i] = newDrawing("Line", { Visible = false, Thickness = 1.5, Color = Color3.new(1, 1, 1), Transparency = 1 })
    end
    for i = 1, #SKELETON_LINKS do
        pool.Skeleton[i] = newDrawing("Line", { Visible = false, Thickness = 1.3, Color = Color3.new(1, 1, 1), Transparency = 0.9 })
    end
    return pool
end

local function hideESPPool(pool)
    if not pool then
        return
    end
    if pool.BoxOutline then pool.BoxOutline.Visible = false end
    if pool.Box then pool.Box.Visible = false end
    if pool.Name then pool.Name.Visible = false end
    if pool.Info then pool.Info.Visible = false end
    if pool.HealthBG then pool.HealthBG.Visible = false end
    if pool.HealthFill then pool.HealthFill.Visible = false end
    if pool.TracerOutline then pool.TracerOutline.Visible = false end
    if pool.Tracer then pool.Tracer.Visible = false end
    if pool.HeadDotOutline then pool.HeadDotOutline.Visible = false end
    if pool.HeadDot then pool.HeadDot.Visible = false end
    for _, line in ipairs(pool.CornerOutlines) do
        if line then line.Visible = false end
    end
    for _, line in ipairs(pool.Corners) do
        if line then line.Visible = false end
    end
    for _, line in ipairs(pool.Skeleton) do
        if line then line.Visible = false end
    end
end

local function destroyESPPool(pool)
    if not pool then
        return
    end
    removeDrawing(pool.BoxOutline)
    removeDrawing(pool.Box)
    removeDrawing(pool.Name)
    removeDrawing(pool.Info)
    removeDrawing(pool.HealthBG)
    removeDrawing(pool.HealthFill)
    removeDrawing(pool.TracerOutline)
    removeDrawing(pool.Tracer)
    removeDrawing(pool.HeadDotOutline)
    removeDrawing(pool.HeadDot)
    for _, line in ipairs(pool.CornerOutlines) do removeDrawing(line) end
    for _, line in ipairs(pool.Corners) do removeDrawing(line) end
    for _, line in ipairs(pool.Skeleton) do removeDrawing(line) end
end

local function computeBoxScreenRect(cam, target)
    local rootPos = target.Root.Position
    local headPos = target.Head and target.Head.Position or (rootPos + Vector3.new(0, 1.5, 0))
    local topWorld = headPos + Vector3.new(0, 0.95, 0)
    local botWorld = rootPos - Vector3.new(0, 3.05, 0)

    local topSP, topOn = cam:WorldToViewportPoint(topWorld)
    local botSP, botOn = cam:WorldToViewportPoint(botWorld)
    if topSP.Z <= 0.1 or botSP.Z <= 0.1 then
        return nil
    end
    if not topOn and not botOn then
        return nil
    end

    local height = math.abs(botSP.Y - topSP.Y)
    if height < 4 then
        return nil
    end
    local width = height * 0.56
    local centerX = (topSP.X + botSP.X) * 0.5
    local x = centerX - width * 0.5
    local y = math.min(topSP.Y, botSP.Y)
    return x, y, width, height
end

local IGNORED_SOUND_CLASSES = {
    Interface = true,
    ["Main Menu"] = true,
    Store = true,
    ArmsDealer = true,
    Music = true,
    Survival = true,
    Round = true,
}

local function classifySoundEvent(soundClassName, soundName)
    local lowerClass = string.lower(tostring(soundClassName or ""))
    local lowerName = string.lower(tostring(soundName or ""))
    if lowerName == "" then
        return nil, nil
    end

    -- Never confuse bullet wall impacts ("Bullet" class with material names like Concrete/Wood/Metal) with footsteps or shots
    if lowerClass == "bullet"
        or string.find(lowerName, "impact", 1, true)
        or string.find(lowerName, "ricochet", 1, true)
        or string.find(lowerName, "whiz", 1, true)
        or string.find(lowerName, "flyby", 1, true)
        or string.find(lowerName, "shell", 1, true)
        or string.find(lowerName, "casing", 1, true)
        or string.find(lowerName, "equip", 1, true)
        or string.find(lowerName, "inspect", 1, true)
        or string.find(lowerName, "holster", 1, true)
        or string.find(lowerName, "breath", 1, true)
        or string.find(lowerName, "heartbeat", 1, true)
        or string.find(lowerName, "music", 1, true)
        or string.find(lowerName, "win", 1, true) then
        return nil, nil
    end

    -- Real shots only (gunfire, never bullet-hit impacts)
    if string.find(lowerName, "shoot", 1, true) or string.find(lowerName, "fire", 1, true)
        or string.find(lowerName, "shot", 1, true) or string.find(lowerName, "suppressed", 1, true) then
        return "SHOT", Color3.fromRGB(255, 95, 95)
    end

    -- Real footsteps only (must come from FloorSounds / Footsteps / Movement class or explicit step/landing event)
    local isFloorSoundClass = (lowerClass == "floorsounds" or lowerClass == "footsteps" or lowerClass == "movement")
    if isFloorSoundClass
        or string.find(lowerName, "footstep", 1, true)
        or string.find(lowerName, "step", 1, true)
        or string.find(lowerName, "landing", 1, true) then
        return "STEP", Color3.fromRGB(255, 220, 95)
    end

    return nil, nil
end

local function resolveCharacterOwnerParticipant(model)
    if not model then
        return nil
    end
    local plr = Players:GetPlayerFromCharacter(model) or Players:FindFirstChild(model.Name)
    if plr then
        return plr
    end
    local cid = model:GetAttribute("CombatantId")
    if cid ~= nil and Participants and Participants.GetAll then
        local ok, list = pcall(Participants.GetAll)
        if ok and type(list) == "table" then
            for _, p in ipairs(list) do
                if p:GetAttribute("CombatantId") == cid then
                    return p
                end
            end
        end
    end
    return nil
end

local function isAllyOrLocalSound(worldPos, parentInst, tag)
    local lc = getLocalCharacterModel()
    local cam = Workspace.CurrentCamera
    local localRoot = lc and getRootPart(lc)
    local refPos = (localRoot and localRoot.Position) or (cam and cam.CFrame.Position)

    if parentInst then
        if cam and (parentInst == cam or parentInst:IsDescendantOf(cam)) then
            return true
        end
        if LocalPlayer and parentInst:IsDescendantOf(LocalPlayer) then
            return true
        end
        if not parentInst:IsDescendantOf(Workspace) then
            return true
        end
        if lc and (parentInst == lc or parentInst:IsDescendantOf(lc)) then
            return true
        end
        local debris = Workspace:FindFirstChild("Debris")
        local localDebrisChar = debris and debris:FindFirstChild("Character")
        if localDebrisChar and parentInst:IsDescendantOf(localDebrisChar) then
            return true
        end

        if State.ESPSoundTeamCheck and not isDeathmatch() and tag ~= "BOMB" then
            local chars = Workspace:FindFirstChild("Characters")
            local cur = parentInst
            local charModel = nil
            while cur and cur ~= Workspace do
                if (chars and cur.Parent == chars and cur:IsA("Model")) or (cur:IsA("Model") and cur:FindFirstChild("HumanoidRootPart")) then
                    charModel = cur
                    break
                end
                cur = cur.Parent
            end
            if charModel then
                local owner = resolveCharacterOwnerParticipant(charModel)
                if owner and not isEnemyParticipant(owner) then
                    return true
                end
                local myTeam = LocalPlayer and LocalPlayer:GetAttribute("Team")
                local modelTeam = charModel:GetAttribute("Team")
                if myTeam ~= nil and modelTeam ~= nil and modelTeam == myTeam then
                    return true
                end
            end
        end
    end

    if refPos and (worldPos - refPos).Magnitude < 8.5 and tag ~= "BOMB" then
        return true
    end

    -- For positional sounds without parentInst (replicated shots/explosions), match against alive teammates vs visible enemies
    if State.ESPSoundTeamCheck and not isDeathmatch() and tag ~= "BOMB" then
        local nearestAlly = math.huge
        local nearestEnemy = math.huge
        local list = nil
        if Participants and Participants.GetAll then
            local ok, res = pcall(Participants.GetAll)
            if ok and type(res) == "table" then
                list = res
            end
        end
        list = list or Players:GetPlayers()
        for _, p in ipairs(list) do
            if p ~= LocalPlayer and p:GetAttribute("Dead") ~= true then
                local char = resolveParticipantCharacter(p)
                if char and isModelActiveInWorld(char) then
                    local root = getRootPart(char)
                    if root and isFiniteVector3(root.Position) then
                        local d = (root.Position - worldPos).Magnitude
                        if isEnemyParticipant(p) then
                            if d < nearestEnemy then
                                nearestEnemy = d
                            end
                        else
                            if d < nearestAlly then
                                nearestAlly = d
                            end
                        end
                    end
                end
            end
        end
        if nearestAlly <= 16 and nearestEnemy > math.min(9, nearestAlly * 0.65) then
            return true
        end
    end

    return false
end

local function recordSoundEvent(worldPos, className, soundName, parentInst)
    if not (State.HooksActive and State.ESPEnabled and State.ESPSoundEnabled) then
        return
    end
    if not isFiniteVector3(worldPos) then
        return
    end
    if IGNORED_SOUND_CLASSES[tostring(className or "")] then
        return
    end

    local tag, col = classifySoundEvent(className, soundName)
    if not tag then
        return
    end

    if isAllyOrLocalSound(worldPos, parentInst, tag) then
        return
    end

    local now = os.clock()
    local ttl = math.clamp(State.ESPSoundDuration or 1.6, 0.5, 6)

    -- Coalesce burst sounds of the same kind within 8.5 studs & 0.35s
    for i = #Runtime.SoundEvents, 1, -1 do
        local ev = Runtime.SoundEvents[i]
        if now >= ev.ExpiresAt then
            table.remove(Runtime.SoundEvents, i)
        elseif ev.Tag == tag and (ev.Pos - worldPos).Magnitude < 8.5 and (now - ev.CreatedAt) < 0.35 then
            ev.Pos = worldPos
            ev.CreatedAt = now
            ev.ExpiresAt = now + ttl
            return
        end
    end

    if #Runtime.SoundEvents >= 12 then
        table.remove(Runtime.SoundEvents, 1)
    end
    table.insert(Runtime.SoundEvents, {
        Pos = worldPos,
        Tag = tag,
        Color = col,
        CreatedAt = now,
        ExpiresAt = now + ttl,
    })
end

local function hideSoundAndSpawnDrawings()
    for _, item in ipairs(Runtime.SoundDrawPool) do
        if item.DotOutline then item.DotOutline.Visible = false end
        if item.Dot then item.Dot.Visible = false end
        if item.Label then item.Label.Visible = false end
    end
    for _, item in ipairs(Runtime.FOWSpawnDrawPool) do
        if item.Dot then item.Dot.Visible = false end
        if item.Label then item.Label.Visible = false end
    end
    for _, item in ipairs(Runtime.ArrowPool) do
        if item.Outline then item.Outline.Visible = false end
        if item.Fill then item.Fill.Visible = false end
        if item.Dist then item.Dist.Visible = false end
    end
end

local function destroySoundAndSpawnDrawings()
    for _, item in ipairs(Runtime.SoundDrawPool) do
        removeDrawing(item.DotOutline)
        removeDrawing(item.Dot)
        removeDrawing(item.Label)
    end
    table.clear(Runtime.SoundDrawPool)
    for _, item in ipairs(Runtime.FOWSpawnDrawPool) do
        removeDrawing(item.Dot)
        removeDrawing(item.Label)
    end
    table.clear(Runtime.FOWSpawnDrawPool)
    for _, item in ipairs(Runtime.ArrowPool) do
        removeDrawing(item.Outline)
        removeDrawing(item.Fill)
        removeDrawing(item.Dist)
    end
    table.clear(Runtime.ArrowPool)
    table.clear(Runtime.SoundEvents)
end

local function renderOffscreenArrows(cam, targets)
    if not HAS_DRAWING then
        return
    end
    if not (State.ESPEnabled and State.ESPOffscreenArrows and cam) then
        for _, item in ipairs(Runtime.ArrowPool) do
            if item.Outline then item.Outline.Visible = false end
            if item.Fill then item.Fill.Visible = false end
            if item.Dist then item.Dist.Visible = false end
        end
        return
    end

    local vp = cam.ViewportSize
    local center = vp * 0.5
    local radius = math.clamp(State.ESPArrowRadius or 190, 50, math.max(80, math.min(vp.X, vp.Y) * 0.48))
    local arrowSize = math.clamp(State.ESPArrowSize or 14, 8, 28)
    local margin = 12
    local camCF = cam.CFrame
    local slot = 0

    for _, t in ipairs(targets) do
        if not t.IsPVS and t.Distance <= State.ESPMaxDistance and (t.IsEnemy or State.ESPShowTeammates) then
            local pos = t.Root and t.Root.Position
            if isFiniteVector3(pos) then
                local sp, onScreen = cam:WorldToViewportPoint(pos)
                local inViewport = onScreen and sp.Z > 0.1
                    and sp.X >= margin and sp.X <= vp.X - margin
                    and sp.Y >= margin and sp.Y <= vp.Y - margin
                if not inViewport then
                    slot = slot + 1
                    if slot <= 16 then
                        local item = Runtime.ArrowPool[slot]
                        if not item then
                            item = {
                                Outline = newDrawing("Triangle", { Visible = false, Filled = false, Thickness = 2, Color = Color3.new(0, 0, 0), Transparency = 0.85 }),
                                Fill = newDrawing("Triangle", { Visible = false, Filled = true, Thickness = 1, Color = State.ESPEnemyColor, Transparency = 0.92 }),
                                Dist = newDrawing("Text", { Visible = false, Center = true, Outline = true, Size = 11, Font = 2, Color = Color3.new(1, 1, 1) }),
                            }
                            Runtime.ArrowPool[slot] = item
                        end

                        -- Camera object space: +X is screen right, +Z is behind camera, -Z is in front (screen up = -Y)
                        local rel = camCF:PointToObjectSpace(pos)
                        local rawDir = Vector2.new(rel.X, rel.Z)
                        local dir2d = rawDir.Magnitude > 1e-4 and rawDir.Unit or Vector2.new(0, 1)
                        local perp = Vector2.new(-dir2d.Y, dir2d.X)

                        local tip = center + dir2d * radius
                        local baseCenter = tip - dir2d * arrowSize
                        local wingHalf = arrowSize * 0.58
                        local ptB = baseCenter + perp * wingHalf
                        local ptC = baseCenter - perp * wingHalf

                        local col = (t.Kind == "Zombie" and State.ESPZombieColor)
                            or (not t.IsEnemy and State.ESPTeammateColor)
                            or State.ESPEnemyColor

                        if item.Fill then
                            item.Fill.PointA = tip
                            item.Fill.PointB = ptB
                            item.Fill.PointC = ptC
                            item.Fill.Color = col
                            item.Fill.Visible = true
                        end
                        if item.Outline then
                            item.Outline.PointA = tip
                            item.Outline.PointB = ptB
                            item.Outline.PointC = ptC
                            item.Outline.Visible = true
                        end
                        if item.Dist then
                            if State.ESPDistance then
                                item.Dist.Text = string.format("%dm", math.floor(t.Distance + 0.5))
                                local labelPos = tip - dir2d * (arrowSize + 10)
                                item.Dist.Position = Vector2.new(labelPos.X, labelPos.Y - 6)
                                item.Dist.Color = col
                                item.Dist.Visible = true
                            else
                                item.Dist.Visible = false
                            end
                        end
                    end
                end
            end
        end
    end

    for idx = slot + 1, #Runtime.ArrowPool do
        local item = Runtime.ArrowPool[idx]
        if item.Outline then item.Outline.Visible = false end
        if item.Fill then item.Fill.Visible = false end
        if item.Dist then item.Dist.Visible = false end
    end
end

local function renderSoundAndFOWOverlays(cam)
    if not HAS_DRAWING then
        return
    end
    if not (State.ESPEnabled and State.ESPSoundEnabled) or not cam then
        for _, item in ipairs(Runtime.SoundDrawPool) do
            if item.DotOutline then item.DotOutline.Visible = false end
            if item.Dot then item.Dot.Visible = false end
            if item.Label then item.Label.Visible = false end
        end
    else
        local now = os.clock()
        local camPos = cam.CFrame.Position
        local slot = 0
        for i = #Runtime.SoundEvents, 1, -1 do
            local ev = Runtime.SoundEvents[i]
            if now >= ev.ExpiresAt then
                table.remove(Runtime.SoundEvents, i)
            else
                local dist = (ev.Pos - camPos).Magnitude
                if dist <= State.ESPMaxDistance then
                    local sp, onScreen = cam:WorldToViewportPoint(ev.Pos)
                    if onScreen and sp.Z > 0.1 then
                        slot = slot + 1
                        if slot <= 24 then
                            local item = Runtime.SoundDrawPool[slot]
                            if not item then
                                item = {
                                    DotOutline = newDrawing("Circle", { Visible = false, Filled = false, Thickness = 2, NumSides = 14, Radius = 5, Color = Color3.new(0, 0, 0) }),
                                    Dot = newDrawing("Circle", { Visible = false, Filled = true, Thickness = 1, NumSides = 14, Radius = 3.5, Color = Color3.new(1, 1, 1) }),
                                    Label = newDrawing("Text", { Visible = false, Center = true, Outline = true, Size = 12, Font = 2, Color = Color3.new(1, 1, 1) }),
                                }
                                Runtime.SoundDrawPool[slot] = item
                            end
                            local alpha = math.clamp((ev.ExpiresAt - now) / math.max(0.2, ev.ExpiresAt - ev.CreatedAt), 0.15, 1)
                            local p2 = Vector2.new(sp.X, sp.Y)
                            local rad = math.clamp(3 + alpha * 3, 2.5, 6)
                            if item.DotOutline then
                                item.DotOutline.Position = p2
                                item.DotOutline.Radius = rad + 1.2
                                item.DotOutline.Transparency = alpha * 0.85
                                item.DotOutline.Visible = true
                            end
                            if item.Dot then
                                item.Dot.Position = p2
                                item.Dot.Radius = rad
                                item.Dot.Color = ev.Color
                                item.Dot.Transparency = alpha
                                item.Dot.Visible = true
                            end
                            if item.Label then
                                item.Label.Text = string.format("[%s] %dm", ev.Tag, math.floor(dist + 0.5))
                                item.Label.Position = Vector2.new(sp.X, sp.Y - rad - 14)
                                item.Label.Color = ev.Color
                                item.Label.Transparency = alpha
                                item.Label.Visible = true
                            end
                        end
                    end
                end
            end
        end
        for idx = slot + 1, #Runtime.SoundDrawPool do
            local item = Runtime.SoundDrawPool[idx]
            if item.DotOutline then item.DotOutline.Visible = false end
            if item.Dot then item.Dot.Visible = false end
            if item.Label then item.Label.Visible = false end
        end
    end

    -- Optional FOW Spawn fallback for alive enemies with zero live/PVS model yet
    if not (State.ESPEnabled and State.ESPFOWSpawn) or not cam then
        for _, item in ipairs(Runtime.FOWSpawnDrawPool) do
            if item.Dot then item.Dot.Visible = false end
            if item.Label then item.Label.Visible = false end
        end
    else
        local camPos = cam.CFrame.Position
        local slot = 0
        local list = Players:GetPlayers()
        if Participants and Participants.GetAll then
            local ok, res = pcall(Participants.GetAll)
            if ok and type(res) == "table" then
                list = res
            end
        end
        if type(list) == "table" then
            for _, p in ipairs(list) do
                if p ~= LocalPlayer and isEnemyParticipant(p) and p:GetAttribute("Dead") ~= true then
                    local alive = true
                    if Participants and Participants.IsAlive then
                        local ok, res = pcall(Participants.IsAlive, p)
                        if ok then alive = res end
                    end
                    if alive then
                        local model = resolveParticipantCharacter(p)
                        if not (model and isModelAlive(model)) then
                            local spawnPos = p:GetAttribute("PresentationSpawnPosition")
                            if isFiniteVector3(spawnPos) then
                                local dist = (spawnPos - camPos).Magnitude
                                if dist <= State.ESPMaxDistance then
                                    local sp, onScreen = cam:WorldToViewportPoint(spawnPos + Vector3.new(0, 2, 0))
                                    if onScreen and sp.Z > 0.1 then
                                        slot = slot + 1
                                        if slot <= 12 then
                                            local item = Runtime.FOWSpawnDrawPool[slot]
                                            if not item then
                                                item = {
                                                    Dot = newDrawing("Circle", { Visible = false, Filled = false, Thickness = 1.5, NumSides = 12, Radius = 5, Color = Color3.fromRGB(185, 185, 255), Transparency = 0.7 }),
                                                    Label = newDrawing("Text", { Visible = false, Center = true, Outline = true, Size = 12, Font = 2, Color = Color3.fromRGB(185, 185, 255), Transparency = 0.8 }),
                                                }
                                                Runtime.FOWSpawnDrawPool[slot] = item
                                            end
                                            local name = (Participants and Participants.DisplayName and Participants.DisplayName(p)) or p.Name
                                            local p2 = Vector2.new(sp.X, sp.Y)
                                            if item.Dot then
                                                item.Dot.Position = p2
                                                item.Dot.Visible = true
                                            end
                                            if item.Label then
                                                item.Label.Text = string.format("%s [FOW SPAWN] %dm", name, math.floor(dist + 0.5))
                                                item.Label.Position = Vector2.new(sp.X, sp.Y - 16)
                                                item.Label.Visible = true
                                            end
                                        end
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end
        for idx = slot + 1, #Runtime.FOWSpawnDrawPool do
            local item = Runtime.FOWSpawnDrawPool[idx]
            if item.Dot then item.Dot.Visible = false end
            if item.Label then item.Label.Visible = false end
        end
    end
end

local function updateESP(cam)
    if not HAS_DRAWING then
        return
    end
    if not State.ESPEnabled or not cam then
        for _, pool in pairs(Runtime.ESPPools) do
            hideESPPool(pool)
        end
        hideSoundAndSpawnDrawings()
        return
    end

    local targets = collectTargets(State.ESPShowTeammates or not State.ESPTeamCheck, State.ESPZombies, State.ESPShowPVS)
    local activeKeys = {}
    local vp = cam.ViewportSize
    local camPos = cam.CFrame.Position

    for _, t in ipairs(targets) do
        if t.Distance <= State.ESPMaxDistance then
            local key = t.Model
            local pool = Runtime.ESPPools[key]
            if not pool then
                pool = createESPPool()
                Runtime.ESPPools[key] = pool
            end

            local x, y, w, h = computeBoxScreenRect(cam, t)
            if x then
                activeKeys[key] = true
                local color = State.ESPEnemyColor
                local wbTag = nil
                if t.Kind == "Zombie" then
                    color = State.ESPZombieColor
                elseif not t.IsEnemy then
                    color = State.ESPTeammateColor
                elseif (State.ESPVisibleOverride or State.ESPWallbangInfo) and not t.IsPVS then
                    local aimPos = t.Head and t.Head.Position or t.Root.Position
                    if isPositionVisible(camPos, aimPos, t.Model) then
                        if State.ESPVisibleOverride then
                            color = State.ESPVisibleColor
                        end
                    elseif State.ESPWallbangInfo then
                        local canHit, isWB, _, isLethal = evaluateShotToPart(camPos, aimPos, t.Model, t.Head and "Head" or "UpperTorso", t.Participant, true, "Any Damage")
                        if canHit and isWB then
                            wbTag = isLethal and " [WB KILL]" or " [WB]"
                            if State.ESPVisibleOverride then
                                color = State.ESPWallbangColor
                            end
                        end
                    end
                end

                -- Box ESP
                if State.ESPBox then
                    if State.ESPBoxStyle == "Corner" then
                        if pool.BoxOutline then pool.BoxOutline.Visible = false end
                        if pool.Box then pool.Box.Visible = false end
                        local lenW = math.max(3, w * 0.25)
                        local lenH = math.max(3, h * 0.22)
                        local x2, y2 = x + w, y + h
                        local segs = {
                            { Vector2.new(x, y), Vector2.new(x + lenW, y) },
                            { Vector2.new(x, y), Vector2.new(x, y + lenH) },
                            { Vector2.new(x2, y), Vector2.new(x2 - lenW, y) },
                            { Vector2.new(x2, y), Vector2.new(x2, y + lenH) },
                            { Vector2.new(x, y2), Vector2.new(x + lenW, y2) },
                            { Vector2.new(x, y2), Vector2.new(x, y2 - lenH) },
                            { Vector2.new(x2, y2), Vector2.new(x2 - lenW, y2) },
                            { Vector2.new(x2, y2), Vector2.new(x2, y2 - lenH) },
                        }
                        for i = 1, 8 do
                            local outL = pool.CornerOutlines[i]
                            local inL = pool.Corners[i]
                            if outL and inL then
                                outL.From, outL.To, outL.Visible = segs[i][1], segs[i][2], true
                                inL.From, inL.To, inL.Color, inL.Visible = segs[i][1], segs[i][2], color, true
                            end
                        end
                    else
                        for i = 1, 8 do
                            if pool.CornerOutlines[i] then pool.CornerOutlines[i].Visible = false end
                            if pool.Corners[i] then pool.Corners[i].Visible = false end
                        end
                        if pool.BoxOutline and pool.Box then
                            pool.BoxOutline.Position = Vector2.new(x, y)
                            pool.BoxOutline.Size = Vector2.new(w, h)
                            pool.BoxOutline.Visible = true
                            pool.Box.Position = Vector2.new(x, y)
                            pool.Box.Size = Vector2.new(w, h)
                            pool.Box.Color = color
                            pool.Box.Visible = true
                        end
                    end
                else
                    if pool.BoxOutline then pool.BoxOutline.Visible = false end
                    if pool.Box then pool.Box.Visible = false end
                    for i = 1, 8 do
                        if pool.CornerOutlines[i] then pool.CornerOutlines[i].Visible = false end
                        if pool.Corners[i] then pool.Corners[i].Visible = false end
                    end
                end

                -- Name ESP
                if State.ESPName and pool.Name then
                    local label = t.Name
                    if t.IsBot then
                        label = label .. " [BOT]"
                    end
                    if t.IsPVS then
                        label = label .. " [PVS]"
                    end
                    if wbTag then
                        label = label .. wbTag
                    end
                    pool.Name.Text = label
                    pool.Name.Position = Vector2.new(x + w * 0.5, y - 15)
                    pool.Name.Color = t.IsPVS and Color3.fromRGB(255, 225, 110) or Color3.new(1, 1, 1)
                    pool.Name.Visible = true
                elseif pool.Name then
                    pool.Name.Visible = false
                end

                -- Health Bar
                if State.ESPHealth and pool.HealthBG and pool.HealthFill then
                    local hp, maxHp = getModelHealth(t.Model, t.Participant)
                    local frac = math.clamp(hp / maxHp, 0, 1)
                    local barW = 2.5
                    local barX = x - 6
                    local fillH = math.max(1, h * frac)
                    pool.HealthBG.Position = Vector2.new(barX - 1, y - 1)
                    pool.HealthBG.Size = Vector2.new(barW + 2, h + 2)
                    pool.HealthBG.Visible = true
                    pool.HealthFill.Position = Vector2.new(barX, y + (h - fillH))
                    pool.HealthFill.Size = Vector2.new(barW, fillH)
                    pool.HealthFill.Color = Color3.fromRGB(math.floor(255 * (1 - frac)), math.floor(255 * frac), 55)
                    pool.HealthFill.Visible = true
                else
                    if pool.HealthBG then pool.HealthBG.Visible = false end
                    if pool.HealthFill then pool.HealthFill.Visible = false end
                end

                -- Distance & Weapon bottom info
                if (State.ESPDistance or State.ESPWeapon) and pool.Info then
                    local parts = {}
                    if State.ESPWeapon then
                        local wpn = getEquippedWeaponLabel(t.Model, t.Participant)
                        if wpn then
                            table.insert(parts, wpn)
                        end
                    end
                    if State.ESPDistance then
                        table.insert(parts, string.format("%dm", math.floor(t.Distance + 0.5)))
                    end
                    pool.Info.Text = table.concat(parts, " | ")
                    pool.Info.Position = Vector2.new(x + w * 0.5, y + h + 2)
                    pool.Info.Visible = #parts > 0
                elseif pool.Info then
                    pool.Info.Visible = false
                end

                -- Head Dot
                if State.ESPHeadDot and t.Head and pool.HeadDot and pool.HeadDotOutline then
                    local hsp, hon = cam:WorldToViewportPoint(t.Head.Position)
                    if hon and hsp.Z > 0.1 then
                        local pos2 = Vector2.new(hsp.X, hsp.Y)
                        local rad = math.clamp(h * 0.08, 2.2, 6)
                        pool.HeadDotOutline.Position = pos2
                        pool.HeadDotOutline.Radius = rad + 1
                        pool.HeadDotOutline.Visible = true
                        pool.HeadDot.Position = pos2
                        pool.HeadDot.Radius = rad
                        pool.HeadDot.Color = color
                        pool.HeadDot.Visible = true
                    else
                        pool.HeadDotOutline.Visible = false
                        pool.HeadDot.Visible = false
                    end
                else
                    if pool.HeadDotOutline then pool.HeadDotOutline.Visible = false end
                    if pool.HeadDot then pool.HeadDot.Visible = false end
                end

                -- Tracers
                if State.ESPTracers and pool.Tracer and pool.TracerOutline then
                    local originY = vp.Y
                    if State.ESPTracerOrigin == "Top" then
                        originY = 0
                    elseif State.ESPTracerOrigin == "Center" then
                        originY = vp.Y * 0.5
                    end
                    local fromVec = Vector2.new(vp.X * 0.5, originY)
                    local toVec = Vector2.new(x + w * 0.5, y + h)
                    pool.TracerOutline.From, pool.TracerOutline.To, pool.TracerOutline.Visible = fromVec, toVec, true
                    pool.Tracer.From, pool.Tracer.To, pool.Tracer.Color, pool.Tracer.Visible = fromVec, toVec, color, true
                else
                    if pool.TracerOutline then pool.TracerOutline.Visible = false end
                    if pool.Tracer then pool.Tracer.Visible = false end
                end

                -- Skeleton
                if State.ESPSkeleton and not t.IsPVS then
                    for idx, pair in ipairs(SKELETON_LINKS) do
                        local line = pool.Skeleton[idx]
                        if line then
                            local pA = getCharacterPart(t.Model, pair[1])
                            local pB = getCharacterPart(t.Model, pair[2])
                            if pA and pB then
                                local sA, onA = cam:WorldToViewportPoint(pA.Position)
                                local sB, onB = cam:WorldToViewportPoint(pB.Position)
                                if (onA or onB) and sA.Z > 0.1 and sB.Z > 0.1 then
                                    line.From = Vector2.new(sA.X, sA.Y)
                                    line.To = Vector2.new(sB.X, sB.Y)
                                    line.Color = color
                                    line.Visible = true
                                else
                                    line.Visible = false
                                end
                            else
                                line.Visible = false
                            end
                        end
                    end
                else
                    for _, line in ipairs(pool.Skeleton) do
                        if line then line.Visible = false end
                    end
                end
            else
                hideESPPool(pool)
            end
        end
    end

    -- Cleanup stale pools
    for key, pool in pairs(Runtime.ESPPools) do
        if not activeKeys[key] then
            if typeof(key) ~= "Instance" or not key.Parent then
                destroyESPPool(pool)
                Runtime.ESPPools[key] = nil
            else
                hideESPPool(pool)
            end
        end
    end

    renderSoundAndFOWOverlays(cam)
    renderOffscreenArrows(cam, targets)
end

--// Aimbot Input & Camera Logic
local function resolveKeybindDown(kbObj, fallbackEnum)
    local keyName = kbObj and type(kbObj.Value) == "string" and kbObj.Value or nil
    if keyName == "MouseLeft" or keyName == "MouseLeftButton" then
        return UserInputService:IsMouseButtonPressed(Enum.UserInputType.MouseButton1)
    elseif keyName == "MouseRight" or keyName == "MouseRightButton" then
        return UserInputService:IsMouseButtonPressed(Enum.UserInputType.MouseButton2)
    elseif keyName and Enum.KeyCode[keyName] then
        return UserInputService:IsKeyDown(Enum.KeyCode[keyName])
    end
    return typeof(fallbackEnum) == "EnumItem" and UserInputService:IsKeyDown(fallbackEnum)
end

local function isAimbotActive()
    if not State.AimbotEnabled or State.Unloaded then
        return false
    end
    if UserInputService:GetFocusedTextBox() ~= nil then
        return false
    end
    if State.AimbotKeyMode == "Always On" then
        return true
    elseif State.AimbotKeyMode == "Hold Right Click" then
        return UserInputService:IsMouseButtonPressed(Enum.UserInputType.MouseButton2)
    elseif State.AimbotKeyMode == "Hold Left Click" then
        return UserInputService:IsMouseButtonPressed(Enum.UserInputType.MouseButton1)
    elseif State.AimbotKeyMode == "Custom Key" then
        return resolveKeybindDown(Runtime.AimKeybind, State.AimbotKey)
    end
    return false
end

local function stepAimbot(dt)
    local cam = Workspace.CurrentCamera
    if not cam or not isAimbotActive() then
        return
    end
    if not isModelAlive(getLocalCharacterModel()) then
        return
    end

    local target, part, aimPos = findBestTarget({
        FOV = State.AimbotFOV,
        TargetPart = State.AimbotTargetPart,
        TeamCheck = State.AimbotTeamCheck,
        VisibleCheck = State.AimbotVisibleCheck,
        MultiPoint = State.AimbotMultiPoint,
        BodyFallback = State.AimbotBodyFallback,
        Wallbang = State.AimbotWallbang,
        WallbangMode = State.AimbotWallbangMode,
        TargetZombies = State.AimbotTargetZombies,
    })
    if not (target and part and aimPos) then
        return
    end

    if State.AimbotPrediction then
        local vel = part.AssemblyLinearVelocity
        if isFiniteVector3(vel) and vel.Magnitude < 250 then
            aimPos = aimPos + vel * State.AimbotPredictionScale
        end
    end

    if State.AimbotMethod == "Mouse (mousemoverel)" and type(mousemoverel) == "function" then
        local sp, onScreen = cam:WorldToViewportPoint(aimPos)
        if onScreen and sp.Z > 0.1 then
            local center = cam.ViewportSize * 0.5
            local dx = sp.X - center.X
            local dy = sp.Y - center.Y
            local smooth = math.max(1, State.AimbotSmoothness)
            local stepX = dx / smooth
            local stepY = dy / smooth
            if math.abs(stepX) >= 0.35 or math.abs(stepY) >= 0.35 then
                pcall(mousemoverel, stepX, stepY)
            end
        end
    else
        local camCF = cam.CFrame
        local dir = (aimPos - camCF.Position)
        if dir.Magnitude < 0.05 then
            return
        end
        local goalCF = CFrame.lookAt(camCF.Position, aimPos)
        local smooth = math.max(1, State.AimbotSmoothness)
        local alpha = (smooth <= 1.05) and 1 or math.clamp(1 - math.exp(-(math.max(dt, 1 / 240) * 60) / smooth), 0.02, 1)
        local finalCF = camCF:Lerp(goalCF, alpha)
        cam.CFrame = finalCF
    end
end

--// Client-Side Skin Changer & Catalog Helpers
local SkinCatalogCache = nil

local function getItemWeaponClass(weaponName)
    if weaponName == "C4" or weaponName == "Zeus x27" then
        return weaponName
    end
    local weaponsDb = Database and Database:FindFirstChild("Custom") and Database.Custom:FindFirstChild("Weapons")
    local wMod = weaponsDb and weaponsDb:FindFirstChild(weaponName)
    if wMod then
        local ok, info = pcall(require, wMod)
        if ok and type(info) == "table" and type(info.Class) == "string" then
            if info.Class == "Melee" or info.Class == "Glove" or info.Class == "Grenade" or info.Class == "C4" then
                return info.Class
            end
        end
    end
    return "Weapon"
end

local function buildSkinCatalog()
    if SkinCatalogCache then
        return SkinCatalogCache
    end
    local cat = {
        Weapons = {},
        Knives = {},
        Gloves = {},
        WeaponNames = {},
        KnifeNames = { "Default" },
        GloveNames = { "Default" },
    }
    local assets = ReplicatedStorage:FindFirstChild("Assets")
    local skinsRoot = assets and assets:FindFirstChild("Skins")
    if not skinsRoot then
        SkinCatalogCache = cat
        return cat
    end

    for _, wf in ipairs(skinsRoot:GetChildren()) do
        if wf:IsA("Folder") then
            local cls = getItemWeaponClass(wf.Name)
            local list = {}
            for _, sk in ipairs(wf:GetChildren()) do
                table.insert(list, sk.Name)
            end
            table.sort(list)
            if #list > 0 then
                if cls == "Melee" then
                    cat.Knives[wf.Name] = list
                    if wf.Name ~= "CT Knife" and wf.Name ~= "T Knife" then
                        table.insert(cat.KnifeNames, wf.Name)
                    end
                elseif cls == "Glove" then
                    cat.Gloves[wf.Name] = list
                    if wf.Name ~= "CT Glove" and wf.Name ~= "T Glove" then
                        table.insert(cat.GloveNames, wf.Name)
                    end
                elseif wf.Name ~= "C4" then
                    cat.Weapons[wf.Name] = list
                    table.insert(cat.WeaponNames, wf.Name)
                end
            end
        end
    end
    table.sort(cat.WeaponNames)
    table.sort(cat.KnifeNames, function(a, b)
        if a == "Default" then return true end
        if b == "Default" then return false end
        return a < b
    end)
    table.sort(cat.GloveNames, function(a, b)
        if a == "Default" then return true end
        if b == "Default" then return false end
        return a < b
    end)
    SkinCatalogCache = cat
    return cat
end

local function makeCoolHubSkinItem(weaponName, skinName, explicitType)
    local uid = LocalPlayer and LocalPlayer.UserId or 0
    local itemType = explicitType or getItemWeaponClass(weaponName)
    return {
        _id = string.format("CoolHub_%s_%s", tostring(weaponName), tostring(skinName)),
        Type = itemType,
        Name = weaponName,
        Skin = skinName,
        Float = math.clamp(tonumber(State.SkinFloat) or 0.001, 0, 1),
        Serial = 1337,
        StatTrack = State.SkinStatTrack == true and 1337 or false,
        IsTradeable = false,
        NameTag = false,
        Charm = false,
        Stickers = {},
        MetaData = {
            LastTradeAt = 0,
            CreatedAt = 0,
            OriginalOwner = uid,
            Owner = uid,
            Origin = "CoolHub",
            TradeHistory = {},
        },
    }
end

local function unlockAllSkinsInInventory()
    if not DataController or type(DataController.Get) ~= "function" or type(DataController.ApplyInventoryDelta) ~= "function" then
        return 0, "DataController unavailable"
    end
    local inv = DataController.Get(LocalPlayer, "Inventory")
    if type(inv) ~= "table" then
        return 0, "Player inventory not loaded yet"
    end

    local existing = {}
    for _, item in ipairs(inv) do
        if type(item) == "table" and type(item._id) == "string" then
            existing[item._id] = true
        end
    end

    local cat = buildSkinCatalog()
    local toAdd = {}
    local function pushGroup(tbl, itemType)
        for weaponName, skinNames in pairs(tbl) do
            for _, skinName in ipairs(skinNames) do
                if skinName ~= "Stock" then
                    local entry = makeCoolHubSkinItem(weaponName, skinName, itemType)
                    if not existing[entry._id] then
                        existing[entry._id] = true
                        table.insert(toAdd, entry)
                    end
                end
            end
        end
    end

    pushGroup(cat.Weapons, nil)
    pushGroup(cat.Knives, "Melee")
    pushGroup(cat.Gloves, "Glove")

    if #toAdd > 0 then
        DataController.ApplyInventoryDelta(LocalPlayer, toAdd, nil)
        Runtime.InjectedSkinsCount = Runtime.InjectedSkinsCount + #toAdd
    end
    return #toAdd, nil
end

local function handleCoolHubEquipPayload(isSpecial, payload)
    if not DataController or type(DataController.Get) ~= "function" or type(payload) ~= "table" then
        return
    end
    local inv = DataController.Get(LocalPlayer, "Inventory")
    local loadout = DataController.Get(LocalPlayer, "Loadout")
    if type(inv) ~= "table" then
        return
    end

    local targetItem = nil
    for _, it in ipairs(inv) do
        if type(it) == "table" and it._id == payload.Identifier then
            targetItem = it
            break
        end
    end
    if not targetItem then
        return
    end

    State.SkinChangerEnabled = true
    if targetItem.Type == "Melee" then
        State.SelectedKnife = targetItem.Name
        State.SelectedKnifeSkin = targetItem.Skin
    elseif targetItem.Type == "Glove" then
        State.SelectedGlove = targetItem.Name
        State.SelectedGloveSkin = targetItem.Skin
    else
        State.SkinOverrides[targetItem.Name] = targetItem.Skin
    end

    if type(loadout) == "table" and type(payload.Team) == "string" and type(loadout[payload.Team]) == "table" then
        local teamTbl = loadout[payload.Team]
        local updated = false
        if isSpecial and type(payload.Path) == "string" and type(teamTbl.Equipped) == "table" then
            teamTbl.Equipped[payload.Path] = targetItem._id
            updated = true
        elseif not isSpecial and type(payload.Type) == "string" and type(payload.Slot) == "number" and type(teamTbl.Loadout) == "table" and type(teamTbl.Loadout[payload.Type]) == "table" then
            local categoryTbl = teamTbl.Loadout[payload.Type]
            if type(categoryTbl.Options) == "table" then
                categoryTbl.Options[payload.Slot + 1] = targetItem._id
            else
                categoryTbl[payload.Slot + 1] = targetItem._id
            end
            updated = true
        end
        if updated then
            fireDataControllerListeners("Loadout", loadout)
        end
    end
end

--// Hooks: Weapon Spread, Silent Aim, Recoil, Movement, Radar, Skins
local function installHooks()
    if type(hookfunction) ~= "function" or type(newcclosure) ~= "function" then
        return false, "hookfunction/newcclosure unavailable"
    end

    -- 1. Bullet._performRaycast -> Zero Spread + Silent Aim
    if BulletClass and type(BulletClass._performRaycast) == "function" then
        local origPerformRaycast
        origPerformRaycast = hookfunction(BulletClass._performRaycast, newcclosure(function(self, spreadDeg, ...)
            if not State.HooksActive then
                return origPerformRaycast(self, spreadDeg, ...)
            end

            local effectiveSpread = spreadDeg or 0
            if State.NoSpread then
                effectiveSpread = 0
            elseif State.NoJumpSpread and self and self.isInAir then
                effectiveSpread = 0
            end

            if State.SilentAimEnabled and self and self.Properties then
                local chance = State.SilentAimHitchance or 100
                if chance >= 100 or math.random(1, 100) <= chance then
                    local _, _, aimPos = findBestTarget({
                        FOV = State.SilentAimFOV,
                        TargetPart = State.SilentAimTargetPart,
                        TeamCheck = State.SilentAimTeamCheck,
                        VisibleCheck = State.SilentAimVisibleCheck,
                        MultiPoint = State.SilentAimMultiPoint,
                        BodyFallback = State.SilentAimBodyFallback,
                        Wallbang = State.SilentAimWallbang,
                        WallbangMode = State.SilentAimWallbangMode,
                        TargetZombies = State.SilentAimTargetZombies,
                    })
                    local cam = Workspace.CurrentCamera
                    if aimPos and cam and RaycastMod and RaycastMod.castThroughDistance then
                        local vp = cam.ViewportSize * 0.5
                        local centerRay = cam:ViewportPointToRay(vp.X, vp.Y)
                        local origin = centerRay.Origin
                        local delta = aimPos - origin
                        if delta.Magnitude > 0.05 then
                            local lookVec = delta.Unit
                            local ignore = (GetRayIgnore and GetRayIgnore()) or {}
                            local range = self.Properties.Range or 500
                            local pen = self.Properties.Penetration or 0
                            local rawHits = RaycastMod.castThroughDistance(origin, lookVec * range, pen, ignore)
                            local out = {
                                Distance = range,
                                Origin = origin,
                                Direction = lookVec,
                                Hits = {},
                            }
                            local first = rawHits and rawHits[1]
                            if first and first.position then
                                out.Distance = (first.position - origin).Magnitude
                                for i = 1, #rawHits do
                                    local h = rawHits[i]
                                    if h.instance and h.material then
                                        table.insert(out.Hits, {
                                            Position = h.position,
                                            Instance = h.instance,
                                            Material = h.material.Name,
                                            Normal = h.normal or Vector3.new(0, 0, 0),
                                            Exit = (i % 2 == 0),
                                        })
                                    end
                                end
                            end
                            return out
                        end
                    end
                end
            end

            return origPerformRaycast(self, effectiveSpread, ...)
        end))
        Runtime.HookOriginals.PerformRaycast = { fn = BulletClass._performRaycast, orig = origPerformRaycast }
    end

    -- 2. Bullet.getMovementSpreadForConfig -> Zero Jump Spread / Movement Spread cleanly
    if BulletClass and type(BulletClass.getMovementSpreadForConfig) == "function" then
        local origMoveSpread
        origMoveSpread = hookfunction(BulletClass.getMovementSpreadForConfig, newcclosure(function(self, cfg, ...)
            if not State.HooksActive then
                return origMoveSpread(self, cfg, ...)
            end
            if State.NoSpread or State.NoMoveSpread or (State.NoJumpSpread and self and self.isInAir) then
                return 0
            end
            return origMoveSpread(self, cfg, ...)
        end))
        Runtime.HookOriginals.MoveSpread = { fn = BulletClass.getMovementSpreadForConfig, orig = origMoveSpread }
    end

    -- 3. CameraController recoil & kick -> No Recoil without touching Properties
    if CameraController and type(CameraController.setWeaponRecoil) == "function" then
        local origSetRecoil
        origSetRecoil = hookfunction(CameraController.setWeaponRecoil, newcclosure(function(profile, scale, ...)
            if State.HooksActive and State.NoRecoil and type(profile) == "table" then
                local zeroProfile = {
                    Damper = profile.Damper or 1,
                    Speed = profile.Speed or 1,
                    Value = Vector3.new(0, 0, 0),
                }
                return origSetRecoil(zeroProfile, 0, ...)
            end
            return origSetRecoil(profile, scale, ...)
        end))
        Runtime.HookOriginals.SetRecoil = { fn = CameraController.setWeaponRecoil, orig = origSetRecoil }
    end

    if CameraController and type(CameraController.weaponKick) == "function" then
        local origWeaponKick
        origWeaponKick = hookfunction(CameraController.weaponKick, newcclosure(function(rotKick, posKick, ...)
            if State.HooksActive and State.NoRecoil then
                return
            end
            return origWeaponKick(rotKick, posKick, ...)
        end))
        Runtime.HookOriginals.WeaponKick = { fn = CameraController.weaponKick, orig = origWeaponKick }
    end

    -- 4. Classes.Character.SampleInput -> Fixed Bhop, Omni Air-Strafe, Fast Stop, Edge Jump, Crouch-Jump, Auto Sprint
    if CharacterClass and type(CharacterClass.SampleInput) == "function" then
        local function setButtonBit(mask, bitVal, enabled)
            if MV2Buttons and type(MV2Buttons.with) == "function" then
                return MV2Buttons.with(mask, bitVal, enabled)
            end
            if enabled then
                return bit32.bor(mask, bitVal)
            end
            return bit32.band(mask, bit32.bnot(bitVal))
        end

        local JUMP_BIT = (MV2Buttons and MV2Buttons.Jump) or 1
        local DUCK_BIT = (MV2Buttons and MV2Buttons.Duck) or 2
        local SPRINT_BIT = (MV2Buttons and MV2Buttons.Sprint) or 16

        local origSampleInput
        origSampleInput = hookfunction(CharacterClass.SampleInput, newcclosure(function(self, frameCtx, ...)
            if not State.HooksActive or not self then
                return origSampleInput(self, frameCtx, ...)
            end

            local simState = frameCtx and frameCtx.State
            local onGround = simState and simState.OnGround
            local textFocused = UserInputService:GetFocusedTextBox() ~= nil

            if State.BhopEnabled and not textFocused and UserInputService:IsKeyDown(Enum.KeyCode.Space) then
                if onGround then
                    self.JumpPulsePending = true
                    self.JumpPulseNeedsRelease = false
                else
                    -- Clear Jump bit in air so ProvenSimulator resets Next.JumpHeld = false before landing
                    self.JumpPulsePending = false
                    self.JumpPulseNeedsRelease = false
                end
            end

            if State.AutoSprintEnabled and not textFocused and not self.IsSprinting then
                self.IsSprinting = true
            end

            local cmd = origSampleInput(self, frameCtx, ...)
            if type(cmd) ~= "table" or textFocused then
                return cmd
            end

            local holdingSpace = UserInputService:IsKeyDown(Enum.KeyCode.Space)
            local curYaw = cmd.LookYaw or self.CurrentFrameLookYaw or 0
            local prevYaw = Runtime.LastAirYawByChar[self]
            Runtime.LastAirYawByChar[self] = curYaw

            -- Bunny Hop (ProvenSimulator JumpHeld edge fix)
            if State.BhopEnabled and holdingSpace and simState then
                if simState.OnGround then
                    cmd.Buttons = setButtonBit(cmd.Buttons or 0, JUMP_BIT, true)
                else
                    cmd.Buttons = setButtonBit(cmd.Buttons or 0, JUMP_BIT, false)
                end
            end

            -- Edge Jump (jumps on last grounded tick before stepping off ledge)
            if State.EdgeJumpEnabled and simState and simState.OnGround and simState.Position and simState.Velocity then
                local vXZ = Vector3.new(simState.Velocity.X, 0, simState.Velocity.Z)
                if vXZ.Magnitude > 3.5 then
                    local probeStart = simState.Position + vXZ.Unit * 0.65
                    local filter = buildRayIgnoreList(nil)
                    local rp = RaycastParams.new()
                    rp.FilterType = Enum.RaycastFilterType.Exclude
                    rp.IgnoreWater = true
                    rp.FilterDescendantsInstances = filter
                    local hit = Workspace:Raycast(probeStart, Vector3.new(0, -4.2, 0), rp)
                    if not hit then
                        cmd.Buttons = setButtonBit(cmd.Buttons or 0, JUMP_BIT, true)
                    end
                end
            end

            -- Crouch-Jump Assist (sets Duck bit synchronously in simulation step while airborne)
            if State.CrouchJumpAssist and holdingSpace and simState and not simState.OnGround then
                cmd.Buttons = setButtonBit(cmd.Buttons or 0, DUCK_BIT, true)
            end

            -- Auto Sprint bit
            if State.AutoSprintEnabled and cmd.Move and cmd.Move.Y < -0.1 then
                cmd.Buttons = setButtonBit(cmd.Buttons or 0, SPRINT_BIT, true)
            end

            -- Auto Air-Strafe (Mouse turn + Omni velocity-aligned Source strafe)
            if State.AutoStrafeEnabled and simState and not simState.OnGround and simState.MovementMode == "Walking" then
                local delta = prevYaw and math.atan2(math.sin(curYaw - prevYaw), math.cos(curYaw - prevYaw)) or 0
                if math.abs(delta) > 0.0001 then
                    cmd.Move = Vector2.new(delta < 0 and 1 or -1, 0)
                elseif simState.Velocity then
                    local vXZ = Vector3.new(simState.Velocity.X, 0, simState.Velocity.Z)
                    if vXZ.Magnitude > 2.0 then
                        local velDir = vXZ.Unit
                        local yawCF = CFrame.Angles(0, curYaw, 0)
                        local rightVec = yawCF.RightVector
                        local fwdVec = yawCF.LookVector
                        local perp = Vector3.new(-velDir.Z, 0, velDir.X)
                        local dotFwd = perp:Dot(fwdVec)
                        local sign = 1
                        if math.abs(dotFwd) > 0.05 then
                            sign = dotFwd >= 0 and 1 or -1
                        else
                            Runtime.AirStrafeFlip = -Runtime.AirStrafeFlip
                            sign = Runtime.AirStrafeFlip
                        end
                        local wish = perp * sign
                        cmd.Move = Vector2.new(math.clamp(wish:Dot(rightVec), -1, 1), math.clamp(-wish:Dot(fwdVec), -1, 1))
                    end
                end
            end

            -- Fast Stop (Auto Counter-Strafe on ground when releasing WASD)
            if State.FastStopEnabled and simState and simState.OnGround and simState.Velocity and cmd.Move and cmd.Move.Magnitude < 0.05 and not holdingSpace then
                local vXZ = Vector3.new(simState.Velocity.X, 0, simState.Velocity.Z)
                if vXZ.Magnitude > 1.2 then
                    local yawCF = CFrame.Angles(0, curYaw, 0)
                    local rightVel = vXZ:Dot(yawCF.RightVector)
                    local fwdVel = vXZ:Dot(yawCF.LookVector)
                    cmd.Move = Vector2.new(
                        math.clamp(-rightVel / 6, -1, 1),
                        math.clamp(fwdVel / 6, -1, 1)
                    )
                end
            end

            return cmd
        end))
        Runtime.HookOriginals.SampleInput = { fn = CharacterClass.SampleInput, orig = origSampleInput }
    end

    -- 5. CameraController.updateCamera -> Custom FOV & Third Person
    if CameraController and type(CameraController.updateCamera) == "function" then
        local origUpdateCamera
        origUpdateCamera = hookfunction(CameraController.updateCamera, newcclosure(function(customCF, ...)
            local res = origUpdateCamera(customCF, ...)
            if not State.HooksActive then
                return res
            end

            local cam = Workspace.CurrentCamera
            if not cam then
                return res
            end

            local localChar = getLocalCharacterModel()
            local isOwnGameplay = (
                cam.CameraType == Enum.CameraType.Custom
                and localChar ~= nil
                and isModelAlive(localChar)
                and cam.CameraSubject ~= nil
                and cam.CameraSubject:IsDescendantOf(localChar)
            )

            if State.FOVEnabled and isOwnGameplay then
                local nativeFov = cam.FieldOfView
                local isScopedZoom = nativeFov < 55
                if not (State.KeepScopeFOV and isScopedZoom) then
                    cam.FieldOfView = math.clamp(State.CustomFOV or 90, 40, 120)
                end
            end

            if State.ThirdPersonEnabled and isOwnGameplay then
                local eyeCF = cam.CFrame
                local dist = math.clamp(State.ThirdPersonDistance or 8, 3, 18)
                local targetPos = eyeCF.Position - eyeCF.LookVector * dist + eyeCF.UpVector * 0.85

                if not Runtime.ThirdPersonRayParams then
                    local rp = RaycastParams.new()
                    rp.FilterType = Enum.RaycastFilterType.Exclude
                    rp.IgnoreWater = true
                    Runtime.ThirdPersonRayParams = rp
                end

                local ignoreList = { localChar, cam }
                if GetRayIgnore then
                    local okIg, gameIg = pcall(GetRayIgnore)
                    if okIg and type(gameIg) == "table" then
                        for _, item in ipairs(gameIg) do
                            table.insert(ignoreList, item)
                        end
                    end
                end
                Runtime.ThirdPersonRayParams.FilterDescendantsInstances = ignoreList

                local delta = targetPos - eyeCF.Position
                local hit = Workspace:Raycast(eyeCF.Position, delta, Runtime.ThirdPersonRayParams)
                if hit and hit.Position then
                    local safeDist = math.max((hit.Position - eyeCF.Position).Magnitude - 0.5, 0.5)
                    targetPos = eyeCF.Position + delta.Unit * safeDist
                end

                cam.CFrame = CFrame.lookAt(targetPos, targetPos + eyeCF.LookVector, eyeCF.UpVector)
            end

            return res
        end))
        Runtime.HookOriginals.CameraUpdate = { fn = CameraController.updateCamera, orig = origUpdateCamera }
    end

    -- 6. CreateVoxelSmoke -> No Smoke
    if CreateVoxelSmoke and type(CreateVoxelSmoke.Create) == "function" then
        local origSmokeCreate
        origSmokeCreate = hookfunction(CreateVoxelSmoke.Create, newcclosure(function(...)
            if State.HooksActive and State.NoSmoke then
                return
            end
            return origSmokeCreate(...)
        end))
        Runtime.HookOriginals.SmokeCreate = { fn = CreateVoxelSmoke.Create, orig = origSmokeCreate }
    end

    if CreateVoxelSmoke and type(CreateVoxelSmoke.DoesRayIntersectActiveSmoke) == "function" then
        local origSmokeRay
        origSmokeRay = hookfunction(CreateVoxelSmoke.DoesRayIntersectActiveSmoke, newcclosure(function(...)
            if State.HooksActive and State.NoSmoke then
                return false
            end
            return origSmokeRay(...)
        end))
        Runtime.HookOriginals.SmokeRay = { fn = CreateVoxelSmoke.DoesRayIntersectActiveSmoke, orig = origSmokeRay }
    end

    -- 8. Classes.Sound -> Live Sound ESP capture (works across FOW / CS2FOW)
    if SoundClass and type(SoundClass.PlaySoundAtPosition) == "function" then
        local origPlayAtPos
        origPlayAtPos = hookfunction(SoundClass.PlaySoundAtPosition, newcclosure(function(self, opts, ...)
            if State.HooksActive and State.ESPEnabled and State.ESPSoundEnabled and type(opts) == "table" then
                local clsName = (type(opts.Class) == "string" and opts.Class ~= "" and opts.Class)
                    or (self and self.Sounds and self.Sounds.Name)
                    or ""
                pcall(recordSoundEvent, opts.Position, clsName, opts.Name, nil)
            end
            return origPlayAtPos(self, opts, ...)
        end))
        Runtime.HookOriginals.SoundPlayAtPos = { fn = SoundClass.PlaySoundAtPosition, orig = origPlayAtPos }
    end

    if SoundClass and type(SoundClass.play) == "function" then
        local origSoundPlay
        origSoundPlay = hookfunction(SoundClass.play, newcclosure(function(self, opts, ...)
            local snd = origSoundPlay(self, opts, ...)
            if State.HooksActive and State.ESPEnabled and State.ESPSoundEnabled and type(opts) == "table" then
                pcall(function()
                    local parentInst = (snd and snd.Parent) or opts.Parent
                    if parentInst then
                        local pos = nil
                        if parentInst:IsA("BasePart") then
                            pos = parentInst.Position
                        elseif parentInst:IsA("Attachment") then
                            pos = parentInst.WorldPosition
                        elseif parentInst:IsA("Model") then
                            pos = parentInst:GetPivot().Position
                        end
                        if pos then
                            local clsName = (self and self.Sounds and self.Sounds.Name) or opts.Class or "Sound"
                            recordSoundEvent(pos, clsName, opts.Name, parentInst)
                        end
                    end
                end)
            end
            return snd
        end))
        Runtime.HookOriginals.SoundPlay = { fn = SoundClass.play, orig = origSoundPlay }
    end

    -- 9. Radar -> Force enemy visibility on in-game Radar minimap when RadarReveal is enabled
    if RadarMod and type(RadarMod.UpdatePlayerIcons) == "function" then
        local origRadarUpdate
        origRadarUpdate = hookfunction(RadarMod.UpdatePlayerIcons, newcclosure(function(self, ...)
            if State.HooksActive and State.RadarReveal and type(self) == "table" then
                if type(self.EnemyVisibilityCache) ~= "table" then
                    self.EnemyVisibilityCache = {}
                end
                local nowTick = tick()
                if type(self.Icons) == "table" then
                    for iconKey, _ in pairs(self.Icons) do
                        if type(iconKey) == "string" and string.sub(iconKey, -7) == "_Player" then
                            self.EnemyVisibilityCache[iconKey] = { Visible = true, UpdatedAt = nowTick }
                        end
                    end
                end
                if Participants and type(Participants.GetAll) == "function" and type(Participants.Key) == "function" then
                    local okList, list = pcall(Participants.GetAll)
                    if okList and type(list) == "table" then
                        for _, p in ipairs(list) do
                            local okKey, k = pcall(Participants.Key, p)
                            if okKey and k then
                                self.EnemyVisibilityCache[k .. "_Player"] = { Visible = true, UpdatedAt = nowTick }
                            end
                        end
                    end
                end
            end
            return origRadarUpdate(self, ...)
        end))
        Runtime.HookOriginals.RadarUpdate = { fn = RadarMod.UpdatePlayerIcons, orig = origRadarUpdate }
    end

    -- 10. Skin Changer Hooks -> Client inventory equip intercept + match spawn skin override
    if GameRemotes and GameRemotes.Inventory then
        local eqSkin = GameRemotes.Inventory.EquipLoadoutSkin
        if eqSkin and type(eqSkin.Send) == "function" then
            local origEqSkinSend
            origEqSkinSend = hookfunction(eqSkin.Send, newcclosure(function(payload, ...)
                if State.HooksActive and type(payload) == "table" and type(payload.Identifier) == "string" and string.sub(payload.Identifier, 1, 8) == "CoolHub_" then
                    pcall(handleCoolHubEquipPayload, false, payload)
                    return
                end
                return origEqSkinSend(payload, ...)
            end))
            Runtime.HookOriginals.EquipLoadoutSkinSend = { fn = eqSkin.Send, orig = origEqSkinSend }
        end

        local eqSpecial = GameRemotes.Inventory.EquipSpecialItem
        if eqSpecial and type(eqSpecial.Send) == "function" then
            local origEqSpecialSend
            origEqSpecialSend = hookfunction(eqSpecial.Send, newcclosure(function(payload, ...)
                if State.HooksActive and type(payload) == "table" and type(payload.Identifier) == "string" and string.sub(payload.Identifier, 1, 8) == "CoolHub_" then
                    pcall(handleCoolHubEquipPayload, true, payload)
                    return
                end
                return origEqSpecialSend(payload, ...)
            end))
            Runtime.HookOriginals.EquipSpecialSend = { fn = eqSpecial.Send, orig = origEqSpecialSend }
        end
    end

    if InventoryController and type(InventoryController.GetEquippedInventoryItem) == "function" then
        local origGetEquipped
        origGetEquipped = hookfunction(InventoryController.GetEquippedInventoryItem, newcclosure(function(player, path, ...)
            if State.HooksActive and State.SkinChangerEnabled and player == LocalPlayer and type(path) == "string" then
                if path == "Equipped Gloves" and State.SelectedGlove ~= "Default" then
                    return makeCoolHubSkinItem(State.SelectedGlove, State.SelectedGloveSkin, "Glove")
                elseif path == "Equipped Melee" and State.SelectedKnife ~= "Default" then
                    return makeCoolHubSkinItem(State.SelectedKnife, State.SelectedKnifeSkin, "Melee")
                end
            end
            local res = origGetEquipped(player, path, ...)
            if State.HooksActive and State.SkinChangerEnabled and player == LocalPlayer and type(res) == "table" and type(res.Name) == "string" then
                local customSkin = State.SkinOverrides[res.Name]
                if customSkin then
                    local cloned = table.clone(res)
                    cloned.Skin = customSkin
                    cloned.Float = State.SkinFloat or 0.001
                    cloned.StatTrack = State.SkinStatTrack == true and 1337 or false
                    return cloned
                end
            end
            return res
        end))
        Runtime.HookOriginals.GetEquippedItem = { fn = InventoryController.GetEquippedInventoryItem, orig = origGetEquipped }
    end

    if GameRemotes and GameRemotes.Inventory and GameRemotes.Inventory.PickupWeapon and type(GameRemotes.Inventory.PickupWeapon.Send) == "function" then
        local pickupRemote = GameRemotes.Inventory.PickupWeapon
        local origPickupSend
        origPickupSend = hookfunction(pickupRemote.Send, newcclosure(function(...)
            Runtime.LastPickupAt = os.clock()
            return origPickupSend(...)
        end))
        Runtime.HookOriginals.PickupWeaponSend = { fn = pickupRemote.Send, orig = origPickupSend }
    end

    if InventoryController and type(InventoryController.GetInventoryItemFromIdentifier) == "function" then
        local origGetItemById
        origGetItemById = hookfunction(InventoryController.GetInventoryItemFromIdentifier, newcclosure(function(player, identifier, ...)
            if State.HooksActive and State.SkinChangerEnabled and player == LocalPlayer and type(identifier) == "string" and string.sub(identifier, 1, 8) == "CoolHub_" then
                if DataController and type(DataController.Get) == "function" then
                    local okInv, inv = pcall(DataController.Get, LocalPlayer, "Inventory")
                    if okInv and type(inv) == "table" then
                        for _, item in pairs(inv) do
                            if type(item) == "table" and item._id == identifier then
                                return item
                            end
                        end
                    end
                end
            end
            return origGetItemById(player, identifier, ...)
        end))
        Runtime.HookOriginals.GetItemById = { fn = InventoryController.GetInventoryItemFromIdentifier, orig = origGetItemById }
    end

    if ViewmodelClass and type(ViewmodelClass.addAttachments) == "function" then
        local origAddAttachments
        origAddAttachments = hookfunction(ViewmodelClass.addAttachments, newcclosure(function(self, gloveArg, ...)
            if State.HooksActive
                and State.SkinChangerEnabled
                and State.SelectedGlove ~= "Default"
                and type(self) == "table"
                and self.Player == LocalPlayer
            then
                return origAddAttachments(self, {
                    Name = State.SelectedGlove,
                    Skin = State.SelectedGloveSkin or "Taped",
                    Float = State.SkinFloat or 0.001,
                }, ...)
            end
            return origAddAttachments(self, gloveArg, ...)
        end))
        Runtime.HookOriginals.ViewmodelAddAttachments = { fn = ViewmodelClass.addAttachments, orig = origAddAttachments }
    end

    if ViewmodelClass and type(ViewmodelClass.attachSleeves) == "function" then
        local origAttachSleeves
        origAttachSleeves = hookfunction(ViewmodelClass.attachSleeves, newcclosure(function(self, charName, ...)
            local res = origAttachSleeves(self, charName, ...)
            if State.HooksActive
                and State.SkinChangerEnabled
                and State.SelectedGlove ~= "Default"
                and type(self) == "table"
                and self.Player == LocalPlayer
                and type(self.addAttachments) == "function"
            then
                local char = LocalPlayer and LocalPlayer.Character
                local eqGloves = char and char:GetAttribute("EquippedGloves")
                if type(eqGloves) ~= "string" or eqGloves == "" then
                    pcall(self.addAttachments, self, {
                        Name = State.SelectedGlove,
                        Skin = State.SelectedGloveSkin or "Taped",
                        Float = State.SkinFloat or 0.001,
                    })
                end
            end
            return res
        end))
        Runtime.HookOriginals.ViewmodelAttachSleeves = { fn = ViewmodelClass.attachSleeves, orig = origAttachSleeves }
    end

    if InventoryController and type(InventoryController.newInventoryItem) == "function" then
        local origNewInvItem
        origNewInvItem = hookfunction(InventoryController.newInventoryItem, newcclosure(function(itemData, ...)
            if State.HooksActive
                and State.SkinChangerEnabled
                and type(itemData) == "table"
                and type(itemData.weapon) == "string"
                and isOwnWeaponSpawn(itemData)
            then
                local modified = table.clone(itemData)
                if (modified.weapon == "CT Knife" or modified.weapon == "T Knife") and State.SelectedKnife ~= "Default" then
                    modified.weapon = State.SelectedKnife
                    modified.skin = State.SelectedKnifeSkin or "Vanilla"
                    modified.Float = State.SkinFloat or 0.001
                    modified.StatTrack = State.SkinStatTrack == true and 1337 or false
                else
                    local ov = State.SkinOverrides[modified.weapon]
                    if ov then
                        modified.skin = ov
                        modified.Float = State.SkinFloat or 0.001
                        modified.StatTrack = State.SkinStatTrack == true and 1337 or false
                    end
                end
                return origNewInvItem(modified, ...)
            end
            return origNewInvItem(itemData, ...)
        end))
        Runtime.HookOriginals.NewInventoryItem = { fn = InventoryController.newInventoryItem, orig = origNewInvItem }
    end

    return true
end

--// Frame Updates: Triggerbot, NoFlash, NoSmoke, FOV Circles
local function resolveHitTargetModel(hitPart)
    if not hitPart then
        return nil, nil, nil
    end
    local model = hitPart:FindFirstAncestorOfClass("Model")
    if not model or not isModelAlive(model) then
        return nil, nil, nil
    end
    local zombieFolder = Workspace:FindFirstChild(HordeProtocol and HordeProtocol.SHELL_FOLDER or "HordeShells")
    local hitboxFolder = Workspace:FindFirstChild(HordeProtocol and HordeProtocol.HITBOX_FOLDER or "Horde")
    if State.TriggerbotZombies and ((zombieFolder and model:IsDescendantOf(zombieFolder)) or (hitboxFolder and model:IsDescendantOf(hitboxFolder))) then
        return model, nil, hitPart.Name
    end
    if not isModelActiveInWorld(model) then
        return nil, nil, nil
    end
    local plr = Players:GetPlayerFromCharacter(model)
    if not plr and model.Name then
        plr = Players:FindFirstChild(model.Name)
    end
    if plr and plr ~= LocalPlayer then
        if not State.TriggerbotTeamCheck or isEnemyParticipant(plr) then
            return model, plr, hitPart.Name
        end
    elseif model:GetAttribute("Bot") == true then
        local combatants = ReplicatedStorage:FindFirstChild("Combatants")
        local cid = model:GetAttribute("CombatantId")
        if combatants and cid ~= nil then
            for _, bot in ipairs(combatants:GetChildren()) do
                if bot:GetAttribute("CombatantId") == cid then
                    if not State.TriggerbotTeamCheck or isEnemyParticipant(bot) then
                        return model, bot, hitPart.Name
                    end
                    break
                end
            end
        end
    end
    return nil, nil, nil
end

local function isTriggerbotActive()
    if not State.TriggerbotEnabled or State.Unloaded then
        return false
    end
    if UserInputService:GetFocusedTextBox() ~= nil or State.MenuOpen then
        return false
    end
    if State.TriggerbotKeyMode == "Always On" then
        return true
    elseif State.TriggerbotKeyMode == "Hold Key" then
        return resolveKeybindDown(Runtime.TriggerKeybind, State.TriggerbotKey)
    elseif State.TriggerbotKeyMode == "Toggle Key" then
        return Runtime.TriggerToggled == true
    elseif State.TriggerbotKeyMode == "Hold Right Click" then
        return UserInputService:IsMouseButtonPressed(Enum.UserInputType.MouseButton2)
    end
    return false
end

local function checkCrosshairTarget(cam)
    local vp = cam.ViewportSize * 0.5
    local ray = cam:ViewportPointToRay(vp.X, vp.Y)
    local filter = buildRayIgnoreList(nil)
    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    params.IgnoreWater = true
    params.CollisionGroup = "Bullet"
    params.FilterDescendantsInstances = filter

    local curOrigin = ray.Origin
    local dir = ray.Direction.Unit
    local remaining = 600

    for _ = 1, 6 do
        local res = Workspace:Raycast(curOrigin, dir * remaining, params)
        if not res then
            return nil
        end
        local hit = res.Instance
        if isPartTransparentOrAccessory(hit) then
            table.insert(filter, hit)
            params.FilterDescendantsInstances = filter
            local step = (res.Position - curOrigin).Magnitude + 0.02
            remaining = remaining - step
            curOrigin = res.Position + dir * 0.02
        else
            local model = resolveHitTargetModel(hit)
            if model then
                return model
            end
            break
        end
    end

    -- Triggerbot Wallbang trace through penetrable surfaces
    if State.TriggerbotWallbang and RaycastMod and type(RaycastMod.castThroughDistance) == "function" then
        local wInfo = getCurrentWeaponWallbangInfo()
        local pen = wInfo and wInfo.Penetration or 0
        local maxRange = wInfo and wInfo.Range or 1200
        if pen > 0 then
            local rawHits = RaycastMod.castThroughDistance(ray.Origin, dir * math.min(600, maxRange), pen, buildRayIgnoreList(nil))
            if type(rawHits) == "table" and #rawHits > 0 then
                local wallCount = 0
                local lastWall = nil
                for _, h in ipairs(rawHits) do
                    local inst = h.instance
                    if inst then
                        local model, participant, partName = resolveHitTargetModel(inst)
                        if model then
                            if wallCount == 0 then
                                return model
                            end
                            local dist = h.position and (h.position - ray.Origin).Magnitude or 100
                            local estDmg = estimateHitDamage(wInfo, partName, dist, wallCount, model, participant)
                            local hp = select(1, getModelHealth(model, participant))
                            if State.TriggerbotWallbangMode == "Lethal Only" then
                                if estDmg >= hp then
                                    return model
                                end
                            elseif estDmg >= 1 then
                                return model
                            end
                            return nil
                        elseif inst ~= lastWall and not isPartTransparentOrAccessory(inst) then
                            lastWall = inst
                            wallCount = wallCount + 1
                        end
                    end
                end
            end
        end
    end
    return nil
end

--// Visuals System: World, Sky, Materials, Chams, Third Person, Viewmodel
local function captureProps(inst, propNames)
    local out = {}
    for _, p in ipairs(propNames) do
        local ok, val = pcall(function()
            return inst[p]
        end)
        if ok then
            out[p] = val
        end
    end
    return out
end

local function restoreProps(inst, saved)
    if not inst or not inst.Parent or type(saved) ~= "table" then
        return
    end
    for p, val in pairs(saved) do
        pcall(function()
            inst[p] = val
        end)
    end
end

local function ensureVisualBackupFolder()
    if Runtime.VisualBackupFolder and Runtime.VisualBackupFolder.Parent then
        return Runtime.VisualBackupFolder
    end
    local f = Instance.new("Folder")
    f.Name = "CoolHub_VisualBackups"
    f.Parent = ReplicatedStorage
    Runtime.VisualBackupFolder = f
    return f
end

local function getVisualGroupConfig(group)
    if group == "Enemy" then
        return {
            MatEnabled = State.EnemyMatEnabled,
            Material = State.EnemyMaterial,
            Color = State.EnemyColor,
            ChamsEnabled = State.EnemyChamsEnabled,
            ChamsWall = State.EnemyChamsWall,
            ChamsFill = State.EnemyChamsFill,
            ChamsOutline = State.EnemyChamsOutline,
            ChamsTransp = State.EnemyChamsTransp,
        }
    elseif group == "Team" then
        return {
            MatEnabled = State.TeamMatEnabled,
            Material = State.TeamMaterial,
            Color = State.TeamColor,
            ChamsEnabled = State.TeamChamsEnabled,
            ChamsWall = State.TeamChamsWall,
            ChamsFill = State.TeamChamsFill,
            ChamsOutline = State.TeamChamsOutline,
            ChamsTransp = State.TeamChamsTransp,
        }
    else
        return {
            MatEnabled = State.LocalMatEnabled,
            Material = State.LocalMaterial,
            Color = State.LocalColor,
            ChamsEnabled = State.LocalChamsEnabled,
            ChamsWall = false,
            ChamsFill = State.LocalChamsFill,
            ChamsOutline = State.LocalChamsOutline,
            ChamsTransp = State.LocalChamsTransp,
        }
    end
end

local function restoreModelVisuals(model)
    for part, backup in pairs(Runtime.VisualPartBackups) do
        if backup.Owner == model or not part.Parent then
            if part.Parent then
                pcall(function()
                    part.Material = backup.Material
                    part.Color = backup.Color
                    if backup.Transparency ~= nil then
                        part.Transparency = backup.Transparency
                    end
                    part.LocalTransparencyModifier = 0
                end)
            end
            Runtime.VisualPartBackups[part] = nil
        end
    end

    for sa, info in pairs(Runtime.VisualSABackups) do
        if info.Owner == model then
            if sa and sa.Parent and info.OrigParent and info.OrigParent.Parent then
                pcall(function()
                    sa.Parent = info.OrigParent
                end)
            end
            Runtime.VisualSABackups[sa] = nil
        end
    end

    local hl = Runtime.VisualHighlights[model]
    if hl then
        pcall(function()
            hl:Destroy()
        end)
        Runtime.VisualHighlights[model] = nil
    end

    Runtime.VisualAppliedModels[model] = nil
end

local function applyModelMaterialAndChams(model, cfg, forceTransp)
    if not model or not model.Parent then
        return
    end
    local matEnum = Enum.Material[cfg.Material] or Enum.Material.ForceField
    local backupFolder = nil

    if cfg.MatEnabled or (forceTransp ~= nil and forceTransp > 0.01) then
        for _, desc in ipairs(model:GetDescendants()) do
            if desc:IsA("BasePart") then
                local existing = Runtime.VisualPartBackups[desc]
                local baseTransp = existing and existing.Transparency or desc.Transparency
                if desc.Name ~= "HumanoidRootPart" and baseTransp < 0.98 then
                    if not existing then
                        Runtime.VisualPartBackups[desc] = {
                            Owner = model,
                            Material = desc.Material,
                            Color = desc.Color,
                            Transparency = desc.Transparency,
                        }
                        existing = Runtime.VisualPartBackups[desc]
                    end
                    if cfg.MatEnabled then
                        pcall(function()
                            desc.Material = matEnum
                            desc.Color = cfg.Color
                        end)
                    else
                        pcall(function()
                            desc.Material = existing.Material
                            desc.Color = existing.Color
                        end)
                    end
                    if forceTransp ~= nil then
                        pcall(function()
                            desc.Transparency = math.clamp(math.max(existing.Transparency, forceTransp), 0, 0.95)
                        end)
                    end
                end
            elseif cfg.MatEnabled and desc:IsA("SurfaceAppearance") then
                local p = desc.Parent
                if p and p:IsA("BasePart") then
                    if not Runtime.VisualSABackups[desc] then
                        Runtime.VisualSABackups[desc] = { Owner = model, OrigParent = p }
                    end
                    backupFolder = backupFolder or ensureVisualBackupFolder()
                    pcall(function()
                        desc.Parent = backupFolder
                    end)
                end
            end
        end
        if not cfg.MatEnabled then
            for sa, info in pairs(Runtime.VisualSABackups) do
                if info.Owner == model and sa and sa.Parent and info.OrigParent and info.OrigParent.Parent then
                    pcall(function()
                        sa.Parent = info.OrigParent
                    end)
                    Runtime.VisualSABackups[sa] = nil
                end
            end
        end
    else
        for part, backup in pairs(Runtime.VisualPartBackups) do
            if backup.Owner == model and part.Parent then
                pcall(function()
                    part.Material = backup.Material
                    part.Color = backup.Color
                    if backup.Transparency ~= nil then
                        part.Transparency = backup.Transparency
                    end
                end)
                Runtime.VisualPartBackups[part] = nil
            end
        end
        for sa, info in pairs(Runtime.VisualSABackups) do
            if info.Owner == model and sa and sa.Parent and info.OrigParent and info.OrigParent.Parent then
                pcall(function()
                    sa.Parent = info.OrigParent
                end)
                Runtime.VisualSABackups[sa] = nil
            end
        end
    end

    if cfg.ChamsEnabled then
        local hl = Runtime.VisualHighlights[model]
        if not hl or not hl.Parent then
            hl = model:FindFirstChild("CoolHub_Chams")
            if not hl then
                hl = Instance.new("Highlight")
                hl.Name = "CoolHub_Chams"
                hl.Parent = model
            end
            Runtime.VisualHighlights[model] = hl
        end
        pcall(function()
            hl.Adornee = model
            hl.FillColor = cfg.ChamsFill
            hl.FillTransparency = math.clamp(cfg.ChamsTransp or 0.45, 0, 1)
            hl.OutlineColor = cfg.ChamsOutline
            hl.OutlineTransparency = 0
            hl.DepthMode = cfg.ChamsWall and Enum.HighlightDepthMode.AlwaysOnTop or Enum.HighlightDepthMode.Occluded
            hl.Enabled = true
        end)
    elseif Runtime.VisualHighlights[model] then
        pcall(function()
            Runtime.VisualHighlights[model]:Destroy()
        end)
        Runtime.VisualHighlights[model] = nil
    end

    Runtime.VisualAppliedModels[model] = true
end

local function restoreWorldVisuals()
    if Runtime.VisualOrigLighting then
        restoreProps(Lighting, Runtime.VisualOrigLighting)
        Runtime.VisualOrigLighting = nil
    end
    if Runtime.VisualLastSky and Runtime.VisualOrigSky then
        restoreProps(Runtime.VisualLastSky, Runtime.VisualOrigSky)
    end
    Runtime.VisualOrigSky = nil
    Runtime.VisualLastSky = nil

    if Runtime.VisualLastAtmos and Runtime.VisualOrigAtmos then
        restoreProps(Runtime.VisualLastAtmos, Runtime.VisualOrigAtmos)
    end
    Runtime.VisualOrigAtmos = nil
    Runtime.VisualLastAtmos = nil

    if Runtime.VisualCreatedAtmos then
        pcall(function()
            Runtime.VisualCreatedAtmos:Destroy()
        end)
        Runtime.VisualCreatedAtmos = nil
    end

    if Runtime.VisualLastCC and Runtime.VisualOrigCC then
        restoreProps(Runtime.VisualLastCC, Runtime.VisualOrigCC)
    end
    Runtime.VisualOrigCC = nil
    Runtime.VisualLastCC = nil

    if Runtime.VisualCreatedCC then
        pcall(function()
            Runtime.VisualCreatedCC:Destroy()
        end)
        Runtime.VisualCreatedCC = nil
    end
end

local function applyWorldVisuals()
    local sky = Lighting:FindFirstChildOfClass("Sky")
    if sky ~= Runtime.VisualLastSky then
        if Runtime.VisualLastSky and Runtime.VisualOrigSky then
            restoreProps(Runtime.VisualLastSky, Runtime.VisualOrigSky)
        end
        Runtime.VisualLastSky = sky
        Runtime.VisualOrigSky = sky and captureProps(sky, { "SkyboxBk", "SkyboxDn", "SkyboxFt", "SkyboxLf", "SkyboxRt", "SkyboxUp", "CelestialBodiesShown" }) or nil
    end

    local atmos = Lighting:FindFirstChildOfClass("Atmosphere")
    if atmos and atmos ~= Runtime.VisualCreatedAtmos and atmos ~= Runtime.VisualLastAtmos then
        if Runtime.VisualLastAtmos and Runtime.VisualOrigAtmos then
            restoreProps(Runtime.VisualLastAtmos, Runtime.VisualOrigAtmos)
        end
        Runtime.VisualLastAtmos = atmos
        Runtime.VisualOrigAtmos = captureProps(atmos, { "Color", "Decay", "Density", "Haze", "Glare" })
    end

    local cc = Lighting:FindFirstChildOfClass("ColorCorrectionEffect")
    if cc and cc ~= Runtime.VisualCreatedCC and cc ~= Runtime.VisualLastCC then
        if Runtime.VisualLastCC and Runtime.VisualOrigCC then
            restoreProps(Runtime.VisualLastCC, Runtime.VisualOrigCC)
        end
        Runtime.VisualLastCC = cc
        Runtime.VisualOrigCC = captureProps(cc, { "TintColor", "Saturation", "Enabled" })
    end

    local anyWorld = State.SkyColorEnabled
        or State.AmbientEnabled
        or State.FogEnabled
        or State.NoFog
        or State.TimeEnabled
        or State.Fullbright
        or State.TintEnabled
        or math.abs(State.Saturation or 0) > 0.01

    if not anyWorld then
        restoreWorldVisuals()
        return
    end

    if not Runtime.VisualOrigLighting then
        Runtime.VisualOrigLighting = captureProps(Lighting, {
            "Ambient", "OutdoorAmbient", "ColorShift_Top",
            "FogColor", "FogEnd", "ClockTime",
            "Brightness", "GlobalShadows", "ExposureCompensation",
        })
    end
    local origL = Runtime.VisualOrigLighting

    Lighting.Ambient = State.AmbientEnabled and State.AmbientColor or origL.Ambient
    Lighting.OutdoorAmbient = State.AmbientEnabled and State.AmbientColor or origL.OutdoorAmbient
    Lighting.ColorShift_Top = State.SkyColorEnabled and State.SkyColor or origL.ColorShift_Top
    Lighting.ClockTime = State.TimeEnabled and State.ClockTime or origL.ClockTime
    Lighting.Brightness = State.Fullbright and 3.5 or origL.Brightness
    Lighting.GlobalShadows = (not State.Fullbright) and origL.GlobalShadows or false
    Lighting.ExposureCompensation = State.Fullbright and 0.3 or origL.ExposureCompensation

    if State.NoFog then
        Lighting.FogEnd = 100000
    elseif State.FogEnabled then
        Lighting.FogColor = State.FogColor
        Lighting.FogEnd = State.FogEnd
    else
        Lighting.FogColor = origL.FogColor
        Lighting.FogEnd = origL.FogEnd
    end

    if sky then
        if State.SkyColorEnabled then
            sky.SkyboxBk = ""
            sky.SkyboxDn = ""
            sky.SkyboxFt = ""
            sky.SkyboxLf = ""
            sky.SkyboxRt = ""
            sky.SkyboxUp = ""
            sky.CelestialBodiesShown = false
        elseif Runtime.VisualOrigSky then
            restoreProps(sky, Runtime.VisualOrigSky)
        end
    end

    local targetAtmos = Runtime.VisualLastAtmos or Runtime.VisualCreatedAtmos
    if (State.SkyColorEnabled or State.NoFog) and not targetAtmos then
        local a = Instance.new("Atmosphere")
        a.Name = "CoolHub_Atmosphere"
        a.Parent = Lighting
        Runtime.VisualCreatedAtmos = a
        targetAtmos = a
    end
    if targetAtmos and targetAtmos.Parent then
        local origA = Runtime.VisualOrigAtmos
        if State.SkyColorEnabled then
            targetAtmos.Color = State.SkyColor
            targetAtmos.Decay = State.SkyColor
            targetAtmos.Haze = State.NoFog and 0 or math.max(origA and origA.Haze or 0, 3.0)
            targetAtmos.Density = State.NoFog and 0 or math.max(origA and origA.Density or 0.25, 0.35)
        elseif State.NoFog then
            if origA then
                targetAtmos.Color = origA.Color
                targetAtmos.Decay = origA.Decay
            end
            targetAtmos.Haze = 0
            targetAtmos.Density = 0
        elseif origA then
            restoreProps(targetAtmos, origA)
        elseif targetAtmos == Runtime.VisualCreatedAtmos then
            targetAtmos:Destroy()
            Runtime.VisualCreatedAtmos = nil
        end
    end

    local wantCC = State.TintEnabled or math.abs(State.Saturation or 0) > 0.01
    local targetCC = Runtime.VisualLastCC or Runtime.VisualCreatedCC
    if wantCC and not targetCC then
        local c = Instance.new("ColorCorrectionEffect")
        c.Name = "CoolHub_ColorCorrection"
        c.Parent = Lighting
        Runtime.VisualCreatedCC = c
        targetCC = c
    end
    if targetCC and targetCC.Parent then
        local origC = Runtime.VisualOrigCC
        if wantCC then
            targetCC.Enabled = true
            targetCC.TintColor = State.TintEnabled and State.TintColor or (origC and origC.TintColor or Color3.new(1, 1, 1))
            targetCC.Saturation = (math.abs(State.Saturation or 0) > 0.01) and State.Saturation or (origC and origC.Saturation or 0)
        elseif origC then
            restoreProps(targetCC, origC)
        elseif targetCC == Runtime.VisualCreatedCC then
            targetCC:Destroy()
            Runtime.VisualCreatedCC = nil
        end
    end
end

local function restoreFirstPersonCharacter(localChar)
    if LocalPlayer then
        pcall(function()
            LocalPlayer.CameraMinZoomDistance = 0.5
            LocalPlayer.CameraMaxZoomDistance = 0.5
            LocalPlayer.CameraMode = Enum.CameraMode.LockFirstPerson
        end)
    end
    if CameraController and type(CameraController.setPerspective) == "function" and not State.MenuOpen then
        task.spawn(pcall, CameraController.setPerspective, true, false)
    end
    if localChar and localChar.Parent then
        for _, desc in ipairs(localChar:GetDescendants()) do
            if (desc:IsA("BasePart") or desc:IsA("Decal")) and not desc:FindFirstAncestorOfClass("Tool") then
                pcall(function()
                    desc.LocalTransparencyModifier = 1
                end)
            end
        end
    end
end

local function restoreAllVisuals()
    restoreWorldVisuals()

    for _, part in ipairs(Runtime.HiddenViewmodelParts) do
        if part and part.Parent then
            pcall(function()
                part.LocalTransparencyModifier = 0
            end)
        end
    end
    table.clear(Runtime.HiddenViewmodelParts)

    local copied = {}
    for m in pairs(Runtime.VisualAppliedModels) do
        table.insert(copied, m)
    end
    for _, m in ipairs(copied) do
        restoreModelVisuals(m)
    end

    if Runtime.VisualBackupFolder then
        pcall(function()
            Runtime.VisualBackupFolder:Destroy()
        end)
        Runtime.VisualBackupFolder = nil
    end

    if Runtime.NeedRestoreFirstPerson or Runtime.LastThirdPersonActive then
        Runtime.NeedRestoreFirstPerson = false
        Runtime.LastThirdPersonActive = false
        local localChar = getLocalCharacterModel()
        if isModelAlive(localChar) then
            restoreFirstPersonCharacter(localChar)
        end
    end
end

local function stepVisuals(dt)
    applyWorldVisuals()

    local cam = Workspace.CurrentCamera
    local localChar = getLocalCharacterModel()
    local isOwnGameplay = (
        cam ~= nil
        and cam.CameraType == Enum.CameraType.Custom
        and localChar ~= nil
        and isModelAlive(localChar)
        and cam.CameraSubject ~= nil
        and cam.CameraSubject:IsDescendantOf(localChar)
    )

    -- Third-person visibility sync
    for _, part in ipairs(Runtime.HiddenViewmodelParts) do
        if part and part.Parent then
            pcall(function()
                part.LocalTransparencyModifier = 0
            end)
        end
    end
    table.clear(Runtime.HiddenViewmodelParts)

    local tpNow = State.ThirdPersonEnabled == true and isOwnGameplay
    if tpNow then
        Runtime.LastThirdPersonActive = true
        if LocalPlayer.CameraMode ~= Enum.CameraMode.Classic then
            LocalPlayer.CameraMode = Enum.CameraMode.Classic
            Runtime.NeedRestoreFirstPerson = true
        end
        for _, desc in ipairs(localChar:GetDescendants()) do
            if (desc:IsA("BasePart") or desc:IsA("Decal")) and not desc:FindFirstAncestorOfClass("Tool") then
                if desc:IsA("Decal") or (desc.Name ~= "HumanoidRootPart" and desc.Transparency < 0.98) then
                    desc.LocalTransparencyModifier = 0
                end
            end
        end
        for _, child in ipairs(cam:GetChildren()) do
            if child:IsA("Model") then
                for _, desc in ipairs(child:GetDescendants()) do
                    if desc:IsA("BasePart") or desc:IsA("Decal") then
                        desc.LocalTransparencyModifier = 1
                        table.insert(Runtime.HiddenViewmodelParts, desc)
                    end
                end
            end
        end
    elseif Runtime.NeedRestoreFirstPerson or Runtime.LastThirdPersonActive then
        Runtime.NeedRestoreFirstPerson = false
        Runtime.LastThirdPersonActive = false
        if isModelAlive(localChar) then
            restoreFirstPersonCharacter(localChar)
        end
    end

    -- Periodic sync for Player & Viewmodel Materials / Chams
    local now = os.clock()
    if (now - (Runtime.LastVisualScanAt or 0)) < 0.12 then
        return
    end
    Runtime.LastVisualScanAt = now

    local activeModels = {}

    if localChar and isModelAlive(localChar) then
        local localCfg = getVisualGroupConfig("Local")
        if localCfg.MatEnabled or localCfg.ChamsEnabled then
            activeModels[localChar] = true
            applyModelMaterialAndChams(localChar, localCfg, nil)
        elseif Runtime.VisualAppliedModels[localChar] then
            restoreModelVisuals(localChar)
        end
    end

    local enemyCfg = getVisualGroupConfig("Enemy")
    local teamCfg = getVisualGroupConfig("Team")
    if enemyCfg.MatEnabled or enemyCfg.ChamsEnabled or teamCfg.MatEnabled or teamCfg.ChamsEnabled then
        local participants = collectTargets(true, false, false)
        for _, entry in ipairs(participants) do
            local m = entry.Model
            local cfg = entry.IsEnemy and enemyCfg or teamCfg
            if m and (cfg.MatEnabled or cfg.ChamsEnabled) then
                activeModels[m] = true
                applyModelMaterialAndChams(m, cfg, nil)
            elseif m and Runtime.VisualAppliedModels[m] then
                restoreModelVisuals(m)
            end
        end
    end

    if cam and not (State.ThirdPersonEnabled and isOwnGameplay) and (State.ViewmodelMatEnabled or (State.ViewmodelTransp or 0) > 0.01) then
        local vmCfg = {
            MatEnabled = State.ViewmodelMatEnabled,
            Material = State.ViewmodelMaterial,
            Color = State.ViewmodelColor,
            ChamsEnabled = false,
        }
        for _, child in ipairs(cam:GetChildren()) do
            if child:IsA("Model") then
                activeModels[child] = true
                applyModelMaterialAndChams(child, vmCfg, State.ViewmodelTransp or 0)
            end
        end
    end

    local toRestore = {}
    for m in pairs(Runtime.VisualAppliedModels) do
        if not activeModels[m] then
            table.insert(toRestore, m)
        end
    end
    for _, m in ipairs(toRestore) do
        restoreModelVisuals(m)
    end
end

local function stepOtherFeatures(dt)
    local cam = Workspace.CurrentCamera
    stepVisuals(dt)

    -- No Flashblind
    if State.NoFlash and FlashEffect and FlashEffect.IsFlashed and FlashEffect.CancelFlash then
        local ok, flashed = pcall(FlashEffect.IsFlashed)
        if ok and flashed then
            pcall(FlashEffect.CancelFlash)
        end
    end

    -- No Smoke (cleanup any residual smoke folders)
    if State.NoSmoke then
        local debris = Workspace:FindFirstChild("Debris")
        if debris and debris:FindFirstChildWhichIsA("Folder") then
            for _, child in ipairs(debris:GetChildren()) do
                if string.sub(child.Name, 1, 11) == "VoxelSmoke_" then
                    clearActiveSmokes()
                    break
                end
            end
        end
    end

    -- Triggerbot
    if isTriggerbotActive() and cam then
        local buyBlocked = Workspace:GetAttribute("GameState") == "Buy Period"
            or (GameState and GameState.GetState and GameState.GetState() == "Buy Period")
        if not buyBlocked and isModelAlive(getLocalCharacterModel()) then
            local hitTarget = checkCrosshairTarget(cam)
            if not hitTarget and State.TriggerWithSilent and State.SilentAimEnabled and State.HooksActive then
                local sEntry = findBestTarget({
                    FOV = State.SilentAimFOV,
                    TargetPart = State.SilentAimTargetPart,
                    TeamCheck = State.TriggerbotTeamCheck or State.SilentAimTeamCheck,
                    VisibleCheck = State.SilentAimVisibleCheck,
                    MultiPoint = State.SilentAimMultiPoint,
                    BodyFallback = State.SilentAimBodyFallback,
                    Wallbang = State.SilentAimWallbang,
                    WallbangMode = State.SilentAimWallbangMode,
                    TargetZombies = State.TriggerbotZombies or State.SilentAimTargetZombies,
                })
                if sEntry then
                    hitTarget = sEntry.Model
                end
            end
            local now = os.clock()
            if hitTarget then
                if Runtime.TriggerHoverSince == 0 then
                    Runtime.TriggerHoverSince = now
                end
                if (now - Runtime.TriggerHoverSince) * 1000 >= State.TriggerbotDelayMs and (now - Runtime.LastTriggerShot) >= 0.09 then
                    Runtime.LastTriggerShot = now
                    if type(mouse1press) == "function" and type(mouse1release) == "function" then
                        task.spawn(function()
                            pcall(mouse1press)
                            task.wait(0.025)
                            pcall(mouse1release)
                        end)
                    end
                end
            else
                Runtime.TriggerHoverSince = 0
            end
        else
            Runtime.TriggerHoverSince = 0
        end
    else
        Runtime.TriggerHoverSince = 0
    end

    -- FOV Circles
    if HAS_DRAWING and cam then
        local center = cam.ViewportSize * 0.5
        if Runtime.FOVCircleAim then
            Runtime.FOVCircleAim.Position = center
            Runtime.FOVCircleAim.Radius = State.AimbotFOV
            Runtime.FOVCircleAim.Color = State.AimbotFOVColor
            Runtime.FOVCircleAim.Visible = State.AimbotEnabled and State.AimbotShowFOV
        end
        if Runtime.FOVCircleSilent then
            Runtime.FOVCircleSilent.Position = center
            Runtime.FOVCircleSilent.Radius = State.SilentAimFOV
            Runtime.FOVCircleSilent.Color = State.SilentAimFOVColor
            Runtime.FOVCircleSilent.Visible = State.SilentAimEnabled and State.SilentAimShowFOV
        end
    end
end

--// Menu Lock Integration
local function isWindUIMenuVisible()
    local win = Runtime.Window
    if not win or State.Unloaded then
        return false
    end
    if win.Closed == true then
        return false
    end
    local main = win.UIElements and win.UIElements.Main
    if main and typeof(main) == "Instance" then
        if main.Visible == false then
            return false
        end
        if main.AbsoluteSize.Y <= 24 then
            return false
        end
    end
    return true
end

local function ensureMenuModalButton()
    if Runtime.ModalCaptureButton and Runtime.ModalCaptureButton.Parent then
        return Runtime.ModalCaptureButton
    end
    local win = Runtime.Window
    local main = win and win.UIElements and win.UIElements.Main
    if not main or typeof(main) ~= "Instance" then
        return nil
    end
    local ok, btn = pcall(function()
        local b = Instance.new("TextButton")
        b.Name = "CoolHub_MouseModal"
        b.Text = ""
        b.BackgroundTransparency = 1
        b.BorderSizePixel = 0
        b.Size = UDim2.fromOffset(1, 1)
        b.Position = UDim2.fromOffset(0, 0)
        b.Active = false
        b.Selectable = false
        b.Modal = true
        b.Visible = State.MenuOpen == true
        b.Parent = main
        return b
    end)
    if ok and btn then
        Runtime.ModalCaptureButton = btn
        return btn
    end
    return nil
end

local function syncMenuMouseLock(isOpen)
    local wantOpen = (isOpen == true)
    local wasOpen = Runtime.LastSyncedMenuOpen
    State.MenuOpen = wantOpen
    Runtime.LastSyncedMenuOpen = wantOpen

    if wantOpen and wasOpen ~= true then
        Runtime.SavedMouseBehavior = UserInputService.MouseBehavior
        Runtime.SavedMouseIconEnabled = UserInputService.MouseIconEnabled
    end

    local modalBtn = ensureMenuModalButton()
    if modalBtn then
        pcall(function()
            modalBtn.Modal = wantOpen
            modalBtn.Visible = wantOpen
        end)
    end

    if wantOpen then
        UserInputService.MouseBehavior = Enum.MouseBehavior.Default
        UserInputService.MouseIconEnabled = true
        if CameraController and type(CameraController.setForceLockOverride) == "function" then
            task.spawn(pcall, CameraController.setForceLockOverride, "CoolHubMenu", true)
        end
    else
        if CameraController and type(CameraController.setForceLockOverride) == "function" then
            task.spawn(function()
                pcall(CameraController.setForceLockOverride, "CoolHubMenu", false)
                task.wait()
                if State.MenuOpen or State.Unloaded then
                    return
                end
                local gameWantsUnlocked = false
                if type(CameraController.isForceLockOverrideActive) == "function" then
                    local ok, active = pcall(CameraController.isForceLockOverrideActive)
                    if ok and active then
                        gameWantsUnlocked = true
                    end
                end
                if not gameWantsUnlocked then
                    local targetBehavior = Runtime.SavedMouseBehavior
                    if targetBehavior ~= Enum.MouseBehavior.LockCenter and targetBehavior ~= Enum.MouseBehavior.Default then
                        targetBehavior = Enum.MouseBehavior.LockCenter
                    end
                    if isModelAlive(getLocalCharacterModel()) and Runtime.SavedMouseBehavior == Enum.MouseBehavior.Default then
                        -- Check if game menu/buy UI is closed; if so lock cursor back to center
                        local playerGui = LocalPlayer and LocalPlayer:FindFirstChild("PlayerGui")
                        local cp = playerGui and playerGui:FindFirstChild("MainGui") and playerGui.MainGui:FindFirstChild("CameraPerspective")
                        if not cp or not cp.Visible then
                            targetBehavior = Enum.MouseBehavior.LockCenter
                        end
                    end
                    UserInputService.MouseBehavior = targetBehavior or Enum.MouseBehavior.LockCenter
                    UserInputService.MouseIconEnabled = (targetBehavior == Enum.MouseBehavior.Default)
                        and (Runtime.SavedMouseIconEnabled == true)
                        or false
                end
            end)
        else
            UserInputService.MouseBehavior = Runtime.SavedMouseBehavior or Enum.MouseBehavior.Default
            UserInputService.MouseIconEnabled = Runtime.SavedMouseIconEnabled == true
        end
    end
end

--// Config Save / Load System
local CONFIG_FOLDER = "CoolHub"
local CONFIG_SUBFOLDER = "CoolHub/Configs"
local CONFIG_EXCLUDED_KEYS = {
    Unloaded = true,
    HooksActive = true,
    MenuOpen = true,
}

local function hasConfigFS()
    return type(writefile) == "function"
        and type(readfile) == "function"
        and type(isfile) == "function"
        and type(isfolder) == "function"
        and type(makefolder) == "function"
end

local function ensureConfigFolder()
    if not hasConfigFS() then
        return false
    end
    local ok = pcall(function()
        if not isfolder(CONFIG_FOLDER) then
            makefolder(CONFIG_FOLDER)
        end
        if not isfolder(CONFIG_SUBFOLDER) then
            makefolder(CONFIG_SUBFOLDER)
        end
    end)
    return ok
end

local function sanitizeConfigName(name)
    if type(name) ~= "string" then
        return "default"
    end
    local trimmed = name:gsub("^%s+", ""):gsub("%s+$", ""):gsub("[^%w%-%._]", "_")
    if trimmed == "" then
        return "default"
    end
    return trimmed
end

local function getConfigPath(name)
    return CONFIG_SUBFOLDER .. "/" .. sanitizeConfigName(name) .. ".json"
end

local function encodeConfigValue(v)
    local t = typeof(v)
    if t == "boolean" or t == "number" or t == "string" then
        return v
    elseif t == "Color3" then
        return { __type = "Color3", r = v.R, g = v.G, b = v.B }
    elseif t == "EnumItem" and v.EnumType == Enum.KeyCode then
        return { __type = "KeyCode", name = v.Name }
    elseif t == "table" then
        local out = {}
        for k, sub in pairs(v) do
            if type(k) == "string" or type(k) == "number" then
                local enc = encodeConfigValue(sub)
                if enc ~= nil then
                    out[k] = enc
                end
            end
        end
        return out
    end
    return nil
end

local function decodeConfigValue(v, existing)
    if type(v) == "table" then
        if v.__type == "Color3" and type(v.r) == "number" and type(v.g) == "number" and type(v.b) == "number" then
            return Color3.new(v.r, v.g, v.b)
        elseif v.__type == "KeyCode" and type(v.name) == "string" then
            if Enum.KeyCode[v.name] then
                return Enum.KeyCode[v.name]
            end
            return v.name
        else
            local out = {}
            for k, sub in pairs(v) do
                out[k] = decodeConfigValue(sub, nil)
            end
            return out
        end
    elseif typeof(existing) == "EnumItem" and type(v) == "string" and Enum.KeyCode[v] then
        return Enum.KeyCode[v]
    end
    return v
end

local function syncKeybindsIntoState()
    local map = {
        { kb = Runtime.ThirdPersonKeybind, stateKey = "ThirdPersonKey" },
        { kb = Runtime.AimKeybind, stateKey = "AimbotKey" },
        { kb = Runtime.TriggerKeybind, stateKey = "TriggerbotKey" },
    }
    for _, item in ipairs(map) do
        if item.kb and type(item.kb.Value) == "string" and item.kb.Value ~= "" then
            if Enum.KeyCode[item.kb.Value] then
                State[item.stateKey] = Enum.KeyCode[item.kb.Value]
            else
                State[item.stateKey] = item.kb.Value
            end
        end
    end
end

local function listConfigNames()
    local names = {}
    if not ensureConfigFolder() or type(listfiles) ~= "function" then
        return { "default" }
    end
    local ok, files = pcall(listfiles, CONFIG_SUBFOLDER)
    if ok and type(files) == "table" then
        for _, path in ipairs(files) do
            if type(path) == "string" then
                local base = path:match("([^/\\]+)%.json$")
                if base and base ~= "" then
                    table.insert(names, base)
                end
            end
        end
    end
    table.sort(names)
    if #names == 0 then
        table.insert(names, "default")
    end
    return names
end

local function applyUIControlsFromState()
    local deferredSkinKeys = { SelectedSkinName = true, SelectedKnifeSkin = true, SelectedGloveSkin = true }
    for key, rec in pairs(Runtime.UIControls) do
        if not deferredSkinKeys[key] and State[key] ~= nil and rec and rec.Element then
            local el = rec.Element
            local val = State[key]
            if rec.Kind == "Dropdown" and type(el.Select) == "function" then
                pcall(el.Select, el, val)
            elseif rec.Kind == "Keybind" and type(el.Set) == "function" then
                local kn = typeof(val) == "EnumItem" and val.Name or tostring(val)
                pcall(el.Set, el, kn)
            elseif type(el.Set) == "function" then
                pcall(el.Set, el, val)
            end
        end
    end

    if Runtime.MenuKeybind and type(State.MenuKeyStr) == "string" and Runtime.MenuKeybind.Set then
        pcall(Runtime.MenuKeybind.Set, Runtime.MenuKeybind, State.MenuKeyStr)
    end
    if Runtime.Window and type(State.MenuKeyStr) == "string" and Enum.KeyCode[State.MenuKeyStr] and Runtime.Window.SetToggleKey then
        pcall(Runtime.Window.SetToggleKey, Runtime.Window, Enum.KeyCode[State.MenuKeyStr])
        Runtime.LastMenuKeyStr = State.MenuKeyStr
    end

    for _, skinKey in ipairs({ "SelectedSkinName", "SelectedKnifeSkin", "SelectedGloveSkin" }) do
        local rec = Runtime.UIControls[skinKey]
        if rec and rec.Element and type(rec.Element.Select) == "function" and State[skinKey] ~= nil then
            pcall(rec.Element.Select, rec.Element, State[skinKey])
        end
    end

    applyWorldVisuals()
    Runtime.LastVisualScanAt = 0
    stepVisuals(0)
    if State.NoSmoke then
        clearActiveSmokes()
    end
    if not State.AutoSprintEnabled and CharacterController and CharacterController.sprint then
        task.spawn(pcall, CharacterController.sprint, false)
    end
end

local function saveConfigToFile(name)
    if not ensureConfigFolder() then
        return false, "File API unavailable"
    end
    syncKeybindsIntoState()
    if Runtime.MenuKeybind and type(Runtime.MenuKeybind.Value) == "string" and Runtime.MenuKeybind.Value ~= "" then
        State.MenuKeyStr = Runtime.MenuKeybind.Value
    end
    local payload = {}
    for k, v in pairs(State) do
        if not CONFIG_EXCLUDED_KEYS[k] then
            local enc = encodeConfigValue(v)
            if enc ~= nil then
                payload[k] = enc
            end
        end
    end
    local okEnc, jsonStr = pcall(HttpService.JSONEncode, HttpService, payload)
    if not okEnc or type(jsonStr) ~= "string" then
        return false, "JSON encode failed"
    end
    local path = getConfigPath(name)
    local okWr, errWr = pcall(writefile, path, jsonStr)
    if not okWr then
        return false, tostring(errWr)
    end
    return true, sanitizeConfigName(name)
end

local function loadConfigFromFile(name)
    if not ensureConfigFolder() then
        return false, "File API unavailable"
    end
    local path = getConfigPath(name)
    if not isfile(path) then
        return false, "Config not found"
    end
    local okRd, raw = pcall(readfile, path)
    if not okRd or type(raw) ~= "string" or raw == "" then
        return false, "Failed to read config"
    end
    local okDec, decoded = pcall(HttpService.JSONDecode, HttpService, raw)
    if not okDec or type(decoded) ~= "table" then
        return false, "Invalid config JSON"
    end
    for k, rawVal in pairs(decoded) do
        if not CONFIG_EXCLUDED_KEYS[k] then
            if k == "MenuKeyStr" and type(rawVal) == "string" then
                State.MenuKeyStr = rawVal
            elseif State[k] ~= nil then
                local val = decodeConfigValue(rawVal, State[k])
                if val ~= nil then
                    State[k] = val
                end
            end
        end
    end
    applyUIControlsFromState()
    return true, sanitizeConfigName(name)
end

local function deleteConfigFile(name)
    if not ensureConfigFolder() or type(delfile) ~= "function" then
        return false, "Delete unavailable"
    end
    local path = getConfigPath(name)
    if not isfile(path) then
        return false, "Config not found"
    end
    local okDel, errDel = pcall(delfile, path)
    if not okDel then
        return false, tostring(errDel)
    end
    return true, sanitizeConfigName(name)
end

local function updateMenuCursor(isMenuVisible)
    local show = HAS_DRAWING and isMenuVisible and State.MenuCursorEnabled and not State.Unloaded
    local pos = show and UserInputService:GetMouseLocation() or nil
    local parts = {
        Runtime.CursorOuterRing,
        Runtime.CursorInnerRing,
        Runtime.CursorCenterOutline,
        Runtime.CursorCenterDot,
    }
    for _, obj in ipairs(parts) do
        if obj then
            if show and pos then
                obj.Position = pos
                obj.Visible = true
            else
                obj.Visible = false
            end
        end
    end
end

--// Unload Everything Cleanly
local function unloadCoolHub()
    if State.Unloaded then
        return
    end
    State.Unloaded = true
    State.HooksActive = false

    pcall(restoreAllVisuals)
    syncMenuMouseLock(false)

    pcall(function()
        RunService:UnbindFromRenderStep("CoolHub_Aimbot")
    end)

    for _, conn in ipairs(Runtime.Connections) do
        pcall(function()
            conn:Disconnect()
        end)
    end
    table.clear(Runtime.Connections)

    for _, pool in pairs(Runtime.ESPPools) do
        destroyESPPool(pool)
    end
    table.clear(Runtime.ESPPools)
    destroySoundAndSpawnDrawings()

    removeDrawing(Runtime.FOVCircleAim)
    removeDrawing(Runtime.FOVCircleSilent)
    removeDrawing(Runtime.WatermarkText)
    removeDrawing(Runtime.CursorOuterRing)
    removeDrawing(Runtime.CursorInnerRing)
    removeDrawing(Runtime.CursorCenterOutline)
    removeDrawing(Runtime.CursorCenterDot)
    Runtime.FOVCircleAim = nil
    Runtime.FOVCircleSilent = nil
    Runtime.WatermarkText = nil
    Runtime.CursorOuterRing = nil
    Runtime.CursorInnerRing = nil
    Runtime.CursorCenterOutline = nil
    Runtime.CursorCenterDot = nil

    if type(restorefunction) == "function" then
        for _, rec in pairs(Runtime.HookOriginals) do
            if rec.fn then
                pcall(restorefunction, rec.fn)
            end
        end
    end

    if Runtime.ModalCaptureButton then
        pcall(function()
            Runtime.ModalCaptureButton:Destroy()
        end)
        Runtime.ModalCaptureButton = nil
    end

    if Runtime.Window and type(Runtime.Window.Destroy) == "function" then
        pcall(function()
            Runtime.Window:Destroy()
        end)
    end
end

if typeof(getgenv) == "function" then
    getgenv().__CoolHubUnload = unloadCoolHub
end

--// Initialize Drawing Circles & Hooks
if HAS_DRAWING then
    Runtime.FOVCircleAim = newDrawing("Circle", { Visible = false, Filled = false, Thickness = 1.4, NumSides = 64, Radius = State.AimbotFOV, Color = State.AimbotFOVColor, Transparency = 0.85 })
    Runtime.FOVCircleSilent = newDrawing("Circle", { Visible = false, Filled = false, Thickness = 1.4, NumSides = 64, Radius = State.SilentAimFOV, Color = State.SilentAimFOVColor, Transparency = 0.85 })
    Runtime.CursorOuterRing = newDrawing("Circle", { Visible = false, Filled = false, Thickness = 2.4, NumSides = 28, Radius = 10, Color = Color3.new(0, 0, 0), Transparency = 0.85, ZIndex = 998 })
    Runtime.CursorInnerRing = newDrawing("Circle", { Visible = false, Filled = false, Thickness = 1.4, NumSides = 28, Radius = 9, Color = Color3.new(1, 1, 1), Transparency = 0.95, ZIndex = 999 })
    Runtime.CursorCenterOutline = newDrawing("Circle", { Visible = false, Filled = true, NumSides = 16, Radius = 3.2, Color = Color3.new(0, 0, 0), Transparency = 0.9, ZIndex = 1000 })
    Runtime.CursorCenterDot = newDrawing("Circle", { Visible = false, Filled = true, NumSides = 16, Radius = 2.0, Color = Color3.fromRGB(95, 190, 255), Transparency = 1, ZIndex = 1001 })
end

local hooksOk, hookErr = installHooks()

RunService:BindToRenderStep("CoolHub_Aimbot", Enum.RenderPriority.Camera.Value, function(dt)
    if State.Unloaded then
        return
    end
    stepAimbot(dt)
end)

addConnection(RunService.RenderStepped:Connect(function(dt)
    if State.Unloaded then
        return
    end
    local menuVis = false
    if Runtime.Window then
        menuVis = isWindUIMenuVisible()
        if menuVis ~= Runtime.LastSyncedMenuOpen then
            syncMenuMouseLock(menuVis)
        elseif menuVis then
            if UserInputService.MouseBehavior ~= Enum.MouseBehavior.Default then
                UserInputService.MouseBehavior = Enum.MouseBehavior.Default
            end
            if not UserInputService.MouseIconEnabled then
                UserInputService.MouseIconEnabled = true
            end
        end
        if Runtime.MenuKeybind and type(Runtime.MenuKeybind.Value) == "string" and Runtime.MenuKeybind.Value ~= Runtime.LastMenuKeyStr then
            local kEnum = Enum.KeyCode[Runtime.MenuKeybind.Value]
            if kEnum and type(Runtime.Window.SetToggleKey) == "function" then
                Runtime.LastMenuKeyStr = Runtime.MenuKeybind.Value
                pcall(Runtime.Window.SetToggleKey, Runtime.Window, kEnum)
            end
        end
    end
    updateMenuCursor(menuVis)
    updateESP(Workspace.CurrentCamera)
    stepOtherFeatures(dt)
end))

--// Load WindUI & Build Tabs
local WindUI = loadstring(game:HttpGet("https://github.com/Footagesus/WindUI/releases/latest/download/main.lua"))()

local Window = WindUI:CreateWindow({
    Title = "Cool Hub",
    Icon = "crosshair",
    Author = "BloxStrike",
    Folder = "CoolHub",
    Size = UDim2.fromOffset(580, 460),
    Theme = "Dark",
    Transparent = true,
    ToggleKey = Enum.KeyCode.RightShift,
})
Runtime.Window = Window

if type(Window.OnOpen) == "function" then
    pcall(function()
        Window:OnOpen(function()
            syncMenuMouseLock(true)
        end)
    end)
end
if type(Window.OnClose) == "function" then
    pcall(function()
        Window:OnClose(function()
            syncMenuMouseLock(false)
        end)
    end)
end
if type(Window.OnDestroy) == "function" then
    pcall(function()
        Window:OnDestroy(unloadCoolHub)
    end)
end

syncMenuMouseLock(true)

local function regControl(stateKey, kind, elem)
    if stateKey and elem then
        Runtime.UIControls[stateKey] = { Kind = kind, Element = elem }
    end
    return elem
end

--// Tab 1: ESP
local ESPTab = Window:Tab({ Title = "ESP", Icon = "eye" })

local ESPMainSec = ESPTab:Section({ Title = "Players", Opened = true })
regControl("ESPEnabled", "Toggle", ESPMainSec:Toggle({ Title = "Enable", Value = State.ESPEnabled, Callback = function(v) State.ESPEnabled = v end }))
regControl("ESPTeamCheck", "Toggle", ESPMainSec:Toggle({ Title = "Team Check", Value = State.ESPTeamCheck, Callback = function(v) State.ESPTeamCheck = v end }))
regControl("ESPShowTeammates", "Toggle", ESPMainSec:Toggle({ Title = "Show Teammates", Value = State.ESPShowTeammates, Callback = function(v) State.ESPShowTeammates = v end }))
regControl("ESPShowPVS", "Toggle", ESPMainSec:Toggle({ Title = "Show PVS", Value = State.ESPShowPVS, Callback = function(v) State.ESPShowPVS = v end }))
regControl("ESPSoundEnabled", "Toggle", ESPMainSec:Toggle({ Title = "Sound ESP", Value = State.ESPSoundEnabled, Callback = function(v) State.ESPSoundEnabled = v end }))
regControl("RadarReveal", "Toggle", ESPMainSec:Toggle({ Title = "Radar Reveal", Value = State.RadarReveal, Callback = function(v) State.RadarReveal = v end }))
regControl("ESPSoundTeamCheck", "Toggle", ESPMainSec:Toggle({ Title = "Team Sounds", Value = State.ESPSoundTeamCheck, Callback = function(v) State.ESPSoundTeamCheck = v end }))
regControl("ESPSoundDuration", "Slider", ESPMainSec:Slider({ Title = "Sound Duration", Step = 0.2, Value = { Min = 0.6, Max = 4.0, Default = State.ESPSoundDuration }, Callback = function(v) State.ESPSoundDuration = v end }))
regControl("ESPFOWSpawn", "Toggle", ESPMainSec:Toggle({ Title = "FOW Spawn", Value = State.ESPFOWSpawn, Callback = function(v) State.ESPFOWSpawn = v end }))
regControl("ESPZombies", "Toggle", ESPMainSec:Toggle({ Title = "Zombies", Value = State.ESPZombies, Callback = function(v) State.ESPZombies = v end }))
regControl("ESPMaxDistance", "Slider", ESPMainSec:Slider({ Title = "Max Distance", Step = 25, Value = { Min = 100, Max = 1500, Default = State.ESPMaxDistance }, Callback = function(v) State.ESPMaxDistance = v end }))

local ESPVisualSec = ESPTab:Section({ Title = "Elements", Opened = true })
regControl("ESPBox", "Toggle", ESPVisualSec:Toggle({ Title = "Boxes", Value = State.ESPBox, Callback = function(v) State.ESPBox = v end }))
regControl("ESPBoxStyle", "Dropdown", ESPVisualSec:Dropdown({ Title = "Box Style", Values = { "Corner", "Full" }, Value = State.ESPBoxStyle, Multi = false, Callback = function(v) State.ESPBoxStyle = v end }))
regControl("ESPName", "Toggle", ESPVisualSec:Toggle({ Title = "Names", Value = State.ESPName, Callback = function(v) State.ESPName = v end }))
regControl("ESPHealth", "Toggle", ESPVisualSec:Toggle({ Title = "Health Bar", Value = State.ESPHealth, Callback = function(v) State.ESPHealth = v end }))
regControl("ESPDistance", "Toggle", ESPVisualSec:Toggle({ Title = "Distance", Value = State.ESPDistance, Callback = function(v) State.ESPDistance = v end }))
regControl("ESPWeapon", "Toggle", ESPVisualSec:Toggle({ Title = "Weapon", Value = State.ESPWeapon, Callback = function(v) State.ESPWeapon = v end }))
regControl("ESPHeadDot", "Toggle", ESPVisualSec:Toggle({ Title = "Head Dot", Value = State.ESPHeadDot, Callback = function(v) State.ESPHeadDot = v end }))
regControl("ESPSkeleton", "Toggle", ESPVisualSec:Toggle({ Title = "Skeleton", Value = State.ESPSkeleton, Callback = function(v) State.ESPSkeleton = v end }))
regControl("ESPTracers", "Toggle", ESPVisualSec:Toggle({ Title = "Tracers", Value = State.ESPTracers, Callback = function(v) State.ESPTracers = v end }))
regControl("ESPTracerOrigin", "Dropdown", ESPVisualSec:Dropdown({ Title = "Tracer Origin", Values = { "Bottom", "Center", "Top" }, Value = State.ESPTracerOrigin, Multi = false, Callback = function(v) State.ESPTracerOrigin = v end }))
regControl("ESPOffscreenArrows", "Toggle", ESPVisualSec:Toggle({ Title = "Offscreen Arrows", Value = State.ESPOffscreenArrows, Callback = function(v) State.ESPOffscreenArrows = v end }))
regControl("ESPArrowRadius", "Slider", ESPVisualSec:Slider({ Title = "Arrow Radius", Step = 5, Value = { Min = 70, Max = 350, Default = State.ESPArrowRadius }, Callback = function(v) State.ESPArrowRadius = v end }))
regControl("ESPArrowSize", "Slider", ESPVisualSec:Slider({ Title = "Arrow Size", Step = 1, Value = { Min = 8, Max = 26, Default = State.ESPArrowSize }, Callback = function(v) State.ESPArrowSize = v end }))

local ESPColorSec = ESPTab:Section({ Title = "Colors", Opened = false })
regControl("ESPVisibleOverride", "Toggle", ESPColorSec:Toggle({ Title = "Visible Override", Value = State.ESPVisibleOverride, Callback = function(v) State.ESPVisibleOverride = v end }))
regControl("ESPWallbangInfo", "Toggle", ESPColorSec:Toggle({ Title = "Wallbang Tag", Value = State.ESPWallbangInfo, Callback = function(v) State.ESPWallbangInfo = v end }))
regControl("ESPWallbangColor", "Colorpicker", ESPColorSec:Colorpicker({ Title = "Wallbang", Default = State.ESPWallbangColor, Callback = function(c) State.ESPWallbangColor = c end }))
regControl("ESPEnemyColor", "Colorpicker", ESPColorSec:Colorpicker({ Title = "Enemy", Default = State.ESPEnemyColor, Callback = function(c) State.ESPEnemyColor = c end }))
regControl("ESPVisibleColor", "Colorpicker", ESPColorSec:Colorpicker({ Title = "Visible", Default = State.ESPVisibleColor, Callback = function(c) State.ESPVisibleColor = c end }))
regControl("ESPTeammateColor", "Colorpicker", ESPColorSec:Colorpicker({ Title = "Teammate", Default = State.ESPTeammateColor, Callback = function(c) State.ESPTeammateColor = c end }))
regControl("ESPZombieColor", "Colorpicker", ESPColorSec:Colorpicker({ Title = "Zombie", Default = State.ESPZombieColor, Callback = function(c) State.ESPZombieColor = c end }))

--// Tab 2: Visuals
local VisualsTab = Window:Tab({ Title = "Visuals", Icon = "sun" })
local VISUAL_MATERIALS = { "ForceField", "Neon", "SmoothPlastic", "Glass", "Metal", "Foil" }

local CamVisSec = VisualsTab:Section({ Title = "Camera", Opened = true })
regControl("FOVEnabled", "Toggle", CamVisSec:Toggle({ Title = "Custom FOV", Value = State.FOVEnabled, Callback = function(v) State.FOVEnabled = v end }))
regControl("CustomFOV", "Slider", CamVisSec:Slider({ Title = "FOV", Step = 1, Value = { Min = 50, Max = 120, Default = State.CustomFOV }, Callback = function(v) State.CustomFOV = v end }))
regControl("KeepScopeFOV", "Toggle", CamVisSec:Toggle({ Title = "Keep Scope FOV", Value = State.KeepScopeFOV, Callback = function(v) State.KeepScopeFOV = v end }))
local ThirdPersonToggle = regControl("ThirdPersonEnabled", "Toggle", CamVisSec:Toggle({ Title = "Third Person", Value = State.ThirdPersonEnabled, Callback = function(v) State.ThirdPersonEnabled = v end }))
regControl("ThirdPersonDistance", "Slider", CamVisSec:Slider({ Title = "Distance", Step = 0.5, Value = { Min = 4, Max = 16, Default = State.ThirdPersonDistance }, Callback = function(v) State.ThirdPersonDistance = v end }))
Runtime.ThirdPersonKeybind = regControl("ThirdPersonKey", "Keybind", CamVisSec:Keybind({
    Title = "Third Person Key",
    Value = typeof(State.ThirdPersonKey) == "EnumItem" and State.ThirdPersonKey.Name or "V",
    Callback = function()
        if State.Unloaded then
            return
        end
        State.ThirdPersonEnabled = not State.ThirdPersonEnabled
        if ThirdPersonToggle and type(ThirdPersonToggle.Set) == "function" then
            pcall(ThirdPersonToggle.Set, ThirdPersonToggle, State.ThirdPersonEnabled)
        end
    end,
}))

local WorldVisSec = VisualsTab:Section({ Title = "World", Opened = true })
regControl("SkyColorEnabled", "Toggle", WorldVisSec:Toggle({ Title = "Sky Color", Value = State.SkyColorEnabled, Callback = function(v) State.SkyColorEnabled = v; applyWorldVisuals() end }))
regControl("SkyColor", "Colorpicker", WorldVisSec:Colorpicker({ Title = "Sky", Default = State.SkyColor, Callback = function(c) State.SkyColor = c; applyWorldVisuals() end }))
regControl("AmbientEnabled", "Toggle", WorldVisSec:Toggle({ Title = "Ambient Color", Value = State.AmbientEnabled, Callback = function(v) State.AmbientEnabled = v; applyWorldVisuals() end }))
regControl("AmbientColor", "Colorpicker", WorldVisSec:Colorpicker({ Title = "Ambient", Default = State.AmbientColor, Callback = function(c) State.AmbientColor = c; applyWorldVisuals() end }))
regControl("FogEnabled", "Toggle", WorldVisSec:Toggle({ Title = "Fog Color", Value = State.FogEnabled, Callback = function(v) State.FogEnabled = v; applyWorldVisuals() end }))
regControl("FogColor", "Colorpicker", WorldVisSec:Colorpicker({ Title = "Fog", Default = State.FogColor, Callback = function(c) State.FogColor = c; applyWorldVisuals() end }))
regControl("FogEnd", "Slider", WorldVisSec:Slider({ Title = "Fog End", Step = 25, Value = { Min = 50, Max = 2000, Default = State.FogEnd }, Callback = function(v) State.FogEnd = v; applyWorldVisuals() end }))
regControl("NoFog", "Toggle", WorldVisSec:Toggle({ Title = "No Fog", Value = State.NoFog, Callback = function(v) State.NoFog = v; applyWorldVisuals() end }))
regControl("TimeEnabled", "Toggle", WorldVisSec:Toggle({ Title = "Time of Day", Value = State.TimeEnabled, Callback = function(v) State.TimeEnabled = v; applyWorldVisuals() end }))
regControl("ClockTime", "Slider", WorldVisSec:Slider({ Title = "Clock Time", Step = 0.5, Value = { Min = 0, Max = 24, Default = State.ClockTime }, Callback = function(v) State.ClockTime = v; applyWorldVisuals() end }))
regControl("Fullbright", "Toggle", WorldVisSec:Toggle({ Title = "Fullbright", Value = State.Fullbright, Callback = function(v) State.Fullbright = v; applyWorldVisuals() end }))
regControl("TintEnabled", "Toggle", WorldVisSec:Toggle({ Title = "World Tint", Value = State.TintEnabled, Callback = function(v) State.TintEnabled = v; applyWorldVisuals() end }))
regControl("TintColor", "Colorpicker", WorldVisSec:Colorpicker({ Title = "Tint", Default = State.TintColor, Callback = function(c) State.TintColor = c; applyWorldVisuals() end }))
regControl("Saturation", "Slider", WorldVisSec:Slider({ Title = "Saturation", Step = 0.05, Value = { Min = -1, Max = 1, Default = State.Saturation }, Callback = function(v) State.Saturation = v; applyWorldVisuals() end }))

local EnemyVisSec = VisualsTab:Section({ Title = "Enemies", Opened = false })
regControl("EnemyMatEnabled", "Toggle", EnemyVisSec:Toggle({ Title = "Material Override", Value = State.EnemyMatEnabled, Callback = function(v) State.EnemyMatEnabled = v; Runtime.LastVisualScanAt = 0 end }))
regControl("EnemyMaterial", "Dropdown", EnemyVisSec:Dropdown({ Title = "Material", Values = VISUAL_MATERIALS, Value = State.EnemyMaterial, Multi = false, Callback = function(v) State.EnemyMaterial = v; Runtime.LastVisualScanAt = 0 end }))
regControl("EnemyColor", "Colorpicker", EnemyVisSec:Colorpicker({ Title = "Color", Default = State.EnemyColor, Callback = function(c) State.EnemyColor = c; Runtime.LastVisualScanAt = 0 end }))
regControl("EnemyChamsEnabled", "Toggle", EnemyVisSec:Toggle({ Title = "Chams", Value = State.EnemyChamsEnabled, Callback = function(v) State.EnemyChamsEnabled = v; Runtime.LastVisualScanAt = 0 end }))
regControl("EnemyChamsWall", "Toggle", EnemyVisSec:Toggle({ Title = "Through Walls", Value = State.EnemyChamsWall, Callback = function(v) State.EnemyChamsWall = v; Runtime.LastVisualScanAt = 0 end }))
regControl("EnemyChamsFill", "Colorpicker", EnemyVisSec:Colorpicker({ Title = "Fill", Default = State.EnemyChamsFill, Callback = function(c) State.EnemyChamsFill = c; Runtime.LastVisualScanAt = 0 end }))
regControl("EnemyChamsOutline", "Colorpicker", EnemyVisSec:Colorpicker({ Title = "Outline", Default = State.EnemyChamsOutline, Callback = function(c) State.EnemyChamsOutline = c; Runtime.LastVisualScanAt = 0 end }))
regControl("EnemyChamsTransp", "Slider", EnemyVisSec:Slider({ Title = "Alpha", Step = 0.05, Value = { Min = 0, Max = 1, Default = State.EnemyChamsTransp }, Callback = function(v) State.EnemyChamsTransp = v; Runtime.LastVisualScanAt = 0 end }))

local TeamVisSec = VisualsTab:Section({ Title = "Team", Opened = false })
regControl("TeamMatEnabled", "Toggle", TeamVisSec:Toggle({ Title = "Material Override", Value = State.TeamMatEnabled, Callback = function(v) State.TeamMatEnabled = v; Runtime.LastVisualScanAt = 0 end }))
regControl("TeamMaterial", "Dropdown", TeamVisSec:Dropdown({ Title = "Material", Values = VISUAL_MATERIALS, Value = State.TeamMaterial, Multi = false, Callback = function(v) State.TeamMaterial = v; Runtime.LastVisualScanAt = 0 end }))
regControl("TeamColor", "Colorpicker", TeamVisSec:Colorpicker({ Title = "Color", Default = State.TeamColor, Callback = function(c) State.TeamColor = c; Runtime.LastVisualScanAt = 0 end }))
regControl("TeamChamsEnabled", "Toggle", TeamVisSec:Toggle({ Title = "Chams", Value = State.TeamChamsEnabled, Callback = function(v) State.TeamChamsEnabled = v; Runtime.LastVisualScanAt = 0 end }))
regControl("TeamChamsWall", "Toggle", TeamVisSec:Toggle({ Title = "Through Walls", Value = State.TeamChamsWall, Callback = function(v) State.TeamChamsWall = v; Runtime.LastVisualScanAt = 0 end }))
regControl("TeamChamsFill", "Colorpicker", TeamVisSec:Colorpicker({ Title = "Fill", Default = State.TeamChamsFill, Callback = function(c) State.TeamChamsFill = c; Runtime.LastVisualScanAt = 0 end }))
regControl("TeamChamsOutline", "Colorpicker", TeamVisSec:Colorpicker({ Title = "Outline", Default = State.TeamChamsOutline, Callback = function(c) State.TeamChamsOutline = c; Runtime.LastVisualScanAt = 0 end }))
regControl("TeamChamsTransp", "Slider", TeamVisSec:Slider({ Title = "Alpha", Step = 0.05, Value = { Min = 0, Max = 1, Default = State.TeamChamsTransp }, Callback = function(v) State.TeamChamsTransp = v; Runtime.LastVisualScanAt = 0 end }))

local LocalVisSec = VisualsTab:Section({ Title = "Local & Viewmodel", Opened = false })
regControl("LocalMatEnabled", "Toggle", LocalVisSec:Toggle({ Title = "Local Material", Value = State.LocalMatEnabled, Callback = function(v) State.LocalMatEnabled = v; Runtime.LastVisualScanAt = 0 end }))
regControl("LocalMaterial", "Dropdown", LocalVisSec:Dropdown({ Title = "Material", Values = VISUAL_MATERIALS, Value = State.LocalMaterial, Multi = false, Callback = function(v) State.LocalMaterial = v; Runtime.LastVisualScanAt = 0 end }))
regControl("LocalColor", "Colorpicker", LocalVisSec:Colorpicker({ Title = "Color", Default = State.LocalColor, Callback = function(c) State.LocalColor = c; Runtime.LastVisualScanAt = 0 end }))
regControl("LocalChamsEnabled", "Toggle", LocalVisSec:Toggle({ Title = "Local Chams", Value = State.LocalChamsEnabled, Callback = function(v) State.LocalChamsEnabled = v; Runtime.LastVisualScanAt = 0 end }))
regControl("LocalChamsFill", "Colorpicker", LocalVisSec:Colorpicker({ Title = "Fill", Default = State.LocalChamsFill, Callback = function(c) State.LocalChamsFill = c; Runtime.LastVisualScanAt = 0 end }))
regControl("LocalChamsOutline", "Colorpicker", LocalVisSec:Colorpicker({ Title = "Outline", Default = State.LocalChamsOutline, Callback = function(c) State.LocalChamsOutline = c; Runtime.LastVisualScanAt = 0 end }))
regControl("LocalChamsTransp", "Slider", LocalVisSec:Slider({ Title = "Alpha", Step = 0.05, Value = { Min = 0, Max = 1, Default = State.LocalChamsTransp }, Callback = function(v) State.LocalChamsTransp = v; Runtime.LastVisualScanAt = 0 end }))
regControl("ViewmodelMatEnabled", "Toggle", LocalVisSec:Toggle({ Title = "Viewmodel Material", Value = State.ViewmodelMatEnabled, Callback = function(v) State.ViewmodelMatEnabled = v; Runtime.LastVisualScanAt = 0 end }))
regControl("ViewmodelMaterial", "Dropdown", LocalVisSec:Dropdown({ Title = "Viewmodel Mat", Values = VISUAL_MATERIALS, Value = State.ViewmodelMaterial, Multi = false, Callback = function(v) State.ViewmodelMaterial = v; Runtime.LastVisualScanAt = 0 end }))
regControl("ViewmodelColor", "Colorpicker", LocalVisSec:Colorpicker({ Title = "Viewmodel Color", Default = State.ViewmodelColor, Callback = function(c) State.ViewmodelColor = c; Runtime.LastVisualScanAt = 0 end }))
regControl("ViewmodelTransp", "Slider", LocalVisSec:Slider({ Title = "Viewmodel Alpha", Step = 0.05, Value = { Min = 0, Max = 0.9, Default = State.ViewmodelTransp }, Callback = function(v) State.ViewmodelTransp = v; Runtime.LastVisualScanAt = 0 end }))

--// Tab 3: Aimbot
local AimTab = Window:Tab({ Title = "Aimbot", Icon = "crosshair" })

local AimSec = AimTab:Section({ Title = "Aimbot", Opened = true })
regControl("AimbotEnabled", "Toggle", AimSec:Toggle({ Title = "Enable", Value = State.AimbotEnabled, Callback = function(v) State.AimbotEnabled = v end }))
regControl("AimbotMethod", "Dropdown", AimSec:Dropdown({ Title = "Method", Values = { "Camera CFrame", "Mouse (mousemoverel)" }, Value = State.AimbotMethod, Multi = false, Callback = function(v) State.AimbotMethod = v end }))
regControl("AimbotKeyMode", "Dropdown", AimSec:Dropdown({ Title = "Mode", Values = { "Hold Right Click", "Hold Left Click", "Custom Key", "Always On" }, Value = State.AimbotKeyMode, Multi = false, Callback = function(v) State.AimbotKeyMode = v end }))
Runtime.AimKeybind = regControl("AimbotKey", "Keybind", AimSec:Keybind({ Title = "Key", Value = "E", Callback = function() end }))
regControl("AimbotTargetPart", "Dropdown", AimSec:Dropdown({ Title = "Target Part", Values = { "Head", "UpperTorso", "HumanoidRootPart", "Closest" }, Value = State.AimbotTargetPart, Multi = false, Callback = function(v) State.AimbotTargetPart = v end }))
regControl("AimbotTeamCheck", "Toggle", AimSec:Toggle({ Title = "Team Check", Value = State.AimbotTeamCheck, Callback = function(v) State.AimbotTeamCheck = v end }))
regControl("AimbotVisibleCheck", "Toggle", AimSec:Toggle({ Title = "Visible Check", Value = State.AimbotVisibleCheck, Callback = function(v) State.AimbotVisibleCheck = v end }))
regControl("AimbotMultiPoint", "Toggle", AimSec:Toggle({ Title = "Multi-Point", Value = State.AimbotMultiPoint, Callback = function(v) State.AimbotMultiPoint = v end }))
regControl("AimbotBodyFallback", "Toggle", AimSec:Toggle({ Title = "Body Fallback", Value = State.AimbotBodyFallback, Callback = function(v) State.AimbotBodyFallback = v end }))
regControl("AimbotWallbang", "Toggle", AimSec:Toggle({ Title = "Wallbang", Value = State.AimbotWallbang, Callback = function(v) State.AimbotWallbang = v end }))
regControl("AimbotWallbangMode", "Dropdown", AimSec:Dropdown({ Title = "Wallbang Filter", Values = { "Any Damage", "Lethal Only" }, Value = State.AimbotWallbangMode, Multi = false, Callback = function(v) State.AimbotWallbangMode = v end }))
regControl("AimbotTargetZombies", "Toggle", AimSec:Toggle({ Title = "Target Zombies", Value = State.AimbotTargetZombies, Callback = function(v) State.AimbotTargetZombies = v end }))
regControl("AimbotFOV", "Slider", AimSec:Slider({ Title = "FOV", Step = 5, Value = { Min = 20, Max = 600, Default = State.AimbotFOV }, Callback = function(v) State.AimbotFOV = v end }))
regControl("AimbotShowFOV", "Toggle", AimSec:Toggle({ Title = "Show FOV", Value = State.AimbotShowFOV, Callback = function(v) State.AimbotShowFOV = v end }))
regControl("AimbotFOVColor", "Colorpicker", AimSec:Colorpicker({ Title = "FOV Color", Default = State.AimbotFOVColor, Callback = function(c) State.AimbotFOVColor = c end }))
regControl("AimbotSmoothness", "Slider", AimSec:Slider({ Title = "Smoothness", Step = 1, Value = { Min = 1, Max = 25, Default = State.AimbotSmoothness }, Callback = function(v) State.AimbotSmoothness = v end }))
regControl("AimbotPrediction", "Toggle", AimSec:Toggle({ Title = "Prediction", Value = State.AimbotPrediction, Callback = function(v) State.AimbotPrediction = v end }))

local SilentSec = AimTab:Section({ Title = "Silent Aim", Opened = true })
regControl("SilentAimEnabled", "Toggle", SilentSec:Toggle({ Title = "Enable", Value = State.SilentAimEnabled, Callback = function(v) State.SilentAimEnabled = v end }))
regControl("SilentAimTargetPart", "Dropdown", SilentSec:Dropdown({ Title = "Target Part", Values = { "Head", "UpperTorso", "HumanoidRootPart", "Closest" }, Value = State.SilentAimTargetPart, Multi = false, Callback = function(v) State.SilentAimTargetPart = v end }))
regControl("SilentAimTeamCheck", "Toggle", SilentSec:Toggle({ Title = "Team Check", Value = State.SilentAimTeamCheck, Callback = function(v) State.SilentAimTeamCheck = v end }))
regControl("SilentAimVisibleCheck", "Toggle", SilentSec:Toggle({ Title = "Visible Check", Value = State.SilentAimVisibleCheck, Callback = function(v) State.SilentAimVisibleCheck = v end }))
regControl("SilentAimMultiPoint", "Toggle", SilentSec:Toggle({ Title = "Multi-Point", Value = State.SilentAimMultiPoint, Callback = function(v) State.SilentAimMultiPoint = v end }))
regControl("SilentAimBodyFallback", "Toggle", SilentSec:Toggle({ Title = "Body Fallback", Value = State.SilentAimBodyFallback, Callback = function(v) State.SilentAimBodyFallback = v end }))
regControl("SilentAimWallbang", "Toggle", SilentSec:Toggle({ Title = "Wallbang", Value = State.SilentAimWallbang, Callback = function(v) State.SilentAimWallbang = v end }))
regControl("SilentAimWallbangMode", "Dropdown", SilentSec:Dropdown({ Title = "Wallbang Filter", Values = { "Any Damage", "Lethal Only" }, Value = State.SilentAimWallbangMode, Multi = false, Callback = function(v) State.SilentAimWallbangMode = v end }))
regControl("SilentAimTargetZombies", "Toggle", SilentSec:Toggle({ Title = "Target Zombies", Value = State.SilentAimTargetZombies, Callback = function(v) State.SilentAimTargetZombies = v end }))
regControl("SilentAimFOV", "Slider", SilentSec:Slider({ Title = "FOV", Step = 5, Value = { Min = 20, Max = 600, Default = State.SilentAimFOV }, Callback = function(v) State.SilentAimFOV = v end }))
regControl("SilentAimHitchance", "Slider", SilentSec:Slider({ Title = "Hitchance", Step = 5, Value = { Min = 10, Max = 100, Default = State.SilentAimHitchance }, Callback = function(v) State.SilentAimHitchance = v end }))
regControl("SilentAimShowFOV", "Toggle", SilentSec:Toggle({ Title = "Show FOV", Value = State.SilentAimShowFOV, Callback = function(v) State.SilentAimShowFOV = v end }))
regControl("SilentAimFOVColor", "Colorpicker", SilentSec:Colorpicker({ Title = "FOV Color", Default = State.SilentAimFOVColor, Callback = function(c) State.SilentAimFOVColor = c end }))

--// Tab 4: Weapons
local WeaponTab = Window:Tab({ Title = "Weapons", Icon = "wrench" })

local WeaponSec = WeaponTab:Section({ Title = "Accuracy", Opened = true })
regControl("NoRecoil", "Toggle", WeaponSec:Toggle({ Title = "No Recoil", Value = State.NoRecoil, Callback = function(v) State.NoRecoil = v end }))
regControl("NoSpread", "Toggle", WeaponSec:Toggle({ Title = "No Spread", Value = State.NoSpread, Callback = function(v) State.NoSpread = v end }))
regControl("NoJumpSpread", "Toggle", WeaponSec:Toggle({ Title = "No Jump Spread", Value = State.NoJumpSpread, Callback = function(v) State.NoJumpSpread = v end }))
regControl("NoMoveSpread", "Toggle", WeaponSec:Toggle({ Title = "No Move Spread", Value = State.NoMoveSpread, Callback = function(v) State.NoMoveSpread = v end }))
regControl("NoFlash", "Toggle", WeaponSec:Toggle({ Title = "No Flash", Value = State.NoFlash, Callback = function(v) State.NoFlash = v end }))
regControl("NoSmoke", "Toggle", WeaponSec:Toggle({
    Title = "No Smoke",
    Value = State.NoSmoke,
    Callback = function(v)
        State.NoSmoke = v
        if v then
            clearActiveSmokes()
        end
    end,
}))

local TrigSec = WeaponTab:Section({ Title = "Triggerbot", Opened = true })
regControl("TriggerbotEnabled", "Toggle", TrigSec:Toggle({ Title = "Enable", Value = State.TriggerbotEnabled, Callback = function(v) State.TriggerbotEnabled = v end }))
regControl("TriggerWithSilent", "Toggle", TrigSec:Toggle({ Title = "Trigger Silent", Value = State.TriggerWithSilent, Callback = function(v) State.TriggerWithSilent = v end }))
regControl("TriggerbotKeyMode", "Dropdown", TrigSec:Dropdown({ Title = "Mode", Values = { "Always On", "Hold Key", "Toggle Key", "Hold Right Click" }, Value = State.TriggerbotKeyMode, Multi = false, Callback = function(v) State.TriggerbotKeyMode = v end }))
Runtime.TriggerKeybind = regControl("TriggerbotKey", "Keybind", TrigSec:Keybind({
    Title = "Key",
    Value = "X",
    Callback = function()
        if State.Unloaded then
            return
        end
        if State.TriggerbotEnabled and State.TriggerbotKeyMode == "Toggle Key" then
            Runtime.TriggerToggled = not Runtime.TriggerToggled
        end
    end,
}))
regControl("TriggerbotTeamCheck", "Toggle", TrigSec:Toggle({ Title = "Team Check", Value = State.TriggerbotTeamCheck, Callback = function(v) State.TriggerbotTeamCheck = v end }))
regControl("TriggerbotWallbang", "Toggle", TrigSec:Toggle({ Title = "Wallbang", Value = State.TriggerbotWallbang, Callback = function(v) State.TriggerbotWallbang = v end }))
regControl("TriggerbotWallbangMode", "Dropdown", TrigSec:Dropdown({ Title = "Wallbang Filter", Values = { "Lethal Only", "Any Damage" }, Value = State.TriggerbotWallbangMode, Multi = false, Callback = function(v) State.TriggerbotWallbangMode = v end }))
regControl("TriggerbotZombies", "Toggle", TrigSec:Toggle({ Title = "Target Zombies", Value = State.TriggerbotZombies, Callback = function(v) State.TriggerbotZombies = v end }))
regControl("TriggerbotDelayMs", "Slider", TrigSec:Slider({ Title = "Delay (ms)", Step = 5, Value = { Min = 0, Max = 200, Default = State.TriggerbotDelayMs }, Callback = function(v) State.TriggerbotDelayMs = v end }))

--// Tab 5: Movement
local MoveTab = Window:Tab({ Title = "Movement", Icon = "wind" })

local BhopSec = MoveTab:Section({ Title = "Movement", Opened = true })
regControl("BhopEnabled", "Toggle", BhopSec:Toggle({ Title = "Bunny Hop", Value = State.BhopEnabled, Callback = function(v) State.BhopEnabled = v end }))
regControl("AutoStrafeEnabled", "Toggle", BhopSec:Toggle({ Title = "Air Strafe", Value = State.AutoStrafeEnabled, Callback = function(v) State.AutoStrafeEnabled = v end }))
regControl("FastStopEnabled", "Toggle", BhopSec:Toggle({ Title = "Fast Stop", Value = State.FastStopEnabled, Callback = function(v) State.FastStopEnabled = v end }))
regControl("EdgeJumpEnabled", "Toggle", BhopSec:Toggle({ Title = "Edge Jump", Value = State.EdgeJumpEnabled, Callback = function(v) State.EdgeJumpEnabled = v end }))
regControl("CrouchJumpAssist", "Toggle", BhopSec:Toggle({ Title = "Crouch Jump", Value = State.CrouchJumpAssist, Callback = function(v) State.CrouchJumpAssist = v end }))
regControl("AutoSprintEnabled", "Toggle", BhopSec:Toggle({
    Title = "Auto Sprint",
    Value = State.AutoSprintEnabled,
    Callback = function(v)
        State.AutoSprintEnabled = v
        if not v and CharacterController and CharacterController.sprint then
            task.spawn(pcall, CharacterController.sprint, false)
        end
    end,
}))

--// Tab 6: Skins
local SkinCatalog = buildSkinCatalog()
local SkinsTab = Window:Tab({ Title = "Skins", Icon = "palette" })

local SkinMainSec = SkinsTab:Section({ Title = "Inventory", Opened = true })
regControl("SkinChangerEnabled", "Toggle", SkinMainSec:Toggle({ Title = "Enable", Value = State.SkinChangerEnabled, Callback = function(v) State.SkinChangerEnabled = v end }))
SkinMainSec:Button({
    Title = "Unlock All Skins",
    Callback = function()
        local added, err = unlockAllSkinsInInventory()
        if WindUI and type(WindUI.Notify) == "function" then
            pcall(function()
                WindUI:Notify({
                    Title = err and "Unlock Failed" or "Inventory",
                    Content = err or string.format("%d skins added", added),
                    Icon = err and "alert-triangle" or "check",
                    Duration = 3,
                })
            end)
        end
    end,
})
regControl("SkinOwnWeaponsOnly", "Toggle", SkinMainSec:Toggle({ Title = "Own Weapons Only", Value = State.SkinOwnWeaponsOnly, Callback = function(v) State.SkinOwnWeaponsOnly = v end }))
regControl("SkinStatTrack", "Toggle", SkinMainSec:Toggle({ Title = "StatTrak", Value = State.SkinStatTrack, Callback = function(v) State.SkinStatTrack = v end }))
regControl("SkinFloat", "Slider", SkinMainSec:Slider({ Title = "Float", Step = 0.01, Value = { Min = 0.00, Max = 1.00, Default = State.SkinFloat }, Callback = function(v) State.SkinFloat = v end }))

local WeaponSkinSec = SkinsTab:Section({ Title = "Weapons", Opened = true })
local weaponNamesList = (#SkinCatalog.WeaponNames > 0) and SkinCatalog.WeaponNames or { "AK-47" }
if not SkinCatalog.Weapons[State.SelectedSkinWeapon] then
    State.SelectedSkinWeapon = weaponNamesList[1]
end
local initWeaponSkins = SkinCatalog.Weapons[State.SelectedSkinWeapon] or { "Stock" }
State.SelectedSkinName = initWeaponSkins[1] or "Stock"

local SkinChoiceDrop = nil
regControl("SelectedSkinWeapon", "Dropdown", WeaponSkinSec:Dropdown({
    Title = "Weapon",
    Values = weaponNamesList,
    Value = State.SelectedSkinWeapon,
    Multi = false,
    Callback = function(wName)
        State.SelectedSkinWeapon = wName
        local list = SkinCatalog.Weapons[wName] or { "Stock" }
        State.SelectedSkinName = list[1] or "Stock"
        if SkinChoiceDrop and type(SkinChoiceDrop.Refresh) == "function" then
            pcall(function()
                SkinChoiceDrop:Refresh(list)
            end)
        end
    end,
}))
SkinChoiceDrop = regControl("SelectedSkinName", "Dropdown", WeaponSkinSec:Dropdown({
    Title = "Skin",
    Values = initWeaponSkins,
    Value = State.SelectedSkinName,
    Multi = false,
    Callback = function(sName)
        State.SelectedSkinName = sName
    end,
}))
WeaponSkinSec:Button({
    Title = "Apply",
    Callback = function()
        State.SkinChangerEnabled = true
        State.SkinOverrides[State.SelectedSkinWeapon] = State.SelectedSkinName
        if WindUI and type(WindUI.Notify) == "function" then
            pcall(function()
                WindUI:Notify({
                    Title = "Applied",
                    Content = string.format("%s | %s", tostring(State.SelectedSkinWeapon), tostring(State.SelectedSkinName)),
                    Icon = "check",
                    Duration = 2,
                })
            end)
        end
    end,
})
WeaponSkinSec:Button({
    Title = "Clear All",
    Callback = function()
        table.clear(State.SkinOverrides)
        State.SelectedKnife = "Default"
        State.SelectedGlove = "Default"
    end,
})

local SpecialSkinSec = SkinsTab:Section({ Title = "Knives & Gloves", Opened = true })
local initKnifeSkins = { "Vanilla" }
local KnifeSkinDrop = nil
regControl("SelectedKnife", "Dropdown", SpecialSkinSec:Dropdown({
    Title = "Knife",
    Values = SkinCatalog.KnifeNames,
    Value = State.SelectedKnife,
    Multi = false,
    Callback = function(kName)
        State.SelectedKnife = kName
        local list = SkinCatalog.Knives[kName] or { "Vanilla" }
        State.SelectedKnifeSkin = list[1] or "Vanilla"
        if KnifeSkinDrop and type(KnifeSkinDrop.Refresh) == "function" then
            pcall(function()
                KnifeSkinDrop:Refresh(list)
            end)
        end
    end,
}))
KnifeSkinDrop = regControl("SelectedKnifeSkin", "Dropdown", SpecialSkinSec:Dropdown({
    Title = "Knife Skin",
    Values = initKnifeSkins,
    Value = State.SelectedKnifeSkin,
    Multi = false,
    Callback = function(sName)
        State.SelectedKnifeSkin = sName
    end,
}))

local initGloveSkins = { "Taped" }
local GloveSkinDrop = nil
regControl("SelectedGlove", "Dropdown", SpecialSkinSec:Dropdown({
    Title = "Gloves",
    Values = SkinCatalog.GloveNames,
    Value = State.SelectedGlove,
    Multi = false,
    Callback = function(gName)
        State.SelectedGlove = gName
        local list = SkinCatalog.Gloves[gName] or { "Taped" }
        State.SelectedGloveSkin = list[1] or "Taped"
        if GloveSkinDrop and type(GloveSkinDrop.Refresh) == "function" then
            pcall(function()
                GloveSkinDrop:Refresh(list)
            end)
        end
    end,
}))
GloveSkinDrop = regControl("SelectedGloveSkin", "Dropdown", SpecialSkinSec:Dropdown({
    Title = "Gloves Skin",
    Values = initGloveSkins,
    Value = State.SelectedGloveSkin,
    Multi = false,
    Callback = function(sName)
        State.SelectedGloveSkin = sName
    end,
}))

--// Tab 7: Settings
local SettingsTab = Window:Tab({ Title = "Settings", Icon = "settings" })

local InfoSec = SettingsTab:Section({ Title = "Menu", Opened = true })
Runtime.MenuKeybind = InfoSec:Keybind({
    Title = "Menu Key",
    Value = "RightShift",
    Callback = function()
        if Runtime.MenuKeybind and type(Runtime.MenuKeybind.Value) == "string" and Enum.KeyCode[Runtime.MenuKeybind.Value] and type(Window.SetToggleKey) == "function" then
            Runtime.LastMenuKeyStr = Runtime.MenuKeybind.Value
            pcall(Window.SetToggleKey, Window, Enum.KeyCode[Runtime.MenuKeybind.Value])
        end
    end,
})
regControl("MenuCursorEnabled", "Toggle", InfoSec:Toggle({ Title = "Menu Cursor", Value = State.MenuCursorEnabled, Callback = function(v) State.MenuCursorEnabled = v end }))
InfoSec:Button({
    Title = "Unlock Mouse",
    Callback = function()
        syncMenuMouseLock(false)
    end,
})
InfoSec:Button({
    Title = "Unload",
    Callback = function()
        unloadCoolHub()
    end,
})

local ConfigSec = SettingsTab:Section({ Title = "Configs", Opened = true })
local initialConfigs = listConfigNames()
Runtime.SelectedConfig = initialConfigs[1] or "default"
local ConfigDrop = nil
local ConfigNameInput = ConfigSec:Input({
    Title = "Name",
    Placeholder = "default",
    Value = Runtime.ConfigName,
    Callback = function(v)
        Runtime.ConfigName = sanitizeConfigName(v)
    end,
})
ConfigDrop = ConfigSec:Dropdown({
    Title = "Saved",
    Values = initialConfigs,
    Value = Runtime.SelectedConfig,
    Multi = false,
    Callback = function(v)
        if type(v) == "string" and v ~= "" then
            Runtime.SelectedConfig = v
            Runtime.ConfigName = v
            if ConfigNameInput and type(ConfigNameInput.Set) == "function" then
                pcall(ConfigNameInput.Set, ConfigNameInput, v)
            end
        end
    end,
})
local function notifyConfig(title, msg, ok)
    if WindUI and type(WindUI.Notify) == "function" then
        pcall(WindUI.Notify, WindUI, {
            Title = title,
            Content = msg,
            Icon = ok and "check" or "alert-triangle",
            Duration = 2.5,
        })
    end
end
ConfigSec:Button({
    Title = "Save",
    Callback = function()
        local targetName = Runtime.ConfigName ~= "" and Runtime.ConfigName or Runtime.SelectedConfig
        local ok, info = saveConfigToFile(targetName)
        if ok and ConfigDrop and type(ConfigDrop.Refresh) == "function" then
            local list = listConfigNames()
            pcall(ConfigDrop.Refresh, ConfigDrop, list)
            Runtime.SelectedConfig = info
            if type(ConfigDrop.Select) == "function" then
                pcall(ConfigDrop.Select, ConfigDrop, info)
            end
        end
        notifyConfig("Config", ok and ("Saved: " .. info) or info, ok)
    end,
})
ConfigSec:Button({
    Title = "Load",
    Callback = function()
        local targetName = Runtime.SelectedConfig or Runtime.ConfigName
        local ok, info = loadConfigFromFile(targetName)
        notifyConfig("Config", ok and ("Loaded: " .. info) or info, ok)
    end,
})
ConfigSec:Button({
    Title = "Delete",
    Callback = function()
        local targetName = Runtime.SelectedConfig or Runtime.ConfigName
        local ok, info = deleteConfigFile(targetName)
        if ok and ConfigDrop and type(ConfigDrop.Refresh) == "function" then
            local list = listConfigNames()
            pcall(ConfigDrop.Refresh, ConfigDrop, list)
            Runtime.SelectedConfig = list[1] or "default"
            if type(ConfigDrop.Select) == "function" then
                pcall(ConfigDrop.Select, ConfigDrop, Runtime.SelectedConfig)
            end
        end
        notifyConfig("Config", ok and ("Deleted: " .. info) or info, ok)
    end,
})
ConfigSec:Button({
    Title = "Refresh",
    Callback = function()
        if ConfigDrop and type(ConfigDrop.Refresh) == "function" then
            local list = listConfigNames()
            pcall(ConfigDrop.Refresh, ConfigDrop, list)
        end
    end,
})

if WindUI and type(WindUI.Notify) == "function" then
    pcall(function()
        WindUI:Notify({
            Title = "Cool Hub",
            Content = hooksOk and "Loaded" or ("No hooks: " .. tostring(hookErr)),
            Icon = "check",
            Duration = 3,
        })
    end)
end

print("[CoolHub] Loaded cleanly. Hooks:", hooksOk)
