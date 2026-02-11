local core = require('openmw.core')
local self = require('openmw.self')
local types = require('openmw.types')
local storage = require('openmw.storage')

-- Player script:
-- - decides WHEN an incident triggers
-- - shows the player-facing message
-- - asks the global script to perform world/inventory/crime actions

local SECTION = storage.playerSection('AccursedAshlandsCurse')

-- NOTE: GameObject.recordId is always lowercase. Keep this lowercase.
local AMULET_RECORD_ID = 'aa_accursed_amulet'

-- Stage thresholds for the amulet "honeymoon -> curse" ramp.
-- Stage 0: not wearing / no curse influence.
-- Stage 1: honeymoon (good incidents only)
-- Stage 2: curse starts (more bad incidents)
-- Stage 3: curse severe (even more bad incidents)
local STAGE_HOURS = { 0, 1.5, 6.0, 24.0 }

local function getOrDefault(key, default)
    local v = SECTION:get(key)
    if v == nil then
        SECTION:set(key, default)
        return default
    end
    return v
end

local function clamp(x, a, b)
    if x < a then return a end
    if x > b then return b end
    return x
end

local function computeStageFromWornSeconds(wornSeconds)
    local hours = wornSeconds / 3600.0
    if hours < STAGE_HOURS[2] then return 1 end
    if hours < STAGE_HOURS[3] then return 2 end
    return 3
end

local function getLuckCurrent(player)
    -- Prefer the "current" value (includes effects), fall back to base if needed.
    local stat = types.Actor.stats.attributes.luck(player)
    return stat.current or stat.base or 0
end

local function isAmuletEquipped(player)
    local Actor = types.Actor
    local item = Actor.getEquipment(player, Actor.EQUIPMENT_SLOT.Amulet)
    return item ~= nil and item.recordId == AMULET_RECORD_ID
end

