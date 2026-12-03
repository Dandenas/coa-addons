-- Regression for coa-zygor's CoA starter steps (CoAGuides.lua + Guides\CoAStarterSteps.lua).
-- Loads the real guide files and Zygor's real parser with stand-ins for the game API, adds the steps,
-- and checks what stock, CoA and Wildcard characters see, plus the "letter not offered" watcher.
-- Usage: lua5.1 test_coa_guides.lua <ZygorGuidesViewerRM folder> [folder with CoAGuides.lua + CoAStarterSteps.lua]
local root = arg[1]
local src = arg[2] or root
local codeFile = src .. "/CoAGuides.lua"
local dataFile = arg[2] and (src .. "/CoAStarterSteps.lua") or (root .. "/Guides/CoAStarterSteps.lua")

local fails, passes = 0, 0
local function check(cond, msg)
	if cond then passes = passes + 1 else fails = fails + 1; print("FAIL: " .. msg) end
end

-- game API stand-ins
tinsert, tremove = table.insert, table.remove
wipe = function(t) for k in pairs(t) do t[k] = nil end return t end
strsplit = function(d, s) local o = {} for p in (s .. d):gmatch("(.-)" .. d) do o[#o + 1] = p end return unpack(o) end
strtrim = function(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end
hooksecurefunc = function() end
debugstack = function() return "" end
local L = setmetatable({}, { __index = function(_, k) return k end })
function ZygorGuidesViewer_L() return L end
local ident = { __index = function(_, k) return k end }
local race, class, faction, level = "Human", "MAGE", "Alliance", 2
function UnitRace() return race, race end
function UnitClass() return class, class end
function UnitLevel() return level end
function UnitFactionGroup() return faction end
function GetLocale() return "enUS" end
local npcGuid, npcName, gossip, greeting, detail
function UnitGUID() return npcGuid end
function UnitName() return npcName end
function GetGossipAvailableQuests() return unpack(gossip or {}) end
function GetNumAvailableQuests() return #(greeting or {}) end
function GetAvailableTitle(i) return greeting[i] end
function GetTitleText() return detail end
-- for the Eversong guide's own Lua conditions (empty quest log, no items, buffs or vehicle)
function GetNumQuestLogEntries() return 0 end
function GetItemCount() return 0 end
function GetNumSkillLines() return 0 end
function GetSubZoneText() return "" end
GetMinimapZoneText, GetZoneText, GetRealZoneText = GetSubZoneText, GetSubZoneText, GetSubZoneText
function UnitExists() return nil end
UnitBuff, UnitDebuff, UnitInVehicle, GetAchievementInfo = UnitExists, UnitExists, UnitExists, UnitExists
local handler
function CreateFrame()
	return { RegisterEvent = function() end, SetScript = function(_, _, fn) handler = fn end }
end

local function NewZGV()
	ZGV = setmetatable({ db = { profile = {}, char = {} }, L = L, registeredguides = {}, IMAGESDIR = "",
		completedQuests = {}, questsbyid = {}, instantQuests = {} }, { __index = function() return nil end })
	ZygorGuidesViewer = ZGV
	ZGV.BZL, ZGV.BSZL = setmetatable({}, ident), setmetatable({}, ident)
	function ZGV:GetQuestName(id, name) return name end
	function ZGV:RaceClassMatch(fit) -- same logic as ZygorGuidesViewer.lua
		if type(fit) == "table" then for _, v in ipairs(fit) do if self:RaceClassMatch(v) then return true end end return false end
		fit = fit:upper()
		local neg = fit:sub(1, 1) == "!"
		if neg then fit = fit:sub(2) end
		local r = race:upper() == fit or class:upper() == fit or (race:upper() .. " " .. class:upper()) == fit
		if neg then return not r end
		return r
	end
	function ZGV:RegisterGuide(title, data, extra) -- the parts of the real one that matter here
		local raw = type(data) == "table" and (extra or "") or data
		tinsert(self.registeredguides, { title = title, rawdata = raw, parsed = false })
	end
	assert(pcall(dofile, root .. "/Functions.lua"))
	assert(pcall(dofile, root .. "/Parser.lua"))
end

local GUIDEFILES = {
	Alliance = { "Leveling/ZygorGuidesAlliance.lua" },
	Horde = { "Leveling/ZygorGuidesHorde.lua", "Retail/Leveling/ZygorLevelingHordeCLASSIC.lua" },
}
-- load one faction's guides as the game would, keep the original text, then add the CoA steps
local function Load(fac, withSteps)
	NewZGV()
	faction = fac
	dofile(codeFile)
	for _, f in ipairs(GUIDEFILES[fac]) do dofile(root .. "/Guides/" .. f) end
	local orig = {}
	for _, g in ipairs(ZGV.registeredguides) do orig[g.title] = g.rawdata end
	if withSteps ~= false then dofile(dataFile) end
	return orig
end

local function Guide(title)
	for _, g in ipairs(ZGV.registeredguides) do if g.title == title then return g end end
end

-- visible steps for the current race/class: { "accept:15 turnin:7", ... }
local function Visible(raw)
	local ok, g, err = pcall(ZGV.ParseEntry, ZGV, raw)
	assert(ok and type(g) == "table", "parse failed: " .. tostring(g) .. " " .. tostring(err))
	local out = {}
	for _, s in ipairs(g.steps) do
		local req = true
		if s.requirement then req = ZGV:RaceClassMatch(s.requirement) end
		if req and not (s.condition_visible and not s.condition_visible()) then
			local d = {}
			for _, goal in ipairs(s.goals) do
				if goal.questid then d[#d + 1] = goal.action .. ":" .. goal.questid end
			end
			out[#out + 1] = table.concat(d, " ")
		end
	end
	return out
end
local function Has(vis, what)
	for _, s in ipairs(vis) do
		if (" " .. s .. " "):find(" " .. what .. " ", 1, true) then return true end
	end
end

local A, H = "Zygor's Alliance Leveling Guides\\", "Zygor's Horde Leveling Guides\\"
-- guide, race, giver, the 21 shared actions the class-gated steps held
local GUIDES = {
	{ A .. "Human (1-13)", "Human", 197, { "turnin:7", "accept:15" } },
	{ A .. "Night Elf (1-13)", "NightElf", 2079, { "turnin:456", "accept:457" } },
	{ A .. "Gnome (1-13)", "Gnome", 658, { "turnin:179", "accept:233", "accept:170" } },
	{ A .. "Dwarf (1-13)", "Dwarf", 658, { "turnin:179", "accept:233", "accept:170" } },
	{ A .. "Draenei (1-13)", "Draenei", 16477, {} },
	{ H .. "Undead (1-13)", "Scourge", 1569, { "turnin:364", "accept:3901", "accept:376" } },
	{ H .. "Tauren (1-13)", "Tauren", 2980, { "turnin:747", "accept:750" } },
	{ H .. "Orc (1-13)", "Orc", 3143, { "turnin:788", "accept:789" } },
	{ H .. "Troll (1-13)", "Troll", 3143, { "turnin:788", "accept:789" } },
	{ H .. "Blood Elf (1-13)", "BloodElf", 15278, {} },
	{ "Leveling Guides\\Starter Guides (1-12)\\Eversong Woods (1-13) [Blood Elf Starter]", "BloodElf", 15278,
		{ "accept:8330", "accept:8345" } },
}
local STOCK = { "WARRIOR", "PALADIN", "HUNTER", "ROGUE", "PRIEST", "SHAMAN", "MAGE", "WARLOCK", "DRUID" }

local shared, lettersChecked = 0, 0
for _, fac in ipairs({ "Alliance", "Horde" }) do
	local orig = Load(fac)
	local CoA = ZGV.CoAGuides
	-- the other faction's guides aren't registered: their entries are skipped quietly
	local want = fac == "Alliance" and 5 or 6
	check(#CoA.added == want and #CoA.missed == 11 - want, fac .. ": added " .. #CoA.added .. ", skipped " .. table.concat(CoA.missed, ", "))
	for _, G in ipairs(GUIDES) do
		local g = G[1] and Guide(G[1])
		if g then
			local name = G[1]:match("([^\\]+)$")
			check(g.rawdata ~= orig[G[1]], name .. ": no steps added")
			race = G[2]
			level = 2
			-- stock classes with their own gated version: exactly the same visible steps as before;
			-- stock classes without one (Human Hunter and such): the shared step only
			for _, c in ipairs(STOCK) do
				class = c
				local before, after = Visible(orig[G[1]]), Visible(g.rawdata)
				if #G[4] == 0 or Has(before, G[4][1]) then
					check(table.concat(before, "\n") == table.concat(after, "\n"), name .. " " .. c .. ": visible steps changed")
				else
					check(#after == #before + 1 and Has(after, G[4][1]), name .. " " .. c .. " (no own version): want the shared step only")
				end
			end
			-- Wildcard: the shared step only
			class = "HERO"
			local before, after = Visible(orig[G[1]]), Visible(g.rawdata)
			check(#after - #before == (#G[4] > 0 and 1 or 0), name .. " HERO: " .. (#after - #before) .. " extra steps")
			for _, act in ipairs(G[4]) do
				check(not Has(before, act), name .. ": " .. act .. " was already visible to HERO (no gap?)")
				check(Has(after, act), name .. " HERO: missing " .. act)
			end
			-- each CoA class: shared step + its letter and trainer turn-in
			local letters = {}
			for id, l in pairs(CoA.letters) do if l.giver == G[3] then letters[#letters + 1] = id end end
			check(#letters > 0, name .. ": no letters for giver " .. G[3])
			for _, id in ipairs(letters) do
				local cls = CoA.letters[id].classes:match(",([^,]+),")
				class = cls
				local vis = Visible(g.rawdata)
				check(Has(vis, "accept:" .. id) and Has(vis, "turnin:" .. id), name .. " " .. cls .. ": letter " .. id .. " not shown")
				for _, act in ipairs(G[4]) do check(Has(vis, act), name .. " " .. cls .. ": missing " .. act) end
				local extra = #vis - #Visible(orig[G[1]])
				local mine = 0
				for _, other in pairs(CoA.letters) do if other.giver == G[3] and other.classes:find("," .. cls .. ",", 1, true) then mine = mine + 1 end end
				check(extra == (#G[4] > 0 and 1 or 0) + 2 * mine, name .. " " .. cls .. ": " .. extra .. " extra steps")
				lettersChecked = lettersChecked + 1
			end
			shared = shared + #G[4]
		end
	end
end
check(shared == 21, "shared actions covered: " .. shared .. " (want 21)")
print(("letters shown to their class: %d guide/letter pairs"):format(lettersChecked))

-- spot checks on the data
Load("Alliance")
local human = Guide(A .. "Human (1-13)").rawdata
check(human:find("..accept Solar Scripture##49986", 1, true) and human:find(".talk Chaplain Nysoni##50286\n\t\t..turnin Solar Scripture##49986", 1, true),
	"Human: Solar Scripture 49986 -> Chaplain Nysoni 50286")
check(Guide(A .. "Gnome (1-13)").rawdata:find(".talk Zipak Cogweight##9300151", 1, true), "Gnome: Reaper trainer Zipak Cogweight")
race, class = "Human", "SUNCLERIC"
local vis = Visible(human)
local iShared, iAccept, iTurnin
for i, s in ipairs(vis) do
	if s == "turnin:7 accept:15" then iShared = i end
	if s == "accept:49986" then iAccept = i end
	if s == "turnin:49986" then iTurnin = i end
end
check(iShared and iAccept == iShared + 1 and iTurnin == iAccept + 1, "Human SUNCLERIC: shared step, letter, trainer in order")

-- an Alliance-only load leaves the Horde entries alone, no errors
check(#ZGV.CoAGuides.added == 5 and #ZGV.CoAGuides.missed == 6, "Alliance load: 5 added, 6 skipped (Horde guides)")

-- a changed guide: anchor gone -> guide left as is
NewZGV(); faction = "Alliance"; dofile(codeFile)
ZGV:RegisterGuide(A .. "Human (1-13)", "step\n\tgoto 1,1\n")
dofile(dataFile)
check(Guide(A .. "Human (1-13)").rawdata == "step\n\tgoto 1,1\n", "changed guide left untouched")

-- the "not offered" watcher
Load("Alliance")
local CoA = ZGV.CoAGuides
local function Talk(event, npc, name) npcGuid = npc and ("0xF130%06X000123"):format(npc) or nil; npcName = name; handler(nil, event) end
race, class, level = "Human", "SUNCLERIC", 2
gossip = { "Investigate Echo Ridge", 2, nil }
Talk("GOSSIP_SHOW", 197, "Marshal McBride")
check(CoA:Offered(49986), "no judgement before the unlock quest is done")
ZGV.completedQuests[7] = true
level = 1
Talk("GOSSIP_SHOW", 197, "Marshal McBride")
check(CoA:Offered(49986), "no judgement below the letter's minimum level")
level = 2
Talk("GOSSIP_SHOW", 197, "Marshal McBride")
check(not CoA:Offered(49986), "gossip without the letter -> not offered")
check(CoA:Offered(49990), "another class's letter is left alone")
local step
for _, s in ipairs(ZGV:ParseEntry(Guide(A .. "Human (1-13)").rawdata).steps) do
	for _, goal in ipairs(s.goals) do if goal.action == "accept" and goal.questid == 49986 then step = s end end
end
check(step and step.condition_visible and not step.condition_visible(), "letter step hides itself when not offered")
gossip = { "Solar Scripture", 2, nil }
Talk("GOSSIP_SHOW", 197, "Marshal McBride")
check(CoA:Offered(49986) and step.condition_visible(), "letter seen later -> offered again")
greeting = { "Investigate Echo Ridge" }
Talk("QUEST_GREETING", 197, "Marshal McBride")
check(not CoA:Offered(49986), "quest greeting without the letter -> not offered")
detail = "Solar Scripture"
Talk("QUEST_DETAIL", 197, "Marshal McBride")
check(CoA:Offered(49986), "quest detail of the letter -> offered")
detail = "Investigate Echo Ridge"
Talk("QUEST_DETAIL", 197, "Marshal McBride")
check(CoA:Offered(49986), "a single quest detail doesn't judge")
gossip = { "Investigate Echo Ridge", 2, nil }
ZGV.questsbyid[49986] = true
Talk("GOSSIP_SHOW", 197, "Marshal McBride")
check(CoA:Offered(49986), "letter already in the log -> no judgement")
ZGV.questsbyid[49986] = nil
Talk("GOSSIP_SHOW", 198, "Khelden Bremen")
check(CoA:Offered(49986), "other NPCs don't judge McBride's letters")
Talk("GOSSIP_SHOW", nil, "Marshal McBride")
check(not CoA:Offered(49986), "no GUID: giver found by name")
ZGV.db.char = nil
check(CoA:Offered(49986), "no saved data yet -> offered")

print(("%d passed, %d failed"):format(passes, fails))
os.exit(fails == 0 and 0 or 1)
