-- Checks the coa-zygor Gold (auction house) changes offline: runs the real GoldUI\Scan.lua and
-- ServerTrends.lua against a fake 3.3.5 auction house, one 60 fps frame at a time, plus the soulbound
-- check (GoldCompat.lua) and the crafting tab's filter (Goldguide-Crafting.lua).
-- Names: "Full Scan" = the whole house page by page, "Quick Scan" = one getAll request (15 min apart).
--
-- usage: lua5.1 test_zygor_gold_coa.lua <ZygorGuidesViewerRM>
--
-- Fake server (Server session's answers, core 8fe6edd7): a list query is answered after RTT and the reply
-- holds the next query back SERVER_DELAY; pages are 50 rows; getAll returns the whole house and the game
-- allows one per 15 minutes. Items not in the client's cache come back without name or link; their details
-- arrive LAT_MIN..LAT_MAX s after the list reply, each arrival firing AUCTION_ITEM_LIST_UPDATE.

local ROOT = assert(arg[1], "usage: lua5.1 test_zygor_gold_coa.lua <ZygorGuidesViewerRM>")
local RTT, SERVER_DELAY, LAT_MIN, LAT_MAX, FRAME = 0.05, 0.30, 0.20, 1.50, 1/60
local PLAYER = "Tester"

local passed, failed = 0, 0
local function check(ok, what)
	if ok then passed = passed + 1 else failed = failed + 1 print("FAIL: " .. what) end
end

---------------------------------------------------------------- one fresh game per scenario
local function Boot(opt)
	opt = opt or {}
	local N = opt.auctions or 2000
	local w = { now = 1000.0, frames = {}, queue = {}, queries = {}, blocked = 0, prints = {} }
	local BASE = 1796337723

	-- Lua/WoW basics
	GetTime = function() return w.now end
	debugprofilestop = function() return os.clock() * 1000 end
	time = function(t) if t then return os.time(t) end return BASE + math.floor(w.now - 1000) end
	date = os.date
	tinsert, tremove = table.insert, table.remove
	floor, ceil, min, max = math.floor, math.ceil, math.min, math.max
	strrep, format = string.rep, string.format
	wipe = function(t) for k in pairs(t) do t[k] = nil end return t end
	table.wipe = wipe
	math.round = function(n) return math.floor(n + 0.5) end
	strsplit = function(sep, s)
		local out, start = {}, 1
		while true do
			local i = s:find(sep, start, true)
			if not i then out[#out + 1] = s:sub(start) break end
			out[#out + 1] = s:sub(start, i - 1)
			start = i + #sep
		end
		return unpack(out)
	end
	NUM_AUCTION_ITEMS_PER_PAGE = 50
	ITEM_QUALITY_COLORS = { [0] = {} }
	UnitName = function() return PLAYER end
	GetMoneyString = tostring
	GetRealmName = function() return "Nozdormu" end
	CANCEL = "Cancel"
	StaticPopupDialogs = {}
	w.popups = {}
	StaticPopup_Show = function(which, text) local d = { which = which, text = text } tinsert(w.popups, d) return d end
	issecurevariable = function(name) if opt.hookedBy and name == "QueryAuctionItems" then return nil, opt.hookedBy end return 1 end
	AucAdvanced = opt.auctioneer and { Scan = {} } or nil

	-- frames
	local Methods = {
		RegisterEvent = function(self, e) self._events[e] = true return self end,
		UnregisterEvent = function(self, e) self._events[e] = nil return self end,
		SetScript = function(self, n, fn) self._scripts[n] = fn return self end,
		Show = function(self) self._shown = true return self end,
		Hide = function(self) self._shown = false return self end,
		IsShown = function(self) return self._shown end,
		IsVisible = function(self) return self._shown end,
		SetText = function(self, t) self._text = t return self end,
		GetText = function(self) return self._text end,
	}
	local function NewFrame(name)
		local f = { _events = {}, _scripts = {}, _shown = true }
		setmetatable(f, { __index = function(_, k)
			if type(k) ~= "string" or k:match("^[%l_]") then return nil end
			return Methods[k] or function(self) return self end
		end })
		tinsert(w.frames, f)
		if name then _G[name] = f end
		return f
	end
	CreateFrame = function(_, name) return NewFrame(name) end
	UIParent, AuctionFrame, BrowseName, AuctionFrameBrowse, BrowseScrollFrame = NewFrame(), NewFrame(), NewFrame(), NewFrame(), NewFrame()
	FauxScrollFrame_SetOffset = function() end
	function w.Fire(event, ...)
		for _, f in ipairs(w.frames) do
			if f._events[event] and f._scripts.OnEvent then f._scripts.OnEvent(f, event, ...) end
		end
	end

	-- ZGV stand-in (SendMessage passes only the arguments, as this port's ZygorGuidesViewer.lua does)
	local function Chain(obj)
		return setmetatable({}, { __index = function(t, k)
			if k == "__END" then return obj end
			return function(_, ...) local fn = obj[k] if fn then fn(obj, ...) end return t end
		end })
	end
	ZGV = {
		Gold = {}, UI = {}, startups = {}, _messages = {},
		L = setmetatable({}, { __index = function(_, k) return k end }),
		db = { factionrealm = {}, profile = {}, char = {}, realm = {} },
		ChainCall = Chain, ItemLink = { StripBlizzExtras = function(l) return l end }, IsClassicWOTLK = true,
	}
	ZygorGuidesViewer = ZGV
	ZGV.OrderedPairs = function(t)
		local keys = {} for k in pairs(t) do keys[#keys + 1] = k end
		table.sort(keys, function(a, b) if type(a) == type(b) then return a < b end return tostring(a) < tostring(b) end)
		local i = 0
		return function() i = i + 1 local k = keys[i] if k ~= nil then return k, t[k] end end
	end
	ZGV.OrderedPairsCleanFast = ZGV.OrderedPairs
	function ZGV:Debug() end
	function ZGV:Print(s) tinsert(w.prints, tostring(s)) end
	function ZGV:AddMessageHandler(msg, fn) self._messages[msg] = self._messages[msg] or {} tinsert(self._messages[msg], fn) end
	function ZGV:SendMessage(msg, ...) for _, fn in ipairs(self._messages[msg] or {}) do fn(...) end end
	function ZGV:GetItemInfo(id) return GetItemInfo(id) end
	ZGV.CreateFrameWithBG = function(_, name) return NewFrame(name) end
	function ZGV.UI:Create(_, _, name) return NewFrame(name) end
	ZGV.UI.SkinData = function() return {} end

	-- auction house: auction i has item id, count, buyout; its number goes in the link's uniqueId field
	math.randomseed(opt.seed or 20261203)
	local unique = math.max(1, math.floor(N / 3))
	w.AH, w.truth = {}, {}
	for i = 1, N do
		local id = 2000 + math.random(unique)
		local count = math.random(1, 20)
		local unit = 100 + (id * 37) % 5000 + math.random(0, 200)
		local own = (i % 97 == 0)
		w.AH[i] = { n = i, id = id, count = count, buyout = unit * count, owner = own and PLAYER or "Ahbot" }
		if not own then w.truth[id] = (w.truth[id] or 0) + count end
	end
	w.cached, w.requested = {}, {}
	if opt.warm then for _, a in ipairs(w.AH) do w.cached[a.id] = true end end
	local lost = opt.lost or function() return false end   -- items whose details never arrive

	GetItemInfo = function(id) id = tonumber(id) if id and w.cached[id] then return "Item " .. id end end
	local list, total = {}, 0
	local canSendAt, waiting, massReadyAt = 0, false, 0
	local function Schedule(t, fn) tinsert(w.queue, { t = t, fn = fn }) end
	CanSendAuctionQuery = function()
		local one = not waiting and w.now >= canSendAt
		return one, one and w.now >= massReadyAt
	end
	QueryAuctionItems = function(name, minL, maxL, inv, class, sub, page, usable, quality, getAll)
		if not CanSendAuctionQuery() or (getAll and not select(2, CanSendAuctionQuery())) then w.blocked = w.blocked + 1 return end
		page = tonumber(page) or 0
		tinsert(w.queries, { t = w.now, page = page, getAll = getAll and true or false })
		waiting = true
		if getAll then massReadyAt = w.now + 15 * 60 end
		Schedule(w.now + RTT, function()
			local rows = {}
			if getAll then
				for i = 1, #w.AH do rows[i] = w.AH[i] end
			else
				for i = page * 50 + 1, math.min(page * 50 + 50, #w.AH) do tinsert(rows, w.AH[i]) end
			end
			list, total = rows, #w.AH
			waiting, canSendAt = false, w.now + SERVER_DELAY
			w.Fire("AUCTION_ITEM_LIST_UPDATE")
			for _, a in ipairs(rows) do
				if not w.cached[a.id] and not w.requested[a.id] and not lost(a.id) then
					w.requested[a.id] = true
					local id = a.id
					Schedule(w.now + LAT_MIN + math.random() * (LAT_MAX - LAT_MIN), function()
						w.cached[id] = true
						w.Fire("AUCTION_ITEM_LIST_UPDATE")
					end)
				end
			end
		end)
	end
	GetNumAuctionItems = function() return #list, total end
	GetAuctionItemInfo = function(_, i)
		local a = list[i]
		if not a then return end
		local named = w.cached[a.id]
		return named and ("Item " .. a.id) or nil, named and "icon" or nil, a.count, named and 1 or -1, 1, 10,
			a.buyout, 1, a.buyout, 0, nil, a.owner
	end
	GetAuctionItemLink = function(_, i)
		local a = list[i]
		if not a or not w.cached[a.id] then return nil end
		return ("|cffffffff|Hitem:%d:0:0:0:0:0:0:0:%d:80|h[Item %d]|h|r"):format(a.id, a.n, a.id)
	end

	dofile(ROOT .. "/GoldUI/Scan.lua")
	dofile(ROOT .. "/GoldUI/ServerTrends.lua")
	for _, s in ipairs(ZGV.startups) do s[2](ZGV) end
	w.Scan = ZGV.Gold.Scan

	function w.Frame()
		w.now = w.now + FRAME
		table.sort(w.queue, function(a, b) return a.t < b.t end)
		while w.queue[1] and w.queue[1].t <= w.now do table.remove(w.queue, 1).fn() end
		for _, f in ipairs(w.frames) do
			if f._shown and f._scripts.OnUpdate then f._scripts.OnUpdate(f, FRAME) end
		end
	end
	function w.Wait(sec) for _ = 1, math.floor(sec * 60) do w.Frame() end end

	-- runs one whole-house scan; returns what it did
	function w.RunScan(kind)
		w.queries, w.blocked, w.prints = {}, 0, {}
		local ok, why
		if kind == "full" and not w.Scan.ScanGetAll then return { started = false, why = "no Quick Scan in this build" } end
		if kind == "full" then ok, why = w.Scan:ScanGetAll() else ok, why = w.Scan:ScanFast() end
		local r = { started = ok and true or false, why = why }
		if not ok then return r end
		local t0 = w.now
		repeat w.Frame() until w.Scan.state == "SS_IDLE" or w.now - t0 > 3600
		r.seconds, r.finished = w.now - t0, w.Scan.state == "SS_IDLE"
		r.queries, r.blocked = #w.queries, w.blocked
		local maxPerSec, j, asked, repeats = 0, 1, {}, 0
		for i = 1, #w.queries do
			while w.queries[i].t - w.queries[j].t >= 1.0 do j = j + 1 end
			maxPerSec = math.max(maxPerSec, i - j + 1)
			if asked[w.queries[i].page] then repeats = repeats + 1 end
			asked[w.queries[i].page] = true
		end
		r.maxPerSec, r.repeats = maxPerSec, repeats
		r.getAll = w.queries[1] and w.queries[1].getAll
		local seen, dup = {}, 0
		for _, line in ipairs(w.Scan.rawdata) do
			local link = select(6, strsplit("^", line))
			local n = tonumber(link:match("item:%d+:%d+:%d+:%d+:%d+:%d+:%d+:%d+:(%d+)"))
			if n then if seen[n] then dup = dup + 1 end seen[n] = true end
		end
		r.dup, r.missing = dup, 0
		for i = 1, N do if not seen[i] then r.missing = r.missing + 1 end end
		local data = ZGV.db.factionrealm.gold_scan_data[1] or {}
		r.itemsOff, r.lostItemsOff = 0, 0
		for id, q in pairs(w.truth) do
			local s = 0
			for _, c in pairs(data[id] or {}) do s = s + c end
			if lost(id) then
				if s ~= 0 then r.lostItemsOff = r.lostItemsOff + 1 end
			elseif s ~= q then
				r.itemsOff = r.itemsOff + 1
			end
		end
		r.trendItems = 0
		for _ in pairs((ZGV.Gold.servertrends or {}).items or {}) do r.trendItems = r.trendItems + 1 end
		r.printed = table.concat(w.prints, " | ")
		return r
	end

	w.Fire("AUCTION_HOUSE_SHOW")
	return w
end

local function lostCount(w, lost)
	local n = 0
	for _, a in ipairs(w.AH) do if lost(a.id) then n = n + 1 end end
	return n
end

---------------------------------------------------------------- full scan, items not cached yet
do
	local w = Boot({ auctions = 2000 })
	local r = w.RunScan("page")
	check(r.started and r.finished, "full scan (cold) finishes")
	check(r.queries == 40 and r.repeats == 0, ("full scan (cold) asks for each of 40 pages once (got %d queries, %d repeats)"):format(r.queries or -1, r.repeats or -1))
	check(r.maxPerSec <= 4, "full scan stays at 4 searches a second or less (got " .. tostring(r.maxPerSec) .. ")")
	check(r.blocked == 0, "full scan never searches while the game says it can't")
	check(r.dup == 0, "full scan (cold) stores each auction once (got " .. r.dup .. " repeats)")
	check(r.missing == 0, "full scan (cold) misses no auction (got " .. r.missing .. ")")
	check(r.itemsOff == 0, "full scan (cold) saves the real quantity for every item (" .. r.itemsOff .. " off)")
	check(r.trendItems > 0, "full scan builds trends")

	w.Wait(300)
	local r2 = w.RunScan("page")
	check(r2.finished and r2.itemsOff == 0, "a second full scan the same day replaces, not adds (" .. tostring(r2.itemsOff) .. " items off)")
	check(r2.queries == 40, "second full scan (warm) asks for 40 pages")
end

---------------------------------------------------------------- Quick Scan (getAll)
do
	local w = Boot({ auctions = 2000 })
	local r = w.RunScan("full")
	check(r.started and r.finished, "quick scan finishes")
	check(r.queries == 1 and r.getAll == true, "quick scan sends one getAll search")
	check(r.dup == 0 and r.missing == 0 and r.itemsOff == 0, ("quick scan (cold) stores every auction once with real quantities (dup %d, missing %d, off %d)"):format(r.dup, r.missing, r.itemsOff))
	check(r.seconds < 10, "quick scan (cold, 2000 auctions) takes under 10 s of game time (" .. string.format("%.1f", r.seconds) .. ")")

	local again = w.RunScan("full")
	check(not again.started, "a second quick scan within 15 minutes is refused")
	w.Wait(5)
	local page = w.RunScan("page")
	check(page.started and page.finished and page.itemsOff == 0, "full scan still works during the quick scan's 15 minutes")

	w.Wait(16 * 60)
	local r3 = w.RunScan("full")
	check(r3.started and r3.finished and r3.itemsOff == 0, "quick scan after 15 minutes replaces the day's data")

	local sent
	local real = QueryAuctionItems
	QueryAuctionItems = function(...) sent = select(10, ...) end
	w.Scan.Proxy:PerformQuery("", nil, nil, 0, false, -1, true)
	check(sent == true, "PerformQuery passes getAll as the 10th argument")
	w.Scan.Proxy:GoToPage(3)
	check(sent == false, "a page flip after a quick scan doesn't repeat the getAll")
	QueryAuctionItems = real
end

---------------------------------------------------------------- item details that never arrive
do
	local lost = function(id) return id % 37 == 0 end
	local w = Boot({ auctions = 1000, lost = lost })
	local nLost = lostCount(w, lost)
	local r = w.RunScan("page")
	check(r.finished, "full scan finishes when some item details never arrive")
	check(r.dup == 0 and r.repeats == 0, "...without repeats")
	check(r.missing == nLost, ("...leaving out exactly those auctions (%d of %d)"):format(r.missing, nLost))
	check(r.itemsOff == 0 and r.lostItemsOff == 0, "...with real quantities for the rest")
	check(r.printed:find(tostring(nLost) .. " auctions were left out", 1, true), "...and says how many were left out")

	local w2 = Boot({ auctions = 1000, lost = lost })
	local r2 = w2.RunScan("full")
	check(r2.finished and r2.missing == nLost and r2.itemsOff == 0, "quick scan finishes without the missing ones too")
	check(r2.seconds < w2.Scan.GETALL_STALL + 5, "...within the stall time (" .. string.format("%.1f", r2.seconds) .. " s)")
end

---------------------------------------------------------------- warning about addons that also process every search
do
	local w = Boot({})
	check(w.Scan:GetConflictWarning() == nil, "no warning without such addons")
	local started = 0
	w.Scan:ConfirmScan(function() started = started + 1 end)
	check(started == 1 and #w.popups == 0, "scan starts at once without such addons")

	w = Boot({ hookedBy = "Auc-Advanced", auctioneer = true })
	local text = w.Scan:GetConflictWarning() or ""
	check(text:find("disabling Auctioneer (Auc-Advanced) while", 1, true) and text:find("It also processes", 1, true),
		"Auctioneer named once (by both checks): " .. text)
	started = 0
	w.Scan:ConfirmScan(function() started = started + 1 end)
	check(started == 0 and #w.popups == 1 and w.popups[1].text == text, "with Auctioneer the scan waits for the warning")
	StaticPopupDialogs.ZYGOR_GOLD_SCAN_CONFLICT.OnAccept(w.popups[1], w.popups[1].data)
	check(started == 1, "Scan anyway starts it")
	w.Scan:ConfirmScan(function() started = started + 1 end)
	check(started == 2 and #w.popups == 1, "the answer is remembered until /reload")

	w = Boot({ hookedBy = "SomeScanner", auctioneer = true })
	w.now = w.now + 10
	text = w.Scan:GetConflictWarning() or ""
	check(text:find("disabling SomeScanner and Auctioneer (Auc-Advanced) while", 1, true) and text:find("They also process", 1, true),
		"two addons listed together: " .. text)
end

---------------------------------------------------------------- soulbound check (GoldCompat.lua)
do
	ZGV = { DIR = "x" }
	local lines, calls = {}, 0
	local slots = {
		["0:1"] = { link = "|Hitem:4306|h", lines = { "Silk Cloth" } },
		["0:2"] = { link = "|Hitem:2000|h", lines = { "Sword", "Soulbound" } },
		["0:3"] = { link = "|Hitem:2001|h", lines = { "Heirloom", "Account Bound" } },
		["0:4"] = { link = "|Hitem:2002|h", lines = { "Letter", "Quest Item" } },
	}
	ITEM_SOULBOUND, ITEM_ACCOUNTBOUND, ITEM_BIND_TO_ACCOUNT, ITEM_BIND_QUEST, ITEM_CONJURED =
		"Soulbound", "Account Bound", "Binds to account", "Quest Item", "Conjured Item"
	STANDARD_TEXT_FONT, WorldFrame, SlashCmdList = "font", {}, {}
	GetContainerItemLink = function(bag, slot) local s = slots[bag .. ":" .. slot] return s and s.link end
	local tip = {
		SetOwner = function() end, ClearLines = function() lines = {} end, Hide = function() end,
		SetBagItem = function(_, bag, slot) calls = calls + 1 lines = slots[bag .. ":" .. slot].lines end,
		NumLines = function() return #lines end,
	}
	setmetatable(_G, { __index = function(_, k)
		local i = type(k) == "string" and tonumber(k:match("^ZygorGoldBindScanTipTextLeft(%d+)$"))
		if i then return { GetText = function() return lines[i] end } end
	end })
	CreateFrame = function() return tip end
	dofile(ROOT .. "/GoldUI/GoldCompat.lua")
	check(ZGV.IsItemBound(0, 1) == false, "tradeable cloth is sellable")
	check(ZGV.IsItemBound(0, 2) == true, "soulbound item is left out")
	check(ZGV.IsItemBound(0, 3) == true, "account bound item is left out")
	check(ZGV.IsItemBound(0, 4) == true, "quest item is left out")
	check(ZGV.IsItemBound(0, 5) == false, "empty slot is not bound")
	local before = calls
	ZGV.IsItemBound(0, 2)
	check(calls == before, "the answer is remembered while the slot holds the same item")
	ZGV.ClearItemBoundCache()
	ZGV.IsItemBound(0, 2)
	check(calls == before + 1, "...and read again after the bags change")
	setmetatable(_G, nil)
end

---------------------------------------------------------------- crafting tab (Goldguide-Crafting.lua)
-- Recipes come from the profession window (Profession.lua records learned=true, learnedat=1). A known recipe
-- must show in Expert whatever the skill level says; Easy still needs profit and the product on the AH.
do
	table.wipe = table.wipe or function(t) for k in pairs(t) do t[k] = nil end return t end
	GetSpellInfo = function(id) return "Recipe " .. id end
	local prices = { [2589] = 10, [2996] = 50, [2997] = 15, [4306] = 100, [4305] = 90 }  -- copper each
	local function Game(opt)
		ZGV = {
			IsClassicWOTLK = true, L = {}, skills = {},
			Gold = { servertrends = { date = 1, items = opt.trends or { [2996] = { sold = 12 }, [4305] = { sold = 3 } } },
			         Auctions = { Flags = {} } },
			Goldguide = { MainFrame = { MenuFrame = { SearchEdit = { GetText = function() return "" end } } } },
			db = { profile = { gold_crafting_type = 0, gold_crafting_mode = opt.mode },
			       char = { SkillsKnown = { Tailoring = { skillID = 197, parentskillID = 197, level = opt.skill } } } },
		}
		ZGV.Gold.GetSellPrice = function(_, id, n) return (prices[id] or 0) * (n or 1) end
		ZygorGuidesViewer = ZGV
		ZGV.Professions = { AllRecipes = { [197] = {
			-- Bolt of Linen Cloth: 2 Linen (20c) -> 50c, listed on the AH
			[2963] = { spell = 2963, skill = 197, productid = 2996, producttype = "item", learned = true, learnedat = 1,
			           reagents = { { id = 2589, num = 2 } } },
			-- Bolt of Silk Cloth: 4 Silk (400c) -> 90c, a loss
			[3839] = { spell = 3839, skill = 197, productid = 4305, producttype = "item", learned = true, learnedat = 1,
			           reagents = { { id = 4306, num = 4 } } },
		} } }
		dofile(ROOT .. "/GoldUI/Goldguide-Crafting.lua")
		local G = ZGV.Goldguide
		G.GetItemFlagsAndStatus = function() return {}, nil end
		G.RecipeLevels = opt.levels or {}
		G:InitialiseCraftingChores()
		local shown = {}
		for _, c in pairs(G.Chores.Crafting) do
			c:CalculateDetails()
			if c:IsValidChore() then shown[c.spell] = true end
		end
		return shown, G
	end

	local shown = Game({ mode = 2, skill = 1, levels = { [2963] = 1, [3839] = 1 } })
	check(shown[2963] and shown[3839], "Expert shows known recipes at skill 1")
	shown = Game({ mode = 2, skill = 50 })
	check(shown[2963] and shown[3839], "Expert shows recipes recorded after login (no level known until /reload)")
	shown = Game({ mode = 0, skill = 1, levels = { [2963] = 1, [3839] = 1 } })
	check(shown[2963], "Easy shows a known recipe that makes a profit and is on the AH")
	check(not shown[3839], "Easy leaves out a recipe that loses money")
	shown = Game({ mode = 0, skill = 50, trends = { [4305] = { sold = 3 } } })
	check(not shown[2963], "Easy leaves out a recipe whose product isn't on the AH")
	local _, G = Game({ mode = 2, skill = 1, levels = { [2963] = 75, [3839] = 1 } })
	local unknown = G.Chores.Crafting[1]
	unknown.learned = nil
	G.RecipeLevels[unknown.spell] = 75
	check(not unknown:IsValidChore(), "a recipe the character doesn't know still needs the skill level")
end

---------------------------------------------------------------- Gold messages (Localization/enUS.lua)
-- The port's 3.3.5 wording (scan to update) must not be overridden by the retail copies later in the same
-- table ("Use client to update it": the Zygor desktop client doesn't exist for 3.3.5).
do
	local src = assert(io.open(ROOT .. "/Localization/enUS.lua")):read("*a")
	local seen, dup = {}, {}
	for key in src:gmatch('%[%"(gold_app_[%w_]+)%"%]%s*=') do
		if seen[key] then dup[#dup + 1] = key end
		seen[key] = true
	end
	check(#dup == 0, "each Gold status message is defined once (" .. table.concat(dup, ", ") .. ")")

	local T = {}
	ZygorGuidesViewer_L = function(cat, _, f) if f then T[cat] = f() end return T[cat] or {} end
	dofile(ROOT .. "/Localization/enUS.lua")
	local L = T.Main or {}
	local old = L["gold_app_old_servertrends"] or ""
	check(old:find("Scan to update", 1, true) and not old:find("client", 1, true), "old trends say to scan, not to use a client (" .. old .. ")")
	check(not (L["gold_app_no_servertrends"] or "client"):find("client", 1, true), "missing trends say to scan, not to use a client")
	check((L["gold_app_no_goldguide"] or ""):find("/zgold", 1, true), "no-Gold-Guide message points to /zgold")
	check((L["gold_app_old_scan_data"] or ""):find("Scan to update", 1, true), "old scan data says to scan")
	check(old:format("2 days ago"):find("2 days ago", 1, true), "the out-of-date message still shows the age")
end

print(("coa gold: %d passed, %d failed"):format(passed, failed))
os.exit(failed == 0 and 0 or 1)
