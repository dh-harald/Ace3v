-- LibConfig-1.0
--
-- A vanilla (WoW 1.12.1 / Lua 5.0) options-window library. It takes an
-- AceConfig-format options table (the same shape AceConfigDialog-3.0 consumes)
-- and renders it into its own window: a list of registered addons/categories on
-- the left, the selected category's options on the right (nested groups shown
-- as inline section headers). lib:Embed renders the same pages into a frame of
-- the host addon instead, without the window around them.
--
-- This replaces `InterfaceOptionsFrame_OpenToCategory`, whose Blizzard
-- Interface Options frame is broken on the Unreal Azeroth 1.12.1 server (and
-- needlessly heavyweight on a plain 1.12.1 client).
--
-- The look borrows ElvUI's *colour palette only*; the widget/frame mechanics
-- follow UnrealUI's proven-on-this-client patterns (flat fill backdrops,
-- explicit 1px borders drawn as textures, a drag-thumb Button for `range`
-- instead of the broken native Slider, an own colour dialog instead of the
-- broken native ColorPickerFrame).
--
-- Distributed as a LibStub embedded minor, like Ace3.

local MAJOR, MINOR = "LibConfig-1.0", 10
local lib, oldminor = LibStub:NewLibrary(MAJOR, MINOR)
if not lib then
    return -- already loaded (older/newer minor)
end

