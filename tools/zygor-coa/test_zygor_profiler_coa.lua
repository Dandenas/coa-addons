-- Regression for the coa-zygor profiler window (CoAProfiler.lua, /zperf, Options > About > Open Profiler).
-- Loads the file against a fake Zygor, fake libraries, fake Blizzard frames and a fake clock, and checks:
--   1. what gets timed: Zygor's tables, Zygor's own libraries, Zygor's frames (named or inside a Zygor frame)
--   2. what is never touched: shared libraries, Blizzard API copies, AceHook originals, saved settings, Blizzard's
--      and other addons' frames, protected frames, the profiler itself, metamethods
--   3. results and arguments pass through unchanged (nils included); errors pass through unchanged
--   4. Self/Total/Calls/Peak and the per-frame numbers add up (incl. the game's slowest frame and Zygor's share of
--      it, setup frames skipped); coroutines are counted, not timed
--   5. Pause, Reset (also picks up new frames), Stop puts everything back except what Zygor changed meanwhile
--   6. the Discord report fits in 2000 characters; the window builds and refreshes; About button, /zperf, files.xml
-- Usage: lua test_zygor_profiler_coa.lua <ZygorGuidesViewerRM directory>
local root = arg[1] or "ZygorGuidesViewerRM"

local now = 0
local function spend(ms) now = now + ms end

