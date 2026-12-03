-- Regression for Questie-X on Conquest of Azeroth: Questie-X and its Ascension plugin recognised Ascension
-- only by realm name, so CoA realms with other names (Nozdormu, Felstorm, ...) got neither the Ascension
-- data nor its zone handling. The Ascension client's own API (C_CharacterAdvancement) now counts too.
-- Loads the addons' real files, each in a fresh environment with stand-ins for the game API.
-- Usage: lua test_questie_coa.lua <Questie-X addon directory> <Questie-X-AscensionDB addon directory>
local core, db = arg[1] .. "/", arg[2] .. "/"

-- A fresh global environment: the game API stand-ins plus whatever the case sets.
local function Env(realm, ascensionClient)
	local env = { GetRealmName = function() return realm end, GetCVar = function() return nil end }
	if ascensionClient then env.C_CharacterAdvancement = {} end
	env._G = env
	return setmetatable(env, { __index = _G })
end

local function Load(path, env, ...)
	local chunk = assert(loadfile(path))
	setfenv(chunk, env)
	return chunk(...)
end

-- Modules/QuestieServer.lua: decides Questie.IsAscension.
local function IsAscension(realm, ascensionClient)
	local env = Env(realm, ascensionClient)
	env.Questie = { Debug = function() end }
	env.QuestieLoader = { CreateModule = function() return {} end }
	Load(core .. "Modules/QuestieServer.lua", env)
	return env.Questie.IsAscension
end
assert(IsAscension("Nozdormu", true) == true, "a CoA realm on the Ascension client is Ascension")
assert(IsAscension("Felstorm", true) == true, "any realm name works on the Ascension client")
assert(IsAscension("Nozdormu", false) == false, "a stock 3.3.5 client is unchanged")
assert(IsAscension("Bronzebeard", false) == true, "Ascension's own realm names still work")

-- Zones/AscensionZoneTables.lua and Zones/AscensionUiMapData.lua: skip themselves unless on Ascension.
local function ZoneTables(realm, ascensionClient)
	local env = Env(realm, ascensionClient)
	Load(db .. "Zones/AscensionZoneTables.lua", env)
	return env.AscensionZoneTables
end
local zt = ZoneTables("Nozdormu", true)
assert(zt and zt.uiMapIdToAreaId and zt.uiMapIdToAreaId[1238] == 12, "zone tables load on CoA (Northshire Valley -> Elwynn)")
assert(ZoneTables("Nozdormu", false) == nil, "zone tables stay off on a stock client")

local function UiMapData(realm, ascensionClient)
	local env = Env(realm, ascensionClient)
	env.print = function() end
	Load(db .. "Zones/AscensionUiMapData.lua", env)
	return env.AscensionUiMapData
end
local um = UiMapData("Nozdormu", true)
assert(um and um.uiMapData and um.uiMapData[2031], "map data loads on CoA (Moonlit Ossuary)")
assert(UiMapData("Nozdormu", false) == nil, "map data stays off on a stock client")