-- ===========================================================================
-- Theme (ElvUI palette)
-- ===========================================================================
local THEME = {
    -- backdrop / border
    backdrop     = { 0.10, 0.10, 0.10, 1.00 },
    backdropFade = { 0.06, 0.06, 0.06, 0.80 },
    border       = { 0.31, 0.31, 0.31, 1.00 },
    borderDim    = { 0.22, 0.22, 0.22, 1.00 },
    hover        = { 0.60, 0.60, 0.60, 1.00 },
    -- the line under a section title and under a tab strip; a key of its
    -- own, so a skin that sets `hover` to an interaction colour does not
    -- also paint these static lines with it
    rule         = { 0.60, 0.60, 0.60, 1.00 },
    -- accent (#FFD100)
    accent       = { 1.00, 0.82, 0.00, 1.00 },
    -- The accent with the colour taken out of it, for a control that is
    -- switched ON but cannot be operated. Stands in for AceGUI's
    -- SetDesaturation(check, true), which real ElvUI's own config window
    -- uses on a disabled checkbox.
    accentDim    = { 0.55, 0.55, 0.55, 1.00 },
    accentFill   = { 1.00, 0.82, 0.00, 0.22 },
    sliderThumb  = { 1.00, 0.82, 0.00, 1.00 },
    -- text
    text         = { 1.00, 1.00, 1.00, 1.00 },
    textDim      = { 0.60, 0.60, 0.60, 1.00 },
    -- the message under a control whose value `validate` rejected
    -- (see ValidateValue)
    error        = { 1.00, 0.30, 0.30, 1.00 },
    -- flat white texture tinted via SetVertexColor for everything
    plain        = "Interface\\BUTTONS\\WHITE8X8",
}

-- Layout (UnrealUI's sizes)
local PANEL_WIDTH, PANEL_HEIGHT = 700, 580
local SIDEBAR_WIDTH = 168
local HEADER_HEIGHT, FOOTER_HEIGHT = 46, 46
local MARGIN = 12
local CONTENT_LEFT = SIDEBAR_WIDTH + MARGIN * 2        -- 192
-- Gutter permanently reserved down the right-hand side of the content
-- area for the scrollbar (MINOR 11). Reserved even when the scrollbar is
-- hidden, so the content width never changes underneath a rendered page --
-- and, more importantly, so the scrollbar can never sit ON TOP of a
-- widget and steal its clicks, which is exactly the bug MINOR 7 had to
-- fix when the old loose scroll buttons overlapped the last option in a
-- long list.
local SCROLLBAR_GUTTER = 20
-- A few pixels of safety margin on the right: on Unreal Azeroth the panel
-- renders slightly narrower, so a widget sized to the full content width gets
-- its right edge clipped by a few pixels (dropdown menus, slider value text).
local CONTENT_WIDTH = PANEL_WIDTH - CONTENT_LEFT - MARGIN - 6 - SCROLLBAR_GUTTER -- 470
local LABEL_WIDTH = 200
local CONTROL_GAP = 12
local CONTROL_WIDTH = CONTENT_WIDTH - LABEL_WIDTH - CONTROL_GAP -- 284

local ROW_HEIGHT = 24
local ROW_GAP = 8
local HEADER_H = 30
local SLIDER_H = 56
local DESC_H = 20
-- `multiselect`: the narrowest column an entry gets (as many columns as
-- fit the content width), and the gap between an entry's box and its text.
local MULTISELECT_COLUMN_WIDTH = 140
local MULTISELECT_LABEL_GAP = 6
local BUTTON_LABEL_OFFSET_Y = -2

-- The options window. Forward-declared here, before the widget constructors,
-- so MeasureTextWidth can host its measuring FontString on it. Assigned in
-- Build().
local panel

-- Forward-declared because CreateDropdown's AnchorMenuToButton
-- branches on the client, and DetectUA is defined next to the drag-capture
-- code it was written for, much further down.
local DetectUA

-- Height/width of a laid-out frame, taken from its edges. The real 1.12.1
-- client returns GetHeight/GetWidth of a frame sized by its ANCHORS (no
-- SetHeight/SetWidth) multiplied by the UI scale -- measured on
-- LibConfigContentScroll at UI scale 0.64: GetHeight 312.32, GetTop-GetBottom
-- 487.99, and the client's own scroll range 192 = 680 - 488. The edges are
-- right on both clients. Used only for fixed, anchor-sized frames: a frame
-- that was just resized or moved may still report its previous edges.
-- GetHeight/GetWidth is the fallback for a frame not laid out yet.
local function FrameHeight(frame)
    local okTop, top = pcall(frame.GetTop, frame)
    local okBottom, bottom = pcall(frame.GetBottom, frame)
    if okTop and okBottom and tonumber(top) and tonumber(bottom) then
        return top - bottom
    end
    local ok, height = pcall(frame.GetHeight, frame)
    return (ok and tonumber(height)) or nil
end

local function FrameWidth(frame)
    local okLeft, left = pcall(frame.GetLeft, frame)
    local okRight, right = pcall(frame.GetRight, frame)
    if okLeft and okRight and tonumber(left) and tonumber(right) then
        return right - left
    end
    local ok, width = pcall(frame.GetWidth, frame)
    return (ok and tonumber(width)) or nil
end

-- Tracks whichever EditBox (plain `type = "input"` field, or the range
-- slider's own editable value readout) currently has keyboard focus, if
-- any -- set on OnEditFocusGained, cleared on OnEditFocusLost, by both
-- CreateEditBox and CreateSlider below. Exists so Build()'s own panel
-- Close handling can force a pending edit to commit before hiding (see
-- that OnHide handler for why: closing the panel via Close would
-- otherwise lose whatever was typed unless Enter was also pressed first).
local focusedEditBox

-- ===========================================================================
-- Small helpers
-- ===========================================================================
local function GetGlobal(name)
    if type(getglobal) == "function" then
        return getglobal(name)
    end
    if _G then
        return _G[name]
    end
    return nil
end

-- Lets Escape close `frame` (UISpecialFrames, which finds frames by global
-- name). The name is pointed at `frame` first: every addon embedding this
-- library builds its windows under the same names, and on the 1.12.1 client
-- a CreateFrame with a name already in use keeps the global on the FIRST
-- frame. An older copy that built its window before this copy took over
-- (e.g. through AddToBlizOptions at load) would otherwise own the name, and
-- Escape would hide that hidden frame instead of the visible one.
local function RegisterSpecialFrame(name, frame)
    if type(setglobal) == "function" then
        setglobal(name, frame)
    elseif _G then
        _G[name] = frame
    end
    if type(UISpecialFrames) ~= "table" then return end
    local i
    for i = 1, table.getn(UISpecialFrames) do
        if UISpecialFrames[i] == name then return end
    end
    table.insert(UISpecialFrames, name)
end

-- ===========================================================================
-- Theme tracking (lib:SetTheme)
--
-- lib:SetTheme rewrites THEME's colour tables IN PLACE, so every closure and
-- option holding one of them (hover handlers, `options.color or THEME.text`)
-- reads the new colour from then on. What is already on screen is repainted
-- in two ways:
-- * page content (widgets, dropdown menus) is built anew on every render,
--   so the open views are simply rendered again (lib:NotifyChange);
-- * the frames built once and kept -- the window chrome, the pooled sidebar
--   rows, every scrollbar, the colour dialog -- are built with
--   `themeTracking` raised, and meanwhile the colour primitives below
--   remember each region they paint and with which colour table. A later
--   paint of a remembered region (hover, selection) updates the entry, and
--   lib:SetTheme paints every remembered region again.
-- Content regions are not remembered: they are thrown away on every render,
-- and the list would only grow.
-- ===========================================================================
local themeTracking = 0
-- region -> { kind, colour table }; kind is "vertex", "text" or "backdrop".
local themedRegions = {}

local function RememberColor(region, kind, color)
    local entry = themedRegions[region]
    if entry then
        entry[1] = kind
        entry[2] = color
    elseif themeTracking > 0 then
        themedRegions[region] = { kind, color }
    end
end

local function ApplyColor(region, kind, color)
    local r, g, b, a = color[1], color[2], color[3], color[4] or 1
    if kind == "text" then
        pcall(region.SetTextColor, region, r, g, b, a)
    elseif kind == "backdrop" then
        pcall(region.SetBackdropColor, region, r, g, b, a)
    elseif region.SetVertexColor then
        pcall(region.SetVertexColor, region, r, g, b, a)
    end
end

local function SetRegionColor(region, color)
    if not region then return end
    color = color or THEME.text
    ApplyColor(region, "vertex", color)
    RememberColor(region, "vertex", color)
end

local function SetTextColor(label, color)
    if not label then return end
    color = color or THEME.text
    ApplyColor(label, "text", color)
    RememberColor(label, "text", color)
end

-- ===========================================================================
-- Skin primitives (adapted from UnrealUI core/style.lua)
-- ===========================================================================
local EDGES = {
    { "TOPLEFT",     "TOPRIGHT",    "horizontal" },
    { "BOTTOMLEFT",  "BOTTOMRIGHT", "horizontal" },
    { "TOPLEFT",     "BOTTOMLEFT",  "vertical"   },
    { "TOPRIGHT",    "BOTTOMRIGHT", "vertical"   },
}

local function CreateBorder(frame, thickness)
    if not frame or not frame.CreateTexture then return nil end
    thickness = tonumber(thickness) or 1
    if thickness < 1 then thickness = 1 end

    if not frame.lcEdges then
        local edges = {}
        local i
        for i = 1, table.getn(EDGES) do
            local anchor = EDGES[i]
            local edge = frame:CreateTexture(nil, "OVERLAY")
            edge:SetTexture(THEME.plain)
            SetRegionColor(edge, THEME.border)
            edge:SetPoint(anchor[1], frame, anchor[1], 0, 0)
            edge:SetPoint(anchor[2], frame, anchor[2], 0, 0)
            edges[i] = edge
        end
        frame.lcEdges = edges
    end

    local i
    for i = 1, table.getn(EDGES) do
        if EDGES[i][3] == "horizontal" then
            frame.lcEdges[i]:SetHeight(thickness)
        else
            frame.lcEdges[i]:SetWidth(thickness)
        end
    end
    return frame.lcEdges
end

local function SetBorderColor(frame, color)
    if not frame or not frame.lcEdges then return end
    color = color or THEME.border
    local i
    for i = 1, table.getn(frame.lcEdges) do
        SetRegionColor(frame.lcEdges[i], color)
    end
end

-- Fill-only backdrop + explicit border. edgeFile is deliberately omitted: it
-- does not rasterize on this client (UnrealUI knowledge.json / rendering).
local function CreateBackdrop(frame, options)
    if not frame then return frame end
    options = options or {}
    local background = options.background or THEME.backdrop
    -- options.border is a colour override (a table) or `false` to skip the
    -- border entirely -- never a boolean `true`. Guard against a stray boolean
    -- so it can never flow into SetBorderColor as a colour.
    local border = (type(options.border) == "table" and options.border) or THEME.border

    if frame.SetBackdrop then
        local ok = pcall(frame.SetBackdrop, frame, {
            bgFile = THEME.plain,
            tile = false,
            tileSize = 0,
            insets = { left = 0, right = 0, top = 0, bottom = 0 },
        })
        if ok then
            ApplyColor(frame, "backdrop", background)
            RememberColor(frame, "backdrop", background)
            pcall(frame.SetBackdropBorderColor, frame, 0, 0, 0, 0)
        else
            if not frame.lcFill and frame.CreateTexture then
                local fill = frame:CreateTexture(nil, "BACKGROUND")
                fill:SetTexture(THEME.plain)
                fill:SetAllPoints(frame)
                frame.lcFill = fill
            end
            SetRegionColor(frame.lcFill, background)
        end
    end

    if options.border ~= false then
        CreateBorder(frame, options.thickness)
        SetBorderColor(frame, border)
    end
    return frame
end

local function SetBackgroundColor(frame, color)
    if not frame then return end
    color = color or THEME.backdrop
    if frame.lcFill then
        SetRegionColor(frame.lcFill, color)
        return
    end
    if frame.SetBackdropColor then
        ApplyColor(frame, "backdrop", color)
        RememberColor(frame, "backdrop", color)
    end
end

local function CreatePanel(parent, options)
    options = options or {}
    local frame = CreateFrame("Frame", options.name, parent or UIParent)
    frame:SetWidth(options.width or 100)
    frame:SetHeight(options.height or 20)
    return CreateBackdrop(frame, options)
end

local function CreateLabel(parent, options)
    if not parent or not parent.CreateFontString then return nil end
    options = options or {}

    local ok, label = false, nil
    if options.inherits then
        ok, label = pcall(parent.CreateFontString, parent, options.name, options.layer or "OVERLAY", options.inherits)
    end
    if not ok or not label then
        ok, label = pcall(parent.CreateFontString, parent, options.name, options.layer or "OVERLAY")
    end
    if not ok or not label then return nil end

    if options.font and options.size then
        pcall(label.SetFont, label, options.font, options.size)
    end
    SetTextColor(label, options.color or THEME.text)

    if options.justify then
        pcall(label.SetJustifyH, label, options.justify)
    end
    if options.width then
        pcall(label.SetWidth, label, options.width)
    end
    if options.height then
        pcall(label.SetHeight, label, options.height)
    end
    -- Every caller passes false: with SetNonSpaceWrap(true), Unreal Azeroth
    -- breaks a line at any character, inside a word even where a space
    -- would do.
    if options.nonSpaceWrap ~= nil and label.SetNonSpaceWrap then
        pcall(label.SetNonSpaceWrap, label, options.nonSpaceWrap and true or false)
    end
    return label
end

local function CreateButton(parent, options)
    options = options or {}
    local width = options.width or 100
    local height = options.height or 22

    local button = CreateFrame("Button", options.name, parent or UIParent)
    button:SetWidth(width)
    button:SetHeight(height)
    pcall(button.EnableMouse, button, true)
    -- A disabled button keeps the mouse (its tooltip still shows) but
    -- draws dimmed, does not light up and ignores clicks.
    local disabled = options.disabled and true or false
    local border = options.border
    local hoverBorder = options.hoverBorder
    if disabled then
        border, hoverBorder = THEME.borderDim, THEME.borderDim
    end
    if disabled then
        CreateBackdrop(button, {
            background = options.background,
            border = border,
            thickness = options.thickness,
        })
    else
        CreateBackdrop(button, options)
    end

    local label = CreateLabel(button, {
        color = disabled and THEME.textDim or options.textColor or THEME.text,
        inherits = "GameFontNormal",
        width = math.max(1, width - 8),
        height = math.max(1, height - 4),
        nonSpaceWrap = false,
    })
    if label then
        pcall(label.ClearAllPoints, label)
        pcall(label.SetPoint, label, "CENTER", button, "CENTER", 0, BUTTON_LABEL_OFFSET_Y)
        label:SetText(options.text or "")
    end
    button.label = label

    button:SetScript("OnEnter", function()
        SetBorderColor(button, hoverBorder or THEME.hover)
    end)
    button:SetScript("OnLeave", function()
        SetBorderColor(button, (type(border) == "table" and border) or THEME.border)
    end)

    if type(options.onClick) == "function" and not disabled then
        button:SetScript("OnClick", options.onClick)
    end
    return button
end

-- ===========================================================================
-- Artwork glyphs (+/- collapse markers, navigation arrows)
--
-- The library SHIPS ITS OWN artwork, in Media/ next to this file:
-- PlusMinusButton.blp and SquareButtonTextures.blp. They are the same two
-- sprite sheets ElvUI uses for exactly these jobs, brought in so the
-- config window looks like the rest of an ElvUI-styled UI -- but this
-- library depends on NOTHING, so the files live here rather than being
-- referenced out of some consumer addon's folder. A third, own file,
-- LibConfigSpeaker.tga (a white speaker, tinted when drawn), is the play
-- button of a sound dropdown's rows; the 1.12.1 client has no speaker icon.
--
-- FINDING THE FILES IS THE ONLY HARD PART. This library is EMBEDDED, so
-- its on-disk location differs per consumer
-- (Interface\AddOns\ElvUI_Config\Libraries\LibConfig-1.0\ for one,
-- Interface\AddOns\Bagzen\lib\LibConfig-1.0\ for another), and WoW texture
-- paths are absolute from Interface\ with no relative form. DeriveOwnPath
-- below recovers it from this file's own chunk name: in full from
-- `debug.getinfo` where the debug library exists (SourceFolder), otherwise
-- from `debugstack()`, whose traceback lines carry the same name, but
-- shortened -- documented on Unreal Azeroth
-- (UnrealAzeroth_LuaAPI/en/globals/Helpers.md, where it also normalizes
-- forward slashes to backslashes) and present on real 1.12.1 too.
--
-- If that ever fails, the glyphs fall back to the plain ASCII characters
-- this library has always drawn ("+", "-", "^", "v") -- a cosmetic
-- downgrade, never an error. A consumer can also override the paths
-- explicitly with :SetMedia{} (e.g. to supply its own art).
--
-- The TexCoords are ElvUI's own, copied from its Skins module rather than
-- eyeballed: PLUS/MINUS are the two halves of `PlusMinusButton`, and the
-- four arrows are cells of the shared `SquareButtonTextures` sheet. DOWN
-- and RIGHT deliberately have their coordinate pairs REVERSED (top>bottom,
-- left>right) -- that is ElvUI's own way of flipping UP/LEFT rather than
-- storing separate cells, and it works with the plain 4-argument
-- SetTexCoord form.
-- ===========================================================================
lib.media = lib.media or {}

-- Characters that cannot appear inside a texture path, used to find where
-- the path starts when walking backwards from this file's own name in a
-- traceback line.
local PATH_DELIMITERS = " \t\n\r\"'()[]:,@<>"

-- This library's own folder name. Fixed by definition (a LibStub embed
-- keeps the library's canonical folder name), which is what makes it
-- possible to rebuild a path the traceback truncated -- see DeriveOwnPath.
local LIB_FOLDER = "LibConfig-1.0"

-- Rebuilds a folder path whose HEAD was cut off, from the installed addons'
-- folder names. The full path is always "Interface\AddOns\<addon>\...", and
-- the surviving tail starts somewhere inside that prefix. An addon qualifies
-- when the end of its "Interface\AddOns\<name>\" overlaps the start of the
-- tail at least up to the tail's first backslash, so the partial first segment
-- is fully accounted for. The longest overlap wins; a tie is ambiguous and
-- returns nil, so the glyphs fall back to text rather than load nothing.
-- Compared case-insensitively, as the legacy client resolves paths that way.
local function RebuildHead(tail)
    if type(GetNumAddOns) ~= "function" or type(GetAddOnInfo) ~= "function" then return nil end
    local lowerTail = string.lower(tail)
    local firstSlash = string.find(lowerTail, "\\", 1, true)
    if not firstSlash then return nil end
    local tailLen = string.len(lowerTail)

    local okCount, count = pcall(GetNumAddOns)
    if not okCount or type(count) ~= "number" then return nil end

    local best, bestOverlap, tie = nil, 0, false
    local i
    for i = 1, count do
        local okInfo, name = pcall(GetAddOnInfo, i)
        if okInfo and type(name) == "string" and name ~= "" then
            local root = "Interface\\AddOns\\" .. name .. "\\"
            local lowerRoot = string.lower(root)
            local rootLen = string.len(lowerRoot)
            local k = (rootLen < tailLen) and rootLen or tailLen
            while k >= firstSlash do
                if string.sub(lowerRoot, rootLen - k + 1) == string.sub(lowerTail, 1, k) then break end
                k = k - 1
            end
            if k >= firstSlash then
                if k > bestOverlap then
                    best, bestOverlap, tie = root .. string.sub(tail, k + 1), k, false
                elseif k == bestOverlap then
                    tie = true
                end
            end
        end
    end
    if tie then return nil end
    return best
end

-- This file's own folder from `debug.getinfo`, or nil where the debug
-- library is missing or the chunk name is not a file path. Its `source`
-- field holds the chunk name UNSHORTENED -- only a traceback cuts it.
-- Unreal Azeroth reports "Interface/AddOns/<addon>/.../LibConfig-1.0.lua":
-- forward slashes, no leading "@" (Lua's own file-chunk marker, stripped
-- here if present).
local function SourceFolder()
    if type(debug) ~= "table" or type(debug.getinfo) ~= "function" then return nil end
    local ok, info = pcall(debug.getinfo, SourceFolder, "S")
    if not ok or type(info) ~= "table" or type(info.source) ~= "string" then return nil end
    local source = string.gsub(info.source, "/", "\\")
    if string.sub(source, 1, 1) == "@" then source = string.sub(source, 2) end
    local fileStart = string.find(source, "LibConfig%-1%.0%.lua$")
    if not fileStart or fileStart == 1 then return nil end
    if string.sub(source, 1, 3) == "..." then return nil end
    return string.sub(source, 1, fileStart - 1)
end

-- Recovers this file's own folder ("...\LibConfig-1.0\"): from
-- SourceFolder when it answers, otherwise from a traceback. Returns nil
-- rather than guessing if anything about the string is unexpected -- the
-- caller degrades to text glyphs.
--
-- Deliberately does NOT look for a literal "Interface\" prefix (a first
-- attempt did, and came back empty in-game): the traceback's exact
-- framing is client-specific -- Unreal Azeroth documents that it strips
-- the first two lines and rewrites `[string "` prefixes -- so anything
-- assumed about the text AROUND the file name is a guess. Walking
-- backwards from the file name to the first character that cannot be part
-- of a path makes no such assumption.
--
-- The raw traceback is kept on `lib.mediaDebug` so a failure is
-- diagnosable in one line in-game:
--     /run print(LibStub("LibConfig-1.0").mediaDebug)
local function DeriveOwnPath()
    local sourceFolder = SourceFolder()
    if sourceFolder then
        lib.mediaDebug = "debug.getinfo: " .. sourceFolder
        return sourceFolder
    end

    if type(debugstack) ~= "function" then
        lib.mediaDebug = "debugstack is not a function on this client"
        return nil
    end

    -- Called DIRECTLY, not through pcall. A pcall inserts a C call
    -- boundary at the very top of the stack that debugstack is about to
    -- walk, which is exactly the region Unreal Azeroth then trims (it
    -- strips the first two lines of the raw traceback) -- so the frames
    -- carrying this file's own path can end up cut off, or never reported
    -- past the pcall boundary at all. The `type()` check above is the real
    -- protection here; the pcall was only ever guarding against a
    -- traceback function erroring, which it does not do.
    local stack = debugstack()
    if type(stack) ~= "string" or stack == "" then
        lib.mediaDebug = "debugstack returned nothing usable"
        return nil
    end
    lib.mediaDebug = stack

    -- Real 1.12.1 and Unreal Azeroth both report backslashes, but
    -- normalize anyway rather than depend on it.
    stack = string.gsub(stack, "/", "\\")

    -- Walks backwards from `stopAt` to the first character that cannot be
    -- part of a path, and returns what lies between.
    local function PathTokenBefore(stopAt)
        local head = string.sub(stack, 1, stopAt - 1)
        local i = string.len(head)
        while i > 0 do
            local c = string.sub(head, i, i)
            if string.find(PATH_DELIMITERS, c, 1, true) then break end
            i = i - 1
        end
        return string.sub(head, i + 1)
    end

    -- CASE 1: the whole path is present. Everything before the file name
    -- is the folder.
    local fileStart = string.find(stack, "LibConfig%-1%.0%.lua")
    if fileStart then
        local path = PathTokenBefore(fileStart)
        if path == "" then return nil end
        -- The real 1.12.1 client (Lua 5.0) truncates a long chunk name from
        -- the FRONT and keeps its end behind a literal "...", confirmed live:
        --
        --   ...vUI_Config\Libraries\LibConfig-1.0\LibConfig-1.0.lua:...
        --
        -- The file name is present, but the folder's head is not, and a path
        -- starting with "..." loads nothing.
        if string.sub(path, 1, 3) == "..." then
            return RebuildHead(string.sub(path, 4))
        end
        return path
    end

    -- CASE 2: the path is truncated from the END, as Unreal Azeroth does.
    -- Confirmed from a live traceback:
    --
    --   Interface\AddOns\ElvUI_Config\Libraries\Lib...":375: in function 'DeriveOwnPath'
    --
    -- Lua caps the chunk name it stores per function (LUA_IDSIZE), so a
    -- deeply embedded library's path is cut short with a literal "..." --
    -- here after only 43 characters, which lands PART WAY THROUGH this
    -- library's own folder name. The file name never appears at all, so no
    -- amount of searching for it can work; the tail has to be
    -- RECONSTRUCTED instead.
    --
    -- That is possible because the only unknown is the host's own folder
    -- layout, and the truncation always cuts a path we already know the
    -- END of: this library's folder is named LIB_FOLDER by definition.
    local dots = string.find(stack, "%.%.%.")
    if not dots then return nil end

    local truncated = PathTokenBefore(dots)
    if truncated == "" then return nil end

    -- Split off whatever partial segment the cut left behind.
    local lastSlash, init = nil, 1
    while true do
        local at = string.find(truncated, "\\", init, true)
        if not at then break end
        lastSlash = at
        init = at + 1
    end
    if not lastSlash then return nil end

    local folder = string.sub(truncated, 1, lastSlash)      -- keeps the trailing "\"
    local partial = string.sub(truncated, lastSlash + 1)

    -- If our own folder is already complete in the surviving text, the
    -- partial is the start of the FILE name -- the folder is what we want.
    if string.find(folder, LIB_FOLDER .. "\\", 1, true) then
        return folder
    end

    -- Otherwise the cut landed inside our folder's name: complete it, but
    -- ONLY if what survived really is a prefix of it. Anything else means
    -- the truncation happened further up the path, where there is nothing
    -- left to reconstruct from -- return nil and let the glyphs fall back
    -- to text rather than invent a path that would silently load nothing.
    -- Ambiguous when an intermediate folder starts the same way: in
    -- "Interface\AddOns\MikScrollingBattleText\Lib..." the "Lib" is
    -- "Libraries\", and this completes to a folder that does not exist
    -- (blank glyphs). Only reached where SourceFolder has no answer.
    if partial == string.sub(LIB_FOLDER, 1, string.len(partial)) then
        return folder .. LIB_FOLDER .. "\\"
    end

    return nil
end

-- Resolved LAZILY, on the first glyph actually drawn, not at file load.
--
-- Two reasons. The traceback at main-chunk load time is the SHALLOWEST it
-- will ever be, and Unreal Azeroth strips its first two lines -- which can
-- take the only path-bearing line with them. And a failure at load would
-- be permanent, whereas this retries until it succeeds.
local mediaResolved = false
local function EnsureMediaPath()
    if mediaResolved then return end
    if lib.media.plusMinus and lib.media.arrows and lib.media.speaker then
        mediaResolved = true
        return
    end
    local ownPath = DeriveOwnPath()
    lib.mediaPath = ownPath
    if not ownPath then return end
    lib.media.plusMinus = lib.media.plusMinus or (ownPath .. "Media\\PlusMinusButton")
    lib.media.arrows = lib.media.arrows or (ownPath .. "Media\\SquareButtonTextures")
    lib.media.speaker = lib.media.speaker or (ownPath .. "Media\\LibConfigSpeaker")
    mediaResolved = true
end

-- One EAGER attempt at load, purely so the diagnostic fields are populated
-- even if the config window is never opened: `lib.mediaDebug` could
-- otherwise come back nil, indistinguishable from "the derivation was
-- never reached". A failure here
-- costs nothing: mediaResolved stays false, so the lazy path above still
-- retries on the first glyph drawn, from a deeper (more informative)
-- stack.
EnsureMediaPath()

local GLYPH_TEXCOORDS = {
    PLUS  = { 0.045, 0.475, 0.085, 0.925 },
    MINUS = { 0.545, 0.975, 0.085, 0.925 },
    UP    = { 0.453125, 0.640625, 0.015625, 0.203125 },
    DOWN  = { 0.453125, 0.640625, 0.203125, 0.015625 },
    LEFT  = { 0.234375, 0.421875, 0.015625, 0.203125 },
    RIGHT = { 0.421875, 0.234375, 0.015625, 0.203125 },
    SPEAKER = { 0, 1, 0, 1 },
}

-- Which registered sheet each glyph is cut from.
local GLYPH_SHEET = {
    PLUS = "plusMinus", MINUS = "plusMinus",
    UP = "arrows", DOWN = "arrows", LEFT = "arrows", RIGHT = "arrows",
    SPEAKER = "speaker",
}

-- What to draw when the consumer registered no artwork.
local GLYPH_TEXT = {
    PLUS = "+", MINUS = "-", UP = "^", DOWN = "v", LEFT = "<", RIGHT = ">",
    SPEAKER = ">",
}

--- media  table with any of: plusMinus, arrows, speaker (texture paths).
--- Call before opening the panel. Merges, so it can be called repeatedly.
function lib:SetMedia(media)
    if type(media) ~= "table" then return end
    lib.media = lib.media or {}
    if media.plusMinus then lib.media.plusMinus = media.plusMinus end
    if media.arrows then lib.media.arrows = media.arrows end
    if media.speaker then lib.media.speaker = media.speaker end
end

local function GlyphPath(glyphName)
    local sheet = GLYPH_SHEET[glyphName or ""]
    if not sheet then return nil end
    EnsureMediaPath()
    return lib.media and lib.media[sheet]
end

-- Replaces a button's text label with the artwork glyph, or restores the
-- text fallback if no artwork is registered for it. Safe to call on every
-- render -- the texture is created once and only re-pointed afterwards.
--
-- The icon is always drawn SQUARE and CENTERED, sized off the button's
-- SHORTER side: several of these buttons are deliberately non-square (the
-- sidebar's collapse toggle is 16x20, the scroll buttons are full-width
-- strips), and stretching a square sprite to fill those reads as a smear.
local GLYPH_INSET = 3
local function SetButtonGlyph(button, glyphName)
    if not button then return end

    local path = GlyphPath(glyphName)
    local coords = GLYPH_TEXCOORDS[glyphName or ""]

    if not path or not coords then
        if button.glyph then pcall(button.glyph.Hide, button.glyph) end
        if button.label then
            pcall(button.label.Show, button.label)
            pcall(button.label.SetText, button.label, GLYPH_TEXT[glyphName or ""] or "")
        end
        return
    end

    if button.label then
        pcall(button.label.SetText, button.label, "")
        pcall(button.label.Hide, button.label)
    end

    if not button.glyph then
        local ok, tex = pcall(button.CreateTexture, button, nil, "ARTWORK")
        if not ok or not tex then return end
        pcall(tex.SetPoint, tex, "CENTER", button, "CENTER", 0, 0)
        button.glyph = tex
    end

    local w = button:GetWidth() or 16
    local h = button:GetHeight() or 16
    local size = (w < h) and w or h
    size = size - 2 * GLYPH_INSET
    if size < 6 then size = 6 end
    pcall(button.glyph.SetWidth, button.glyph, size)
    pcall(button.glyph.SetHeight, button.glyph, size)

    pcall(button.glyph.SetTexture, button.glyph, path)
    pcall(button.glyph.SetTexCoord, button.glyph, coords[1], coords[2], coords[3], coords[4])
    pcall(button.glyph.Show, button.glyph)
end

--- The artwork the library draws for a glyph ("PLUS", "MINUS", "UP",
-- "DOWN", "LEFT", "RIGHT", "SPEAKER"), so a host addon can draw the same
-- markers on its own frames: returns the texture path and the four
-- SetTexCoord coordinates, or nil when no artwork is registered for it
-- (the library itself falls back to a text character then).
function lib:GetGlyph(glyphName)
    local path = GlyphPath(glyphName)
    local coords = GLYPH_TEXCOORDS[glyphName or ""]
    if not path or not coords then return nil end
    return path, coords[1], coords[2], coords[3], coords[4]
end

local function CreateRule(parent, options)
    options = options or {}
    local line = parent:CreateTexture(nil, "ARTWORK")
    line:SetTexture(THEME.plain)
    line:SetHeight(options.thickness or 1)
    SetRegionColor(line, options.color or THEME.accent)
    return line
end

-- ===========================================================================
-- Visibility helpers
--
-- This client does not propagate parent visibility to children
-- (rendering.parent_alpha_not_propagated), so every region is toggled by hand.
-- ===========================================================================
local function SetShown(region, show)
    if not region then return end
    if type(region.uuiSetShown) == "function" then
        region.uuiSetShown(show)
        return
    end
    if region.uuiParts then
        local i
        for i = 1, table.getn(region.uuiParts) do
            SetShown(region.uuiParts[i], show)
        end
        return
    end
    if show then region:Show() else region:Hide() end
    if region.label then
        if show then region.label:Show() else region.label:Hide() end
    end
end

local function SetListShown(list, show)
    if type(list) ~= "table" then return end
    local i
    for i = 1, table.getn(list) do
        SetShown(list[i], show)
    end
end

-- True inside an OnHide script when the frame was not closed itself but went
-- out of sight with an ancestor. The 1.12.1 client runs OnHide on every
-- visible descendant of a hidden frame (UIParent:Hide() from Alt+Z or an AFK
-- screen) while their own shown flag stays set, and showing the ancestor
-- again brings them back as they were. Such a hide must not tear down the
-- window's content, or it returns empty.
local function HiddenWithAncestor(frame)
    local ok, shown = pcall(frame.IsShown, frame)
    return ok and shown and shown ~= 0 and true or false
end

-- Wraps a region's existing OnEnter/OnLeave so the description tooltip stacks on
-- top of whatever hover behaviour the control already has.
local function AttachTooltip(region, text)
    if not region or not region.SetScript then return end
    if type(text) ~= "string" or text == "" then return end

    local oldEnter = region:GetScript("OnEnter")
    local oldLeave = region:GetScript("OnLeave")
    region:SetScript("OnEnter", function()
        if oldEnter then oldEnter() end
        local tt = GameTooltip
        if tt then
            pcall(tt.SetOwner, tt, region, "ANCHOR_RIGHT")
            pcall(tt.SetText, tt, text)
            pcall(tt.Show, tt)
        end
    end)
    region:SetScript("OnLeave", function()
        if oldLeave then oldLeave() end
        local tt = GameTooltip
        if tt then pcall(tt.Hide, tt) end
    end)
end

-- ===========================================================================
-- Widgets (each returns a control table with SetValue / SetPoint / uuiParts)
-- ===========================================================================
-- A disabled checkbox is drawn greyed OUT ON THE BOX ITSELF -- the checked
-- fill loses its colour and the border darkens -- while the option's NAME
-- keeps its normal text colour (RenderLeaf's toggle branch asks for that
-- explicitly). That split is what real ElvUI's config window looks like,
-- and it keeps the name readable: the box is the part that can't be
-- operated, not the label describing it.
local function CreateCheckbox(parent, options)
    options = options or {}
    local size = options.size or 16
    local control = { uuiParts = {} }
    local parts = control.uuiParts
    local disabled = options.disabled and true or false

    local function Apply()
        if control.value then
            SetBackgroundColor(control.box, disabled and THEME.accentDim or THEME.accent)
        else
            SetBackgroundColor(control.box, THEME.backdrop)
        end
    end

    local box = CreateButton(parent, {
        name = options.name,
        text = "",
        width = size,
        height = size,
        -- Both passed at CREATION time on purpose: CreateButton's own
        -- OnLeave reverts the border to whatever `border` was then, so a
        -- colour applied afterwards would be wiped by the first hover.
        -- Pinning hoverBorder to the same value stops a dead box from
        -- lighting up under the cursor. Safe because `disabled` never
        -- changes on a live control -- RenderLeaf rebuilds the whole page
        -- instead.
        border = disabled and THEME.borderDim or nil,
        hoverBorder = disabled and THEME.borderDim or nil,
        onClick = function()
            if control.disabled then return end
            control.value = not control.value
            Apply()
            if type(options.onChange) == "function" then
                options.onChange(control.value)
            end
        end,
    })
    control.box = box
    table.insert(parts, box)

    control.disabled = disabled

    control.SetValue = function(value)
        control.value = value and true or false
        Apply()
    end

    control.SetPoint = function(self, point, relative, relativePoint, x, y)
        box:ClearAllPoints()
        box:SetPoint(point, relative, relativePoint, x, y)
    end

    control.SetValue(options.value)
    return control
end

-- ===========================================================================
-- Text input
--
-- ADDED (MINOR 7): `type = "input"` was not handled by RenderLeaf at all --
-- any AceConfig option table using it (e.g. this project's own ElvUI addon
-- has several: a free-text keyword list, custom texture paths) silently
-- rendered NOTHING, no error, just an empty gap.
-- ===========================================================================
-- One line of GameFontHighlightSmall, used to size a `multiline` box.
local EDIT_LINE_H = 14

local function CreateEditBox(parent, options)
    options = options or {}
    local width = options.width or 200
    local height = options.height or ROW_HEIGHT

    -- AceConfig's own `multiline` field on type="input": true, or a number
    -- of visible lines. The box grows to that many lines and keeps real
    -- line breaks instead of flattening them.
    local multiline = false
    if options.multiline then
        multiline = true
        local lines = tonumber(options.multiline) or 4
        if lines < 2 then lines = 2 end
        if lines > 16 then lines = 16 end
        height = lines * EDIT_LINE_H + 8
    end

    local control = { uuiParts = {} }
    local parts = control.uuiParts
    control.height = height

    local box = CreateFrame("Frame", options.name and (options.name .. "Box") or nil, parent)
    box:SetWidth(width)
    box:SetHeight(height)
    CreateBackdrop(box, {})
    control.box = box
    table.insert(parts, box)

    -- A ScrollFrame used as a CLIPPING WINDOW, not as something to scroll.
    --
    -- A long value does not stay inside an EditBox on this client: the text
    -- wraps at the box's width and simply keeps drawing downwards, over
    -- every other widget on the page and far outside the box (a profile
    -- export string covered the entire options window). There is no
    -- SetClipsChildren here to switch on, but a ScrollFrame DOES clip its
    -- scroll child -- measured: the sprawling text stopped exactly at the
    -- options panel's own content ScrollFrame edges. So the text frame is
    -- made tall enough to hold anything and parked inside a window the
    -- size of the box.
    --
    -- Nothing scrolls it. The box shows the START of the value; the rest is
    -- present but off-window, which is all a copy-out field needs. Adding a
    -- wheel handler here would also fight the page's own scrolling, since
    -- the wheel goes to whichever ScrollFrame is under the cursor.
    --
    -- The text frame inside is sized to the WINDOW, not to the text. An
    -- earlier attempt made it 400 lines tall on the multiline branch, on
    -- the assumption that the value had to fit inside its own frame: the
    -- box then rendered EMPTY, because the text is laid out against the
    -- frame's own height and ended up far below the visible window. It
    -- never needed the room -- overflowing its frame is what this widget
    -- does anyway, and the ScrollFrame is what makes that harmless.
    local clip = CreateFrame("ScrollFrame", nil, box)
    clip:SetPoint("TOPLEFT", box, "TOPLEFT", 6, -4)
    clip:SetPoint("BOTTOMRIGHT", box, "BOTTOMRIGHT", -6, 4)
    control.clip = clip
    table.insert(parts, clip)

    local edit = CreateFrame("EditBox", options.name and (options.name .. "EditBox") or nil, clip)
    edit:SetWidth(math.max(1, width - 12))
    edit:SetHeight(math.max(1, height - 8))
    pcall(clip.SetScrollChild, clip, edit)
    -- Explicit on both branches: a single-line EditBox is supposed to
    -- scroll its own text sideways rather than wrap, and saying so costs
    -- nothing on a client that already behaves.
    pcall(edit.SetMultiLine, edit, multiline)
    pcall(edit.SetAutoFocus, edit, false)
    pcall(edit.SetJustifyH, edit, "LEFT")
    -- A multiline value has to start at the frame's top edge; a one-line
    -- box centres its text in the row the way every other control does.
    pcall(edit.SetJustifyV, edit, multiline and "TOP" or "MIDDLE")
    pcall(edit.SetFontObject, edit, GameFontHighlightSmall)
    SetTextColor(edit, THEME.text)
    if options.maxLetters then pcall(edit.SetMaxLetters, edit, options.maxLetters) end
    -- Without this, typing adds no characters at all (only
    -- paste works), and the last remaining character can't be
    -- deleted. This project's own real ElvUI/UA embedding has an
    -- ALREADY-documented finding that native EditBox is broken on UA
    -- (part of why Slider/ColorPickerFrame got hand-rolled replacements
    -- there too) -- but a freshly CreateFrame()'d EditBox not
    -- auto-registering for keyboard/mouse input the way a Blizzard-
    -- template-built one does is also a distinct, already-established
    -- gap on UA elsewhere (see this addon's own key-nudge frame, which
    -- needed an explicit EnableKeyboard(true) real vanilla doesn't
    -- require). Cheap, safe to try first before assuming this needs a
    -- full custom (non-native-EditBox) text-input widget the way
    -- Slider/ColorPicker did.
    pcall(edit.EnableKeyboard, edit, true)
    pcall(edit.EnableMouse, edit, true)
    control.edit = edit
    table.insert(parts, edit)

    -- Single-line boxes strip a literal newline the moment it appears
    -- (typed, or pasted), so a value carrying real line breaks can never
    -- turn a one-row box into a block of text. A `multiline` box is
    -- exactly the opposite -- its line breaks are the point -- so it keeps
    -- them. `suppressTextChanged` guards against SetText below
    -- re-triggering this same handler.
    if not multiline then
        local suppressTextChanged = false
        edit:SetScript("OnTextChanged", function()
            if suppressTextChanged then return end
            local text = edit:GetText() or ""
            if string.find(text, "\n") then
                local flattened = string.gsub(text, "\n%s*", " ")
                suppressTextChanged = true
                edit:SetText(flattened)
                pcall(edit.SetCursorPosition, edit, string.len(flattened))
                suppressTextChanged = false
            end
        end)
    end

    -- Enter commits and clears focus (which also fires OnEditFocusLost --
    -- harmless, it just re-sends the same already-committed text). Escape
    -- reverts to the last known-good value without committing. Clicking
    -- away (focus lost) also commits, matching the slider readout's own
    -- forgiving "don't require Enter" behavior above.
    -- Commits only a value that actually differs from the last one. Focus
    -- is lost every time the user clicks anywhere else, so without this a
    -- box that was merely clicked into would report a "change" and make
    -- the caller act on it -- with a page redraw hung off the callback,
    -- that redraw would land in the middle of the click that caused it and
    -- eat it, since the widget being clicked is rebuilt.
    local function Commit()
        local text = edit:GetText() or ""
        if text == control.value then return end
        control.value = text
        if type(options.onChange) == "function" then
            options.onChange(text)
        end
    end

    -- Not on a multiline box: there Enter is a line break the user asked
    -- for, so the value is committed when focus leaves instead.
    if not multiline then
        edit:SetScript("OnEnterPressed", function()
            Commit()
            pcall(edit.ClearFocus, edit)
        end)
    end
    edit:SetScript("OnEditFocusGained", function() focusedEditBox = edit end)
    edit:SetScript("OnEditFocusLost", function()
        if focusedEditBox == edit then focusedEditBox = nil end
        Commit()
    end)
    edit:SetScript("OnEscapePressed", function()
        edit:SetText(control.value or "")
        pcall(edit.ClearFocus, edit)
        if type(options.onEscape) == "function" then
            options.onEscape()
        end
    end)

    control.SetValue = function(value)
        control.value = value or ""
        edit:SetText(control.value)
    end

    control.SetPoint = function(self, point, relative, relativePoint, x, y)
        box:ClearAllPoints()
        box:SetPoint(point, relative, relativePoint, x, y)
    end

    control.SetValue(options.value)
    -- `text`: shown in place of the value while `value` stays the baseline
    -- a commit is compared against and Escape returns to -- a value the
    -- option's `validate` rejected is redrawn this way, so it stays
    -- editable without counting as accepted.
    if options.text then
        edit:SetText(options.text)
    end
    return control
end

local activeDropdown

local function CreateDropdown(parent, options)
    options = options or {}
    local items = options.items or {}
    local width = options.width or 220
    local height = options.height or 24
    local rowHeight = options.rowHeight or 22
    local control = { uuiParts = {}, rows = {} }

    local button = CreateButton(parent, {
        name = options.name,
        text = "",
        width = width,
        height = height,
    })
    control.button = button
    table.insert(control.uuiParts, button)

    if button.label then
        button.label:ClearAllPoints()
        button.label:SetPoint("LEFT", button, "LEFT", 8, BUTTON_LABEL_OFFSET_Y)
        pcall(button.label.SetWidth, button.label, width - 30)
        pcall(button.label.SetJustifyH, button.label, "LEFT")
    end

    local arrow = CreateLabel(button, {
        color = THEME.accent,
        inherits = "GameFontNormalSmall",
        width = 14,
        height = height - 4,
        justify = "CENTER",
    })
    if arrow then
        arrow:SetPoint("RIGHT", button, "RIGHT", -5, BUTTON_LABEL_OFFSET_Y)
        arrow:SetText("v")
    end
    control.arrow = arrow
    table.insert(control.uuiParts, arrow)

    -- Artwork arrow instead of the "v" character when the consumer
    -- registered a sheet (see SetMedia). Not routed through
    -- SetButtonGlyph: that one owns a button's whole label, and this
    -- button's label is the SELECTED VALUE -- only the little indicator
    -- at the right edge is being replaced here.
    local arrowPath = GlyphPath("DOWN")
    if arrow and arrowPath then
        arrow:SetText("")
        pcall(arrow.Hide, arrow)
        local okArrow, arrowTex = pcall(button.CreateTexture, button, nil, "ARTWORK")
        if okArrow and arrowTex then
            local coords = GLYPH_TEXCOORDS.DOWN
            pcall(arrowTex.SetTexture, arrowTex, arrowPath)
            pcall(arrowTex.SetTexCoord, arrowTex, coords[1], coords[2], coords[3], coords[4])
            pcall(arrowTex.SetWidth, arrowTex, 10)
            pcall(arrowTex.SetHeight, arrowTex, 10)
            pcall(arrowTex.SetPoint, arrowTex, "RIGHT", button, "RIGHT", -6, 0)
            control.arrowTexture = arrowTex
        end
    end

    local totalHeight = table.getn(items) * rowHeight + 2
    local menuViewHeight = totalHeight
    if menuViewHeight > 300 then menuViewHeight = 300 end

    -- Up/down navigation buttons for clients where the mouse wheel does not
    -- scroll (Unreal Azeroth); they only exist when the list overflows. The
    -- rows are laid out between the two buttons, so the visible row area is
    -- viewHeight, not menuViewHeight.
    local BUTTON_H = 16
    local hasScroll = (totalHeight > menuViewHeight)
    local rowsTop = 0
    local viewHeight = menuViewHeight
    if hasScroll then
        rowsTop = BUTTON_H
        viewHeight = menuViewHeight - 2 * BUTTON_H
    end
    local rowsBottom = rowsTop + viewHeight

    local menuOffset = 0
    local maxOffset = totalHeight - viewHeight
    if maxOffset < 0 then maxOffset = 0 end

    -- The dropdown menu is a ScrollFrame only so the mouse wheel fires on Unreal
    -- Azeroth (a plain Frame/Button's OnMouseWheel never fires there). The rows
    -- are NOT its scroll child (a tall scroll child does not render on Unreal
    -- Azeroth); they are children of the menu and positioned by hand. The menu
    -- is a child of the frame around the page (`options.menuParent`: the
    -- options window, or the host frame of an embedded view) so it renders
    -- above the other widgets.
    local menu = CreateFrame("ScrollFrame", options.name and (options.name .. "Menu") or nil,
        options.menuParent or panel or UIParent)
    menu:SetWidth(width)
    menu:SetHeight(menuViewHeight)
    CreateBackdrop(menu, { background = THEME.backdrop })
    menu:SetPoint("TOPLEFT", button, "BOTTOMLEFT", 0, -1)
    pcall(menu.SetFrameLevel, menu, 100)
    -- Kept on the screen, as AceGUI's dropdown pullout is: a menu that
    -- would run off the bottom edge is pushed up, over its button if need
    -- be. Off the screen, its end could not be reached (its "v" button
    -- would be off the screen too, and the wheel does not work on Unreal
    -- Azeroth).
    pcall(menu.SetClampedToScreen, menu, true)
    control.menu = menu

    -- Live media previews -- `options.previewType` ("font", "statusbar" or
    -- "sound") plus a `previewPath` on each item (the already-resolved LSM path)
    -- renders each row using the ACTUAL media it represents, matching real
    -- ElvUI's/AceGUI's own LSM30_Font/LSM30_Statusbar dialog controls
    -- (source/ElvUI-vanilla, AceGUI-3.0-SharedMediaWidgets) -- and,
    -- crucially, doubles as a live diagnostic: if
    -- every row renders identically regardless of which media it names,
    -- that itself proves the underlying SetFont/SetTexture call silently
    -- isn't applying on this client.
    local i
    for i = 1, table.getn(items) do
        local item = items[i]
        local row = CreateButton(menu, {
            name = options.name and (options.name .. "Item" .. i) or nil,
            text = item.text or tostring(item.value or ""),
            width = width - 2,
            height = rowHeight,
        })
        row.item = item

        if options.previewType == "statusbar" and item.previewPath then
            -- A small texture swatch behind the row's own label -- BACKGROUND
            -- layer so it never covers the (already-OVERLAY) label text drawn
            -- on top of it, matching the reference screenshot's own look
            -- (each entry's name overlaid directly on its own bar texture).
            local preview = row:CreateTexture(nil, "BACKGROUND")
            preview:SetPoint("TOPLEFT", row, "TOPLEFT", 3, -2)
            preview:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", -3, 2)
            pcall(preview.SetTexture, preview, item.previewPath)
            row.previewTexture = preview
        end

        -- A sound row gets a small play button at its right end, as
        -- AceGUI's LSM30_Sound and WeakAuras' sound dropdown rows have. It
        -- is a child button, so a click on it plays without picking the row.
        -- The path came from LSM:Fetch, which already hands out the form
        -- the running client plays.
        local labelWidth = width - 16
        if options.previewType == "sound" and item.previewPath then
            local playSize = rowHeight - 4
            local play = CreateButton(row, {
                width = playSize,
                height = playSize,
                onClick = function()
                    pcall(PlaySoundFile, row.item.previewPath, "Master")
                end,
            })
            play:SetPoint("RIGHT", row, "RIGHT", -2, 0)
            -- The speaker in the accent colour, filling the button but its
            -- 1px border, rather than SetButtonGlyph's inset size.
            SetButtonGlyph(play, "SPEAKER")
            if play.glyph then
                pcall(play.glyph.SetWidth, play.glyph, playSize - 2)
                pcall(play.glyph.SetHeight, play.glyph, playSize - 2)
                pcall(play.glyph.SetVertexColor, play.glyph,
                    THEME.accent[1], THEME.accent[2], THEME.accent[3], THEME.accent[4])
            end
            row.playButton = play
            labelWidth = labelWidth - playSize - 3
        end

        if row.label then
            row.label:ClearAllPoints()
            row.label:SetPoint("LEFT", row, "LEFT", 7, BUTTON_LABEL_OFFSET_Y)
            pcall(row.label.SetWidth, row.label, labelWidth)
            pcall(row.label.SetJustifyH, row.label, "LEFT")
            if options.previewType == "font" and item.previewPath then
                -- Renders the row's OWN name using the font it names --
                -- size/outline fixed rather than read from options, matching
                -- AceGUI's own LSM30_Font widget (a font-picker row preview
                -- is always shown at one consistent readable size,
                -- independent of whatever size the SETTING itself will
                -- apply elsewhere).
                pcall(row.label.SetFont, row.label, item.previewPath, 14, "")
            end
        end

        row:SetScript("OnClick", function()
            control.SetValue(row.item.value, true)
            control.SetOpen(false)
        end)
        table.insert(control.rows, row)
    end

    local function UpdateRows()
        local i
        for i = 1, table.getn(control.rows) do
            local row = control.rows[i]
            -- rowTop is measured DOWN from the menu top (positive = down); the
            -- SetPoint below negates it back to WoW's negative-Y convention.
            local rowTop = rowsTop + 1 + (i - 1) * rowHeight - menuOffset
            local rowBottom = rowTop + rowHeight
            -- A row's play button is shown and hidden with it: on Unreal
            -- Azeroth a parent's Hide() does not hide its children.
            if rowTop >= rowsBottom or rowBottom <= rowsTop then
                row:Hide()
                if row.playButton then row.playButton:Hide() end
            else
                row:ClearAllPoints()
                row:SetPoint("TOPLEFT", menu, "TOPLEFT", 1, -rowTop)
                row:Show()
                if row.playButton then row.playButton:Show() end
            end
        end
    end

    local function ScrollToSelected()
        local selIndex = nil
        local i
        for i = 1, table.getn(items) do
            if items[i].value == control.value then selIndex = i end
        end
        if not selIndex then
            menuOffset = 0
        else
            local selTop = (selIndex - 1) * rowHeight
            local selBottom = selTop + rowHeight
            if selTop < menuOffset then
                menuOffset = selTop
            elseif selBottom > menuOffset + viewHeight then
                menuOffset = selBottom - viewHeight
            end
            if menuOffset < 0 then menuOffset = 0 end
            if menuOffset > maxOffset then menuOffset = maxOffset end
        end
    end

    local function OnWheel(a1, a2)
        local delta = arg1
        if type(a1) == "number" then delta = a1 end
        if type(a2) == "number" then delta = a2 end
        if type(delta) ~= "number" then delta = 0 end
        menuOffset = menuOffset - delta * rowHeight * 3
        if menuOffset < 0 then menuOffset = 0 end
        if menuOffset > maxOffset then menuOffset = maxOffset end
        UpdateRows()
    end

    pcall(menu.EnableMouseWheel, menu, true)
    menu:SetScript("OnMouseWheel", OnWheel)

    local upBtn, downBtn
    if hasScroll then
        upBtn = CreateButton(menu, {
            text = "^",
            width = width - 2,
            height = BUTTON_H,
            onClick = function()
                menuOffset = menuOffset - rowHeight
                if menuOffset < 0 then menuOffset = 0 end
                UpdateRows()
            end,
        })
        upBtn:SetPoint("TOPLEFT", menu, "TOPLEFT", 1, 0)
        pcall(upBtn.SetFrameLevel, upBtn, 102)
        SetButtonGlyph(upBtn, "UP")
        upBtn:Hide()

        downBtn = CreateButton(menu, {
            text = "v",
            width = width - 2,
            height = BUTTON_H,
            onClick = function()
                menuOffset = menuOffset + rowHeight
                if menuOffset > maxOffset then menuOffset = maxOffset end
                UpdateRows()
            end,
        })
        downBtn:SetPoint("BOTTOMLEFT", menu, "BOTTOMLEFT", 1, 1)
        pcall(downBtn.SetFrameLevel, downBtn, 102)
        SetButtonGlyph(downBtn, "DOWN")
        downBtn:Hide()
    end

    -- Re-anchored at OPEN time. The BUTTON lives in `content`, the scroll
    -- child of `contentScroll`, while the MENU is parented outside it: a
    -- ScrollFrame clips its scroll child, so a menu parented into the content
    -- would be cut off for the dropdowns at the bottom of a page. (Parenting
    -- the menu into `content` makes it not render at all on Unreal Azeroth,
    -- measured.) So the anchor crosses the scroll boundary, and the two
    -- clients resolve that differently:
    --
    --  * Real 1.12.1: frames in the scroll child report and anchor at their
    --    SCROLLED, on-screen position (measured: the button's GetBottom
    --    matched the cursor on its edge at scroll offset 288). The plain
    --    anchor is flush; adding the scroll amount put the menu that far
    --    above the button.
    --  * Unreal Azeroth: they report and anchor at their UNSCROLLED position
    --    (measured: the button's GetBottom and the content's GetTop stayed
    --    the same at scroll offsets 48 and 192), so the scroll amount is added
    --    back. This relies on the content being DRAWN scrolled by exactly
    --    page's scroll offset, which on that client only holds because
    --    SetContentScroll translates the value first (see ScrollFrameValue).
    --    `options.getScrollOffset` reports the offset of the page this
    --    dropdown is on.
    --
    -- Positive Y moves a frame up. At scroll offset 0 both branches are the
    -- plain anchor.
    local function AnchorMenuToButton()
        local scrolled = 0
        if DetectUA and DetectUA() and options.getScrollOffset then
            scrolled = options.getScrollOffset() or 0
        end
        pcall(menu.ClearAllPoints, menu)
        pcall(menu.SetPoint, menu, "TOPLEFT", button, "BOTTOMLEFT", 0, -1 + scrolled)
    end

    local function SetPopupShown(shown)
        control.open = shown and true or false
        if shown then
            control.menu:Show()
            if upBtn then upBtn:Show() end
            if downBtn then downBtn:Show() end
            AnchorMenuToButton()
            ScrollToSelected()
            UpdateRows()
        else
            control.menu:Hide()
            if upBtn then upBtn:Hide() end
            if downBtn then downBtn:Hide() end
            local i
            for i = 1, table.getn(control.rows) do
                control.rows[i]:Hide()
                if control.rows[i].playButton then control.rows[i].playButton:Hide() end
            end
        end
    end

    local function ApplySelection()
        local selected = nil
        local i
        for i = 1, table.getn(items) do
            if items[i].value == control.value then selected = items[i] end
        end
        if button.label then
            button.label:SetText(selected and selected.text or "")
        end
        for i = 1, table.getn(control.rows) do
            local row = control.rows[i]
            if row.item.value == control.value then
                SetBackgroundColor(row, THEME.accentFill)
                SetBorderColor(row, THEME.accent)
            else
                SetBackgroundColor(row, THEME.backdrop)
                SetBorderColor(row, THEME.border)
            end
        end
    end

    control.SetOpen = function(open)
        open = open and true or false
        if open and activeDropdown and activeDropdown ~= control then
            activeDropdown.SetOpen(false)
        end
        if open then activeDropdown = control end
        SetPopupShown(open)
        if open then ApplySelection() end
    end

    control.SetValue = function(value, notify)
        local valid = false
        local i
        for i = 1, table.getn(items) do
            if items[i].value == value and not items[i].disabled then
                valid = true
                break
            end
        end
        if not valid then return false end

        control.value = value
        ApplySelection()
        -- NOT gated on the value having changed. `notify` is only ever true
        -- for a real row click, and re-picking the value already displayed
        -- is a deliberate act for an action-shaped select ("Copy From",
        -- "Delete a Profile"): the caller's own get() may not track the
        -- widget's value at all, so "same value" carries no information
        -- about whether the config has heard about it.
        if notify and type(options.onChange) == "function" then
            options.onChange(value)
        end
        return true
    end

    control.GetValue = function()
        return control.value
    end

    control.SetPoint = function(self, point, relative, relativePoint, x, y)
        button:ClearAllPoints()
        button:SetPoint(point, relative, relativePoint, x, y)
    end

    control.uuiSetShown = function(shown)
        if button then if shown then button:Show() else button:Hide() end end
        -- Only ONE of the two arrow representations is ever live (the text
        -- one is permanently hidden the moment an artwork sheet is
        -- registered), so re-showing must not resurrect the other.
        if control.arrowTexture then
            if shown then control.arrowTexture:Show() else control.arrowTexture:Hide() end
        elseif arrow then
            if shown then arrow:Show() else arrow:Hide() end
        end
        if not shown then control.SetOpen(false) end
    end

    button:SetScript("OnClick", function()
        control.SetOpen(not control.open)
    end)

    -- Construction never notifies, and never picks a value of its own: when
    -- `options.value` matches no item (nil -- nothing picked yet) the button
    -- label stays empty. Auto-picking here would call onChange, i.e. the
    -- consumer's own set(), merely because the page was rendered -- and for
    -- an action-shaped select that PERFORMS the action unasked, on whichever
    -- item happens to sort first.
    --
    -- What makes an empty start safe is that SetValue above no longer gates
    -- the notification on the value having changed: a real row click always
    -- reaches onChange, including a click that re-picks whatever the label
    -- already shows.
    control.SetValue(options.value, false)
    control.SetOpen(false)
    return control
end

-- ===========================================================================
-- Drag mechanics shared by every one-axis thumb in this library (the
-- `range` slider's thumb and the scrollbar's thumb).
--
-- Three findings feed into this, all paid for live on Unreal Azeroth.
-- Please read them before "simplifying" any of it.
--
--  1. A thumb must never be MOVED by StartMoving. The client's own free
--     move follows the cursor on BOTH axes, so the thumb drifts sideways
--     off its track and can be dragged past its own ends. The native
--     Slider does not move its thumb either -- it reads the cursor,
--     projects it onto its own axis and positions the thumb itself.
--     Constraint is a consequence of never writing the other axis, not a
--     widget feature we lack. So: read GetCursorPosition every tick,
--     clamp to the track, SetPoint. ("SetPoint during a drag breaks it"
--     only ever applied to fighting StartMoving, which no longer
--     happens here at all.)
--
--  2. A drag must not be STARTED from OnDragStart. RegisterForDrag only
--     fires it once the cursor has travelled more than 15 UI pixels
--     (documented: Frame.md#registerfordrag), and whether it fires here
--     at all has been in dispute across several sessions -- one round
--     "fixed" it by adding a throwaway SetMovable/StartMoving/
--     StopMovingOrSizing arm sequence, which is also the one thing that
--     can silently re-anchor the thumb. OnMouseDown is unconditional
--     (the press IS on the thumb, by definition), so that is what starts
--     a drag now. Nothing here registers for drag any more.
--
--  3. Knowing when a drag ENDED is the genuinely hard part. Dead ends,
--     recorded so nobody re-walks them:
--       a. Trust OnDragStop / the thumb's own OnMouseUp alone. Only
--          fires while the cursor is still over the thumb -- and a thumb
--          clamped to its track is exactly the thing the cursor wanders
--          off.
--       b. Poll IsMouseButtonDown("LeftButton") (UnrealUI's approach).
--          That function DOES NOT EXIST on Unreal Azeroth, and appears
--          nowhere in real 1.12.1's FrameXML either.
--       c. Show a full-screen mouse-enabled catcher for the duration of
--          the drag. Its OnMouseUp does fire -- but only for a press
--          that STARTED on it. Shown mid-hold it never saw the press, so
--          the drag only ended on the NEXT click.
--     (c) failed for a fixable reason: wrong FRAME, not wrong idea. So
--     the thumb ITSELF becomes the full-screen catcher for the duration
--     of the drag: SetHitRectInsets with large NEGATIVE values expands a
--     frame's hit rectangle without touching its size, its anchors or
--     how it draws (documented on UA: Frame.md#sethitrectinsets). The
--     cursor can then never leave the thumb, so the thumb's own
--     OnMouseUp fires wherever the button is released -- and the press
--     did start on it.
--     GetButtonState() == "PUSHED" (what vanilla's own FrameXML polls,
--     e.g. MessageFrameScrollButton_OnUpdate) is kept as a second
--     opinion, but is only ARMED once a PUSHED reading has actually been
--     seen during this drag. If this client reports something else for a
--     held button, the poll then never fires and we simply fall back to
--     OnMouseUp -- instead of killing the drag on its very first tick,
--     which is what "the thumb cannot be grabbed at all" looked like.
--     Two live findings that this arming preserves, so nobody re-derives
--     them: only a definite "PUSHED" may count as
--     held -- an earlier version treated anything that was not a definite
--     "NORMAL" as still held, and the drag then never ended at all,
--     because this client reports "UNKNOWN" the moment the mouse is
--     released (its own docs list DISABLED/PUSHED/NORMAL/UNKNOWN and note
--     that a plain hover-with-no-press already returns UNKNOWN, so its
--     state machine is not the vanilla one). Flipping that to "PUSHED"
--     is correct but not sufficient on its own -- hence the arming.
--     A dead-man timer is the last line of defence: an expanded hit rect
--     that never got restored would swallow every click in the UI, which
--     is far worse than a drag that ends late.
local DRAG_CAPTURE_INSET = -4000
local DRAG_MAX_SECONDS = 60

-- ...and ALL of the above is a UA workaround that must NOT run anywhere
-- else. On a real Blizzard client RegisterForDrag with OnDragStart/
-- OnDragStop works exactly as intended, and the expanded hit rectangle
-- actively BREAKS the widget there. Live-confirmed on real 1.12.1, in
-- LibDBIcon-1.0, whose minimap buttons carried this same
-- mechanism: after one drag the button behaved as though the cursor were
-- over it everywhere on screen -- its own tooltip stopped re-appearing on
-- hover, the OTHER button's OnLeave popped THIS one's tooltip up, and
-- further drags grabbed the two buttons alternately. All of that AFTER
-- the restore path had demonstrably run. Whether resetting the insets
-- fails to undo the expansion there, or the cached mouse focus is simply
-- never re-evaluated because the cursor never "left" the screen-sized
-- frame, was not measured -- and does not need to be, because the
-- workaround has no reason to run on that client at all.
--
-- Detecting UA: ported from the user's own `Bagzen.IsUA`. Deliberately
-- NOT `_VERSION == "Lua 5.1"`, which this library uses elsewhere for the
-- SetGradientAlpha quirk: that probe is only valid while the code ships
-- to exactly two clients (real 1.12.1 = Lua 5.0.3, UA = 5.1). 3.3.5 is
-- Lua 5.1 as well and would wrongly take the UA path. `GetUECvar` is the
-- Unreal engine's own cvar accessor and exists nowhere else; the 5875
-- interface number is the second half of the same upstream check.
DetectUA = function() -- forward-declared local, assigned here
    if GetUECvar then return true end
    if type(GetBuildInfo) == "function" then
        local _, _, _, tocversion = GetBuildInfo()
        if tocversion == 5875 then return true end
    end
    return false
end

local USE_DRAG_CAPTURE = DetectUA()

-- Cursor position in the same coordinate space as GetLeft()/GetTop() --
-- screen pixels divided by the frame's own effective scale, the same
-- recipe the colour picker's CursorFraction uses further down.
local function CursorPoint(frame)
    if type(GetCursorPosition) ~= "function" then return nil end
    local ok, cx, cy = pcall(GetCursorPosition)
    if not ok or not tonumber(cx) or not tonumber(cy) then return nil end
    local scaleOk, scale = pcall(frame.GetEffectiveScale, frame)
    if not scaleOk or not tonumber(scale) or scale <= 0 then return nil end
    return cx / scale, cy / scale
end

-- true / false / nil, where nil means "this client would not tell us".
local function ButtonStillHeld(button)
    if not button or not button.GetButtonState then return nil end
    local ok, state = pcall(button.GetButtonState, button)
    if not ok or type(state) ~= "string" then return nil end
    return state == "PUSHED"
end

--- Wires OnMouseDown/OnMouseUp on `thumb` and an OnUpdate on `ticker`
--- into one drag. `handlers.onStart` runs once at press (capture the
--- grab offset there), `handlers.onUpdate` every tick while held (do the
--- cursor math and the SetPoint there), `handlers.onStop` once at
--- release (snap/commit there).
local function AttachThumbDrag(thumb, ticker, handlers)
    local dragging, armed, startedAt, restoreLevel = false, false, nil, nil

    local function Stop()
        if not dragging then return end
        dragging = false
        armed = false
        if USE_DRAG_CAPTURE then
            pcall(thumb.SetHitRectInsets, thumb, 0, 0, 0, 0)
        end
        if restoreLevel then
            pcall(thumb.SetFrameLevel, thumb, restoreLevel)
            restoreLevel = nil
        end
        if handlers.onStop then handlers.onStop() end
    end

    local function Start()
        if dragging then return end
        dragging = true
        armed = false
        startedAt = (type(GetTime) == "function" and GetTime()) or nil
        if USE_DRAG_CAPTURE then
            pcall(thumb.SetHitRectInsets, thumb,
                DRAG_CAPTURE_INSET, DRAG_CAPTURE_INSET, DRAG_CAPTURE_INSET, DRAG_CAPTURE_INSET)
            -- An expanded hit rectangle only wins the cursor if nothing
            -- sits ABOVE the thumb where the button happens to be
            -- released. Option widgets are created per page render, i.e.
            -- later than this thumb, and at equal frame levels the later
            -- frame wins -- so lift the thumb clear of its own siblings
            -- for the duration, and put it back afterwards. Frame LEVEL,
            -- not strata: everything that can realistically be under the
            -- cursor here is inside the same panel, hence the same
            -- strata, and a strata change has a much wider blast radius
            -- (it would also reorder us against other addons).
            local ok, level = pcall(thumb.GetFrameLevel, thumb)
            if ok and tonumber(level) then
                restoreLevel = level
                pcall(thumb.SetFrameLevel, thumb, level + 50)
            end
        end
        if handlers.onStart then handlers.onStart() end
    end

    if USE_DRAG_CAPTURE then
        thumb:SetScript("OnMouseDown", Start)
    else
        -- Real-client path: the client delivers both ends of the drag by
        -- itself, so use its own machinery and none of the compensation
        -- above. The cost is the client's ~15px travel threshold before
        -- OnDragStart -- a thumb has nothing else to do with a click, so
        -- that only makes the very first pixels of a drag lag slightly;
        -- it is not worth a second, hand-rolled threshold here.
        pcall(thumb.RegisterForDrag, thumb, "LeftButton")
        thumb:SetScript("OnDragStart", Start)
        thumb:SetScript("OnDragStop", Stop)
    end
    -- Second chance in both worlds: on UA the expanded hit rectangle is
    -- what makes this reachable, on a real client the release simply
    -- often does land on the thumb. Stop() is idempotent.
    thumb:SetScript("OnMouseUp", Stop)
    -- Hidden mid-drag (page switch, panel close) must not leave a drag --
    -- or, on UA, a screen-wide hit rectangle -- behind.
    thumb:SetScript("OnHide", Stop)

    ticker:SetScript("OnUpdate", function()
        if not dragging then return end

        if handlers.onUpdate then handlers.onUpdate() end

        -- Only meaningful while the hit rectangle keeps the cursor on the
        -- thumb. Without it the button un-pushes the moment the cursor
        -- moves off, and this would end every drag on its first tick.
        if USE_DRAG_CAPTURE then
            local held = ButtonStillHeld(thumb)
            if held == true then
                armed = true
            elseif held == false and armed then
                Stop()
                return
            end
        end

        if startedAt and type(GetTime) == "function" then
            local now = GetTime()
            if tonumber(now) and now - startedAt > DRAG_MAX_SECONDS then
                Stop()
            end
        end
    end)

    return Stop
end

-- AceConfig's soft range, as AceConfigDialog applies it: the track runs from
-- `softMin` to `softMax` (each defaulting to `min` / `max`) and a drag moves
-- in `bigStep` steps (defaulting to `step`), while a typed value may go
-- anywhere within `min`..`max`, rounded to `step`. A missing `min` / `max` is
-- unbounded when its soft counterpart is given, and 0 / 100 otherwise. The
-- thumb rests at the track's end for a value outside the soft range.
-- `isPercent`, as AceGUI's Slider shows it: the stored value stays as it is
-- (0..1 for 0..100%), the readout and the track's end labels show it times
-- 100 with a "%" (the readout to one decimal), and a typed value is read as
-- percent, with or without the "%".
local function CreateSlider(parent, options)
    options = options or {}
    local width = options.width or 200
    local min = tonumber(options.min)
    local max = tonumber(options.max)
    local softMin = tonumber(options.softMin)
    local softMax = tonumber(options.softMax)
    if not min and not softMin then min = 0 end
    if not max and not softMax then max = 100 end
    local trackMin = softMin or min
    local trackMax = softMax or max
    local step = tonumber(options.step) or 1
    if step <= 0 then step = 1 end
    local bigStep = tonumber(options.bigStep) or step
    if bigStep <= 0 then bigStep = step end
    local control = { min = trackMin, max = trackMax, step = step, uuiParts = {} }
    local parts = control.uuiParts
    local isPercent = options.isPercent and true or false

    -- The text a value is shown as, and the value a typed text stands for
    -- (nil when it is not a number).
    local function FormatValue(value)
        if isPercent then
            return tostring(math.floor(value * 1000 + 0.5) / 10) .. "%"
        end
        return tostring(value)
    end
    local function ParseValue(text)
        if isPercent then
            local number = tonumber((string.gsub(text or "", "[%%%s]", "")))
            return number and number / 100
        end
        return tonumber(text)
    end
    local function FormatBound(value)
        if isPercent then return tostring(value * 100) .. "%" end
        return tostring(value)
    end

    local track = CreateFrame("Frame", options.name and (options.name .. "Track") or nil, parent)
    track:SetWidth(width)
    track:SetHeight(8)
    CreateBackdrop(track, {})
    control.track = track
    table.insert(parts, track)

    -- A value the option accepts: rounded to `step` from `min` (from the
    -- track's start when `min` is unbounded), within `min`..`max`.
    local function Clamp(raw)
        raw = tonumber(raw)
        if not raw then return min or trackMin end
        local base = min or trackMin
        raw = math.floor((raw - base) / step + 0.5) * step + base
        if min and raw < min then raw = min end
        if max and raw > max then raw = max end
        return raw
    end

    -- The value at a point of the track: rounded to `bigStep` from the
    -- track's start, within the soft range, then made acceptable.
    local function DragValue(raw)
        raw = math.floor((raw - trackMin) / bigStep + 0.5) * bigStep + trackMin
        if raw < trackMin then raw = trackMin end
        if raw > trackMax then raw = trackMax end
        return Clamp(raw)
    end

    local THUMB_WIDTH, THUMB_HEIGHT = 12, 14
    local thumb = CreateFrame("Button", options.name and (options.name .. "Thumb") or nil, track)
    thumb:SetWidth(THUMB_WIDTH)
    thumb:SetHeight(THUMB_HEIGHT)
    pcall(thumb.EnableMouse, thumb, true)
    -- Drag registration is AttachThumbDrag's business, not this one's: on
    -- UA the drag starts from OnMouseDown and the thumb is deliberately
    -- NOT registered (registering would only add the client's own 15-pixel
    -- dead zone before anything happens), on a real client it registers
    -- and uses OnDragStart/OnDragStop. Don't register it here.
    CreateBackdrop(thumb, { background = THEME.sliderThumb, border = THEME.border })
    control.thumb = thumb
    table.insert(parts, thumb)

    thumb:SetScript("OnEnter", function() SetBorderColor(thumb, THEME.accent) end)
    thumb:SetScript("OnLeave", function() SetBorderColor(thumb, THEME.border) end)

    local function PlaceThumb(value)
        local usable = width - THUMB_WIDTH
        local offset = 0
        if trackMax > trackMin and usable > 0 then
            local onTrack = Clamp(value)
            if onTrack < trackMin then onTrack = trackMin end
            if onTrack > trackMax then onTrack = trackMax end
            offset = (onTrack - trackMin) / (trackMax - trackMin) * usable
        end
        thumb:ClearAllPoints()
        thumb:SetPoint("LEFT", track, "LEFT", offset, 0)
    end

    -- The height has to hold a whole line of the font: on the 1.12.1 client
    -- a FontString too short for its line draws "..." instead of the text,
    -- however wide it is.
    local minLabel = CreateLabel(parent, {
        color = THEME.textDim,
        inherits = "GameFontNormalSmall",
        width = width / 2,
        height = 16,
    })
    if minLabel then
        minLabel:SetPoint("TOPLEFT", track, "BOTTOMLEFT", 0, -3)
        minLabel:SetText(FormatBound(trackMin))
    end
    table.insert(parts, minLabel)

    local maxLabel = CreateLabel(parent, {
        color = THEME.textDim,
        inherits = "GameFontNormalSmall",
        width = width / 2,
        height = 16,
        justify = "RIGHT",
    })
    if maxLabel then
        maxLabel:SetPoint("TOPRIGHT", track, "BOTTOMRIGHT", 0, -3)
        maxLabel:SetText(FormatBound(trackMax))
    end
    table.insert(parts, maxLabel)

    local boxWidth = options.boxWidth or 74
    local BOX_HEIGHT = 16
    local BOX_GAP = 4
    -- Exposed so RenderLeaf can offset the whole slider assembly down by
    -- this much instead of hardcoding a duplicate magic number -- this
    -- box floats ABOVE `track` (see the SetPoint below), so whatever
    -- anchors `track`'s own TOPLEFT needs to leave this much room above
    -- it, or the box pokes into whatever renders above the slider.
    control.topOffset = BOX_HEIGHT + BOX_GAP
    local box = CreateFrame("Frame", options.name and (options.name .. "Value") or nil, parent)
    box:SetWidth(boxWidth)
    box:SetHeight(BOX_HEIGHT)
    CreateBackdrop(box, {})
    box:SetPoint("BOTTOM", track, "TOP", 0, BOX_GAP)
    control.box = box
    table.insert(parts, box)

    -- Editable readout -- type an exact value instead of only dragging the
    -- thumb, matching real AceGUI's own Slider widget (which has always
    -- had this; this library's own version used to be a plain,
    -- non-interactive label). Script wiring (Enter/Escape/focus-lost)
    -- is added further down, once `Publish`/`Clamp` exist.
    local readout = CreateFrame("EditBox", options.name and (options.name .. "EditBox") or nil, box)
    readout:SetPoint("TOPLEFT", box, "TOPLEFT", 3, -1)
    readout:SetPoint("BOTTOMRIGHT", box, "BOTTOMRIGHT", -3, 1)
    pcall(readout.SetAutoFocus, readout, false)
    pcall(readout.SetJustifyH, readout, "CENTER")
    pcall(readout.SetFontObject, readout, GameFontHighlightSmall)
    SetTextColor(readout, THEME.text)
    control.readout = readout
    table.insert(parts, readout)

    local function UpdateReadout(raw)
        local clamped = Clamp(raw)
        control.current = clamped
        if readout then readout:SetText(FormatValue(clamped)) end
        return clamped
    end

    local function Publish(raw, silent)
        local clamped = UpdateReadout(raw)
        PlaceThumb(clamped)
        if not silent and type(options.onChange) == "function" then
            options.onChange(clamped)
        end
        return clamped
    end

    -- Fired once the user has FINISHED choosing a value -- the drag is
    -- released, or a typed value is entered -- as opposed to onChange,
    -- which fires for every stepped value passed through while dragging.
    -- AceConfigDialog draws the same line (it refreshes its window on a
    -- range option's OnMouseUp, never on OnValueChanged), and for the same
    -- reason: anything heavy hung off the live callback runs hundreds of
    -- times per drag.
    local function Commit()
        if type(options.onCommit) == "function" then
            options.onCommit(control.current)
        end
    end

    -- Guards against firing onChange twice for one Enter press: OnEnterPressed
    -- clears focus, which also fires OnEditFocusLost -- by the second call the
    -- box already shows the clamped value, so it's a no-op resync, not a
    -- second Publish.
    local function CommitTypedValue()
        local raw = ParseValue(readout:GetText())
        if not raw then
            UpdateReadout(control.current or trackMin)
            return
        end
        local clamped = Clamp(raw)
        if clamped == control.current then
            UpdateReadout(clamped)
            return
        end
        Publish(clamped)
        Commit()
    end

    readout:SetScript("OnEnterPressed", function()
        CommitTypedValue()
        pcall(readout.ClearFocus, readout)
    end)
    readout:SetScript("OnEditFocusGained", function() focusedEditBox = readout end)
    readout:SetScript("OnEditFocusLost", function()
        if focusedEditBox == readout then focusedEditBox = nil end
        CommitTypedValue()
    end)
    readout:SetScript("OnEscapePressed", function()
        UpdateReadout(control.current or trackMin)
        pcall(readout.ClearFocus, readout)
    end)

    -- Live tracking while dragging. The thumb is positioned BY US, from the
    -- cursor, clamped to the track -- see AttachThumbDrag's own comment
    -- above for why it is no longer handed to StartMoving. The practical
    -- difference: only the X coordinate is ever written, so the thumb can
    -- no longer be dragged up and down off its own track, which range
    -- sliders were previously still able to do.
    -- onChange fires for each newly-reached STEPPED value (Ace3-style live
    -- execution) while the thumb itself follows the cursor smoothly; the
    -- release snaps it onto the stepped position.
    local lastLiveValue
    local grabOffset = 0

    local function UsableWidth()
        local trackWidth = FrameWidth(track) or width
        return trackWidth - THUMB_WIDTH
    end

    local liveTicker = CreateFrame("Frame", nil, parent)
    -- One of the slider's parts, so it is hidden with the rest of it when the
    -- page is cleared: it is a child of the page's content frame, which
    -- stays shown, and a frame left shown keeps its OnUpdate running long
    -- after its slider is gone.
    table.insert(parts, liveTicker)

    AttachThumbDrag(thumb, liveTicker, {
        onStart = function()
            lastLiveValue = control.current
            local cx = CursorPoint(track)
            local leftOk, thumbLeft = pcall(thumb.GetLeft, thumb)
            if cx and leftOk and tonumber(thumbLeft) then
                -- Keeps the exact point that was clicked under the cursor,
                -- instead of snapping the thumb's left edge to it.
                grabOffset = thumbLeft - cx
            else
                grabOffset = 0
            end
        end,

        onUpdate = function()
            local cx = CursorPoint(track)
            local trackOk, trackLeft = pcall(track.GetLeft, track)
            if not (cx and trackOk and tonumber(trackLeft)) then return end
            local usable = UsableWidth()
            if usable <= 0 then return end

            local offset = cx + grabOffset - trackLeft
            if offset < 0 then offset = 0 end
            if offset > usable then offset = usable end

            -- X only. Never write the vertical anchor: that is the whole
            -- axis constraint.
            thumb:ClearAllPoints()
            thumb:SetPoint("LEFT", track, "LEFT", offset, 0)

            if trackMax > trackMin then
                local clamped = DragValue(trackMin + offset / usable * (trackMax - trackMin))
                if clamped ~= lastLiveValue then
                    lastLiveValue = clamped
                    UpdateReadout(clamped)
                    if type(options.onChange) == "function" then
                        options.onChange(clamped)
                    end
                end
            end
        end,

        onStop = function()
            -- The thumb tracked the cursor smoothly; put it back on the
            -- exact stepped position of whatever value was committed.
            PlaceThumb(control.current or trackMin)
            Commit()
        end,
    })

    control.SetValue = function(raw)
        Publish(raw, true)
    end

    control.SetPoint = function(self, point, relative, relativePoint, x, y)
        track:ClearAllPoints()
        track:SetPoint(point, relative, relativePoint, x, y)
    end

    control.SetValue(options.value or trackMin)
    return control
end

-- ===========================================================================
-- Scrollbar (MINOR 11)
--
-- A real ElvUI-looking vertical scrollbar -- a thin dark track between two
-- small square arrow buttons, with a draggable thumb sized to how much of
-- the content is visible -- replacing the pair of loose "^"/"v" buttons
-- that used to sit in the footer.
--
-- Built from this library's own primitives rather than the native Slider
-- the real FrameXML scrollbar templates use: the native Slider widget is
-- broken on Unreal Azeroth (which is why `range` options are a drag-thumb
-- Button here too). The DRAG mechanics are the shared ones -- see
-- AttachThumbDrag, well above, for the whole story.
--
-- The scrollbar drives an OFFSET IN PIXELS (0 .. maxOffset) and reports it
-- through options.onScroll -- it does not own the scrolling itself, so the
-- same widget works both for a real ScrollFrame and for a hand-positioned
-- list (see the dropdown menu, whose rows are placed by hand).
local SCROLLBAR_WIDTH = 16
local SCROLLBAR_BUTTON = 16
local SCROLLBAR_MIN_THUMB = 20

local function BuildScrollBar(parent, options)
    options = options or {}
    local control = { maxOffset = 0, value = 0, visibleRatio = 1 }
    local step = options.step or ROW_HEIGHT

    local bar = CreateFrame("Frame", options.name, parent)
    bar:SetWidth(SCROLLBAR_WIDTH)
    control.frame = bar

    local upBtn = CreateButton(bar, {
        name = options.name and (options.name .. "Up") or nil,
        width = SCROLLBAR_WIDTH,
        height = SCROLLBAR_BUTTON,
    })
    upBtn:SetPoint("TOPLEFT", bar, "TOPLEFT", 0, 0)
    SetButtonGlyph(upBtn, "UP")
    control.upBtn = upBtn

    local downBtn = CreateButton(bar, {
        name = options.name and (options.name .. "Down") or nil,
        width = SCROLLBAR_WIDTH,
        height = SCROLLBAR_BUTTON,
    })
    downBtn:SetPoint("BOTTOMLEFT", bar, "BOTTOMLEFT", 0, 0)
    SetButtonGlyph(downBtn, "DOWN")
    control.downBtn = downBtn

    -- Track: the dark recessed channel, drawn behind the thumb.
    local track = CreateFrame("Frame", nil, bar)
    track:SetPoint("TOPLEFT", upBtn, "BOTTOMLEFT", 0, -2)
    track:SetPoint("BOTTOMRIGHT", downBtn, "TOPRIGHT", 0, 2)
    CreateBackdrop(track, { background = THEME.backdropFade or THEME.backdrop })
    control.track = track

    -- Thumb: a plain Button dragged by hand -- same shared mechanics as
    -- CreateSlider's own thumb (see AttachThumbDrag). NOT a native Slider:
    -- that was tried here as a client-owns-the-drag shortcut and reverted
    -- -- it was never actually confirmed live (the comment that used to
    -- justify it only cited the user testing an UNRELATED stock FrameXML
    -- scrollbar), and every other drag-thumb in this library avoids the
    -- native Slider for the same documented reason (broken on Unreal
    -- Azeroth) -- singling this one out on an unverified exception wasn't
    -- worth it.
    local thumb = CreateFrame("Button", options.name and (options.name .. "Thumb") or nil, track)
    thumb:SetWidth(SCROLLBAR_WIDTH - 4)
    thumb:SetHeight(SCROLLBAR_MIN_THUMB)
    pcall(thumb.EnableMouse, thumb, true)
    -- Drag registration is AttachThumbDrag's business -- see the slider's
    -- own thumb.
    CreateBackdrop(thumb, { background = THEME.sliderThumb, border = THEME.border })
    control.thumb = thumb

    thumb:SetScript("OnEnter", function() SetBorderColor(thumb, THEME.accent) end)
    thumb:SetScript("OnLeave", function() SetBorderColor(thumb, THEME.border) end)

    -- Cursor Y in the same coordinate space as GetTop().
    local function CursorY()
        local _, cy = CursorPoint(bar)
        return cy
    end

    -- While the thumb is being dragged it OWNS its own position -- see
    -- PlaceThumb. Nothing else may move it until the button is released.
    local isDragging = false

    -- Places the thumb for a given scroll value. Called directly via
    -- SetPoint, never via StartMoving -- so calling this mid-drag would be
    -- harmless as far as the client is concerned (the "SetPoint during a
    -- drag breaks it" finding only ever applied to fighting StartMoving,
    -- which this thumb never calls at all). It is refused anyway, because
    -- of a feedback loop that is easy to walk into and confusing to
    -- diagnose: a consumer's `onScroll` may re-enter this widget through
    -- SetValue -- the sidebar's does, since RenderSidebar QUANTISES the
    -- offset to whole rows and pushes it straight back -- so every drag
    -- tick would yank the thumb onto the nearest row boundary while the
    -- cursor held it somewhere else. That reads as "the bar's positioning
    -- is broken", not as a feedback loop.
    local function PlaceThumb(value)
        if isDragging then return end
        local trackHeight = FrameHeight(track) or 0
        local thumbHeightOk, thumbHeight = pcall(thumb.GetHeight, thumb)
        thumbHeight = (thumbHeightOk and tonumber(thumbHeight)) or SCROLLBAR_MIN_THUMB
        local usable = trackHeight - thumbHeight
        local offset = 0
        if control.maxOffset > 0 and usable > 0 then
            offset = (value / control.maxOffset) * usable
            if offset < 0 then offset = 0 end
            if offset > usable then offset = usable end
        end
        thumb:ClearAllPoints()
        thumb:SetPoint("TOP", track, "TOP", 0, -offset)
    end

    control.SetValue = function(value, notify)
        value = tonumber(value) or 0
        if value < 0 then value = 0 end
        if value > control.maxOffset then value = control.maxOffset end
        control.value = value
        PlaceThumb(value)
        if notify and type(options.onScroll) == "function" then
            options.onScroll(value)
        end
    end

    control.GetValue = function()
        return control.value
    end

    --- maxOffset     how far the content can scroll, in pixels
    --- visibleRatio  visible height / total content height (0..1); sizes
    ---               the thumb the way every real scrollbar does, so its
    ---               length tells you how much you are seeing.
    control.SetRange = function(maxOffset, visibleRatio)
        control.maxOffset = tonumber(maxOffset) or 0
        if control.maxOffset < 0 then control.maxOffset = 0 end

        visibleRatio = tonumber(visibleRatio) or 1
        if visibleRatio < 0 then visibleRatio = 0 end
        if visibleRatio > 1 then visibleRatio = 1 end
        control.visibleRatio = visibleRatio

        local trackHeight = FrameHeight(track) or 0
        local thumbHeight = trackHeight * visibleRatio
        if thumbHeight < SCROLLBAR_MIN_THUMB then thumbHeight = SCROLLBAR_MIN_THUMB end
        if thumbHeight > trackHeight and trackHeight > 0 then thumbHeight = trackHeight end
        pcall(thumb.SetHeight, thumb, thumbHeight)

        if control.value > control.maxOffset then
            control.value = control.maxOffset
        end
        PlaceThumb(control.value)
    end

    -- Dragging: the client does NOT own the movement. Cursor position is
    -- read every tick, clamped to the track's own axis, and the thumb is
    -- SetPoint'd straight to it -- a grab offset captured at press time
    -- keeps the point that was clicked under the cursor instead of
    -- snapping the thumb's TOP edge there. Only the Y coordinate is ever
    -- written, so the thumb cannot drift sideways off its track.
    -- See AttachThumbDrag for how the press and the release are detected.
    local grabOffset = 0
    local lastLiveValue

    -- Parented to `parent`, NOT to `bar`: `control.SetShown` hides `bar`
    -- whenever the page fits, and a hidden ticker is a ticker whose
    -- OnUpdate never runs again -- which would look exactly like "the
    -- thumb cannot be dragged".
    local ticker = CreateFrame("Frame", nil, parent)

    AttachThumbDrag(thumb, ticker, {
        onStart = function()
            isDragging = true
            lastLiveValue = control.value
            local cy = CursorY()
            local topOk, thumbTop = pcall(thumb.GetTop, thumb)
            if cy and topOk and tonumber(thumbTop) then
                grabOffset = thumbTop - cy
            else
                grabOffset = 0
            end
        end,

        onUpdate = function()
            local cy = CursorY()
            local trackTopOk, trackTop = pcall(track.GetTop, track)
            local trackHeight = FrameHeight(track)
            if not (cy and trackTopOk and tonumber(trackTop) and trackHeight) then
                return
            end

            local thumbHeightOk, thumbHeight = pcall(thumb.GetHeight, thumb)
            thumbHeight = (thumbHeightOk and tonumber(thumbHeight)) or SCROLLBAR_MIN_THUMB
            local usable = trackHeight - thumbHeight
            if usable <= 0 then return end

            local offset = trackTop - (cy + grabOffset)
            if offset < 0 then offset = 0 end
            if offset > usable then offset = usable end

            -- Y only -- the axis constraint.
            thumb:ClearAllPoints()
            thumb:SetPoint("TOP", track, "TOP", 0, -offset)

            local value = (offset / usable) * control.maxOffset
            control.value = value
            if value ~= lastLiveValue then
                lastLiveValue = value
                if type(options.onScroll) == "function" then
                    options.onScroll(value)
                end
            end
        end,

        onStop = function()
            isDragging = false
            -- The consumer may have quantised the offset behind our back
            -- (the sidebar scrolls in whole rows); settle the thumb on
            -- whatever it actually ended up with.
            PlaceThumb(control.value)
        end,
    })

    -- The arrow buttons nudge by one step -- same shape as
    -- UIPanelScrollBarTemplate's own up/down buttons calling
    -- parent:SetValue().
    upBtn:SetScript("OnClick", function()
        control.SetValue(control.value - step, true)
    end)
    downBtn:SetScript("OnClick", function()
        control.SetValue(control.value + step, true)
    end)

    control.SetShown = function(shown)
        if shown then bar:Show() else bar:Hide() end
        -- Children do not reliably follow a parent's Show/Hide on Unreal
        -- Azeroth, so every piece is toggled explicitly.
        local pieces = { upBtn, downBtn, track, thumb }
        local i
        for i = 1, table.getn(pieces) do
            if shown then pieces[i]:Show() else pieces[i]:Hide() end
        end
    end

    return control
end

-- A scrollbar lives as long as its view or host frame, so lib:SetTheme
-- repaints it (see "Theme tracking").
local function CreateScrollBar(parent, options)
    themeTracking = themeTracking + 1
    local control = BuildScrollBar(parent, options)
    themeTracking = themeTracking - 1
    return control
end

-- ===========================================================================
-- Color picker
--
-- The stock ColorPickerFrame's ColorSelect wheel/gradient surfaces do not
-- render or hit-test on Unreal Azeroth (independently confirmed by
-- UnrealUI, source/UnrealUI/core/widgets.lua:795-821 -- its own dialog's
-- chrome, title and Okay/Cancel draw normally, only the ColorSelect
-- widget itself is broken). This ports that same proven-on-UA
-- construction rather than reaching for the native widget: a hand-drawn
-- saturation/value square + hue strip (flat textures tinted with
-- SetGradientAlpha, dragged the same way CreateSlider's own thumb above
-- already is) plus R/G/B/A sliders that stay in sync and keep the dialog
-- fully usable even on a client where gradients don't render at all. One
-- shared dialog serves every swatch -- only one can be open at a time,
-- and content is rebuilt page by page, so a per-control dialog would leak
-- a frame for every swatch ever shown (same reasoning as `activeDropdown`
-- above).
-- ===========================================================================

-- UnrealUI found Unreal Azeroth anchors the FIRST colour stop at the TOP
-- for a "VERTICAL" SetGradientAlpha, where real vanilla 1.12.1 anchors it
-- at the BOTTOM (source/UnrealUI/core/widgets.lua:1096-1101, confirmed
-- in-game on UA specifically). This library ships to both clients, so the
-- value-gradient's stop order is swapped based on which Lua the client is
-- actually running -- the same kind of client-detection this project's
-- ElvUI addon already does elsewhere (Compat.isLua50) for an analogous
-- UA-vs-1.12.1 quirk. Unverified directly in THIS library on real 1.12.1,
-- but matches UnrealUI's own finding, which was UA-specific.
local UA_GRADIENT_ORIGIN_TOP = (_VERSION == "Lua 5.1")

local function WrapHue(h)
    while h < 0 do h = h + 360 end
    while h >= 360 do h = h - 360 end
    return h
end

local function Clamp01(v)
    v = tonumber(v) or 0
    if v < 0 then return 0 end
    if v > 1 then return 1 end
    return v
end

local function HSVtoRGB(h, s, v)
    h, s, v = WrapHue(h), Clamp01(s), Clamp01(v)
    if s <= 0 then return v, v, v end

    local sector = h / 60
    local i = math.floor(sector)
    local f = sector - i
    local p = v * (1 - s)
    local q = v * (1 - s * f)
    local t = v * (1 - s * (1 - f))

    if i == 0 then return v, t, p end
    if i == 1 then return q, v, p end
    if i == 2 then return p, v, t end
    if i == 3 then return p, q, v end
    if i == 4 then return t, p, v end
    return v, p, q
end

local function RGBtoHSV(r, g, b)
    r, g, b = Clamp01(r), Clamp01(g), Clamp01(b)
    local max = math.max(r, math.max(g, b))
    local min = math.min(r, math.min(g, b))
    local d = max - min

    local h = 0
    if d > 0 then
        if max == r then
            h = (g - b) / d
            if h < 0 then h = h + 6 end
        elseif max == g then
            h = (b - r) / d + 2
        else
            h = (r - g) / d + 4
        end
        h = h * 60
    end

    local s = 0
    if max > 0 then s = d / max end
    return WrapHue(h), s, max
end

-- Reads a point inside `area` from the cursor, in 0..1 on each axis
-- (click-to-jump). Returns nil unless every call succeeds and the result
-- actually lies inside the area -- a client that reports nothing useful
-- simply loses click-to-jump; the drag handles remain the primary way to
-- pick a colour regardless.
local function CursorFraction(area)
    if type(GetCursorPosition) ~= "function" then return nil end

    local ok, cx, cy = pcall(GetCursorPosition)
    if not ok or not tonumber(cx) or not tonumber(cy) then return nil end

    local scaleOk, scale = pcall(area.GetEffectiveScale, area)
    if not scaleOk or not tonumber(scale) or scale <= 0 then return nil end

    local leftOk, left = pcall(area.GetLeft, area)
    local topOk, top = pcall(area.GetTop, area)
    local w = FrameWidth(area)
    local h = FrameHeight(area)
    if not (leftOk and topOk and w and h) then return nil end
    if not (tonumber(left) and tonumber(top)) then
        return nil
    end
    if w <= 0 or h <= 0 then return nil end

    local px = cx / scale - left
    local py = top - cy / scale
    if px < 0 or px > w or py < 0 or py > h then return nil end

    return px / w, py / h
end

-- The same drag recipe CreateSlider's thumb above already uses: a Button
-- (only a Button reliably receives OnDragStart here), SetMovable applied
-- immediately before each drag, a throwaway StartMoving/
-- StopMovingOrSizing pair to collapse multi-point anchors, then the real
-- StartMoving -- and the marker is NOT repositioned mid-drag (breaks the
-- drag outright on this client, per CreateSlider's own comment above),
-- only tracked via a separate OnUpdate ticker and snapped into place on
-- release.
local function AttachDragMarker(area, marker, onMove)
    local function Measure(object, method)
        local ok, value = pcall(method, object)
        if not ok then return nil end
        return tonumber(value)
    end

    local function ReadFraction()
        local mLeft = Measure(marker, marker.GetLeft)
        local mTop = Measure(marker, marker.GetTop)
        local mW = Measure(marker, marker.GetWidth)
        local mH = Measure(marker, marker.GetHeight)
        local aLeft = Measure(area, area.GetLeft)
        local aTop = Measure(area, area.GetTop)
        local aW = FrameWidth(area)
        local aH = FrameHeight(area)

        if not (mLeft and mTop and mW and mH and aLeft and aTop and aW and aH) then
            return nil
        end
        if aW <= 0 or aH <= 0 then return nil end

        local fx = ((mLeft + mW / 2) - aLeft) / aW
        local fy = (aTop - (mTop - mH / 2)) / aH
        return Clamp01(fx), Clamp01(fy)
    end

    local dragging = false
    local ticker = CreateFrame("Frame", nil, marker)
    ticker:SetScript("OnUpdate", function()
        if not dragging then return end
        local fx, fy = ReadFraction()
        if fx then onMove(fx, fy, true) end
    end)

    marker:SetScript("OnDragStart", function()
        if not pcall(marker.SetMovable, marker, true) then return end
        if pcall(marker.StartMoving, marker) then
            pcall(marker.StopMovingOrSizing, marker)
        end
        pcall(marker.StartMoving, marker)
        dragging = true
    end)

    marker:SetScript("OnDragStop", function()
        dragging = false
        pcall(marker.StopMovingOrSizing, marker)
        local fx, fy = ReadFraction()
        if fx then onMove(fx, fy, false) end
    end)
end

-- One shared dialog, built lazily and reused by every swatch (see the
-- section comment above for why). CloseColorDialog is forward-declared so
-- EnsureColorDialog's Okay/Cancel buttons can close over it before it's
-- assigned below.
local colorDialog
local CloseColorDialog

local function BuildColorDialog()
    local DIALOG_WIDTH = 300
    local SQUARE_W, SQUARE_H = 196, 140
    local STRIP_H = 18
    local SLIDER_SPACING = 44
    local SLIDER_TOP = 214

    -- Parented to UIParent (not the options panel) and above it in strata,
    -- matching UnrealUI's own choice -- this dialog can be summoned from a
    -- "color" leaf on any registered category's page.
    local d = CreatePanel(UIParent, {
        name = "LibConfigColorPicker",
        width = DIALOG_WIDTH,
        height = 420,
    })
    pcall(d.SetFrameStrata, d, "DIALOG")
    pcall(d.EnableMouse, d, true)
    d:Hide()
    colorDialog = d

    d.title = CreateLabel(d, {
        color = THEME.accent,
        inherits = "GameFontNormal",
        justify = "CENTER",
        width = DIALOG_WIDTH - 20,
        height = 16,
    })
    if d.title then
        d.title:SetPoint("TOP", d, "TOP", 0, -10)
        d.title:SetText("Select Color")
    end

    local preview = CreateFrame("Frame", "LibConfigColorPickerPreview", d)
    preview:SetWidth(SQUARE_W)
    preview:SetHeight(20)
    preview:SetPoint("TOP", d, "TOP", 0, -32)
    CreateBackdrop(preview, {})
    local previewFill = preview:CreateTexture(nil, "ARTWORK")
    previewFill:SetTexture(THEME.plain)
    previewFill:SetPoint("TOPLEFT", preview, "TOPLEFT", 2, -2)
    previewFill:SetPoint("BOTTOMRIGHT", preview, "BOTTOMRIGHT", -2, 2)
    d.previewFill = previewFill

    -- Saturation/value square: three stacked layers (flat hue, white
    -- fading out to the right for saturation, black fading out toward the
    -- bottom for value) make the standard picker face.
    local square = CreateFrame("Frame", "LibConfigColorPickerSquare", d)
    square:SetWidth(SQUARE_W)
    square:SetHeight(SQUARE_H)
    square:SetPoint("TOP", d, "TOP", 0, -60)
    CreateBackdrop(square, {})
    pcall(square.EnableMouse, square, true)
    d.square = square

    local hueFill = square:CreateTexture(nil, "BACKGROUND")
    hueFill:SetTexture(THEME.plain)
    hueFill:SetPoint("TOPLEFT", square, "TOPLEFT", 2, -2)
    hueFill:SetPoint("BOTTOMRIGHT", square, "BOTTOMRIGHT", -2, 2)

    local satFill = square:CreateTexture(nil, "ARTWORK")
    satFill:SetTexture(THEME.plain)
    satFill:SetAllPoints(hueFill)

    local valFill = square:CreateTexture(nil, "OVERLAY")
    valFill:SetTexture(THEME.plain)
    valFill:SetAllPoints(hueFill)

    SetRegionColor(satFill, { 1, 1, 1, 1 })
    SetRegionColor(valFill, { 0, 0, 0, 1 })

    -- Gradient support is probed once: if SetGradientAlpha is missing or
    -- the first call errors, the whole square/strip is hidden outright
    -- (see CreateColorPicker below) rather than left showing three flat,
    -- non-gradient blocks -- the R/G/B/A sliders carry the dialog alone.
    local gradients = true
    local function Gradient(texture, orientation, r1, g1, b1, a1, r2, g2, b2, a2)
        if not gradients then return false end
        if type(texture.SetGradientAlpha) ~= "function" then
            gradients = false
            return false
        end
        local ok = pcall(texture.SetGradientAlpha, texture, orientation, r1, g1, b1, a1, r2, g2, b2, a2)
        if not ok then gradients = false end
        return ok
    end

    Gradient(satFill, "HORIZONTAL", 1, 1, 1, 1, 1, 1, 1, 0)
    if UA_GRADIENT_ORIGIN_TOP then
        Gradient(valFill, "VERTICAL", 0, 0, 0, 0, 0, 0, 0, 1)
    else
        Gradient(valFill, "VERTICAL", 0, 0, 0, 1, 0, 0, 0, 0)
    end

    d.squareLayers = { hueFill, satFill, valFill }

    local marker = CreateFrame("Button", "LibConfigColorPickerMarker", square)
    marker:SetWidth(10)
    marker:SetHeight(10)
    pcall(marker.EnableMouse, marker, true)
    pcall(marker.RegisterForDrag, marker, "LeftButton")
    CreateBackdrop(marker, { background = { 0, 0, 0, 0 }, border = THEME.text })
    d.marker = marker

    local strip = CreateFrame("Frame", "LibConfigColorPickerHue", d)
    strip:SetWidth(SQUARE_W)
    strip:SetHeight(STRIP_H)
    strip:SetPoint("TOP", square, "BOTTOM", 0, -10)
    CreateBackdrop(strip, {})
    pcall(strip.EnableMouse, strip, true)
    d.strip = strip

    -- Six equal segments, each a gradient between two neighbouring pure
    -- hues -- not subject to the vertical-origin quirk above (only
    -- VERTICAL was reported reversed), so this stays unconditional.
    local HUE_STOPS = {
        { 1, 0, 0 }, { 1, 1, 0 }, { 0, 1, 0 },
        { 0, 1, 1 }, { 0, 0, 1 }, { 1, 0, 1 }, { 1, 0, 0 },
    }
    local segmentWidth = (SQUARE_W - 4) / 6
    d.hueSegments = {}
    local s
    for s = 1, 6 do
        local segment = strip:CreateTexture(nil, "ARTWORK")
        segment:SetTexture(THEME.plain)
        segment:SetWidth(segmentWidth)
        segment:SetPoint("TOPLEFT", strip, "TOPLEFT", 2 + (s - 1) * segmentWidth, -2)
        segment:SetPoint("BOTTOMLEFT", strip, "BOTTOMLEFT", 2 + (s - 1) * segmentWidth, 2)
        local from, to = HUE_STOPS[s], HUE_STOPS[s + 1]
        SetRegionColor(segment, { from[1], from[2], from[3], 1 })
        Gradient(segment, "HORIZONTAL", from[1], from[2], from[3], 1, to[1], to[2], to[3], 1)
        table.insert(d.hueSegments, segment)
    end

    local hueThumb = CreateFrame("Button", "LibConfigColorPickerHueThumb", strip)
    hueThumb:SetWidth(8)
    hueThumb:SetHeight(STRIP_H + 6)
    pcall(hueThumb.EnableMouse, hueThumb, true)
    pcall(hueThumb.RegisterForDrag, hueThumb, "LeftButton")
    CreateBackdrop(hueThumb, { background = { 0, 0, 0, 0 }, border = THEME.text })
    d.hueThumb = hueThumb

    -- HSV is the dialog's working representation -- RGB alone cannot
    -- express "same hue, no saturation", so dragging into a grey corner
    -- and back out would otherwise lose the hue that was chosen.
    d.hsv = { h = 0, s = 0, v = 1 }
    local syncing = false

    local function PlaceMarkers()
        local w = SQUARE_W - 4
        local h = SQUARE_H - 4
        marker:ClearAllPoints()
        marker:SetPoint("CENTER", square, "TOPLEFT", 2 + d.hsv.s * w, -2 - (1 - d.hsv.v) * h)

        hueThumb:ClearAllPoints()
        hueThumb:SetPoint("CENTER", strip, "TOPLEFT", 2 + (d.hsv.h / 360) * (SQUARE_W - 4), -STRIP_H / 2)
    end

    local function PaintSquareHue()
        local r, g, b = HSVtoRGB(d.hsv.h, 1, 1)
        SetRegionColor(hueFill, { r, g, b, 1 })
    end

    local function UpdatePreview()
        local v = d.current or {}
        SetRegionColor(previewFill, { v.r or 1, v.g or 1, v.b or 1, v.a or 1 })
    end
    d.UpdatePreview = UpdatePreview

    local function Publish(skipSliders)
        if not d.current then return end
        UpdatePreview()
        if d.onPreview then d.onPreview(d.current) end

        if not skipSliders and d.sliders then
            syncing = true
            d.sliders.r.SetValue(math.floor(d.current.r * 255 + 0.5))
            d.sliders.g.SetValue(math.floor(d.current.g * 255 + 0.5))
            d.sliders.b.SetValue(math.floor(d.current.b * 255 + 0.5))
            syncing = false
        end
    end

    -- Called by the square/strip: HSV is authoritative, RGB derived.
    local function ApplyHSV(skipMarkers)
        if not d.current then return end
        local r, g, b = HSVtoRGB(d.hsv.h, d.hsv.s, d.hsv.v)
        d.current.r, d.current.g, d.current.b = r, g, b
        PaintSquareHue()
        if not skipMarkers then PlaceMarkers() end
        Publish(false)
    end

    -- Called by the sliders: RGB is authoritative, HSV re-derived so the
    -- markers follow. A value/saturation of zero carries no hue, so the
    -- previous hue is kept rather than snapped back to red.
    local function AdoptRGB()
        local h, sat, val = RGBtoHSV(d.current.r, d.current.g, d.current.b)
        if sat > 0 then d.hsv.h = h end
        d.hsv.s, d.hsv.v = sat, val
        PaintSquareHue()
        PlaceMarkers()
    end
    d.AdoptRGB = AdoptRGB

    AttachDragMarker(square, marker, function(fx, fy, dragging)
        d.hsv.s = Clamp01(fx)
        d.hsv.v = Clamp01(1 - fy)
        -- Mid-drag the marker must not be re-anchored (see AttachDragMarker's
        -- own comment above), hence skipMarkers = dragging.
        ApplyHSV(dragging)
    end)

    AttachDragMarker(strip, hueThumb, function(fx, fy, dragging)
        d.hsv.h = Clamp01(fx) * 360
        ApplyHSV(dragging)
    end)

    square:SetScript("OnMouseDown", function()
        local fx, fy = CursorFraction(square)
        if not fx then return end
        d.hsv.s, d.hsv.v = Clamp01(fx), Clamp01(1 - fy)
        ApplyHSV(false)
    end)

    strip:SetScript("OnMouseDown", function()
        local fx = CursorFraction(strip)
        if not fx then return end
        d.hsv.h = Clamp01(fx) * 360
        ApplyHSV(false)
    end)

    -- Channels are 0-255 in the UI, 0-1 in storage: the slider's own
    -- readout box is the only numeric feedback there is, and 0-255 stays
    -- readable where 0-1 would need decimals the integer step can't
    -- express.
    local CHANNELS = { { "r", "Red" }, { "g", "Green" }, { "b", "Blue" }, { "a", "Opacity" } }
    d.sliders = {}
    local i
    for i = 1, table.getn(CHANNELS) do
        local key = CHANNELS[i][1]
        local slider = CreateSlider(d, {
            name = "LibConfigColorPicker" .. string.upper(key),
            width = SQUARE_W,
            min = 0,
            max = 255,
            step = 1,
            value = 255,
            onChange = function(value)
                if syncing or not d.current then return end
                d.current[key] = value / 255
                if key ~= "a" then AdoptRGB() end
                Publish(true)
            end,
        })
        slider:SetPoint("TOP", d, "TOP", 0, -(SLIDER_TOP + (i - 1) * SLIDER_SPACING))
        local caption = CreateLabel(d, {
            color = THEME.textDim,
            inherits = "GameFontNormalSmall",
            justify = "LEFT",
            width = 60,
            height = 16,
        })
        -- Level with the slider's readout box, left of it: any higher and
        -- it runs into the previous slider's minimum label, SLIDER_SPACING
        -- leaves no separate row for it.
        if caption and slider.track then
            caption:SetPoint("BOTTOMLEFT", slider.track, "TOPLEFT", 0, 4)
            caption:SetText(CHANNELS[i][2])
        end
        slider.caption = caption
        -- So SetShown(slider, ...) (used above to hide the opacity
        -- slider when hasAlpha is false) also toggles this label -- it
        -- isn't part of CreateSlider's own uuiParts since it's added
        -- here, after CreateSlider already returned.
        table.insert(slider.uuiParts, caption)
        d.sliders[key] = slider
    end

    d.gradients = gradients

    local accept = CreateButton(d, {
        name = "LibConfigColorPickerOkay",
        text = "OK",
        width = 90,
        height = 22,
        onClick = function() CloseColorDialog(true) end,
    })
    accept:SetPoint("BOTTOMRIGHT", d, "BOTTOM", -4, 14)
    d.accept = accept

    local cancel = CreateButton(d, {
        name = "LibConfigColorPickerCancel",
        text = "Cancel",
        width = 90,
        height = 22,
        onClick = function() CloseColorDialog(false) end,
    })
    cancel:SetPoint("BOTTOMLEFT", d, "BOTTOM", 4, 14)
    d.cancel = cancel

    -- Chrome shown/hidden together whenever the dialog opens/closes,
    -- regardless of gradient support -- same idea as `panelChrome` in
    -- Build() below.
    d.chrome = { d.title, preview, previewFill, accept, cancel }

    -- Hiding `d` itself does NOT hide its children on this client (see the
    -- "Visibility helpers" section above) -- every child must be hidden by
    -- hand whenever the dialog closes, regardless of how it closed
    -- (CloseColorDialog, or anything else that ends up calling d:Hide()),
    -- same pattern as the main options panel's own OnHide script in
    -- Build() below. Not when only an ancestor was hidden: see
    -- HiddenWithAncestor.
    d:SetScript("OnHide", function()
        if HiddenWithAncestor(d) then return end
        SetListShown(d.chrome, false)
        d.square:Hide()
        d.strip:Hide()
        d.marker:Hide()
        d.hueThumb:Hide()
        SetListShown(d.squareLayers, false)
        SetListShown(d.hueSegments, false)
        SetShown(d.sliders.r, false)
        SetShown(d.sliders.g, false)
        SetShown(d.sliders.b, false)
        SetShown(d.sliders.a, false)
    end)

    return d
end

-- The dialog is built once and shared, so lib:SetTheme repaints it (see
-- "Theme tracking").
local function EnsureColorDialog()
    if colorDialog then return colorDialog end
    themeTracking = themeTracking + 1
    BuildColorDialog()
    themeTracking = themeTracking - 1
    return colorDialog
end

-- Closes the shared dialog. accept=false restores the colour the owning
-- control had when it was opened, so Cancel undoes every live preview;
-- accept=true keeps whatever is currently previewed.
CloseColorDialog = function(accept)
    if not colorDialog or not colorDialog:IsShown() then return end

    local finish = colorDialog.onFinish
    local start = colorDialog.start
    local current = colorDialog.current

    colorDialog.onFinish, colorDialog.onPreview = nil, nil
    colorDialog.start, colorDialog.current = nil, nil
    colorDialog:Hide()

    if type(finish) == "function" then
        if accept then finish(current) else finish(start) end
    end
end

-- Small swatch button + label, in the same shape as CreateCheckbox: the
-- caller passes a value ({r,g,b,a}) and an onChange, and owns the state.
-- Clicking the swatch opens the shared dialog above.
local function CreateColorPicker(parent, options)
    options = options or {}
    local size = options.size or 16
    local control = { uuiParts = {} }
    local parts = control.uuiParts

    local swatch = CreateFrame("Button", options.name, parent)
    swatch:SetWidth(size)
    swatch:SetHeight(size)
    pcall(swatch.EnableMouse, swatch, true)
    CreateBackdrop(swatch, {})
    control.swatch = swatch
    table.insert(parts, swatch)

    local preview = swatch:CreateTexture(nil, "ARTWORK")
    preview:SetTexture(THEME.plain)
    preview:SetPoint("TOPLEFT", swatch, "TOPLEFT", 2, -2)
    preview:SetPoint("BOTTOMRIGHT", swatch, "BOTTOMRIGHT", -2, 2)
    control.preview = preview

    control.value = { r = 1, g = 1, b = 1, a = 1 }
    control.hasAlpha = options.hasAlpha and true or false
    control.disabled = options.disabled and true or false

    local function ApplyPreview()
        SetRegionColor(preview, { control.value.r, control.value.g, control.value.b, control.value.a })
    end

    local function Publish(color, notify)
        control.value = {
            r = tonumber(color.r) or 1,
            g = tonumber(color.g) or 1,
            b = tonumber(color.b) or 1,
            a = tonumber(color.a) or 1,
        }
        ApplyPreview()
        if notify and type(options.onChange) == "function" then
            options.onChange(control.value)
        end
    end

    control.SetValue = function(value)
        if type(value) == "table" then
            control.value = {
                r = tonumber(value.r) or 1,
                g = tonumber(value.g) or 1,
                b = tonumber(value.b) or 1,
                a = tonumber(value.a) or 1,
            }
        end
        ApplyPreview()
    end

    control.SetPoint = function(self, point, relative, relativePoint, x, y)
        swatch:ClearAllPoints()
        swatch:SetPoint(point, relative, relativePoint, x, y)
    end

    swatch:SetScript("OnClick", function()
        if control.disabled then return end
        -- Whatever the dialog was previously editing is finished first
        -- (as a cancel), so its callbacks can never outlive the control
        -- that installed them.
        CloseColorDialog(false)

        local d = EnsureColorDialog()
        local start = control.value

        d.start = { r = start.r, g = start.g, b = start.b, a = start.a }
        d.current = { r = start.r, g = start.g, b = start.b, a = start.a }
        d.onPreview = function(color) Publish(color, true) end
        -- onFinish is the dialog's OK, i.e. the colour the user settled
        -- on; onPreview fires continuously while a marker is dragged.
        -- Only the former is a commit -- same split AceConfigDialog makes
        -- between OnValueConfirmed and OnValueChanged.
        d.onFinish = function(color)
            Publish(color, true)
            if type(options.onCommit) == "function" then
                options.onCommit(control.value)
            end
        end

        if d.title then d.title:SetText(options.text or "Select Color") end

        -- HSV is seeded from the incoming colour so the marker starts
        -- where the current colour actually is.
        d.AdoptRGB()

        local channels = { "r", "g", "b" }
        local i
        for i = 1, table.getn(channels) do
            local key = channels[i]
            d.sliders[key].SetValue(math.floor((start[key] or 0) * 255 + 0.5))
        end
        SetShown(d.sliders.r, true)
        SetShown(d.sliders.g, true)
        SetShown(d.sliders.b, true)

        -- The opacity slider only appears when the caller asked for it.
        if control.hasAlpha then
            d.sliders.a.SetValue(math.floor((start.a or 1) * 255 + 0.5))
            SetShown(d.sliders.a, true)
        else
            SetShown(d.sliders.a, false)
        end

        -- Every region is shown by hand -- this client does not propagate
        -- parent visibility to children (see the "Visibility helpers"
        -- section above).
        if d.gradients then
            d.square:Show()
            d.strip:Show()
            d.marker:Show()
            d.hueThumb:Show()
            SetListShown(d.squareLayers, true)
            SetListShown(d.hueSegments, true)
        else
            d.square:Hide()
            d.strip:Hide()
            d.marker:Hide()
            d.hueThumb:Hide()
            SetListShown(d.squareLayers, false)
            SetListShown(d.hueSegments, false)
        end

        SetListShown(d.chrome, true)
        d.UpdatePreview()
        d:ClearAllPoints()
        d:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
        d:Show()
    end)

    control.SetValue(options.value)
    return control
end

-- ===========================================================================
-- AceConfig bridge
-- ===========================================================================
-- lib.* (not plain locals) so this state survives the file body re-running
-- on a minor-version bump: LibStub returns the SAME lib table across an
-- upgrade (existing hard refs stay valid) but re-executes this whole file
-- on top of it. An unconditional `= {}` here would wipe out every other
-- embedding addon's already-registered categories the moment any one
-- addon ships a newer minor -- `or` keeps whatever's already there.
lib.registry = lib.registry or {}     -- [appName][name] = configtable
lib.categories = lib.categories or {} -- ordered: { appName, name, table }
lib.expandState = lib.expandState or {} -- [pageId] = true/false, tree expand/collapse
lib.tabState = lib.tabState or {}     -- [groupId] = selected child key, childGroups="tab" groups

-- Reconstructs the AceConfig `info` table (see AceConfigDialog-3.0's
-- GetOptionsMemberValue): positional info[1..n] = path of arg keys, plus the
-- named fields. get/set/values/name/desc/order/hidden/disabled may be function
-- refs `fn(info, ...)` or method-name strings resolved on the nearest handler.
local function BuildInfo(root, appName, path, handler, arg, option)
    local info = {}
    local i
    for i = 1, table.getn(path) do
        info[i] = path[i]
    end
    info.n = table.getn(path)
    info[0] = appName
    info.appName = appName
    info.arg = arg
    info.handler = handler
    info.option = option
    info.type = option and option.type
    info.options = root
    info.uiType = "dialog"
    info.uiName = MAJOR
    return info
end

-- Members where a string value is the literal display text, not a method name
-- to resolve on the handler (matches AceConfigDialog's stringIsLiteral).
local stringIsLiteral = {
    name = true,
    desc = true,
    icon = true,
    usage = true,
    width = true,
    image = true,
    fontSize = true,
}

-- Members that are never a function or method name.
local allIsLiteral = {
    type = true,
    descStyle = true,
    imageWidth = true,
    imageHeight = true,
}

-- Members a leaf INHERITS from its enclosing groups when it doesn't define one
-- itself. Matches AceConfigDialog-3.0's own `isInherited` set exactly.
--
-- This is what lets an options table put ONE get/set on a group and have every
-- control under it work, with the entry's own KEY naming the DB field:
--
--   general = {
--       type = "group",
--       get = function(info) return E.db.general[ info[getn(info)] ] end,
--       set = function(info, value) E.db.general[ info[getn(info)] ] = value end,
--       args = { fontSize = { type = "range", ... } },   -- no get/set needed
--   }
--
-- `info[getn(info)]` is the leaf's key because the member is invoked with the
-- LEAF's info table even when it was found on an ancestor -- see ResolveMember.
-- That coupling is the point: a mistyped entry name becomes a visibly wrong
-- control instead of a silently dead closure.
--
-- `handler` is NOT listed here: it already inherits separately, carried down as
-- `opt.handler or handler` while the tree is walked.
local isInherited = {
    get = true,
    set = true,
    func = true,
    confirm = true,
    validate = true,
    disabled = true,
    hidden = true,
}

-- Returns the effective value of `memberName` for a leaf: its own if it has one,
-- otherwise the DEEPEST enclosing group that defines it (nearest ancestor wins,
-- same precedence as AceConfigDialog's GetOptionsMemberValue).
--
-- The leaf's own value is checked FIRST, so a leaf can always override its
-- group, and a path that cannot be walked (a key not present under `args`)
-- degrades to exactly the old behaviour instead of guessing.
local function InheritedMember(memberName, root, path, option)
    if option and option[memberName] ~= nil then
        return option[memberName]
    end
    if not isInherited[memberName] or type(root) ~= "table" then
        return nil
    end

    local member = nil
    if root[memberName] ~= nil then member = root[memberName] end

    -- Stops BEFORE the last path element: that one is the leaf, already handled.
    local group = root
    local i
    for i = 1, table.getn(path) - 1 do
        local args = group.args
        group = args and args[path[i]]
        if type(group) ~= "table" then break end
        if group[memberName] ~= nil then member = group[memberName] end
    end
    return member
end

-- Resolves an option member. A function is always called with the info table;
-- a string is a method name on the handler for most members, but a literal for
-- the stringIsLiteral members (name/desc/...). Extra args are forwarded (set is
-- called with the value). Anything else is returned as-is.
--
-- Inheritable members (see isInherited) fall back to the enclosing groups, and
-- are then called with the LEAF's info table regardless of where they were
-- found -- that is what makes the `info[getn(info)]` idiom resolve to the leaf's
-- own key.
local function ResolveMember(memberName, root, appName, path, handler, arg, option, a1, a2)
    local member = InheritedMember(memberName, root, path, option)
    if member == nil then return nil end

    local isFunc = (type(member) == "function")
    local isMethod = (not stringIsLiteral[memberName]) and (type(member) == "string")
    if not ((not allIsLiteral[memberName]) and (isFunc or isMethod)) then
        return member
    end

    local info = BuildInfo(root, appName, path, handler, arg, option)
    if isFunc then
        return member(info, a1, a2)
    end
    if handler and handler[member] then
        return handler[member](handler, info, a1, a2)
    end
    return nil
end

-- The height a `description` needs to show all of `text` wrapped at
-- `width`, in GameFontNormalSmall. Neither client has
-- FontString:GetStringHeight, and a FontString given a fixed height cuts
-- off whatever does not fit, so the wrapping is simulated: words are laid
-- onto lines greedily, each candidate line measured with GetStringWidth
-- (the natural, unwrapped width) on a hidden FontString of the same font;
-- a word wider than a line is still counted for as many lines as it
-- covers, so the label never cuts text off even where the client breaks
-- such a word. Line breaks in the text
-- start a new line. The line height is the font's size plus a third
-- (GetFont's size, which both clients report); DESC_H stays the minimum,
-- so a one-line description keeps its old row.
local descMeasure
local function DescriptionHeight(text, width)
    text = tostring(text or "")
    if not descMeasure then
        local ok, fs = pcall(UIParent.CreateFontString, UIParent, nil, "ARTWORK", "GameFontNormalSmall")
        if not ok or not fs then return DESC_H end
        pcall(fs.SetPoint, fs, "TOPLEFT", UIParent, "TOPLEFT", 0, 0)
        pcall(fs.SetAlpha, fs, 0)
        pcall(fs.Hide, fs)
        descMeasure = fs
    end

    local function Measure(s)
        pcall(descMeasure.SetText, descMeasure, s)
        local ok, w = pcall(descMeasure.GetStringWidth, descMeasure)
        if ok and type(w) == "number" then return w end
        return string.len(s) * 6
    end

    local lines = 0
    local start = 1
    while start <= string.len(text) + 1 do
        local nl = string.find(text, "\n", start, true)
        local paragraph
        if nl then
            paragraph = string.sub(text, start, nl - 1)
        else
            paragraph = string.sub(text, start)
        end

        local line = ""
        local paragraphLines = 1
        local pos = 1
        while true do
            local _, e, word = string.find(paragraph, "(%S+)", pos)
            if not word then break end
            pos = e + 1
            local candidate = (line == "") and word or (line .. " " .. word)
            if line ~= "" and Measure(candidate) > width then
                paragraphLines = paragraphLines + 1
                line = word
            else
                line = candidate
            end
            local lineWidth = Measure(line)
            if lineWidth > width then
                paragraphLines = paragraphLines + math.ceil(lineWidth / width) - 1
                line = ""
            end
        end
        lines = lines + paragraphLines

        if not nl then break end
        start = nl + 1
    end

    local size = 10
    local ok, _, fontSize = pcall(descMeasure.GetFont, descMeasure)
    if ok and type(fontSize) == "number" and fontSize > 0 then size = fontSize end
    local height = math.ceil(lines * size * 4 / 3) + 6
    if height < DESC_H then height = DESC_H end
    return height
end

-- AceConfigDialog's check of a value before `set` (its ActivateControl), for
-- every leaf type except `execute`: on an `input`, `pattern` first
-- (string.find, so a Lua pattern as in AceConfig); then `validate`,
-- inherited like `set` -- a function or a handler method name, called with
-- the info table and the same arguments `set` would get: `values` holds
-- them (value; key, checked for a multiselect; r, g, b, a for a color).
-- Returns nil when the value may be set, or the message to show: the string
-- `validate` returned, else "<name>: <usage>", "<name>: Expected <pattern>"
-- or "<name>: Invalid Value" -- AceConfigDialog's own fallbacks. Only a
-- literal `true` accepts; a `validate` that errors counts as a rejection,
-- as there.
local function ValidateValue(root, appName, path, handler, arg, opt, name, values)
    local validated = true
    local pattern = opt.pattern
    if opt.type == "input" and type(pattern) == "string"
        and not string.find(tostring(values[1] or ""), pattern) then
        validated = false
    end

    local member = InheritedMember("validate", root, path, opt)
    if validated and member ~= nil then
        local info = BuildInfo(root, appName, path, handler, arg, opt)
        local ok, result
        if type(member) == "function" then
            ok, result = pcall(member, info, values[1], values[2], values[3], values[4])
        elseif type(member) == "string" and handler and type(handler[member]) == "function" then
            ok, result = pcall(handler[member], handler, info, values[1], values[2], values[3], values[4])
        end
        if ok then
            validated = result
        else
            validated = false
        end
    end

    if validated == true then return nil end
    if type(validated) == "string" then return validated end

    local usage = ResolveMember("usage", root, appName, path, handler, arg, opt)
    if usage then return name .. ": " .. tostring(usage) end
    if opt.type == "input" and type(pattern) == "string" then
        return name .. ": Expected " .. pattern
    end
    return name .. ": Invalid Value"
end

local function NewPath(path, key)
    local newPath = {}
    local i
    for i = 1, table.getn(path) do newPath[i] = path[i] end
    table.insert(newPath, key)
    return newPath
end

-- Matches real AceConfigDialog-3.0's own field-priority order exactly
-- (AceConfigDialog-3.0.lua: `pickfirstset(v.dialogInline, v.guiInline,
-- v.inline, false)`). Earlier code here only checked `opt.inline` -- real
-- ElvUI's own option tables (e.g. source/ElvUI-vanilla/ElvUI_Config/
-- Maps.lua's `generalGroup`) use `guiInline`, which that older check never
-- saw, so those groups rendered as if not inline at all.
local function EffectiveInline(opt)
    if opt.dialogInline ~= nil then return opt.dialogInline end
    if opt.guiInline ~= nil then return opt.guiInline end
    if opt.inline ~= nil then return opt.inline end
    return false
end

-- "select" (a dropdown selector instead of a tab strip) isn't implemented
-- as its own widget -- falls back to "tree" (normal sidebar rows), which
-- is a safe, working default, just not a literal visual match.
local function EffectiveChildGroups(opt)
    if opt.childGroups == "tab" then return "tab" end
    return "tree"
end

-- Default 100 when an entry has no `order`, matching AceConfigDialog-3.0's own
-- `v.order or 100`. This is not cosmetic: real ElvUI's tables rely on an
-- unordered entry sinking BELOW the explicitly-ordered ones, and a 0 default
-- (what this used to return) floated them to the top instead.
local function EvalOrder(root, appName, opt, arg, path, handler)
    local order = ResolveMember("order", root, appName, path, handler, arg, opt)
    return tonumber(order) or 100
end

-- Display name, uppercased, used ONLY as a sort tie-break.
local function SortName(root, appName, args, key, path, handler)
    local name = ResolveMember("name", root, appName, NewPath(path, key), handler, key, args[key])
    if type(name) ~= "string" then return "" end
    return string.upper(name)
end

-- Orders an args table's keys the way AceConfigDialog-3.0's own compareOptions
-- does. Three rules, none of which a plain `orderA < orderB` gets right:
--
--   1. EQUAL orders tie-break on DISPLAY NAME, not on table order. This one
--      matters most, because real ElvUI gives nearly every top-level section
--      `order = 1` and lets the name decide -- so without it, "inherit real
--      ElvUI's ordering" produces no ordering at all.
--   2. NEGATIVE orders sort AFTER every positive one (they count from the end).
--      That is how `profiles = -10` lands at the bottom of the list rather than
--      the top.
--   3. An entry with no `order` defaults to 100 (see EvalOrder).
--
-- The final `tostring(a) < tostring(b)` key comparison goes beyond AceConfig on
-- purpose: `pairs()` yields hash order and `table.sort` is not stable, so
-- entries that tie on BOTH order and name would otherwise be arranged
-- differently from one session to the next. This project's own config had a
-- block of unordered chat toggles doing exactly that.
local function SortOptionKeys(keys, args, root, appName, path, handler)
    table.sort(keys, function(a, b)
        local oa = EvalOrder(root, appName, args[a], a, path, handler)
        local ob = EvalOrder(root, appName, args[b], b, path, handler)
        if oa == ob then
            local na = SortName(root, appName, args, a, path, handler)
            local nb = SortName(root, appName, args, b, path, handler)
            if na ~= nb then return na < nb end
            return tostring(a) < tostring(b)
        end
        if oa < 0 then
            if ob > 0 then return false end
        elseif ob < 0 then
            return true
        end
        return oa < ob
    end)
end

local function IsVisibleGroup(opt, root, appName, path, handler, arg)
    local hidden = ResolveMember("hidden", root, appName, path, handler, arg, opt)
    return not hidden
end

-- Stable string identity for a tree page, since the page tables themselves are
-- rebuilt fresh on every BuildVisibleRows() call (see the note on activePageId
-- below for why nothing may compare pages by table reference).
local function BuildPageId(appName, catName, path)
    local parts = { appName, catName }
    local i
    for i = 1, table.getn(path) do
        table.insert(parts, tostring(path[i]))
    end
    return table.concat(parts, "\1")
end

-- ===========================================================================
-- Render targets ("views")
--
-- Everything the page renderer draws into belongs to a view: the ScrollFrame
-- and its content frame, the scrollbar in the gutter next to it, the widgets
-- on the page, the layout cursor, the scroll offset and the widths the rows
-- are laid out to. The options window's content area is one view
-- (panelView); lib:Embed creates more, inside frames of the host addon.
--
-- `V` is the view being rendered or scrolled right now. Every entry point --
-- a page selection, a widget's commit, a tab click, the scrollbar, the mouse
-- wheel, NotifyChange -- makes its own view current first, and every closure
-- created while rendering captures the view it belongs to rather than
-- trusting `V` to still be that view when it runs.
-- ===========================================================================
local function NewView()
    return {
        content = nil,        -- the scroll child the widgets are placed in
        contentScroll = nil,  -- the ScrollFrame around it
        -- The right-gutter scrollbar (MINOR 11). Replaced the old
        -- `contentUpBtn`/`contentDownBtn` footer pair -- the bar carries its
        -- own arrow buttons at either end.
        scrollBar = nil,
        menuParent = nil,     -- parent of the dropdown menus on this page
        widgets = {},
        yCursor = 0,
        offset = 0,           -- scroll offset as drawn on screen
        maxOffset = 0,
        -- The exact page table last passed to RenderContent -- kept so a tab
        -- button's OnClick can re-render the SAME page in place (new tab
        -- selection, same sidebar navigation) without needing to rebuild or
        -- re-look-up a page from BuildVisibleRows() (whose page tables are
        -- fresh every call, see the activePageId note below -- same reason
        -- this can't just be "the page with id == activePageId").
        currentPage = nil,
        refreshing = false,
        showTitle = true,     -- page title and accent rule above the options
        width = CONTENT_WIDTH,
        labelWidth = LABEL_WIDTH,
        controlWidth = CONTROL_WIDTH,
    }
end

local panelView = NewView()
local V = panelView

-- Views created by lib:Embed, so NotifyChange can reach them.
local embeddedViews = {}

local sidebar
-- The sidebar gets its own scrollbar, since its rows are hand-placed in a
-- plain Frame that nothing scrolls or clips on its own.
local sidebarScrollBar
local sidebarOffset = 0
-- Forward-declared: ScrollContentBy (defined before it) routes through it,
-- and each view's scrollbar onScroll callback calls it too.
local SetContentScroll

local panelChrome = {}
local sidebarRows = {}
-- A string id, NOT a page table reference: BuildVisibleRows() rebuilds fresh
-- page tables on every call (tree structure is recomputed from the live
-- options tables each render), so comparing "is this the active page" by `==`
-- on a table would almost never match past the first render -- the same bug
-- shape as the GameMenu anchor-drift fix, avoided here by never doing it.
-- Options window only: an embedded view has no sidebar to highlight.
local activePageId

local SelectPage -- forward declaration; assigned after RenderSidebar

-- Re-renders the page a view currently shows, so every widget re-reads its
-- own `get`. Assigned next to SelectPage, far below.
--
-- THE DECLARATION HAS TO STAY HERE, ABOVE RenderLeaf. An `execute`
-- button's onClick closure is compiled inside RenderLeaf, so it can only
-- capture locals that already exist at that point -- declared any later,
-- the closure silently resolves the name as a GLOBAL instead, which is nil
-- at runtime. With a `if RefreshView then` guard around the call that
-- fails as a no-op with no error at all: the button appears dead. (Same
-- trap the RenderContent forward declaration further down warns about,
-- which is placed for RenderTabStrip -- a function defined AFTER it.)
local RefreshView

local function AddWidget(w)
    table.insert(V.widgets, w)
end

local function ClearContent()
    SetListShown(V.widgets, false)
    V.widgets = {}
end

-- ===========================================================================
-- Confirmation dialog (`confirm` / `confirmText`)
--
-- AceConfigDialog asks through a native StaticPopup; this library shows its
-- own dialog in the window's look instead, built once and shared like the
-- colour dialog: a message over Accept / Cancel, centred on UIParent, above
-- the options window in strata. Escape cancels it (UISpecialFrames), and so
-- does closing the options window. Only Accept runs the pending action;
-- the page was already redrawn from `get` when the question was asked, so
-- a cancelled change needs no undo.
-- ===========================================================================
local CONFIRM_WIDTH = 320
local confirmDialog
local CloseConfirmDialog

local function BuildConfirmDialog()
    local d = CreatePanel(UIParent, {
        name = "LibConfigConfirm",
        width = CONFIRM_WIDTH,
        height = 100,
    })
    pcall(d.SetFrameStrata, d, "DIALOG")
    pcall(d.EnableMouse, d, true)
    d:Hide()
    confirmDialog = d

    d.message = CreateLabel(d, {
        color = THEME.text,
        inherits = "GameFontNormalSmall",
        justify = "CENTER",
        width = CONFIRM_WIDTH - 24,
        height = DESC_H,
        nonSpaceWrap = false,
    })
    if d.message then
        d.message:SetPoint("TOP", d, "TOP", 0, -16)
    end

    local accept = CreateButton(d, {
        name = "LibConfigConfirmAccept",
        text = GetGlobal("ACCEPT") or "Accept",
        width = 90,
        height = 22,
        onClick = function() CloseConfirmDialog(true) end,
    })
    accept:SetPoint("BOTTOMRIGHT", d, "BOTTOM", -4, 14)

    local cancel = CreateButton(d, {
        name = "LibConfigConfirmCancel",
        text = GetGlobal("CANCEL") or "Cancel",
        width = 90,
        height = 22,
        onClick = function() CloseConfirmDialog(false) end,
    })
    cancel:SetPoint("BOTTOMLEFT", d, "BOTTOM", 4, 14)

    d.chrome = { d.message, accept, cancel }

    RegisterSpecialFrame("LibConfigConfirm", d)

    -- Children are hidden by hand (see "Visibility helpers"). Whatever closed
    -- the dialog, the pending action is dropped with it; a hidden ancestor
    -- (HiddenWithAncestor) does not close it.
    d:SetScript("OnHide", function()
        if HiddenWithAncestor(d) then return end
        d.onAccept = nil
        SetListShown(d.chrome, false)
    end)
end

local function EnsureConfirmDialog()
    if confirmDialog then return confirmDialog end
    themeTracking = themeTracking + 1
    BuildConfirmDialog()
    themeTracking = themeTracking - 1
    return confirmDialog
end

-- accept=true runs the pending action after the dialog is gone; anything
-- else only closes it.
CloseConfirmDialog = function(accept)
    local d = confirmDialog
    if not d or not d:IsShown() then return end
    local onAccept = d.onAccept
    d.onAccept = nil
    d:Hide()
    if accept and type(onAccept) == "function" then onAccept() end
end

-- A dialog already open is cancelled first: one question at a time.
local function ShowConfirmDialog(text, onAccept)
    CloseConfirmDialog(false)
    local d = EnsureConfirmDialog()
    local height = DescriptionHeight(text, CONFIRM_WIDTH - 24)
    if d.message then
        d.message:SetHeight(height)
        d.message:SetText(text)
    end
    d:SetHeight(height + 66)
    d.onAccept = onAccept
    SetListShown(d.chrome, true)
    d:ClearAllPoints()
    d:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
    d:Show()
end

-- Runs `commit` (the control's set, or an execute's func) now, or asks first
-- when the option's `confirm` says so -- AceConfigDialog's ActivateControl
-- rules. `confirm` is inherited like `set`; `confirmText` is the option's
-- own literal. `confirm` may be:
-- * `true` -- ask with `confirmText`, else "<name> - <desc>" (or <name>);
-- * a function or handler method name, called with the info table and the
--   arguments `set` gets (`values`, as for ValidateValue): a string return
--   asks with that text, a literal `true` asks as above, anything else
--   (including an error, as there) commits without asking.
-- A method name the handler lacks asks with the default text, where
-- AceConfigDialog raises an error -- either way the action does not run
-- unasked. On Accept the view is redrawn after `commit`.
local function AskConfirm(root, appName, path, handler, arg, opt, name, desc, values, commit, view)
    local confirm = InheritedMember("confirm", root, path, opt)
    local text = opt.confirmText
    if type(confirm) == "function"
        or (type(confirm) == "string" and handler and type(handler[confirm]) == "function") then
        local info = BuildInfo(root, appName, path, handler, arg, opt)
        local ok, result
        if type(confirm) == "function" then
            ok, result = pcall(confirm, info, values[1], values[2], values[3], values[4])
        else
            ok, result = pcall(handler[confirm], handler, info, values[1], values[2], values[3], values[4])
        end
        if ok and type(result) == "string" then
            text, confirm = result, true
        elseif ok then
            confirm = result
        else
            confirm = false
        end
    elseif type(confirm) == "string" then
        confirm = true
    end

    if confirm ~= true then
        commit()
        return
    end
    if text == nil then
        text = name
        if desc then text = text .. " - " .. tostring(desc) end
    end
    ShowConfirmDialog(tostring(text), function()
        commit()
        RefreshView(view)
    end)
end

-- Renders one leaf option into the current view; advances its yCursor and
-- registers its regions.
local function RenderLeaf(opt, arg, path, handler, root, appName)
    local hidden = ResolveMember("hidden", root, appName, path, handler, arg, opt)
    if hidden then return end

    -- The view's layout, under the names the rows below are written with.
    -- Nothing in this function renders into another view, so the copies
    -- stay valid; yCursor is written back at the end.
    local view = V
    local content = view.content
    local CONTENT_WIDTH, CONTROL_WIDTH, LABEL_WIDTH = view.width, view.controlWidth, view.labelWidth
    local yCursor = view.yCursor

    local name = ResolveMember("name", root, appName, path, handler, arg, opt)
    if name == nil then name = arg end
    name = tostring(name)
    local desc = ResolveMember("desc", root, appName, path, handler, arg, opt)
    local disabled = ResolveMember("disabled", root, appName, path, handler, arg, opt)
    local t = opt.type

    -- Redraws the page after a control has COMMITTED a value, so the rest
    -- of the page catches up: a `disabled`/`hidden` function that depends
    -- on the value just written, a `name`/`values` that reads it, an entry
    -- the set itself added or removed.
    --
    -- AceConfigDialog does exactly this, from the same place -- the end of
    -- its ActivateControl -- and this library follows it, including which
    -- events count as a commit: everything immediately, EXCEPT `range`
    -- (only when the drag is released, never per stepped value) and
    -- `color` (only on the dialog's OK, never per preview). Both of those
    -- arrive here through the widgets' `onCommit`.
    --
    -- The cost is a full page rebuild per interaction, and this library
    -- builds fresh widgets on every render rather than pooling them.
    local function AfterCommit()
        RefreshView(view)
    end

    -- A value `validate` rejects (see ValidateValue) is not set. The page is
    -- redrawn with the control showing its `get` again -- an `input` keeps
    -- the rejected text in its box, so it can be corrected -- and the
    -- message in a line under the control (view.validationError, one per
    -- view, keyed by the option's path) until the control passes a value
    -- that is accepted, an input's Escape reverts it, or the view moves to
    -- another page.
    local errorKey = appName .. "\1" .. table.concat(path, "\1")
    local leafError = view.validationError
    if leafError and leafError.key ~= errorKey then leafError = nil end

    -- True when the value may be set; `values` as for ValidateValue.
    local function Accept(values)
        local message = ValidateValue(root, appName, path, handler, arg, opt, name, values)
        if message then
            view.validationError = {
                key = errorKey,
                pageId = view.currentPage and view.currentPage.id,
                values = values,
                message = message,
            }
            return false
        end
        if view.validationError and view.validationError.key == errorKey then
            view.validationError = nil
        end
        return true
    end

    -- Runs `commit` now or after the option's `confirm` dialog (see
    -- AskConfirm); `values` as for Accept.
    local function Confirm(values, commit)
        AskConfirm(root, appName, path, handler, arg, opt, name, desc, values, commit, view)
    end

    -- A range or color with a `confirm` asks once, for the value the user
    -- settled on (drag released, typed value entered, colour dialog OK),
    -- never for each stepped or previewed value: until then the value is
    -- only held here, not set.
    local asks = InheritedMember("confirm", root, path, opt)
    asks = asks ~= nil and asks ~= false

    -- Dimming the NAME is the fallback disabled cue, for the control types
    -- that have no way of showing the state on themselves. A type that
    -- greys out its own control (toggle) passes false and keeps its label
    -- at normal text colour, matching real ElvUI's config window.
    local function AddNameLabel(dimWhenDisabled)
        if dimWhenDisabled == nil then dimWhenDisabled = true end
        local label = CreateLabel(content, {
            color = (disabled and dimWhenDisabled) and THEME.textDim or THEME.text,
            inherits = "GameFontNormalSmall",
            justify = "LEFT",
            width = LABEL_WIDTH,
            height = ROW_HEIGHT,
        })
        if label then
            label:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -yCursor)
            label:SetText(name)
        end
        AddWidget(label)
        return label
    end

    if t == "header" then
        local title = CreateLabel(content, {
            color = THEME.accent,
            inherits = "GameFontNormal",
            justify = "LEFT",
            width = CONTENT_WIDTH,
            height = 18,
        })
        if title then
            title:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -yCursor)
            title:SetText(name)
        end
        AddWidget(title)
        local rule = CreateRule(content, { color = THEME.rule })
        rule:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -(yCursor + 20))
        rule:SetWidth(CONTENT_WIDTH)
        AddWidget(rule)
        yCursor = yCursor + HEADER_H

    elseif t == "description" then
        local descHeight = DescriptionHeight(name, CONTENT_WIDTH)
        local label = CreateLabel(content, {
            color = THEME.textDim,
            inherits = "GameFontNormalSmall",
            justify = "LEFT",
            width = CONTENT_WIDTH,
            height = descHeight,
            nonSpaceWrap = false,
        })
        if label then
            label:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -yCursor)
            label:SetText(name)
        end
        AddWidget(label)
        yCursor = yCursor + descHeight + ROW_GAP

    elseif t == "toggle" then
        local current = ResolveMember("get", root, appName, path, handler, arg, opt)
        AddNameLabel(false)
        local cb = CreateCheckbox(content, {
            value = current,
            disabled = disabled,
            onChange = function(v)
                if Accept({ v }) then
                    Confirm({ v }, function()
                        ResolveMember("set", root, appName, path, handler, arg, opt, v)
                    end)
                end
                AfterCommit()
            end,
        })
        cb:SetPoint("TOPLEFT", content, "TOPLEFT", LABEL_WIDTH + CONTROL_GAP, -yCursor + (ROW_HEIGHT - 16) / 2)
        if desc then AttachTooltip(cb.box, desc) end
        AddWidget(cb)
        yCursor = yCursor + ROW_HEIGHT + ROW_GAP

    elseif t == "input" then
        local current = ResolveMember("get", root, appName, path, handler, arg, opt)
        -- A multiline box always takes the full width with its name above
        -- it: several lines of text next to a one-line label reads as a
        -- misaligned mess, and AceConfigDialog lays it out the same way.
        local full = (opt.width == "full") or (opt.multiline and true or false)

        local function OnInputChange(v)
            if Accept({ v }) then
                Confirm({ v }, function()
                    ResolveMember("set", root, appName, path, handler, arg, opt, v)
                end)
            end
            AfterCommit()
        end

        local function OnInputEscape()
            if view.validationError and view.validationError.key == errorKey then
                view.validationError = nil
                AfterCommit()
            end
        end
        local rejectedText = leafError and leafError.values[1]

        if full then
            local label = CreateLabel(content, {
                color = THEME.text,
                inherits = "GameFontNormalSmall",
                justify = "LEFT",
                width = CONTENT_WIDTH,
                height = 16,
            })
            if label then
                label:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -yCursor)
                label:SetText(name)
            end
            AddWidget(label)
            yCursor = yCursor + 16

            local eb = CreateEditBox(content, {
                value = current,
                text = rejectedText,
                width = CONTENT_WIDTH,
                multiline = opt.multiline,
                onChange = OnInputChange,
                onEscape = OnInputEscape,
            })
            eb:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -yCursor)
            if desc then AttachTooltip(eb.box, desc) end
            AddWidget(eb)
            yCursor = yCursor + (eb.height or ROW_HEIGHT) + ROW_GAP
        else
            AddNameLabel()
            local eb = CreateEditBox(content, {
                value = current,
                text = rejectedText,
                width = CONTROL_WIDTH,
                onChange = OnInputChange,
                onEscape = OnInputEscape,
            })
            eb:SetPoint("TOPLEFT", content, "TOPLEFT", LABEL_WIDTH + CONTROL_GAP, -yCursor)
            if desc then AttachTooltip(eb.box, desc) end
            AddWidget(eb)
            yCursor = yCursor + ROW_HEIGHT + ROW_GAP
        end

    elseif t == "select" then
        local values = ResolveMember("values", root, appName, path, handler, arg, opt)
        local items = {}
        if type(values) == "table" then
            local k, v
            for k, v in pairs(values) do
                table.insert(items, { value = k, text = tostring(v) })
            end
            table.sort(items, function(a, b) return a.text < b.text end)
        end
        local current = ResolveMember("get", root, appName, path, handler, arg, opt)
        local full = (opt.width == "full")

        local function OnSelectChange(v)
            if Accept({ v }) then
                Confirm({ v }, function()
                    ResolveMember("set", root, appName, path, handler, arg, opt, v)
                end)
            end
            AfterCommit()
        end

        -- `dialogControl = "LSM30_Font"` / `"LSM30_Statusbar"` -- matches
        -- real ElvUI's/AceGUI's own actual field convention (a "select"
        -- type option table names a custom dialog control), so a real
        -- ElvUI option table ported verbatim would already carry the right
        -- hint. Resolves each item's LSM path ONCE here (not per-frame in
        -- CreateDropdown) and hands it to the dropdown as `previewPath`,
        -- which renders a live preview per row -- see CreateDropdown's own
        -- comment for the full "also doubles as a diagnostic" reasoning.
        --
        -- `"LSM30_Sound"` gives each row a play button instead. A sound
        -- item is looked up by its TEXT first, then its value, without the
        -- LSM default: the values may be keyed by LSM name (AceGUI's own
        -- convention) or by path with the name as text (WeakAuras'
        -- sound_types); an entry that is no LSM sound ("Custom") gets no
        -- button.
        local previewType = nil
        if opt.dialogControl == "LSM30_Font" then
            previewType = "font"
        elseif opt.dialogControl == "LSM30_Statusbar" then
            previewType = "statusbar"
        elseif opt.dialogControl == "LSM30_Sound" then
            previewType = "sound"
        end
        if previewType then
            local LSM = LibStub and LibStub("LibSharedMedia-3.0", true)
            if LSM then
                local j
                for j = 1, table.getn(items) do
                    if previewType == "sound" then
                        items[j].previewPath = LSM:Fetch("sound", items[j].text, true)
                            or LSM:Fetch("sound", items[j].value, true)
                    else
                        items[j].previewPath = LSM:Fetch(previewType, items[j].value)
                    end
                end
            end
        end

        if full then
            local label = CreateLabel(content, {
                color = THEME.text,
                inherits = "GameFontNormalSmall",
                justify = "LEFT",
                width = CONTENT_WIDTH,
                height = 16,
            })
            if label then
                label:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -yCursor)
                label:SetText(name)
            end
            AddWidget(label)
            yCursor = yCursor + 16

            local dd = CreateDropdown(content, {
                items = items,
                value = current,
                width = CONTENT_WIDTH,
                previewType = previewType,
                menuParent = view.menuParent,
                getScrollOffset = function() return view.offset end,
                onChange = OnSelectChange,
            })
            dd:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -yCursor)
            if desc then AttachTooltip(dd.button, desc) end
            AddWidget(dd)
            yCursor = yCursor + 24 + ROW_GAP
        else
            AddNameLabel()
            local dd = CreateDropdown(content, {
                items = items,
                value = current,
                width = CONTROL_WIDTH,
                previewType = previewType,
                menuParent = view.menuParent,
                getScrollOffset = function() return view.offset end,
                onChange = OnSelectChange,
            })
            dd:SetPoint("TOPLEFT", content, "TOPLEFT", LABEL_WIDTH + CONTROL_GAP, -yCursor)
            if desc then AttachTooltip(dd.button, desc) end
            AddWidget(dd)
            yCursor = yCursor + ROW_HEIGHT + ROW_GAP
        end

    elseif t == "multiselect" then
        -- One checkbox per `values` entry, under the option's name, packed
        -- into columns -- AceConfigDialog draws the same thing as an inline
        -- group of CheckBoxes. AceConfig's calling convention: get(info, key)
        -- reads one entry, set(info, key, checked) writes it. Entries are
        -- sorted by their text, as `select` sorts its menu. The multiselect
        -- form of `tristate` is not supported.
        local values = ResolveMember("values", root, appName, path, handler, arg, opt)
        local items = {}
        if type(values) == "table" then
            local k, v
            for k, v in pairs(values) do
                table.insert(items, { value = k, text = tostring(v) })
            end
            table.sort(items, function(a, b) return a.text < b.text end)
        end

        local label = CreateLabel(content, {
            color = disabled and THEME.textDim or THEME.text,
            inherits = "GameFontNormalSmall",
            justify = "LEFT",
            width = CONTENT_WIDTH,
            height = 16,
        })
        if label then
            label:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -yCursor)
            label:SetText(name)
        end
        AddWidget(label)
        yCursor = yCursor + 16

        -- Values written as texture escapes ("|Tpath:width:height|t", what
        -- ElvUI's E:TextureString builds) draw as a grid of picture buttons:
        -- the 1.12.1 client has no |T escape, so the text would show raw.
        -- The checked entry gets the accent border; a click sets the entry
        -- the way a checkbox click would.
        local images = table.getn(items) > 0
        local j
        for j = 1, table.getn(items) do
            local _, _, file, w = string.find(items[j].text, "^|T([^:|]+):?(%d*)")
            if file then
                items[j].image, items[j].imageSize = file, tonumber(w)
            else
                images = false
            end
        end

        if images then
            local size = items[1].imageSize or 32
            local cell = size + 8
            local perRow = math.max(1, math.floor(CONTENT_WIDTH / cell))
            for j = 1, table.getn(items) do
                local item = items[j]
                local index = j - 1
                local x = (index - math.floor(index / perRow) * perRow) * cell
                local y = yCursor + math.floor(index / perRow) * cell
                local checked = ResolveMember("get", root, appName, path, handler, arg, opt, item.value) and true or false
                local border = (checked and (disabled and THEME.accentDim or THEME.accent)) or (disabled and THEME.borderDim) or nil
                local button = CreateButton(content, {
                    text = "",
                    width = size + 6,
                    height = size + 6,
                    border = border,
                    hoverBorder = (checked or disabled) and border or nil,
                    onClick = function()
                        if disabled then return end
                        if Accept({ item.value, not checked }) then
                            Confirm({ item.value, not checked }, function()
                                ResolveMember("set", root, appName, path, handler, arg, opt, item.value, not checked)
                            end)
                        end
                        AfterCommit()
                    end,
                })
                local picture = button:CreateTexture(nil, "ARTWORK")
                picture:SetTexture(item.image)
                picture:SetPoint("TOPLEFT", button, "TOPLEFT", 3, -3)
                picture:SetPoint("BOTTOMRIGHT", button, "BOTTOMRIGHT", -3, 3)
                if disabled then picture:SetAlpha(0.4) end
                button:SetPoint("TOPLEFT", content, "TOPLEFT", x, -y)
                if desc then AttachTooltip(button, desc) end
                AddWidget(button)
            end
            view.yCursor = yCursor + math.ceil(table.getn(items) / perRow) * cell + ROW_GAP
            return
        end

        local columns = math.max(1, math.floor(CONTENT_WIDTH / MULTISELECT_COLUMN_WIDTH))
        local columnWidth = math.floor(CONTENT_WIDTH / columns)
        local column, row = 0, 1
        for j = 1, table.getn(items) do
            local item = items[j]
            column = column + 1
            if column > columns then
                column = 1
                row = row + 1
            end
            local x = (column - 1) * columnWidth
            local y = yCursor + (row - 1) * ROW_HEIGHT

            local cb = CreateCheckbox(content, {
                value = ResolveMember("get", root, appName, path, handler, arg, opt, item.value),
                disabled = disabled,
                onChange = function(v)
                    if Accept({ item.value, v }) then
                        Confirm({ item.value, v }, function()
                            ResolveMember("set", root, appName, path, handler, arg, opt, item.value, v)
                        end)
                    end
                    AfterCommit()
                end,
            })
            cb:SetPoint("TOPLEFT", content, "TOPLEFT", x, -y + (ROW_HEIGHT - 16) / 2)
            if desc then AttachTooltip(cb.box, desc) end
            AddWidget(cb)

            local itemLabel = CreateLabel(content, {
                color = THEME.text,
                inherits = "GameFontNormalSmall",
                justify = "LEFT",
                width = math.max(1, columnWidth - 16 - MULTISELECT_LABEL_GAP * 2),
                height = ROW_HEIGHT,
            })
            if itemLabel then
                itemLabel:SetPoint("TOPLEFT", content, "TOPLEFT", x + 16 + MULTISELECT_LABEL_GAP, -y)
                itemLabel:SetText(item.text)
            end
            AddWidget(itemLabel)
        end
        if table.getn(items) > 0 then
            yCursor = yCursor + row * ROW_HEIGHT
        end
        yCursor = yCursor + ROW_GAP

    elseif t == "range" then
        local current = ResolveMember("get", root, appName, path, handler, arg, opt)
        local pending
        AddNameLabel()
        local sl = CreateSlider(content, {
            min = opt.min,
            max = opt.max,
            softMin = opt.softMin,
            softMax = opt.softMax,
            step = opt.step,
            bigStep = opt.bigStep,
            isPercent = opt.isPercent,
            value = current,
            width = CONTROL_WIDTH,
            -- Validated per value, as AceConfigDialog does on the slider's
            -- OnValueChanged; a rejected step is not set, and the redraw on
            -- release shows the last accepted value with the message.
            onChange = function(v)
                if Accept({ v }) then
                    if asks then
                        pending = v
                    else
                        ResolveMember("set", root, appName, path, handler, arg, opt, v)
                    end
                end
            end,
            -- Deliberately NOT on onChange: that one fires for every
            -- stepped value the thumb passes through.
            onCommit = function()
                local value = pending
                pending = nil
                if value ~= nil and value ~= current then
                    Confirm({ value }, function()
                        ResolveMember("set", root, appName, path, handler, arg, opt, value)
                    end)
                end
                AfterCommit()
            end,
        })
        -- BUG FIXED (MINOR 7): CreateSlider's own editable-value box floats
        -- ABOVE its track (see CreateSlider) -- anchoring the track's own
        -- TOPLEFT directly at `-yCursor` (the row's own nominal top) let
        -- that box poke `sl.topOffset` px further up, into whatever
        -- rendered in the PREVIOUS row. Offsetting the anchor
        -- down by `sl.topOffset` keeps the whole assembly inside this
        -- row's own allocated space instead.
        sl:SetPoint("TOPLEFT", content, "TOPLEFT", LABEL_WIDTH + CONTROL_GAP, -(yCursor + (sl.topOffset or 0)))
        if desc then AttachTooltip(sl.track, desc) end
        AddWidget(sl)
        yCursor = yCursor + SLIDER_H + ROW_GAP

    elseif t == "color" then
        -- Invoked manually rather than through ResolveMember, because real
        -- AceConfig's "color" type has a wider calling convention than every
        -- other widget: get(info) returns r,g,b,a as MULTIPLE VALUES (not a
        -- table) and set(info, r,g,b,a) takes four extra args, while
        -- ResolveMember only forwards two.
        --
        -- The MEMBER still comes from InheritedMember, so a group-level
        -- get/set covers colour swatches too. Resolving `opt.get` directly
        -- here (as this did originally) would have left colour the one widget
        -- type that silently ignores its group's get/set -- a trap for any
        -- options table built on group-level inheritance.
        local getter = InheritedMember("get", root, path, opt)
        local setter = InheritedMember("set", root, path, opt)

        local info = BuildInfo(root, appName, path, handler, arg, opt)
        local r, g, b, a = 1, 1, 1, 1
        if type(getter) == "function" then
            r, g, b, a = getter(info)
        elseif type(getter) == "string" and handler and handler[getter] then
            r, g, b, a = handler[getter](handler, info)
        end
        if a == nil then a = 1 end

        local function SetColor(color)
            local setInfo = BuildInfo(root, appName, path, handler, arg, opt)
            if type(setter) == "function" then
                setter(setInfo, color.r, color.g, color.b, color.a)
            elseif type(setter) == "string" and handler and handler[setter] then
                handler[setter](handler, setInfo, color.r, color.g, color.b, color.a)
            end
        end

        -- With a `confirm`, the dialog's live preview is not set: the last
        -- previewed colour waits for OK. The dialog's Cancel reports the
        -- starting colour, which then asks nothing.
        local pending
        AddNameLabel()
        local cp = CreateColorPicker(content, {
            value = { r = r, g = g, b = b, a = a },
            hasAlpha = opt.hasAlpha,
            disabled = disabled,
            text = name,
            onChange = function(color)
                if not Accept({ color.r, color.g, color.b, color.a }) then return end
                if asks then
                    pending = color
                else
                    SetColor(color)
                end
            end,
            -- Deliberately NOT on onChange: that one fires continuously
            -- while a marker is dragged around the colour square.
            onCommit = function()
                local color = pending
                pending = nil
                if color and (color.r ~= r or color.g ~= g or color.b ~= b or color.a ~= a) then
                    Confirm({ color.r, color.g, color.b, color.a }, function()
                        SetColor(color)
                    end)
                end
                AfterCommit()
            end,
        })
        cp:SetPoint("TOPLEFT", content, "TOPLEFT", LABEL_WIDTH + CONTROL_GAP, -yCursor + (ROW_HEIGHT - 16) / 2)
        if desc then AttachTooltip(cp.swatch, desc) end
        AddWidget(cp)
        yCursor = yCursor + ROW_HEIGHT + ROW_GAP

    elseif t == "execute" then
        local btn = CreateButton(content, {
            text = name,
            width = CONTENT_WIDTH,
            height = 24,
            disabled = disabled,
            onClick = function()
                -- Presence checked through InheritedMember, not `opt.func`:
                -- `func` is inheritable, so a button relying on its group's
                -- func would otherwise fall through to the `set` branch and
                -- write `true` into a DB field named after the button.
                Confirm({}, function()
                    if InheritedMember("func", root, path, opt) ~= nil then
                        ResolveMember("func", root, appName, path, handler, arg, opt)
                    else
                        ResolveMember("set", root, appName, path, handler, arg, opt, true)
                    end
                end)

                -- A button exists to CHANGE something, and the values
                -- around it were read once, at render time. Without this
                -- the change is invisible: an `execute` that fills in a
                -- text field (ElvUI's "Generate Export"), flips a related
                -- toggle or unlocks a `disabled` control left every other
                -- widget on the page showing its pre-click value until
                -- the page was navigated away from and back.
                -- Re-rendering from inside a button's own onClick is the
                -- same thing a tab click already does (see
                -- RenderTabStrip) -- the widgets are recreated, not
                -- mutated, so the button running this line is gone by
                -- the time the handler returns, which is safe as long as
                -- nothing touches it afterwards.
                -- Called WITHOUT a `if RefreshView then` guard on
                -- purpose: such a guard turns a wrongly-ordered forward
                -- declaration into a dead button with no error at all,
                -- which is exactly how this line failed once already.
                RefreshView(view)
            end,
        })
        btn:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -yCursor)
        if desc then AttachTooltip(btn, desc) end
        AddWidget(btn)
        yCursor = yCursor + 24 + ROW_GAP
    end

    -- The message line under a control whose last value was rejected.
    if leafError and t ~= "execute" then
        local label = CreateLabel(content, {
            color = THEME.error,
            inherits = "GameFontNormalSmall",
            justify = "LEFT",
            width = CONTENT_WIDTH,
            height = DESC_H,
            nonSpaceWrap = false,
        })
        if label then
            label:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -yCursor)
            label:SetText(leafError.message)
        end
        AddWidget(label)
        yCursor = yCursor + DESC_H + ROW_GAP
    end

    view.yCursor = yCursor
end

local TAB_HEIGHT = ROW_HEIGHT
local TAB_GAP = 4
local TAB_MAX_WIDTH = 140

-- Horizontal breathing room around a tab's own label, and the smallest a
-- tab is ever drawn regardless of how short its name is.
local TAB_PADDING = 18
local TAB_MIN_WIDTH = 40

-- Measures a string in the same font the tab buttons use (CreateButton's
-- label inherits GameFontNormal), via a single throwaway FontString kept
-- around for the life of the session.
--
-- GetStringWidth is documented on Unreal Azeroth
-- (UnrealAzeroth_LuaAPI/en/widgets/FontString.md) and returns the
-- UNWRAPPED natural width, which is exactly what tab packing needs.
-- Falls back to a crude per-character estimate if it ever returns
-- nothing usable -- a slightly-off tab width is a cosmetic problem, a nil
-- here would be a layout crash.
local measureFontString
local function MeasureTextWidth(text)
    text = text or ""
    if not measureFontString then
        local host = panel or UIParent
        local ok, fs = pcall(host.CreateFontString, host, nil, "ARTWORK", "GameFontNormal")
        if ok and fs then
            -- Anchored, alpha'd to zero AND hidden. It exists only to be
            -- measured and must never draw -- and an UNANCHORED region has
            -- no defined place to not-draw in, which on this client is not
            -- a risk worth taking. Measurement itself is unaffected:
            -- GetStringWidth reports the natural, unwrapped text width
            -- regardless of visibility or placement.
            pcall(fs.SetPoint, fs, "TOPLEFT", host, "TOPLEFT", 0, 0)
            pcall(fs.SetAlpha, fs, 0)
            pcall(fs.Hide, fs)
            measureFontString = fs
        end
    end
    if measureFontString then
        pcall(measureFontString.SetText, measureFontString, text)
        local ok, width = pcall(measureFontString.GetStringWidth, measureFontString)
        if ok and type(width) == "number" and width > 0 then return width end
    end
    return string.len(text) * 7
end

-- Forward declarations: RenderGroup and RenderTabStrip are mutually
-- recursive (a childGroups="tab" group's selected tab is itself rendered
-- via RenderGroup, which may itself be another childGroups="tab" group --
-- this is exactly how real ElvUI's Maps.lua nests: Maps -> [World Map,
-- Minimap] tabs, then Minimap's OWN args are themselves a second
-- childGroups="tab" layer -> [General, Location Text, Reset Zoom, Icons]).
-- RenderContent is ALSO forward-declared here even though it has no direct
-- recursive relationship with the other two -- a tab button's OnClick
-- closure (built inside RenderTabStrip, see below) calls it, and that
-- closure is compiled before `local function RenderContent` would
-- otherwise be in scope; without this, the closure would resolve
-- `RenderContent` as an unset GLOBAL instead of the local, and clicking
-- any tab would error.
local RenderGroup
local RenderTabStrip
local RenderContent

-- Forward-declared so a TAB CLICK can recompute the scroll extent, the
-- same way navigating to a page does -- see RenderTabStrip's onClick.
-- Assigned further down, next to the rest of the content-scroll state.
local FinishContentScroll

-- inInlineContext: true once we're already rendering inside an inline
-- group's content. Real AceConfigDialog-3.0's documented Tree-group rule
-- (see the "Group Types" comment near the top of the real
-- AceConfigDialog-3.0.lua): "When a group is displayed inline, all
-- descendants will also be inline members of the group" -- i.e. inline-ness
-- is inherited by every descendant regardless of their OWN inline field,
-- not just checked group-by-group. A nested group can only become its own
-- sidebar tree page while no inline ancestor is already forcing it inline.
--
-- catName threads through purely so tab-state (lib.tabState, see
-- RenderTabStrip) can be keyed the same way pages already are
-- (BuildPageId(appName, catName, path)) -- has no bearing on inline/tree
-- logic itself.
RenderGroup = function(group, path, handler, root, appName, inInlineContext, catName)
    local args = group.args
    if type(args) ~= "table" then return end

    local keys = {}
    local k
    for k in pairs(args) do
        table.insert(keys, k)
    end
    SortOptionKeys(keys, args, root, appName, path, handler)

    -- Populated when this group itself is childGroups="tab" -- its non-
    -- inline group-type children are collected here instead of being
    -- rendered inline OR left for the sidebar tree, then rendered as one
    -- tab strip block after the rest of this group's own content (leaf
    -- args + inline children), matching real AceConfigDialog's own
    -- "FeedOptions then add the Group Control" ordering.
    local isTabGroup = (EffectiveChildGroups(group) == "tab") and not inInlineContext
    local tabChildren = {}

    local i
    for i = 1, table.getn(keys) do
        local key = keys[i]
        local opt = args[key]
        if type(opt) == "table" then
            local newPath = NewPath(path, key)
            local newHandler = opt.handler or handler
            if opt.type == "group" then
                if inInlineContext or EffectiveInline(opt) then
                    -- Rendered as a section header on THIS page, then its
                    -- children; a hidden one not at all (its children
                    -- inherit the hidden, the header has to check it).
                    if IsVisibleGroup(opt, root, appName, newPath, newHandler, key) then
                        local title = CreateLabel(V.content, {
                            color = THEME.accent,
                            inherits = "GameFontNormal",
                            justify = "LEFT",
                            width = V.width,
                            height = 18,
                        })
                        if title then
                            title:SetPoint("TOPLEFT", V.content, "TOPLEFT", 0, -V.yCursor)
                            title:SetText(ResolveMember("name", root, appName, newPath, newHandler, key, opt) or key)
                        end
                        AddWidget(title)
                        local rule = CreateRule(V.content, { color = THEME.rule })
                        rule:SetPoint("TOPLEFT", V.content, "TOPLEFT", 0, -(V.yCursor + 20))
                        rule:SetWidth(V.width)
                        AddWidget(rule)
                        V.yCursor = V.yCursor + HEADER_H

                        RenderGroup(opt, newPath, newHandler, root, appName, true, catName)
                    end
                elseif isTabGroup and IsVisibleGroup(opt, root, appName, newPath, newHandler, key) then
                    table.insert(tabChildren, {
                        key = key,
                        opt = opt,
                        path = newPath,
                        handler = newHandler,
                        displayName = tostring(ResolveMember("name", root, appName, newPath, newHandler, key, opt) or key),
                    })
                end
                -- Otherwise: its own sidebar tree page (see
                -- CollectChildPages/BuildVisibleRows) -- not rendered here.
            else
                RenderLeaf(opt, key, newPath, newHandler, root, appName)
            end
        end
    end

    if isTabGroup and table.getn(tabChildren) > 0 then
        RenderTabStrip(group, tabChildren, path, root, appName, catName)
    end
end

-- Renders the tab-button row for a childGroups="tab" group, then the
-- currently selected tab's own content (recursing back into RenderGroup --
-- itself possibly ANOTHER childGroups="tab" group, see the note above).
-- Selection persists in lib.tabState, keyed by this GROUP's own path (not
-- the child's) so it round-trips correctly across re-renders/navigation.
RenderTabStrip = function(group, tabChildren, path, root, appName, catName)
    local view = V
    local content = view.content
    local CONTENT_WIDTH = view.width
    local numTabs = table.getn(tabChildren)
    local groupId = BuildPageId(appName, catName, path)

    local selectedKey = lib.tabState[groupId]
    local selectedTab
    local i
    for i = 1, numTabs do
        if tabChildren[i].key == selectedKey then selectedTab = tabChildren[i] end
    end
    if not selectedTab then
        selectedTab = tabChildren[1]
        lib.tabState[groupId] = selectedTab.key
    end

    -- MULTI-ROW, TEXT-MEASURED TAB LAYOUT.
    --
    -- This used to divide CONTENT_WIDTH evenly by the tab count and cram
    -- every tab onto ONE row. With a handful of tabs that is fine; with
    -- 12 (UnitFrames' per-unit General/Colors/Health/Power/Name/Portrait/
    -- icons/auras set) each tab got ~37px and the labels were cut down to
    -- one to three characters, forcing a click through every tab just to
    -- tell which one was which.
    --
    -- Now every tab is measured at its FULL label width and rows are
    -- filled greedily, wrapping to a new row when the next tab no longer
    -- fits -- so a label is never truncated, however many tabs there are.
    -- Each row is then JUSTIFIED: its leftover space is shared equally
    -- between that row's tabs so the row ends flush with the content
    -- width, with a per-tab TAB_MAX_WIDTH ceiling that stops a row of two
    -- short tabs from being stretched into two enormous slabs.
    local widths = {}
    for i = 1, numTabs do
        local w = MeasureTextWidth(tabChildren[i].displayName) + TAB_PADDING
        if w < TAB_MIN_WIDTH then w = TAB_MIN_WIDTH end
        if w > CONTENT_WIDTH then w = CONTENT_WIDTH end
        widths[i] = w
    end

    -- Greedy row packing. `used` is the sum of the row's tab widths, gaps
    -- excluded; a row always keeps at least one tab even if that single
    -- tab is wider than the content area (clamped above, so it can't be).
    local rows = {}
    local rowFirst = 1
    local used = 0
    for i = 1, numTabs do
        local count = i - rowFirst + 1
        local needed = used + widths[i] + (count - 1) * TAB_GAP
        if count > 1 and needed > CONTENT_WIDTH then
            table.insert(rows, { first = rowFirst, last = i - 1, used = used })
            rowFirst = i
            used = widths[i]
        else
            used = used + widths[i]
        end
    end
    table.insert(rows, { first = rowFirst, last = numTabs, used = used })

    -- Justify each row: spread the slack across its tabs, capped so no
    -- single tab grows past TAB_MAX_WIDTH. The remainder from the integer
    -- division goes to the row's last tab, so the row's right edge lands
    -- exactly where it should instead of drifting a pixel or two.
    local numRows = table.getn(rows)
    for i = 1, numRows do
        local row = rows[i]
        local count = row.last - row.first + 1
        local slack = CONTENT_WIDTH - row.used - (count - 1) * TAB_GAP
        if slack > 0 then
            local extra = math.floor(slack / count)
            local j
            local given = 0
            for j = row.first, row.last do
                local room = TAB_MAX_WIDTH - widths[j]
                if room < 0 then room = 0 end
                local add = extra
                if add > room then add = room end
                widths[j] = widths[j] + add
                given = given + add
            end
            -- Whatever the per-tab cap left unused goes to the last tab,
            -- still respecting its own ceiling.
            local leftover = slack - given
            if leftover > 0 then
                local room = TAB_MAX_WIDTH - widths[row.last]
                if room < 0 then room = 0 end
                if leftover > room then leftover = room end
                widths[row.last] = widths[row.last] + leftover
            end
        end
    end

    local rowOfTab = {}
    for i = 1, numRows do
        local j
        for j = rows[i].first, rows[i].last do
            rowOfTab[j] = i
        end
    end

    local tabX = 0
    local currentRow = 1
    for i = 1, numTabs do
        if rowOfTab[i] ~= currentRow then
            currentRow = rowOfTab[i]
            tabX = 0
        end
        local tabWidth = widths[i]
        local tabY = view.yCursor + (currentRow - 1) * (TAB_HEIGHT + TAB_GAP)
        local t = tabChildren[i]
        local isSelected = (t.key == selectedTab.key)
        -- background/border/textColor passed straight into CreateButton
        -- (rather than SetBackgroundColor/SetBorderColor afterward) so the
        -- OnEnter/OnLeave hover handlers -- which revert to whatever
        -- `options.border` was at CREATION time -- revert to the CORRECT
        -- (selected vs. not) color instead of always falling back to
        -- THEME.border. Safe to rely on creation-time-only styling here
        -- because tab buttons are fully recreated every render (unlike
        -- pooled sidebar rows), so there's no stale-selection risk.
        local btn = CreateButton(content, {
            text = t.displayName,
            width = tabWidth,
            height = TAB_HEIGHT,
            background = isSelected and THEME.accentFill or THEME.backdrop,
            border = isSelected and THEME.accent or THEME.border,
            textColor = isSelected and THEME.accent or THEME.text,
            onClick = function()
                lib.tabState[groupId] = t.key
                V = view
                if view.currentPage then
                    RenderContent(view.currentPage)
                    -- BUG FIXED (MINOR 11): a tab click re-rendered the
                    -- content but never recomputed the SCROLL EXTENT --
                    -- only SelectPage (sidebar navigation) called
                    -- FinishContentScroll. So `content`'s height and
                    -- `contentMaxOffset` still described whichever tab
                    -- happened to be open when the page was entered: a
                    -- taller tab's options ran off the bottom of the
                    -- panel with the up/down scroll buttons still hidden
                    -- (contentMaxOffset stuck at 0), and the mouse wheel
                    -- had nothing to scroll either: the scrollbar stayed
                    -- hidden while the content visibly overflowed it.
                    --
                    -- Long-standing bug, but the multi-row tab strip
                    -- landing in this same version is what made it
                    -- routine: a wrapped strip is two or three rows tall
                    -- instead of one, so pages that used to just fit now
                    -- overflow.
                    if FinishContentScroll then FinishContentScroll() end
                end
            end,
        })
        btn:SetPoint("TOPLEFT", content, "TOPLEFT", tabX, -tabY)
        AddWidget(btn)
        tabX = tabX + tabWidth + TAB_GAP
    end
    view.yCursor = view.yCursor + numRows * TAB_HEIGHT + (numRows - 1) * TAB_GAP + ROW_GAP

    local rule = CreateRule(content, { color = THEME.rule })
    rule:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -view.yCursor)
    rule:SetWidth(CONTENT_WIDTH)
    AddWidget(rule)
    view.yCursor = view.yCursor + ROW_GAP

    RenderGroup(selectedTab.opt, selectedTab.path, selectedTab.handler, root, appName, false, catName)