-- fake frames: plain tables with a userdata at [0], like WoW's; internals kept outside the table
local internals = setmetatable({}, { __mode = "k" })
local FrameMethods = {
	GetName = function(self) return internals[self].name end,
	GetParent = function(self) return internals[self].parent end,
	IsProtected = function(self) return internals[self].protected end,
	GetScript = function(self, s) return internals[self].scripts[s] end,
	SetScript = function(self, s, f) internals[self].scripts[s] = f end,
}
local FrameMT = { __index = FrameMethods }
local allFrames, frameIndex = {}, {}
local function NewFrame(env, name, parent, protected, scripts)
	local f = setmetatable({ [0] = newproxy(false) }, FrameMT)
	internals[f] = { name = name, parent = parent, protected = protected, scripts = scripts or {} }
	allFrames[#allFrames + 1] = f
	frameIndex[f] = #allFrames
	if name then env[name] = f end
	return f
end
local function EnumerateFrames(cur)
	if not cur then return allFrames[1] end
	return allFrames[frameIndex[cur] + 1]
end
local function Script(f, s) return internals[f].scripts[s] end

-- do-nothing UI objects for the window smoke test (every method returns another one; arithmetic gives 0)
local StubMT = {}
local function StubObj() return setmetatable({}, StubMT) end
StubMT.__index = function() return function() return StubObj() end end
StubMT.__add = function() return 0 end
StubMT.__sub = function() return 0 end

local function NewEnv(globals)
	local env = {}
	for k, v in pairs(globals) do env[k] = v end
	setmetatable(env, { __index = _G })   -- Lua's own functions come from the real globals
	env._G = env
	return env
end

local function Load(env)
	local chunk = assert(loadfile(root .. "/CoAProfiler.lua"))
	setfenv(chunk, env)
	local ok, err = pcall(chunk, "ZygorGuidesViewerRM", {})
	assert(ok, "CoAProfiler.lua loads: " .. tostring(err))
end

local function RecOf(P, name)
	for _, r in ipairs(P:BuildView("self")) do
		if r.name == name then return r end
	end
end

local function Near(a, b) return math.abs(a - b) < 1e-9 end

local function RunSetup(P)
	local guard = 0
	repeat guard = guard + 1 assert(guard < 1000, "setup finishes") until P:Step()
end

---------------------------------------------------------------------------
-- the fake world
---------------------------------------------------------------------------
local env = NewEnv({ SlashCmdList = {}, UISpecialFrames = {}, debugprofilestop = function() return now end,
	EnumerateFrames = EnumerateFrames, GetFramerate = function() return 50 end })
local UIParent = NewFrame(env, "UIParent")

local AceEvent = { RegisterEvent = function() return "registered" end }
local AceGUI = { Create = function() end }
local LibRover = { FindPath = function() spend(7) return "path" end }
local Astrolabe = { ComputeDistance = function() spend(1) return 10 end }
env.LibStub = setmetatable({ libs = { ["AceEvent-3.0"] = AceEvent, ["AceGUI-3.0"] = AceGUI, ["LibRover-1.0"] = LibRover } },
	{ __call = function(self, major) return self.libs[major] end })
env.DongleStub = setmetatable({}, { __call = function(_, major)
	if major == "Astrolabe-0.4-Zygor" then return Astrolabe end
	error("Could not find a library named " .. tostring(major))
end })
env.GetItemInfo = function() return "item" end
env.ZygorGuidesViewerSettings = { profile = { fn = function() end } }

local WorldMapFrame = NewFrame(env, "WorldMapFrame", UIParent)
WorldMapFrame.Refresh = function() end
local worldMapChild = NewFrame(env, nil, WorldMapFrame, false, { OnUpdate = function() end })

local gotEvent
local main = NewFrame(env, "ZygorGuidesViewerFrame", UIParent, false, {
	OnUpdate = function() spend(2) end,
	OnEvent = function(self, event, a) spend(1) gotEvent = { self, event, a } end,
})
local anon = NewFrame(env, nil, main, false, { OnUpdate = function() spend(1) end })
local step1 = NewFrame(env, "ZygorGuidesViewerFrame_Step1", main, false, { OnUpdate = function() spend(1) end })
local step2 = NewFrame(env, "ZygorGuidesViewerFrame_Step2", main, false, { OnUpdate = function() spend(1) end })
local secure = NewFrame(env, "ZygorGuidesViewerActionButton1", main, true, { OnUpdate = function() end })
local other = NewFrame(env, "ElvUI_Thing", UIParent, false, { OnUpdate = function() end })
local stray = NewFrame(env, nil, other, false, { OnUpdate = function() end })
local loose = NewFrame(env, nil, nil, false, { OnUpdate = function() spend(1) end })   -- a Zygor event frame

local ZGV = {
	RegisterEvent = AceEvent.RegisterEvent,           -- embedded library method
	GetItemInfo = env.GetItemInfo,                    -- copy of a Blizzard API function
	hooks = { ChatFrame_OnEvent = function() end },   -- AceHook's saved original
	db = { profile = {}, Reset = function() end },
	map = WorldMapFrame,
	mapChild = worldMapChild,
	eventFrame = loose,
	Pointer = {},
	Sub = { Deep = { Fn = function() return 1 end, Fn2 = function() return 2 end } },
	__index = function() end,
	coaVersion = "test",
}
function ZGV.Pointer.Math() spend(5) return 42 end
function ZGV.Pointer.Update(x) spend(3) local m = ZGV.Pointer.Math() return x, m end
function ZGV.Multi(...) return nil, select("#", ...), nil end
function ZGV.Boom() spend(2) error("boom") end
function ZGV.Catch() spend(1) local ok = pcall(ZGV.Boom) spend(1) return ok end
function ZGV.InCoroutine() spend(4) return "co" end
function ZGV.RunTask()
	local co = coroutine.create(function() return ZGV.InCoroutine() end)
	local _, v = coroutine.resume(co)
	return v
end
env.ZygorGuidesViewer = ZGV
env.ZGV = ZGV
env.ZygorFoo = { Bar = function() spend(1) end }

-- originals, to check what changed
local orig = {
	Update = ZGV.Pointer.Update, Math = ZGV.Pointer.Math, Fn = ZGV.Sub.Deep.Fn, Fn2 = ZGV.Sub.Deep.Fn2,
	RegisterEvent = ZGV.RegisterEvent, hook = ZGV.hooks.ChatFrame_OnEvent, dbReset = ZGV.db.Reset,
	FindPath = LibRover.FindPath, Compute = Astrolabe.ComputeDistance, Create = AceGUI.Create, Bar = env.ZygorFoo.Bar,
	mapRefresh = WorldMapFrame.Refresh, saved = env.ZygorGuidesViewerSettings.profile.fn, index = ZGV.__index,
	mainUpdate = Script(main, "OnUpdate"), mainEvent = Script(main, "OnEvent"), anon = Script(anon, "OnUpdate"),
	step1 = Script(step1, "OnUpdate"), secure = Script(secure, "OnUpdate"), other = Script(other, "OnUpdate"),
	stray = Script(stray, "OnUpdate"), loose = Script(loose, "OnUpdate"), mapChild = Script(worldMapChild, "OnUpdate"),
}

Load(env)
local P = ZGV.CoAProfiler
assert(P and P.Open and P.Start, "the profiler is ZGV.CoAProfiler")
assert(env.SLASH_ZYGORCOAPERF1 == "/zperf" and type(env.SlashCmdList.ZYGORCOAPERF) == "function", "/zperf is registered")
local P_Start = P.Start

---------------------------------------------------------------------------
-- 1 + 2. what gets timed, what is never touched
---------------------------------------------------------------------------
P:Start()
RunSetup(P)
assert(ZGV.Pointer.Update ~= orig.Update and ZGV.Pointer.Math ~= orig.Math, "Zygor's module functions are timed")
assert(ZGV.Sub.Deep.Fn ~= orig.Fn, "nested Zygor tables are timed")
assert(LibRover.FindPath ~= orig.FindPath, "Zygor's own LibRover is timed")
assert(Astrolabe.ComputeDistance ~= orig.Compute, "Zygor's own Astrolabe is timed")
assert(env.ZygorFoo.Bar ~= orig.Bar, "other Zygor globals are timed")
assert(Script(main, "OnUpdate") ~= orig.mainUpdate and Script(main, "OnEvent") ~= orig.mainEvent, "Zygor window scripts are timed")
assert(Script(anon, "OnUpdate") ~= orig.anon, "unnamed frames inside a Zygor frame are timed")
assert(Script(step1, "OnUpdate") ~= orig.step1, "numbered Zygor frames are timed")
assert(Script(loose, "OnUpdate") ~= orig.loose, "an unnamed parentless frame in Zygor's tables is timed")

assert(ZGV.RegisterEvent == orig.RegisterEvent, "embedded library methods are not touched")
assert(AceGUI.Create == orig.Create, "shared libraries are not touched")
assert(ZGV.GetItemInfo == env.GetItemInfo, "copies of Blizzard functions are not touched")
assert(ZGV.hooks.ChatFrame_OnEvent == orig.hook, "AceHook's originals are not touched")
assert(ZGV.db.Reset == orig.dbReset, "the settings database is not walked")
assert(env.ZygorGuidesViewerSettings.profile.fn == orig.saved, "saved variables are not walked")
assert(WorldMapFrame.Refresh == orig.mapRefresh, "Blizzard frames are not touched")
assert(Script(worldMapChild, "OnUpdate") == orig.mapChild, "Blizzard's unnamed frames are not touched, even when Zygor holds them")
assert(Script(secure, "OnUpdate") == orig.secure, "protected (secure) frames are not touched")
assert(Script(other, "OnUpdate") == orig.other and Script(stray, "OnUpdate") == orig.stray, "other addons' frames are not touched")
assert(P.Start == P_Start, "the profiler does not time itself")
assert(ZGV.__index == orig.index, "metamethods are not touched")

---------------------------------------------------------------------------
-- 3. pass-through
---------------------------------------------------------------------------
do
	local n = select("#", ZGV.Multi(nil, nil))
	local a, b, c = ZGV.Multi(nil, nil)
	assert(n == 3 and a == nil and b == 2 and c == nil, "results and arguments pass through, nils included")
	local x, m = ZGV.Pointer.Update("a")
	assert(x == "a" and m == 42, "Update returns what it returned before")
	local ok, err = pcall(ZGV.Boom)
	assert(not ok and tostring(err):find("boom", 1, true), "errors pass through unchanged")
	assert(P:Depth() == 1, "the call that errored is still open")
	P:Tick(0.02)
	assert(P:Depth() == 0, "the next tick drops it")
end

---------------------------------------------------------------------------
-- 4. the numbers
---------------------------------------------------------------------------
do
	P:ResetStats()
	now = 0
	ZGV.Pointer.Update("a")
	local u, m = RecOf(P, "ZGV.Pointer.Update"), RecOf(P, "ZGV.Pointer.Math")
	assert(u and m, "both functions are listed")
	assert(u[1] == 1 and Near(u[2], 3) and Near(u[3], 8) and Near(u[4], 8), "Update: 1 call, self 3, total 8, peak 8")
	assert(m[1] == 1 and Near(m[2], 5) and Near(m[3], 5), "Math: 1 call, self 5, total 5")
	P:Tick(0.02)
	local s = P:GetStats()
	assert(s.frames == 1 and Near(s.sum, 8) and Near(s.worst, 8), "Zygor's frame time is the sum of the self times")
	local avg, pct = P:Summary()
	assert(Near(avg, 8) and Near(pct, 40), "8 ms in a 20 ms frame = 40%")
	assert(P:FooterText():find("slowest frame: -", 1, true), "no slowest frame yet: the frames right after setup don't count")

	-- the game's slowest frame and Zygor's share of it; frames during setup and the two after it are skipped
	P:Reset()
	P:Tick(0.5)                  -- setting up
	RunSetup(P)
	P:Tick(0.4)                  -- carries the last setup slice
	P:Tick(0.3)                  -- one more for safety
	assert(P:GetStats().slowest == 0, "setup frames are not the slowest frame")
	ZGV.Pointer.Math()           -- 5 ms of Zygor in this frame
	P:Tick(0.05)
	P:Tick(0.03)
	local _, _, _, worst, slowest, slowestZygor = P:Summary()
	assert(Near(slowest, 50) and Near(slowestZygor, 5) and Near(worst, 5), "slowest frame 50 ms, Zygor 5 ms of it")
	local footer = P:FooterText()
	assert(footer:find("slowest frame 50.0 ms (Zygor 5.00 ms of it)", 1, true)
		and footer:find("Zygor's worst frame 5.00 ms", 1, true) and footer:find("FPS 50", 1, true), "the footer says both")
	assert(P:StatusText():find("functions, ", 1, true) and P:StatusText():find("Running 0:", 1, true),
		"the header shows the counts and the running time")
	P:SetPaused(true)
	assert(P:StatusText():find("Paused at", 1, true), "the header shows Paused")
	P:SetPaused(false)
	assert(P:ReportText(P:BuildView("self"), 20):find("slowest frame 50.0 ms", 1, true), "the report has the slowest frame")

	-- an error caught inside Zygor: the caller keeps the time, nothing goes negative
	P:ResetStats()
	ZGV.Catch()
	local c, b = RecOf(P, "ZGV.Catch"), RecOf(P, "ZGV.Boom")
	assert(Near(c[3], 4) and Near(c[2], 4) and b[1] == 1, "Catch keeps Boom's time; Boom's call is counted")
	assert(P:Depth() == 0, "the stack is back to empty after the caller returns")

	-- coroutines: calls counted, time billed to the function that resumes them
	P:ResetStats()
	assert(ZGV.RunTask() == "co", "coroutine results pass through")
	local t, co = RecOf(P, "ZGV.RunTask"), RecOf(P, "ZGV.InCoroutine")
	assert(Near(t[2], 4) and co[1] == 1 and co[3] == 0, "inside a coroutine: counted, not timed")

	-- window scripts
	P:ResetStats()
	Script(main, "OnUpdate")(main, 0.02)
	Script(main, "OnEvent")(main, "BAG_UPDATE", 5)
	assert(gotEvent[1] == main and gotEvent[2] == "BAG_UPDATE" and gotEvent[3] == 5, "OnEvent gets its arguments")
	assert(RecOf(P, "ZygorGuidesViewerFrame:OnUpdate")[1] == 1, "OnUpdate is listed under the frame name")
	assert(RecOf(P, "ZygorGuidesViewerFrame:OnEvent BAG_UPDATE")[1] == 1, "OnEvent is listed per event")
	Script(step1, "OnUpdate")(step1, 0.02)
	Script(step2, "OnUpdate")(step2, 0.02)
	assert(RecOf(P, "ZygorGuidesViewerFrame_Step#:OnUpdate")[1] == 2, "numbered frames share one line")
	Script(anon, "OnUpdate")(anon, 0.02)
	assert(RecOf(P, "ZygorGuidesViewerFrame>frame:OnUpdate"), "unnamed frames are listed under their Zygor parent")

	-- sorting and filtering
	P:ResetStats()
	ZGV.Pointer.Update("a")
	LibRover.FindPath()
	local v = P:BuildView("total")
	assert(v[1].name == "ZGV.Pointer.Update" and v[2].name == "LibRover.FindPath", "sorted by total")
	v = P:BuildView("self")
	assert(v[1].name == "LibRover.FindPath", "sorted by self")
	v = P:BuildView("calls", "math")
	assert(#v == 1 and v[1].name == "ZGV.Pointer.Math", "filtered")

	-- the Discord report
	local text = P:ReportText(P:BuildView("self"), 20)
	assert(#text < 2000 and text:sub(1, 3) == "```" and text:find("self ms", 1, true) and text:find("LibRover.FindPath", 1, true),
		"the report is a Discord code block under 2000 characters")
	local long = {}
	for i = 1, 40 do long[i] = { 123456, 99999.99, 99999.99, 9999.99, name = "ZGV." .. string.rep("LongName", 12) .. i } end
	text = P:ReportText(long, 40)
	assert(#text < 2000 and text:sub(-3) == "```", "40 long lines are cut to fit Discord, and the block is closed")
end

---------------------------------------------------------------------------
-- 5. Pause, Reset, Stop
---------------------------------------------------------------------------
do
	P:ResetStats()
	P:SetPaused(true)
	ZGV.Pointer.Math()
	assert(RecOf(P, "ZGV.Pointer.Math") == nil, "paused: nothing is counted")
	P:SetPaused(false)
	ZGV.Pointer.Math()
	assert(RecOf(P, "ZGV.Pointer.Math")[1] == 1, "resumed: counted again")

	local late = NewFrame(env, nil, main, false, { OnUpdate = function() end })
	local lateOrig = Script(late, "OnUpdate")
	P:Reset()
	assert(RecOf(P, "ZGV.Pointer.Math") == nil, "Reset clears the numbers")
	RunSetup(P)
	assert(Script(late, "OnUpdate") ~= lateOrig, "Reset picks up frames created since")

	-- Zygor changes things while the profiler is open
	local newUpdate = function() end
	main:SetScript("OnUpdate", newUpdate)
	local newFn = function() return 3 end
	ZGV.Sub.Deep.Fn2 = newFn
	local inner = ZGV.Pointer.Math
	local outer = function(...) return inner(...) end
	ZGV.Pointer.Math = outer   -- someone hooks over a timed function

	P:Stop()
	assert(not P:IsRunning(), "stopped")
	assert(ZGV.Pointer.Update == orig.Update and ZGV.Sub.Deep.Fn == orig.Fn, "Zygor's functions are back")
	assert(LibRover.FindPath == orig.FindPath and Astrolabe.ComputeDistance == orig.Compute and env.ZygorFoo.Bar == orig.Bar,
		"library and global functions are back")
	assert(Script(main, "OnEvent") == orig.mainEvent and Script(anon, "OnUpdate") == orig.anon
		and Script(step1, "OnUpdate") == orig.step1 and Script(loose, "OnUpdate") == orig.loose
		and Script(late, "OnUpdate") == lateOrig, "window scripts are back")
	assert(Script(main, "OnUpdate") == newUpdate, "a script Zygor replaced meanwhile keeps Zygor's version")
	assert(ZGV.Sub.Deep.Fn2 == newFn, "a function Zygor replaced meanwhile keeps Zygor's version")
	assert(ZGV.Pointer.Math == outer and ZGV.Pointer.Math() == 42, "a hook over a timed function stays and still works")
	assert(#P:BuildView("self") == 0, "after Stop nothing is counted, even through a leftover wrapper")
	ZGV.Pointer.Math = orig.Math
	main:SetScript("OnUpdate", orig.mainUpdate)
	ZGV.Sub.Deep.Fn2 = orig.Fn2

	-- a second run works the same
	P:Start()
	RunSetup(P)
	assert(ZGV.Pointer.Update ~= orig.Update, "timed again after reopening")
	P:Stop()
	assert(ZGV.Pointer.Update == orig.Update and Script(main, "OnUpdate") == orig.mainUpdate, "and put back again")
end

---------------------------------------------------------------------------
-- 6. the window, the About button, files.xml
---------------------------------------------------------------------------
do
	local uenv = NewEnv({ SlashCmdList = {}, UISpecialFrames = {}, debugprofilestop = function() return now end,
		GetFramerate = function() return 60 end, CreateFrame = function() return StubObj() end,
		UIParent = StubObj(), GameTooltip = StubObj() })
	local themeCalls = 0
	local UZ = {
		DIR = "Interface\\AddOns\\ZygorGuidesViewerRM",
		db = { profile = { skincolors = { back = { 0.1, 0.1, 0.1 } } } },
		GetCurrentTheme = function() themeCalls = themeCalls + 1 return { frameBorder = { 1, 0, 0, 1 } } end,
		GetCurrentSkin = function() return { variants = { goldaccent = { rootBackOverride = { 0, 0, 0 },
			themeOverrides = { separator = { 0.9, 0.7, 0.4, 0.6 } } } } } end,
		GetCurrentVariant = function() return "goldaccent" end,
		GetRemasterFont = function() return "font.ttf" end,
		Work = function() spend(2) end,
	}
	uenv.ZygorGuidesViewer = UZ
	Load(uenv)
	local UP = UZ.CoAProfiler
	UP:Open()
	assert(UP.frame and uenv.UISpecialFrames[1] == "ZygorCoAProfiler", "the window is built and Esc closes it")
	UP.frame.copy.IsShown = function() return nil end
	UP:OnShow()
	assert(themeCalls == 1 and UP.colors.frameBorder[1] == 1 and UP.colors.accent[1] == 0.9, "colours come from the Zygor skin")
	RunSetup(UP)
	UZ.Work()
	UP:Tick(0.016)
	UP:Refresh()
	assert(UP.view[1] and UP.view[1].name == "ZGV.Work", "the list shows the work")
	UP:Scroll(3)
	UP:Scroll(-3)
	UP:SetPaused(true)
	UP:Refresh()
	UP:ToggleCopy()
	assert(UP.copyText and UP.copyText:find("ZGV.Work", 1, true), "Copy builds the report")
	UP:OnHide()
	assert(not UP:IsRunning(), "closing the window stops the profiler")

	local opts = assert(io.open(root .. "/Options.lua")):read("*a")
	local about = opts:match("self%.optionsabout = {(.-)\n\t}\n")
	assert(about, "Options.lua has the About group")
	local block = about:match("profiler = {(.-)\n\t\t\t},")
	assert(block and block:find('type = "execute"', 1, true) and block:find("ZGV.CoAProfiler:Open()", 1, true)
		and block:find("order = 2.2", 1, true) and block:find("/zperf", 1, true), "About has the Open Profiler button")
	local files = assert(io.open(root .. "/files.xml")):read("*a")
	local gold = files:find('<Include file="GoldUI\\Gold.xml"/>', 1, true)
	local prof = files:find('<Script file="CoAProfiler.lua"/>', 1, true)
	assert(gold and prof and prof > gold, "files.xml loads CoAProfiler.lua after the Gold UI")
end

print("profiler OK: hooks, safety, pass-through, numbers, slowest frame, pause/reset/stop, report, window, About button, files.xml")
