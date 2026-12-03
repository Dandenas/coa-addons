-- Conquest of Azeroth class support for the Gear Advisor.
-- CoA characters use classes this addon has no stat weights for, so they fall back to the
-- generic "CUSTOM" weights. For a known CoA class, replace those generic builds with the
-- class's real specs, detect which spec the character is actually in, and score gear with
-- weights built from that spec's real role and primary stats.
--
-- Spec data comes from the CoA client's ChrSpecs.dbc (patch-M.MPQ):
--   id      = ChrSpecs ID. C_CharacterAdvancement.GetActiveChrSpec() returns this, and the
--             server keys its active specialization on the same number (core.ascension_active_spec;
--             its tank/healer lists in AscensionBossControlRolesPolicy.h use these IDs).
--   tab     = ChrSpecs spec token. Learned talent entries report it as entry.Tab
--             (Chronomancer Infinite is "DUALITY", Bloodmage Eternal is "PACKLEADER").
--   stats   = ChrSpecs primary stats (Stamina marks the tank specs).
--   roles   = ChrSpecs role flags: MELEE, RANGED, CASTER, TANK, HEALER, SUPPORT.
-- Fleshweaver (25) and Grovekeeper (58) also carry HEALER because the server lists them as
-- healers. Spec order per class is kept from the previous version of this file so saved
-- custom weights (gear_CUSTOM_<index>_*) stay on the same spec.

local ZGV = ZygorGuidesViewer
local ItemScore = ZGV.ItemScore