end

-- page: { group, path, handler, root, appName, displayName, id, depth,
-- children, catName } -- see BuildRootPage/CollectChildPages below.
-- Renders into the current view.
RenderContent = function(page)
    local view = V

    -- An edit box that still has the focus commits before the page it is
    -- on is torn down: on Unreal Azeroth hiding a focused EditBox does not
    -- take the focus away, so its OnEditFocusLost -- which is what commits
    -- -- would never run, and whatever was typed would be lost when the page
    -- is replaced (a tab or page switch without Enter first). The commit may
    -- redraw a view of its own, so `V` is put back afterwards.
    if focusedEditBox then
        local box = focusedEditBox
        focusedEditBox = nil
        pcall(box.ClearFocus, box)
        V = view
    end

    local content = view.content
    -- A rejected value (see ValidateValue) belongs to the page it was
    -- entered on; any other page starts without its message.
    if view.validationError and view.validationError.pageId ~= page.id then
        view.validationError = nil
    end
    view.currentPage = page
    ClearContent()
    view.yCursor = 0

    -- An embedded view leaves the title to its host, which has its own
    -- header around the frame it gave this library.
    if view.showTitle then
        local title = CreateLabel(content, {
            color = THEME.text,
            inherits = "GameFontNormal",
            justify = "LEFT",
            width = view.width,
            height = 22,
        })
        if title then
            title:SetPoint("TOPLEFT", content, "TOPLEFT", 0, 0)
            title:SetText(page.displayName)
        end
        AddWidget(title)

        local rule = CreateRule(content, { color = THEME.accent })
        rule:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -24)
        rule:SetWidth(view.width)
        AddWidget(rule)

        view.yCursor = 34
    end

    RenderGroup(page.group, page.path, page.handler, page.root, page.appName, false, page.catName)
