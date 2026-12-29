local js = require("js")
local host = js.global.mtmHost
local gfx = {
    kColorBlack = 0, kColorWhite = 1, kDrawModeCopy = 0, kDrawModeFillWhite = 1,
    image = {}, sprite = {}
}
kTextAlignment = { left = 0, center = 1, right = 2 }
playdate = { graphics = gfx, isSimulator = false, isBrowser = true, display = {}, file = {}, datastore = {}, timer = {}, sound = { fileplayer = {} } }

function gfx.clear() host:clear() end
function gfx.getSystemFont() return {} end
function gfx.setFont() end
function gfx.setColor(c) host:setColor(c) end
function gfx.setImageDrawMode(mode) host:setMode(mode) end
function gfx.setLineWidth(w) host:setLineWidth(w) end
function gfx.fillRect(x, y, w, h) host:rect(x, y, w, h, true) end
function gfx.drawRect(x, y, w, h) host:rect(x, y, w, h, false) end
function gfx.drawLine(x, y, x2, y2) host:line(x, y, x2, y2) end
function gfx.drawCircleAtPoint(x, y, r) host:circle(x, y, r, false) end
function gfx.fillCircleAtPoint(x, y, r) host:circle(x, y, r, true) end
function gfx.setClipRect(x, y, w, h) host:clip(x, y, w, h) end
function gfx.clearClipRect() host:unclip() end
function gfx.getTextSize(t) return host:textWidth(t), host:textHeight(t) end
function gfx.drawText(t, x, y) host:text(t, x, y, 0) end
function gfx.drawTextAligned(t, x, y, align) host:text(t, x, y, align) end
function gfx.drawTextInRect(t, x, y, w, h)
    return host:wrapped(t, x, y, w, h, false), host:wrapped(t, x, y, w, h, true)
end
function gfx.image.new(path)
    if type(path) == "number" then return {} end
    if not host:hasImage(path) then return nil end
    return { draw = function(_, x, y) host:drawImage(path, x, y) end }
end
function gfx.pushContext() host:pushMeasure() end
function gfx.popContext() host:popMeasure() end

local background
function gfx.sprite.setBackgroundDrawingCallback(fn) background = fn end
function gfx.sprite.update()
    host:beginFrame()
    if background then background(0, 0, 400, 240) end
end

function playdate.getSystemMenu() return { addMenuItem = function() end } end
function playdate.getCurrentTimeMilliseconds() return host:now() end
function playdate.getCrankChange() return host:readCrank() end
function playdate.display.setOffset(x, y) host:setOffset(x, y) end
function playdate.file.exists(path) return host:hasSound(path:gsub("%.pda$", "")) end

function playdate.sound.fileplayer.new(path)
    local sound = host:newSound(path)
    if not sound then return nil end
    return {
        play = function(_, count) sound:play(count or 1) end,
        stop = function() sound:stop() end,
        isPlaying = function() return sound:isPlaying() end,
        setVolume = function(_, volume) sound:setVolume(volume) end,
        getLength = function() return sound:getLength() end
    }
end

local timers = {}
function playdate.timer.new(duration, callback)
    local timer = { duration = duration, due = host:now() + duration, timerEndedCallback = callback }
    function timer:remove() self.removed = true end
    timers[#timers + 1] = timer
    return timer
end
function playdate.timer.updateTimers()
    local pending = timers
    timers = {}
    local now = host:now()
    for _, timer in ipairs(pending) do
        if not timer.removed then
            if now >= timer.due then
                if timer.timerEndedCallback then timer.timerEndedCallback(timer) end
                if timer.repeats and not timer.removed then
                    timer.due = now + timer.duration
                    timers[#timers + 1] = timer
                end
            else
                timers[#timers + 1] = timer
            end
        end
    end
end

function playdate.getTime()
    local date = host:date()
    return { year = date.year, month = date.month, day = date.day, timestamp = date.timestamp }
end
function playdate.epochFromTime(time) return math.floor(time.timestamp / 1000), time.timestamp % 1000 end

local function toRecord(value)
    if type(value) ~= "table" then return value end
    local record = host:newRecord()
    for key, item in pairs(value) do record[tostring(key)] = toRecord(item) end
    return record
end
local function fromRecord(value)
    if not host:isRecord(value) then return value end
    local result = {}
    local keys = host:keys(value)
    for index = 0, keys.length - 1 do
        local key = keys[index]
        result[tonumber(key) or key] = fromRecord(value[key])
    end
    return result
end
function playdate.datastore.write(value, name)
    return host:save(name, toRecord(value)), "Browser storage is unavailable."
end
function playdate.datastore.read(name)
    return fromRecord(host:loadSave(name))
end

function mtmStart()
    local buttons = {
        a = playdate.AButtonDown, b = playdate.BButtonDown, up = playdate.upButtonDown,
        down = playdate.downButtonDown, left = playdate.leftButtonDown, right = playdate.rightButtonDown
    }
    host:start(function() playdate.update() end, function(_, key)
        local button = buttons[key]
        if button then button() end
    end,
        function() playdate.gameWillPause() end, function() playdate.gameWillResume() end)
end
