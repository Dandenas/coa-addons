-- CoAProfiler.lua (coa-zygor): a performance profiler window for Zygor, styled like Zygor's own window.
--
-- Open it with /zperf or Options > About > Open Profiler. While it is open it times Zygor's own functions and the
-- update and event scripts of Zygor's windows, and lists the slowest:
--   Self  = time inside the function itself, not counting the Zygor functions it calls (start here)
--   Total = including everything it calls
--   Calls = how many times it ran
--   Peak  = the slowest single call (a hitch you can feel)
-- The footer compares Zygor's time per frame with the frame rate: if FPS drops while Zygor's number stays small,
-- the lag comes from somewhere else (another addon, or drawing). It also shows the game's slowest frame and how
-- much of that frame was Zygor, so one line answers "was that stutter Zygor?".
--
-- Nothing is hooked until the window opens. Closing it (Close or Esc) puts every function and script back, except
-- ones Zygor itself replaced in the meantime (those keep Zygor's version).
-- Never touched: shared libraries (Ace and the like), Blizzard's frames, tables and functions, protected (secure)
-- frames such as the action buttons, saved settings, guide data, and AceHook's list of original functions.
-- Limits: functions declared local inside a file can't be reached; their time counts toward the function that
-- calls them. Inside background tasks (coroutines: gear scoring, gold scan analysis) only calls are counted; their
-- time shows under the function that runs the task. Windows that appear after opening are picked up by Reset.
-- Idea from Questie's profiler (Questie-X Modules/QuestieProfiler.lua); this is a separate implementation.

local ZGV = ZygorGuidesViewer
if not ZGV then return end

local P = { sort = "self", offset = 0, buttons = {} }
ZGV.CoAProfiler = P

local pairs, ipairs, type, rawget, rawset, pcall, tostring = pairs, ipairs, type, rawget, rawset, pcall, tostring
local floor, max, min = math.floor, math.max, math.min
local running = coroutine.running
local dps = debugprofilestop

---------------------------------------------------------------------------
-- What gets timed
---------------------------------------------------------------------------
local OWN_LIBS = { ["LibRover-1.0"] = "LibRover", ["LibTaxi-1.0"] = "LibTaxi" }  -- LibStub libraries only Zygor uses
local OWN_DONGLE = { ["Astrolabe-0.4-Zygor"] = "Astrolabe" }                     -- Zygor's own copy of Astrolabe
local SAVED = { ZygorGuidesViewerSettings = true, ZygorGuidesViewerSettingsChar = true, ZygorTalentAdvisorSettings = true }
-- db: saved settings. L: translations. hooks: AceHook's originals (often Blizzard's own functions).
-- registeredguides, registered_groups: guide data.
local SKIP_KEYS = { db = true, L = true, hooks = true, registeredguides = true, registered_groups = true, CoAProfiler = true }
local SCRIPTS = { "OnUpdate", "OnEvent" }
local MAX_ENTRIES = 2000   -- bigger tables are data (item databases, translations), not code
local MAX_DEPTH = 6
local TABLES_PER_TICK, FRAMES_PER_TICK = 150, 400   -- the setup is spread over a few frames so opening doesn't hitch

local function IsZygorName(n)
	return type(n) == "string" and (n:find("^Zygor") or n:find("^ZGV")) and true or false
end

---------------------------------------------------------------------------
-- Timing
---------------------------------------------------------------------------
local active = false                     -- wrappers time only while true (false = paused or closed)
local stack = { n = 0 }                  -- per open call: time spent in the Zygor functions it called (main thread)
local frameTime = 0                      -- Zygor's own time since the last tick of the profiler window
-- worst: Zygor's most time in one frame. slowest: the game's longest frame, slowestZygor: Zygor's time in it.
local stats = { frames = 0, sum = 0, worst = 0, elapsed = 0, slowest = 0, slowestZygor = 0 }
local quiet = 0   -- frames since the setup finished; the first two carry its cost, so they don't count as slowest
local recs, recList = {}, {}             -- name -> { calls, self ms, total ms, peak ms, name=, lname= }