end

-- Walks group.args looking for non-inline "type=group" entries, which become
-- separate tree pages instead of inline content. Recurses THROUGH inline
-- groups (their args are flattened onto this same page, exactly like
-- RenderGroup does), so a non-inline group nested inside an inline group is
-- still found and still becomes its own page.
local function CollectChildPages(page)
    local children = {}

    -- inInlineContext: see the matching note on RenderGroup above -- must
    -- stay in lockstep with it, since this is what decides which groups
    -- RenderGroup will find already-consumed-as-inline vs. still needing
    -- their own page.
    local function Walk(group, path, handler, inInlineContext)
        local args = group.args
        if type(args) ~= "table" then return end

        local keys = {}
        local k
        for k in pairs(args) do
            table.insert(keys, k)
        end
        SortOptionKeys(keys, args, page.root, page.appName, path, handler)

        local isTabGroup = (EffectiveChildGroups(group) == "tab") and not inInlineContext

        local i
        for i = 1, table.getn(keys) do
            local key = keys[i]
            local opt = args[key]
            if type(opt) == "table" and opt.type == "group" then
                local newPath = NewPath(path, key)
                local newHandler = opt.handler or handler
                if inInlineContext or EffectiveInline(opt) then
                    Walk(opt, newPath, newHandler, true)
                elseif isTabGroup and IsVisibleGroup(opt, page.root, page.appName, newPath, newHandler, key) then
                    -- Tab child of a childGroups="tab" group: NOT its own
                    -- sidebar row (RenderGroup/RenderTabStrip renders it as
                    -- a tab on the SAME page instead) -- but still walk
                    -- INTO it, so a group nested deeper still surfaces as
                    -- a normal sidebar row. Real AceConfigDialog instead
                    -- gives a tab pane its own embedded nested-tree widget
                    -- for that case; LibConfig-1.0 has no such widget, so
                    -- this promotes it to the single global sidebar
                    -- (indented) instead -- browsable either way, just not
                    -- a pixel-perfect match of where it visually lives.
                    Walk(opt, newPath, newHandler, false)
                elseif IsVisibleGroup(opt, page.root, page.appName, newPath, newHandler, key) then
                    table.insert(children, {
                        id = BuildPageId(page.appName, page.catName, newPath),
                        appName = page.appName,
                        catName = page.catName,
                        group = opt,
                        path = newPath,
                        handler = newHandler,
                        root = page.root,
                        depth = page.depth + 1,
                        parent = page,
                        displayName = tostring(ResolveMember("name", page.root, page.appName, newPath, newHandler, key, opt) or key),
                        children = {},
                    })
                end
            end
        end
    end

    Walk(page.group, page.path, page.handler, false)
    return children
