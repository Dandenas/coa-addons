-- Regression for the Gear Advisor on Conquest of Azeroth.
-- 1. Item-Upgrades.lua: the upgrade popup holds a secure Equip button, so hiding it in combat was blocked
--    ("AddOn 'ZygorGuidesViewerRM' prevented the call of the secure function 'ZygorItemPopup:Hide()'"). In combat
--    it now stays up and is hidden when combat ends.
-- 2. Item-ItemScore.lua: ZygorItemDB is a stock AzerothCore export, so on CoA every custom item was reported as
--    "equippable item IDs not present in database". Ascension/CoA clients don't get that warning.
-- 3. Options.lua: the About page shows which coa-zygor release is installed ("CoA Version: x.y.z").
-- Usage: lua test_zygor_gear_coa.lua <ZygorGuidesViewerRM directory>
local root = arg[1] or "ZygorGuidesViewerRM"

local Stub = setmetatable({}, {})
getmetatable(Stub).__index = function() return Stub end
getmetatable(Stub).__call = function() return Stub end

-- Loads one of the addon's files in a fresh environment; everything not given resolves to a do-nothing stub.
local function Load(file, globals)
	local env = setmetatable({}, { __index = function(_, k)
		if globals[k] ~= nil then return globals[k] end
		if _G[k] ~= nil then return _G[k] end
		return Stub
	end })
	env._G = env
	local chunk = assert(loadfile(root .. "/" .. file))
	setfenv(chunk, env)
	local ok, err = pcall(chunk, "ZygorGuidesViewerRM", {})
	assert(ok, file .. " loads: " .. tostring(err))
	return env
end

---------------------------------------------------------------------------
-- 1. The popup is hidden only out of combat; in combat the hide waits.
---------------------------------------------------------------------------
do
	local ItemScore = {}
	local ZGV = setmetatable({ ItemScore = ItemScore }, { __index = function() return Stub end })
	local inCombat = false
	Load("Item-Upgrades.lua", { ZygorGuidesViewer = ZGV, InCombatLockdown = function() return inCombat end })
	local Upgrades = ItemScore.Upgrades
	assert(Upgrades and Upgrades.HideEquipPopup, "Item-Upgrades.lua defines Upgrades:HideEquipPopup")
	local hides = 0
	Upgrades.EquipPopup = { Hide = function() hides = hides + 1 end }

	inCombat = true
	Upgrades:HideEquipPopup()
	assert(hides == 0, "the protected popup is not hidden during combat")
	assert(Upgrades.EquipPopup.hideAfterCombat, "the hide is remembered for after combat")
	inCombat = false
	Upgrades:HideEquipPopup()
	assert(hides == 1 and not Upgrades.EquipPopup.hideAfterCombat, "out of combat the popup is hidden")

	-- every place that closed the popup goes through the helper (direct :Hide() calls were blocked in combat)
	local src = assert(io.open(root .. "/Item-Upgrades.lua")):read("*a")
	local _, directHides = src:gsub("\n%s*F:Hide%(%)", "")
	assert(not src:find("EquipPopup:Hide%(%)") and directHides == 1, "no direct popup hides remain outside the helper")
	assert(src:find('F.declinebutton:SetScript%("OnClick"'), "the decline button no longer uses the generic hide")
	local score = assert(io.open(root .. "/Item-ItemScore.lua")):read("*a")
	local regen = score:match('event == "PLAYER_REGEN_ENABLED" then(.-)elseif')
	assert(regen and regen:find("hideAfterCombat", 1, true), "combat end performs the pending hide")
	assert(not score:find("EquipPopup:Hide%(%)"), "combat start goes through the helper too")
end

