local core = require('openmw.core')
local storage = require('openmw.storage')
local types = require('openmw.types')
local ui = require('openmw.ui')

local CURSE_SECTION = storage.playerSection('AccursedAshlandsCurse')

local AMULET_RECORD_ID = 'aa_cursed_amulet'

local INCIDENT_BASE_INTERVAL = 80
local INCIDENT_INTERVAL_VARIANCE = 50

local CURSE_THRESHOLDS_HOURS = {
    0,
    1.5,
    5,
    12,
    24,
}

local INCIDENTS = {
    good = {
        { id = 'G01', msg = 'For a moment, you feel like the universe forgot to hate you.', payload = { kind = 'stat', fatigue = 20 } },
        { id = 'G02', msg = 'Your thoughts line up into something resembling competence.', payload = { kind = 'stat', magicka = 15 } },
        { id = 'G03', msg = 'Your weapon seems… less broken than it was.', payload = { kind = 'repair_weapon', amount = 15 } },
        { id = 'G04', msg = 'Something about your gear quietly improves.', payload = { kind = 'repair_armor', amount = 10 } },
        { id = 'G05', msg = 'You feel like something terrible was about to happen. It… doesn\'t.', payload = { kind = 'delay_bad', seconds = 120 } },
    },
    m1 = {
        { id = 'M1-01', msg = 'You feel like someone just quicksaved.', payload = { kind = 'message' } },
        { id = 'M1-03', msg = 'You hear the faint sound of consequences approaching.', payload = { kind = 'message' } },
        { id = 'M1-04', msg = 'You feel confident. This worries you.', payload = { kind = 'message' } },
        { id = 'M1-05', msg = 'The universe points and laughs. Quietly.', payload = { kind = 'message' } },
        { id = 'M1-06', msg = 'You trip over a very aggressive molecule.', payload = { kind = 'stat', fatigue = -15 } },
        { id = 'M1-07', msg = 'A table wins.', payload = { kind = 'stat', health = -4 } },
        { id = 'M1-08', msg = 'Your thoughts feel… slippery.', payload = { kind = 'stat', magicka = -15 } },
        { id = 'M1-09', msg = 'Your legs file a complaint.', payload = { kind = 'stat', fatigue = -10 } },
        { id = 'M1-10', msg = 'Subtlety was a nice idea.', payload = { kind = 'break_invisibility' } },
    },
    m2 = {
        { id = 'M2-01', msg = 'You fumble your weapon. Classic.', payload = { kind = 'unequip', slot = 'CarriedRight' } },
        { id = 'M2-02', msg = 'Your off-hand decides it\'s optional.', payload = { kind = 'unequip', slot = 'CarriedLeft' } },
        { id = 'M2-06', msg = 'That sounded expensive.', payload = { kind = 'condition_chip', amount = -25 } },
        { id = 'M2-07', msg = 'Your weapon makes a noise it shouldn\'t.', payload = { kind = 'weapon_hit', amount = -55 } },
        { id = 'M2-08', msg = 'Your shield develops a new opinion about physics.', payload = { kind = 'shield_hit', amount = -45 } },
        { id = 'M2-09', msg = 'Coins scatter like your dignity.', payload = { kind = 'drop_gold', amount = 15 } },
        { id = 'M2-14', msg = 'You \"accidentally\" start reading. Now??', payload = { kind = 'accidental_read' } },
        { id = 'M2-15', msg = 'Stealth is now a rumor.', payload = { kind = 'accidental_torch' } },
        { id = 'M2-16', msg = 'That was not the healing potion.', payload = { kind = 'wrong_potion' } },
        { id = 'M2-18', msg = 'That NPC suddenly remembers they don\'t like your face.', payload = { kind = 'npc_disposition', amount = -5, count = 1 } },
    },
    m3 = {
        { id = 'M3-01', msg = 'You hear the sound of future repairs.', payload = { kind = 'condition_chip', amount = -100 } },
        { id = 'M3-02', msg = 'Your weapon chooses this exact moment to give up.', payload = { kind = 'weapon_break' } },
        { id = 'M3-03', msg = 'You somehow trespass while standing still.', payload = { kind = 'crime', crime = 'trespass' } },
        { id = 'M3-04', msg = 'Your hands develop opinions.', payload = { kind = 'crime', crime = 'theft' } },
        { id = 'M3-06', msg = 'You experience consequences.', payload = { kind = 'stat', health = -20, fatigue = -40 } },
        { id = 'M3-07', msg = 'Your mind does that thing where it stops being helpful.', payload = { kind = 'stat', magicka = -50, fatigue = -15 } },
    },
}