end

local function BuildRootPage(cat)
    return {
        id = BuildPageId(cat.appName, cat.name, {}),
        appName = cat.appName,
        catName = cat.name,
        group = cat.table,
        path = {},
        handler = cat.table.handler,
        root = cat.table,
        depth = 0,
        parent = nil,
        displayName = (cat.table.name ~= nil and tostring(cat.table.name)) or cat.name,
        children = {},
    }
end

-- Appends page, then (if it has children AND is expanded) its children,
-- depth-first, into rows -- the flattened list RenderSidebar draws.
local function AppendPageRows(rows, page)
    table.insert(rows, page)
    local children = CollectChildPages(page)
    page.children = children
    if table.getn(children) > 0 and lib.expandState[page.id] then
        local j
        for j = 1, table.getn(children) do
            AppendPageRows(rows, children[j])
        end
    end
end

-- Sort key of a root category: its name without colour codes, ignoring case.
local function CategorySortKey(cat)
    local key = string.gsub(cat.name, "|c%x%x%x%x%x%x%x%x", "")
    key = string.gsub(key, "|r", "")
    return string.lower(key)
end

-- Root categories are listed alphabetically, like the AddOns tab of the
-- native Interface Options, not in registration order: addons register at
-- different points of their load (file load, ADDON_LOADED, PLAYER_LOGIN),
-- and Unreal Azeroth fires ADDON_LOADED later than the 1.12.1 client, so
-- registration order differs between the two clients.
local function SortedCategories()
    local list = {}
    local i
    for i = 1, table.getn(lib.categories) do
        list[i] = lib.categories[i]
    end
    table.sort(list, function(a, b)
        local ka, kb = CategorySortKey(a), CategorySortKey(b)
        if ka ~= kb then return ka < kb end
        return a.appName < b.appName
    end)
    return list
