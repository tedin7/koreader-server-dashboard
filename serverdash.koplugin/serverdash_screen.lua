-- Full-screen live dashboard of a server.
-- The request runs in a background curl: a slow or missing network never freezes the Kindle.
local Blitbuffer = require("ffi/blitbuffer")
local Button = require("ui/widget/button")
local CenterContainer = require("ui/widget/container/centercontainer")
local DataStorage = require("datastorage")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InputContainer = require("ui/widget/container/inputcontainer")
local JSON = require("json")
local LineWidget = require("ui/widget/linewidget")
local NetworkMgr = require("ui/network/manager")
local PluginShare = require("pluginshare")
local ProgressWidget = require("ui/widget/progresswidget")
local TextViewer = require("ui/widget/textviewer")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local ffi = require("ffi")
local Screen = Device.screen

ffi.cdef "int memcmp(const void *, const void *, size_t);"

local EVERY_S = 5 -- time between two requests
local K_MAX, K_STEP = 1.8, 0.05
local CHECK_S = 0.5 -- how often to look for the answer
local MAX_WAIT_S = 9 -- curl gives up after this
local CLEAN_EVERY = 360 -- full e-ink refresh every N updates (30 minutes)
local T1_EVERY_S = 240 -- keep the Kindle's own sleep timer away
local ANSWER = "/tmp/serverdash.json"

-- no grey text: on e-ink it is hard to read
local BLACK, WHITE = Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_WHITE

local function px(n) return Screen:scaleBySize(n) end

local function readFile(path)
    local f = io.open(path, "r")
    if not f then return nil end
    local s = f:read("*a")
    f:close()
    return s
end

local function readSetting(name)
    local s = readFile(DataStorage:getSettingsDir() .. "/" .. name)
    return s and s:gsub("%s+", "") or ""
end

local function shQuote(s) return "'" .. s:gsub("'", "'\\''") .. "'" end

local function gb(b) return string.format("%.0f", b / 1073741824) end

local Dashboard = InputContainer:extend{
    covers_fullscreen = true,
    on_close = nil,
    k = 1,
    autodim = nil, -- the AutoDim plugin, if it is on
    autosuspend = nil, -- the AutoSuspend plugin, if it is on
}

function Dashboard:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    self.margin = px(18)
    self.width = self.dimen.w - self.margin * 2
    self.message = "Connecting…"
    self.rounds = 0
    self.session = 0
    self.poll_task = function() self:request() end
    self.check_task = function() self:check() end
    self.t1_task = function() self:keepAwake() end
    self.ges_events = { TapAlarms = { GestureRange:new{ ges = "tap", range = self.dimen } } }
    if Device:hasKeys() then
        self.key_events.Close = { { Device.input.group.Back } }
    end
    self:draw()
end

function Dashboard:onShow()
    UIManager:setDirty(self, "full")
    self:keepAwake()
    self:request()
    return true
end

-- ---- data ----

function Dashboard:request()
    UIManager:unschedule(self.poll_task)
    UIManager:unschedule(self.check_task)
    if self.asleep then return end
    self:keepLight()
    if not NetworkMgr:isWifiOn() then
        self:showError("Wi-Fi is off")
        self:schedule()
        return
    end
    local base, token = readSetting("serverdash-url.txt"), readSetting("serverdash-token.txt")
    -- a new file per request: a late answer can never pass for the current one
    os.remove(self.file or ANSWER)
    self.session = self.session + 1
    self.file = ANSWER .. "." .. self.session
    os.remove(self.file)
    local tmp = self.file .. ".tmp"
    os.execute(string.format(
        "(curl -s --connect-timeout 4 --max-time %d -H %s -o %s %s; mv %s %s 2>/dev/null || : > %s) >/dev/null 2>&1 &",
        MAX_WAIT_S, shQuote("X-Dash-Token: " .. token), tmp, shQuote(base .. "/status"), tmp, self.file, self.file))
    self.asked = os.time()
    UIManager:scheduleIn(CHECK_S, self.check_task)
end

function Dashboard:check()
    local text = readFile(self.file)
    if not text then
        if os.time() - self.asked <= MAX_WAIT_S + 2 then
            UIManager:scheduleIn(CHECK_S, self.check_task)
            return
        end
        text = ""
    end
    os.remove(self.file)
    local ok, data = pcall(JSON.decode, text)
    if text == "" then
        self:showError("Server not reachable")
    elseif not ok or type(data) ~= "table" then
        self:showError("Invalid answer from the server")
    elseif not data.ok then
        self:showError(tostring(data.error or "unknown error"))
    else
        self.data, self.message, self.received = data, nil, os.time()
        self:update()
    end
    self:schedule()
end

function Dashboard:showError(text)
    self.message = text
    self:update()
end