local CoAClassSpec = {
  ["BARBARIAN"] = { name="Barbarian", classId=12, specs={
    { name="Headhunting",   id=1,   tab="TACTICS",       roles={"RANGED"},           stats={"Agility"} },
    { name="Brutality",     id=2,   tab="BRUTALITY",     roles={"MELEE"},            stats={"Agility"} },
    { name="Ancestry",      id=3,   tab="ANCESTRY",      roles={"MELEE","SUPPORT"},  stats={"Agility"} },
  }},
  ["WITCHDOCTOR"] = { name="Witch Doctor", classId=13, specs={
    { name="Shadowhunting", id=4,   tab="SHADOWHUNTING", roles={"RANGED"},           stats={"Agility"} },
    { name="Voodoo",        id=5,   tab="VOODOO",        roles={"CASTER"},           stats={"Intellect","Spirit"} },
    { name="Brewing",       id=6,   tab="BREWING",       roles={"HEALER"},           stats={"Spirit"} },
  }},
  ["DEMONHUNTER"] = { name="Felsworn", classId=14, specs={
    { name="Slayer",        id=8,   tab="SLAYING",       roles={"MELEE"},            stats={"Agility"} },
    { name="Infernal",      id=7,   tab="FELBLOOD",      roles={"CASTER"},           stats={"Intellect","Spirit"} },
    { name="Tyrant",        id=9,   tab="DEMONOLOGY",    roles={"TANK"},             stats={"Agility","Stamina"} },
  }},
  ["WITCHHUNTER"] = { name="Witch Hunter", classId=15, specs={
    { name="Boltslinger",   id=10,  tab="BOLTSLINGER",   roles={"RANGED"},           stats={"Agility","Intellect"} },
    { name="Houndmaster",   id=11,  tab="DARKNESS",      roles={"RANGED"},           stats={"Agility","Intellect"} },
    { name="Inquisition",   id=12,  tab="INQUISITION",   roles={"MELEE"},            stats={"Agility","Intellect"} },
    { name="Black Knight",  id=97,  tab="WITCHKNIGHT",   roles={"TANK"},             stats={"Agility","Stamina"} },
  }},
  ["STORMBRINGER"] = { name="Stormbringer", classId=16, specs={
    { name="Maelstrom",     id=14,  tab="GIFTS",         roles={"CASTER"},           stats={"Intellect"} },
    { name="Lightning",     id=15,  tab="LIGHTNING",     roles={"CASTER"},           stats={"Intellect"} },
    { name="Wind",          id=13,  tab="WIND",          roles={"CASTER","SUPPORT"}, stats={"Intellect"} },
  }},
  ["FLESHWARDEN"] = { name="Knight of Xoroth", classId=17, specs={
    { name="Hellfire",      id=16,  tab="HELLFIRE",      roles={"MELEE"},            stats={"Strength","Intellect"} },
    { name="Defiance",      id=17,  tab="DEFIANCE",      roles={"TANK"},             stats={"Strength","Stamina"} },
    { name="War",           id=18,  tab="WAR",           roles={"MELEE"},            stats={"Strength"} },
  }},
  ["GUARDIAN"] = { name="Guardian", classId=18, specs={
    { name="Gladiator",     id=19,  tab="GLADIATOR",     roles={"MELEE"},            stats={"Strength"} },
    { name="Inspiration",   id=20,  tab="INSPIRATION",   roles={"MELEE","SUPPORT"},  stats={"Strength"} },
    { name="Vanguard",      id=21,  tab="PROTECTION",    roles={"TANK"},             stats={"Strength","Stamina"} },
  }},
  ["MONK"] = { name="Templar", classId=19, specs={
    { name="Oathkeeper",    id=22,  tab="DISCIPLINE",    roles={"TANK"},             stats={"Agility","Stamina"} },
    { name="Zealot",        id=23,  tab="FIGHTING",      roles={"MELEE"},            stats={"Agility"} },
    { name="Crusader",      id=24,  tab="RUNES",         roles={"MELEE"},            stats={"Agility"} },
  }},
  ["SONOFARUGAL"] = { name="Bloodmage", classId=20, specs={
    { name="Fleshweaver",   id=25,  tab="FLESHWEAVER",   roles={"HEALER","SUPPORT"}, stats={"Spirit"} },
    { name="Sanguine",      id=26,  tab="BLOOD",         roles={"CASTER"},           stats={"Spirit","Stamina"} },
    { name="Accursed",      id=27,  tab="FEROCITY",      roles={"MELEE","CASTER"},   stats={"Agility"} },
    { name="Eternal",       id=99,  tab="PACKLEADER",    roles={"TANK"},             stats={"Agility","Stamina"} },
  }},
  ["RANGER"] = { name="Ranger", classId=21, specs={
    { name="Archery",       id=28,  tab="ARCHERY",       roles={"RANGED"},           stats={"Agility"} },
    { name="Farstrider",    id=29,  tab="SURVIVAL",      roles={"RANGED","SUPPORT"}, stats={"Agility"} },
    { name="Brigand",       id=30,  tab="DUELING",       roles={"MELEE"},            stats={"Agility"} },
  }},
  ["CHRONOMANCER"] = { name="Chronomancer", classId=22, specs={
    { name="Infinite",      id=32,  tab="DUALITY",       roles={"CASTER"},           stats={"Spirit"} },
    { name="Time",          id=31,  tab="DISPLACEMENT",  roles={"HEALER"},           stats={"Spirit"} },
    { name="Artificer",     id=33,  tab="TIME",          roles={"RANGED"},           stats={"Spirit"} },
  }},
  ["NECROMANCER"] = { name="Necromancer", classId=23, specs={
    { name="Death",         id=34,  tab="DEATH",         roles={"CASTER"},           stats={"Intellect"} },
    { name="Animation",     id=35,  tab="ANIMATION",     roles={"CASTER"},           stats={"Intellect"} },
    { name="Rime",          id=36,  tab="RIME",          roles={"CASTER"},           stats={"Intellect"} },
  }},
  ["PYROMANCER"] = { name="Pyromancer", classId=24, specs={
    { name="Incineration",  id=38,  tab="INCINERATION",  roles={"CASTER"},           stats={"Intellect"} },
    { name="Flameweaving",  id=37,  tab="DESTRUCTION",   roles={"HEALER"},           stats={"Spirit"} },
    { name="Draconic",      id=39,  tab="DRACONIC",      roles={"CASTER"},           stats={"Intellect"} },
  }},
  ["CULTIST"] = { name="Cultist", classId=25, specs={
    { name="Heretic",       id=40,  tab="INFLUENCE",     roles={"HEALER"},           stats={"Intellect","Strength"} },
    { name="Corruption",    id=41,  tab="CORRUPTION",    roles={"CASTER"},           stats={"Intellect"} },
    { name="Godblade",      id=42,  tab="GODBLADE",      roles={"MELEE"},            stats={"Strength"} },
    { name="Dreadnought",   id=96,  tab="BULWARK",       roles={"TANK"},             stats={"Strength","Stamina"} },
  }},
  ["STARCALLER"] = { name="Starcaller", classId=26, specs={
    { name="Sentinel",      id=44,  tab="MOONBOW",       roles={"RANGED"},           stats={"Intellect"} },
    { name="Warden",        id=45,  tab="HYDROMANCY",    roles={"MELEE"},            stats={"Intellect"} },
    { name="Moon Priest",   id=43,  tab="TIDES",         roles={"HEALER"},           stats={"Intellect"} },
    { name="Moon Guard",    id=100, tab="ASTRALWARFARE", roles={"TANK"},             stats={"Intellect","Stamina"} },
  }},
  ["SUNCLERIC"] = { name="Sun Cleric", classId=27, specs={
    { name="Piety",         id=46,  tab="PIETY",         roles={"CASTER"},           stats={"Intellect"} },
    { name="Valkyrie",      id=47,  tab="VALKYR",        roles={"MELEE"},            stats={"Strength"} },
    { name="Seraphim",      id=48,  tab="SERAPHIM",      roles={"TANK"},             stats={"Strength","Stamina"} },
    { name="Blessings",     id=98,  tab="BLESSINGS",     roles={"HEALER"},           stats={"Intellect"} },
  }},
  ["TINKER"] = { name="Tinker", classId=28, specs={
    { name="Demolition",    id=49,  tab="FIREARMS",      roles={"RANGED"},           stats={"Agility","Intellect"} },
    { name="Mechanics",     id=50,  tab="MECHANICS",     roles={"RANGED"},           stats={"Agility","Intellect"} },
    { name="Invention",     id=51,  tab="INVENTION",     roles={"HEALER"},           stats={"Intellect"} },
  }},
  ["PROPHET"] = { name="Venomancer", classId=29, specs={
    { name="Fortitude",     id=52,  tab="FORTITUDE",     roles={"TANK"},             stats={"Agility","Stamina"} },
    { name="Stalking",      id=53,  tab="STALKING",      roles={"MELEE"},            stats={"Intellect"} },
    { name="Rot",           id=54,  tab="VENOM",         roles={"CASTER"},           stats={"Intellect"} },
    { name="Vizier",        id=101, tab="VIZIER",        roles={"HEALER"},           stats={"Intellect"} },
  }},
  ["REAPER"] = { name="Reaper", classId=30, specs={
    { name="Soul",          id=55,  tab="SOUL",          roles={"MELEE"},            stats={"Strength"} },
    { name="Harvest",       id=56,  tab="REAPING",       roles={"MELEE"},            stats={"Strength"} },
    { name="Domination",    id=57,  tab="DOMINATION",    roles={"TANK"},             stats={"Strength","Stamina"} },
  }},
  ["WILDWALKER"] = { name="Primalist", classId=31, specs={
    { name="Grovekeeper",   id=58,  tab="LIFE",          roles={"SUPPORT","HEALER"}, stats={"Strength","Intellect"} },
    { name="Wildwalker",    id=59,  tab="PRIMAL",        roles={"MELEE"},            stats={"Strength"} },
    { name="Mountain King", id=60,  tab="MOUNTAINKING",  roles={"TANK"},             stats={"Strength","Stamina"} },
    { name="Geomancy",      id=95,  tab="GEOMANCY",      roles={"CASTER"},           stats={"Intellect"} },
  }},
  ["SPIRITMAGE"] = { name="Runemaster", classId=32, specs={
    { name="Engravement",   id=61,  tab="RUNIC",         roles={"MELEE"},            stats={"Agility"} },
    { name="Glyphic",       id=62,  tab="ARCANE",        roles={"CASTER"},           stats={"Intellect","Spirit"} },
    { name="Riftblade",     id=63,  tab="RIFTBLADE",     roles={"MELEE"},            stats={"Agility"} },
  }},
}