local function showMessage(player, msg)
    -- Built-in UI event. (Events#ShowMessage)
    player:sendEvent('ShowMessage', { message = msg })
end

-- ============================================================
-- Incident cards
-- ============================================================

local INCIDENTS = {
    -- Honeymoon / Good
    {
        id = 'G1-01',
        bucket = 'good',
        msg = 'For a moment, the world feels… aligned.',
        payload = { kind = 'message' },
    },
    {
        id = 'G1-02',
        bucket = 'good',
        msg = 'A merchant smiles at you. Suspiciously. But pleasantly.',
        payload = { kind = 'message' },
    },
    {
        id = 'G1-03',
        bucket = 'good',
        msg = 'You catch your footing at the last second. Lucky.',
        payload = { kind = 'delay_bad', time = 900 }, -- 15 min grace
    },
    {
        id = 'G1-04',
        bucket = 'good',
        msg = 'A second wind hits you out of nowhere.',
        payload = { kind = 'stat', fatigue = 10 },
    },

    -- Neutral
    {
        id = 'N1-01',
        bucket = 'neutral',
        msg = 'You stumble. Nothing dramatic. Still embarrassing.',
        payload = { kind = 'stat', fatigue = -10 },
    },
    {
        id = 'N1-02',
        bucket = 'neutral',
        msg = 'Your journal entry smudges itself. Rude.',
        payload = { kind = 'message' },
    },
    {
        id = 'N1-03',
        bucket = 'neutral',
        msg = 'A coin slips away and vanishes into the dust.',
        payload = { kind = 'drop_gold', amount = 15 },
    },

    -- Bad (Fallout 1/2 “you are cursed by reality” flavor)
    {
        id = 'B1-01',
        bucket = 'bad',
        msg = 'You stub your toe with enough conviction to make it personal.',
        payload = { kind = 'stat', health = -8, fatigue = -15 },
    },
    {
        id = 'B1-02',
        bucket = 'bad',
        msg = 'Your grip fails you at the worst possible moment.',
        payload = { kind = 'unequip_weapon' },
    },
    {
        id = 'B1-03',
        bucket = 'bad',
        msg = 'Your coinpurse tears. The ground accepts its offering.',
        payload = { kind = 'drop_gold', amount = 30 },
    },
    {
        id = 'B1-04',
        bucket = 'bad',
        msg = 'A bottle cracks. Whatever it was, it is not anymore.',
        payload = { kind = 'drop_item', itemType = 'Potion', amount = 1 },
    },
    {
        id = 'B1-05',
        bucket = 'bad',
        msg = 'Your thoughts fuzz. Magicka slips away like smoke.',
        payload = { kind = 'stat', magicka = -12 },
    },
    {
        id = 'B1-06',
        bucket = 'bad',
        msg = 'Something tugs at you. Your invisibility unravels.',
        payload = { kind = 'break_invisibility' },
    },
    {
        id = 'B1-07',
        bucket = 'bad',
        msg = 'You hear a hateful scrape. Something you wear suffers for it.',
        payload = { kind = 'damage_equipment', condition = -20 },
    },
    {
        id = 'B1-08',
        bucket = 'bad',
        msg = 'Your pack feels lighter. That is… not comforting.',
        payload = { kind = 'drop_item', itemType = 'Miscellaneous', amount = 1 },
    },
    {
        id = 'B1-09',
        bucket = 'bad',
        msg = 'A guard turns just in time to misunderstand everything.',
        payload = { kind = 'crime', type = 'Assault' },
    },
    {
        id = 'B1-10',
        bucket = 'bad',
        msg = 'Wrong door. Wrong time. Wrong you.',
        payload = { kind = 'crime', type = 'Trespassing' },
    },
}

local function pickRandom(list)
    if #list == 0 then return nil end
    return list[math.random(1, #list)]
end

local function filterByBucket(bucket)
    local t = {}
    for _, card in ipairs(INCIDENTS) do
        if card.bucket == bucket then
            t[#t + 1] = card
        end
    end
    return t
end

local function rollIntervalSeconds(luck, stage)
    local l = clamp(luck, 0, 100)
    local badness = clamp((60 - l) / 60, 0, 1)

    -- Base interval:
    -- good luck -> ~15 min
    -- terrible luck -> ~5 min
    local base = 900 - (badness * 600)

    -- Amulet stage modifies frequency
    if stage == 1 then
        base = base * 1.25 -- honeymoon: slower
    elseif stage == 2 then
        base = base * 0.85 -- curse: faster
    elseif stage >= 3 then
        base = base * 0.70 -- severe: much faster
    end

    return clamp(base, 120, 1800) -- 2 min .. 30 min
end

local function chooseBucket(luck, stage)
    if stage == 1 then
        return 'good'
    end

    if luck >= 70 then
        return (math.random() < 0.15) and 'good' or 'neutral'
    elseif luck >= 50 then
        return (math.random() < 0.35) and 'bad' or 'neutral'
    elseif luck >= 30 then
        return (math.random() < 0.60) and 'bad' or 'neutral'
    else
        return 'bad'
    end
end

local function applyLocalPayload(card, state, simTime)
    local p = card.payload
    if not p or not p.kind then return end

    if p.kind == 'delay_bad' then
        state.graceUntil = math.max(state.graceUntil, simTime + (p.time or 0))
    end
end

local function triggerIncident(player, card)
    if not card then return end

    showMessage(player, card.msg)

    -- Send to the global script to perform global-only actions.
    core.sendGlobalEvent('AA_BadLuck_ApplyIncident', {
        player = player,
        id = card.id,
        payload = card.payload,
    })
end

-- ============================================================
-- Persistent state
-- ============================================================

local function loadState()
    return {
        enabled = getOrDefault('enabled', true),
        stage = getOrDefault('stage', 0),
        wornSeconds = getOrDefault('wornSeconds', 0),
        simTime = getOrDefault('simTime', 0),
        nextRoll = getOrDefault('nextRoll', 10),
        graceUntil = getOrDefault('graceUntil', 0),
        journalGagChance = getOrDefault('journalGagChance', 0.12),
    }
end

local function saveState(state)
    SECTION:set('enabled', state.enabled)
    SECTION:set('stage', state.stage)
    SECTION:set('wornSeconds', state.wornSeconds)
    SECTION:set('simTime', state.simTime)
    SECTION:set('nextRoll', state.nextRoll)
    SECTION:set('graceUntil', state.graceUntil)
    SECTION:set('journalGagChance', state.journalGagChance)
end

-- ============================================================
-- Main update
-- ============================================================

local function updateStages(player, state, dt)
    if isAmuletEquipped(player) then
        state.wornSeconds = state.wornSeconds + dt
        local newStage = computeStageFromWornSeconds(state.wornSeconds)
        if newStage ~= state.stage then
            state.stage = newStage
            if newStage == 1 then
                showMessage(player, 'The amulet feels warm. Almost friendly.')
            elseif newStage == 2 then
                showMessage(player, 'The amulet’s warmth curdles into something wrong.')
            elseif newStage == 3 then
                showMessage(player, 'The amulet no longer pretends.')
            end
        end
    else
        state.wornSeconds = math.max(0, state.wornSeconds - dt * 0.5)
        if state.wornSeconds <= 0 then
            state.stage = 0
        end
    end
end

local function processBadLuck(player, state)
    if not state.enabled then return end

    local luck = getLuckCurrent(player)
    local stage = state.stage

    -- Not cursed + not low-luck -> no incident system running.
    if stage == 0 and luck >= 55 then return end

    if state.simTime < state.graceUntil then return end
    if state.simTime < state.nextRoll then return end

    local interval = rollIntervalSeconds(luck, stage)
    local jitter = 0.70 + (math.random() * 0.60) -- 0.70..1.30
    state.nextRoll = state.simTime + interval * jitter

    local bucket = chooseBucket(luck, stage)
    local pool = filterByBucket(bucket)
    local card = pickRandom(pool)

    applyLocalPayload(card, state, state.simTime)
    triggerIncident(player, card)
end

-- ============================================================
-- Event handlers
-- ============================================================

local function onUiModeChanged(player, state, data)
    -- Journal gag: triggered when the journal opens.
    -- Uses UiModeChanged which is sent by the engine to the player. (Events#UiModeChanged)
    if data and data.newMode == 'Journal' then
        local chance = state.journalGagChance
        if state.stage >= 2 then
            chance = clamp(chance + 0.08, 0, 1)
        end
        if math.random() < chance then
            showMessage(player, 'Your journal entry smudges itself. Rude.')
        end
    end
end

return {
    engineHandlers = {
        onUpdate = function(dt)
            local player = self.object
            local state = loadState()

            dt = dt or 0
            state.simTime = state.simTime + dt

            updateStages(player, state, dt)
            processBadLuck(player, state)

            saveState(state)
        end,
    },
    eventHandlers = {
        UiModeChanged = function(data)
            local player = self.object
            local state = loadState()
            onUiModeChanged(player, state, data)
            saveState(state)
        end,
    },
}