---------------------------------------------------------------------------
-- 2. A custom CoA item that isn't in ZygorItemDB is not reported on the Ascension client.
---------------------------------------------------------------------------
local function MissingWarnings(ascensionClient)
	local ItemScore = {}
	local printed = {}
	local ZGV = setmetatable({ ItemScore = ItemScore, ItemLink = { GetItemID = function(link) return tonumber(link:match("item:(%d+)")) end },
		GetItemInfo = function() return nil end,                 -- not cached yet: the case that warns
		Print = function(_, msg) printed[#printed + 1] = msg end,
		ScheduleTimer = function(_, f) f() end },
		{ __index = function() return Stub end })
	local env = Load("Item-ItemScore.lua", {
		ZygorGuidesViewer = ZGV,
		ZygorItemDB = { items = {} },
		C_CharacterAdvancement = ascensionClient and {} or false,   -- false, not nil: unknown globals resolve to a stub
		GetItemInfo = function() return "Balanced Spell Staff", nil, 2, 13, 0, "Weapon", "Staves", 1, "INVTYPE_2HWEAPON" end,
		LibStub = function() return setmetatable({ SetHyperlink = function() end }, { __index = function() return Stub end }) end,
	})
	assert(ItemScore.GetItemDetailsQueued, "Item-ItemScore.lua defines ItemScore:GetItemDetailsQueued")
	local okq, errq = pcall(ItemScore.GetItemDetailsQueued, ItemScore, "item:60219:0:0:0:0:0:0:0")
	if not okq then print("GetItemDetailsQueued: " .. tostring(errq)) end
	return ItemScore.DBStats.missing or 0, printed
end
local missing, printed = MissingWarnings(false)
assert(missing == 1 and printed[1] and printed[1]:find("60219"), "a stock client still reports an item missing from the DB")
missing, printed = MissingWarnings(true)
assert(missing == 0 and #printed == 0, "the CoA client does not report custom items missing from the stock DB")

---------------------------------------------------------------------------
-- 3. Options.lua: the About page shows the coa-zygor release ("CoA Version: x.y.z") under Version and Revision.
---------------------------------------------------------------------------
do
	local ZGV = setmetatable({ version = "3.0.253", revision = 253 }, { __index = function() return Stub end })
	Load("Options.lua", { ZygorGuidesViewer = ZGV })
	local coa = rawget(ZGV, "coaVersion")
	assert(type(coa) == "string" and coa:match("^%d+%.%d+%.%d+$"), "Options.lua sets ZGV.coaVersion to x.y.z")

	-- the stand-ins can't build every options page (a later page stops on them), but About is built before that point
	local _, err = pcall(ZGV.Options_DefineOptions, ZGV)
	local about = rawget(ZGV, "optionsabout")
	if about then
		local args = about.args
		local line = args.coa_version
		assert(line and line.type == "description" and line.width == "full", "the About page has a full-width CoA Version line")
		assert(args.revision.order < line.order and line.order < args.sep1.order, "the CoA Version line sits under Revision, above the support header")
		local text = line.name()
		assert(text:find("CoA Version: " .. coa, 1, true), "the line shows the CoA version: " .. text)
	else
		-- the full options table needs more of the addon than these stand-ins give; check the source instead
		print("the About page wasn't built with stand-ins (" .. tostring(err) .. "), checking the source")
		local src = assert(io.open(root .. "/Options.lua")):read("*a")
		local block = src:match("coa_version = (%b{})")
		assert(block and block:find("order = 1.3", 1, true) and block:find("CoA Version: %s", 1, true), "the About page has the CoA Version entry")
		local rev, mine, sep = src:find("revision = {", 1, true), src:find("coa_version = {", 1, true), src:find("sep1 = {", 1, true)
		assert(rev and mine and sep and rev < mine and mine < sep, "the CoA Version entry sits between Revision and the support header")
	end
end

---------------------------------------------------------------------------
-- 4. Options.lua: Gear Advisor > Prompting has a "Keep Heirlooms Equipped" switch for the existing
--    autogear_keepheirlooms setting (on by default; Item-ItemScore's GetHeirloomInfo reads it).
---------------------------------------------------------------------------
do
	local src = assert(io.open(root .. "/Options.lua")):read("*a")
	assert(src:find("autogear_keepheirlooms = true,", 1, true), "keep heirlooms is on by default")
	local block = src:match("autogear_keepheirlooms = (%b{})")
	assert(block and block:find('type = "toggle"', 1, true), "the Gear Advisor options have a Keep Heirlooms switch")
	local order = tonumber(block:match("order = ([%d%.]+)"))
	assert(order and order > 3.6 and order < 4.1, "the switch sits in the Prompting section")
	assert(block:find("ScheduleEquipRescore", 1, true), "flipping the switch rescans for upgrades")
	local isrc = assert(io.open(root .. "/Item-ItemScore.lua")):read("*a")
	assert(isrc:find("return ZGV.db.profile.autogear_keepheirlooms, 60", 1, true), "the heirloom check reads the switch")
end

---------------------------------------------------------------------------
-- 5. ZygorGuidesViewer.lua: below the level set in the options (30 by default) auto-repair asks first, with
--    the cost and your gold. "Not now" stops asking until the next login; closing the vendor closes the
--    question. From that level on, or with the setting off, it repairs as before.
---------------------------------------------------------------------------
do
	local src = assert(io.open(root .. "/ZygorGuidesViewer.lua")):read("*a")
	local s = src:find('tinsert(me.startups, {"AutoSellRepair"', 1, true)
	local e = s and select(2, src:find("\nend})", s, true))
	assert(s and e, "ZygorGuidesViewer.lua has the AutoSellRepair startup")
	local chunk = assert(loadstring(src:sub(s, e), "AutoSellRepair"))

	local level, money, cost, repairs, hidden = 20, 50000, 12345, 0, 0
	local shown, printed = {}, {}
	local profile = { autosellgrey = false, autorepair = 2, autorepair_ask = true, autorepair_ask_level = 30 }
	local onEvent, dialog
	local function Startup()  -- a new login: the startup runs again
		local env = setmetatable({
			tinsert = table.insert,
			me = { startups = {} },
			ZGV = { db = { profile = profile }, Print = function(_, m) printed[#printed + 1] = m end,
				GetMoneyString = function(c) return tostring(c) .. "c" end },
			CreateFrame = function()
				return { RegisterEvent = function() end, SetScript = function(_, _, fn) onEvent = fn end }
			end,
			StaticPopupDialogs = {},
			StaticPopup_Show = function(which, a, b) shown[#shown + 1] = { which = which, a = a, b = b } end,
			StaticPopup_Hide = function(which) if which == "ZYGOR_COA_AUTOREPAIR" then hidden = hidden + 1 end end,
			UnitLevel = function() return level end,
			CanMerchantRepair = function() return true end,
			GetRepairAllCost = function() return cost end,
			GetMoney = function() return money end,
			RepairAllItems = function() repairs = repairs + 1 end,
		}, { __index = _G })
		setfenv(chunk, env)
		chunk()
		env.me.startups[1][2](env.ZGV)
		dialog = env.StaticPopupDialogs.ZYGOR_COA_AUTOREPAIR
		assert(onEvent and dialog, "the startup sets up the vendor handler and the question")
	end
	local function Visit() onEvent(nil, "MERCHANT_SHOW") end

	Startup()
	Visit()  -- level 20, asks below 30
	assert(repairs == 0 and #shown == 1 and shown[1].which == "ZYGOR_COA_AUTOREPAIR", "below level 30 it asks instead of repairing")
	assert(shown[1].a == "12345c" and shown[1].b == "50000c", "the question shows the cost and your gold")
	assert(dialog.text:find("%s", 1, true) and dialog.text:find("below level 30", 1, true), "the question names the level")
	dialog.OnAccept()
	assert(repairs == 1 and printed[#printed]:find("12345c", 1, true), "Repair repairs and prints the cost")
	onEvent(nil, "MERCHANT_CLOSED")
	assert(hidden == 1, "closing the vendor closes the question")
	dialog.OnCancel(nil, nil, "clicked")  -- Not now
	Visit()
	assert(#shown == 1 and repairs == 1, "after Not now it stops asking (and doesn't repair) this session")
	Startup()  -- next login
	Visit()
	assert(#shown == 2 and repairs == 1, "Not now lasts until the next login")
	level = 30
	Visit()
	assert(#shown == 2 and repairs == 2, "from the level on it repairs as before")
	level, profile.autorepair_ask = 20, false
	Visit()
	assert(#shown == 2 and repairs == 3, "with the setting off it repairs as before")
	profile.autorepair_ask, profile.autorepair_ask_level = true, 10
	Visit()
	assert(#shown == 2 and repairs == 4, "the slider sets the level (20 is above 10)")
	profile.autorepair_ask_level, profile.autorepair = 30, 1
	Visit()
	assert(#shown == 2 and repairs == 4, "auto-repair off: nothing happens")
	profile.autorepair, level, cost = 2, 40, 60000
	Visit()
	assert(#shown == 2 and repairs == 4, "it doesn't repair what you can't pay for")

	-- the options: on by default at 30, the slider greyed out while the box is off
	local osrc = assert(io.open(root .. "/Options.lua")):read("*a")
	assert(osrc:find("autorepair_ask = true,", 1, true) and osrc:find("autorepair_ask_level = 30,", 1, true), "on at 30 by default")
	local box = osrc:match("autorepair_ask = (%b{})")
	local slider = osrc:match("autorepair_ask_level = (%b{})")
	assert(box and box:find('type = "toggle"', 1, true) and box:find("order = 8.1", 1, true), "a checkbox under Auto-repair")
	assert(slider and slider:find('type = "range"', 1, true) and slider:find("order = 8.2", 1, true)
		and slider:find("min = 2,", 1, true) and slider:find("max = 60,", 1, true), "a level slider under it")
	assert(slider:find("not self.db.profile.autorepair_ask", 1, true), "the slider is greyed out while the box is off")
end

print("Zygor CoA regression passed (popup combat hide, missing-item warning, CoA version line, keep-heirlooms switch, low-level repair question)")