-- Neutral stat names -> this addon's stat keys.
local STAT_KEYS = {
	Agility = "AGILITY", Strength = "STRENGTH", Intellect = "INTELLECT", Spirit = "SPIRIT",
	Stamina = "STAMINA", AttackPower = "ATTACK_POWER", RangedAttackPower = "RANGED_ATTACK_POWER",
	SpellPower = "SPELL_POWER", CritRating = "CRIT", HitRating = "HIT", HasteRating = "HASTE",
	ArmorPenetration = "ARMOR_PENETRATION", Expertise = "EXPERTISE", Armor = "ARMOR", Dodge = "DODGE",
	Parry = "PARRY", Block = "BLOCK", BlockValue = "BLOCK_VALUE", Defense = "DEFENSE_SKILL",
	Mp5 = "MANA_REGENERATION", DPS = "DAMAGE_PER_SECOND",
}

-- Role templates. The spec's main primary stat is worth 1; everything else is relative to it.
-- Shapes follow this addon's stock WotLK weights for the same role (see Item-Statweights.lua),
-- e.g. Armor stays tiny because it is scored on the item's raw armor value.
local function IsSpellStat(stat) return stat == "Intellect" or stat == "Spirit" end

local TEMPLATES = {
	MELEE = function(main)
		local w = { HitRating=0.8, Expertise=0.7, CritRating=0.7, HasteRating=0.55, ArmorPenetration=0.55, DPS=3, Stamina=0.05 }
		if IsSpellStat(main) then w.AttackPower, w.SpellPower = 0.35, 0.35 else w.AttackPower = 0.45 end
		return w
	end,
	RANGED = function(main)
		if IsSpellStat(main) then
			return { SpellPower=0.6, RangedAttackPower=0.3, HitRating=0.8, CritRating=0.65, HasteRating=0.6, DPS=1.5, Stamina=0.05 }
		end
		return { RangedAttackPower=0.45, HitRating=0.8, CritRating=0.7, HasteRating=0.55, ArmorPenetration=0.5, DPS=3, Stamina=0.05 }
	end,
	CASTER = function(main)
		local w = { SpellPower=0.85, HitRating=0.8, CritRating=0.6, HasteRating=0.65, Mp5=0.2, Stamina=0.05 }
		if main ~= "Spirit" then w.Spirit = 0.25 end
		return w
	end,
	HEALER = function(main)
		local w = { SpellPower=0.9, HasteRating=0.7, CritRating=0.55, Mp5=0.6, HitRating=0.05, Stamina=0.05 }
		if main == "Spirit" then w.Intellect = 0.4
		elseif main == "Intellect" then w.Spirit = 0.4
		else w.Intellect, w.Spirit = 0.5, 0.3 end
		return w
	end,
	SUPPORT = function(main)
		return { AttackPower=0.35, SpellPower=0.35, HasteRating=0.6, CritRating=0.5, HitRating=0.5, Mp5=0.3, DPS=2, Stamina=0.05 }
	end,
	TANK = function(main)
		local w = { Defense=0.85, Dodge=0.8, Parry=0.7, Block=0.35, BlockValue=0.3, Armor=0.05,
			HitRating=0.35, Expertise=0.45, HasteRating=0.2, DPS=1 }
		if IsSpellStat(main) then w.SpellPower = 0.3 else w.AttackPower = 0.1 end
		return w
	end,
}

