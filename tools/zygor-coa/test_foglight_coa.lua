-- Checks the CoA map pieces for Zygor's Foglight (reveal the whole world map) offline: loads the real
-- Foglight.lua and the generated FoglightCoAData.lua, then asks the overridden GetNumMapOverlays /
-- GetMapOverlayInfo what the world map would draw.
-- The expected counts come from the client of 12/04 (WorldMapOverlay.dbc in patch-M.MPQ); after a client update
-- re-run gen_foglight_coa.py and adjust them here.
--
-- usage: lua5.1 test_foglight_coa.lua <ZygorGuidesViewerRM>

local ROOT = assert(arg[1], "usage: lua5.1 test_foglight_coa.lua <ZygorGuidesViewerRM>")
local passed, failed = 0, 0
local function check(ok, what)
	if ok then passed = passed + 1 else failed = failed + 1 print("FAIL: " .. what) end
end

-- the client's own answers: only explored pieces (two here, on every map)
local CUR, now = "Scadeald", 0
local explored = {
	{ "Interface\\WorldMap\\X\\EXPLORED1", 256, 256, 10, 10, 0, 0 },
	{ "Interface\\WorldMap\\X\\EXPLORED2", 256, 256, 20, 20, 0, 0 },
}
GetNumMapOverlays = function() return #explored end
GetMapOverlayInfo = function(i) if explored[i] then return unpack(explored[i]) end end
GetMapInfo = function() return CUR end
GetTime = function() now = now + 1 return now end
LibStub = function() return {} end
ZygorGuidesViewer = { Debug = function() end, Print = function() end, db = { profile = { foglight = true } } }

dofile(ROOT .. "/Foglight.lua")
local data = ZygorGuidesViewer.Foglight.data
local before, mapsBefore = {}, 0
for map, pieces in pairs(data) do
	local n = 0
	for _ in pairs(pieces) do n = n + 1 end
	before[map], mapsBefore = n, mapsBefore + 1
end

local ok, err = pcall(dofile, ROOT .. "/FoglightCoAData.lua")
check(ok, "FoglightCoAData.lua loads (" .. tostring(err) .. ")")

local function drawn(map)
	CUR = map
	local n, seen, all = GetNumMapOverlays(), {}, true
	for i = 1, n do
		local path, w, h, x, y, _, _, mark = GetMapOverlayInfo(i)
		local name = path and path:match("^Interface\\WorldMap\\" .. map .. "\\(.+)$")
		-- texture paths are case-insensitive in the client, so ALTAROFMAMTOTH and AltarOfMamToth are one piece
		local key = name and name:upper()
		if not (name and w > 0 and h > 0 and x >= 0 and y >= 0 and mark == "zygfog") or seen[key] then all = false end
		if key then seen[key] = { w, h, x, y } end
	end
	return n, all, seen
end

local n, all = drawn("Scadeald")
check(n == 34, "Pale Reach shows all 34 map pieces (got " .. n .. ")")
check(all, "...each one a distinct Pale Reach texture with a size and position")
n, all = drawn("AzzarFaire")
check(n == 10 and all, "Dawnrise Island shows all 10 map pieces (got " .. n .. ")")

local seen
n, all, seen = drawn("Arathi")
check(n == before.Arathi + 3 and all, ("Arathi Highlands gains the 3 CoA pieces (%d -> %d)"):format(before.Arathi, n))
check(seen.THEBLAZINGHILLS and seen.THEBLAZINGHILLS[1] == 512, "...including The Blazing Hills")
n, all = drawn("Wetlands")
check(n == before.Wetlands + 9 and all, ("Wetlands gains the 9 CoA pieces (%d -> %d)"):format(before.Wetlands, n))
n, all, seen = drawn("ZulDrak")
local altar = seen.ALTAROFMAMTOTH
check(n == before.ZulDrak and altar and altar[1] == 311 and altar[2] == 317, "Zul'Drak keeps its pieces, Altar of Mam'toth at the client's size")

local maps, changed = 0, {}
for map, pieces in pairs(data) do
	maps = maps + 1
	local c = 0
	for _ in pairs(pieces) do c = c + 1 end
	if before[map] and before[map] ~= c then changed[#changed + 1] = map end
end
table.sort(changed)
check(maps == mapsBefore + 2, "two new maps, nothing else added (" .. mapsBefore .. " -> " .. maps .. ")")
check(table.concat(changed, ",") == "Arathi,Wetlands", "only Arathi and Wetlands gain pieces (" .. table.concat(changed, ",") .. ")")

CUR = "Palehorn"
check(GetNumMapOverlays() == 2 and GetMapOverlayInfo(1) == explored[1][1], "a map without data (Druk'Thar) keeps the client's explored pieces")
ZygorGuidesViewer.db.profile.foglight = false
CUR = "Scadeald"
check(GetNumMapOverlays() == 2 and GetMapOverlayInfo(2) == explored[2][1], "with Foglight off Pale Reach shows only what was explored")

print(("coa foglight: %d passed, %d failed"):format(passed, failed))
os.exit(failed == 0 and 0 or 1)
