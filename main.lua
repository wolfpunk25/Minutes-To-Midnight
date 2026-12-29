-- Minutes to Midnight: a text adventure

import "CoreLibs/graphics"
import "CoreLibs/crank"
import "CoreLibs/timer"
import "CoreLibs/sprites"

local gfx = playdate.graphics
local font = gfx.getSystemFont("bold")
gfx.setFont(font)

-- === Configuration ===
local debugMode = false
local ESCAPE_DURATION_MS = 30 * 60 * 1000  -- 30 minutes
local MAX_SAVE_SLOTS = 5
local LINE_HEIGHT = 20
local CRANK_SCROLL_SPEED = 0.5

-- === Cached Values ===
local crankChange = 0
local currentTime = 0

-- === Utility Functions ===
local function clamp(val, lower, upper)
    return math.max(lower, math.min(upper, val))
end

local function moveSelection(current, delta, count)
    return clamp(current + delta, 1, count)
end

-- The dial has no end stops: past the last word it carries on round to the first
local function wrapSelection(current, delta, count)
    return (current - 1 + delta) % count + 1
end

-- Optimized table contains check
function table.contains(tbl, val)
    for i = 1, #tbl do
        if tbl[i] == val then return true end
    end
    return false
end

-- Steady millisecond clock used for the escape timer
local function currentEpochMs()
    return playdate.getCurrentTimeMilliseconds()
end

local function formatRemaining(ms)
    if ms < 0 then ms = 0 end
    local totalSeconds = math.floor(ms / 1000)
    local minutes = math.floor(totalSeconds / 60)
    local seconds = totalSeconds % 60
    return string.format("%02d:%02d", minutes, seconds)
end

-- === Drawing Cache ===
local drawCache = {
    menuOptions = nil,
    pauseOptions = nil,
    lastInventory = nil,
    lastInventoryText = ""
}

-- === Assets (Load immediately) ===
local navSound = playdate.sound.fileplayer.new("assets/option")
local selectSound = playdate.sound.fileplayer.new("assets/select")
local menuMusic = playdate.sound.fileplayer.new("assets/menu-loop")
local gameMusic = playdate.sound.fileplayer.new("assets/main-theme")
local menuCard = gfx.image.new("assets/menu-card")
local menuOptionsCard = gfx.image.new("assets/menu-options-card")
local tickSound = playdate.sound.fileplayer.new("assets/tick")
local introCard = gfx.image.new("assets/intro-card")
local wolfSound = playdate.sound.fileplayer.new("assets/wolf")
local deathSound = nil  -- Will be loaded when needed
local laughterSound = playdate.sound.fileplayer.new("assets/laughter")

-- Sound effects are optional: a missing file is skipped, so they can be added one at a time
local sfxCache = {}
local loopingSfx = {}
local function playSfx(name, repeatCount)
    if not name then return end
    local player = sfxCache[name]
    if player == nil then
        player = playdate.file.exists("assets/" .. name .. ".pda") and playdate.sound.fileplayer.new("assets/" .. name) or false
        sfxCache[name] = player
    end
    if player then
        if repeatCount ~= nil then loopingSfx[name] = player end  -- tracked so it can be cut off
        if repeatCount ~= nil then player:play(repeatCount) else player:play() end
    end
end

local function stopLoopedSfx()
    for name, player in pairs(loopingSfx) do
        player:stop()
        loopingSfx[name] = nil
    end
end

-- A restrained jolt for heavy castle mechanisms; always settles back to zero.
local screenShakeTimer = nil
local function shakeScreen(durationMs, magnitude)
    if screenShakeTimer then screenShakeTimer:remove() end
    local steps = math.max(1, math.floor((durationMs or 250) / 50))
    local step = 0
    screenShakeTimer = playdate.timer.new(50, function()
        step = step + 1
        if step >= steps then
            playdate.display.setOffset(0, 0)
            if screenShakeTimer then screenShakeTimer:remove() end
            screenShakeTimer = nil
        else
            local amount = magnitude or 2
            playdate.display.setOffset(math.random(-amount, amount), math.random(-amount, amount))
        end
    end)
    screenShakeTimer.repeats = true
end

-- Strike a single-chime sound several times (e.g. twelve bells at midnight)
local tollTimer = nil
local function tollSfx(name, count, intervalMs)
    if tollTimer then tollTimer:remove() end
    local struck = 1
    playSfx(name)
    if count <= 1 then return end
    tollTimer = playdate.timer.new(intervalMs, function()
        struck = struck + 1
        playSfx(name)
        if struck >= count and tollTimer then
            tollTimer:remove()
            tollTimer = nil
        end
    end)
    tollTimer.repeats = true
end

-- Room images (loaded on demand)
local roomImages = {
    bedroom = nil,
    hallway = nil,
    attic = nil,
    stairs = nil,
    roof = nil,
    death = nil,
    cupboard = nil,
    corridor = nil,
    stair_top = nil,
    laughter_room = nil,
    locked_door_room = nil,
    lower_level = nil,
    upper_landing = nil,
    source_room = nil,
    lower_staircase = nil,
    ["12_vampire_women"] = nil
}

local function loadRoomImage(roomName)
    if not roomImages[roomName] then
        local imagePath = "assets/" .. roomName .. "-card"
        roomImages[roomName] = gfx.image.new(imagePath)
    end
    return roomImages[roomName]
end

-- === Game State ===
local gameState = "menu" -- menu, intro, introCard, playing, pause, inventoryView, message, saveSelect, loadSelect, doorPuzzle
local selectedMenuOption = 1
local selectedPauseOption = 1
local selectedOption = 1
local textScrollY = 0
local maxScroll = 0
local introScrollY = 0
local introMaxScroll = 0
local messageToShow = ""
local activeWarningMinutes = nil  -- timed warnings use a reversed title card
local selectedInventoryItem = 1
local currentRoom = "bedroom"  -- Start in ROOM 6
local mapReturnState = "pause"
local musicEnabled = true
local currentMusicState = ""
local clockMinutes = 690  -- clock puzzle hands, minutes past 12 o'clock (690 = 11:30)
local inventory = {}
local flags = {}

local ITEM_DATA = {
    key = { name = "IRON KEY", short = "KEY" },
    map = { name = "TUNNEL MAP", short = "MAP" },
    lamp = { name = "OIL LAMP", short = "LAMP" },
    book = { name = "LEATHER BOOK", short = "BOOK" },
    cross = { name = "SILVER CROSS", short = "CROSS" },
    tinderbox = { name = "TIN TINDERBOX", short = "TINDER" },
    crest = { name = "ANCESTRAL CREST", short = "CREST" },
    ["iron key"] = { name = "CRYPT KEY", short = "CRYPT KEY" },
    ["brass disc"] = { name = "BRASS DISC", short = "DISC" },
}

local function getItemName(item)
    return (ITEM_DATA[item] and ITEM_DATA[item].name) or string.upper(item)
end

local function getItemDescription(item)
    if item == "key" then
        return "A small iron key found beneath the pillow in the bedroom. Its teeth are simple, suited to a trunk or travelling case rather than a castle door."
    elseif item == "map" then
        return "A hand-drawn map wrapped in oilcloth. Seven landmarks mark the hidden route to the iron clock door. Press A to unfold it."
    elseif item == "lamp" then
        if flags.lampLit then
            return "An old brass oil lamp. Its warm flame is steady now, though the shadows seem reluctant to retreat from it."
        elseif flags.lampFilled then
            return "The brass lamp is full of fresh oil, but its wick is dark. I need a flame."
        elseif flags.lampOut then
            return "The old brass lamp has burned dry. Its blackened wick still smells faintly of smoke."
        end
        return "An old brass oil lamp taken from the portrait hall. Its little flame flickers as though breathing."
    elseif item == "book" then
        return "The folded poem gives five names in order. In the margin, another hand has written: 'At midnight wakes the heir who never wore the crown.'"
    elseif item == "cross" then
        return "An ornate silver cross given to me by Mina. Its familiar weight steadies my thoughts, and in the presence of evil the metal grows warm."
    elseif item == "tinderbox" then
        return "A dented tin tinderbox from the lower chamber. The flint is worn, but the wadding inside remains miraculously dry."
    elseif item == "crest" then
        return "A heavy bronze crest showing a dragon coiled about a tower. It once hung above the bed in the brides' chamber."
    elseif item == "brass disc" then
        return "An octagonal brass disc from the roof, engraved with an ornate letter D."
    elseif item == "iron key" then
        return "A large iron key taken from the nameless coffin. It is bitterly cold and made for a lock far larger than any ordinary door."
    end
    return "I turn the object over in my hands, but learn nothing more from it."
end