local function HasRole(spec, role)
	for _, r in ipairs(spec.roles or {}) do if r == role then return true end end
	return false
end

-- The role whose template a spec uses: tank and healer win over damage roles; a spec that is
-- only SUPPORT (Grovekeeper) uses the hybrid support template.
local function TemplateRole(spec)
	if HasRole(spec, "TANK") then return "TANK" end
	if HasRole(spec, "SUPPORT") and HasRole(spec, "HEALER") and spec.roles[1] == "SUPPORT" then return "SUPPORT" end
	if HasRole(spec, "HEALER") then return "HEALER" end
	if HasRole(spec, "MELEE") then return "MELEE" end
	if HasRole(spec, "RANGED") then return "RANGED" end
	if HasRole(spec, "CASTER") then return "CASTER" end
	return "SUPPORT"
end

-- The spec's damage/healing primary stats (Stamina excluded).
local function PrimaryStats(spec)
	local list = {}
	for _, s in ipairs(spec.stats or {}) do if s ~= "Stamina" then list[#list + 1] = s end end
	return list
end

-- The character's chosen primary stat (CoA lets a spec pick between its primaries), lowercase.
local function ActivePrimaryStatName()
	local ps = C_PrimaryStat
	if type(ps) ~= "table" or type(ps.GetActivePrimaryStat) ~= "function" then return nil end
	local function try(...)
		local ok, stat = pcall(ps.GetActivePrimaryStat, ...)
		if not ok or not stat then return nil end
		if type(stat) == "string" then return stat:lower() end
		if type(ps.GetPrimaryStatInfo) == "function" then
			for _, args in ipairs({ { ps, stat }, { stat } }) do
				local ok2, a, b, c, d = pcall(ps.GetPrimaryStatInfo, unpack(args))
				if ok2 then
					for _, v in ipairs({ d, a, b, c }) do
						if type(v) == "string" and v ~= "" then return v:lower() end
					end
				end
			end
		end
	end
	return try(ps) or try()
end

-- Weights for one spec, in neutral names. activeStat (lowercase) picks the main primary when the
-- spec has two; the other primary is then worth little, as only the chosen one scales the spec.
local function BuildWeights(spec, activeStat)
	local primaries = PrimaryStats(spec)
	local main = primaries[1]
	if activeStat then
		for _, s in ipairs(primaries) do if s:lower() == activeStat then main = s break end end
	end
	local role = TemplateRole(spec)
	local w = TEMPLATES[role](main)
	if role == "TANK" then
		w.Stamina = 1
		if main then w[main] = 0.6 end
		for _, s in ipairs(primaries) do if s ~= main then w[s] = math.max(w[s] or 0, activeStat and 0.15 or 0.45) end end
	else
		if main then w[main] = 1 end
		for _, s in ipairs(primaries) do if s ~= main then w[s] = math.max(w[s] or 0, activeStat and 0.25 or 0.8) end end
	end
	return w, role, main
end

-- Usability is decided from the character's own armor/weapon skills (see
-- class_can_use_standard_family in Item-ItemScore.lua), so every family is allowed here.
local ALL_ITEMTYPES = { CLOTH=1, LEATHER=1, MAIL=1, PLATE=1, SHIELD=1, BOW=1, CROSSBOW=1, DAGGER=1, FIST=1, GUN=1,
	MACE=1, TH_MACE=1, TH_POLE=1, TH_STAFF=1, SWORD=1, TH_SWORD=1, AXE=1, TH_AXE=1, WAND=1, THROWN=1, OFFHAND=1,
	MISCARM=1, JEWELERY=1 }

