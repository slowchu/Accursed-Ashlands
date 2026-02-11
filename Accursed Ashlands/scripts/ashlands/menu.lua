local storage = require('openmw.storage')
local ui = require('openmw.ui')

local CURSE_SECTION = storage.playerSection('AccursedAshlandsCurse')

local lastJournalState = false

local function ensureDefaults()
    if CURSE_SECTION:get('wornHours') == nil then
        CURSE_SECTION:set('wornHours', 0)
    end
    if CURSE_SECTION:get('stage') == nil then
        CURSE_SECTION:set('stage', 0)
    end
    if CURSE_SECTION:get('crimeEnabled') == nil then
        CURSE_SECTION:set('crimeEnabled', true)
    end
end

local function maybeJournalGag()
    local inJournal = ui.isModeOpen(ui.MODE.Journal)
    if inJournal and not lastJournalState then
        if math.random() < 0.12 then
            ui.showMessage('Your journal entry smudges itself. Rude.')
        end
    end
    lastJournalState = inJournal
end

return {
    engineHandlers = {
        onUpdate = function()
            ensureDefaults()
            maybeJournalGag()
        end,
    },
}