end

local function BuildVisibleRows()
    local rows = {}
    local categories = SortedCategories()
    local i
    for i = 1, table.getn(categories) do
        local cat = categories[i]
        if cat.table then
            AppendPageRows(rows, BuildRootPage(cat))
        end
    end
    return rows
end

local function StyleRow(row, text, selected)
    if row.label then
        row.label:SetText(text)
        SetTextColor(row.label, selected and THEME.accent or THEME.text)
    end
    if selected then
        SetBackgroundColor(row, THEME.accentFill)
        SetBorderColor(row, THEME.accent)
    else
        SetBackgroundColor(row, THEME.backdrop)
        SetBorderColor(row, THEME.border)
    end
end

-- Sidebar rows are pooled for the life of the window, so lib:SetTheme
-- repaints them (see "Theme tracking").
local function CreateSidebarRow(index)
    themeTracking = themeTracking + 1
    local row = CreateButton(sidebar, {
        name = "LibConfigRow" .. index,
        text = "",
        width = SIDEBAR_WIDTH - 12,
        height = ROW_HEIGHT,
    })
    if row.label then
        row.label:ClearAllPoints()
        row.label:SetPoint("LEFT", row, "LEFT", 10, BUTTON_LABEL_OFFSET_Y)
        pcall(row.label.SetWidth, row.label, SIDEBAR_WIDTH - 24)
        pcall(row.label.SetJustifyH, row.label, "LEFT")
    end

    -- Separate hit-target for expand/collapse only. The row itself always
    -- just navigates (see RenderSidebar) -- a combined toggle-on-select
    -- used to collapse a parent's children out from under you the moment
    -- you clicked back to it to look at its own page.
    local toggle = CreateButton(row, {
        name = "LibConfigRowToggle" .. index,
        text = "+",
        width = 16,
        height = ROW_HEIGHT - 4,
    })
    pcall(toggle.EnableMouse, toggle, true)
    local okLevel, level = pcall(row.GetFrameLevel, row)
    if okLevel and tonumber(level) then
        pcall(toggle.SetFrameLevel, toggle, tonumber(level) + 1)
    end
    row.toggle = toggle

    sidebarRows[index] = row
    themeTracking = themeTracking - 1
    return row