local function BuildRule(spec, activeStat)
	local weights, role, main = BuildWeights(spec, activeStat)
	local stats = {}
	for neutral, weight in pairs(weights) do
		local key = STAT_KEYS[neutral]
		if key then stats[key] = weight end
	end
	stats.STAMINA = stats.STAMINA or 0.001 -- tie-breaker, as the stock builds do
	local itemtypes = {}
	for k, v in pairs(ALL_ITEMTYPES) do itemtypes[k] = v end
	spec.role, spec.mainStat = role, main
	return { name = spec.name, itemtypes = itemtypes, stats = stats, caps = {} }
end

ItemScore.CoAClassSpecs = CoAClassSpec

-- Fill rules.CUSTOM with this class's specs, weighted for the chosen primary stat.
local function FillRules(self, activeStat)
	local coa = self.CoAClass
	local rules = self.rules.CUSTOM
	for i, spec in ipairs(coa.specs) do
		local rule = BuildRule(spec, activeStat)
		if rules[i] then
			-- keep the table identity: other code may hold the old reference
			wipe(rules[i].stats) for k, v in pairs(rule.stats) do rules[i].stats[k] = v end
			rules[i].name = rule.name
		else
			rules[i] = rule
		end
	end
	for i = #rules, #coa.specs + 1, -1 do rules[i] = nil end
	coa.weightStat = activeStat or false
end