local function getCarryingLines(maxWidth)
    if #inventory == 0 then return { "CARRYING: NOTHING" } end
    local lines = {}
    local line = "CARRYING:"
    for i, item in ipairs(inventory) do
        local name = (ITEM_DATA[item] and ITEM_DATA[item].short) or string.upper(item)
        local candidate = line .. (i == 1 and " " or " / ") .. name
        if gfx.getTextSize(candidate) > maxWidth then
            lines[#lines + 1] = line
            line = name
        else
            line = candidate
        end
    end
    lines[#lines + 1] = line
    return lines
end

-- Escape timer
local escapeTimerStartMs = nil

-- === Speed Run Scoreboard ===
-- Needs a board with this ID, sorted ascending, in the Playdate developer portal.
-- Catalog ranks this board in descending order. More milliseconds left wins.
local SPEEDRUN_BOARD = "fastestescapes"
local cheatedRun = false  -- cheats void the run for the scoreboard
local lastRun = { ms = nil, status = nil, rank = nil }
local scoreboard = { status = "idle", scores = {}, message = nil }

local function formatRunTime(ms)
    local totalSeconds = math.floor((ms or 0) / 1000)
    return string.format("%d:%02d", math.floor(totalSeconds / 60), totalSeconds % 60)
end

local function formatRunTimeWords(ms)
    local totalSeconds = math.floor((ms or 0) / 1000)
    local minutes, seconds = math.floor(totalSeconds / 60), totalSeconds % 60
    local function unit(n, word) return n .. " " .. word .. (n == 1 and "" or "S") end
    if minutes == 0 then return unit(seconds, "SECOND") end
    return unit(minutes, "MINUTE") .. " AND " .. unit(seconds, "SECOND")
end

local function callbackMessage(status)
    if type(status) == "table" then return status.message or status.code end
    return status
end

local function callbackFailed(status)
    return type(status) == "table" and status.code ~= nil and status.code ~= "OK"
end

local function submitRunScore(ms)
    lastRun = { ms = ms, status = "submitting", rank = nil }
    if cheatedRun then
        lastRun.status = "cheated"
        return
    end
    local elapsedMs = math.max(1, math.floor(ms))
    local score = ESCAPE_DURATION_MS - elapsedMs
    if score <= 0 then
        lastRun.status = "error"
        return
    end
    if not (playdate.scoreboards and playdate.scoreboards.addScore) then
        lastRun.status = "unavailable"
        return
    end
    local ok = pcall(playdate.scoreboards.addScore, SPEEDRUN_BOARD, score, function(status, result)
        if callbackFailed(status) then
            lastRun.status = "error"
        else
            lastRun.status = "ok"
            lastRun.rank = result and result.rank
            -- No Wi-Fi: the score is queued on the device and sent later, without a rank
            if not lastRun.rank then lastRun.status = "queued" end
        end
    end)
    if not ok then lastRun.status = "error" end
end

local function loadScoreboard()
    scoreboard = { status = "loading", scores = {}, message = nil }
    if not (playdate.scoreboards and playdate.scoreboards.getScores) then
        scoreboard.status = "error"
        scoreboard.message = "Scoreboards are not available here."
        return
    end
    local ok = pcall(playdate.scoreboards.getScores, SPEEDRUN_BOARD, function(status, result)
        if callbackFailed(status) then
            scoreboard.status = "error"
            scoreboard.message = callbackMessage(status) or "Could not reach the scoreboard."
        else
            scoreboard.status = "ok"
            scoreboard.scores = (result and result.scores) or {}
        end
    end)
    if not ok then
        scoreboard.status = "error"
        scoreboard.message = "Could not reach the scoreboard."
    end
end

local timeUp = false
local lastTimerUpdate = 0
local lastFrameMs = nil
local systemPausedAtMs = nil

-- Room transition system
local roomTransitionState = "none"  -- "none", "showing"
local roomTransitionTimer = nil
local roomTransitionImage = nil
local skipCard = nil  -- long end cards the player may skip: { readyAt = ms, done = function }
local SKIP_DELAY_MS = 2000
local inputLockUntil = 0
local actionLockUntil = 0  -- stops the A that closed a message from also firing the selected option
-- Brief lock so button-mashing through a card can't carry into the next screen
local function lockInput(ms)
    inputLockUntil = playdate.getCurrentTimeMilliseconds() + (ms or 250)
end
local TRANSITION_DURATION = 2000  -- 2 seconds
local transitionQueue = {}  -- For multi-card sequences
local uiEffect = nil

local DEATH_HOLD_MS = 800  -- black screen held after a death fade, before the card

local function startUiEffect(effectType, durationMs, onComplete)
    local fadeMs = durationMs
    if effectType == "deathFade" then durationMs = durationMs + DEATH_HOLD_MS end
    -- Never let a brief flash swallow a pending callback (e.g. a death fade)
    if uiEffect and uiEffect.onComplete and not onComplete then return end
    uiEffect = {
        type = effectType,
        startedAt = currentEpochMs(),
        duration = durationMs,
        fadeMs = fadeMs,
        onComplete = onComplete,
    }
end

local function drawUiEffect()
    if not uiEffect then return end
    local effect = uiEffect
    local progress = clamp((currentEpochMs() - effect.startedAt) / effect.duration, 0, 1)

    gfx.setImageDrawMode(gfx.kDrawModeCopy)
    if effect.type == "blackFlash" then
        gfx.setColor(gfx.kColorBlack)
        gfx.fillRect(0, 0, 400, 240)
    elseif effect.type == "inventoryWipe" then
        local bandWidth = 56
        local x = math.floor(progress * (400 + bandWidth)) - bandWidth
        gfx.setColor(gfx.kColorBlack)
        gfx.fillRect(x, 0, bandWidth, 240)
    elseif effect.type == "deathFade" then
        local fade = clamp((currentEpochMs() - effect.startedAt) / effect.fadeMs, 0, 1)
        gfx.setColor(gfx.kColorBlack)
        if fade < 0.2 then
            for y = 0, 239, 8 do gfx.drawLine(0, y, 399, y) end
        elseif fade < 0.4 then
            for y = 0, 239, 4 do gfx.drawLine(0, y, 399, y) end
        elseif fade < 0.65 then
            for y = 0, 239, 2 do gfx.drawLine(0, y, 399, y) end
        else
            gfx.setColor(gfx.kColorBlack)
            gfx.fillRect(0, 0, 400, 240)
        end
    end

    gfx.setImageDrawMode(gfx.kDrawModeCopy)
    gfx.setColor(gfx.kColorBlack)
    if progress >= 1 then
        uiEffect = nil
        if effect.onComplete then effect.onComplete() end
    end
end

-- Save system
local saveIndex = playdate.datastore.read("saveMeta") or 1
local slotSelection = 1

-- Door puzzle system
-- Listed clockwise as they sit around the hand-drawn dial (assets/shadowkeep-dial.png)
local doorPuzzleWords = {"Bleakheart", "Nocturne", "Shadowkeep", "Bloodlight", "Darkmoor"}
local DIAL_CX, DIAL_CY, DIAL_POINTER_LEN = 103, 120, 68
local DIAL_ANGLES = {333, 34, 106, 185, 258} -- degrees clockwise from 12 o'clock, per word
local DIAL_SLOT_X, DIAL_SLOT_W = 214, 174
local DIAL_SLOT_Y = {10, 56, 99, 146, 190}   -- top of each answer slot
local DIAL_SLOT_H = {37, 36, 38, 36, 36}
local dialAngle, dialCrankTotal = 333, 0
local dialImage = nil
local chapelSelection = 1
local chapelReset = false
local chapelFragments = { "Thorn", "Flower", "Root" }
local chapelOrder = { "Root", "Thorn", "Flower" }
local chapelEdges = { 1, 114, 264, 399 }
local correctSequence = {"Shadowkeep", "Nocturne", "Bloodlight", "Darkmoor", "Bleakheart"}
local selectedWords = {}
local puzzleWordSelection = 1

-- Cheat system
local leftPressCount = 0
local rightPressCount = 0
local downPressCount = 0
local upPressCount = 0

-- Clock puzzle layout: centre of the hands and their lengths, in screen pixels
local CLOCK_CX, CLOCK_CY = 200, 120
local CLOCK_HOUR_LEN, CLOCK_MIN_LEN = 38, 60
local cheatCooldown = 0
-- Test shortcuts are disabled for the Catalog build.
local cheatsArmed = false
-- if playdate.isSimulator then
--     playdate.getSystemMenu():addCheckmarkMenuItem("Test shortcuts", false, function(value)
--         cheatsArmed = value
--     end)
-- end

-- "Options" in the Playdate's own Menu opens the same page as B
playdate.getSystemMenu():addMenuItem("Options", function()
    if gameState == "playing" then
        selectedPauseOption = 1
        drawCache.pauseOptions = nil
        gameState = "pause"
    end
end)

-- === Content Data ===
local introText = [[
I awaken on a bed of rough sacking, the damp clinging to my skin like a shroud. Cold stone presses through the thin mattress, and the air is thick with mildew and something older - something long sealed away.

I am fully clothed. My fingers brush against something in my coat. A pocketwatch, monogrammed with the initials J.H. I flip it open with stiff hands. Half past eleven.

I know nothing. No name. No place. Only the ache in my limbs and the hollow pulse of panic behind my eyes.

The room is barely lit. A sliver of silver light bleeds through cracks in the shutter bolted across the window. The walls, close and sweating with moisture, seem to lean inward.

I sit up, my breath misting in the air. The silence is deep, but not empty. It watches me.

A distant howl rises, low and mournful. A wolf. Behind it, fainter still: are those footsteps? Slow. Deliberate. Somewhere beyond the wall.

Who am I? Why am I here?

And, God help me… who is coming?
]]

-- Room data structure - FIXED ROOM 3
local rooms = {
    bedroom = {  -- ROOM 6 (starting room)
        description = "I am in a dark bedroom. Damp blooms across the walls, and the ancient timbers creak though the air is still. There is a door to the west and another to the east.",
        baseOptions = {
            { text = "Go west", target = "hallway" },
            { text = "Go east", target = "cupboard" },
            { text = "Examine the bed", action = "Dust rises from the sacking as I search the bed. Beneath the pillow my fingers close around a small iron key. I take it.", item = "key" },
            { text = "Look around", action = "A tarnished mirror hangs opposite an unlit candle. One floorboard beside the bed sits higher than the rest, its nails worked loose by age - or by frequent hands." }
        }
    },
    hallway = {  -- ROOM 5
        description = "I step into a narrow hallway. Grotesque portraits crowd the walls, their varnished faces almost lost to shadow. A staircase climbs above me, and doors lead east and west.",
        baseOptions = {
            { text = "Go east", target = "bedroom" },
            { text = "Go west", target = "corridor" },
            { text = "Examine the paintings", action = "Generations of the same pale family stare down at me. One portrait shows a young man with a raven on his sleeve. The brass plate reads: 'The heir who never wore the crown.' Beneath the largest portrait, an old oil lamp burns faintly in a shallow alcove." },
            { text = "Go upstairs", target = "attic" }
        }
    },
    corridor = {  -- ROOM 4
        description = "I enter a long stone corridor. Moisture beads on the walls and trickles between the blocks like black tears. The passage continues east and west.",
        baseOptions = {
            { text = "Go east", target = "hallway" },
            { text = "Go west", target = "stair_top" }
        }
    },
    stair_top = {  -- ROOM 3 - CORRECTED TO ONLY HAVE EAST AND DOWN
        description = "I stand at the head of a spiral staircase worn hollow by countless feet. It coils down into a darkness my lamp cannot reach. The corridor lies east; the steps descend below.",
        baseOptions = {
            { text = "Go east", target = "corridor" },
            { text = "Go down", target = "lower_level" }
        }
    },
    lower_level = {  -- ROOM 8
        description = "I descend to a low, airless chamber. Rotten shelves sag beneath cloudy jars, corroded tools and bundles of nameless dried things. Something small scuttles behind the woodwork.",
        baseOptions = {
            { text = "Go up", target = "stair_top" }
        }
    },
    laughter_room = {  -- ROOM 9
        description = "A woman's laughter drifts along the passage, joined by another, then a third. It is lovely and utterly without warmth. Ways lead east and west. A cobwebbed stone alcove is set into the wall.",
        baseOptions = {
            { text = "Go west", target = "lower_level" },
            { text = "Go east", target = "locked_door_room" }
        }
    },
    locked_door_room = {  -- ROOM 10
        description = "A massive oak door blocks the eastern wall, bound in iron and blackened with age. It has no keyhole, only a curious brass dial. The passage returns west.",
        baseOptions = {
            { text = "Go west", target = "laughter_room" }
        }
    },
    upper_landing = {  -- ROOM 11
        description = "I step onto a broad landing where the air is sharply colder. A second spiral staircase winds down into the castle's depths. A passage leads east; the dial door stands open to the west.",
        baseOptions = {
            { text = "Go west", target = "locked_door_room" },
            { text = "Go east", target = "source_room" },
            { text = "Go down staircase", target = "lower_staircase" }
        }
    },
    source_room = {  -- ROOM 12
        description = "The eastern doorway stands open. Beyond it, the women's laughter is close enough to feel against my skin. Whatever waits inside already knows I am here. I should not cross the threshold empty-handed.",
        baseOptions = {
            { text = "Go west", target = "upper_landing" },
            { text = "Go east", target = "vampire_lair" }
        }
    },
    vampire_lair = {  -- ROOM 14
        description = "I enter, and the laughter stops as if cut by a knife. Three beautiful women sit upon a great bed, pale as moonlight. Their smiles reveal nothing. Together, they beckon me closer.",
        baseOptions = {
            { text = "Go west", target = "source_room" },
            { text = "Go to the women", target = "vampire_encounter" }
        }
    },
    secret_passage = {  -- ROOM 15
        description = "I slip behind the bookcase into a passage too old to appear on any plan. The air tastes of dust and sealed earth. Ahead, the stone floor slopes down into darkness.",
        baseOptions = {
            { text = "Go west", target = "vampire_lair" }
        }
    },
    tunnel_dead = {  -- MAZE DEAD END (exit is built in buildRoomOptions)
        description = "The tunnel ends beneath a fall of rubble. A skeletal hand reaches from the stones, still clutching a rusted lantern. My lamp flame shrinks and hangs perfectly still. There is only one way to go: back.",
        baseOptions = {}
    },
    tunnel_gate = {
        description = "An iron gate bars the tunnel. The bars run straight into the rock. There is no lock or handle, only a broad iron plate at the centre.",
        baseOptions = {
            { text = "Go back", target = "tunnel_7" }
        }
    },
    clock_door = {  -- ROOM 16
        description = "A vast iron door fills the tunnel, its centre fashioned into a great clock face. The hands are frozen at half past eleven - the same hour as my pocketwatch. Words are cut into the stone above.",
        baseOptions = {
            { text = "Go back", target = "tunnel_gate" },
            { text = "Read the lettering", action = "The inscription reads: 'Tell the hour the dead awake, and the way shall open.' A crank handle protrudes from the clock face, cold and slick beneath my hand." }
        }
    },
    crypt = {  -- ROOM 17
        description = "Stone coffins line a low vaulted crypt. The air is dry as old paper, yet I can smell roses beneath the dust. A great coffin stands at the centre, its lid bearing a deep, empty hollow.",
        baseOptions = {
            { text = "Go back", target = "clock_door" },
            { text = "Examine the coffins", action = "Their names have been worn smooth by centuries of damp and prayer. The largest coffin alone bears no name - only scratches around the lid, as though it has been opened many times." }
        }
    },
    chapel = {  -- ROOM 18
        description = "I emerge into a ruined chapel. Moonlight pours through the shattered window above the altar. An iron gate bars the far wall, and beyond it lies the open night. Behind me, somewhere below, footsteps touch stone.",
        baseOptions = {
            { text = "Go down the stairs", target = "crypt" }
        }
    },
    lower_staircase = {  -- ROOM 13
        description = "I descend into a vaulted cellar. Casks crowd the walls beneath veils of web, and the sharp smell of lamp oil cuts through the mould. Something has disturbed the dust between the stairs and the far corner.",
        baseOptions = {
            { text = "Go up", target = "upper_landing" }
        }
    },
    attic = {  -- ROOM 2
        description = "I climb into an attic where darkness presses close around the feeble lamp flame. The shapes of trunks and sheeted furniture crouch beneath the rafters. A wooden hatch leads to the roof.",
        baseOptions = {
            { text = "Go downstairs", target = "hallway" },
            { text = "Climb through hatch", target = "roof" }
        }
    },
    roof = {  -- ROOM 1
        description = "I emerge onto the castle roof. The wind claws at my coat and the cold bites to the bone. Far below, the mountains are a black sea. There are shallow holds in the outer wall, but the drop is dreadful. The hatch leads back down.",
        baseOptions = {
            { text = "Go down through hatch", target = "attic" },
            { text = "Climb down wall", action = "I lower myself over the edge and feel for the first indentation. My numb fingers find purchase, then another, then another. Then the old stone crumbles beneath my hand. For a moment I hang in the dark, and then there is only the wind, and the ground rushing up." }
        }
    },
    cupboard = {  -- ROOM 7
        description = "I enter a cramped antechamber, abandoned beneath a fur of dust. In the corner sits a familiar leather suitcase. The sight of it stirs something painful at the edge of my memory.",
        baseOptions = {
            { text = "Go west", target = "bedroom" }
        }
    }
}

-- The count draws closer as the clock runs down (ordered most to least time remaining)
local TIME_WARNINGS = {
    { remainingMs = 20 * 60 * 1000, key = "warn20", sound = "door-creek", text = "Far below, a heavy door groans open. A breath of colder air moves through the castle. Then silence." },
    { remainingMs = 15 * 60 * 1000, key = "warn15", sound = "door-knock", text = "Three slow knocks sound somewhere below: patient, polite, impossible to mistake. Then nothing. He is searching the castle room by room." },
    { remainingMs = 10 * 60 * 1000, key = "warn10", sound = "footsteps", text = "Footsteps climb the stairs beneath me, slow and unhurried. He is in no rush. He knows the doors, the passages - and that I cannot leave." },
    { remainingMs = 5 * 60 * 1000, key = "warn5", sound = "footsteps-close", text = "The footsteps are on my floor now. A cold draught gutters the nearest flame. From beyond the wall, a man's voice softly murmurs my name: Jonathan." },
    { remainingMs = 1 * 60 * 1000, key = "warn1", sound = "heartbeat", loop = true, text = "The pocketwatch ticks louder than my heart. One minute to midnight. A shadow passes beneath the door, and the footsteps stop." },
}

-- Rooms that borrow another room's card
local roomCards = {
    tunnel_1 = "secret_passage",
    tunnel_2 = "secret_passage",
    tunnel_3 = "secret_passage",
    tunnel_dead = "maze_dead",
}

-- The tunnel maze: seven junctions, each with a landmark the map labels.
-- Every junction offers all four directions; one leads on, one leads back, the rest are dead ends.
local MAZE_MOVES = { "N", "E", "N", "E", "N", "E", "N" }  -- the way through, junction to junction
local MAZE_LANDMARKS = {
    { label = "Chains", text = "Rusted chains hang from the ceiling, gently swaying though I feel no draught." },
    { label = "Skull", text = "A human skull grins from a niche, a tarnished coin clenched between its teeth." },
    { label = "Pool", text = "Black water fills a hollow in the floor. Something pale moves beneath its surface." },
    { label = "Faces", text = "Tormented faces are carved into the stone, every mouth open in a silent scream." },
    { label = "Candles", text = "Dead candle stubs encircle a faded symbol scratched into the floor." },
    { label = "Bones", text = "A heap of gnawed bones fills one corner. Some are disturbingly fresh." },
    { label = "Bracket", text = "A rusted iron bracket juts from the wall, long empty of its torch." },
}
local DIR_NAME = { N = "north", E = "east", S = "south", W = "west" }
local DIR_DELTA = { N = { 0, -1 }, E = { 1, 0 }, S = { 0, 1 }, W = { -1, 0 } }
local DIR_OPPOSITE = { N = "S", E = "W", S = "N", W = "E" }
local MAZE = {}  -- grid position of each junction, used to draw the map
do
    local gx, gy = 0, 0
    for i, landmark in ipairs(MAZE_LANDMARKS) do
        local arrival = (i == 1) and "N" or MAZE_MOVES[i - 1]
        local prevRoom = (i == 1) and "secret_passage" or ("tunnel_" .. (i - 1))
        local nextRoom = (i == #MAZE_MOVES) and "tunnel_gate" or ("tunnel_" .. (i + 1))
        local options = {}
        for _, dir in ipairs({ "N", "E", "S", "W" }) do
            local target = "tunnel_dead"
            if dir == DIR_OPPOSITE[arrival] then
                target = prevRoom
            elseif dir == MAZE_MOVES[i] then
                target = nextRoom
            end
            options[#options + 1] = { text = "Go " .. DIR_NAME[dir], target = target }
        end
        rooms["tunnel_" .. i] = { description = landmark.text .. " The tunnel branches in every direction.", baseOptions = options }
        roomCards["tunnel_" .. i] = "maze_" .. i
        MAZE[i] = { label = landmark.label, gx = gx, gy = gy }
        gx = gx + DIR_DELTA[MAZE_MOVES[i]][1]
        gy = gy + DIR_DELTA[MAZE_MOVES[i]][2]
    end
    MAZE.door = { gx = gx, gy = gy }
end

local function markMapVisited(roomName)
    flags.mapVisited = flags.mapVisited or {}
    if roomName == "secret_passage" then
        flags.mapVisited.entrance = true
        return
    end

    local tunnelNumber = tonumber(string.match(roomName or "", "^tunnel_(%d+)$"))
    if tunnelNumber then
        flags.mapVisited.entrance = true
        flags.mapVisited["junction" .. tunnelNumber] = true
    elseif roomName == "clock_door" or roomName == "crypt" or roomName == "chapel" then
        flags.mapVisited.door = true
    end
end

local function ensureMapHistory()
    if flags.mapVisited then
        markMapVisited(currentRoom)
        return
    end

    -- Older saves pre-date exploration tracking. Infer the travelled portion
    -- from the current position so their maps do not appear to forget progress.
    flags.mapVisited = { entrance = true }
    local tunnelNumber = tonumber(string.match(currentRoom or "", "^tunnel_(%d+)$"))
    if tunnelNumber then
        for i = 1, tunnelNumber do flags.mapVisited["junction" .. i] = true end
    elseif currentRoom == "clock_door" or currentRoom == "crypt" or currentRoom == "chapel" then
        for i = 1, #MAZE do flags.mapVisited["junction" .. i] = true end
        flags.mapVisited.door = true
    end
end

-- Illustrations shown before an action's message
local ACTION_CARDS = {
    ["Inspect the emblems"] = "clock-emblems",
    ["Examine the alcove"] = "torn_page",
    ["Light the lamp"] = "lit-lamp",
    ["Place the crest"] = "open_coffin",
    ["Read Cantus Inferni"] = "cantus_inferni-death",
    ["Take the crest"] = "crest_taken",
}

-- Clue illustrations stay visible until the player is ready to read on.
local CLUE_CARDS = {
    ["roof-disc"] = true,
    ["tunnel-gate"] = true,
    ["clock-emblems"] = true,
    ["torn_page"] = true,
    ["crypt_hollow"] = true,
    ["crest"] = true,
}

local ENDING_TEXT = "The gate screams open and I run into the night, mountain air burning in my lungs. Behind me, deep within the castle, a clock begins to strike midnight.\n\nMina. Her name returns first, then her face, bright as sunrise. I remember who I am. I remember why I must live.\n\nAt the forest's edge I look back. A tall figure stands at the open gate, motionless beneath the moon. Then, unhurried, the footsteps begin to follow.\n\nTHE END"


-- === UI Primitives ===

-- Menu renderer with properly sized background
local function drawSimpleMenu(title, options, selectedIndex, coords, params)
    coords = coords or {}
    params = params or {}
    local titleX = coords.titleX or 40
    local titleY = coords.titleY or 40
    local optionX = coords.optionX or 40
    local optionStartY = coords.optionStartY or 80
    local optionSpacing = coords.optionSpacing or 20

    -- Only draw background if there's a title or we're in pause menu
    if params.background ~= false and ((title and title ~= "") or gameState == "pause") then
        -- Calculate the actual width needed for the menu
        local maxWidth = 0
        
        -- Check title width
        if title and title ~= "" then
            local titleWidth = gfx.getTextSize(title)
            maxWidth = math.max(maxWidth, titleWidth)
        end
        
        -- Check option widths
        for i, option in ipairs(options) do
            local prefix = (i == selectedIndex) and "> " or "  "
            local text = prefix .. option
            local textWidth = gfx.getTextSize(text)
            maxWidth = math.max(maxWidth, textWidth)
        end
        
        -- Draw a properly sized dark background rectangle
        gfx.setImageDrawMode(gfx.kDrawModeCopy)
        gfx.setColor(gfx.kColorBlack)
        local menuHeight = 20 + (#options * optionSpacing) + 20
        local menuWidth = maxWidth + 20  -- Add some padding
        gfx.fillRect(titleX - 10, titleY - 10, menuWidth, menuHeight)
    end
    
    -- Use FillWhite mode for white text
    gfx.setImageDrawMode(gfx.kDrawModeFillWhite)
    
    if title and title ~= "" then
        gfx.drawText(title, titleX, titleY)
    end

    for i, option in ipairs(options) do
        local prefix = (i == selectedIndex) and "> " or "  "
        gfx.drawText(prefix .. option, optionX, optionStartY + i * optionSpacing)
    end
    
    -- Reset drawing mode
    gfx.setImageDrawMode(gfx.kDrawModeCopy)
end

-- Optimized inventory bar with caching
local function drawScrollbar(x, y, height, scrollY, contentHeight)
    if contentHeight > height then
        local thumbHeight = math.max(10, height * (height / contentHeight))
        local thumbY = y + (scrollY / (contentHeight - height)) * (height - thumbHeight)
        gfx.setColor(gfx.kColorBlack)
        gfx.drawRect(x, y, 4, height)
        gfx.fillRect(x, thumbY, 4, thumbHeight)
    end
end

-- Optimized text drawing with measurement caching
local measureImage = gfx.image.new(1, 1)
local function drawScrollableText(text, scrollY, viewX, viewY, viewW, viewH, isIntro)
    gfx.pushContext(measureImage)
    local textW = viewW - 12  -- gutter so words never touch the scroll bar
    local _, textHeight = gfx.drawTextInRect(text, 0, 0, textW, 1000)
    gfx.popContext()

    gfx.setClipRect(viewX, viewY, viewW, viewH)
    gfx.setColor(gfx.kColorBlack)
    gfx.setImageDrawMode(gfx.kDrawModeCopy)
    gfx.drawTextInRect(text, viewX, viewY - (scrollY or 0), textW, textHeight)
    gfx.clearClipRect()

    local maxScroll = math.max(0, textHeight - viewH)
    drawScrollbar(viewX + viewW, viewY, viewH, scrollY or 0, textHeight)

    if isIntro then
        gfx.setImageDrawMode(gfx.kDrawModeCopy)
        gfx.setColor(gfx.kColorBlack)
        if (scrollY or 0) < maxScroll then
            gfx.drawText("Crank: scroll   B: Top", 20, viewY + viewH + 10)
            gfx.drawLine(366, viewY + viewH + 14, 371, viewY + viewH + 19)
            gfx.drawLine(371, viewY + viewH + 19, 376, viewY + viewH + 14)
        else
            gfx.drawText("B: Top   A: Continue", 20, viewY + viewH + 10)
        end
    end

    return textHeight, maxScroll
end

local function drawWarningCard(minutes, text, scrollY)
    local unit = (minutes == 1) and "minute" or "minutes"
    local cardText = "You have " .. minutes .. " " .. unit .. " remaining\n\n" .. text

    gfx.setImageDrawMode(gfx.kDrawModeCopy)
    gfx.setColor(gfx.kColorBlack)
    gfx.fillRect(0, 0, 400, 240)

    gfx.pushContext(measureImage)
    local _, textHeight = gfx.drawTextInRect(cardText, 0, 0, 348, 1000)
    gfx.popContext()

    gfx.setClipRect(20, 20, 360, 180)
    gfx.setImageDrawMode(gfx.kDrawModeFillWhite)
    gfx.drawTextInRect(cardText, 20, 20 - (scrollY or 0), 348, textHeight)
    gfx.clearClipRect()

    local textMaxScroll = math.max(0, textHeight - 180)
    gfx.setColor(gfx.kColorWhite)
    if textMaxScroll > 0 then
        local thumbHeight = math.max(10, 180 * (180 / textHeight))
        local thumbY = 20 + ((scrollY or 0) / textMaxScroll) * (180 - thumbHeight)
        gfx.drawRect(380, 20, 4, 180)
        gfx.fillRect(380, thumbY, 4, thumbHeight)
    end
    if (scrollY or 0) < textMaxScroll then
        gfx.drawLine(366, 216, 371, 221)
        gfx.drawLine(371, 221, 376, 216)
    end
    gfx.setImageDrawMode(gfx.kDrawModeFillWhite)
    local footer
    if textMaxScroll > 0 and (scrollY or 0) < textMaxScroll then
        footer = "Crank: scroll   B: Top"
    elseif textMaxScroll > 0 then
        footer = "B: Top   A: Continue"
    else
        footer = "A: Continue"
    end
    gfx.drawText(footer, 20, 214)
    gfx.setImageDrawMode(gfx.kDrawModeCopy)
    gfx.setColor(gfx.kColorBlack)

    return textMaxScroll
end

local function drawMoreIndicator(x, y, color)
    gfx.setImageDrawMode(gfx.kDrawModeCopy)
    gfx.setColor(color or gfx.kColorBlack)
    gfx.drawLine(x, y, x + 5, y + 5)
    gfx.drawLine(x + 5, y + 5, x + 10, y)
end

local function drawControlFooter(text)
    gfx.setImageDrawMode(gfx.kDrawModeCopy)
    gfx.setColor(gfx.kColorBlack)
    gfx.fillRect(0, 208, 400, 32)
    gfx.setImageDrawMode(gfx.kDrawModeFillWhite)
    gfx.drawText(text, 12, 216)
    gfx.setImageDrawMode(gfx.kDrawModeCopy)
    gfx.setColor(gfx.kColorBlack)
end

-- === Room Transition System ===
local function showNextTransition()
    if #transitionQueue == 0 then return end
    local transition = table.remove(transitionQueue, 1)

    local function finish()
        if transition.setRoom then
            currentRoom = transition.setRoom
            markMapVisited(currentRoom)
            selectedOption = 1
            textScrollY = 0
        end

        if #transitionQueue > 0 then
            showNextTransition()
        else
            roomTransitionState = "none"
            roomTransitionImage = nil
            lockInput()
        end
    end

    -- Cards that haven't been drawn yet are skipped rather than stalling the game
    roomTransitionImage = transition.image and loadRoomImage(transition.image)
    if not roomTransitionImage then
        finish()
        return
    end

    roomTransitionState = "showing"
    roomTransitionTimer = playdate.timer.new(TRANSITION_DURATION)
    roomTransitionTimer.timerEndedCallback = finish
end

local function resetToMenu()
    stopLoopedSfx()
    uiEffect = nil
    playdate.display.setOffset(0, 0)
    if screenShakeTimer then
        screenShakeTimer:remove()
        screenShakeTimer = nil
    end
    if tollTimer then
        tollTimer:remove()
        tollTimer = nil
    end
    roomTransitionState = "none"
    roomTransitionImage = nil
    gameState = "menu"
    currentRoom = "bedroom"
    inventory = {}
    flags = {}
    selectedOption = 1
    selectedMenuOption = 1
    textScrollY = 0
    escapeTimerStartMs = nil
    timeUp = false
    -- Force music update and clear screen to ensure menu displays properly
    currentMusicState = ""
    gfx.clear()
end

-- Shown after any failed attempt, following its own death card or message
local function gameOverThenMenu()
    stopLoopedSfx()
    playSfx("game-over", 1)
    local cardImage = loadRoomImage("game-over")
    if not cardImage then
        resetToMenu()
        return
    end
    gameState = "playing"  -- drawRoom is what renders the card
    roomTransitionImage = cardImage
    roomTransitionState = "showing"
    local function done()
        skipCard = nil
        resetToMenu()
    end
    skipCard = { readyAt = playdate.getCurrentTimeMilliseconds() + SKIP_DELAY_MS, done = done, stopSound = true, hint = "A: Return to title" }
    roomTransitionTimer = playdate.timer.new(7000, done)
end

local DANGEROUS_ROOMS = {
    source_room = true,
    vampire_lair = true,
    tunnel_dead = true,
    clock_door = true,
    crypt = true,
    chapel = true,
}

local function startRoomTransition(newRoom)
    transitionQueue = {}

    if DANGEROUS_ROOMS[newRoom] and not (newRoom == "vampire_lair" and flags.vampireEncountered) then
        startUiEffect("blackFlash", 110)
    end
    
    if newRoom == "attic" and currentRoom == "hallway" then
        -- Special case: stairs sequence (ROOM 5 → ROOM 2)
        table.insert(transitionQueue, { image = "stairs", setRoom = nil })
        table.insert(transitionQueue, { image = "attic", setRoom = "attic" })
    elseif newRoom == "stair_top" then
        -- Special case: use staircase_top card for ROOM 3
        table.insert(transitionQueue, { image = "staircase_top", setRoom = "stair_top" })
    elseif newRoom == "upper_landing" then
        -- Special case: use staircase_top card for ROOM 11
        table.insert(transitionQueue, { image = "staircase_top", setRoom = "upper_landing" })
    elseif newRoom == "source_room" then
        -- Special case: use vampire women card for ROOM 12
        table.insert(transitionQueue, { image = "lair_doorway", setRoom = "source_room" })
    elseif (newRoom == "crypt" and currentRoom == "vampire_lair") or (newRoom == "vampire_lair" and currentRoom == "crypt") then
        -- The crest shaft, in either direction
        table.insert(transitionQueue, { image = "shaft", setRoom = nil })
        table.insert(transitionQueue, { image = newRoom == "crypt" and "crypt" or (loadRoomImage("lair_return") and "lair_return" or "14_vampire_women"), setRoom = newRoom })
    elseif newRoom == "vampire_lair" then
        -- The women are only present on the first entrance. Once they have
        -- vanished, returning from the passage should show the empty lair.
        local lairCard = flags.vampireEncountered and "lair_return" or "14_vampire_women"
        table.insert(transitionQueue, { image = lairCard, setRoom = "vampire_lair" })
    elseif newRoom == "escape" then
        local runMs = escapeTimerStartMs and (currentEpochMs() - escapeTimerStartMs) or nil
        escapeTimerStartMs = nil  -- stop the clock, you made it
        local endingText = ENDING_TEXT
        if runMs then
            submitRunScore(runMs)
            endingText = ENDING_TEXT .. "\n\nESCAPED IN " .. formatRunTimeWords(runMs)
        end
        stopLoopedSfx()
        playSfx("escape", 1)
        local function showEnding()
            skipCard = nil
            roomTransitionState = "none"
            roomTransitionImage = nil
            messageToShow = endingText
            tollSfx("bell", 12, 2500)
            flags.gameWonPending = true
            textScrollY = 0
            gameState = "message"
        end
        roomTransitionImage = loadRoomImage("escape")
        if roomTransitionImage then
            roomTransitionState = "showing"
            skipCard = { readyAt = playdate.getCurrentTimeMilliseconds() + SKIP_DELAY_MS, done = showEnding, stopSound = true }
            roomTransitionTimer = playdate.timer.new(8000)
            roomTransitionTimer.timerEndedCallback = showEnding
        else
            showEnding()
        end
        return
    elseif newRoom == "death" then
        -- Special case: death sequence
        if not deathSound then
            deathSound = playdate.sound.fileplayer.new("assets/death")
        end
        if deathSound then
            deathSound:play()
        end
        
        roomTransitionState = "fading"
        roomTransitionImage = nil
        startUiEffect("deathFade", 400, function()
            -- Show death card for 5 seconds after the fade completes
            roomTransitionImage = loadRoomImage("death")
            roomTransitionState = "showing"
            roomTransitionTimer = playdate.timer.new(5000)
            roomTransitionTimer.timerEndedCallback = function()
                gameOverThenMenu()
            end
        end)
        return
    else
        -- Normal room transition
        table.insert(transitionQueue, { image = roomCards[newRoom] or newRoom, setRoom = newRoom })
    end
    
    showNextTransition()
end

local function startBedroomIntro()
    transitionQueue = {{ image = "bedroom", setRoom = "bedroom" }}
    showNextTransition()
end

local function isInTransition()
    return roomTransitionState ~= "none"
end

-- === Room Logic (Optimized) ===
local function buildRoomOptions()
    local room = rooms[currentRoom]
    if not room then
        currentRoom = "bedroom"
        room = rooms[currentRoom]
    end
    
    -- Start with base options
    room.options = {}
    room.shownDescription = room.description
    for i = 1, #room.baseOptions do
        room.options[i] = room.baseOptions[i]
    end

    -- Add conditional options based on current room and state
    if currentRoom == "bedroom" then
        if flags.lookedAroundBedroom and not table.contains(inventory, "map") then
            table.insert(room.options, { text = "Lift the floorboard", action = "The loose board rises with a sigh of old nails. Beneath it lies an oilcloth packet containing a hand-drawn tunnel map. In the margin, a faded hand has written: 'Seven turns to the iron door. Trust the landmarks.'", item = "map" })
        end
    elseif currentRoom == "hallway" then
        if flags.examinedPaintings and not table.contains(inventory, "lamp") then
            table.insert(room.options, 3, { text = "Take the lamp", action = "I lift the old lamp from its alcove. The tiny flame bends toward me, flickering faintly but refusing to die.", item = "lamp" })
        end
    elseif currentRoom == "attic" then
        if not flags.lampLit then
            room.shownDescription = "I climb into an attic where darkness presses close on every side. The shapes of trunks and sheeted furniture crouch beneath the rafters. A wooden hatch leads to the roof."
        end
        if not flags.roofDiscTaken and not flags.tunnelGateOpen then
            room.shownDescription = room.shownDescription .. " In the moonlight above the hatch, something glints against the parapet."
        end
        if table.contains(inventory, "lamp") and flags.lampLit then
            table.insert(room.options, { text = "Look around", action = "By the lamp's unsteady glow I make out trunks stacked beneath the rafters and furniture shrouded like bodies. One trunk has a small, rusted lock." })
            if flags.lookedAroundAttic and not flags.trunkOpened then
                if table.contains(inventory, "key") then
                    table.insert(room.options, { text = "Open trunk", action = "The key turns and the lock breaks with a sharp crack. Inside, wrapped in funeral cloth, lies a small leather book. As I lift it free, the lamp gutters, coughs and dies. The oil is spent. Darkness closes over me.", item = "book", removeItem = "key" })
                else
                    table.insert(room.options, { text = "Open trunk", action = "The lid shifts, but the rusted lock holds fast. I need a key." })
                end
            end
        else
            table.insert(room.options, { text = "Look around", action = "The darkness is absolute. I hear the dry whisper of something moving among the rafters, but I can see nothing." })
        end
    elseif currentRoom == "roof" then
        if flags.roofDiscTaken or flags.tunnelGateOpen then
            table.insert(room.options, { text = "Look around", action = "Wind whistles through the crack in the parapet where the brass disc lay." })
        else
            table.insert(room.options, { text = "Look around", card = "roof-disc", action = "Something catches the moonlight in a crack in the parapet. An octagonal brass disc lies wedged in the stone, an ornate letter D engraved on its face." })
            if flags.roofDiscSeen then
                table.insert(room.options, { text = "Take the brass disc", action = "I work the brass disc loose and slip it into my pocket.", item = "brass disc" })
            end
        end
    elseif currentRoom == "cupboard" then
        -- Add suitcase interactions
        table.insert(room.options, { text = "Examine suitcase", action = "It is mine. I recognise the worn leather, the dented brass corners, even the pale scar beside the clasp. How did my suitcase come to be here when I cannot remember arriving?" })
        
        if flags.examinedSuitcase then
            if not flags.openedSuitcase then
                table.insert(room.options, { text = "Open suitcase", action = "Inside, nestled in blue silk, lies an ornate silver cross on a chain. At once I remember gentle hands fastening it at my throat - a gift from my beloved fiancee." })
            else
                if not table.contains(inventory, "cross") then
                    table.insert(room.options, { text = "Take silver cross", action = "I lift the cross and fasten it around my neck. The silver is cold, but its familiar weight steadies me.", item = "cross" })
                end
            end
        end
    elseif currentRoom == "lower_level" then
        -- Force add the missing option for ROOM 8
        table.insert(room.options, { text = "Go east", target = "laughter_room" })
        if not table.contains(inventory, "tinderbox") and not flags.tinderboxUsed then
            if flags.searchedShelves then
                table.insert(room.options, { text = "Take the tinderbox", action = "I slip the little tin tinderbox into my pocket. It is heavier than it looks, and by some mercy its flint and wadding are still dry.", item = "tinderbox" })
            else
                table.insert(room.options, { text = "Search the shelves", action = "The rotten shelves crawl with pale beetles. I move aside jars of cloudy liquid, a surgeon's saw and a bundle of black feathers. Behind them sits a small tin tinderbox." })
            end
        end
    elseif currentRoom == "laughter_room" then
        if flags.vampireEncountered then
            room.shownDescription = "The passage is quiet now. Ways lead east and west. A cobwebbed stone alcove is set into the wall."
        end
        table.insert(room.options, { text = "Examine the alcove", action = "Behind the cobwebs I find a torn page, written in a woman's hurried hand: 'Jonathan - wear the silver cross I gave you, and never be without it. Do not sing the Song of Hell. It calls what should remain asleep. If you find the books, seek only the Hidden Way. M.' The initial makes my heart ache." })
    elseif currentRoom == "lower_staircase" then
        local casksText = "Most of the casks have collapsed into blackened hoops and staves. One remains sealed; the mark burned into its head identifies lamp oil. I need something to carry it in."
        if flags.lampFilled then
            casksText = "The cask still smells sharp and cold. My lamp already has enough oil."
        elseif flags.lampLit then
            casksText = "One sealed cask still holds lamp oil. My lamp is burning for now."
        elseif table.contains(inventory, "lamp") then
            casksText = "Most of the casks have rotted through, but one remains sealed and heavy with lamp oil. My own lamp is dry. There should be enough here to fill it."
        end
        table.insert(room.options, { text = "Examine the casks", action = casksText })
        if table.contains(inventory, "lamp") and flags.examinedCasks and flags.lampOut then
            if not flags.lampFilled then
                table.insert(room.options, { text = "Fill the lamp with oil", action = "I drive the little tap into the cask. Clear oil threads into the lamp, sharp-smelling and cold, until the reservoir is full." })
            elseif not flags.lampLit then
                if table.contains(inventory, "tinderbox") then
                    table.insert(room.options, { text = "Light the lamp", action = "The tinderbox sparks on the third strike. The wick catches, and warm yellow light pushes the cellar shadows back into their corners. The spent tinderbox is of no further use, and I leave it behind.", removeItem = "tinderbox" })
                else
                    table.insert(room.options, { text = "Try to light the lamp", action = "The lamp is full, but without a spark the wet wick remains black. I need something with which to light it." })
                end
            end
        end
    elseif currentRoom == "secret_passage" then
        if flags.lampLit then
            room.shownDescription = "I slip behind the bookcase into a passage too old to appear on any plan. My lamp pushes back the dark, revealing a narrow tunnel that slopes deep into the rock."
            table.insert(room.options, { text = "Follow the tunnel", target = "tunnel_1" })
        else
            table.insert(room.options, { text = "Go further in", action = "Beyond the first bend the darkness is absolute. Loose stones rattle away beneath my shoe and fall for several seconds. One more blind step could break my neck. I need a light." })
            if flags.warnedAboutDark then
                table.insert(room.options, { text = "Risk the dark", card = "hidden-way-death", deathSound = "hidden-way-grab", action = "I edge forward with one hand against the wall. Stone scrapes behind me. Cold fingers close around my wrist and pull. My feet find nothing. The last thing I hear is my own breath caught in my throat." })
            end
        end
    elseif currentRoom == "tunnel_dead" then
        room.options = { { text = "Go back", target = flags.deadFrom or "tunnel_1" } }
    elseif currentRoom == "tunnel_gate" then
        if flags.tunnelGateOpen then
            room.shownDescription = "The iron gate stands open. The brass disc sits flush in its plate. The tunnel continues towards the clock door."
            table.insert(room.options, { text = "Go through the gate", target = "clock_door" })
            table.insert(room.options, { text = "Examine the gate", card = "tunnel-gate-open", action = "The bars are clear of the passage. The engraved D remains visible in the gate's iron plate." })
        else
            table.insert(room.options, { text = "Examine the gate", card = "tunnel-gate", action = "An octagonal recess is sunk into the iron plate. Something shaped to fit might release the gate." })
            if flags.examinedTunnelGate and table.contains(inventory, "brass disc") then
                table.insert(room.options, { text = "Place the disc", card = "tunnel-gate-open", action = "I press the brass disc into the recess. It clicks into place, and the gate grinds open. The disc stays seated in the plate.", removeItem = "brass disc" })
            end
        end
    elseif currentRoom == "clock_door" then
        if flags.clockSolved then
            room.shownDescription = "The great iron door stands open, its clock hands fixed at twelve. Beyond lies a vaulted darkness and the scent of dust, stone and long-dead roses."
            table.insert(room.options, { text = "Go through the door", target = "crypt" })
        else
            table.insert(room.options, { text = "Turn the clock hands", target = "clockPuzzle" })
            room.options[2] = { text = "Inspect the emblems", action = "A crown, a tower and a raven circle the lock. The inscription reads: 'Set the sign of the heir who never wore the crown. Then tell the hour the dead awake.' A worn engraving shows the moon at its highest point." }
            if flags.examinedEmblems then
                if flags.clockEmblem then
                    room.shownDescription = room.description .. " The " .. string.lower(flags.clockEmblem) .. " sits beneath the notch."
                end
                for _, emblem in ipairs({ "Crown", "Tower", "Raven" }) do
                    table.insert(room.options, { text = "Set " .. emblem, emblem = emblem, action = "I turn the ring until the " .. string.lower(emblem) .. " rests beneath the notch." })
                end
            end
        end
    elseif currentRoom == "crypt" then
        if flags.coffinOpen then
            table.insert(room.options, { text = "Examine the lid", action = "The bronze crest sits flush in the lid. The coffin has slid aside, leaving the stair exposed." })
        else
            table.insert(room.options, { text = "Examine the lid", action = "The hollow is precisely shaped: a dragon coiled around a high tower. Whatever once fitted here was removed deliberately. I have seen that crest elsewhere in the castle - above the great bed.", card = "crypt_hollow" })
        end
        if flags.examinedCoffin and not flags.coffinOpen and table.contains(inventory, "crest") then
            table.insert(room.options, { text = "Place the crest", action = "I press the bronze crest into the hollow. It fits perfectly. Hidden machinery groans, and the coffin grinds aside. It is empty. Whatever slept here is awake and walking the castle above. Beneath it, a stair climbs into darkness; on the faded satin lies a heavy iron key.", removeItem = "crest" })
        end
        if flags.coffinOpen then
            room.shownDescription = "Stone coffins line the low crypt. The nameless coffin has ground aside, exposing a narrow stair that climbs toward a thread of moonlight."
            if not table.contains(inventory, "iron key") then
                table.insert(room.options, { text = "Take the iron key", action = "I take the heavy iron key from the rotted satin. It is cold enough to burn my palm.", item = "iron key" })
            end
            table.insert(room.options, { text = "Climb the stair", target = "chapel" })
        end
        if flags.crestShortcut then
            table.insert(room.options, { text = "Climb the shaft", target = "vampire_lair" })
        end
    elseif currentRoom == "chapel" then
        if flags.chapelBolts == 3 then
            table.insert(room.options, { text = "Open the gate", target = "escape" })
        elseif flags.chapelUnlocked then
            table.insert(room.options, { text = "Examine the bolts", action = "Three bolts hold the gate shut. Each handle bears a carving: a thorn, a flower or a root. Above them is an inscription: 'Follow the vine from where it takes hold to where it blooms.' The broken relief on the altar bears the same three marks." })
            if flags.examinedAltar then
                table.insert(room.options, { text = "Work the bolts", target = "chapelPuzzle" })
            end
        elseif table.contains(inventory, "iron key") then
            table.insert(room.options, { text = "Unlock the gate", action = "The key turns and the lock clicks open. I pull on the gate, but three bolts still hold it fast. Each has a carved handle." })
        else
            table.insert(room.options, { text = "Try the gate", action = "The gate shudders but the great lock holds. Through the bars I can smell pine trees and clean night air. Somewhere in this castle there must be a key." })
        end
    elseif currentRoom == "source_room" then
        if flags.vampireEncountered then
            room.shownDescription = "I approach the eastern doorway. The laughter has stopped. The silence beyond is worse, as if the empty room is holding its breath."
        end
    elseif currentRoom == "vampire_lair" then
        -- After the encounter the women are gone, so the only way out is west
        if flags.vampireEncountered then
            room.options = { { text = "Go west", target = "source_room" } }
            room.shownDescription = "The room is silent now. The three women have vanished, leaving only the impression of their bodies upon the bed and a lingering scent of roses."
        elseif table.contains(inventory, "cross") then
            table.insert(room.options, 2, { text = "Hold up the cross", target = "vampire_encounter" })
            room.shownDescription = room.description .. " The silver cross at my throat has grown suddenly warm."
        end
        -- Add vampire room exploration options only after vampire encounter
        if flags.vampireEncountered then
            local crestDescription = "Above the great bed hangs a bronze crest: a dragon coiled about a tower."
            local crestCard = "crest"
            if flags.crestShortcut then
                crestDescription = "Above the great bed, a narrow shaft gapes where the bronze crest once hung."
                crestCard = nil
            end
            table.insert(room.options, { text = "Look around", card = crestCard, action = "It is a rich bedchamber without a single window. Books cover one wall from floor to ceiling. " .. crestDescription .. " I cannot put those women - if women they were - from my mind. I am all in a sea of wonders. I doubt; I fear; I think strange things which I dare not confess to my own soul. Time is running short." })
            
            if flags.lookedAroundVampireRoom then
                table.insert(room.options, { text = "Examine bookcase", action = "Hundreds of volumes fill the shelves: histories, maps, legal records and accounts of noble families long extinct. Two books stand untouched by dust. Their Latin titles are stamped in gold: Cantus Inferni and Via Occulta." })
                
                if flags.examinedBookcase and not flags.secretPassageOpen then
                    table.insert(room.options, { text = "Read Cantus Inferni", action = "Cantus Inferni - the Song of Hell. I open the ancient volume. The Latin words seem to move beneath my gaze, and I hear myself reading them aloud. The candles gutter and die. From far below, something begins to sing the words back to me..." })
                    table.insert(room.options, { text = "Examine Via Occulta", action = "Via Occulta - the Hidden Way. The book is false, fixed firmly to the shelf. When I pull it, a latch answers with a heavy click and the whole bookcase swings inward. A cold, ancient passage leads into the dark." })
                end
            end
        end

        if flags.secretPassageOpen then
            table.insert(room.options, { text = "Enter the passage", target = "secret_passage" })
        end

        if flags.examinedCoffin and not flags.coffinOpen and not table.contains(inventory, "crest") then
            table.insert(room.options, { text = "Take the crest", action = "I climb onto the bed and wrench the bronze crest from its rusted bolts. A dragon coils about a tower upon its face. Behind it, a narrow shaft drops through the stone, and far below I smell the dry air and dead roses of the crypt.", item = "crest" })
        end
        if flags.crestShortcut then
            table.insert(room.options, { text = "Descend the shaft", target = "crypt" })
        end
    elseif currentRoom == "locked_door_room" then
        -- Door puzzle interactions
        table.insert(room.options, { text = "Examine door", action = "The oak is thick enough to withstand a siege, and the iron bands are fixed with fist-sized rivets. At its centre sits a brass dial engraved with five names." })
        
        if flags.examinedDoor then
            table.insert(room.options, { text = "Examine dial", action = "Five words circle the brass face: Nocturne, Darkmoor, Bleakheart, Shadowkeep and Bloodlight. Each can be pressed, and five small slots wait beside the dial to hold the sequence." })
            
            if flags.examinedDial and table.contains(inventory, "book") then
                table.insert(room.options, { text = "Examine book", action = "The leather book from the attic contains page after page of strange verse in several hands. One brittle page has been carefully folded at the corner..." })
                
                if flags.examinedBook and not flags.doorUnlocked then
                    table.insert(room.options, { text = "Use dial", target = "doorPuzzle" })
                end
            end
        end
        
        -- Add option to go through unlocked door
        if flags.doorUnlocked then
            room.shownDescription = "The brass dial has gone still. The massive door now stands open to the east, breathing cold air across the threshold. The passage returns west."
            table.insert(room.options, { text = "Go east through door", target = "upper_landing" })
        end
    end
end

-- === Save/Load System ===
local function saveGame(targetSlot)
    local slot = targetSlot or saveIndex
    local now = playdate.getTime()
    
    -- Format as YY.M.D
    local year = string.sub(tostring(now.year), 3, 4) -- Last 2 digits of year
    local formatted = string.format("%s.%d.%d", year, now.month, now.day)
    
    local seconds, milliseconds = playdate.epochFromTime(now)
    local epochMs = seconds * 1000 + milliseconds
    
    -- Calculate remaining time
    local timeRemaining = "??:??"
    if escapeTimerStartMs and not timeUp then
        local elapsed = currentEpochMs() - escapeTimerStartMs
        local remaining = ESCAPE_DURATION_MS - elapsed
        timeRemaining = formatRemaining(remaining)
    end

    local saveData = {
        room = currentRoom,
        time = formatted,
        epochMs = epochMs,
        inventory = inventory,
        flags = flags,
        escapeElapsedMs = escapeTimerStartMs and (currentEpochMs() - escapeTimerStartMs) or nil,
        timeUp = timeUp,
        timeRemaining = timeRemaining
    }

    local success, err = playdate.datastore.write(saveData, "save" .. slot)
    if success then
        -- Update the auto-save index only if this was an auto-save
        if not targetSlot then
            saveIndex = (saveIndex % MAX_SAVE_SLOTS) + 1
            playdate.datastore.write(saveIndex, "saveMeta")
        end
        return true
    else
        print("Save failed:", err)
        return false, err
    end
end

local function getSaveSlotInfo()
    local slots = {}
    for i = 1, MAX_SAVE_SLOTS do
        local s = playdate.datastore.read("save" .. i)
        if s and s.room and s.time then
            -- Format: "Bedroom 25.8.6 - 23:45 remaining"
            local timeRemaining = s.timeRemaining or "??:??"
            local description = string.format("%s %s - %s left", s.room:gsub("_", " "), s.time, timeRemaining)
            table.insert(slots, {
                slot = i,
                primary = string.format("Slot %d: %s", i, description),
                hasSave = true
            })
        else
            table.insert(slots, {
                slot = i,
                primary = string.format("Slot %d: (empty)", i),
                hasSave = false
            })
        end
    end
    return slots
end

-- === Drawing Functions ===
local ROOM_TITLES = {
    bedroom = "THE BEDROOM",
    hallway = "THE PORTRAIT HALL",
    corridor = "THE STONE CORRIDOR",
    stair_top = "THE SPIRAL STAIR",
    lower_level = "THE LOWER CHAMBER",
    laughter_room = "THE WHISPERING PASSAGE",
    locked_door_room = "THE DIAL DOOR",
    upper_landing = "THE UPPER LANDING",
    source_room = "THE THRESHOLD",
    vampire_lair = "THE BRIDES' CHAMBER",
    secret_passage = "THE HIDDEN WAY",
    tunnel_dead = "A DEAD END",
    tunnel_gate = "THE IRON GATE",
    clock_door = "THE MIDNIGHT DOOR",
    crypt = "THE NAMELESS CRYPT",
    chapel = "THE RUINED CHAPEL",
    lower_staircase = "THE OIL CELLAR",
    attic = "THE ATTIC",
    roof = "THE CASTLE ROOF",
    cupboard = "THE ANTECHAMBER",
}

local function getRoomTitle(roomName)
    local tunnelNumber = string.match(roomName or "", "^tunnel_(%d+)$")
    if tunnelNumber then return "THE TUNNELS - " .. tunnelNumber end
    return ROOM_TITLES[roomName] or string.upper((roomName or "UNKNOWN"):gsub("_", " "))
end

gfx.sprite.setBackgroundDrawingCallback(function(x, y, w, h)
    if gameState == "menu" then
        if menuCard then
            menuCard:draw(0, 0)
        end
    elseif gameState == "pause" then
        if menuOptionsCard then
            menuOptionsCard:draw(0, 0)
        end
    else
        -- Clear background for non-menu states
        gfx.clear()
    end
end)

local function drawRoom()
    buildRoomOptions()
    -- Options can shrink after an action (e.g. the dial puzzle), so keep the cursor on the list
    selectedOption = clamp(selectedOption, 1, math.max(1, #rooms[currentRoom].options))
    
    -- Handle room transition rendering
    if roomTransitionState == "showing" and roomTransitionImage then
        -- Show room card image only
        gfx.clear()
        roomTransitionImage:draw(0, 0)
        -- Once a long card can be skipped, say so
        if skipCard and playdate.getCurrentTimeMilliseconds() >= skipCard.readyAt then
            local hint = skipCard.hint or "A: Continue"
            gfx.setColor(gfx.kColorBlack)
            gfx.fillRect(0, 214, 400, 26)
            gfx.setImageDrawMode(gfx.kDrawModeFillWhite)
            gfx.drawText(hint, (400 - gfx.getTextSize(hint)) / 2, 218)
            gfx.setImageDrawMode(gfx.kDrawModeCopy)
        end
        return
    end
    
    -- Normal room rendering
    gfx.clear()

    -- Location and countdown form one strong, consistent header.
    gfx.setColor(gfx.kColorBlack)
    gfx.fillRect(0, 0, 400, 32)
    gfx.setImageDrawMode(gfx.kDrawModeFillWhite)
    gfx.drawText(getRoomTitle(currentRoom), 12, 7)

    local timeStr = "--:--"
    local remainingMs = nil
    if escapeTimerStartMs and not timeUp then
        currentTime = currentEpochMs()
        local elapsed = currentTime - escapeTimerStartMs
        remainingMs = math.max(0, ESCAPE_DURATION_MS - elapsed)
        timeStr = formatRemaining(remainingMs)
    end
    local timeWidth = gfx.getTextSize(timeStr)
    local timerX = 388 - timeWidth
    if remainingMs and remainingMs <= 10 * 60 * 1000 then
        local flashOn = remainingMs <= 5 * 60 * 1000 and (math.floor(currentTime / 500) % 2 == 0)
        gfx.setImageDrawMode(gfx.kDrawModeCopy)
        gfx.setColor(gfx.kColorWhite)
        if flashOn then
            gfx.fillRect(timerX - 6, 3, timeWidth + 12, 26)
            gfx.setColor(gfx.kColorBlack)
            gfx.drawText(timeStr, timerX, 7)
        else
            gfx.drawRect(timerX - 6, 3, timeWidth + 12, 26)
            gfx.setImageDrawMode(gfx.kDrawModeFillWhite)
            gfx.drawText(timeStr, timerX, 7)
        end
    else
        gfx.setImageDrawMode(gfx.kDrawModeFillWhite)
        gfx.drawText(timeStr, timerX, 7)
    end
    gfx.setImageDrawMode(gfx.kDrawModeCopy)
    gfx.setColor(gfx.kColorBlack)

    -- Keep possessions visible without letting them compete with the location.
    local carryingLines = getCarryingLines(376)
    for i, line in ipairs(carryingLines) do
        gfx.drawText(line, 12, 36 + (i - 1) * LINE_HEIGHT)
    end
    local dividerY = 58 + (#carryingLines - 1) * LINE_HEIGHT
    gfx.drawLine(12, dividerY, 388, dividerY)

    local descX, descY, descW = 16, dividerY + 6, 364
    local descH = 164 - descY
    local room = rooms[currentRoom]
    local _, computedMaxScroll = drawScrollableText(room.shownDescription or room.description, textScrollY, descX, descY, descW, descH, false)
    maxScroll = computedMaxScroll
    if textScrollY < maxScroll then drawMoreIndicator(386, descY + descH - 12, gfx.kColorBlack) end

    -- Draw options in two columns
    gfx.setImageDrawMode(gfx.kDrawModeCopy)
    gfx.setColor(gfx.kColorBlack)
    gfx.fillRect(0, 166, 400, 74)
    
    gfx.setImageDrawMode(gfx.kDrawModeFillWhite)
    local options = rooms[currentRoom].options
    
    for i = 1, #options do
        local cursor = (i == selectedOption) and ">" or " "
        local prefix = cursor .. " "
        local text = prefix .. options[i].text
        
        -- Calculate position for two-column layout
        local column = (i <= 3) and 1 or 2  -- First 3 options in column 1, rest in column 2
        local row = ((i - 1) % 3) + 1        -- Row within the column (1, 2, or 3)
        
        local x = (column == 1) and 12 or 205
        local y = 180 + (row - 1) * LINE_HEIGHT
        
        gfx.drawText(text, x, y)
    end
    
    gfx.setImageDrawMode(gfx.kDrawModeCopy)
end

function drawMessage(text, scrollY)
    gfx.clear()
    local viewX, viewY, viewW, viewH = 20, 20, 360, 180
    local _, textMaxScroll = drawScrollableText(text, scrollY, viewX, viewY, viewW, viewH, gameState == "intro")
    if gameState == "intro" then
        introMaxScroll = textMaxScroll
    end
end

-- === Menus ===
local function drawScoreboardScreen()
    gfx.clear()
    gfx.setImageDrawMode(gfx.kDrawModeCopy)
    gfx.setColor(gfx.kColorBlack)
    gfx.fillRect(0, 0, 400, 28)
    gfx.setImageDrawMode(gfx.kDrawModeFillWhite)
    gfx.drawText("FASTEST ESCAPES", 12, 6)
    gfx.setImageDrawMode(gfx.kDrawModeCopy)

    if scoreboard.status == "loading" then
        gfx.drawText("Fetching the world's fastest escapes...", 20, 80)
    elseif scoreboard.status == "error" then
        local msg = scoreboard.message or "Could not reach the scoreboard."
        gfx.drawTextInRect(msg, 20, 60, 360, 40)
        if string.find(string.lower(msg), "authentication", 1, true) then
            gfx.drawTextInRect("Register this Simulator with your Playdate account, or install the game by USB (not wireless sideload).", 20, 110, 360, 70)
        elseif string.find(string.lower(msg), "does not exist", 1, true) then
            gfx.drawText("The scoreboard is not set up for this game yet.", 20, 110)
        else
            gfx.drawText("Check your Wi-Fi and try again.", 20, 110)
        end
    elseif #scoreboard.scores == 0 then
        gfx.drawText("No escapes recorded yet. Be the first.", 20, 80)
    else
        -- If the player is outside the top ten, the last entry is their own best
        local shown = {}
        for i = 1, math.min(#scoreboard.scores, 7) do shown[i] = scoreboard.scores[i] end
        if #scoreboard.scores > 7 then shown[7] = scoreboard.scores[#scoreboard.scores] end
        for i = 1, #shown do
            local entry = shown[i]
            local y = 38 + (i - 1) * 21
            gfx.drawText(tostring(entry.rank or i) .. ".", 20, y)
            gfx.drawText(tostring(entry.player or "?"), 60, y)
            local t = formatRunTime(ESCAPE_DURATION_MS - entry.value)
            gfx.drawText(t, 380 - gfx.getTextSize(t), y)
        end
    end

    if lastRun.ms then
        local line = "Your last escape: " .. formatRunTime(lastRun.ms)
        if lastRun.status == "ok" and lastRun.rank then line = line .. "  (rank " .. lastRun.rank .. ")"
        elseif lastRun.status == "queued" then line = line .. "  (will submit when online)"
        elseif lastRun.status == "cheated" then line = line .. "  (cheats: not submitted)"
        elseif lastRun.status == "error" then line = line .. "  (could not submit)"
        elseif lastRun.status == "unavailable" then line = line .. "  (not submitted)" end
        gfx.drawText(line, 12, 188)
    end
    drawControlFooter("A: REFRESH   B: BACK")
end

local function getMenuOptions()
    if not drawCache.menuOptions then
        drawCache.menuOptions = { "New Game", "Load Game", "Fastest Escapes", nil }
    end
    drawCache.menuOptions[4] = musicEnabled and "Music: On" or "Music: Off"
    return drawCache.menuOptions
end

local function getPauseMenuOptions()
    local options = { "Continue Game", "Save Game", "Inventory" }
    if table.contains(inventory, "map") then
        options[#options + 1] = "View Map"
    end
    options[#options + 1] = musicEnabled and "Music: On" or "Music: Off"
    options[#options + 1] = "Restart Game"
    return options
end

-- === Music Management ===
local function updateMusic()
    local targetState = ""
    
    if musicEnabled then
        if gameState == "menu" or gameState == "scoreboard" or gameState == "pause" or gameState == "inventoryView" or gameState == "mapView" then
            targetState = "menu"
        elseif gameState == "playing" or gameState == "message" or gameState == "doorPuzzle" or gameState == "clockPuzzle" then
            targetState = "game"
        elseif gameState == "intro" or gameState == "introCard" then
            targetState = "tick"
        end
    end
    
    -- Only change music if state actually changed
    if currentMusicState ~= targetState then
        currentMusicState = targetState
        
        if targetState == "menu" then
            gameMusic:stop()
            tickSound:stop()
            menuMusic:play(0)
        elseif targetState == "game" then
            menuMusic:stop()
            tickSound:stop()
            gameMusic:play(0)
        elseif targetState == "tick" then
            menuMusic:stop()
            gameMusic:stop()
            tickSound:play(0)
        else
            menuMusic:stop()
            gameMusic:stop()
            tickSound:stop()
        end
    end
end

-- === Input Handling ===
local function handleMenuInput(delta)
    -- Don't allow input during room transitions
    if isInTransition() then
        return
    end
    
    if gameState == "message" then
        -- D-pad scrolls long text for when the crank is docked
        textScrollY = clamp(textScrollY + delta * 30, 0, maxScroll)
        return
    elseif gameState == "intro" then
        introScrollY = clamp(introScrollY + delta * 30, 0, introMaxScroll)
        return
    end

    if gameState == "menu" then
        selectedMenuOption = moveSelection(selectedMenuOption, delta, #getMenuOptions())
    elseif gameState == "pause" then
        selectedPauseOption = moveSelection(selectedPauseOption, delta, #getPauseMenuOptions())
    elseif gameState == "inventoryView" then
        if #inventory > 0 then
            selectedInventoryItem = moveSelection(selectedInventoryItem, delta, #inventory)
        end
    elseif gameState == "playing" then
        buildRoomOptions()
        selectedOption = moveSelection(selectedOption, delta, #rooms[currentRoom].options)
    elseif gameState == "saveSelect" or gameState == "loadSelect" then
        slotSelection = moveSelection(slotSelection, delta, MAX_SAVE_SLOTS)
    elseif gameState == "doorPuzzle" then
        puzzleWordSelection = wrapSelection(puzzleWordSelection, delta, #doorPuzzleWords)
        playSfx("dial-move")
        return
    end
    
    if navSound then
        navSound:play()
    end
end

-- Hand-drawn map card (assets/tunnel-map-card.png). Circle centres, in card pixels.
local MAP_IMAGE_Y = 29
local MAP_NODES = {
    entrance = { x = 65.1, y = 158.4 },
    junction1 = { x = 74.2, y = 122.4 },
    junction2 = { x = 77.2, y = 77.4 },
    junction3 = { x = 176.0, y = 105.8 },
    junction4 = { x = 170.7, y = 63.4 },
    junction5 = { x = 260.7, y = 103.6 },
    junction6 = { x = 259.0, y = 57.3 },
    junction7 = { x = 350.5, y = 56.6 },
    door = { x = 311.0, y = 17.1 },
}
-- Dead ends, keyed by junction number and the way out (N, E, S, W)
local MAP_DEAD_ENDS = {
    junction1W = { x = 23.1, y = 116.2 }, junction1E = { x = 142.8, y = 144.6 },
    junction2N = { x = 71.4, y = 18.1 }, junction2W = { x = 25.4, y = 82.5 },
    junction3E = { x = 222.8, y = 115.9 }, junction3S = { x = 185.8, y = 153.1 },
    junction4W = { x = 122.2, y = 38.0 }, junction4N = { x = 157.1, y = 15.6 },
    junction5E = { x = 294.4, y = 80.7 }, junction5S = { x = 276.8, y = 154.9 },
    junction6N = { x = 254.7, y = 13.8 }, junction6W = { x = 216.2, y = 23.1 },
    junction7E = { x = 388.2, y = 66.6 }, junction7S = { x = 341.9, y = 138.8 },
}
local mapImage = nil

local function drawMapScreen()
    ensureMapHistory()
    gfx.clear()
    gfx.setImageDrawMode(gfx.kDrawModeCopy)
    gfx.setColor(gfx.kColorBlack)

    -- Header bar
    gfx.fillRect(0, 0, 400, 28)
    gfx.setImageDrawMode(gfx.kDrawModeFillWhite)
    gfx.drawText("MAP OF THE TUNNELS", 12, 6)
    gfx.setImageDrawMode(gfx.kDrawModeCopy)

    mapImage = mapImage or gfx.image.new("assets/tunnel-map-card")
    if mapImage then mapImage:draw(0, MAP_IMAGE_Y) end

    -- Places I have been are filled in
    gfx.setColor(gfx.kColorBlack)
    for key, p in pairs(MAP_NODES) do
        if flags.mapVisited[key] then gfx.fillCircleAtPoint(p.x, p.y + MAP_IMAGE_Y, 7) end
    end

    -- Dead ends I have walked into are crossed through
    gfx.setLineWidth(2)
    for key, p in pairs(MAP_DEAD_ENDS) do
        if flags.deadVisited and flags.deadVisited[key] then
            local x, y = p.x, p.y + MAP_IMAGE_Y
            gfx.drawLine(x - 4, y - 4, x + 4, y + 4)
            gfx.drawLine(x - 4, y + 4, x + 4, y - 4)
        end
    end

    -- A flashing ring marks where I am
    local here = nil
    if currentRoom == "secret_passage" then
        here = MAP_NODES.entrance
    elseif currentRoom == "tunnel_dead" then
        local junction = string.match(flags.deadFrom or "", "^tunnel_(%d+)$")
        here = junction and flags.deadDir and MAP_DEAD_ENDS["junction" .. junction .. flags.deadDir]
    else
        local junction = string.match(currentRoom or "", "^tunnel_(%d+)$")
        if junction then
            here = MAP_NODES["junction" .. junction]
        elseif currentRoom == "tunnel_gate" then
            here = { x = 331, y = 37 }
        elseif currentRoom == "clock_door" or currentRoom == "crypt" or currentRoom == "chapel" then
            here = MAP_NODES.door
        end
    end
    if here and math.floor(currentEpochMs() / 400) % 2 == 0 then
        gfx.setLineWidth(3)
        gfx.drawCircleAtPoint(here.x, here.y + MAP_IMAGE_Y, 15)
    end
    gfx.setLineWidth(1)

    drawControlFooter("B: CLOSE MAP")
end

-- Pixel glyphs use the same drawing primitives on Playdate and in the browser.
local INVENTORY_GLYPHS = {
    key = {
        ".###.......", "##.##......", "#...#......", "##.#######.",
        ".#########.", "......#.#..", "......#.#..",
    },
    map = {
        "....#...###", ".####.##..#", "#...##....#", "#.#.#..#..#",
        "#...#.#...#", "#..##...###", "#...#.##...", "#####......",
    },
    lamp = {
        ".....#.....", "....###....", "....###....", ".....#.....",
        "..#######..", ".#.......#.", ".#########.", "...#####...",
    },
    book = {
        ".########..", ".##.....##.", ".##.###.##.", ".##.....##.",
        ".##.....##.", ".#########.", ".#.........", "..########.",
    },
    cross = {
        "....###....", "....###....", ".#########.", ".#########.",
        "....###....", "....###....", "....###....", "....###....",
    },
    tinderbox = {
        "..#######..", ".#.......#.", "###########", "#....#....#",
        "#...###...#", "#....#....#", "#.........#", "###########",
    },
    crest = {
        "###########", "#.........#", "#...###...#", ".#..###..#.",
        ".#..###..#.", "..#.....#..", "...#...#...", "....###....",
    },
    ["iron key"] = {
        ".####......", "##..##.....", "#....#.....", "##..#######",
        ".##########", ".......##.#", ".......##.#", ".......##..",
    },
    ["brass disc"] = {
        "...#####...", "..#.....#..", ".#..###..#.", "#...#..#..#",
        "#...#..#..#", ".#..###..#.", "..#.....#..", "...#####...",
    },
}

local function drawInventoryGlyph(item, x, y)
    local glyph = INVENTORY_GLYPHS[item]
    if not glyph then return end
    for row, pixels in ipairs(glyph) do
        for first, after in pixels:gmatch("()#+()") do
            gfx.fillRect(x + first - 1, y + row - 1, after - first, 1)
        end
    end
end

local function drawInventoryScreen()
    gfx.clear()
    gfx.setImageDrawMode(gfx.kDrawModeCopy)
    gfx.setColor(gfx.kColorBlack)
    gfx.fillRect(0, 0, 400, 32)
    gfx.setImageDrawMode(gfx.kDrawModeFillWhite)
    gfx.drawText("INVENTORY", 12, 7)
    local countText = tostring(#inventory) .. ((#inventory == 1) and " ITEM" or " ITEMS")
    gfx.drawText(countText, 388 - gfx.getTextSize(countText), 7)
    gfx.setImageDrawMode(gfx.kDrawModeCopy)

    if #inventory == 0 then
        gfx.setColor(gfx.kColorBlack)
        gfx.drawText("I am carrying nothing.", 20, 60)
    else
        selectedInventoryItem = clamp(selectedInventoryItem, 1, #inventory)
        gfx.setColor(gfx.kColorBlack)
        gfx.drawLine(150, 42, 150, 204)

        for i, item in ipairs(inventory) do
            local y = 48 + (i - 1) * 24
            if i == selectedInventoryItem then gfx.drawText(">", 12, y) end
            drawInventoryGlyph(item, 30, y + 5)
            local listName = (ITEM_DATA[item] and ITEM_DATA[item].short) or string.upper(item)
            gfx.drawText(listName, 48, y)
        end

        local selectedItem = inventory[selectedInventoryItem]
        gfx.drawText(getItemName(selectedItem), 166, 48)
        gfx.drawLine(166, 70, 388, 70)
        gfx.drawTextInRect(getItemDescription(selectedItem), 166, 78, 222, 122)
    end

    gfx.setColor(gfx.kColorBlack)
    gfx.fillRect(0, 210, 400, 30)
    gfx.setImageDrawMode(gfx.kDrawModeFillWhite)
    local hint = (#inventory > 0 and inventory[selectedInventoryItem] == "map")
        and "UP/DOWN: EXAMINE   A: MAP   B: BACK"
        or "UP/DOWN: EXAMINE   B: BACK"
    gfx.drawText(hint, 12, 216)
    gfx.setImageDrawMode(gfx.kDrawModeCopy)
end

-- The laughter echoes through the castle, louder as you near its source, and stops in the lair
local LAUGHTER_VOLUME = {
    laughter_room = 0.3, locked_door_room = 0.5, upper_landing = 0.7,
    lower_staircase = 0.5, source_room = 1.0,
}
local function updateLaughter()
    if not laughterSound then return end
    local inGame = gameState ~= "menu" and gameState ~= "intro" and gameState ~= "introCard"
    local volume = inGame and not flags.vampireEncountered and LAUGHTER_VOLUME[currentRoom]
    if volume then
        laughterSound:setVolume(volume)
        if not laughterSound:isPlaying() then laughterSound:play(0) end
    elseif laughterSound:isPlaying() then
        laughterSound:stop()
    end
end

-- Left/Right jump between the two option columns
local function moveColumn(direction)
    if isInTransition() then return end
    local count, current
    if gameState == "playing" then
        buildRoomOptions()
        count, current = #rooms[currentRoom].options, selectedOption
    elseif gameState == "doorPuzzle" then
        puzzleWordSelection = wrapSelection(puzzleWordSelection, direction, #doorPuzzleWords)
        playSfx("dial-move")
        return
    else
        return
    end
    local target = current + direction * 3
    if direction > 0 and target > count and current <= 3 and count > 3 then
        target = count
    end
    if target < 1 or target > count then return end
    if gameState == "playing" then selectedOption = target else puzzleWordSelection = target end
    if navSound then navSound:play() end
end

-- === Main Update Loop ===
local prevGameState = ""

local function enforceMidnight()
    if not escapeTimerStartMs or timeUp then return false end
    if gameState ~= "playing" and gameState ~= "message" and gameState ~= "doorPuzzle"
        and gameState ~= "clockPuzzle" and gameState ~= "chapelPuzzle" then
        return false
    end
    if flags.gameOverPending or flags.cantusDeathPending or flags.roofFallPending then return false end
    if currentEpochMs() - escapeTimerStartMs < ESCAPE_DURATION_MS then return false end

    if roomTransitionTimer then roomTransitionTimer:remove() end
    roomTransitionTimer = nil
    transitionQueue = {}
    roomTransitionState = "none"
    roomTransitionImage = nil
    skipCard = nil
    uiEffect = nil
    activeWarningMinutes = nil
    textScrollY = 0
    stopLoopedSfx()
    gameState = "playing"
    timeUp = true
    messageToShow = "Midnight. The final chime rolls through the stone. Behind me, a door opens and a familiar voice says my name. I turn before I can stop myself. The castle has claimed me."
    flags.gameOverPending = true
    local cardImage = loadRoomImage("times_up")
    if cardImage then
        roomTransitionState = "fading"
        startUiEffect("deathFade", 400, function()
            roomTransitionImage = cardImage
            roomTransitionState = "showing"
            playSfx("midnight-scream")
            roomTransitionTimer = playdate.timer.new(3000, function()
                roomTransitionState = "none"
                roomTransitionImage = nil
                gameState = "message"
            end)
        end)
    else
        gameState = "message"
    end
    return true
end

function playdate.update()
    -- Every message opens at its first line, whatever was scrolled before it
    if gameState ~= prevGameState then
        if gameState == "message" then textScrollY = 0 end
        prevGameState = gameState
    end
    playdate.graphics.sprite.update()
    playdate.timer.updateTimers()  -- Update transition timers
    
    -- Update cheat cooldown
    if cheatCooldown > 0 then
        cheatCooldown = cheatCooldown - 1
    end
    
    -- Cache crank change
    crankChange = playdate.getCrankChange() * CRANK_SCROLL_SPEED
    
    -- Handle scrolling (but not during transitions)
    if gameState == "intro" and crankChange ~= 0 then
        introScrollY = clamp(introScrollY + crankChange, 0, introMaxScroll)
    elseif gameState == "playing" and crankChange ~= 0 and not isInTransition() then
        textScrollY = clamp(textScrollY + crankChange, 0, maxScroll)
    elseif gameState == "clockPuzzle" and crankChange ~= 0 then
        -- One full crank turn moves the minute hand a full hour (6 degrees per minute)
        local before = math.floor(clockMinutes / 5)
        clockMinutes = clockMinutes + (crankChange / CRANK_SCROLL_SPEED) / 6
        if math.floor(clockMinutes / 5) ~= before then playSfx("crank-tick") end
    elseif gameState == "doorPuzzle" and crankChange ~= 0 then
        -- Each 30 degrees of crank turns the dial on to the next word
        dialCrankTotal = dialCrankTotal + crankChange / CRANK_SCROLL_SPEED
        while math.abs(dialCrankTotal) >= 30 do
            local step = dialCrankTotal > 0 and 1 or -1
            dialCrankTotal = dialCrankTotal - step * 30
            puzzleWordSelection = wrapSelection(puzzleWordSelection, step, #doorPuzzleWords)
            playSfx("dial-move")
        end
    elseif gameState == "message" and crankChange ~= 0 then
        textScrollY = clamp(textScrollY + crankChange, 0, maxScroll)
    end
    -- Warnings wait for the room screen. Midnight also applies inside puzzles and messages.
    enforceMidnight()
    if gameState == "playing" and escapeTimerStartMs and not timeUp and not isInTransition() then
        local elapsed = currentEpochMs() - escapeTimerStartMs
        local remaining = ESCAPE_DURATION_MS - elapsed
        for i = #TIME_WARNINGS, 1, -1 do
            local w = TIME_WARNINGS[i]
            if remaining <= w.remainingMs and not flags[w.key] then
                for j = 1, i do flags[TIME_WARNINGS[j].key] = true end
                messageToShow = w.text
                activeWarningMinutes = math.floor(w.remainingMs / 60000)
                playSfx(w.sound, w.loop and 0 or nil)
                textScrollY = 0
                gameState = "message"
                break
            end
        end
    end

    updateMusic()
    updateLaughter()

    -- The escape clock only runs while you are in the game, not in the pause, save, load or map screens
    local nowMs = currentEpochMs()
    if lastFrameMs and escapeTimerStartMs and (gameState == "pause" or gameState == "inventoryView" or gameState == "saveSelect" or gameState == "loadSelect" or gameState == "mapView" or gameState == "confirmRestart") then
        escapeTimerStartMs = escapeTimerStartMs + (nowMs - lastFrameMs)
    end
    lastFrameMs = nowMs

    -- Render current state
    if gameState == "menu" then
        drawSimpleMenu("", getMenuOptions(), selectedMenuOption, {
            optionX = 18, optionStartY = 102, optionSpacing = LINE_HEIGHT
        })
    elseif gameState == "pause" then
        selectedPauseOption = clamp(selectedPauseOption, 1, #getPauseMenuOptions())
        local menuX = playdate.isBrowser and 18 or 40
        drawSimpleMenu("OPTIONS", getPauseMenuOptions(), selectedPauseOption, {
            titleX = menuX, titleY = 40, optionX = menuX, optionStartY = 80, optionSpacing = LINE_HEIGHT
        }, { background = not playdate.isBrowser })
    elseif gameState == "scoreboard" then
        drawScoreboardScreen()
    elseif gameState == "inventoryView" then
        drawInventoryScreen()
    elseif gameState == "intro" then
        gfx.clear()  -- Explicitly clear the screen for intro
        local _, textMaxScroll = drawScrollableText(introText, introScrollY, 20, 20, 360, 180, true)
        introMaxScroll = textMaxScroll
    elseif gameState == "introCard" then
        gfx.clear()
        if introCard then
            introCard:draw(0, 0)
        end
    elseif gameState == "message" then
        if activeWarningMinutes then
            maxScroll = drawWarningCard(activeWarningMinutes, messageToShow, textScrollY)
        else
            gfx.clear()
            local _, textMaxScroll = drawScrollableText(messageToShow, textScrollY, 20, 20, 360, 180, false)
            maxScroll = textMaxScroll
            gfx.setImageDrawMode(gfx.kDrawModeCopy)
            gfx.setColor(gfx.kColorBlack)
            if textScrollY < textMaxScroll then drawMoreIndicator(366, 216, gfx.kColorBlack) end
            local footer
            if textMaxScroll > 0 and textScrollY < textMaxScroll then
                footer = "Crank: scroll   B: Top"
            elseif textMaxScroll > 0 then
                footer = "B: Top   A: Continue"
            else
                footer = "A: Continue"
            end
            gfx.drawText(footer, 20, 214)
        end
    elseif gameState == "playing" then
        drawRoom()
    elseif gameState == "confirmRestart" then
        gfx.clear()
        gfx.setImageDrawMode(gfx.kDrawModeCopy)
        gfx.setColor(gfx.kColorBlack)
        gfx.drawTextAligned("*RESTART?*", 200, 70, kTextAlignment.center)
        gfx.drawTextAligned("Your progress in this run will be lost\nunless you have saved it.", 200, 105, kTextAlignment.center)
        drawControlFooter("A: YES   B: NO")
    elseif gameState == "saveSelect" then
        gfx.clear()
        local slots = getSaveSlotInfo()
        gfx.setColor(gfx.kColorBlack)
        gfx.drawText("SAVE GAME", 20, 20)
        
        for i = 1, #slots do
            local y = 50 + (i - 1) * 25
            local prefix = (i == slotSelection) and "> " or "  "
            gfx.drawText(prefix .. slots[i].primary, 20, y)
        end
        
        gfx.drawText("A: Save here   B: Cancel", 20, 210)
    elseif gameState == "loadSelect" then
        gfx.clear()
        local slots = getSaveSlotInfo()
        gfx.setColor(gfx.kColorBlack)
        gfx.drawText("LOAD GAME", 20, 20)
        
        for i = 1, #slots do
            local y = 50 + (i - 1) * 25
            local prefix = (i == slotSelection) and "> " or "  "
            gfx.drawText(prefix .. slots[i].primary, 20, y)
        end
        
        gfx.drawText("A: Load here   B: Cancel", 20, 210)
    elseif gameState == "doorPuzzle" and (dialImage or gfx.image.new("assets/shadowkeep-dial")) then
        gfx.clear()
        gfx.setImageDrawMode(gfx.kDrawModeCopy)
        dialImage = dialImage or gfx.image.new("assets/shadowkeep-dial")
        dialImage:draw(0, 0)

        -- The pointer swings round to the chosen word by the shortest way
        local target = DIAL_ANGLES[puzzleWordSelection]
        local diff = (target - dialAngle + 540) % 360 - 180
        dialAngle = (dialAngle + diff * 0.35) % 360
        local rad = math.rad(dialAngle)
        local tipX = DIAL_CX + math.sin(rad) * DIAL_POINTER_LEN
        local tipY = DIAL_CY - math.cos(rad) * DIAL_POINTER_LEN
        gfx.setColor(gfx.kColorBlack)
        gfx.setLineWidth(6)
        gfx.drawLine(DIAL_CX, DIAL_CY, tipX, tipY)
        gfx.setColor(gfx.kColorWhite)
        gfx.setLineWidth(2)
        gfx.drawLine(DIAL_CX, DIAL_CY, tipX, tipY)
        gfx.setLineWidth(1)
        gfx.setColor(gfx.kColorBlack)
        gfx.fillCircleAtPoint(DIAL_CX, DIAL_CY, 7)
        gfx.setColor(gfx.kColorWhite)
        gfx.fillCircleAtPoint(DIAL_CX, DIAL_CY, 3)

        -- Chosen words fill the slots in order; the next empty slot blinks
        gfx.setColor(gfx.kColorBlack)
        for i = 1, #correctSequence do
            local cy = DIAL_SLOT_Y[i] + DIAL_SLOT_H[i] / 2
            if selectedWords[i] then
                gfx.drawTextAligned(selectedWords[i], DIAL_SLOT_X + DIAL_SLOT_W / 2, cy - 9, kTextAlignment.center)
            elseif i == #selectedWords + 1 and math.floor(playdate.getCurrentTimeMilliseconds() / 450) % 2 == 0 then
                gfx.fillRect(DIAL_SLOT_X + DIAL_SLOT_W / 2 - 1, cy - 9, 3, 18)
            end
        end
    elseif gameState == "doorPuzzle" then
        gfx.clear()
        gfx.setColor(gfx.kColorBlack)
        gfx.drawText("DOOR PUZZLE", 20, 20)
        local progressText = "SEQUENCE " .. #selectedWords .. "/" .. #correctSequence
        gfx.drawText(progressText, 380 - gfx.getTextSize(progressText), 20)
        gfx.drawText("Select words on the dial:", 20, 45)
        
        -- Show available words in two columns
        for i = 1, #doorPuzzleWords do
            local prefix = (i == puzzleWordSelection) and "> " or "  "
            local text = prefix .. doorPuzzleWords[i]
            
            -- Two column layout: first 3 in left column, last 2 in right column
            local column = (i <= 3) and 1 or 2
            local row = (i <= 3) and i or (i - 3)
            
            local x = (column == 1) and 20 or 220
            local y = 70 + (row - 1) * 20
            
            gfx.drawText(text, x, y)
        end
        
        -- Show selected sequence with proper wrapping (moved lower)
        local selectedText = "Selected: " .. table.concat(selectedWords, ", ")
        gfx.drawTextInRect(selectedText, 20, 140, 360, 60)  -- More space and lower position
        drawControlFooter("UP/DOWN: CHOOSE   A: SELECT   B: LEAVE")
    elseif gameState == "mapView" then
        drawMapScreen()
    elseif gameState == "chapelPuzzle" then
        gfx.clear()
        gfx.setImageDrawMode(gfx.kDrawModeCopy)
        local altar = loadRoomImage("chapel-altar")
        if altar then altar:draw(0, 0) end
        local x = chapelEdges[chapelSelection]
        local width = chapelEdges[chapelSelection + 1] - x
        gfx.setColor(gfx.kColorWhite)
        gfx.drawRect(x, 41, width, 161)
        gfx.setColor(gfx.kColorBlack)
        gfx.drawRect(x + 1, 42, width - 2, 159)
        gfx.fillRect(0, 202, 400, 38)
        gfx.setImageDrawMode(gfx.kDrawModeFillWhite)
        local status = chapelReset and "Wrong bolt. All three slid shut."
            or chapelFragments[chapelSelection] .. "   |   " .. (flags.chapelBolts or 0) .. "/3 bolts open"
        gfx.drawText(status, 10, 204)
        gfx.drawText("LEFT/RIGHT: CHOOSE   A: PULL   B: BACK", 10, 222)
        gfx.setImageDrawMode(gfx.kDrawModeCopy)
    elseif gameState == "clockPuzzle" then
        gfx.clear()
        gfx.setImageDrawMode(gfx.kDrawModeCopy)
        gfx.setColor(gfx.kColorBlack)
        local cx, cy, r = CLOCK_CX, CLOCK_CY, 70
        -- A hand-drawn face (assets/clock-face-card.png) replaces the plain dial when present
        local face = loadRoomImage("clock-face")
        if face then
            face:draw(0, 0)
        else
            gfx.setLineWidth(2)
            gfx.drawCircleAtPoint(cx, cy, r)
            gfx.setLineWidth(1)
            gfx.drawText("12", cx - 8, cy - r - 18)
            gfx.drawText("6", cx - 3, cy + r + 4)
            gfx.drawText("3", cx + r + 6, cy - 8)
            gfx.drawText("9", cx - r - 14, cy - 8)
        end

        local minuteAngle = math.rad((clockMinutes % 60) * 6)
        local hourAngle = math.rad((clockMinutes % 720) * 0.5)
        gfx.setLineWidth(4)
        gfx.drawLine(cx, cy, cx + CLOCK_HOUR_LEN * math.sin(hourAngle), cy - CLOCK_HOUR_LEN * math.cos(hourAngle))
        gfx.setLineWidth(2)
        gfx.drawLine(cx, cy, cx + CLOCK_MIN_LEN * math.sin(minuteAngle), cy - CLOCK_MIN_LEN * math.cos(minuteAngle))
        gfx.setLineWidth(1)
        if not face then gfx.fillCircleAtPoint(cx, cy, 4) end
        drawControlFooter("CRANK: TURN   A: SET   B: LEAVE")
    end

    if debugMode then
        gfx.setColor(gfx.kColorWhite)
        gfx.drawText("DEBUG: " .. gameState .. " room=" .. currentRoom, 5, 220)
    end
    
    -- Show room number in bottom right (debug only)
    if debugMode and gameState == "playing" then
        gfx.setImageDrawMode(gfx.kDrawModeFillWhite)
        local roomNumbers = {
            bedroom = "6", hallway = "5", corridor = "4", stair_top = "3", 
            lower_level = "8", laughter_room = "9", locked_door_room = "10",
            upper_landing = "11", source_room = "12", lower_staircase = "13",
            attic = "2", roof = "1", cupboard = "7", vampire_lair = "14", secret_passage = "15"
        }
        local roomNum = roomNumbers[currentRoom] or "?"
        gfx.drawText(roomNum, 320, 220)
        
        -- Debug: Show vampire flag status in room 14
        if currentRoom == "vampire_lair" then
            local debugText = flags.vampireEncountered and "POST" or "PRE"
            local optionCount = rooms[currentRoom].options and #rooms[currentRoom].options or 0
            gfx.drawText(debugText .. ":" .. optionCount, 250, 220)
        end
        
        gfx.setImageDrawMode(gfx.kDrawModeCopy)
    end

    drawUiEffect()
end

-- === Input Callbacks ===
-- Stop the clock while the system menu is open
function playdate.gameWillPause()
    systemPausedAtMs = currentEpochMs()
end

function playdate.gameWillResume()
    local nowMs = currentEpochMs()
    if systemPausedAtMs and escapeTimerStartMs then
        escapeTimerStartMs = escapeTimerStartMs + (nowMs - systemPausedAtMs)
    end
    systemPausedAtMs = nil
    lastFrameMs = nowMs
end

function playdate.upButtonDown()
    handleMenuInput(-1)
    if cheatsArmed and gameState == "playing" and cheatCooldown == 0 then
        upPressCount = upPressCount + 1

        -- Cheat: Press up 5 times to go to the clock door
        if upPressCount >= 5 then
            upPressCount = 0
            cheatCooldown = 60
            cheatedRun = true
            inventory = {"cross", "lamp", "map"}
            flags = { lampFilled = true, lampLit = true, doorUnlocked = true, vampireEncountered = true, secretPassageOpen = true }
            clockMinutes = 690
            selectedOption = 1
            textScrollY = 0
            drawCache.lastInventory = nil
            escapeTimerStartMs = currentEpochMs()
            timeUp = false
            startRoomTransition("clock_door")
        end

        playdate.timer.new(2000, function()
            upPressCount = 0
        end)
    end
end

function playdate.downButtonDown()
    handleMenuInput(1)
    if cheatsArmed and gameState == "playing" and cheatCooldown == 0 then
        downPressCount = downPressCount + 1

        -- Cheat: Press down 5 times to go to the tunnel entrance with lamp and map
        if downPressCount >= 5 then
            downPressCount = 0
            cheatCooldown = 60
            cheatedRun = true
            inventory = {"cross", "lamp", "map"}
            flags = { lampFilled = true, lampLit = true, doorUnlocked = true, vampireEncountered = true, secretPassageOpen = true }
            selectedOption = 1
            textScrollY = 0
            drawCache.lastInventory = nil
            escapeTimerStartMs = currentEpochMs()
            timeUp = false
            startRoomTransition("secret_passage")
        end

        playdate.timer.new(2000, function()
            downPressCount = 0
        end)
    end
end

function playdate.AButtonDown()
    if enforceMidnight() then return end
    local nowMs = playdate.getCurrentTimeMilliseconds()
    if nowMs < inputLockUntil then return end
    if gameState == "chapelPuzzle" then
        local progress = flags.chapelBolts or 0
        chapelReset = chapelFragments[chapelSelection] ~= chapelOrder[progress + 1]
        if chapelReset then
            flags.chapelBolts = 0
            playSfx("fail-click")
        else
            flags.chapelBolts = progress + 1
            playSfx("chapel-bolt")
            if flags.chapelBolts == 3 then
                messageToShow = "The last bolt slides free. The gate is ready to open."
                textScrollY = 0
                gameState = "message"
                lockInput()
            end
        end
        return
    end
    if nowMs < actionLockUntil and (gameState == "playing" or gameState == "doorPuzzle" or gameState == "clockPuzzle") then return end
    if selectSound then
        selectSound:play()
    end

    -- A skips the long end cards once they've had a moment on screen
    if skipCard then
        if playdate.getCurrentTimeMilliseconds() >= skipCard.readyAt then
            local card = skipCard
            skipCard = nil
            if roomTransitionTimer then roomTransitionTimer:remove() end
            if card.stopSound then stopLoopedSfx() end
            lockInput()
            card.done()
        end
        return
    end

    -- Long text cannot be dismissed until its final line has been reached.
    if gameState == "message" and maxScroll > 0 and textScrollY < maxScroll then
        return
    end
    if gameState == "intro" and introMaxScroll > 0 and introScrollY < introMaxScroll then
        return
    end

    if gameState == "menu" then
        local option = getMenuOptions()[selectedMenuOption]
        if option == "New Game" then
            currentRoom = "bedroom"
            inventory = {}
            flags = {}
            cheatedRun = false
            selectedOption = 1
            textScrollY = 0
            introScrollY = 0
            gameState = "intro"
        elseif option == "Load Game" then
            gameState = "loadSelect"
            slotSelection = 1
        elseif option == "Fastest Escapes" then
            loadScoreboard()
            gameState = "scoreboard"
        elseif option:find("Music") then
            musicEnabled = not musicEnabled
            drawCache.menuOptions = nil -- Clear cache
        end
    elseif gameState == "scoreboard" then
        if scoreboard.status ~= "loading" then loadScoreboard() end
    elseif gameState == "pause" then
        local option = getPauseMenuOptions()[selectedPauseOption]
        if option == "Continue Game" then
            gameState = "playing"
        elseif option == "Save Game" then
            gameState = "saveSelect"
            slotSelection = 1
        elseif option == "Inventory" then
            selectedInventoryItem = 1
            gameState = "inventoryView"
            startUiEffect("inventoryWipe", 180)
        elseif option == "View Map" then
            mapReturnState = "pause"
            gameState = "mapView"
        elseif option:find("Music") then
            musicEnabled = not musicEnabled
            drawCache.pauseOptions = nil -- Clear cache
        elseif option == "Restart Game" then
            gameState = "confirmRestart"
        end
    elseif gameState == "confirmRestart" then
        stopLoopedSfx()
        gameState = "menu"
        gfx.clear()  -- Force clear screen when returning to main menu
    elseif gameState == "intro" then
        gameState = "introCard"
        -- Play wolf sound once when intro card loads
        if wolfSound then
            wolfSound:play()
        end
        -- Tick sound continues playing from intro to introCard
    elseif gameState == "introCard" then
        gameState = "playing"
        escapeTimerStartMs = currentEpochMs()
        timeUp = false
        textScrollY = 0
        lastTimerUpdate = 0
        -- Stop tick sound and show bedroom card
        tickSound:stop()
        currentMusicState = "" -- Force music update
        startBedroomIntro()
    elseif gameState == "playing" then
        -- Don't allow action during transitions
        if isInTransition() then
            return
        end
        
        buildRoomOptions()
        local options = rooms[currentRoom].options
        if not options or selectedOption > #options then
            selectedOption = 1
            return
        end
        local option = options[selectedOption]
        
        if option and option.target then
            -- Start room transition instead of immediate change
            if option.target == "doorPuzzle" then
                selectedWords = {}
                puzzleWordSelection = 1
                dialAngle, dialCrankTotal = DIAL_ANGLES[1], 0
                gameState = "doorPuzzle"
            elseif option.target == "chapelPuzzle" then
                chapelSelection = 1
                chapelReset = false
                gameState = "chapelPuzzle"
            elseif option.target == "clockPuzzle" then
                clockMinutes = 690
                gameState = "clockPuzzle"
            elseif option.target == "vampire_attack" then
                roomTransitionState = "fading"
                startUiEffect("deathFade", 350, function()
                    roomTransitionImage = gfx.image.new("assets/14_vampire_women_attack-card")
                    playSfx("vampire-attack")
                    roomTransitionState = "showing"
                    roomTransitionTimer = playdate.timer.new(3000)
                    roomTransitionTimer.timerEndedCallback = function()
                        roomTransitionState = "none"
                        roomTransitionImage = nil
                        messageToShow = "The women move faster than sight. Pale arms close around me; sweet breath touches my throat. Their laughter is the last thing I hear before the darkness takes me."
                        gameState = "message"
                        flags.gameOverPending = true
                    end
                end)
            elseif option.target == "vampire_encounter" then
                -- Check for cross and show appropriate card
                if table.contains(inventory, "cross") then
                    -- Show recoil card first
                    roomTransitionImage = gfx.image.new("assets/14_vampire_women_recoil-card"); playSfx("vampire-hiss")
                    roomTransitionState = "showing"
                    
                    roomTransitionTimer = playdate.timer.new(3000)  -- 3 seconds
                    roomTransitionTimer.timerEndedCallback = function()
                        roomTransitionState = "none"
                        roomTransitionImage = nil
                        messageToShow = "The women close around me. The silver cross at my throat blazes with sudden light. Their beauty twists into hunger; they recoil with a single terrible hiss and dissolve into the shadows, leaving the room empty."
                        gameState = "message"
                        flags.vampireSuccess = true
                        flags.vampireEncountered = true  -- Mark that vampire encounter happened
                    end
                else
                    roomTransitionState = "fading"
                    startUiEffect("deathFade", 350, function()
                        roomTransitionImage = gfx.image.new("assets/14_vampire_women_attack-card")
                        playSfx("vampire-attack")
                        roomTransitionState = "showing"
                        roomTransitionTimer = playdate.timer.new(3000)
                        roomTransitionTimer.timerEndedCallback = function()
                            roomTransitionState = "none"
                            roomTransitionImage = nil
                            messageToShow = "The women close around me, smiling. Cold fingers stroke my face and draw me toward the bed. Their laughter becomes a rushing darkness, and I remember nothing more."
                            gameState = "message"
                            flags.gameOverPending = true
                        end
                    end)
                end
            else
                if option.target == "tunnel_dead" then
                    flags.deadFrom = currentRoom
                    -- Remember which dead end this was, so the map can mark it once found
                    local dirLetter = string.upper(string.sub(string.match(option.text, "Go (%a+)") or "", 1, 1))
                    local junction = string.match(currentRoom, "^tunnel_(%d+)$")
                    if junction and dirLetter ~= "" then
                        flags.deadVisited = flags.deadVisited or {}
                        flags.deadVisited["junction" .. junction .. dirLetter] = true
                        flags.deadDir = dirLetter
                    end
                    playSfx("rubble")
                end
                startRoomTransition(option.target)
            end
        elseif option and option.action then
            if option.emblem then
                flags.clockEmblem = option.emblem
                playSfx(option.emblem == "Raven" and "clock-emblem-lock" or "dial-click")
            elseif option.text == "Inspect the emblems" then
                flags.examinedEmblems = true
            elseif option.text == "Examine the bolts" then
                flags.examinedAltar = true
            elseif option.text == "Unlock the gate" then
                flags.chapelUnlocked = true
            elseif option.text == "Examine the paintings" then
                flags.examinedPaintings = true
            elseif option.text == "Examine suitcase" then
                flags.examinedSuitcase = true
            elseif option.text == "Open suitcase" then
                flags.openedSuitcase = true
            elseif option.text == "Examine door" then
                flags.examinedDoor = true
            elseif option.text == "Examine dial" then
                flags.examinedDial = true
            elseif option.text == "Examine book" then
                flags.examinedBook = true
                messageToShow = "The book is full of strange poems. The corner of one page is folded down, and the book falls open at this poem:\n\nIn Shadowkeep where whispers crawl,\nThe bells of Nocturne never fall.\nA path through mist, a crimson gleam,\nThe mark of Bloodlight splits the dream.\n\nThrough twisted woods of Darkmoor deep,\nThe heart once known as Bleakheart sleeps.\nBut heed the wind, and turn away,\nIt's not the dead who wish to stay.\n\nIn the margin, another hand has written: 'At midnight wakes the heir who never wore the crown.'"
                gameState = "message"
                return
            elseif option.text == "Look around" and currentRoom == "roof" then
                flags.roofDiscSeen = true
            elseif option.text == "Take the brass disc" then
                flags.roofDiscTaken = true
            elseif option.text == "Examine the gate" and currentRoom == "tunnel_gate" then
                flags.examinedTunnelGate = true
            elseif option.text == "Place the disc" and currentRoom == "tunnel_gate" then
                flags.tunnelGateOpen = true
                playSfx("door-unlock")
            elseif option.text == "Look around" and currentRoom == "vampire_lair" then
                flags.lookedAroundVampireRoom = true
            elseif option.text == "Examine bookcase" then
                flags.examinedBookcase = true
            elseif option.text == "Read Cantus Inferni" then
                flags.examinedCantusInferni = true
                flags.cantusDeathPending = true
                playSfx("chant", 1)
            elseif option.text == "Go further in" and currentRoom == "secret_passage" then
                flags.warnedAboutDark = true
            elseif option.deathSound then
                flags.gameOverPending = true
            elseif option.text == "Examine Via Occulta" then
                flags.examinedViaOcculta = true
                flags.secretPassageOpen = true
                playSfx("bookcase")
            elseif option.text == "Take the lamp" then
                flags.lampLit = true
            elseif option.text == "Look around" and currentRoom == "bedroom" then
                flags.lookedAroundBedroom = true
            elseif option.text == "Look around" and currentRoom == "attic" and flags.lampLit then
                flags.lookedAroundAttic = true
            elseif option.text == "Open trunk" and table.contains(inventory, "key") then
                -- The lamp burns out once the book is found, so it has to be refilled and relit later
                flags.trunkOpened = true
                flags.lampLit = false
                flags.lampOut = true
                flags.lampFilled = false
            elseif option.text == "Climb down wall" then
                flags.roofFallPending = true
            elseif option.text == "Search the shelves" then
                flags.searchedShelves = true
            elseif option.text == "Examine the casks" then
                flags.examinedCasks = true
            elseif option.text == "Take the crest" then
                flags.crestShortcut = true
            elseif option.text == "Examine the lid" then
                flags.examinedCoffin = true
            elseif option.text == "Place the crest" then
                flags.coffinOpen = true
                playSfx("coffin-slide")
                shakeScreen(400, 2)
            elseif option.text == "Fill the lamp with oil" then
                flags.lampFilled = true
                playSfx("pour")
            elseif option.text == "Light the lamp" and table.contains(inventory, "tinderbox") then
                flags.lampLit = true
                flags.tinderboxUsed = true
                playSfx("flame")
            end
            
            messageToShow = option.action
            if option.item and not table.contains(inventory, option.item) then
                table.insert(inventory, option.item)
                playSfx("pickup")
                drawCache.lastInventory = nil -- Clear cache
            end
            if option.removeItem and table.contains(inventory, option.removeItem) then
                -- Remove item from inventory
                for i = #inventory, 1, -1 do
                    if inventory[i] == option.removeItem then
                        table.remove(inventory, i)
                        break
                    end
                end
                drawCache.lastInventory = nil -- Clear cache
            end
            local cardName = option.card or ACTION_CARDS[option.text .. "@" .. currentRoom] or ACTION_CARDS[option.text]
            local cardImage = cardName and loadRoomImage(cardName)
            if not cardImage and option.deathSound then
                cardImage = loadRoomImage("death")
            end
            if cardImage then
                local cardMs = 2500
                local deathFadeMs = 400 + DEATH_HOLD_MS
                if option.text == "Read Cantus Inferni" then
                    -- Keep the card up until the last couple of seconds of the chant
                    local chant = sfxCache["chant"]
                    if chant then cardMs = math.max(cardMs, chant:getLength() * 1000 - 2000 - deathFadeMs) end
                end
                local function showMessage()
                    skipCard = nil
                    roomTransitionState = "none"
                    roomTransitionImage = nil
                    lockInput()
                    gameState = "message"
                end
                local function showCard()
                    roomTransitionImage = cardImage
                    roomTransitionState = "showing"
                    if option.deathSound then playSfx(option.deathSound) end
                    skipCard = { readyAt = playdate.getCurrentTimeMilliseconds() + SKIP_DELAY_MS, done = showMessage }
                    if not CLUE_CARDS[cardName] then
                        roomTransitionTimer = playdate.timer.new(cardMs, showMessage)
                    end
                end
                if option.text == "Read Cantus Inferni" then
                    roomTransitionState = "fading"
                    roomTransitionImage = nil
                    startUiEffect("deathFade", deathFadeMs, showCard)
                elseif option.deathSound then
                    roomTransitionState = "fading"
                    roomTransitionImage = nil
                    startUiEffect("deathFade", 400, showCard)
                else
                    showCard()
                end
            else
                if option.deathSound then playSfx(option.deathSound) end
                gameState = "message"
            end
        end
    elseif gameState == "message" then
        activeWarningMinutes = nil
        -- Handle vampire encounter aftermath
        if flags.gameWonPending then
            resetToMenu()
            return
        elseif flags.gameOverPending then
            flags.gameOverPending = false
            gameOverThenMenu()
            return
        elseif flags.roofFallPending then
            flags.roofFallPending = false
            gameState = "playing"
            startRoomTransition("death")
            return
        elseif flags.vampireSuccess then
            flags.vampireSuccess = false
            gameState = "playing"
            currentRoom = "vampire_lair"
            selectedOption = 1
            return
        elseif flags.cantusDeathPending then
            flags.cantusDeathPending = false
            gameOverThenMenu()
            return
        end
        
        -- Normal message handling
        gameState = "playing"
        textScrollY = 0  -- Reset scroll for next message
        actionLockUntil = playdate.getCurrentTimeMilliseconds() + 200
    elseif gameState == "saveSelect" then
        local success, err = saveGame(slotSelection)
        if success then
            messageToShow = "Saved to slot " .. slotSelection .. "."
        else
            messageToShow = "Save failed: " .. (err or "unknown error")
        end
        gameState = "message"
    elseif gameState == "loadSelect" then
        local s = playdate.datastore.read("save" .. slotSelection)
        if s and s.room then
            uiEffect = nil
            activeWarningMinutes = nil
            roomTransitionState = "none"
            roomTransitionImage = nil
            currentRoom = s.room
            inventory = s.inventory or {}
            flags = s.flags or {}
            -- Saves made beyond this gate before it existed have already passed it.
            if flags.tunnelGateOpen == nil and (flags.clockSolved or currentRoom == "clock_door") then
                flags.tunnelGateOpen = true
            end
            selectedOption = 1
            textScrollY = 0
            
            -- Restore timer state
            local elapsedMs = s.escapeElapsedMs
            if not elapsedMs and s.timeRemaining then
                -- Older saves only stored the "MM:SS" remaining text
                local m, sec = string.match(s.timeRemaining, "^(%d+):(%d+)$")
                if m then elapsedMs = ESCAPE_DURATION_MS - (tonumber(m) * 60 + tonumber(sec)) * 1000 end
            end
            escapeTimerStartMs = currentEpochMs() - (elapsedMs or 0)
            timeUp = s.timeUp or false
            if flags.warn1 and not timeUp then playSfx("heartbeat", 0) end
            
            gameState = "playing"
            drawCache.lastInventory = nil -- Clear cache
            messageToShow = "Game loaded from slot " .. slotSelection .. "."
            gameState = "message"
        else
            messageToShow = "No valid save in slot " .. slotSelection .. "."
            gameState = "message"
        end
    elseif gameState == "inventoryView" then
        if #inventory > 0 and inventory[selectedInventoryItem] == "map" then
            mapReturnState = "inventoryView"
            gameState = "mapView"
        end
    elseif gameState == "mapView" then
        gameState = mapReturnState
    elseif gameState == "clockPuzzle" then
        local t = clockMinutes % 720
        if math.min(t, 720 - t) <= 2 and flags.clockEmblem ~= "Raven" then
            clockMinutes = 690
            playSfx("clock-reset")
            if flags.clockEmblem then
                messageToShow = "The hands reach twelve, but the lock rejects the " .. string.lower(flags.clockEmblem) .. ". The hands spring back to half past eleven. I must set the right emblem before turning the hands again."
            else
                messageToShow = "The hands reach twelve, then spring back to half past eleven. The emblem ring needs to be set first. I should inspect the emblems beside the clock."
            end
        elseif math.min(t, 720 - t) <= 2 then
            flags.clockSolved = true
            playSfx("bell")
            shakeScreen(300, 2)
            messageToShow = "The hands lock at twelve. Deep within the stone, a single bell tolls. Dust pours from the arch as the iron door grinds open upon the darkness beyond. The way through is open."
        else
            clockMinutes = 690
            playSfx("clock-reset")
            messageToShow = "The mechanism refuses to catch. Gears chatter behind the iron face, and the hands spring back to half past eleven."
        end
        gameState = "message"
    elseif gameState == "doorPuzzle" then
        -- Select a word for the puzzle
        local selectedWord = doorPuzzleWords[puzzleWordSelection]
        table.insert(selectedWords, selectedWord)
        playSfx("dial-click")
        
        if #selectedWords == #correctSequence then
            -- Check if sequence is correct
            local correct = true
            for i = 1, #correctSequence do
                if selectedWords[i] ~= correctSequence[i] then
                    correct = false
                    break
                end
            end
            
            if correct then
                flags.doorUnlocked = true
                playSfx("door-unlock")
                shakeScreen(300, 2)
                messageToShow = "The fifth word sinks beneath my finger. Hidden bolts withdraw one after another, and the massive door swings inward on a breath of icy air."
                
                -- Remove the book from inventory as it's no longer needed
                if table.contains(inventory, "book") then
                    for i = #inventory, 1, -1 do
                        if inventory[i] == "book" then
                            table.remove(inventory, i)
                            break
                        end
                    end
                    drawCache.lastInventory = nil -- Clear cache
                end
                
                gameState = "message"
            else
                selectedWords = {}
                playSfx("fail-click")
                messageToShow = "A harsh click sounds within the door. The five windows go dark and the dial resets. I chose the wrong sequence."
                gameState = "message"
            end
        end
    end
end

function playdate.BButtonDown()
    if enforceMidnight() then return end
    -- No pause menu over a death fade or room card
    if gameState == "playing" and isInTransition() then return end
    if gameState == "intro" and introScrollY > 0 then
        introScrollY = 0
    elseif gameState == "message" and textScrollY > 0 then
        textScrollY = 0
    elseif gameState == "scoreboard" then
        gameState = "menu"
    elseif gameState == "loadSelect" then
        gameState = "menu"
    elseif gameState == "saveSelect" or gameState == "confirmRestart" then
        gameState = "pause"
    elseif gameState == "playing" then
        selectedPauseOption = 1
        drawCache.pauseOptions = nil
        gameState = "pause"
    elseif gameState == "pause" then
        gameState = "playing"
    elseif gameState == "inventoryView" then
        gameState = "pause"
    elseif gameState == "doorPuzzle" then
        selectedWords = {}
        gameState = "playing"
    elseif gameState == "mapView" then
        gameState = mapReturnState
    elseif gameState == "clockPuzzle" or gameState == "chapelPuzzle" then
        gameState = "playing"
    end
end

function playdate.rightButtonDown()
    if gameState == "chapelPuzzle" then
        chapelSelection = chapelSelection % #chapelFragments + 1
        return
    end
    moveColumn(1)
    if cheatsArmed and gameState == "playing" and cheatCooldown == 0 then
        rightPressCount = rightPressCount + 1

        -- From the clock door, jump to the chapel. Elsewhere, jump to the roof.
        if rightPressCount >= 5 then
            rightPressCount = 0
            cheatCooldown = 60
            cheatedRun = true
            local testChapel = currentRoom == "clock_door"
            if testChapel then
                inventory = {"cross", "lamp", "map", "iron key"}
                flags = { lampLit = true, lampFilled = true, clockSolved = true, clockEmblem = "Raven", coffinOpen = true }
            else
                inventory = {"lamp", "map"}
                flags = { lampLit = true }
            end
            selectedOption = 1
            textScrollY = 0
            drawCache.lastInventory = nil
            escapeTimerStartMs = currentEpochMs()
            timeUp = false
            startRoomTransition(testChapel and "chapel" or "roof")
        end

        playdate.timer.new(2000, function()
            rightPressCount = 0
        end)
    end
end

function playdate.leftButtonDown()
    if gameState == "chapelPuzzle" then
        chapelSelection = (chapelSelection - 2) % #chapelFragments + 1
        return
    end
    moveColumn(-1)
    if cheatsArmed and gameState == "playing" and cheatCooldown == 0 then
        leftPressCount = leftPressCount + 1
        
        -- Cheat: Press left 5 times to go to the dial door with the book and all three clues read
        if leftPressCount >= 5 then
            leftPressCount = 0
            cheatCooldown = 60  -- Prevent accidental re-triggering for 1 second
            
            cheatedRun = true
            inventory = {"cross", "lamp", "book"}
            flags = { lampLit = true, trunkOpened = true, examinedDoor = true, examinedDial = true, examinedBook = true }
            selectedOption = 1
            textScrollY = 0
            drawCache.lastInventory = nil
            
            -- Start escape timer
            escapeTimerStartMs = currentEpochMs()
            timeUp = false
            
            -- Go through the normal transition so the room's card shows
            startRoomTransition("locked_door_room")
        end
        
        -- Reset counter after 2 seconds of no presses
        playdate.timer.new(2000, function()
            leftPressCount = 0
        end)
    end
end
