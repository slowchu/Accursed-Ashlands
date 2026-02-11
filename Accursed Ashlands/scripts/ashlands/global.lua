local core = require('openmw.core')
local types = require('openmw.types')
local world = require('openmw.world')
local util = require('openmw.util')
local I = require('openmw.interfaces')

-- Global script:
-- receives incident payloads from the player script and performs actions that
-- require global context (inventory stack splitting, teleporting dropped items, crimes, etc.)

local Actor = types.Actor

-- Map string names (used in incident payloads) to OpenMW "types.*" modules.
local ITEM_TYPE_BY_NAME = {
    Potion = types.Potion,
    Miscellaneous = types.Miscellaneous,
    Weapon = types.Weapon,
    Armor = types.Armor,
    Book = types.Book,
    Ingredient = types.Ingredient,
    Light = types.Light,
    Apparatus = types.Apparatus,
    Lockpick = types.Lockpick,
    Probe = types.Probe,
    Repair = types.Repair,
}

local OFFENSE_BY_NAME = {
    Assault = types.OFFENSE_TYPE_IDS.Assault,
    Murder = types.OFFENSE_TYPE_IDS.Murder,
    Pickpocket = types.OFFENSE_TYPE_IDS.Pickpocket,
    SleepingInOwnedBed = types.OFFENSE_TYPE_IDS.SleepingInOwnedBed,
    Theft = types.OFFENSE_TYPE_IDS.Theft,
    Trespassing = types.OFFENSE_TYPE_IDS.Trespassing,
}

local function randomDropPositionAround(player)
    -- Drop near the player with a small random offset.
    local dx = math.random(-120, 120)
    local dy = math.random(-120, 120)
    local dz = 20
    return player.position + util.vector3(dx, dy, dz)
end

local function showMessage(player, msg)
    player:sendEvent('ShowMessage', { message = msg })
end

local function safeSplit(stack, amount)
    local ok, result = pcall(function()
        return stack:split(amount)
    end)
    if ok then return result end
    return nil
end

local function safeTeleport(obj, cell, pos)
    local ok = pcall(function()
        obj:teleport(cell, pos)
    end)
    return ok
end

local function dropGold(player, amount)
    amount = amount or 0
    if amount <= 0 then return end

    local inv = Actor.inventory(player)
    local total = inv:countOf('gold_001')
    if total <= 0 then return end

    amount = math.min(amount, total)

    local goldStack = inv:find('gold_001')
    if not goldStack then return end

    -- split/teleport are global-only. (documented restriction)
    local dropped = safeSplit(goldStack, amount)
    if not dropped then
        dropped = safeSplit(goldStack, 1)
    end
    if not dropped then return end

    safeTeleport(dropped, player.cell, randomDropPositionAround(player))
end

local function dropRandomItem(player, itemTypeName, amount)
    amount = amount or 1
    if amount <= 0 then return end

    local typeMod = ITEM_TYPE_BY_NAME[itemTypeName]
    if not typeMod then
        showMessage(player, ('[AccursedAshlands] Unknown itemType "%s"'):format(tostring(itemTypeName)))
        return
    end

    local inv = Actor.inventory(player)
    local candidates = {}

    -- Inventory:getAll(type) is the supported way to enumerate inventory objects.
    for _, obj in ipairs(inv:getAll(typeMod)) do
        -- Don't drop equipped items.
        if not Actor.hasEquipped(player, obj) then
            candidates[#candidates + 1] = obj
        end
    end

    if #candidates == 0 then return end

    local picked = candidates[math.random(1, #candidates)]
    if not picked then return end

    local dropped = picked

    -- Best effort: split stacks when asked. If split fails, fall back to teleporting the whole object.
    if amount > 1 then
        dropped = safeSplit(picked, amount) or picked
    else
        dropped = safeSplit(picked, 1) or picked
    end

    safeTeleport(dropped, player.cell, randomDropPositionAround(player))
end

local function unequipWeapon(player)
    local item = Actor.getEquipment(player, Actor.EQUIPMENT_SLOT.CarriedRight)
    if item then
        -- Unequip event supports {item=item}. (Events#Unequip)
        player:sendEvent('Unequip', { item = item })
    end
end

local function breakInvisibility(player)
    player:sendEvent('BreakInvisibility')
end

local function damageRandomEquippedItem(player, conditionDelta)
    conditionDelta = conditionDelta or 0
    if conditionDelta == 0 then return end

    local equipped = Actor.getEquipment(player) -- table slot -> item
    local candidates = {}

    for _, item in pairs(equipped) do
        if item and (types.Weapon.objectIsInstance(item) or types.Armor.objectIsInstance(item)) then
            candidates[#candidates + 1] = item
        end
    end

    if #candidates == 0 then return end
    local picked = candidates[math.random(1, #candidates)]
    if not picked then return end

    core.sendGlobalEvent('ModifyItemCondition', { actor = player, item = picked, amount = conditionDelta })
end

local function commitCrime(player, offenseName)
    local offenseId = OFFENSE_BY_NAME[offenseName]
    if not offenseId then
        showMessage(player, ('[AccursedAshlands] Unknown offense "%s"'):format(tostring(offenseName)))
        return
    end

    -- Pick a nearby NPC as "victim" to make it feel contextual.
    local victim = nil
    local bestDist2 = math.huge

    for _, actor in ipairs(world.activeActors) do
        if actor ~= player and actor.type == types.NPC then
            local d = actor.position - player.position
            local dist2 = d:length2()
            if dist2 < bestDist2 then
                bestDist2 = dist2
                victim = actor
            end
        end
    end

    I.Crimes.commitCrime(player, {
        type = offenseId,
        victim = victim,
        victimAware = true,
    })
end

local function applyStatPayload(player, payload)
    if payload.health and payload.health ~= 0 then
        player:sendEvent('ModifyStat', { name = 'health', amount = payload.health })
    end
    if payload.magicka and payload.magicka ~= 0 then
        player:sendEvent('ModifyStat', { name = 'magicka', amount = payload.magicka })
    end
    if payload.fatigue and payload.fatigue ~= 0 then
        player:sendEvent('ModifyStat', { name = 'fatigue', amount = payload.fatigue })
    end
end

local function applyPayload(player, payload)
    if not payload or not payload.kind then return end

    if payload.kind == 'message' then
        return
    elseif payload.kind == 'stat' then
        applyStatPayload(player, payload)
    elseif payload.kind == 'drop_gold' then
        dropGold(player, payload.amount)
    elseif payload.kind == 'drop_item' then
        dropRandomItem(player, payload.itemType or 'Miscellaneous', payload.amount or 1)
    elseif payload.kind == 'unequip_weapon' then
        unequipWeapon(player)
    elseif payload.kind == 'break_invisibility' then
        breakInvisibility(player)
    elseif payload.kind == 'damage_equipment' then
        damageRandomEquippedItem(player, payload.condition)
    elseif payload.kind == 'crime' then
        commitCrime(player, payload.type or 'Trespassing')
    end
end

return {
    eventHandlers = {
        AA_BadLuck_ApplyIncident = function(data)
            if not data or not data.player or not data.payload then return end
            applyPayload(data.player, data.payload)
        end,
    },
}