-- Replace the generic CUSTOM builds with the player's CoA class specs. Safe to call again.
function ItemScore:ApplyCoAClassRules()
	if self.CoAClass then return true end
	local className, token = UnitClass("player")
	local data = token and CoAClassSpec[token]
	if not data or (self.rules[token] and token ~= "CUSTOM") then return false end

	local names, sources, byId, byTab = {}, {}, {}, {}
	for i, spec in ipairs(data.specs) do
		names[i] = spec.name
		byId[spec.id] = i
		byTab[spec.tab] = i
		sources[i] = { label = ("Conquest of Azeroth %s %s (ChrSpecs %d: %s, %s)"):format(data.name, spec.name, spec.id,
			table.concat(spec.roles, "/"), table.concat(spec.stats, "/")), mode = "coa_class_spec" }
	end
	self.rules.CUSTOM = {}
	self.CoAClass = { token = token, name = data.name or className, specs = data.specs, byId = byId, byTab = byTab }
	FillRules(self, nil)
	if self.RuleSources then self.RuleSources.CUSTOM = sources end
	if ZGV.SpecByNumber then ZGV.SpecByNumber.CUSTOM = names end
	if self.Builds and self.SetData then self:SetData() end -- refresh build names if already built
	return true
end

-- Re-weight the specs when the character's chosen primary stat changes.
function ItemScore:RefreshCoAPrimaryWeights()
	local coa = self.CoAClass
	if not coa then return end
	local stat = ActivePrimaryStatName() or false
	if coa.weightStat == stat then return end
	FillRules(self, stat or nil)
end

-- ---------------------------------------------------------------------------------------
-- Spec detection
-- ---------------------------------------------------------------------------------------

local function CA() return C_CharacterAdvancement end

local function Call(fn, ...)
	if type(fn) ~= "function" then return nil end
	local ok, a, b = pcall(fn, ...)
	if ok then return a, b end
end

-- Shared trees in the known-entry list that are not a spec.
local NON_SPEC_TABS = { CLASS = true, NONE = true, GENERAL = true, [""] = true }

-- Spec index for a value GetActiveChrSpec returned (a ChrSpecs ID, or a spec token).
function ItemScore:CoASpecIndexFor(value)
	local coa = self.CoAClass
	if not coa or value == nil then return nil end
	if type(value) == "number" then
		if coa.byId[value] then return coa.byId[value] end
		if C_ClassInfo and C_ClassInfo.GetSpecInfoByID then
			local info = Call(C_ClassInfo.GetSpecInfoByID, value)
			if type(info) == "table" and info.Spec then return coa.byTab[tostring(info.Spec):upper()] end
		end
		return nil
	end
	if type(value) == "string" then
		local up = value:upper()
		if coa.byTab[up] then return coa.byTab[up] end
		for i, spec in ipairs(coa.specs) do if spec.name:upper() == up then return i end end
	end
	return nil
end

-- The spec whose talents the character has learned, from the spec tree of each known entry.
function ItemScore:CoASpecFromKnownEntries()
	local api, coa = CA(), self.CoAClass
	if not (api and coa) then return nil end
	local entries = Call(api.GetKnownTalentEntries)
	if type(entries) ~= "table" then return nil end
	local counts, best, bestCount = {}, nil, 0
	for _, e in pairs(entries) do
		if type(e) == "table" then
			local tab = e.Tab or e.tab
			if not tab and (e.ID or e.id) and api.GetEntryByInternalID then
				local full = Call(api.GetEntryByInternalID, e.ID or e.id)
				tab = type(full) == "table" and full.Tab or nil
			end
			local idx = tab and not NON_SPEC_TABS[tostring(tab):upper()] and coa.byTab[tostring(tab):upper()]
			if idx then
				counts[idx] = (counts[idx] or 0) + 1
				if counts[idx] > bestCount then best, bestCount = idx, counts[idx] end
			end
		end
	end
	return best
end