end

-- Pixels of left-indent per tree depth. Not pixel-perfect AceConfigDialog
-- parity -- just enough to read as nesting.
local SIDEBAR_INDENT = 14

-- Vertical padding above the first sidebar row and below the last.
local SIDEBAR_PAD = 8
local SIDEBAR_ROW_STRIDE = ROW_HEIGHT + 2

local function RenderSidebar()
    if not sidebar then return end
    local rows = BuildVisibleRows()
    local numRows = table.getn(rows)

    -- SCROLLING (MINOR 11). The sidebar is a plain Frame with hand-placed
    -- rows, not a ScrollFrame, so nothing clips it: once the tree is
    -- expanded far enough the rows simply ran off the bottom of the panel,
    -- with the overflow clearly visible past the sidebar's edge. Rows
    -- outside the visible band are therefore HIDDEN explicitly, exactly
    -- like the dropdown menu's own hand-placed rows.
    -- Scrolls in WHOLE ROWS, and only ever shows rows that fit ENTIRELY.
    -- The first attempt scrolled by pixels and hid a row once its TOP left
    -- the view, which let the last row hang past the sidebar's bottom edge
    -- by up to a row's height -- visible as rows drawn outside the panel.
    -- Sizing the band to exactly N items and quantising the offset avoids
    -- that, and also means a row is never sliced in half mid-scroll.
    local viewHeight = (FrameHeight(sidebar) or 0) - SIDEBAR_PAD * 2
    if viewHeight < 0 then viewHeight = 0 end

    local maxVisible = math.floor(viewHeight / SIDEBAR_ROW_STRIDE)
    if maxVisible < 1 then maxVisible = 1 end

    local hiddenRows = numRows - maxVisible
    if hiddenRows < 0 then hiddenRows = 0 end
    local maxOffset = hiddenRows * SIDEBAR_ROW_STRIDE

    if sidebarOffset > maxOffset then sidebarOffset = maxOffset end
    if sidebarOffset < 0 then sidebarOffset = 0 end
    -- Snap to a whole row, so the band always starts on a row boundary.
    sidebarOffset = math.floor(sidebarOffset / SIDEBAR_ROW_STRIDE + 0.5) * SIDEBAR_ROW_STRIDE
    if sidebarOffset > maxOffset then sidebarOffset = maxOffset end

    local firstVisible = math.floor(sidebarOffset / SIDEBAR_ROW_STRIDE) + 1
    local lastVisible = firstVisible + maxVisible - 1
    local totalHeight = numRows * SIDEBAR_ROW_STRIDE

    -- The scrollbar lives INSIDE the sidebar's own width (there is only a
    -- MARGIN-wide gap to the content area, too narrow for it), so the rows
    -- give up that much width -- but only while it is actually shown.
    local scrollGutter = 0
    if maxOffset > 0 then scrollGutter = SCROLLBAR_GUTTER end

    if sidebarScrollBar then
        if maxOffset > 0 then
            sidebarScrollBar.SetShown(true)
            local ratio = 1
            if totalHeight > 0 then ratio = viewHeight / totalHeight end
            sidebarScrollBar.SetRange(maxOffset, ratio)
            sidebarScrollBar.SetValue(sidebarOffset)
        else
            sidebarScrollBar.SetShown(false)
        end
    end

    local i
    for i = 1, numRows do
        local page = rows[i]
        local row = sidebarRows[i] or CreateSidebarRow(i)
        local indent = page.depth * SIDEBAR_INDENT
        local hasChildren = table.getn(page.children) > 0

        -- Measured DOWN from the top of the row area (positive = down);
        -- the SetPoint below negates it back into WoW's convention.
        local rowTop = (i - 1) * SIDEBAR_ROW_STRIDE - sidebarOffset

        row:ClearAllPoints()
        row:SetPoint("TOPLEFT", sidebar, "TOPLEFT", 6 + indent, -SIDEBAR_PAD - rowTop)
        pcall(row.SetWidth, row, SIDEBAR_WIDTH - 12 - indent - scrollGutter)

        local labelLeft = 10
        if row.toggle then
            if hasChildren then
                pcall(row.toggle.ClearAllPoints, row.toggle)
                pcall(row.toggle.SetPoint, row.toggle, "LEFT", row, "LEFT", 2, 0)
                row.toggle:Show()
                -- ElvUI's own PlusMinusButton sprite when the consumer
                -- registered artwork (see SetMedia), plain "+"/"-" text
                -- otherwise.
                SetButtonGlyph(row.toggle, lib.expandState[page.id] and "MINUS" or "PLUS")
                labelLeft = 20
            else
                row.toggle:Hide()
            end
            -- Rebound every render against the current `page` -- toggling
            -- only ever flips expandState and re-renders; it never selects,
            -- so it can never collapse (or navigate away from) whatever
            -- page you're currently looking at.
            row.toggle:SetScript("OnClick", function()
                lib.expandState[page.id] = not lib.expandState[page.id]
                RenderSidebar()
            end)
        end

        if row.label then
            pcall(row.label.ClearAllPoints, row.label)
            pcall(row.label.SetPoint, row.label, "LEFT", row, "LEFT", labelLeft, BUTTON_LABEL_OFFSET_Y)
            pcall(row.label.SetWidth, row.label, SIDEBAR_WIDTH - indent - labelLeft - 14 - scrollGutter)
        end

        -- Always just navigates. Never touches expandState -- see the note
        -- on row.toggle above for why a combined toggle-on-select bit us.
        row:SetScript("OnClick", function()
            SelectPage(page)
        end)

        local selected = (activePageId == page.id)
        StyleRow(row, page.displayName, selected)

        -- Outside the band of whole rows that fits: hide it outright
        -- rather than let it draw past the sidebar (nothing clips a plain
        -- Frame).
        if i < firstVisible or i > lastVisible then
            row:Hide()
            if row.label then row.label:Hide() end
            if row.toggle then row.toggle:Hide() end
        else
            row:Show()
            if row.label then row.label:Show() end
        end
    end
    for i = numRows + 1, table.getn(sidebarRows) do
        local row = sidebarRows[i]
        row:Hide()
        if row.label then row.label:Hide() end
        if row.toggle then row.toggle:Hide() end
    end