-- Zones/CoAExtraZones.lua: adds map sizes for CoA's own sub-maps (map id = WorldMapArea.ID + 1) on top of the
-- plugin's, and must NOT hand over the plugin's sub-zone folding (that would move whole zones' pins).
do
	local env = Env("Nozdormu", true)
	env.print = function() end
	Load(db .. "Zones/AscensionZoneTables.lua", env)
	Load(db .. "Zones/AscensionUiMapData.lua", env)
	local addonTable = {}
	Load(db .. "Zones/CoAExtraZones.lua", env, "Questie-X-AscensionDB", addonTable)
	local maps = addonTable.uiMapData
	assert(maps and maps[2031] and maps[2031].name == "Moonlit Ossuary", "the plugin's own maps are kept")
	assert(maps[1237] and maps[1237].name == "Jangolode Mine" and maps[1237].instance == 0, "CoA sub-maps are added")
	for i = 1, 4 do assert(type(maps[1237][i]) == "number", "map bounds are numbers") end
	assert(maps[1237][1] > 0 and maps[1237][2] > 0, "width and height are positive")
	assert(addonTable.uiMapIdToAreaId == nil and addonTable.zoneSort == nil, "no sub-zone folding is handed over")
end

-- Modules/FramePool/QuestieFramePool.lua: a recycled pin frame must get its global name back. The unload
-- functions clear _G[name], and Questie finds a quest's pins through _G[name]; without the global a reused
-- frame could never be unloaded, so finished objectives and turned-in '?' markers stayed until /reload.
do
	local env = Env("Nozdormu", true)
	local modules = {}
	local function module(name)
		modules[name] = modules[name] or (name == "l10n" and setmetatable({}, { __call = function(_, s) return s end }) or {})
		return modules[name]
	end
	env.QuestieLoader = { CreateModule = function(_, n) return module(n) end, ImportModule = function(_, n) return module(n) end }
	env.QuestieCompat = { C_Timer = {}, WorldMapFrame = {}, HBDPins = {} }
	env.CreateFrame = function() return {} end
	env.Minimap = {}
	env.StaticPopupDialogs = {}
	env.tinsert, env.tremove = table.insert, table.remove
	Load(core .. "Modules/FramePool/QuestieFramePool.lua", env)
	local pool = modules.QuestieFramePool
	local count = 0
	pool.Qframe = { New = function(_, id)
		count = count + 1
		local name = "QuestieFrame" .. id
		local frame = { frameId = id, GetName = function() return name end, SetScript = function() end }
		env[name] = frame  -- CreateFrame with a name sets the global
		return frame
	end }
	local frame = pool:GetFrame()
	local name = frame:GetName()
	assert(env[name] == frame, "a new pin frame has its global")
	env[name] = nil              -- what UnloadQuestFramesForObjective / ByDataType / by icon type do
	pool:RecycleFrame(frame)
	local again = pool:GetFrame()
	assert(again == frame and count == 1, "the pool reuses the frame")
	assert(env[name] == frame, "a recycled pin frame gets its global name back (stale map pins otherwise)")
end

-- Modules/QuestieInit.lua LoadDatabase: base tables that a database plugin supplied as <key>Overrides must not
-- be flagged "missing" (that forced Runtime mode: Learner and its fallback positions drew duplicate pins).
do
	local Stub = setmetatable({}, {})
	getmetatable(Stub).__index = function() return Stub end
	getmetatable(Stub).__call = function() return Stub end
	local function LoadBase(overrides)
		local env = setmetatable({}, { __index = function(_, k) return _G[k] ~= nil and _G[k] or Stub end })
		env._G = env
		local QuestieDB = { npcDataOverrides = overrides and { [197] = {} } or {}, objectDataOverrides = overrides and { [1] = {} } or {},
		                    questDataOverrides = overrides and { [7] = {} } or {}, itemDataOverrides = overrides and { [1] = {} } or {} }
		local modules = { QuestieDB = QuestieDB }
		env.QuestieLoader = { CreateModule = function(_, n) modules[n] = modules[n] or { private = {} }; return modules[n] end,
		                      ImportModule = function(_, n) modules[n] = modules[n] or setmetatable({}, getmetatable(Stub)); return modules[n] end }
		env.Questie = setmetatable({ Debug = function() end, db = { profile = {} } }, { __index = function() return Stub end })
		Load(core .. "Modules/QuestieInit.lua", env)
		modules.QuestieInit:LoadBaseDB()
		return QuestieDB.baseDatabaseMissing, QuestieDB
	end
	local missing, db = LoadBase(true)
	assert(missing == false, "plugin-supplied tables are not 'missing' (no forced Learner mode)")
	assert(type(db.npcData) == "table", "the base tables still exist (empty)")
	assert(LoadBase(false) == true, "with no plugin data the base DB is still reported missing")
end

-- Compat/Compat.lua: turning in a quest whose same-named follow-up is already in the log must resolve to the
-- COMPLETE quest, not the follow-up (that one was marked turned in and its objectives froze until /reload).
do
	local Stub = setmetatable({}, {})
	getmetatable(Stub).__index = function() return Stub end
	getmetatable(Stub).__call = function() return Stub end
	local env = setmetatable({}, { __index = function(_, k) return _G[k] ~= nil and _G[k] or Stub end })
	env._G = env
	local modules = {}
	env.QuestieLoader = { CreateModule = function(_, n) modules[n] = modules[n] or { private = {} }; return modules[n] end,
	                      ImportModule = function(_, n) modules[n] = modules[n] or setmetatable({ private = {} }, getmetatable(Stub)); return modules[n] end }
	env.ERR_QUEST_COMPLETE_S, env.DAILY_QUESTS_REMAINING = "%s completed.", "You have completed %d daily quests today."
	env.QuestieCompat = {}   -- created by Modules/QuestieCompat.lua, which loads first
	-- the log: part 1 (complete, being turned in) and part 2 (just accepted, same title, not complete)
	local log = { { "The People's Militia", 12, 1 }, { "The People's Militia", 13, nil } }
	env.GetNumQuestLogEntries = function() return #log end
	env.GetQuestLogTitle = function(i)
		local e = log[i]; if not e then return end
		return e[1], 12, nil, nil, false, false, e[3], false, e[2]   -- title, level, tag, group, header, collapsed, complete, daily, id
	end
	env.GetNumQuestLeaderBoards = function() return 2 end
	env.GetQuestLogRequiredMoney = function() return 0 end
	local ok, err = pcall(Load, core .. "Compat/Compat.lua", env); if not ok then print("Compat load error: " .. tostring(err)) end
	local QC = rawget(env, "QuestieCompat")
	assert(QC and QC.GetCompletedQuestIDFromName, "Compat.lua defines GetCompletedQuestIDFromName")
	assert(QC.GetCompletedQuestIDFromName("The People's Militia") == 12, "the complete quest is the one turned in, not the follow-up")
	log = { { "The People's Militia", 13, nil } }   -- part 1 already gone, only the follow-up left
	assert(QC.GetCompletedQuestIDFromName("The People's Militia") == nil, "a fresh follow-up is never taken for the turned-in quest")
end

-- Modules/Quest/QuestieQuest.lua UpdateQuest: when Questie's quest cache hands out a NEW copy of a tracked quest,
-- the tracker must be re-linked to it (it stayed on the old copy, frozen at 0/15 until /reload), and the old
-- copy's pins removed first so the redraw doesn't duplicate them.
do
	local Stub = setmetatable({}, {})
	getmetatable(Stub).__index = function() return Stub end
	getmetatable(Stub).__call = function() return Stub end
	local env = setmetatable({}, { __index = function(_, k) return _G[k] ~= nil and _G[k] or Stub end })
	env._G = env
	local oldCopy = { Id = 14, LocalizedName = "The People's Militia", Objectives = { { isUpdated = true } } }
	local newCopy = { Id = 14, Objectives = { { isUpdated = true } } }
	local unloaded = {}
	local modules = {
		QuestieDB = { GetQuest = function() return newCopy end, IsComplete = function() return 0 end },
		QuestiePlayer = { currentQuestlog = { [14] = oldCopy } },
		QuestieMap = { UnloadQuestFrames = function(_, id) unloaded[#unloaded + 1] = id end },
	}
	env.QuestieLoader = { CreateModule = function(_, n) modules[n] = modules[n] or { private = {} }; return modules[n] end,
	                      ImportModule = function(_, n) modules[n] = modules[n] or setmetatable({ private = {} }, getmetatable(Stub)); return modules[n] end }
	env.Questie = setmetatable({ Debug = function() end, db = { char = { complete = {} }, profile = {} } }, { __index = function() return Stub end })
	env.QuestieCompat = setmetatable({}, getmetatable(Stub))
	local ok, err = pcall(Load, core .. "Modules/Quest/QuestieQuest.lua", env)
	assert(ok, "QuestieQuest.lua loads: " .. tostring(err))
	local QQ = modules.QuestieQuest
	QQ:SetObjectivesDirty(14)
	assert(oldCopy.Objectives[1].isUpdated == false, "the tracker's old copy is marked dirty too")
	pcall(QQ.UpdateQuest, QQ, 14)
	assert(modules.QuestiePlayer.currentQuestlog[14] == newCopy, "the tracker is re-linked to Questie's current copy")
	assert(newCopy.LocalizedName == "The People's Militia", "the display name carries over")
	assert(unloaded[1] == 14, "the old copy's map pins are removed before the redraw")
end

-- Database/QuestieDB.lua Initialize: building the DB handles yields. QuestieDB.QueryNPC used to hold the NPC
-- handle (a table) while the quest/object/item handles were built, so an NPC lookup from an event in that
-- window (the Learner's combat log) failed with "attempt to call field 'QueryNPC' (a table value)".
do
	local Stub = setmetatable({}, {})
	getmetatable(Stub).__index = function() return Stub end
	getmetatable(Stub).__call = function() return Stub end
	local env = setmetatable({}, { __index = function(_, k) return _G[k] ~= nil and _G[k] or Stub end })
	env._G = env
	local built = {}
	local compiler = {
		BuildSkipMap = function() return {} end,
		GetDBHandle = function()
			local handle = { Query = function() return "row" end, QuerySingle = function() end, pointers = {} }
			built[#built + 1] = handle
			coroutine.yield()   -- what safeYield does while the handle is decoded
			return handle
		end,
	}
	local modules = { DBCompiler = compiler }
	env.QuestieLoader = { CreateModule = function(_, n) modules[n] = modules[n] or { private = {} }; return modules[n] end,
	                      ImportModule = function(_, n) modules[n] = modules[n] or setmetatable({ private = {} }, getmetatable(Stub)); return modules[n] end }
	env.Questie = setmetatable({ Debug = function() end, IsSoD = false, db = { global = {}, char = {}, profile = {} } },
	                           { __index = function() return Stub end })
	env.StaticPopupDialogs = {}
	local ok, err = pcall(Load, core .. "Database/QuestieDB.lua", env)
	assert(ok, "QuestieDB.lua loads: " .. tostring(err))
	local QDB = modules.QuestieDB
	local init = coroutine.create(function() QDB:Initialize() end)
	local pauses = 0
	repeat
		local resumed, initErr = coroutine.resume(init)
		assert(resumed, "Initialize runs: " .. tostring(initErr))
		if coroutine.status(init) == "suspended" then
			pauses = pauses + 1
			for _, field in ipairs({ "QueryNPC", "QueryQuest", "QueryObject", "QueryItem" }) do
				assert(type(QDB[field]) == "function", "QuestieDB." .. field .. " stays callable while the DB is built")
			end
		end
	until coroutine.status(init) == "dead"
	assert(pauses == 4, "each handle build yielded once")
	assert(QDB.QueryNPC == built[1].Query and QDB.QueryItem == built[4].Query, "the built handles are published at the end")
end

-- Modules/QuestieLearner.lua OnQuestAccepted (and the kill-credit spawn lookup in QuestieQuestPrivates.lua): a
-- kill-credit IdList can hold nested id lists; comparing those entries with 0 raised "attempt to compare number
-- with table". Nested ids are used, non-numbers skipped.
do
	local Stub = setmetatable({}, {})
	getmetatable(Stub).__index = function() return Stub end
	getmetatable(Stub).__call = function() return Stub end
	local env = setmetatable({}, { __index = function(_, k) return _G[k] ~= nil and _G[k] or Stub end })
	env._G = env
	local objective = { Type = "killcredit", IdList = { { 257, 0 }, "text" }, Id = { 257 } }
	local modules = {
		QuestieDB = { GetQuest = function() return { ObjectiveData = { objective } } end,
		              GetNPC = function(_, id) return id == 257 and { name = "Kobold Vermin" } or nil end },
	}
	env.QuestieLoader = { CreateModule = function(_, n) modules[n] = modules[n] or { private = {} }; return modules[n] end,
	                      ImportModule = function(_, n) modules[n] = modules[n] or setmetatable({ private = {} }, getmetatable(Stub)); return modules[n] end }
	env.Questie = setmetatable({ Debug = function() end, db = { char = {}, profile = {}, global = {} } }, { __index = function() return Stub end })
	env.QuestieCompat = { GetQuestLogIndexByID = function() return 1 end,
	                      GetQuestLogTitle = function() return "Kobold Camp Cleanup", 7, nil, false, false, false, false, 7 end }
	env.GetNumQuestLogEntries = function() return 1 end
	env.GetRealZoneText = function() return "" end
	env.GetNumQuestLeaderBoards = function() return 1 end
	env.GetQuestLogLeaderBoard = function() return "Kobold Vermin slain: 0/10", "monster", false end
	env.UnitGUID, env.UnitName, env.UnitExists = function() end, function() end, function() return false end
	local ok, err = pcall(Load, core .. "Modules/QuestieLearner.lua", env)
	assert(ok, "QuestieLearner.lua loads: " .. tostring(err))
	local QL = modules.QuestieLearner
	local mapped
	QL.LearnQuest = function() end
	QL.GetNPCIdByName = function() end
	QL.LearnQuestObjectiveNPC = function(_, questId, npcId) mapped = npcId end
	local accepted, acceptErr = pcall(QL.OnQuestAccepted, QL, nil, 7)
	assert(accepted, "accepting a quest with a nested kill-credit IdList doesn't error: " .. tostring(acceptErr))
	assert(mapped == 257, "the nested NPC id is used for the objective")

	-- the kill-credit spawn lookup (QuestieQuestPrivates.lua killcredit) skips the nested entries instead of erroring
	local penv = setmetatable({}, { __index = function(_, k) return _G[k] ~= nil and _G[k] or Stub end })
	penv._G = penv
	local pmodules = {}
	penv.QuestieLoader = { CreateModule = function(_, n) pmodules[n] = pmodules[n] or { private = {} }; return pmodules[n] end,
	                       ImportModule = function(_, n) pmodules[n] = pmodules[n] or setmetatable({ private = {} }, getmetatable(Stub)); return pmodules[n] end }
	penv.Questie = setmetatable({ Debug = function() end, db = { char = {}, profile = {} } }, { __index = function() return Stub end })
	local pok, perr = pcall(Load, core .. "Modules/Quest/QuestieQuestPrivates.lua", penv)
	assert(pok, "QuestieQuestPrivates.lua loads: " .. tostring(perr))
	local privates = pmodules.QuestieQuest and pmodules.QuestieQuest.private
	local killcredit = privates and privates.objectiveSpawnListCallTable and privates.objectiveSpawnListCallTable.killcredit
	assert(killcredit, "QuestieQuestPrivates.lua exposes the killcredit spawn lookup")
	local lookedUp, lookupErr = pcall(killcredit, 257, { Description = "" }, { IdList = { { 257 }, 258 } })
	assert(lookedUp, "a nested kill-credit IdList doesn't error in the spawn lookup: " .. tostring(lookupErr))
end

-- Modules/Arrow/QuestieArrow.lua UpdateNearestTargets: the arrow re-scans every objective spawn each second. It
-- used to convert every spawn to world coordinates again and keep a table for each, then sort them all (~34 ms
-- a refresh, a stutter on big objectives). Spawn positions are now remembered and only the nearest few kept.
do
	local Stub = setmetatable({}, {})
	getmetatable(Stub).__index = function() return Stub end
	getmetatable(Stub).__call = function() return Stub end
	local env = setmetatable({}, { __index = function(_, k) return _G[k] ~= nil and _G[k] or Stub end })
	env._G = env
	local conversions = 0
	local hbd = {
		GetPlayerWorldPosition = function() return 0, 0, 0 end,
		GetWorldCoordinatesFromZone = function(_, x, y) conversions = conversions + 1; return x * 1000, y * 1000, 0 end,
		GetWorldDistance = function(_, _, oX, oY, dX, dY) return ((dX - oX) ^ 2 + (dY - oY) ^ 2) ^ 0.5 end,
	}
	env.QuestieCompat = { HBD = hbd }
	-- one tracked quest whose objective has 500 spawns; the nearest is spawn 137
	local spawns = {}
	for i = 1, 500 do spawns[i] = { 10 + (i * 7919 % 500) / 10, 50 } end
	local nearest = 1
	for i = 2, 500 do if spawns[i][1] < spawns[nearest][1] then nearest = i end end
	local quest = { Id = 26, name = "Lazy Peons", level = 4, isComplete = false, Objectives = {
		{ Completed = false, spawnList = { [3183] = { Spawns = { [14] = spawns } } } } } }
	local modules = {
		QuestiePlayer = { currentQuestlog = { [26] = quest }, GetCurrentZoneId = function() return 14 end,
		                  GetCurrentUiMapId = function() return 1411 end },
		ZoneDB = { GetUiMapIdByAreaId = function() return 1411 end },
		QuestieQuest = { ShouldHideObjective = function() return false end },
		QuestieDB = { IsComplete = function() return 0 end },
	}
	env.QuestieLoader = { CreateModule = function(_, n) modules[n] = modules[n] or { private = {} }; return modules[n] end,
	                      ImportModule = function(_, n) modules[n] = modules[n] or setmetatable({ private = {} }, getmetatable(Stub)); return modules[n] end }
	env.Questie = setmetatable({ Debug = function() end, db = { char = { TrackedQuests = {}, AutoUntrackedQuests = {} },
	                            profile = { autoTrackQuests = true, debugArrow = false } } }, { __index = function() return Stub end })
	local ok, err = pcall(Load, core .. "Modules/Arrow/QuestieArrow.lua", env)
	assert(ok, "QuestieArrow.lua loads: " .. tostring(err))
	local QA = modules.QuestieArrow
	QA:UpdateNearestTargets()
	local targets = QA:GetTargets()
	assert(#targets >= 1 and #targets <= 3, "only the nearest few targets are kept (got " .. #targets .. ")")
	assert(targets[1].x == spawns[nearest][1], "the nearest spawn is the arrow's target")
	for i = 2, #targets do assert(targets[i - 1].distance <= targets[i].distance, "targets stay in distance order") end
	local first = conversions
	QA:UpdateNearestTargets()
	assert(conversions == first, "spawn world positions are remembered between refreshes (" .. conversions - first .. " new conversions)")
	assert(QA:GetTargets()[1].x == spawns[nearest][1], "the second refresh picks the same target")
end

-- Modules/Tracker/QuestieTracker.lua UpdateHeight: a tracker line that got no text (a finished single objective
-- without completion text) was given a height of 0. That unsets the height, so the line has no bottom and
-- "GetFirstLine():GetTop() - GetCurrentLine():GetBottom()" failed with "attempt to perform arithmetic on a nil value".
do
	local Stub = setmetatable({}, {})
	getmetatable(Stub).__index = function() return Stub end
	getmetatable(Stub).__call = function() return Stub end
	local env = setmetatable({}, { __index = function(_, k) return _G[k] ~= nil and _G[k] or Stub end })
	env._G = env
	env.GetScreenHeight = function() return 1080 end
	-- frames: a height of 0 counts as unset, like the client; a line hangs from the bottom of the one above
	local function Frame(h)
		return { h = h, SetHeight = function(self, v) self.h = v end, GetHeight = function(self) return self.h end }
	end
	local first = Frame(20)
	first.mode = "zone"
	first.GetTop = function() return 673 end
	first.GetBottom = function(self) return self.h > 0 and 673 - self.h or nil end
	local current = Frame(1)
	current.mode = "objective"
	current.label = { GetStringHeight = function() return 0 end } -- no text
	current.GetTop = function() return first:GetBottom() end
	current.GetBottom = function(self) local top = self:GetTop(); return top and self.h > 0 and top - self.h or nil end
	local modules = {
		TrackerLinePool = { GetFirstLine = function() return first end, GetCurrentLine = function() return current end },
		TrackerBaseFrame = { isSizing = false },
	}
	env.QuestieLoader = { CreateModule = function(_, n) modules[n] = modules[n] or { private = {} }; return modules[n] end,
	                      ImportModule = function(_, n) modules[n] = modules[n] or setmetatable({ private = {} }, getmetatable(Stub)); return modules[n] end }
	env.Questie = setmetatable({ db = { char = { isTrackerExpanded = true }, profile = { trackerFontSizeZone = 12,
	                            trackerHeightRatio = 0.6, TrackerHeight = 0, trackerHeaderEnabled = false, alwaysShowTracker = false } } },
	                           { __index = function() return Stub end })
	local ok, err = pcall(Load, core .. "Modules/Tracker/QuestieTracker.lua", env)
	assert(ok, "QuestieTracker.lua loads: " .. tostring(err))
	local QT = modules.QuestieTracker
	local base, header, questFrame = Frame(0), Frame(30), Frame(0)
	questFrame.ScrollChildFrame = Frame(0)
	local frames = { trackerBaseFrame = base, trackerHeaderFrame = header, trackerQuestFrame = questFrame }
	for i = 1, math.huge do
		local name = debug.getupvalue(QT.UpdateHeight, i)
		if not name then break end
		if frames[name] then debug.setupvalue(QT.UpdateHeight, i, frames[name]) end
	end
	ok, err = pcall(QT.UpdateHeight, QT)
	assert(ok, "an empty last tracker line doesn't break UpdateHeight: " .. tostring(err))
	assert(current.h >= 1, "the empty line keeps a height")
	assert(questFrame.ScrollChildFrame.h == 20 + current.h + 3, "the tracker still measures its lines (got " .. questFrame.ScrollChildFrame.h .. ")")
end

-- Modules/Quest/QuestieQuestPrivates.lua monster/object and Modules/QuestieLearner.lua live updates: in Auto mode
-- the Learner swapped an objective's database spawns for the places the player had killed at (two kills were
-- enough), so the map lost every other spawn point. Learned points are now added to the database ones.
do
	local Stub = setmetatable({}, {})
	getmetatable(Stub).__index = function() return Stub end
	getmetatable(Stub).__call = function() return Stub end
	local function Count(spawns, zone)
		return type(spawns) == "table" and type(spawns[zone]) == "table" and #spawns[zone] or 0
	end
	local function NewEnv(modules, questie)
		local env = setmetatable({}, { __index = function(_, k) return _G[k] ~= nil and _G[k] or Stub end })
		env._G = env
		env.QuestieLoader = { CreateModule = function(_, n) modules[n] = modules[n] or { private = {} }; return modules[n] end,
							  ImportModule = function(_, n) modules[n] = modules[n] or setmetatable({ private = {} }, getmetatable(Stub)); return modules[n] end }
		env.Questie = setmetatable(questie, { __index = function() return Stub end })
		return env
	end

	-- the objective spawn lists: 3 database spawns, 3 learned kill spots (one right next to a database spawn)
	local dbSpawns = { [40] = { { 10, 10 }, { 20, 20 }, { 30, 30 } } }
	local learner = { settings = { enabled = true, minConfidencePins = 1, dataSourceMode = "auto" },
					  npcs = { [123] = { mc = 2, [7] = { [40] = { { 50, 50 }, { 60, 60 }, { 10.5, 10.5 } } } } },
					  objects = { [9] = { mc = 2, [4] = { [40] = { { 70, 70 }, { 80, 80 } } } } } }
	local modules = {
		QuestieDB = { GetNPC = function() return { name = "Murloc Forager", spawns = dbSpawns } end,
					  GetObject = function() return { name = "Food Crate", spawns = { [40] = { { 1, 1 } } } } end },
		QuestieCorrections = { questNPCBlacklist = {} },
	}
	local env = NewEnv(modules, { Debug = function() end, IsAscension = true, dbLearner = { global = learner },
								  db = { char = {}, profile = {} } })
	local ok, err = pcall(Load, core .. "Modules/Quest/QuestieQuestPrivates.lua", env)
	assert(ok, "QuestieQuestPrivates.lua loads: " .. tostring(err))
	local calls = modules.QuestieQuest.private.objectiveSpawnListCallTable
	local npc = calls.monster(123, {})[123]
	assert(Count(npc.Spawns, 40) == 5, "learned kill spots are added to the database spawns, not swapped in (got " .. Count(npc.Spawns, 40) .. ")")
	assert(npc.isLearned == true, "the merged list counts as learned (PopulateObjective doesn't suppress it)")
	assert(#dbSpawns[40] == 3, "the database's own spawn table is left alone")
	local obj = calls.object(9, {})[9]
	assert(Count(obj.Spawns, 40) == 3, "learned object spots are added too (got " .. Count(obj.Spawns, 40) .. ")")
	learner.settings.dataSourceMode = "learner"
	assert(Count(calls.monster(123, {})[123].Spawns, 40) == 3, "Learner Only mode still shows only the learned spots")
	-- an objective NPC whose learned position is only where the player stood (a mouseover / quest window guess)
	learner.npcs[456] = { mc = 3, spawnSource = "fallback", [7] = { [40] = { { 55, 55, 3 } } } }
	assert(Count(calls.monster(456, {})[456].Spawns, 40) == 1, "Learner Only mode still uses the guess")
	learner.settings.dataSourceMode = "auto"
	local guessed = calls.monster(456, {})[456]
	assert(Count(guessed.Spawns, 40) == 3 and not guessed.isLearned, "Auto mode leaves the guess out when the database has spawns (got " .. Count(guessed.Spawns, 40) .. ")")

	-- the Learner's live updates: the overrides it writes for a killed NPC / a used object keep the database spawns
	local overrides, objectOverrides = {}, {}
	local compiled = { npc = { [123] = { [40] = { { 10, 10 }, { 20, 20 }, { 30, 30 } } } },
					   object = { [9] = { [40] = { { 1, 1 } } } } }
	local function Handle(kind, ovr, field) -- like the DB handle: an override's field wins whenever it holds data
		return function(id, key)
			if key ~= "spawns" then return nil end
			local o = ovr[id]
			if o and type(o[field]) == "table" and next(o[field]) then return o[field] end
			return compiled[kind][id]
		end
	end
	local QDB = { npcDataOverrides = overrides, objectDataOverrides = objectOverrides,
				  private = { npcCache = {}, objectCache = {} },
				  QueryNPCSingle = Handle("npc", overrides, 7), QueryObjectSingle = Handle("object", objectOverrides, 4) }
	local lmodules = { QuestieDB = QDB }
	local saved = { settings = { enabled = true, learnNpcs = true, learnObjects = true, minConfidencePins = 1,
								 dataSourceMode = "auto" },
					npcs = {}, quests = {}, items = {}, objects = {} }
	local lenv = NewEnv(lmodules, { Debug = function() end, dbLearner = { global = saved },
									db = { char = {}, profile = {}, global = {} } })
	lenv.QuestieCompat = {} -- no C_Timer: live updates are applied at once
	lenv.GetTime = function() return 100 end
	lenv.time = os.time
	ok, err = pcall(Load, core .. "Modules/QuestieLearner.lua", lenv)
	assert(ok, "QuestieLearner.lua loads: " .. tostring(err))
	local QL = lmodules.QuestieLearner
	ok, err = pcall(QL.LearnNPC, QL, 123, "Murloc Forager", 5, nil, nil, nil, 50, 50, 40)
	assert(ok, "learning a kill works: " .. tostring(err))
	ok, err = pcall(QL.LearnNPC, QL, 123, "Murloc Forager", 5, nil, nil, nil, 60, 60, 40)
	assert(ok, "learning a second kill works: " .. tostring(err))
	local learned = QDB.QueryNPCSingle(123, "spawns")
	assert(Count(learned, 40) == 5, "the Learner's override keeps the database spawns and adds the kill spots (got " .. Count(learned, 40) .. ")")
	ok, err = pcall(QL.LearnObject, QL, 9, "Food Crate", 70, 70, 40, true)
	assert(ok, "learning an object works: " .. tostring(err))
	learned = QDB.QueryObjectSingle(9, "spawns")
	assert(Count(learned, 40) == 2, "the object override keeps the database spawn too (got " .. Count(learned, 40) .. ")")
	assert(Count(saved.objects[9][4], 40) == 1, "the saved learner record holds only what was learned")

	-- switching Data Source Mode to Learner Only and back to Auto brings the database overrides back
	-- (CopyTable called a DeepCopy that was never assigned: "attempt to call upvalue 'DeepCopy'")
	overrides[555] = { "Static NPC", [7] = { [40] = { { 5, 5 } } } }
	ok, err = pcall(QL.ApplyDataSourceMode, QL)
	assert(ok, "applying Auto mode works: " .. tostring(err))
	saved.settings.dataSourceMode = "learner"
	ok, err = pcall(QL.ApplyDataSourceMode, QL)
	assert(ok, "switching to Learner Only works: " .. tostring(err))
	assert(overrides[555] == nil, "Learner Only mode sets the database overrides aside")
	saved.settings.dataSourceMode = "auto"
	ok, err = pcall(QL.ApplyDataSourceMode, QL)
	assert(ok, "switching back to Auto works: " .. tostring(err))
	assert(overrides[555] and overrides[555][1] == "Static NPC", "switching back to Auto brings the database overrides back")

	-- a quest giver learned from a mouseover / target / quest window is saved where the player stood, not where the
	-- NPC is: with a database position that guess adds no second pin (Thork at the Crossroads)
	compiled.npc[3429] = { [40] = { { 51.5, 30.87 } } }
	lenv.QuestieCompat.GetCurrentPlayerPosition = function() return 40, 0.525, 0.33 end -- the next 2% square over
	ok, err = pcall(QL.LearnNPC, QL, 3429, "Thork", 42, nil, 2, nil, nil, nil, 40)
	assert(ok, "learning a quest giver from a mouseover works: " .. tostring(err))
	assert(saved.npcs[3429].spawnSource == "fallback" and Count(saved.npcs[3429][7], 40) == 1, "the mouseover is saved as a guess")
	learned = QDB.QueryNPCSingle(3429, "spawns")
	assert(Count(learned, 40) == 1, "the guess adds no pin next to the database one (got " .. Count(learned, 40) .. ")")
	lenv.QuestieCompat.GetCurrentPlayerPosition = function() return 40, 0.6, 0.6 end
	ok, err = pcall(QL.LearnNPC, QL, 3429, "Thork", 42, nil, 2, nil, nil, nil, 40)
	assert(ok, "learning it again works: " .. tostring(err))
	learned = QDB.QueryNPCSingle(3429, "spawns")
	assert(Count(learned, 40) == 1 and learned[40][1][1] == 51.5 and learned[40][1][2] == 30.87, "the database pin stays the only one, where it is")
	-- a quest giver the database has no position for still gets its learned pin
	ok, err = pcall(QL.LearnNPC, QL, 3430, "New Giver", 10, nil, 2, nil, nil, nil, 40)
	assert(ok, "learning an unknown quest giver works: " .. tostring(err))
	learned = QDB.QueryNPCSingle(3430, "spawns")
	assert(Count(learned, 40) == 1 and learned[40][1][1] == 60, "an NPC missing from the database gets the learned pin")
	-- so does one the database only knows as instance-only ({-1, -1}: no map position)
	compiled.npc[3431] = { [209] = { { -1, -1 } } }
	ok, err = pcall(QL.LearnNPC, QL, 3431, "Instance Giver", 30, nil, 2, nil, nil, nil, 40)
	assert(ok, "learning an instance-only quest giver works: " .. tostring(err))
	assert(Count(QDB.QueryNPCSingle(3431, "spawns"), 40) == 1, "an instance-only NPC keeps its learned pin")
	-- a kill in the same 2% square as a database spawn no longer drags that spawn toward it
	compiled.npc[124] = { [40] = { { 10, 10 } } }
	ok, err = pcall(QL.LearnNPC, QL, 124, "Murloc Forager", 5, nil, nil, nil, 11.5, 11.5, 40)
	assert(ok, "learning a kill next to a database spawn works: " .. tostring(err))
	learned = QDB.QueryNPCSingle(124, "spawns")
	assert(Count(learned, 40) == 1 and learned[40][1][1] == 10 and learned[40][1][2] == 10, "the database spawn stays where it is (got " .. tostring(learned[40][1][1]) .. ", " .. tostring(learned[40][1][2]) .. ")")
	-- after a /reload the saved guesses are restored the same way
	overrides[3429], overrides[3430] = nil, nil
	ok, err = pcall(QL.InjectLearnedData, QL)
	assert(ok, "restoring learned data after a /reload works: " .. tostring(err))
	assert(Count(QDB.QueryNPCSingle(3429, "spawns"), 40) == 1, "the restore leaves the guesses out too (got " .. Count(QDB.QueryNPCSingle(3429, "spawns"), 40) .. ")")
	assert(Count(QDB.QueryNPCSingle(3430, "spawns"), 40) == 1, "the restore keeps the unknown quest giver's pin")
end

-- Modules/QuestieLearner.lua, Redridge Goulash (scoutHeadshot): objectives pointed at the wrong mobs. An item objective
-- going up was tied to the last kill and saved at that objective's position, loot was credited to the current target
-- and replaced the item's database drops, and those drops were added as creature objectives, moving every objective
-- along by one (objectives are paired with the quest log by position, creatures first).
do
	local Stub = setmetatable({}, {})
	getmetatable(Stub).__index = function() return Stub end
	getmetatable(Stub).__call = function() return Stub end
	local compiledItems = { [1080] = { name = "Tough Condor Meat", npcDrops = { 428 } },
	                        [1081] = { name = "Crisp Spider Meat", npcDrops = { 442 } },
	                        [814] = { name = "Flask of Oil", npcDrops = { 114 } } }
	local compiledQuests = { [92] = { [3] = { { 1080 }, { 1081 } } }, [150] = { [3] = { { 814 } } } }
	local objectiveData = { [92] = { { Type = "item", Id = 1080 }, { Type = "item", Id = 1081 } },
	                        [7] = { { Type = "monster", Id = 6 } } }
	local itemFields = { name = 1, npcDrops = 2, objectDrops = 3 }
	local itemOverrides, questOverrides = {}, {}
	local QDB = { itemDataOverrides = itemOverrides, questDataOverrides = questOverrides, npcDataOverrides = {},
	              objectDataOverrides = {}, private = { itemCache = {}, questCache = {}, npcCache = {}, objectCache = {} },
	              QueryNPCSingle = function() end, QueryObjectSingle = function() end,
	              QueryItemSingle = function(id, key) -- like the DB handle: an override's field wins whenever it holds data
	                  local o, field = itemOverrides[id], itemFields[key]
	                  if o and field and o[field] ~= nil and not (type(o[field]) == "table" and next(o[field]) == nil) then return o[field] end
	                  return compiledItems[id] and compiledItems[id][key]
	              end,
	              QueryQuestSingle = function(id, key) return key == "objectives" and compiledQuests[id] or nil end,
	              GetQuest = function(id) return objectiveData[id] and { ObjectiveData = objectiveData[id] } or nil end }
	local modules = { QuestieDB = QDB, QuestiePlayer = { currentQuestlog = {} } }
	local saved = { settings = { enabled = true, learnNpcs = true, learnObjects = true, learnItems = true, learnQuests = true,
	                             minConfidencePins = 1, dataSourceMode = "auto" },
	                npcs = {}, quests = {}, items = {}, objects = {} }
	local env = setmetatable({}, { __index = function(_, k) if _G[k] ~= nil then return _G[k] end return Stub end })
	env._G = env
	env.QuestieLoader = { CreateModule = function(_, n) modules[n] = modules[n] or { private = {} }; return modules[n] end,
	                      ImportModule = function(_, n) modules[n] = modules[n] or setmetatable({ private = {} }, getmetatable(Stub)); return modules[n] end }
	env.Questie = setmetatable({ Debug = function() end, dbLearner = { global = saved }, db = { char = {}, profile = {}, global = {} } },
	                           { __index = function() return Stub end })
	env.QuestieCompat = {}
	env.GetTime = function() return 100 end
	env.time = os.time
	local logQuest, logObjective
	local targetDead = false
	env.GetNumQuestLogEntries = function() return 1 end
	env.QuestieCompat.GetQuestLogTitle = function() return nil, nil, nil, false, nil, nil, nil, logQuest end
	env.GetNumQuestLeaderBoards = function() return 1 end
	env.GetQuestLogLeaderBoard = function() return logObjective[1], logObjective[2], false end
	env.UnitGUID = function() return "0xF130000000000001" end
	env.UnitName = function() return "Tarantula" end
	env.UnitIsDead = function() return targetDead end
	env.GetNumLootItems = function() return 1 end
	env.GetLootSlotInfo = function() return nil, "Odd Part" end
	env.GetLootSlotLink = function() return "|Hitem:9003:0|h[Odd Part]|h" end
	env.GetItemInfo = function() return "Odd Part", nil, nil, 1, 1, nil, nil, nil, nil, nil, nil, 12, 1 end
	local ok, err = pcall(Load, core .. "Modules/QuestieLearner.lua", env)
	assert(ok, "QuestieLearner.lua loads: " .. tostring(err))
	local QL = modules.QuestieLearner
	local function Drops(id) return QDB.QueryItemSingle(id, "npcDrops") end
	-- what a /reload does: learned data first, then the plugins' data (compiledItems stands in for it), then Stage 3
	local function Reload() for id in pairs(itemOverrides) do itemOverrides[id] = nil end; for id in pairs(questOverrides) do questOverrides[id] = nil end; QL.private.pluginDataLoaded = false; QL:InjectLearnedData(); QL:OnPluginDataLoaded() end
	QL:OnPluginDataLoaded() -- the live cases below run with the plugins' data in

	-- a wrong credit: condor meat looted with a whelp targeted
	QL:LearnItem(1080, "Tough Condor Meat", 1, 1, 12)
	QL:LearnItemDrop(1080, 441)
	assert(#Drops(1080) == 1 and Drops(1080)[1] == 428, "the database's drops stay when a learned one comes in (got " .. tostring(Drops(1080)[1]) .. ")")
	assert(saved.items[1080][2] == nil, "the guess isn't saved either, so it can't be shared")
	Reload()
	assert(#Drops(1080) == 1 and Drops(1080)[1] == 428, "and after a /reload")
	assert(itemOverrides[1080] ~= saved.items[1080], "an override is a copy of the learned record (plugins write into overrides)")

	-- an item the database has no drops for still learns them, live and after a /reload
	QL:LearnItem(9001, "Odd Gizmo", 1, 1, 12)
	QL:LearnItemDrop(9001, 777)
	QL:LearnItemDrop(9001, 778)
	assert(#Drops(9001) == 2 and Drops(9001)[1] == 777 and Drops(9001)[2] == 778, "an item without database drops learns them")
	Reload()
	assert(#Drops(9001) == 2, "and keeps them after a /reload")

	-- drops a plugin supplied count as the database's
	itemOverrides[9002] = { "CoA Item", { 500 } }
	QL:LearnItem(9002, "CoA Item", 1, 1, 12)
	QL:LearnItemDrop(9002, 600)
	assert(#Drops(9002) == 1 and Drops(9002)[1] == 500, "a plugin's drops stay too")

	-- an item that starts a quest doesn't bring its learned drops along
	QL:LearnQuest(9201, { [11] = 1080 })
	assert(#Drops(1080) == 1 and Drops(1080)[1] == 428, "a quest-starting item keeps the database's drops")

	-- learned drops don't become creature objectives (that would move every objective along by one)
	saved.quests[92] = { [10] = { [3] = { { 1080 }, { 1081 } } } }
	QL:LearnItemDrop(1081, 428)
	assert(saved.quests[92][10][1] == nil, "a new drop adds no creature objective")
	QL:LearnNPC(441, "Black Dragon Whelp", 5, nil, nil, nil, 50, 50, 40)
	assert(saved.quests[92][10][1] == nil, "a newly learned NPC adds none")
	QL:LearnQuest(9200, { [10] = { [3] = { { 1080 } } } })
	assert(saved.quests[9200][10][1] == nil, "a newly learned quest adds none")

	-- an objective going up, with a kill just before it
	local function Progress(questId, objType, text, killedNpc)
		logQuest = questId
		QL.private.prevObjCounts[questId] = nil
		logObjective = { text .. ": 0/5", objType }
		QL:OnQuestLogUpdate()
		QL.private.recentKills.latest = { credited = true, ts = os.time(), npcId = killedNpc, name = "Mob", x = 50, y = 50, zoneId = 40 }
		logObjective = { text .. ": 1/5", objType }
		QL:OnQuestLogUpdate()
		QL.private.recentKills.latest = nil
	end
	Progress(92, "item", "Crisp Spider Meat", 428)
	assert(saved.quests[92].objIndex == nil, "looting spider meat just after killing a condor doesn't make it a condor objective")
	Progress(7, "monster", "Kobold Vermin slain", 6)
	assert(saved.quests[7] and saved.quests[7].objIndex and saved.quests[7].objIndex[1].id == 6, "a kill objective still learns its mob")
	Progress(9100, "item", "Odd Part", 700)
	assert(saved.quests[9100] and saved.quests[9100].objIndex and saved.quests[9100].objIndex[1].id == 700, "an item objective with no known data still learns the kill")

	-- loot is only credited to a dead target
	QL.ResolveNpcIdFromGuidAndName = function() return 442, "Creature" end
	QL:OnLootOpened()
	assert(saved.items[9003] and saved.items[9003][2] == nil, "a living target gets no credit for the loot")
	targetDead = true
	QL:OnLootOpened()
	assert(saved.items[9003][2] and saved.items[9003][2][1] == 442, "a dead target does")

	-- what older versions saved is cleared on load: objective mappings named after one of the quest's items, and drop links
	saved.quests[103] = { [10] = { [1] = { { 114, "Flask of Oil" }, { 6, "" } }, [3] = { { 814 } } },
	                      objIndex = { [1] = { type = "monster", id = 114, text = "Flask of Oil" } } }
	saved.quests[150] = { objIndex = { [1] = { type = "monster", id = 5, text = "Flask of Oil" } } }
	saved.quests[93] = { [10] = { [1] = { { 441, "" }, { 999, "Real Mob slain" } }, [3] = { { 1080 } } },
	                     objIndex = { [2] = { type = "monster", id = 999, text = "Real Mob slain" } } }
	saved.quests[94] = { [10] = { [1] = { { 441, "" } }, [3] = { { 1080 } } } }
	saved.items[1080][2] = { 441 } -- as older versions saved it
	Reload()
	local q = saved.quests[103]
	assert(q.objIndex == nil and #q[10][1] == 1 and q[10][1][1][1] == 6, "the item objective's saved mob is cleared, a real kill objective stays")
	assert(saved.quests[150].objIndex == nil, "the quest's item objectives also come from the database")
	q = saved.quests[93]
	assert(#q[10][1] == 1 and q[10][1][1][1] == 999 and q.objIndex[2].id == 999, "a drop link is cleared, a real kill objective stays")
	assert(saved.quests[94][10][1] == nil, "a list left empty goes away, so nothing moves along")

	-- stock items only arrive with the database plugins, after the first InjectLearnedData, so it can't name them yet:
	-- the cleanup runs again from Stage 3, on the saved record and on a separate override
	local flask = compiledItems[814]
	compiledItems[814] = nil
	local function Mapped() return { [1] = { type = "monster", id = 114, text = "Flask of Oil" } } end
	saved.quests[151] = { [10] = { [3] = { { 814 } } }, objIndex = Mapped() }
	saved.quests[152] = { [10] = { [3] = { { 814 } } }, objIndex = Mapped() }
	Reload()
	assert(saved.quests[151].objIndex ~= nil, "the first load can't name the item yet")
	questOverrides[152] = { [10] = { [1] = { { 114, "Flask of Oil" } }, [3] = { { 814 } } }, objIndex = Mapped() }
	QDB.private.questCache[151] = "cached"
	compiledItems[814] = flask
	QL:ForgetLearnedItemObjectiveMobs()
	assert(saved.quests[151].objIndex == nil, "once the plugins' data is in, the saved mapping is cleared")
	assert(QDB.private.questCache[151] == nil, "and the quest is rebuilt without it")
	assert(questOverrides[152].objIndex == nil and questOverrides[152][10][1] == nil, "a separate override is cleared too")
	local init = assert(io.open(core .. "Modules/QuestieInit.lua", "rb"))
	local initText = init:read("*a")
	init:close()
	local stage3 = initText:sub((assert(initText:find("QuestieInit.Stages[3] =", 1, true))))
	local _, called = stage3:find("QuestieLearner:OnPluginDataLoaded()", 1, true)
	local compiled = stage3:find("QuestieDB:Initialize()", 1, true)
	local nextStage = stage3:find("QuestieInit.Stages[4]", 1, true)
	assert(called and compiled and called > compiled and (not nextStage or called < nextStage), "Stage 3 runs the cleanup after the plugins and the database")

	-- Learner Only is unchanged
	saved.settings.dataSourceMode = "learner"
	saved.items[1080][2] = { 441 }
	saved.quests[104] = { [10] = { [1] = { { 114, "Flask of Oil" } }, [3] = { { 814 } } },
	                      objIndex = { [1] = { type = "monster", id = 114, text = "Flask of Oil" } } }
	Reload()
	assert(saved.quests[104].objIndex and #saved.quests[104][10][1] == 1, "Learner Only keeps its mappings")
	assert(itemOverrides[1080][2] and itemOverrides[1080][2][1] == 441, "Learner Only uses the learned drops")
	saved.quests[153] = { [10] = { [3] = { { 814 } } }, objIndex = Mapped() }
	QL:ForgetLearnedItemObjectiveMobs()
	assert(saved.quests[153].objIndex ~= nil, "Learner Only keeps its mappings from Stage 3 too")
	saved.quests[95] = { [10] = { [3] = { { 1080 } } } }
	QL:LearnItemDrop(1080, 442)
	assert(saved.quests[95][10][1] and saved.quests[95][10][1][1][1] == 441 and saved.quests[95][10][1][2][1] == 442, "Learner Only still links drops to quests")
	Progress(92, "item", "Crisp Spider Meat", 428)
	assert(saved.quests[92].objIndex and saved.quests[92].objIndex[1].id == 428, "Learner Only still ties item objectives to kills")

	-- the database plugins' data lives in the overrides and isn't in the Stage 1 snapshot: once it's in, no learner
	-- setting or mode change may restore that snapshot (it wiped all stock data until a /reload)
	saved.settings.dataSourceMode = "auto"
	QL.private.pluginDataLoaded = false
	QL:ApplyDataSourceMode()
	itemOverrides[7000] = { "Stock Item", { 123 } }
	saved.quests[154] = { [10] = { [3] = { { 814 } } }, objIndex = Mapped() }
	QL:OnPluginDataLoaded()
	assert(saved.quests[154].objIndex == nil, "the plugins' data arriving runs the cleanup")
	for _, mode in ipairs({ "learner", "static", "none", "auto" }) do
		saved.settings.dataSourceMode = mode
		QL:ApplyDataSourceMode()
		assert(itemOverrides[7000] and itemOverrides[7000][1] == "Stock Item", "stock data survives a switch to " .. mode)
	end
	local popup
	env.StaticPopup_Show = function(name) popup = name end
	QL:ClearAllData()
	assert(popup == "QUESTIE_RELOAD", "resetting learned data asks for a reload")
	assert(itemOverrides[7000], "and doesn't wipe the stock data")
	assert(next(saved.quests) == nil, "and the learned data is gone")
	local options = assert(io.open(core .. "Modules/Options/DatabaseTab/QuestieOptionsDatabase.lua", "rb"))
	local optionsText = options:read("*a")
	options:close()
	local setter = optionsText:sub((assert(optionsText:find("settings.dataSourceMode = v", 1, true))))
	setter = setter:sub(1, (assert(setter:find("end,", 1, true))))
	assert(setter:find('StaticPopup_Show("QUESTIE_RELOAD")', 1, true) and not setter:find("ApplyLearnerMode", 1, true),
		"changing Data Source Mode asks for a reload instead of applying in session")
end

-- Modules/QuestieLearner.lua, Stolen Booty (Konferge): Shipment of Boots only comes from a crate, but the map had pins on
-- every Southsea Cannoneer. Loot is credited to a dead target, and the crate sits among them. Learned drops went into the
-- item's override at Stage 1, before the plugins load, and a plugin only writes the fields it has, so an item with a blank
-- NPC-drop field kept them. They were also saved and sent to other players. Loads the real Learner and plugin API.
do
	local Stub = setmetatable({}, {})
	getmetatable(Stub).__index = function() return Stub end
	getmetatable(Stub).__call = function() return Stub end
	local itemFields = { name = 1, npcDrops = 2, objectDrops = 3, itemDrops = 4, vendors = 14 }
	local itemOverrides = {}
	local QDB = { itemDataOverrides = itemOverrides, questDataOverrides = {}, npcDataOverrides = {}, objectDataOverrides = {},
	              private = { itemCache = {}, questCache = {}, npcCache = {}, objectCache = {} },
	              QueryNPCSingle = function() end, QueryObjectSingle = function() end, QueryQuestSingle = function() end,
	              QueryItemSingle = function(id, key) -- like the DB handle: an override's field wins whenever it holds data
	                  local o, field = itemOverrides[id], itemFields[key]
	                  if o and field and o[field] ~= nil and not (type(o[field]) == "table" and next(o[field]) == nil) then return o[field] end
	              end }
	local modules = { QuestieDB = QDB, QuestiePlayer = { currentQuestlog = {} } }
	local saved = { settings = { enabled = true, learnNpcs = true, learnObjects = true, learnItems = true, learnQuests = true,
	                             minConfidencePins = 1, dataSourceMode = "auto" },
	                npcs = {}, quests = {}, items = {}, objects = {} }
	local env = setmetatable({}, { __index = function(_, k) if _G[k] ~= nil then return _G[k] end return Stub end })
	env._G = env
	env.QuestieLoader = { CreateModule = function(_, n) modules[n] = modules[n] or { private = {} }; return modules[n] end,
	                      ImportModule = function(_, n) modules[n] = modules[n] or setmetatable({ private = {} }, getmetatable(Stub)); return modules[n] end }
	env.Questie = setmetatable({ Debug = function() end, dbLearner = { global = saved }, db = { char = {}, profile = {}, global = {} } },
	                           { __index = function() return Stub end })
	env.QuestieCompat = {}
	env.GetTime = function() return 100 end
	env.time = os.time
	env.UnitGUID = function() return "0xF130000000000001" end
	env.UnitName = function() return "Southsea Cannoneer" end
	env.UnitIsDead = function() return true end
	env.GetNumLootItems = function() return 1 end
	env.GetLootSlotInfo = function() return nil, "Shipment of Boots" end
	env.GetLootSlotLink = function() return "|Hitem:5076:0|h[Shipment of Boots]|h" end
	env.GetItemInfo = function() return "Shipment of Boots", nil, nil, 1, 0, nil, nil, nil, nil, nil, nil, 12, 0 end
	local ok, err = pcall(Load, core .. "Modules/Libs/QuestiePluginAPI.lua", env)
	assert(ok, "QuestiePluginAPI.lua loads: " .. tostring(err))
	ok, err = pcall(Load, core .. "Modules/QuestieLearner.lua", env)
	assert(ok, "QuestieLearner.lua loads: " .. tostring(err))
	local QL = modules.QuestieLearner
	QL.ResolveNpcIdFromGuidAndName = function() return 3382, "Creature" end
	local plugin = modules.QuestiePluginAPI:RegisterPlugin("StolenBootyTest")
	local function Stock() -- fresh tables each time: a plugin's record can become the override itself
		return { [5076] = { "Shipment of Boots", nil, { 3767 }, nil, nil, nil, nil, nil, 1, 0, 0, 12, 0 }, -- as in the WotLK database
		         [9301] = { "Sold Part", [14] = { 8001 } },
		         [9302] = { "Boxed Part", [4] = { 8002 } },
		         [9303] = { "Real Drop", { 8003 } },
		         [9304] = { "Plain Item", [12] = 12 } } -- the database has the item but no source for it
	end
	local function Stage1()
		for id in pairs(itemOverrides) do itemOverrides[id] = nil end
		QL.private.pluginDataLoaded = false
		QL:InjectLearnedData()
	end
	local function Finish()
		plugin:InjectDatabase("ITEM", Stock())
		QL:OnPluginDataLoaded()
	end
	local function Login() Stage1(); Finish() end -- a login or /reload, in the real order
	local function Field(id, key) return QDB.QueryItemSingle(id, key) end

	-- the report: a saved guess on an item that only comes from an object
	saved.items[5076] = { "Shipment of Boots", { 3382 }, questRelevant = true }
	Login()
	local shown = Field(5076, "npcDrops")
	assert(shown == nil, "the Cannoneers get no pins for the crate's boots (got " .. tostring(shown and shown[1]) .. ")")
	assert(Field(5076, "objectDrops")[1] == 3767, "the crate keeps its pin")
	assert(saved.items[5076][2] == nil, "the saved guess is cleared, so it isn't sent to other players again")
	assert(saved.items[5076][1] == "Shipment of Boots" and saved.items[5076].questRelevant, "the rest of the record stays")
	Login()
	assert(Field(5076, "npcDrops") == nil, "and it stays gone on the next load")

	-- the corpse still targeted while opening the crate
	QL:OnLootOpened()
	assert(saved.items[5076][2] == nil, "looting the crate beside a corpse records no drop")
	assert(Field(5076, "npcDrops") == nil, "and adds no pin")

	-- the other kinds of known source
	for _, id in ipairs({ 9301, 9302, 9303 }) do
		saved.items[id] = { "Item", { 999 }, questRelevant = true }
	end
	Login()
	assert(Field(9301, "npcDrops") == nil and Field(9301, "vendors")[1] == 8001, "a vendor counts as a source")
	assert(Field(9302, "npcDrops") == nil and Field(9302, "itemDrops")[1] == 8002, "so does being inside another item")
	assert(#Field(9303, "npcDrops") == 1 and Field(9303, "npcDrops")[1] == 8003, "and the database's own drops")
	assert(saved.items[9301][2] == nil and saved.items[9302][2] == nil and saved.items[9303][2] == nil, "their guesses are cleared too")

	-- items with no known source still learn, live and across loads
	saved.items[9304] = { "Plain Item", { 777 }, questRelevant = true }
	saved.items[9305] = { "Odd Gizmo", { 778 }, questRelevant = true }
	Login()
	assert(Field(9304, "npcDrops") and Field(9304, "npcDrops")[1] == 777, "an item with no source uses its learned drop")
	assert(Field(9305, "npcDrops") and Field(9305, "npcDrops")[1] == 778, "so does one the database doesn't have")
	QL:LearnItemDrop(9304, 779)
	assert(#saved.items[9304][2] == 2 and #Field(9304, "npcDrops") == 2, "its own list doesn't count as a known source")
	Login()
	assert(#Field(9304, "npcDrops") == 2 and #saved.items[9304][2] == 2, "both survive the next load")

	-- before the plugins are in, nothing is known: no learned drops go in, and a credit this early waits for Stage 3
	Stage1()
	assert(itemOverrides[9304] and itemOverrides[9304][2] == nil, "Stage 1 adds no learned drops")
	QL:LearnItemDrop(5076, 3382)
	assert(saved.items[5076][2] and saved.items[5076][2][1] == 3382, "a credit before the plugins load can't be judged yet")
	assert(not (itemOverrides[5076] and itemOverrides[5076][2]), "and doesn't reach the override")
	Finish()
	assert(saved.items[5076][2] == nil and Field(5076, "npcDrops") == nil, "Stage 3 judges it")

	-- players on older versions still send guesses
	QL:_ApplyIncomingNetworkMerge("ITEM", 5076, { "Shipment of Boots", { 3382 }, questRelevant = true }, "UPDATE")
	assert(saved.items[5076][2] == nil, "another player's guess isn't merged into a record")
	saved.items[5076] = nil
	QL:_ApplyIncomingNetworkMerge("ITEM", 5076, { "Shipment of Boots", { 3382 }, questRelevant = true }, "NEW")
	assert(saved.items[5076] and saved.items[5076][2] == nil, "or kept in a new one")
	QL:_ApplyIncomingNetworkMerge("ITEM", 9304, { "Plain Item", { 780 }, questRelevant = true }, "UPDATE")
	assert(#saved.items[9304][2] == 3, "an item with no known source still takes them")

	-- other modes are unchanged
	saved.items[5076][2] = { 3382 }
	saved.settings.dataSourceMode = "static"
	Login()
	assert(Field(5076, "npcDrops") == nil and saved.items[5076][2][1] == 3382, "Static Only neither shows nor clears them")
	saved.settings.dataSourceMode = "learner"
	Login()
	assert(Field(5076, "npcDrops") and Field(5076, "npcDrops")[1] == 3382 and saved.items[5076][2][1] == 3382, "Learner Only still uses them")
	QL:LearnItemDrop(5076, 3383)
	assert(#saved.items[5076][2] == 2, "and still records them")
	saved.settings.dataSourceMode = "auto"
	saved.settings.enabled = false
	Login()
	assert(Field(5076, "npcDrops") == nil and #saved.items[5076][2] == 2, "with the learner off, saved data is left alone")
end

-- Modules/Options/CreditsTab/QuestieOptionsCredits.lua: the Credits tab says which coa-questie release this is, so players
-- can tell us what they're running. Upstream's own version number stays 1.6.4 whatever we release.
do
	local tabs = {}
	local env = setmetatable({}, { __index = _G })
	env.QuestieLoader = { ImportModule = function(_, n)
		if n == "QuestieOptions" then return { tabs = tabs } end
		return function(text) return text end -- l10n
	end }
	env.Questie = { Colorize = function(_, text) return text end }
	local ok, err = pcall(Load, core .. "Modules/Options/CreditsTab/QuestieOptionsCredits.lua", env)
	assert(ok, "QuestieOptionsCredits.lua loads: " .. tostring(err))
	local args = tabs.credits:Initialize().args
	assert(args.coa_version and args.coa_version.type == "description", "the Credits tab has a CoA version line")
	assert(args.coa_version.name():match("^CoA Version: %d+%.%d+"), "it shows a version number")
	assert(args.credits_header.order < args.coa_version.order and args.coa_version.order < args.maintainer_group.order,
		"it sits under the Credits header, above Project Maintainer")
end

-- Compat/HBD.lua: for maps Questie has no size for, the only backup is a real HereBeDragons library. It used to scan
-- every global table and take the first with a mapData field, so another addon's table in a different format
-- crashed the tracker every 5 seconds ("arithmetic on local 'width' (a table value)", Raf, Dire Maul).
do
	local Stub = setmetatable({}, {})
	getmetatable(Stub).__index = function() return Stub end
	getmetatable(Stub).__call = function() return Stub end
	local function LoadHBD(globals, libs, extraMaps)
		local env = setmetatable({}, { __index = function(_, k)
			if _G[k] ~= nil then return _G[k] end
			if k ~= "mapData" then return Stub end
		end })
		env._G = env
		env.GetCVar = function() return "0" end
		env.LibStub = function(name) return libs and libs[name] end
		local maps = { [1411] = { 5000, 3000, 1000, 500, instance = 1 }, [999] = { 0, 0, 0, 0, instance = -1 } }
		for id, data in pairs(extraMaps or {}) do maps[id] = data end
		env.QuestieCompat = { UiMapData = maps, worldMapData = {} }
		for name, value in pairs(globals or {}) do env[name] = value end
		Load(core .. "Compat/HBD.lua", env)
		return env.QuestieCompat.HBD, env
	end
	-- the entry from the error report: a list of tables plus named sizes of 0
	local function ForeignEntry()
		local entry = { width = 0, height = 0, xOffset = 0, yOffset = 0 }
		for i = 1, 15 do entry[i] = {} end
		return entry
	end
	-- the table itself: Astrolabe's global WorldMapSize, shipped with Zygor, answers every missing key with that entry
	local function AstrolabeMaps()
		local zeroData
		zeroData = { xOffset = 0, height = 0, yOffset = 0, width = 0, __index = function() return zeroData end }
		setmetatable(zeroData, zeroData)
		for i = 1, 15 do zeroData[i] = zeroData end
		return setmetatable({}, zeroData), zeroData
	end
	local function NoPosition(hbd, zone, why)
		local x, y, instance = hbd:GetWorldCoordinatesFromZone(-0.01, -0.01, zone)
		assert(x == nil and y == nil and instance == nil, why .. ": no world position")
		x, y = hbd:GetZoneCoordinatesFromWorld(100, 100, zone)
		assert(x == nil and y == nil, why .. ": no zone position")
	end

	-- Astrolabe's table is never used, whether it loaded after Questie (the report) or before
	local hbd, env = LoadHBD()
	env.WorldMapSize = AstrolabeMaps()
	NoPosition(hbd, 234, "Astrolabe's table, loaded later")
	local maps, zeroData = AstrolabeMaps()
	hbd = LoadHBD({ WorldMapSize = maps })
	NoPosition(hbd, 234, "Astrolabe's table, loaded first")
	assert(zeroData[1] == zeroData and zeroData[2] == zeroData, "the bounds override leaves Astrolabe's table alone")

	-- Questie's own maps still convert both ways, and a map with no size still gives nothing
	local x, y, instance = hbd:GetWorldCoordinatesFromZone(0.5, 0.5, 1411)
	assert(x == -1500 and y == -1000 and instance == 1, "a known map still converts to world coordinates")
	x, y = hbd:GetZoneCoordinatesFromWorld(-1500, -1000, 1411)
	assert(x == 0.5 and y == 0.5, "a known map still converts back")
	NoPosition(hbd, 999, "a map with no size")

	-- a real library still fills in missing maps
	hbd = LoadHBD(nil, { ["HereBeDragons-2.0"] = { mapData = { [234] = { 1000, 500, 200, 100, instance = 1 } } } })
	x, y, instance = hbd:GetWorldCoordinatesFromZone(0.5, 0.5, 234)
	assert(x == -300 and y == -150 and instance == 1, "a real library still fills in a missing map")
	x, y = hbd:GetZoneCoordinatesFromWorld(-300, -150, 234)
	assert(x == 0.5 and y == 0.5, "a real library's map still converts back")

	-- map data in the wrong format counts as no data, wherever it comes from
	hbd = LoadHBD(nil, { ["HereBeDragons-2.0"] = { mapData = { [234] = ForeignEntry() } } },
		{ [235] = ForeignEntry(), [236] = { 100, 100 } })
	NoPosition(hbd, 234, "wrong format in a library")
	NoPosition(hbd, 235, "wrong format in Questie's own table")
	NoPosition(hbd, 236, "bounds missing from Questie's own table")

	-- pins are placed from the map's size when they were drawn: if something resizes the map afterwards (Mapster, Raf and
	-- ChaOs: off-mark until the map is reopened), they're redrawn as soon as the size differs, and only then
	local redraws, onUpdate, visible = 0, nil, false
	local width, height, scale = 1000, 660, 1
	local updateFrame = setmetatable({ SetScript = function(_, name, fn) if name == "OnUpdate" then onUpdate = fn end end },
		{ __index = function() return function() return Stub end end })
	LoadHBD({
		CreateFrame = function() return updateFrame end,
		QuestieLoader = { ImportModule = function()
			return { GetScaleValue = function() redraws = redraws + 1; return 1 end, utils = { RescaleIcon = function() end } }
		end },
		WorldMapFrame = { IsVisible = function() return visible end },
		WorldMapButton = { GetScale = function() return scale end, GetWidth = function() return width end,
		                   GetHeight = function() return height end },
	})
	local function Tick() pcall(onUpdate, updateFrame, 0.01) end -- the minimap half has no game behind it here
	assert(onUpdate, "the pin frame has its update handler")
	Tick()
	assert(redraws == 0, "a closed map isn't redrawn")
	visible = true
	Tick()
	assert(redraws == 1, "the first frame with the map open sets the size")
	Tick()
	Tick()
	assert(redraws == 1, "an unchanged map isn't redrawn (got " .. redraws .. ")")
	width = 800
	Tick()
	assert(redraws == 2, "a new width redraws")
	height = 500
	Tick()
	assert(redraws == 3, "a new height redraws")
	scale = 0.8
	Tick()
	assert(redraws == 4, "a new scale redraws")
	Tick()
	assert(redraws == 4, "and once is enough")
	visible = false
	width = 1000
	Tick()
	assert(redraws == 4, "a map resized while closed waits")
	visible = true
	Tick()
	assert(redraws == 5, "and is redrawn when it opens")
end

-- AscensionLoader.lua: registers the plugin at PLAYER_LOGIN only on Ascension.
local function Registers(realm, ascensionClient)
	local env = Env(realm, ascensionClient)
	env.print = function() end
	local onEvent, registered
	env.CreateFrame = function()
		return { RegisterEvent = function() end, UnregisterEvent = function() end,
		         SetScript = function(self, _, f) onEvent = f end }
	end
	local plugin = setmetatable({}, { __index = function() return function() end end })
	local api = { RegisterPlugin = function(_, name) registered = name; return plugin end }
	env.QuestieLoader = { ImportModule = function(_, name) if name == "QuestiePluginAPI" then return api end end }
	Load(db .. "AscensionLoader.lua", env, "Questie-X-AscensionDB", {})
	assert(onEvent, "the loader waits for PLAYER_LOGIN")
	onEvent({ UnregisterEvent = function() end }, "PLAYER_LOGIN")
	return registered
end
assert(Registers("Nozdormu", true) == "Ascension", "the Ascension plugin registers on CoA")
assert(Registers("Nozdormu", false) == nil, "the Ascension plugin stays off on a stock client")

print("Questie-X CoA regression passed (detection, maps, pins, runtime mode, turn-ins, tracker re-link, DB init window, kill-credit ids, arrow targets, tracker empty line, learned spawns, mode switch, quest giver guesses, item objectives, object-only drops, credits version, foreign map data)")