-- The character's active CoA spec index, and where it came from.
-- 1. GetActiveChrSpec, unless the talent window holds an unsaved spec switch (IsPending), which
--    the server has not applied yet.
-- 2. The spec tree of the learned talents (what the server actually has).
-- 3. The last spec seen on this character.
function ItemScore:DetectCoASpecBuild()
	local coa = self.CoAClass
	if not coa then return nil end
	local api = CA()
	local idx, source
	if api then
		local pending = Call(api.IsPending) == true
		if not pending then
			idx = self:CoASpecIndexFor((Call(api.GetActiveChrSpec)))
			source = idx and "active spec"
		end
		if not idx then
			idx = self:CoASpecFromKnownEntries()
			source = idx and "learned talents"
		end
		if not idx and pending then
			-- nothing learned yet: the window's spec is the only hint, but only use it once saved
			idx = nil
		end
	end
	local db = ZGV.db and ZGV.db.char
	if not idx and db and db.gear_coa_spec_id then
		idx = coa.byId[db.gear_coa_spec_id]
		source = idx and "last known spec"
	end
	if idx and db then
		local specId = coa.specs[idx].id
		if db.gear_coa_spec_id ~= specId then
			local changed = db.gear_coa_spec_id ~= nil
			db.gear_coa_spec_id = specId
			if changed then
				-- the spec really changed: drop role/manual overrides made for the old spec and
				-- point the stat-weight editor at the new one
				if self.ClearActiveBuildOverride then self:ClearActiveBuildOverride() end
				if self.ClearPreTalentOverride then self:ClearPreTalentOverride() end
				db.gear_selected_build = idx
			end
		end
	end
	self.CoASpecSource = source
	return idx, source
end

-- The spec to start from: the detected spec, else the first one built on the chosen primary stat.
function ItemScore:GetCoADefaultBuild()
	local coa = self.CoAClass
	if not coa then return 1 end
	local detected = self:DetectCoASpecBuild()
	if detected then return detected end
	local chosen = ActivePrimaryStatName()
	if chosen then
		for i, spec in ipairs(coa.specs) do
			for _, s in ipairs(PrimaryStats(spec)) do
				if s:lower() == chosen then return i end
			end
		end
	end
	return 1
end

-- Spec for /zdps, /ztank and /zheal: the detected spec if it fits the role, else the first that does.
local ROLE_MATCH = {
	tank = { TANK = true },
	heal = { HEALER = true, SUPPORT = true },
	dps = { MELEE = true, RANGED = true, CASTER = true },
}
function ItemScore:GetCoARoleBuild(role)
	local coa, wanted = self.CoAClass, ROLE_MATCH[role]
	if not coa or not wanted then return nil end
	local preferred, first = self:GetCoADefaultBuild(), nil
	for i, spec in ipairs(coa.specs) do
		for _, r in ipairs(spec.roles or {}) do
			if wanted[r] then
				if i == preferred then return i end
				first = first or i
			end
		end
	end
	return first
end

-- /zcoaspec: show what the Gear Advisor detected and the weights it uses.
function ItemScore:PrintCoASpecReport()
	local coa = self.CoAClass
	if not coa then print("|cffffbb00Zygor Gear Advisor:|r not a Conquest of Azeroth class.") return end
	local api = CA()
	local rawActive = api and Call(api.GetActiveChrSpec)
	local pending = api and Call(api.IsPending)
	local idx, source = self:DetectCoASpecBuild()
	local spec = idx and coa.specs[idx]
	print(("|cffffbb00Zygor Gear Advisor:|r %s, GetActiveChrSpec=%s, pending=%s, learned-talent spec=%s"):format(
		coa.name, tostring(rawActive), tostring(pending), tostring(self:CoASpecFromKnownEntries() and coa.specs[self:CoASpecFromKnownEntries()].name)))
	print(("  detected: %s (%s); scoring with: %s"):format(spec and (spec.name .. " #" .. spec.id) or "none",
		tostring(source or "fallback"), tostring(self.playerspecName)))
	local active = ZGV.db and ZGV.db.char and tonumber(ZGV.db.char.gear_active_build)
	local rule = active and self.rules.CUSTOM[active]
	if rule then
		local parts = {}
		for k, v in pairs(rule.stats) do if v >= 0.01 then parts[#parts + 1] = ("%s=%.2f"):format(k, v) end end
		table.sort(parts)
		print("  weights: " .. table.concat(parts, ", "))
	end
end

SLASH_ZYGORCOASPEC1 = "/zcoaspec"
SlashCmdList["ZYGORCOASPEC"] = function() ItemScore:PrintCoASpecReport() end

ItemScore:ApplyCoAClassRules()