-- ---- drawing ----

-- the page grows to fill the screen: self.k (1 = tightest) scales numbers, bars and gaps, never the running text
function Dashboard:q(n) return px(n * self.k) end

function Dashboard:text(s, size, options)
    options = options or {}
    return TextWidget:new{
        text = s,
        face = Font:getFace(options.bold and "tfont" or "smallinfofont", size),
        fgcolor = options.color or BLACK,
        max_width = options.width or self.width,
    }
end

-- text on the left, text on the right, on the full width
function Dashboard:line(left, right, width)
    local space = math.max(px(4), (width or self.width) - left:getSize().w - right:getSize().w)
    return HorizontalGroup:new{ align = "center", left, HorizontalSpan:new{ width = space }, right }
end

-- section title: black label, detail on the right, line below
function Dashboard:section(g, name, detail)
    table.insert(g, VerticalSpan:new{ width = self:q(9) })
    local n = self:text(name, 17, { bold = true })
    table.insert(g, self:line(n, self:text(detail or "", 14, { width = self.width - n:getSize().w - px(12) })))
    table.insert(g, LineWidget:new{ dimen = Geom:new{ w = self.width, h = px(1.5) }, background = BLACK })
    table.insert(g, VerticalSpan:new{ width = self:q(6) })
end

-- n equal cells on one row; build(i, width) builds the content
function Dashboard:row(n, gap, build)
    local w = math.floor((self.width - gap * (n - 1)) / n)
    local f = HorizontalGroup:new{ align = "top" }
    for i = 1, n do
        if i > 1 then table.insert(f, HorizontalSpan:new{ width = gap }) end
        table.insert(f, build(i, w))
    end
    return f
end

function Dashboard:centered(w, widget)
    return CenterContainer:new{ dimen = Geom:new{ w = w, h = widget:getSize().h }, widget }
end

-- big headline number; black when it needs attention
function Dashboard:tile(w, name, value, note, alert)
    local border = px(1.5)
    local inner = w - border * 2 - px(4) * 2
    local color = alert and WHITE or BLACK
    return FrameContainer:new{
        bordersize = border, color = BLACK, background = alert and BLACK or WHITE, radius = px(9),
        padding = px(4), padding_top = self:q(5), padding_bottom = self:q(7),
        VerticalGroup:new{
            align = "center",
            self:centered(inner, self:text(name, 14, { color = color, width = inner })),
            self:centered(inner, self:text(tostring(value), math.min(40, 31 * self.k), { bold = true, color = color, width = inner })),
            self:centered(inner, self:text(note, 14, { color = color, width = inner })),
        },
    }
end

-- small number with its name; a grey box marks the ones that need attention
function Dashboard:cell(w, name, value, alert)
    return FrameContainer:new{
        bordersize = 0, radius = px(6), padding = 0, padding_top = self:q(1), padding_bottom = self:q(3),
        background = alert and Blitbuffer.COLOR_GRAY_D or WHITE,
        VerticalGroup:new{
            align = "center",
            self:centered(w, self:text(tostring(value), math.min(28, 21 * self.k), { bold = true, width = w })),
            self:centered(w, self:text(name, 14, { width = w })),
        },
    }
end

function Dashboard:gauge(w, name, pct, detail, limits)
    local alert = limits and pct >= limits[1]
    return VerticalGroup:new{
        align = "left",
        self:line(self:text(name, 14), self:text(string.format("%d%%", math.floor(pct + 0.5)) .. (alert and " !" or ""), 19, { bold = true }), w),
        ProgressWidget:new{
            width = w, height = self:q(9), percentage = math.max(0, math.min(1, pct / 100)),
            margin_h = 0, margin_v = 0, radius = 0, bordersize = px(1), bordercolor = BLACK,
            fillcolor = BLACK, bgcolor = WHITE,
        },
        self:text(detail, 14, { width = w }),
    }
end

