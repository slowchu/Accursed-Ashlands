local core = require('openmw.core')
local storage = require('openmw.storage')
local nearby = require('openmw.nearby')
local interfaces = require('openmw.interfaces')
local types = require('openmw.types')

local function firstPlayer()
    return core.players[1]
end

local function modifyDynamic(actor, stat, delta)
    if delta == nil or delta == 0 then
        return
    end
    local dyn = types.Actor.stats.dynamic[stat](actor)
    if dyn == nil then
        return
    end
    dyn.current = dyn.current + delta
end

local function applyStatPayload(player, payload)
    modifyDynamic(player, 'health', payload.health)
    modifyDynamic(player, 'fatigue', payload.fatigue)
    modifyDynamic(player, 'magicka', payload.magicka)
end

local function applyItemConditionChange(item, amount)
    if not item then
        return
    end
    if types.Item and types.Item.modifyCondition then
        types.Item.modifyCondition(item, amount)
        return
    end
    core.sendGlobalEvent('ModifyItemCondition', { item = item, amount = amount })
end

local function equippedItem(player, slotName)
    local slot = types.Actor.inventorySlots(player)[slotName]
    if slot == nil then
        return nil
    end
    return types.Actor.getEquipment(player, slot)
end

local function randomEquippedArmor(player)
    local chosen = {}
    for slotName, slot in pairs(types.Actor.inventorySlots(player)) do
        if slotName ~= 'CarriedRight' and slotName ~= 'CarriedLeft' then
            local item = types.Actor.getEquipment(player, slot)
            if item and item.type == types.Armor then
                table.insert(chosen, item)
            end
        end
    end
    if #chosen == 0 then
        return nil
    end
    return chosen[math.random(1, #chosen)]
end

local function unequipSlot(player, slotName)
    local slot = types.Actor.inventorySlots(player)[slotName]
    if slot == nil then
        return
    end
    types.Actor.unequip(player, slot)
end

local function randomInventoryItem(player, predicate)
    local inventory = types.Actor.inventory(player)
    if inventory == nil then
        return nil
    end

    local candidates = {}
    for _, stack in pairs(inventory:stacks()) do
        local object = stack.object
        if object and (predicate == nil or predicate(object, stack)) then
            table.insert(candidates, stack)
        end
    end

    if #candidates == 0 then
        return nil
    end
    return candidates[math.random(1, #candidates)]
end

local function dropStackNearPlayer(player, stack, count)
    local toDrop = stack
    if count and count > 0 and stack.count > count and stack.split then
        toDrop = stack:split(count)
    end
    local pos = player.position + player.rotation:forward() * 40
    toDrop.object:teleport(player.cell, pos)
end

local function nearbyNpcs(radius)
    local found = {}
    for _, actor in pairs(nearby.actors) do
        if actor.type == types.NPC and actor.position:distance(firstPlayer().position) <= radius then
            table.insert(found, actor)
        end
    end
    return found
end

local function applyCrime(kind, player)
    if not interfaces.Crimes then
        return
    end

    local section = storage.playerSection('AccursedAshlandsCurse')
    if section:get('crimeEnabled') == false then
        return
    end

    if kind == 'trespass' then
        interfaces.Crimes.commitCrime(player, {
            type = interfaces.Crimes.OFFENSE_TYPE_IDS.Trespassing,
            victimAware = true,
        })
    elseif kind == 'theft' then
        interfaces.Crimes.commitCrime(player, {
            type = interfaces.Crimes.OFFENSE_TYPE_IDS.Theft,
            value = 5,
            victimAware = true,
        })
    end
end

local function applyPayload(payload)
    local player = firstPlayer()
    if not player or not payload then
        return
    end

    local kind = payload.kind
    if kind == 'message' then
        return
    elseif kind == 'stat' then
        applyStatPayload(player, payload)
    elseif kind == 'break_invisibility' then
        core.sendGlobalEvent('BreakInvisibility', { actor = player })
    elseif kind == 'unequip' then
        unequipSlot(player, payload.slot)
    elseif kind == 'repair_weapon' then
        applyItemConditionChange(equippedItem(player, 'CarriedRight'), payload.amount or 10)
    elseif kind == 'repair_armor' then
        applyItemConditionChange(randomEquippedArmor(player), payload.amount or 10)
    elseif kind == 'condition_chip' then
        local item = equippedItem(player, 'CarriedRight') or randomEquippedArmor(player)
        applyItemConditionChange(item, payload.amount or -20)
    elseif kind == 'weapon_hit' then
        applyItemConditionChange(equippedItem(player, 'CarriedRight'), payload.amount or -50)
    elseif kind == 'shield_hit' then
        applyItemConditionChange(equippedItem(player, 'CarriedLeft'), payload.amount or -50)
    elseif kind == 'weapon_break' then
        applyItemConditionChange(equippedItem(player, 'CarriedRight'), -120)
        unequipSlot(player, 'CarriedRight')
    elseif kind == 'drop_gold' then
        local stack = randomInventoryItem(player, function(object)
            return object.recordId and object.recordId:lower() == 'gold_001'
        end)
        if stack then
            dropStackNearPlayer(player, stack, payload.amount or 10)
        end
    elseif kind == 'accidental_read' then
        local stack = randomInventoryItem(player, function(object)
            return object.type == types.Book
        end)
        if stack then
            core.sendGlobalEvent('UseItem', { object = stack.object, actor = player, force = true })
        end
    elseif kind == 'accidental_torch' then
        local stack = randomInventoryItem(player, function(object)
            return object.type == types.Light
        end)
        if stack then
            core.sendGlobalEvent('UseItem', { object = stack.object, actor = player, force = true })
        end
    elseif kind == 'wrong_potion' then
        local stack = randomInventoryItem(player, function(object)
            return object.type == types.Potion
        end)
        if stack then
            core.sendGlobalEvent('UseItem', { object = stack.object, actor = player, force = true })
        end
    elseif kind == 'npc_disposition' then
        local npcs = nearbyNpcs(700)
        for i = 1, math.min(payload.count or 1, #npcs) do
            types.NPC.modifyBaseDisposition(npcs[i], player, payload.amount or -5)
        end
    elseif kind == 'crime' then
        applyCrime(payload.crime, player)
    end
end

return {
    eventHandlers = {
        AA_BadLuck_ApplyIncident = function(eventData)
            if not eventData or not eventData.payload then
                return
            end
            applyPayload(eventData.payload)
        end,
    },
}