end

-- The scroll functions below work on the current view.
local function ScrollContentBy(delta)
    if not V.contentScroll then return end

    -- Close any open dropdown first (MINOR 11). Its popup menu is
    -- positioned once, at open time, against the scroll amount current at
    -- that moment (see AnchorMenuToButton in CreateDropdown) -- scrolling
    -- underneath an open menu would leave it stranded away from its own
    -- button. Closing is both simpler and better behaved than trying to
    -- keep a floating menu glued to a moving button.
    if activeDropdown then
        activeDropdown.SetOpen(false)
    end

    SetContentScroll(V.offset + delta, true)
end

-- Applies an ABSOLUTE scroll offset. `fromWheel` distinguishes the two
-- callers: the mouse wheel / arrow buttons ask for a new offset and the
-- scrollbar thumb has to be moved to match, whereas the thumb ITSELF is
-- already where the user dragged it and must not be repositioned
-- mid-drag (see CreateScrollBar for why that breaks dragging on this
-- client).
-- The value handed to `contentScroll:SetVerticalScroll` for a wanted on-screen
-- scroll of `offset`.
--
-- Unreal Azeroth draws a plain ScrollFrame (no nested slider) scrolled by
-- `value + (child height - frame height)` for any NON-ZERO value, and not
-- scrolled at all for exactly 0. Measured on this panel, content 680 / frame
-- 488: 0 shows the page top, 1 the page end, -150 about 42 down; its
-- GetVerticalScrollRange reports the full child height (680). So the wanted
-- offset is shifted down by the overflow, and the one wanted offset that would
-- map to exactly 0 -- the very bottom of the page -- is nudged off it.
-- Real 1.12.1 draws the value as given.
local function ScrollFrameValue(offset)
    if offset <= 0 or not (DetectUA and DetectUA()) then return offset end
    local value = offset - V.maxOffset
    if value == 0 then value = -0.01 end
    return value
end

SetContentScroll = function(offset, syncThumb)
    local contentScroll = V.contentScroll
    if not contentScroll then return end

    offset = tonumber(offset) or 0
    if offset < 0 then offset = 0 end
    if offset > V.maxOffset then offset = V.maxOffset end
    V.offset = offset
    pcall(contentScroll.SetVerticalScroll, contentScroll, ScrollFrameValue(V.offset))

    if syncThumb and V.scrollBar then
        V.scrollBar.SetValue(V.offset)
    end
end

FinishContentScroll = function() -- forward-declared local, assigned here
    local contentScroll, content, scrollBar = V.contentScroll, V.content, V.scrollBar
    if not contentScroll or not content then return end
    content:SetHeight(V.yCursor + 8)
    pcall(contentScroll.UpdateScrollChildRect, contentScroll)
    pcall(contentScroll.SetVerticalScroll, contentScroll, 0)
    V.offset = 0
    local ch = content:GetHeight() or 0
    local sh = FrameHeight(contentScroll) or 0
    V.maxOffset = ch - sh
    if V.maxOffset < 0 then V.maxOffset = 0 end

    if scrollBar then
        if V.maxOffset > 0 then
            scrollBar.SetShown(true)
            -- Thumb length = how much of the content is visible, so its
            -- size tells you how long the page is at a glance.
            local ratio = 1
            if ch > 0 then ratio = sh / ch end
            scrollBar.SetRange(V.maxOffset, ratio)
            scrollBar.SetValue(0)
        else
            scrollBar.SetShown(false)
        end
    end
end

-- Is this page's group still where it was when the page was built? A
-- refresh can happen right after the options table itself changed -- an
-- option's own Delete button removing the group it lives in is the normal
-- case -- and the page table holds a DIRECT reference to a group that may
-- by then be an orphan. Rendering that orphan would run its get/set
-- closures against data the addon has already thrown away.
local function PageStillExists(page)
    local group = page.root
    local i
    for i = 1, table.getn(page.path) do
        local args = group and group.args
        group = (type(args) == "table") and args[page.path[i]] or nil
        if type(group) ~= "table" then return false end
    end
    return group == page.group
end

RefreshView = function(view) -- forward-declared local, assigned here
    if not view.currentPage or view.refreshing then return end

    -- Re-entrancy guard: re-rendering hides the widgets that are running
    -- right now, and hiding a focused EditBox fires its focus-lost
    -- handler, which commits a value, which can land back here.
    view.refreshing = true
    V = view

    -- An embedded view rebuilds its page from the registry (see lib:Embed).
    -- Otherwise walk up to the nearest page that still exists (see
    -- PageStillExists): the parent chain was built by the same walk that
    -- produced this page, so an ancestor is only ever missing if it was
    -- deleted too.
    local page
    if view.resolvePage then
        page = view.resolvePage()
    else
        page = view.currentPage
        while page and not PageStillExists(page) do
            page = page.parent
        end
    end

    if page then
        -- By id: a rebuilt page is a new table for the same page.
        local samePage = (page.id == view.currentPage.id)
        -- The offset is only worth keeping when the same page is being
        -- redrawn; landing on a different page after a deletion should
        -- start at its top. It has to be re-applied AFTER
        -- FinishContentScroll, which recomputes the extent from the fresh
        -- content and resets the scroll as part of that; SetContentScroll
        -- then clamps against the NEW extent, so a page that got shorter
        -- still lands somewhere valid.
        local offset = view.offset
        RenderContent(page)
        if view == panelView then
            activePageId = page.id
            RenderSidebar()
        end
        FinishContentScroll()
        if samePage then SetContentScroll(offset, true) end
    end

    view.refreshing = false
end

SelectPage = function(page) -- forward-declared local, assigned here
    if not page then return end
    V = panelView
    activePageId = page.id
    RenderContent(page)
    RenderSidebar()
    FinishContentScroll()
end

-- Creates a view's ScrollFrame, its content frame (the scroll child, as wide
-- as the view's rows) and the scrollbar, all under `parent`. The caller
-- anchors `view.contentScroll`; the scrollbar sits in the SCROLLBAR_GUTTER
-- strip to its right. `names` gives the three frames their global names.
local function CreateViewFrames(view, parent, names)
    local contentScroll = CreateFrame("ScrollFrame", names.scroll, parent)
    local content = CreateFrame("Frame", names.content, contentScroll)
    content:SetWidth(view.width)
    contentScroll:SetScrollChild(content)

    -- Proper scrollbar down the right-hand gutter (MINOR 11), replacing
    -- the pair of loose "^"/"v" buttons that used to live in the footer
    -- next to Close.
    --
    -- HISTORY WORTH KEEPING, because it constrains where this can go.
    -- Originally the two buttons were anchored to `contentScroll`'s OWN
    -- bottom-right corner -- i.e. INSIDE the rectangle `contentScroll`
    -- uses for its viewport -- and, being siblings under `panel` rather
    -- than children of the ScrollFrame, its clipping never hid them. They
    -- sat permanently on top of whatever content scrolled into that
    -- corner and silently stole its clicks: a live report found a
    -- "select" near the bottom of a 15-item group whose OnEnter/tooltip
    -- fired but whose OnClick never opened the menu, fixed purely by
    -- moving that field earlier in the list. MINOR 7 moved them into the
    -- footer to get them out of the viewport entirely.
    --
    -- The scrollbar cannot go back on top of the content for exactly that
    -- reason, so `contentScroll`'s right edge is pulled in by
    -- SCROLLBAR_GUTTER (and the view's width with it) and the bar occupies
    -- the strip that frees up -- a real gutter, never an overlay.
    local scrollBar = CreateScrollBar(parent, {
        name = names.scrollBar,
        step = ROW_HEIGHT,
        onScroll = function(offset)
            V = view
            SetContentScroll(offset)
        end,
    })
    scrollBar.frame:SetPoint("TOPLEFT", contentScroll, "TOPRIGHT", 4, 0)
    scrollBar.frame:SetPoint("BOTTOMLEFT", contentScroll, "BOTTOMRIGHT", 4, 0)
    scrollBar.SetShown(false)
    -- Deliberately NOT added to `panelChrome`: that list is toggled with a
    -- plain Show/Hide per entry, and children don't reliably follow a
    -- parent's visibility on this client, so the bar's own arrows and
    -- thumb would linger. Its visibility is driven by SetShown instead --
    -- from FinishContentScroll (does this page even overflow?) and from
    -- the view's own show/hide paths.

    pcall(contentScroll.EnableMouseWheel, contentScroll, true)
    contentScroll:SetScript("OnMouseWheel", function(a1, a2)
        local delta = arg1
        if type(a1) == "number" then delta = a1 end
        if type(a2) == "number" then delta = a2 end
        if type(delta) ~= "number" then delta = 0 end
        V = view
        ScrollContentBy(-delta * ROW_HEIGHT * 3)
    end)

    view.contentScroll = contentScroll
    view.content = content
    view.scrollBar = scrollBar
end

local function Build()
    panel = CreatePanel(UIParent, {
        name = "LibConfigPanel",
        width = PANEL_WIDTH,
        height = PANEL_HEIGHT,
    })
    panel:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
    pcall(panel.SetFrameStrata, panel, "HIGH")
    -- Without it the window's empty areas pass the mouse to the world below:
    -- a unit behind the window shows its tooltip and can be clicked.
    pcall(panel.EnableMouse, panel, true)

    RegisterSpecialFrame("LibConfigPanel", panel)
    panel:SetScript("OnHide", function()
        -- Force-commits a pending EditBox edit before the panel actually
        -- closes: typing a value then clicking Close (instead of pressing
        -- Enter first) would otherwise silently lose it. Hiding a
        -- frame doesn't reliably blur a focused EditBox child on this
        -- client the way it does on a real client (this project has
        -- already found the related "hiding a parent doesn't hide its
        -- children on UA" quirk elsewhere) -- OnEditFocusLost, which is
        -- what actually commits, never fired on its own. Explicitly
        -- clearing focus here (works regardless of which of the several
        -- ways the panel can close -- Close button, ESC via
        -- UISpecialFrames, etc. -- triggered this OnHide) fixes it
        -- directly rather than patching every individual close path.
        if focusedEditBox then
            pcall(focusedEditBox.ClearFocus, focusedEditBox)
            focusedEditBox = nil
        end
        -- Only an ancestor was hidden (see HiddenWithAncestor): the window
        -- comes back with it, so its page stays.
        if HiddenWithAncestor(panel) then return end
        -- A question about a page that is no longer on screen is dropped,
        -- never answered: its Accept would redraw a hidden window.
        CloseConfirmDialog(false)
        V = panelView
        SetListShown(panelChrome, false)
        if panelView.scrollBar then panelView.scrollBar.SetShown(false) end
        if sidebarScrollBar then sidebarScrollBar.SetShown(false) end
        ClearContent()
    end)

    panel.title = CreateLabel(panel, {
        color = THEME.text,
        inherits = "GameFontNormal",
        justify = "LEFT",
    })
    if panel.title then
        panel.title:SetPoint("TOPLEFT", panel, "TOPLEFT", 14, -14)
        panel.title:SetText("Options")
        table.insert(panelChrome, panel.title)
    end

    local headerRule = CreateRule(panel, { color = THEME.accent })
    headerRule:SetPoint("TOPLEFT", panel, "TOPLEFT", MARGIN, -(HEADER_HEIGHT - 12))
    headerRule:SetWidth(PANEL_WIDTH - MARGIN * 2)
    table.insert(panelChrome, headerRule)

    -- Drag-to-move the whole panel by its header strip. A Button, not
    -- `panel` itself (a plain
    -- Frame) -- this file's own already-proven drag recipe (the range
    -- slider thumb and color-picker marker above) needs a Button for
    -- reliable OnDragStart delivery, and the throwaway-StartMoving/
    -- StopMovingOrSizing-then-real-StartMoving sequence, on this client
    -- -- mirrored here rather than reinvented. Sized to the header strip
    -- only (title + the empty space beside it, down to `headerRule`),
    -- not the whole panel, so it never intercepts clicks on the sidebar/
    -- content/footer widgets below.
    local dragHandle = CreateFrame("Button", "LibConfigDragHandle", panel)
    dragHandle:SetPoint("TOPLEFT", panel, "TOPLEFT", 0, 0)
    dragHandle:SetPoint("TOPRIGHT", panel, "TOPRIGHT", 0, 0)
    dragHandle:SetHeight(HEADER_HEIGHT)
    pcall(dragHandle.EnableMouse, dragHandle, true)
    pcall(dragHandle.RegisterForDrag, dragHandle, "LeftButton")

    dragHandle:SetScript("OnDragStart", function()
        if not pcall(panel.SetMovable, panel, true) then return end
        if pcall(panel.StartMoving, panel) then
            pcall(panel.StopMovingOrSizing, panel)
        end
        pcall(panel.StartMoving, panel)
    end)
    dragHandle:SetScript("OnDragStop", function()
        pcall(panel.StopMovingOrSizing, panel)
    end)

    sidebar = CreatePanel(panel, {
        name = "LibConfigSidebar",
        width = SIDEBAR_WIDTH,
        height = PANEL_HEIGHT - HEADER_HEIGHT - FOOTER_HEIGHT,
        background = THEME.backdropFade,
    })
    sidebar:SetPoint("TOPLEFT", panel, "TOPLEFT", MARGIN, -HEADER_HEIGHT)

    -- Sidebar scrollbar, inside the sidebar's own right edge (the gap to
    -- the content area is only MARGIN wide, too narrow for it). Shown
    -- only when the tree is taller than the sidebar; RenderSidebar drives
    -- both that and the row width that frees up for it.
    sidebarScrollBar = CreateScrollBar(panel, {
        name = "LibConfigSidebarScrollBar",
        step = ROW_HEIGHT + 2,
        onScroll = function(offset)
            sidebarOffset = offset
            RenderSidebar()
        end,
    })
    sidebarScrollBar.frame:SetPoint("TOPRIGHT", sidebar, "TOPRIGHT", -4, -4)
    sidebarScrollBar.frame:SetPoint("BOTTOMRIGHT", sidebar, "BOTTOMRIGHT", -4, 4)
    sidebarScrollBar.SetShown(false)

    -- Mouse-wheel support for the sidebar. OnMouseWheel only fires
    -- reliably on a ScrollFrame on Unreal Azeroth (the same finding that
    -- shaped the dropdown menu and this project's chat/minimap wheel
    -- handling), so an invisible ScrollFrame is laid over the sidebar
    -- purely to catch the wheel. Mouse-wheel only -- normal clicks still
    -- reach the rows underneath.
    local sidebarWheel = CreateFrame("ScrollFrame", "LibConfigSidebarWheel", sidebar)
    sidebarWheel:SetAllPoints(sidebar)
    pcall(sidebarWheel.EnableMouseWheel, sidebarWheel, true)
    sidebarWheel:SetScript("OnMouseWheel", function(a1, a2)
        local delta = arg1
        if type(a1) == "number" then delta = a1 end
        if type(a2) == "number" then delta = a2 end
        if type(delta) ~= "number" then return end
        sidebarOffset = sidebarOffset - delta * (ROW_HEIGHT + 2) * 2
        if sidebarOffset < 0 then sidebarOffset = 0 end
        RenderSidebar()
    end)

    CreateViewFrames(panelView, panel, {
        scroll = "LibConfigContentScroll",
        content = "LibConfigContent",
        scrollBar = "LibConfigScrollBar",
    })
    panelView.menuParent = panel
    local contentScroll = panelView.contentScroll
    contentScroll:SetPoint("TOPLEFT", sidebar, "TOPRIGHT", MARGIN, 0)
    -- Right edge pulled in by SCROLLBAR_GUTTER so the scrollbar has a strip
    -- of its own to live in, outside the scrollable viewport (CONTENT_WIDTH
    -- is reduced by the same amount).
    contentScroll:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", -MARGIN - SCROLLBAR_GUTTER, FOOTER_HEIGHT)

    panel.close = CreateButton(panel, {
        name = "LibConfigClose",
        text = "Close",
        width = 100,
        height = 24,
        onClick = function() panel:Hide() end,
    })
    panel.close:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", -MARGIN, MARGIN)
    table.insert(panelChrome, panel.close)

    panel:Hide()
    sidebar:Hide()
    contentScroll:Hide()
    SetListShown(panelChrome, false)
    panelView.scrollBar.SetShown(false)
    sidebarScrollBar.SetShown(false)
end

-- The window is built once, so lib:SetTheme repaints its chrome (see
-- "Theme tracking").
local function EnsurePanel()
    if panel then return panel end
    themeTracking = themeTracking + 1
    Build()
    themeTracking = themeTracking - 1
    return panel
end

-- ===========================================================================
-- Public API
-- ===========================================================================
local function FindCategory(appName, name)
    local i
    for i = 1, table.getn(lib.categories) do
        local c = lib.categories[i]
        if (appName == nil or c.appName == appName) and c.name == name then
            return c
        end
    end
    return nil
end

function lib:RegisterOptionsTable(appName, name, configtable)
    if type(appName) ~= "string" or type(name) ~= "string" then
        return nil
    end
    lib.registry[appName] = lib.registry[appName] or {}
    lib.registry[appName][name] = configtable

    local found = false
    local i
    for i = 1, table.getn(lib.categories) do
        local c = lib.categories[i]
        if c.appName == appName and c.name == name then
            c.table = configtable
            found = true
            break
        end
    end
    if not found then
        table.insert(lib.categories, { appName = appName, name = name, table = configtable })
    end
    return configtable
end

-- Familiar AceConfigDialog-3.0 name; ensures the window exists and returns it.
function lib:AddToBlizOptions(appName, name)
    EnsurePanel()
    return panel
end

function lib:Open(appName, name)
    local cat = FindCategory(appName, name)
    if not cat then return end
    EnsurePanel()
    -- Show the window first, then build the widgets, so the widgets are created
    -- under a shown content frame (on this client a widget created under a
    -- hidden parent does not render its Button/backdrop regions).
    panel:Show()
    sidebar:Show()
    panelView.contentScroll:Show()
    panelView.content:Show()
    SetListShown(panelChrome, true)
    SelectPage(BuildRootPage(cat))
end

function lib:OpenToCategory(name)
    lib:Open(nil, name)
end

-- Redraws whatever page is open, so the window catches up with an options
-- table that changed underneath it. AceConfigRegistry-3.0's NotifyChange
-- is the same idea and the same name, so an options table written for
-- AceConfigDialog can call this in the same places.
--
-- Needed whenever a `set`/`func` adds, removes or renames option entries
-- rather than just storing a value -- a leaf that creates a new group, a
-- Delete button. A control that only writes to the addon's own database
-- does NOT need it: `execute` buttons already refresh on their own, and
-- every other control redraws with its own page.
--
-- Deferred to the next frame and coalesced, exactly like
-- AceConfigRegistry's notification is: its ConfigTableChanged parks a
-- RefreshOnUpdate script rather than rebuilding on the spot, so a set that
-- notifies several times -- or notifies while the widget that triggered it
-- is still running -- costs one rebuild, after that widget is done.
--
-- The options window is redrawn whatever `appName` says: it shows exactly one
-- page at a time, and that page is what gets redrawn. An embedded view (see
-- lib:Embed) is redrawn when its open page belongs to `appName`, or for a
-- nil `appName`.
local notifyDriver
function lib:NotifyChange(appName)
    local pending = panel and panel:IsShown()
    local i
    for i = 1, table.getn(embeddedViews) do
        local view = embeddedViews[i]
        if view.currentPage and (appName == nil or view.currentPage.appName == appName) then
            view.notifyPending = true
            pending = true
        end
    end
    if not pending then return end

    if not notifyDriver then
        notifyDriver = CreateFrame("Frame", nil, UIParent)
        notifyDriver:Hide()
        notifyDriver:SetScript("OnUpdate", function()
            -- Hidden first: an OnUpdate only runs while the frame is
            -- shown, so this is both the disarm and the guard against
            -- re-entering from whatever the refresh itself triggers.
            notifyDriver:Hide()
            if panel and panel:IsShown() then
                RefreshView(panelView)
            end
            local j
            for j = 1, table.getn(embeddedViews) do
                local view = embeddedViews[j]
                if view.notifyPending then
                    view.notifyPending = nil
                    RefreshView(view)
                end
            end
        end)
    end

    notifyDriver:Show()
end

function lib:Close()
    if panel then panel:Hide() end
end

-- Recolours the options window, every embedded view and the colour dialog.
-- `theme` maps THEME keys (backdrop, backdropFade, border, borderDim, hover,
-- rule, accent, accentDim, accentFill, sliderThumb, text, textDim, error) to
-- { r, g, b [, a] }; a key left out keeps its colour, a missing alpha is 1.
-- One library instance serves every addon that embeds it, so the theme
-- applies to all of them. Glyph artwork (the +/- and arrow sprites) is not
-- tinted.
function lib:SetTheme(theme)
    if type(theme) ~= "table" then return end
    for key, color in pairs(theme) do
        local current = THEME[key]
        if type(current) == "table" and type(color) == "table" then
            current[1] = tonumber(color[1]) or current[1]
            current[2] = tonumber(color[2]) or current[2]
            current[3] = tonumber(color[3]) or current[3]
            current[4] = tonumber(color[4]) or 1
        end
    end
    for region, entry in pairs(themedRegions) do
        ApplyColor(region, entry[1], entry[2])
    end
    self:NotifyChange()
end

-- A copy of the current theme, in lib:SetTheme's format.
function lib:GetTheme()
    local theme = {}
    for key, color in pairs(THEME) do
        if type(color) == "table" then
            theme[key] = { color[1], color[2], color[3], color[4] }
        end
    end
    return theme
end

-- ===========================================================================
-- Embedded views
-- ===========================================================================

-- The page for the group at `path` (a list of arg keys) inside a category,
-- built the same way CollectChildPages builds a child page; nil if the
-- category or any group on the path is missing. `cat` is a registered
-- category or an unregistered { appName, name, table } of the same shape.
local function BuildEmbeddedPage(cat, path)
    if not (cat and cat.table) then return nil end
    local appName, name = cat.appName, cat.name

    local page = BuildRootPage(cat)
    local i
    for i = 1, table.getn(path) do
        local key = path[i]
        local args = page.group.args
        local opt = (type(args) == "table") and args[key] or nil
        if type(opt) ~= "table" or opt.type ~= "group" then return nil end

        local newPath = NewPath(page.path, key)
        local newHandler = opt.handler or page.handler
        page = {
            id = BuildPageId(appName, name, newPath),
            appName = appName,
            catName = name,
            group = opt,
            path = newPath,
            handler = newHandler,
            root = page.root,
            depth = page.depth + 1,
            parent = page,
            displayName = tostring(ResolveMember("name", page.root, appName, newPath, newHandler, key, opt) or key),
            children = {},
        }
    end
    return page
end

--- Renders options pages into `frame`, a frame of the host addon, instead of
-- the options window: no sidebar and no page title, the page's own
-- childGroups="tab" strip (if any) on top, and the scrollbar in a
-- SCROLLBAR_GUTTER-wide strip down the frame's right edge while the page
-- overflows. Every widget, commit and refresh rule is the options window's.
--
-- options (all optional):
--   name        global name prefix for the view's frames
--   width       width the rows are laid out to; default: the frame's width
--               minus the scrollbar gutter and a 6 px safety margin, read
--               when lib:Embed is called, so size the frame first
--   labelWidth  width of the name column left of a control (default 200)
--   menuParent  frame the dropdown menus are parented to (default: `frame`)
--
-- Returns a handle:
--   handle:Open(appName, name[, path])  renders a registered category, or
--       the group at `path` (a list of arg keys) inside it. `frame` has to
--       be shown: on Unreal Azeroth a widget created under a hidden frame
--       does not render its button/backdrop regions.
--   handle:OpenTable(optionsTable, appName[, path])  the same for a table
--       that is not registered, so it never shows up in the options
--       window's sidebar. `appName` is what lib:NotifyChange matches.
--   handle:Refresh()  redraws the open page from its table, so every
--       widget re-reads its `get` (lib:NotifyChange does this too).
--   handle:Close()  hides the page and releases its widgets. Call it when
--       `frame` is hidden: on Unreal Azeroth hiding a frame does not hide
--       its children.
--   handle:IsOpen()
--
-- The library's own vertical scrollbar (MINOR 4), for an addon's scrolling
-- list: the same widget the options pages and the dropdown menus use, with
-- the drag handling that works on both clients (AttachThumbDrag). It drives
-- an offset in pixels and does no scrolling itself.
--   options.name      global name prefix of its frames (optional)
--   options.step      pixels an arrow button moves (default: one row)
--   options.onScroll  function(offset), on every user change
-- Returns a control: control.frame (anchor its TOP/BOTTOM, it is 16 px
-- wide), control.upBtn / downBtn / track / thumb (every piece, for an
-- addon that shows and hides frames one by one), control.SetRange(
-- maxOffset, visibleRatio), control.SetValue(offset[, notify]),
-- control.GetValue(), control.SetShown(shown).
function lib:CreateScrollBar(parent, options)
    return CreateScrollBar(parent, options)
end

function lib:Embed(frame, options)
    options = options or {}

    local view = NewView()
    view.showTitle = false
    view.labelWidth = options.labelWidth or LABEL_WIDTH
    view.width = options.width
        or ((FrameWidth(frame) or (CONTENT_WIDTH + SCROLLBAR_GUTTER + 6)) - SCROLLBAR_GUTTER - 6)
    view.controlWidth = view.width - view.labelWidth - CONTROL_GAP
    view.menuParent = options.menuParent or frame

    local prefix = options.name
    CreateViewFrames(view, frame, {
        scroll = prefix and (prefix .. "Scroll") or nil,
        content = prefix and (prefix .. "Content") or nil,
        scrollBar = prefix and (prefix .. "ScrollBar") or nil,
    })
    view.contentScroll:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
    view.contentScroll:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -SCROLLBAR_GUTTER, 0)
    view.contentScroll:Hide()
    view.content:Hide()
    table.insert(embeddedViews, view)

    -- What handle:Open / handle:OpenTable was last called with. The page is
    -- rebuilt from it on every refresh rather than kept, so an options table
    -- that was re-registered or restructured since is what gets drawn.
    local opened
    view.resolvePage = function()
        if not opened then return nil end
        local cat = opened.cat or FindCategory(opened.appName, opened.name)
        return BuildEmbeddedPage(cat, opened.path)
    end

    local handle = {}

    function handle:Close()
        -- Cleared first: taking the focus away below commits a pending edit,
        -- and the refresh that commit asks for must find nothing to draw.
        opened = nil
        if focusedEditBox then
            pcall(focusedEditBox.ClearFocus, focusedEditBox)
            focusedEditBox = nil
        end
        V = view
        ClearContent()
        view.scrollBar.SetShown(false)
        view.contentScroll:Hide()
        view.content:Hide()
        view.currentPage = nil
        view.notifyPending = nil
    end

    local function Render()
        local page = view.resolvePage()
        if not page then
            handle:Close()
            return
        end
        V = view
        view.contentScroll:Show()
        view.content:Show()
        RenderContent(page)
        FinishContentScroll()
    end

    function handle:Open(appName, name, path)
        opened = { appName = appName, name = name, path = path or {} }
        Render()
    end

    function handle:OpenTable(optionsTable, appName, path)
        opened = {
            cat = { appName = appName, name = appName, table = optionsTable },
            path = path or {},
        }
        Render()
    end

    function handle:Refresh()
        if opened then RefreshView(view) end
    end

    function handle:IsOpen()
        return opened ~= nil
    end

    return handle
end