local function Rec(name)
	local r = recs[name]
	if not r then
		r = { 0, 0, 0, 0, name = name, lname = name:lower() }
		recs[name] = r
		recList[#recList + 1] = r
	end
	return r
end

local function Finish(r, d, t0, ...)
	local el = dps() - t0
	local own = el - (stack[d] or 0)
	stack.n = d - 1
	if d > 1 then stack[d - 1] = (stack[d - 1] or 0) + el end
	r[2] = r[2] + own
	r[3] = r[3] + el
	if el > r[4] then r[4] = el end
	frameTime = frameTime + own
	return ...
end

-- Calls f and charges the time to r. Arguments and results pass through unchanged (nils included); errors
-- propagate unchanged (the open call is then dropped from the stack at the next tick).
local function Timed(r, f, ...)
	if not active then return f(...) end
	r[1] = r[1] + 1
	if running() then return f(...) end   -- inside a coroutine: count only (a yield would bill the waiting time)
	local d = stack.n + 1
	stack.n = d
	stack[d] = 0
	local t0 = dps()
	return Finish(r, d, t0, f(...))
end

---------------------------------------------------------------------------
-- Hooking and unhooking
---------------------------------------------------------------------------
local wrapperOf = {}                                  -- original -> its wrapper (one per function, wherever stored)
local isWrapper = setmetatable({}, { __mode = "k" })  -- every wrapper ever made
local tableHooks, scriptHooks = {}, {}               -- { table, key, original, wrapper } / { frame, script, original, wrapper }
local scriptDone = {}
local nFuncs, nScripts = 0, 0
local skip, foreign, visited, queue, qpos, qlen, enumCursor
local phase                                           -- nil = stopped, "tables", "frames", "done"

local function Wrap(f, name)
	local w = wrapperOf[f]
	if not w then
		local r = Rec(name)
		w = function(...) return Timed(r, f, ...) end
		wrapperOf[f] = w
		isWrapper[w] = true
		nFuncs = nFuncs + 1
	end
	return w
end

local function WrapEvents(f, name)
	local byEvent = {}
	local w = function(frame, event, ...)
		local r = byEvent[event]
		if not r then
			r = Rec(name .. " " .. tostring(event))
			byEvent[event] = r
		end
		return Timed(r, f, frame, event, ...)
	end
	isWrapper[w] = true
	return w
end

local function NameOf(o)
	local ok, n = pcall(o.GetName, o)
	return ok and n or nil
end

local function ParentOf(o)
	local ok, p = pcall(o.GetParent, o)
	return ok and p or nil
end

local function Protected(o)
	local ok, p = pcall(o.IsProtected, o)
	return ok and p and true or false
end

local function Ours(o)
	local cur, guard = o, 0
	while cur and guard < 30 do
		if cur == P.frame then return true end
		cur, guard = ParentOf(cur), guard + 1
	end
	return false
end

local function Collapse(name)
	return (name:gsub("%d+", "#"))   -- Step1, Step2... share one line
end

-- The nearest Zygor-named ancestor of an unnamed frame (nil for frames that aren't Zygor's, and for ours).
local function OwnerName(f)
	local cur, guard = f, 0
	while cur and guard < 30 do
		if cur == P.frame then return nil end
		local n = NameOf(cur)
		if n and IsZygorName(n) then return n end
		cur, guard = ParentOf(cur), guard + 1
	end
end

-- How a frame is listed, or nil when it isn't Zygor's. Zygor's = Zygor-named, or inside a Zygor-named frame, or
-- (when found in Zygor's own tables, path given) unnamed with no parent or UIParent as parent. Protected frames
-- and this window are never touched.
local function ZygorUILabel(o, path)
	local name, label = NameOf(o)
	if name then
		if not IsZygorName(name) then return nil end
		label = Collapse(name)
	else
		local owner = OwnerName(o)
		if owner then
			label = path or (Collapse(owner) .. ">frame")
		elseif path then
			local parent = ParentOf(o)
			if parent == nil or parent == UIParent then label = path end
		end
	end
	if not label or Protected(o) or Ours(o) then return nil end
	return label
end

local function WrapScripts(frame, label)
	if scriptDone[frame] then return end
	scriptDone[frame] = true
	for _, script in ipairs(SCRIPTS) do
		local ok, f = pcall(frame.GetScript, frame, script)
		if ok and type(f) == "function" and not isWrapper[f] then
			local w
			if script == "OnEvent" then
				w = WrapEvents(f, label .. ":OnEvent")
			else
				w = Wrap(f, label .. ":" .. script)
			end
			if pcall(frame.SetScript, frame, script, w) then
				scriptHooks[#scriptHooks + 1] = { frame, script, f, w }
				nScripts = nScripts + 1
			end
		end
	end
end

local function Push(t, path, depth)
	qlen = qlen + 1
	queue[qlen] = { t, path, depth }
end

local function Visit(t, path, depth)
	if visited[t] or skip[t] then return end
	visited[t] = true
	local n = 0
	for _ in pairs(t) do
		n = n + 1
		if n > MAX_ENTRIES then return end
	end
	if type(rawget(t, 0)) == "userdata" then            -- a frame, texture or font string
		local label = ZygorUILabel(t, path)
		if not label then return end                     -- Blizzard's, another addon's, protected, or ours
		WrapScripts(t, label)
	end
	for k, v in pairs(t) do
		if type(k) == "string" and not SKIP_KEYS[k] and k:sub(1, 2) ~= "__" then
			local tv = type(v)
			if tv == "function" then
				if not isWrapper[v] and not foreign[v] then
					local w = Wrap(v, path .. "." .. k)
					rawset(t, k, w)
					tableHooks[#tableHooks + 1] = { t, k, v, w }
				end
			elseif tv == "table" and depth < MAX_DEPTH and not visited[v] and not skip[v] then
				Push(v, path .. "." .. k, depth + 1)
			end
		end
	end
end

local function CheckFrame(f)
	if scriptDone[f] or skip[f] then return end
	local label = ZygorUILabel(f)
	if label then WrapScripts(f, label) end
end

local function Roots()
	local roots = { { ZGV, "ZGV" } }
	if LibStub then
		for major, short in pairs(OWN_LIBS) do
			local lib = LibStub(major, true)
			if type(lib) == "table" then roots[#roots + 1] = { lib, short } end
		end
	end
	if DongleStub then
		for major, short in pairs(OWN_DONGLE) do
			local ok, lib = pcall(DongleStub, major)
			if ok and type(lib) == "table" then roots[#roots + 1] = { lib, short } end
		end
	end
	for k, v in pairs(_G) do
		if type(v) == "table" and IsZygorName(k) and not SAVED[k] then roots[#roots + 1] = { v, k } end
	end
	return roots
end

-- skip: tables never walked (Blizzard's and other addons' globals, shared libraries, saved settings).
-- foreign: functions never wrapped (Blizzard's API and FrameXML, other addons' globals, library code).
local function BuildSkips(roots)
	skip, foreign = { [_G] = true, [P] = true }, {}
	for k, v in pairs(_G) do
		if type(k) == "string" and not IsZygorName(k) then
			local tv = type(v)
			if tv == "table" then skip[v] = true elseif tv == "function" then foreign[v] = true end
		end
	end
	for k in pairs(SAVED) do
		local t = rawget(_G, k)
		if type(t) == "table" then skip[t] = true end
	end
	if LibStub and type(LibStub.libs) == "table" then
		local own = {}
		for major in pairs(OWN_LIBS) do
			local lib = LibStub.libs[major]
			if lib then own[lib] = true end
		end
		for _, lib in pairs(LibStub.libs) do
			if type(lib) == "table" and not own[lib] then
				skip[lib] = true
				for _, f in pairs(lib) do
					if type(f) == "function" then foreign[f] = true end
				end
			end
		end
	end
	for _, r in ipairs(roots) do skip[r[1]] = nil end
end

local function Scan()
	local roots = Roots()
	BuildSkips(roots)
	visited, queue, qpos, qlen = {}, {}, 1, 0
	for _, r in ipairs(roots) do Push(r[1], r[2], 0) end
	phase, quiet = "tables", 0
end

-- One slice of the setup. Returns true once everything is hooked.
function P:Step()
	if phase == "tables" then
		local budget = TABLES_PER_TICK
		while budget > 0 and qpos <= qlen do
			local e = queue[qpos]
			queue[qpos] = nil
			qpos = qpos + 1
			Visit(e[1], e[2], e[3])
			budget = budget - 1
		end
		if qpos > qlen then
			phase, enumCursor = EnumerateFrames and "frames" or "done", nil
		end
	elseif phase == "frames" then
		local f = enumCursor
		for _ = 1, FRAMES_PER_TICK do
			f = EnumerateFrames(f)
			if not f then
				phase = "done"
				break
			end
			CheckFrame(f)
		end
		enumCursor = f
	end
	return phase == "done"
end

function P:ResetStats()
	for _, r in ipairs(recList) do r[1], r[2], r[3], r[4] = 0, 0, 0, 0 end
	stats.frames, stats.sum, stats.worst, stats.elapsed = 0, 0, 0, 0
	stats.slowest, stats.slowestZygor = 0, 0
	frameTime, stack.n = 0, 0
	self.offset = 0
end

function P:Start()
	if phase then return end
	self:ResetStats()
	self.paused = false
	active = true
	Scan()
end

-- Clears the numbers and looks again for Zygor functions and windows that appeared since.
function P:Reset()
	self:ResetStats()
	if phase == "done" then Scan() end
end

function P:SetPaused(paused)
	self.paused = paused and true or false
	active = phase ~= nil and not self.paused
end

function P:Stop()
	active, phase = false, nil
	for i = #tableHooks, 1, -1 do
		local h = tableHooks[i]
		if rawget(h[1], h[2]) == h[4] then rawset(h[1], h[2], h[3]) end
	end
	for i = #scriptHooks, 1, -1 do
		local h = scriptHooks[i]
		local ok, cur = pcall(h[1].GetScript, h[1], h[2])
		if ok and cur == h[4] then pcall(h[1].SetScript, h[1], h[2], h[3]) end
	end
	tableHooks, scriptHooks, wrapperOf, scriptDone = {}, {}, {}, {}
	recs, recList = {}, {}
	skip, foreign, visited, queue = nil, nil, nil, nil
	nFuncs, nScripts = 0, 0
	stack.n, frameTime = 0, 0
	self.paused = false
end

-- Called every frame by the window. elapsed is the length of the frame that just ended, the same stretch of time
-- in which frameTime was collected.
function P:Tick(elapsed)
	stack.n = 0   -- a call that ended in an error never closed; nothing can be open between frames
	local ft = frameTime
	frameTime = 0
	local ms = (elapsed or 0) * 1000
	if active then
		stats.frames = stats.frames + 1
		stats.sum = stats.sum + ft
		stats.elapsed = stats.elapsed + (elapsed or 0)
		if ft > stats.worst then stats.worst = ft end
		if quiet >= 2 and ms > stats.slowest then stats.slowest, stats.slowestZygor = ms, ft end
	end
	if phase and phase ~= "done" then
		quiet = 0
		self:Step()
	else
		quiet = quiet + 1
	end
end

function P:IsRunning() return phase ~= nil end
function P:Depth() return stack.n end
function P:Counts() return nFuncs, nScripts end
function P:GetStats() return stats end

local SORT_COLUMN = { calls = 1, self = 2, total = 3, peak = 4 }

function P:BuildView(sortKey, filter)
	local col = SORT_COLUMN[sortKey] or 2
	local view = {}
	for _, r in ipairs(recList) do
		if r[1] > 0 and (not filter or r.lname:find(filter, 1, true)) then view[#view + 1] = r end
	end
	table.sort(view, function(a, b)
		if a[col] ~= b[col] then return a[col] > b[col] end
		return a.name < b.name
	end)
	return view
end

-- Zygor's average ms per frame, its share of the frame time, the frame rate, Zygor's worst frame, the game's
-- slowest frame and Zygor's time in that frame.
function P:Summary()
	local avg = stats.frames > 0 and stats.sum / stats.frames or 0
	local frameMs = stats.frames > 0 and stats.elapsed * 1000 / stats.frames or 0
	local pct = frameMs > 0 and avg / frameMs * 100 or 0
	local fps = GetFramerate and GetFramerate() or 0
	return avg, pct, fps, stats.worst, stats.slowest, stats.slowestZygor
end

local function Clock(sec)
	sec = floor(sec or 0)
	return ("%d:%02d"):format(floor(sec / 60), sec % 60)
end

-- "slowest frame 182.4 ms (Zygor 0.31 ms of it)", or "slowest frame: -" until one is measured
local function SlowestText(slowest, slowestZygor)
	if slowest <= 0 then return "slowest frame: -" end
	return ("slowest frame %.1f ms (Zygor %.2f ms of it)"):format(slowest, slowestZygor)
end

function P:FooterText()
	local avg, pct, fps, worst, slowest, slowestZygor = self:Summary()
	return ("FPS %d  |  Zygor %.2f ms per frame (%.1f%%)  |  %s  |  Zygor's worst frame %.2f ms"):format(
		floor(fps + 0.5), avg, pct, SlowestText(slowest, slowestZygor), worst)
end

function P:StatusText()
	local counts = ("%d functions, %d window scripts"):format(nFuncs, nScripts)
	if phase and phase ~= "done" then return ("Setting up... %d functions"):format(nFuncs) end
	if self.paused then return counts .. "  |  Paused at " .. Clock(stats.elapsed) end
	return counts .. "  |  Running " .. Clock(stats.elapsed)
end

-- The top lines as a Discord code block (kept under Discord's 2000 characters).
function P:ReportText(view, limit)
	local avg, pct, fps, worst, slowest, slowestZygor = self:Summary()
	local lines = {
		"```",
		("Zygor profiler (coa-zygor %s), %s: FPS %d, Zygor %.2f ms per frame (%.1f%%), %s, Zygor's worst frame %.2f ms"):format(
			tostring(ZGV.coaVersion or "?"), Clock(stats.elapsed), floor(fps + 0.5), avg, pct,
			SlowestText(slowest, slowestZygor), worst),
		(" self ms  total ms   calls  peak ms  function"),
	}
	local len = #lines[1] + #lines[2] + #lines[3] + 8
	for i = 1, min(#view, limit or 20) do
		local r = view[i]
		local name = #r.name > 55 and ("..." .. r.name:sub(-52)) or r.name
		local line = ("%8.1f %9.1f %7d %8.1f  %s"):format(r[2], r[3], r[1], r[4], name)
		if len + #line + 1 > 1900 then break end
		lines[#lines + 1] = line
		len = len + #line + 1
	end
	lines[#lines + 1] = "```"
	return table.concat(lines, "\n")
end

---------------------------------------------------------------------------
-- Window: Zygor's remaster look (dark root, header, toolbar, inset content, footer, flat bordered buttons),
-- coloured from the current Zygor skin and colour variant.
---------------------------------------------------------------------------
local W, H = 720, 460
local ROW_H, ROWS = 16, 19
local COL_W = 66
local COLS = {
	{ key = "self", idx = 2, label = "Self ms", x = 412, fmt = "%.2f",
	  tip = "Time inside the function itself, not counting the Zygor functions it calls. Start here." },
	{ key = "total", idx = 3, label = "Total ms", x = 480, fmt = "%.2f",
	  tip = "Time including everything it calls." },
	{ key = "calls", idx = 1, label = "Calls", x = 548, fmt = "%d",
	  tip = "How many times it ran." },
	{ key = "peak", idx = 4, label = "Peak ms", x = 616, fmt = "%.2f",
	  tip = "The slowest single call. A big number here is a hitch you can feel." },
}
local BACKDROP = {
	bgFile = "Interface\\Buttons\\white8x8", edgeFile = "Interface\\Buttons\\white8x8",
	tile = true, tileSize = 16, edgeSize = 1, insets = { left = 1, right = 1, top = 1, bottom = 1 },
}
local DEFAULT_THEME = {
	frameBorder = { 0.18, 0.18, 0.20, 0.92 }, frameLight = { 0.28, 0.28, 0.30, 0.18 },
	insetBg = { 0.10, 0.10, 0.11, 0.95 }, insetBorder = { 0.20, 0.20, 0.22, 0.90 },
	buttonBack = { 0.13, 0.13, 0.14, 0.95 }, buttonHover = { 0.19, 0.19, 0.21, 0.98 },
	buttonBorder = { 0.27, 0.27, 0.30, 0.95 }, separator = { 0.32, 0.32, 0.35, 0.80 },
	textPrimary = { 0.86, 0.86, 0.88, 1.00 }, textMeta = { 0.72, 0.72, 0.75, 0.90 },
}
local ACCENT = { 0.90, 0.74, 0.40, 1 }
P.colors = DEFAULT_THEME

local function Font(fs, kind, size)
	fs:SetFontObject(GameFontHighlightSmall)
	local path = ZGV.GetRemasterFont and ZGV:GetRemasterFont(kind)
	if path then pcall(fs.SetFont, fs, path, size) end
end

local function SetColor(o, method, c, alpha)
	o[method](o, c[1], c[2], c[3], alpha or c[4] or 1)
end

local function Heat(x)   -- 0 = green, 0.5 = yellow, 1 = red
	if x < 0 then x = 0 elseif x > 1 then x = 1 end
	local r, g, b
	if x < 0.5 then
		local t = x * 2
		r, g, b = 0.35 + 0.65 * t, 0.90 - 0.05 * t, 0.35 - 0.05 * t
	else
		local t = (x - 0.5) * 2
		r, g, b = 1, 0.85 - 0.5 * t, 0.30
	end
	return ("|cff%02x%02x%02x"):format(floor(r * 255), floor(g * 255), floor(b * 255))
end

local function Tooltip(owner, title, text)
	GameTooltip:SetOwner(owner, "ANCHOR_BOTTOM")
	GameTooltip:SetText(title)
	if text then GameTooltip:AddLine(text, 1, 1, 1, true) end
	GameTooltip:Show()
end

local function MakeButton(parent, text, width, tip, onClick)
	local b = CreateFrame("Button", nil, parent)
	b:SetWidth(width)
	b:SetHeight(20)
	b:SetBackdrop(BACKDROP)
	b:SetNormalFontObject("GameFontHighlightSmall")
	b:SetHighlightFontObject("GameFontHighlightSmall")
	b:SetText(text)
	b:SetScript("OnClick", onClick)
	b:SetScript("OnEnter", function(self)
		SetColor(self, "SetBackdropColor", P.colors.buttonHover)
		if tip then Tooltip(self, self:GetText(), tip) end
	end)
	b:SetScript("OnLeave", function(self)
		SetColor(self, "SetBackdropColor", P.colors.buttonBack)
		GameTooltip:Hide()
	end)
	P.buttons[#P.buttons + 1] = b
	return b
end

local function Draggable(region, f)
	region:EnableMouse(true)
	region:RegisterForDrag("LeftButton")
	region:SetScript("OnDragStart", function() f:StartMoving() end)
	region:SetScript("OnDragStop", function() f:StopMovingOrSizing() end)
end

function P:CreateUI()
	local f = CreateFrame("Frame", "ZygorCoAProfiler", UIParent)
	self.frame = f
	f:SetWidth(W)
	f:SetHeight(H)
	f:SetPoint("CENTER", UIParent, "CENTER", 0, 60)
	f:SetFrameStrata("DIALOG")
	f:SetToplevel(true)
	f:SetClampedToScreen(true)
	f:SetMovable(true)
	f:SetBackdrop(BACKDROP)
	Draggable(f, f)
	f:Hide()
	table.insert(UISpecialFrames, "ZygorCoAProfiler")   -- Esc closes it

	-- header: title, status, close
	local header = CreateFrame("Frame", nil, f)
	header:SetHeight(34)
	header:SetPoint("TOPLEFT", f, "TOPLEFT", 6, -6)
	header:SetPoint("TOPRIGHT", f, "TOPRIGHT", -6, -6)
	Draggable(header, f)
	f.headerBg = header:CreateTexture(nil, "BORDER")
	f.headerBg:SetAllPoints(header)
	f.separator = header:CreateTexture(nil, "BORDER")
	f.separator:SetHeight(1)
	f.separator:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 0, -2)
	f.separator:SetPoint("TOPRIGHT", header, "BOTTOMRIGHT", 0, -2)
	f.title = header:CreateFontString(nil, "ARTWORK")
	Font(f.title, "title", 13)
	f.title:SetPoint("LEFT", header, "LEFT", 8, 0)
	f.title:SetText("Zygor Profiler")
	local close = MakeButton(header, "", 20, nil, function() f:Hide() end)
	close:SetPoint("RIGHT", header, "RIGHT", -8, 0)
	local x = close:CreateTexture(nil, "ARTWORK")
	x:SetAllPoints(close)
	x:SetTexture(ZGV.DIR .. "\\Skin\\rm_dark\\X-WithBG")
	f.meta = header:CreateFontString(nil, "ARTWORK")
	Font(f.meta, "meta", 11)
	f.meta:SetPoint("RIGHT", close, "LEFT", -10, 0)

	-- toolbar: Reset, Pause, Copy, filter
	local toolbar = CreateFrame("Frame", nil, f)
	toolbar:SetHeight(28)
	toolbar:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 0, -6)
	toolbar:SetPoint("TOPRIGHT", header, "BOTTOMRIGHT", 0, -6)
	Draggable(toolbar, f)
	f.toolbarBg = toolbar:CreateTexture(nil, "BORDER")
	f.toolbarBg:SetAllPoints(toolbar)
	local reset = MakeButton(toolbar, "Reset", 70,
		"Clear the numbers and start counting again. Also picks up Zygor windows that opened since.",
		function() P:Reset() P:Refresh() end)
	reset:SetPoint("LEFT", toolbar, "LEFT", 8, 0)
	local pause = MakeButton(toolbar, "Pause", 70, "Stop counting, so the numbers hold still for a screenshot.",
		function(self)
			P:SetPaused(not P.paused)
			self:SetText(P.paused and "Resume" or "Pause")
			P:Refresh()
		end)
	pause:SetPoint("LEFT", reset, "RIGHT", 6, 0)
	f.pause = pause
	local copy = MakeButton(toolbar, "Copy", 70, "Show the top lines as text you can copy into Discord.",
		function() P:ToggleCopy() end)
	copy:SetPoint("LEFT", pause, "RIGHT", 6, 0)

	local box = CreateFrame("EditBox", nil, toolbar)
	box:SetWidth(180)
	box:SetHeight(20)
	box:SetPoint("RIGHT", toolbar, "RIGHT", -8, 0)
	box:SetBackdrop(BACKDROP)
	box:SetAutoFocus(false)
	box:SetFontObject(ChatFontNormal)
	if ZGV.GetRemasterFont then pcall(box.SetFont, box, ZGV:GetRemasterFont("meta"), 11) end
	box:SetTextInsets(6, 6, 0, 0)
	local hint = box:CreateFontString(nil, "ARTWORK")
	Font(hint, "meta", 11)
	hint:SetPoint("LEFT", box, "LEFT", 6, 0)
	hint:SetText("Filter")
	box:SetScript("OnTextChanged", function(self)
		local t = self:GetText() or ""
		P.filter = t ~= "" and t:lower() or nil
		P.offset = 0
		P:Refresh()
	end)
	box:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
	box:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
	box:SetScript("OnEditFocusGained", function() hint:Hide() end)
	box:SetScript("OnEditFocusLost", function(self)
		if (self:GetText() or "") == "" then hint:Show() end
	end)
	f.filter, f.hint = box, hint

	-- content: column headers, rows, scroll thumb
	local content = CreateFrame("Frame", nil, f)
	content:SetPoint("TOPLEFT", toolbar, "BOTTOMLEFT", 0, -6)
	content:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -6, 30)
	content:SetBackdrop(BACKDROP)
	content:EnableMouseWheel(true)
	content:SetScript("OnMouseWheel", function(_, delta) P:Scroll(-delta * 3) end)
	f.content = content

	local nameHead = content:CreateFontString(nil, "ARTWORK")
	Font(nameHead, "title", 11)
	nameHead:SetPoint("TOPLEFT", content, "TOPLEFT", 8, -6)
	nameHead:SetText("Function or window script")
	f.nameHead = nameHead
	f.colHeads = {}
	for j, col in ipairs(COLS) do
		local b = CreateFrame("Button", nil, content)
		b:SetWidth(COL_W)
		b:SetHeight(18)
		b:SetPoint("TOPLEFT", content, "TOPLEFT", col.x, -3)
		b.text = b:CreateFontString(nil, "ARTWORK")
		Font(b.text, "title", 11)
		b.text:SetAllPoints(b)
		b.text:SetJustifyH("RIGHT")
		b.text:SetText(col.label)
		b:SetScript("OnClick", function()
			P.sort, P.offset = col.key, 0
			P:Refresh()
		end)
		b:SetScript("OnEnter", function(self) Tooltip(self, col.label .. " (click to sort)", col.tip) end)
		b:SetScript("OnLeave", function() GameTooltip:Hide() end)
		f.colHeads[j] = b
	end
	f.headLine = content:CreateTexture(nil, "BORDER")
	f.headLine:SetHeight(1)
	f.headLine:SetPoint("TOPLEFT", content, "TOPLEFT", 4, -22)
	f.headLine:SetPoint("TOPRIGHT", content, "TOPRIGHT", -4, -22)

	f.rows = {}
	for i = 1, ROWS do
		local row = CreateFrame("Button", nil, content)
		row:SetHeight(ROW_H)
		row:SetPoint("TOPLEFT", content, "TOPLEFT", 4, -(24 + (i - 1) * ROW_H))
		row:SetPoint("RIGHT", content, "RIGHT", -12, 0)
		if i % 2 == 0 then
			local stripe = row:CreateTexture(nil, "BACKGROUND")
			stripe:SetAllPoints(row)
			stripe:SetTexture(1, 1, 1, 0.03)
		end
		local hl = row:CreateTexture(nil, "HIGHLIGHT")
		hl:SetAllPoints(row)
		hl:SetTexture(1, 1, 1, 0.07)
		row.name = row:CreateFontString(nil, "ARTWORK")
		Font(row.name, "step", 11)
		row.name:SetPoint("LEFT", row, "LEFT", 4, 0)
		row.name:SetWidth(396)
		row.name:SetHeight(ROW_H)
		row.name:SetJustifyH("LEFT")
		row.cols = {}
		for j, col in ipairs(COLS) do
			local fs = row:CreateFontString(nil, "ARTWORK")
			Font(fs, "step", 11)
			fs:SetPoint("TOPLEFT", row, "TOPLEFT", col.x - 4, 0)
			fs:SetWidth(COL_W)
			fs:SetHeight(ROW_H)
			fs:SetJustifyH("RIGHT")
			row.cols[j] = fs
		end
		row:EnableMouseWheel(true)
		row:SetScript("OnMouseWheel", function(_, delta) P:Scroll(-delta * 3) end)
		row:SetScript("OnEnter", function(self)
			local r = self.rec
			if not r then return end
			GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
			GameTooltip:SetText(r.name, 1, 1, 1, 1, true)
			GameTooltip:AddDoubleLine("Self", ("%.2f ms"):format(r[2]))
			GameTooltip:AddDoubleLine("Total", ("%.2f ms"):format(r[3]))
			GameTooltip:AddDoubleLine("Calls", tostring(r[1]))
			GameTooltip:AddDoubleLine("Per call", ("%.3f ms"):format(r[1] > 0 and r[3] / r[1] or 0))
			GameTooltip:AddDoubleLine("Peak (slowest call)", ("%.2f ms"):format(r[4]))
			GameTooltip:Show()
		end)
		row:SetScript("OnLeave", function() GameTooltip:Hide() end)
		f.rows[i] = row
	end
	f.thumb = content:CreateTexture(nil, "OVERLAY")
	f.thumb:SetWidth(4)

	f.empty = content:CreateFontString(nil, "ARTWORK")
	Font(f.empty, "meta", 12)
	f.empty:SetPoint("TOPLEFT", content, "TOPLEFT", 30, -70)
	f.empty:SetPoint("TOPRIGHT", content, "TOPRIGHT", -30, -70)
	f.empty:SetJustifyH("CENTER")
	f.empty:SetText("Nothing yet. Play normally, or do what lags: drag the Zygor window, open the map, loot, fight.\n\n"
		.. "Self is the time a function spends by itself; start there. Total includes what it calls.\n"
		.. "Hover a line for details. Pause holds the numbers still for a screenshot; Copy gives text for Discord.")

	-- copy box (covers the list)
	local copyFrame = CreateFrame("Frame", nil, content)
	copyFrame:SetAllPoints(content)
	copyFrame:SetFrameLevel(content:GetFrameLevel() + 5)
	copyFrame:SetBackdrop(BACKDROP)
	copyFrame:EnableMouse(true)
	copyFrame:Hide()
	local eb = CreateFrame("EditBox", nil, copyFrame)
	eb:SetPoint("TOPLEFT", copyFrame, "TOPLEFT", 10, -10)
	eb:SetPoint("BOTTOMRIGHT", copyFrame, "BOTTOMRIGHT", -10, 30)
	eb:SetMultiLine(true)
	eb:SetAutoFocus(false)
	eb:SetFontObject(ChatFontNormal)
	if ZGV.GetRemasterFont then pcall(eb.SetFont, eb, ZGV:GetRemasterFont("meta"), 11) end
	eb:SetScript("OnEscapePressed", function() copyFrame:Hide() end)
	eb:SetScript("OnTextChanged", function(self)   -- read-only: typing puts the report back
		if self:GetText() ~= P.copyText then
			self:SetText(P.copyText or "")
			self:HighlightText()
		end
	end)
	local note = copyFrame:CreateFontString(nil, "ARTWORK")
	Font(note, "meta", 11)
	note:SetPoint("BOTTOMLEFT", copyFrame, "BOTTOMLEFT", 10, 10)
	note:SetText("Press Ctrl+C to copy, then paste it in Discord. Esc or Copy closes this box.")
	copyFrame:SetScript("OnHide", function()
		eb:ClearFocus()
		P:Refresh()
	end)
	f.copy, f.copyBox, f.copyNote = copyFrame, eb, note

	-- footer: summary line
	local footer = CreateFrame("Frame", nil, f)
	footer:SetPoint("TOPLEFT", content, "BOTTOMLEFT", 0, -4)
	footer:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -6, 6)
	Draggable(footer, f)
	f.footerBg = footer:CreateTexture(nil, "BACKGROUND")
	f.footerBg:SetAllPoints(footer)
	f.footerBg:SetTexture(1, 1, 1, 0.04)
	f.footerText = footer:CreateFontString(nil, "ARTWORK")
	Font(f.footerText, "meta", 11)
	f.footerText:SetPoint("LEFT", footer, "LEFT", 8, 0)

	f:SetScript("OnShow", function() P:OnShow() end)
	f:SetScript("OnHide", function() P:OnHide() end)
	f:SetScript("OnUpdate", function(_, elapsed)
		P:Tick(elapsed)
		P.since = (P.since or 0) + (elapsed or 0)
		if P.since >= 0.5 then
			P.since = 0
			P:Refresh()
		end
	end)
end

-- Colours from the current Zygor skin and colour variant (runs before the hooks go in).
function P:ApplyTheme()
	local f = self.frame
	local theme = ZGV.GetCurrentTheme and ZGV:GetCurrentTheme() or {}
	local c = {}
	for k, v in pairs(DEFAULT_THEME) do c[k] = theme[k] or v end
	local back = { 0.08, 0.09, 0.12 }
	local profile = ZGV.db and ZGV.db.profile
	if profile and profile.skincolors and profile.skincolors.back then back = profile.skincolors.back end
	local skin = ZGV.GetCurrentSkin and ZGV:GetCurrentSkin()
	local variant = skin and skin.variants and ZGV.GetCurrentVariant and skin.variants[ZGV:GetCurrentVariant()]
	if variant and variant.rootBackOverride then back = variant.rootBackOverride end
	c.accent = (variant and variant.themeOverrides and variant.themeOverrides.separator) or ACCENT
	self.colors = c

	f:SetBackdropColor(back[1], back[2], back[3], 0.95)
	SetColor(f, "SetBackdropBorderColor", c.frameBorder)
	SetColor(f.headerBg, "SetTexture", variant and variant.headerBgOverride or c.frameLight)
	local tb = variant and variant.toolbarBgOverride
	if tb then SetColor(f.toolbarBg, "SetTexture", tb) else SetColor(f.toolbarBg, "SetTexture", c.frameLight, (c.frameLight[4] or 1) * 0.8) end
	SetColor(f.separator, "SetTexture", c.separator)
	SetColor(f.headLine, "SetTexture", c.separator)
	SetColor(f.thumb, "SetTexture", c.separator)
	SetColor(f.content, "SetBackdropColor", c.insetBg)
	SetColor(f.content, "SetBackdropBorderColor", c.insetBorder)
	SetColor(f.copy, "SetBackdropColor", c.insetBg, 1)
	SetColor(f.copy, "SetBackdropBorderColor", c.insetBorder)
	SetColor(f.filter, "SetBackdropColor", c.buttonBack)
	SetColor(f.filter, "SetBackdropBorderColor", c.buttonBorder)
	SetColor(f.title, "SetTextColor", c.textPrimary)
	SetColor(f.meta, "SetTextColor", c.textMeta)
	SetColor(f.nameHead, "SetTextColor", c.textMeta)
	SetColor(f.empty, "SetTextColor", c.textMeta)
	SetColor(f.hint, "SetTextColor", c.textMeta, 0.6)
	SetColor(f.copyNote, "SetTextColor", c.textMeta)
	SetColor(f.footerText, "SetTextColor", c.textMeta)
	for _, b in ipairs(self.buttons) do
		SetColor(b, "SetBackdropColor", c.buttonBack)
		SetColor(b, "SetBackdropBorderColor", c.buttonBorder)
	end
	for _, row in ipairs(f.rows) do SetColor(row.name, "SetTextColor", c.textPrimary) end
end

function P:Refresh()
	local f = self.frame
	if not f or not f:IsShown() then return end
	local view = self:BuildView(self.sort, self.filter)
	self.view = view
	local n = #view
	local maxOff = max(0, n - ROWS)
	if self.offset > maxOff then self.offset = maxOff end
	local top = { 0, 0, 0, 0 }
	for i = 1, n do
		local r = view[i]
		for c = 1, 4 do
			if r[c] > top[c] then top[c] = r[c] end
		end
	end
	local copyShown = f.copy:IsShown()
	for i = 1, ROWS do
		local row, r = f.rows[i], view[self.offset + i]
		if r and not copyShown then
			row.rec = r
			row.name:SetText(r.name)
			for j, col in ipairs(COLS) do
				local v, t = r[col.idx], top[col.idx]
				row.cols[j]:SetText(Heat(t > 0 and v / t or 0) .. col.fmt:format(v) .. "|r")
			end
			row:Show()
		else
			row.rec = nil
			row:Hide()
		end
	end
	for j, col in ipairs(COLS) do
		SetColor(f.colHeads[j].text, "SetTextColor", col.key == self.sort and self.colors.accent or self.colors.textMeta, 1)
	end
	f.thumb:ClearAllPoints()
	if n > ROWS and not copyShown then
		local track = ROWS * ROW_H
		local h = max(16, floor(track * ROWS / n))
		f.thumb:SetHeight(h)
		f.thumb:SetPoint("TOPRIGHT", f.content, "TOPRIGHT", -4, -(24 + floor((track - h) * self.offset / maxOff)))
		f.thumb:Show()
	else
		f.thumb:Hide()
	end
	if n == 0 and not copyShown then f.empty:Show() else f.empty:Hide() end

	f.meta:SetText(self:StatusText())
	f.footerText:SetText(self:FooterText())
end

function P:Scroll(delta)
	local n = self.view and #self.view or 0
	self.offset = max(0, min(self.offset + delta, max(0, n - ROWS)))
	self:Refresh()
end

function P:ToggleCopy()
	local f = self.frame
	if f.copy:IsShown() then
		f.copy:Hide()
		return
	end
	self.copyText = self:ReportText(self:BuildView(self.sort, self.filter), 20)
	f.copy:Show()
	f.copyBox:SetText(self.copyText)
	f.copyBox:SetFocus()
	f.copyBox:HighlightText()
	self:Refresh()
end

function P:OnShow()
	self:ApplyTheme()
	self:Start()
	self.frame.pause:SetText("Pause")
	self:Refresh()
end

function P:OnHide()
	self:Stop()
	self.frame.copy:Hide()
	GameTooltip:Hide()
end

function P:Open()
	if not self.frame then self:CreateUI() end
	self.frame:Show()
end

function P:Toggle()
	if self.frame and self.frame:IsShown() then self.frame:Hide() else self:Open() end
end

SLASH_ZYGORCOAPERF1 = "/zperf"
SlashCmdList.ZYGORCOAPERF = function() P:Toggle() end