local state = {
    timer = 0,
    nextIncident = INCIDENT_BASE_INTERVAL,
    graceUntil = 0,
}

local function currentLuck()
    local player = core.players[1]
    local luck = types.AttributeStats.luck(player)
    if luck == nil then
        return 50
    end
    return luck.modified
end

local function isAmuletEquipped()
    local player = core.players[1]
    for _, slot in pairs(types.Actor.inventorySlots(player)) do
        local equipped = types.Actor.getEquipment(player, slot)
        if equipped and equipped.recordId and equipped.recordId:lower() == AMULET_RECORD_ID then
            return true
        end
    end
    return false
end

local function computeStage(hours)
    if hours < CURSE_THRESHOLDS_HOURS[2] then
        return 1
    elseif hours < CURSE_THRESHOLDS_HOURS[3] then
        return 2
    elseif hours < CURSE_THRESHOLDS_HOURS[4] then
        return 3
    end
    return 4
end

local function clamp(v, lo, hi)
    if v < lo then
        return lo
    end
    if v > hi then
        return hi
    end
    return v
end

local function rollInterval(luck, stage)
    local luckFactor = clamp((70 - luck) / 60, 0.25, 1.8)
    local stageFactor = ({ [0] = 1.2, [1] = 1.8, [2] = 1.0, [3] = 0.75, [4] = 0.55 })[stage] or 1
    return (INCIDENT_BASE_INTERVAL + math.random() * INCIDENT_INTERVAL_VARIANCE) / (luckFactor / stageFactor)
end

local function chooseBucket(luck, stage)
    if stage == 1 then
        return 'good'
    end

    local severeChance = clamp((15 - luck) / 25, 0, 0.7)
    local mediumChance = clamp((35 - luck) / 40, 0.2, 0.65)

    if stage == 2 then
        severeChance = severeChance * 0.2
        mediumChance = mediumChance * 0.6
    elseif stage == 3 then
        severeChance = severeChance * 0.6
        mediumChance = mediumChance * 0.9
    elseif stage >= 4 then
        severeChance = clamp(severeChance + 0.25, 0.2, 0.85)
        mediumChance = clamp(mediumChance + 0.15, 0.25, 0.7)
    end

    local roll = math.random()
    if roll < severeChance then
        return 'm3'
    end
    if roll < severeChance + mediumChance then
        return 'm2'
    end
    return 'm1'
end

local function triggerIncident(card)
    ui.showMessage(card.msg)
    core.sendGlobalEvent('AA_BadLuck_ApplyIncident', {
        cardId = card.id,
        payload = card.payload,
    })
end

local function pickCard(bucket)
    local deck = INCIDENTS[bucket]
    return deck[math.random(1, #deck)]
end

local function initStorageIfMissing()
    if CURSE_SECTION:get('wornHours') == nil then
        CURSE_SECTION:set('wornHours', 0)
    end
    if CURSE_SECTION:get('stage') == nil then
        CURSE_SECTION:set('stage', 0)
    end
end

local function updateCurse(delta)
    initStorageIfMissing()

    local wornHours = CURSE_SECTION:get('wornHours')
    local stage = CURSE_SECTION:get('stage')

    if isAmuletEquipped() then
        wornHours = wornHours + (delta / 3600)
        stage = computeStage(wornHours)
    elseif wornHours > 0 then
        wornHours = math.max(0, wornHours - ((delta / 3600) * 0.08))
        if wornHours <= 0 then
            stage = 0
        end
    end

    CURSE_SECTION:set('wornHours', wornHours)
    CURSE_SECTION:set('stage', stage)
end

local function processBadLuck(delta)
    local player = core.players[1]
    if player == nil then
        return
    end

    local luck = currentLuck()
    local stage = CURSE_SECTION:get('stage') or 0

    if luck >= 55 and stage < 2 then
        return
    end

    state.timer = state.timer + delta
    if state.timer < state.nextIncident then
        return
    end

    state.timer = 0
    state.nextIncident = rollInterval(luck, stage)

    local gameTime = core.getSimulationTime()
    if gameTime < state.graceUntil then
        return
    end

    local bucket = chooseBucket(luck, stage)
    local card = pickCard(bucket)

    if card.payload.kind == 'delay_bad' then
        state.graceUntil = gameTime + (card.payload.seconds or 90)
    end

    triggerIncident(card)
end

return {
    engineHandlers = {
        onUpdate = function(delta)
            updateCurse(delta)
            processBadLuck(delta)
        end,
    },
}