-- height: what the body may fill
function Dashboard:body(g, height)
    local d = self.data

    -- 1. headline tiles
    local tiles = d.tiles or {}
    if #tiles > 0 then
        table.insert(g, self:row(math.min(4, #tiles), px(7), function(i, w)
            local t = tiles[i]
            return self:tile(w, tostring(t.name), t.value, tostring(t.note or ""), t.alert)
        end))
    end

    -- 2. sections sent by the server: up to 6 numbers and some lines of text each
    for _, s in ipairs(d.sections or {}) do
        self:section(g, tostring(s.title), tostring(s.detail or ""))
        local cells = s.cells or {}
        if #cells > 0 then
            table.insert(g, self:row(math.min(6, #cells), px(6), function(i, w)
                return self:cell(w, tostring(cells[i].name), cells[i].value, cells[i].alert)
            end))
            table.insert(g, VerticalSpan:new{ width = px(3) })
        end
        for _, line in ipairs(s.lines or {}) do table.insert(g, self:text(tostring(line), 14)) end
    end

    -- 3. the machine
    local limits = d.thresholds or {}
    self:section(g, "Machine", d.machine)
    table.insert(g, self:row(4, px(14), function(i, w)
        if i == 1 then
            return self:gauge(w, "CPU", d.cpu_pct, string.format("load %.1f of %d", d.load[1], d.cores))
        elseif i == 2 then
            return self:gauge(w, "RAM", 100 * d.ram.used_b / d.ram.total_b, gb(d.ram.used_b) .. " of " .. gb(d.ram.total_b) .. " GB", limits.ram)
        elseif i == 3 then
            return self:gauge(w, "Disk", d.disk.pct, gb(d.disk.free_b) .. " GB free", limits.disk)
        end
        return self:gauge(w, "Swap", d.swap.total_b > 0 and 100 * d.swap.used_b / d.swap.total_b or 0,
            gb(d.swap.used_b) .. " of " .. gb(d.swap.total_b) .. " GB")
    end))

    -- 4. alarms, in two columns, as many as fit
    local alarms = d.alarms or {}
    self:section(g, "To check: " .. #alarms, "■ critical  □ warning")
    if #alarms == 0 then table.insert(g, self:text("All good", 14)) end
    g:resetLayout()
    self.list_top = g:getSize().h + px(12)
    self.alarms = alarms
    local air = px(12 * (self.k - 1))
    local line = self:text("Ag", 14):getSize().h + air
    local room = 2 * math.max(1, math.floor((height - g:getSize().h) / line))
    g:resetLayout()
    local shown = #alarms <= room and #alarms or room - 1
    local gap = px(12)
    local half = math.floor((self.width - gap) / 2)
    -- read down the left column, then down the right one
    local rows = math.ceil(math.min(#alarms, room) / 2)
    local function entry(i)
        if i > shown then
            local more = #alarms - shown
            return self:text(more > 0 and i == shown + 1 and more .. " more: tap here" or "", 14, { bold = true, width = half })
        end
        return self:text((alarms[i].critical and "■ " or "□ ") .. tostring(alarms[i].title), 14, { width = half })
    end
    self.all_shown = shown == #alarms
    for i = 1, rows do
        local left = entry(i)
        table.insert(g, HorizontalGroup:new{
            align = "center", left,
            HorizontalSpan:new{ width = half + gap - left:getSize().w }, entry(rows + i),
        })
        if air > 0 then table.insert(g, VerticalSpan:new{ width = air }) end
    end
end

function Dashboard:onTapAlarms(_, ges)
    if not self.alarms or #self.alarms == 0 or ges.pos.y < (self.list_top or math.huge) then return end
    local lines = {}
    for _, v in ipairs(self.alarms) do table.insert(lines, (v.critical and "■  " or "□  ") .. tostring(v.title)) end
    self.viewer = TextViewer:new{
        title = "To check: " .. #self.alarms, text = table.concat(lines, "\n\n"), justified = false,
    }
    UIManager:show(self.viewer)
    return true
end

function Dashboard:draw()
    if self[1] then self[1]:free() end
    local close = Button:new{
        text = " × ", bordersize = 1, radius = px(8), padding = px(5), text_font_size = 20,
        callback = function() self:onClose() end, show_parent = self,
    }
    local status, bold_status
    if self.message then
        status = self.message
        if self.received then status = status .. "  ·  data from " .. os.date("%H:%M:%S", self.received) end
        bold_status = self.data ~= nil
    else
        status = "Updated at " .. os.date("%H:%M:%S", self.received) .. ((self.data.note or "") ~= "" and "  ·  " .. tostring(self.data.note) or "")
    end
    local height = self.dimen.h - px(12) * 2
    local function compose(k)
        self.k, self.all_shown = k, true
        local g = VerticalGroup:new{
            align = "left",
            self:line(self:text(self.data and tostring(self.data.name or "Server") or "Server", 26, { bold = true }), close),
            self:text(status, 13, { bold = bold_status }),
            VerticalSpan:new{ width = self:q(7) },
        }
        if self.data then
            local ok, err = pcall(self.body, self, g, height)
            if not ok then
                require("logger").warn("serverdash:", err)
                table.insert(g, self:text("Incomplete data from the server", 20, { bold = true }))
            end
        end
        g:resetLayout()
        return g, self.all_shown and g:getSize().h <= height
    end
    -- start from the last good size: usually one or two tries
    local k = math.min(K_MAX, (self.k_good or K_MAX) + K_STEP)
    local g, fits = compose(k)
    while fits and k < K_MAX do -- fewer alarms than before: grow at once
        local larger = math.min(K_MAX, k + K_STEP)
        local g2, fits2 = compose(larger)
        k = larger
        g:free()
        g, fits = g2, fits2
    end
    while not fits and k > 1 do
        g:free()
        k = math.max(1, k - K_STEP)
        g, fits = compose(k)
    end
    if self.data then self.k_good = k end
    self[1] = FrameContainer:new{
        width = self.dimen.w, height = self.dimen.h, bordersize = 0, background = WHITE,
        padding = 0, padding_top = px(12), padding_bottom = px(12),
        padding_left = self.margin, padding_right = self.margin,
        g,
    }
end

function Dashboard:schedule()
    UIManager:unschedule(self.poll_task)
    UIManager:scheduleIn(EVERY_S, self.poll_task)
end

-- The rectangles that differ from the page already on screen; nil = no page to compare with.
-- Only these are refreshed: refreshing the whole e-ink panel every 5 seconds makes it flicker.
function Dashboard:changes()
    local w, h = self.dimen.w, self.dimen.h
    local before, now = self.page, Blitbuffer.new(w, h, Screen.bb:getType())
    self:paintTo(now, 0, 0)
    self.page = now
    if not before then return nil end
    local byte, stride = now:getBytesPerPixel(), tonumber(now.stride)
    local a, b = ffi.cast("const uint8_t *", before.data), ffi.cast("const uint8_t *", now.data)
    local CELL, GAP_X, GAP_Y = 16, 3, 12 -- close changes make one rectangle
    local areas, band = {}, nil
    local function closeBand()
        local from, last
        local function add()
            table.insert(areas, Geom:new{
                x = from * CELL, y = band.y1,
                w = math.min(w, (last + 1) * CELL) - from * CELL, h = band.y2 - band.y1 + 1,
            })
        end
        for c = 0, math.ceil(w / CELL) - 1 do
            if band.cells[c] then
                if from and c - last > GAP_X then add(); from = nil end
                from, last = from or c, c
            end
        end
        add()
        band = nil
    end
    for y = 0, h - 1 do
        local ra, rb = a + y * stride, b + y * stride
        if ffi.C.memcmp(ra, rb, w * byte) ~= 0 then
            band = band or { y1 = y, cells = {} }
            band.y2 = y
            for c = 0, math.ceil(w / CELL) - 1 do
                local x = c * CELL
                if not band.cells[c] and ffi.C.memcmp(ra + x * byte, rb + x * byte, math.min(CELL, w - x) * byte) ~= 0 then
                    band.cells[c] = true
                end
            end
        elseif band and y - band.y2 > GAP_Y then
            closeBand()
        end
    end
    if band then closeBand() end
    before:free()
    return areas
end

function Dashboard:update()
    self:draw()
    self.rounds = self.rounds + 1
    local areas = self:changes()
    if self.rounds % CLEAN_EVERY == 0 then
        UIManager:setDirty(self, "full")
    elseif not areas then
        UIManager:setDirty(self, "ui")
    else
        for _, z in ipairs(areas) do UIManager:setDirty(self, "ui", z) end
    end
end

-- ---- staying awake ----

-- No sleep and no dimming while the dashboard is open; both are back as soon as it closes.
function Dashboard:keepLight()
    PluginShare.pause_auto_suspend = true
    -- AutoDim counts from the last touch: tell it there has just been one
    if self.autodim then self.autodim:onInputEvent() end
    -- AutoSuspend too: paused but idle for longer than its timeout, its Kindle timer
    -- reschedules itself with a negative delay, forever, and freezes KOReader
    if self.autosuspend then self.autosuspend:onInputEvent() end
end

function Dashboard:keepAwake()
    local powerd = Device:getPowerDevice()
    if powerd.resetT1Timeout then powerd:resetT1Timeout() end
    UIManager:scheduleIn(T1_EVERY_S, self.t1_task)
end

function Dashboard:stopAll()
    UIManager:unschedule(self.poll_task)
    UIManager:unschedule(self.check_task)
    UIManager:unschedule(self.t1_task)
end

function Dashboard:onSuspend()
    self.asleep = true
    self:stopAll()
end

function Dashboard:onResume()
    if not self.asleep then return end
    self.asleep = false
    self:keepLight()
    self:keepAwake()
    -- the Wi-Fi needs a moment after waking up
    UIManager:scheduleIn(3, self.poll_task)
end

function Dashboard:onClose()
    UIManager:close(self)
    if self.on_close then self.on_close() end
    return true
end

function Dashboard:onCloseWidget()
    if self.viewer then UIManager:close(self.viewer) end
    self:stopAll()
    PluginShare.pause_auto_suspend = nil
    if self.file then os.remove(self.file) end
    if self.page then self.page:free(); self.page = nil end
    UIManager:setDirty(nil, "full")
end

return Dashboard
