"""Builds the CoA patch kit from the difference between clean and patched addon files.

Each change becomes a hunk: the original text (with a little context) and its replacement.
apply_coa_patch.py replays the hunks on a fresh download. Re-run this after changing the
patched install, so the kit always matches it.

    python make_kit.py
"""
import difflib, json, os, shutil

HERE = os.path.dirname(os.path.abspath(__file__))
ADDONS = r'D:\COA Client\Interface\AddOns'
PRISTINE_ZYGOR = r'C:\Users\dotyt\Downloads\Compressed\ZygorGuidesRemaster-3.3.5a_WOTLK-main\ZygorGuidesViewerRM'

# addon: (patched dir, pristine dir or {rel: pristine file}, files edited by hunks, files copied whole)
TARGETS = {
    'zygor': {
        'patched': os.path.join(ADDONS, 'ZygorGuidesViewerRM'),
        'pristine': PRISTINE_ZYGOR,
        'edit': ['files.xml', 'Goal.lua', 'Item-ItemScore.lua', 'Libs/Astrolabe/Astrolabe.lua',
                 'Libs/Astrolabe/Load.xml', 'Libs/LibRover-1.0/LibRover-1.0.lua', 'MapCoords.lua',
                 'MapSpotSet.lua', 'Parser.lua', 'Pointer.lua', 'Waypoints.lua',
                 'Options.lua', 'GuideBrowser.lua',
                 # custom zones (Pale Reach etc.) keep the client's own explored overlays (Helix)
                 'Foglight.lua',
                 # the gear popup holds a secure button, so hiding it in combat was blocked
                 'Item-Upgrades.lua'],
        'copy': ['CoAZones.lua', 'Data-WOTLK/CoA-ClassSpecs.lua', 'Libs/Astrolabe/AstrolabeCoAData.lua',
                 'ZygorTalentAdvisorCOA/files.xml', 'ZygorTalentAdvisorCOA/Data.lua',
                 'ZygorTalentAdvisorCOA/ZygorTalentAdvisorCOA.lua', 'ZygorTalentAdvisorCOA/Popout.lua',
                 'ZygorTalentAdvisorCOA/Overlay.lua', 'ZygorTalentAdvisorCOA/Preview.lua',
                 'ZygorTalentAdvisorCOA/Load.lua', 'ZygorTalentAdvisorCOA/Options.lua'],
    },
    'tomtom': {
        'patched': os.path.join(ADDONS, 'TomTom'),
        # Ascension/CoA clients replace TomTom's Astrolabe with their own (area IDs), so the
        # changes live in TomTom's own files. Originals were backed up before patching.
        'pristine': {rel: os.path.join(ADDONS, 'TomTom', '_CoA_original', os.path.basename(rel))
                     for rel in ('TomTom.lua', 'TomTom_Corpse.lua', 'TomTom_POIIntegration.lua')},
        'edit': ['TomTom.lua', 'TomTom_Corpse.lua', 'TomTom_POIIntegration.lua'],
        'copy': [],
    },
    'healbot': {
        'patched': os.path.join(ADDONS, 'HealBot'),
        # HealBot 3.3.5.4 keys its class tables by the first four letters of the class; CoA
        # classes ("CHRO", ...) are in none of them. Originals were backed up before patching.
        'pristine': {rel: os.path.join(ADDONS, 'HealBot', '_CoA_original', rel)
                     for rel in ('HealBot.lua', 'HealBot_Action.lua', 'HealBot_Options.lua')},
        'edit': ['HealBot.lua', 'HealBot_Action.lua', 'HealBot_Options.lua'],
        'copy': [],
    },
    'buttonforge': {
        'patched': os.path.join(ADDONS, 'ButtonForge'),
        # Button Forge 0.9.4 aborted its companion cache on the first nameless companion (Ascension's
        # collections have some), so it never finished starting up. Original backed up before patching.
        'pristine': {'Util.lua': os.path.join(ADDONS, 'ButtonForge', '_CoA_original', 'Util.lua')},
        'edit': ['Util.lua'],
        'copy': [],
    },
    'questie': {
        'patched': os.path.join(ADDONS, 'Questie-X'),
        # Questie-X (and its Ascension plugin) recognise Ascension only by realm name; the CoA realms
        # are named freely, so the Ascension client API counts too. Originals were backed up first.
        # Plus an upstream bug: recycled map pin frames lost their global name, so completed objective /
        # turn-in pins stayed on the map until /reload (QuestieFramePool.lua). And another: plugin-supplied
        # base tables were flagged "missing", forcing Runtime mode: Learner for everyone (QuestieInit.lua).
        # Turn-ins resolved by title could pick a same-named follow-up (Compat.lua), and the tracker kept an
        # old quest copy after Questie's cache rebuilt it, freezing its counts until /reload (QuestieQuest.lua).
        # QueryNPC was a table while the DB handles were built, so a lookup at login errored (QuestieDB.lua), and
        # nested kill-credit id lists were compared with 0 (QuestieLearner.lua, QuestieQuestPrivates.lua).
        # The arrow re-converted and sorted every objective spawn each second, a stutter on big objectives
        # (QuestieArrow.lua), and the player position was re-read 20 times a second (HBD.lua).
        # Tracker lines that got no text (a finished single objective without completion text) were set to height 0,
        # which left them without a position and crashed UpdateHeight with arithmetic on nil (QuestieTracker.lua).
        # In Auto mode the Learner swapped an objective's database spawns for the player's kill spots, in the spawn
        # lists and in the overrides it writes, so two kills hid every other pin (QuestieQuestPrivates.lua, QuestieLearner.lua).
        # Switching Data Source Mode back to Auto or Static called a DeepCopy that was never assigned (QuestieLearner.lua).
        # A quest giver hovered over or targeted from a distance got a second pin where the player stood, and learned
        # points pulled database positions toward them (QuestieLearner.lua, QuestieQuestPrivates.lua).
        # The backup for maps with no size scanned every global table for a mapData field, so another addon's table in
        # a different format crashed the tracker, and the bounds override wrote into that addon's data (HBD.lua).
        # Item objectives going up were tied to the last kill and saved by objective position, loot credited to the current
        # target replaced an item's database drops, and those drops became creature objectives, shifting every objective
        # along by one (QuestieLearner.lua). Saved mappings from older versions are cleared on load.
        # The clearing runs again from Stage 3, because stock items can't be looked up until the plugins have loaded
        # (QuestieInit.lua, QuestieLearner.lua).
        # Learner settings and mode changes restored a snapshot from before the plugins loaded, wiping all stock data until
        # a /reload; that no longer happens, and a mode change or data reset asks for a reload (QuestieLearner.lua,
        # QuestieInit.lua, QuestieOptionsDatabase.lua).
        # World map pins kept the map's old size when something resized it after they were drawn (HBD.lua).
        # Guessed drops stayed on items with a blank NPC-drop field, because they went in before the plugins and a plugin only
        # writes the fields it has, so a crate's item got pins on every nearby mob. They're now only used for items with no
        # known source, decided after the plugins load, and guesses for the rest aren't recorded, kept or shared (QuestieLearner.lua).
        # The Credits tab shows the coa-questie version; change COA_VERSION with every release (QuestieOptionsCredits.lua).
        'pristine': {rel: os.path.join(ADDONS, 'Questie-X', '_CoA_original', rel)
                     for rel in ('Modules/QuestieServer.lua', 'Compat/Compat.lua',
                                 'Modules/FramePool/QuestieFramePool.lua', 'Modules/QuestieInit.lua',
                                 'Modules/Quest/QuestieQuest.lua', 'Database/QuestieDB.lua',
                                 'Modules/QuestieLearner.lua', 'Modules/Quest/QuestieQuestPrivates.lua',
                                 'Modules/Arrow/QuestieArrow.lua', 'Compat/HBD.lua',
                                 'Modules/Tracker/QuestieTracker.lua',
                 'Modules/Options/DatabaseTab/QuestieOptionsDatabase.lua',
                 'Modules/Options/CreditsTab/QuestieOptionsCredits.lua')},
        'edit': ['Modules/QuestieServer.lua', 'Compat/Compat.lua', 'Modules/FramePool/QuestieFramePool.lua',
                 'Modules/QuestieInit.lua', 'Modules/Quest/QuestieQuest.lua', 'Database/QuestieDB.lua',
                 'Modules/QuestieLearner.lua', 'Modules/Quest/QuestieQuestPrivates.lua',
                 'Modules/Arrow/QuestieArrow.lua', 'Compat/HBD.lua', 'Modules/Tracker/QuestieTracker.lua',
                 'Modules/Options/DatabaseTab/QuestieOptionsDatabase.lua',
                 'Modules/Options/CreditsTab/QuestieOptionsCredits.lua'],
        'copy': [],
    },
    'questiedb': {
        'patched': os.path.join(ADDONS, 'Questie-X-AscensionDB'),
        'pristine': {rel: os.path.join(ADDONS, 'Questie-X-AscensionDB', '_CoA_original', rel)
                     for rel in ('AscensionLoader.lua', 'Zones/AscensionUiMapData.lua',
                                 'Zones/AscensionZoneTables.lua', 'Questie-X-AscensionDB.toc')},
        'edit': ['AscensionLoader.lua', 'Zones/AscensionUiMapData.lua', 'Zones/AscensionZoneTables.lua',
                 'Questie-X-AscensionDB.toc'],
        # map sizes for 26 CoA open-world sub-maps, from tools\questie-x\gen_coa_maps.py
        'copy': ['Zones/CoAExtraZones.lua'],
    },
    'azerothadmin': {
        'patched': os.path.join(ADDONS, 'AzerothAdmin'),
        # quality-of-life additions (movable/lockable windows, window scale, color presets) live in one new
        # file; the .toc only gains its line. Original .toc backed up first.
        'pristine': {'AzerothAdmin.toc': os.path.join(ADDONS, 'AzerothAdmin', '_CoA_original', 'AzerothAdmin.toc')},
        'edit': ['AzerothAdmin.toc'],
        'copy': ['Modules/CoAQoL.lua'],
    },
}
CONTEXT = 2  # unchanged lines kept on each side of a change, so each hunk is found in one place


def read_lines(path):
    with open(path, 'rb') as f:
        text = f.read().decode('latin-1')  # byte-transparent; files mix UTF-8 and Latin-1
    return text.replace('\r\n', '\n').split('\n')


def hunks_for(old, new):
    out = []
    whole = '\n'.join(old)
    sm = difflib.SequenceMatcher(None, old, new, autojunk=False)
    for group in sm.get_grouped_opcodes(CONTEXT):
        o1, o2 = group[0][1], group[-1][2]
        n1, n2 = group[0][3], group[-1][4]
        # Widen with unchanged lines until the original text occurs exactly once.
        while whole.count('\n'.join(old[o1:o2])) != 1:
            grew = False
            if o1 > 0 and n1 > 0 and old[o1 - 1] == new[n1 - 1]:
                o1, n1, grew = o1 - 1, n1 - 1, True
            if o2 < len(old) and n2 < len(new) and old[o2] == new[n2]:
                o2, n2, grew = o2 + 1, n2 + 1, True
            if not grew:
                break
        out.append({'old': '\n'.join(old[o1:o2]), 'new': '\n'.join(new[n1:n2])})
    return out


def main():
    kit = {}
    for addon, t in TARGETS.items():
        entries = {}
        for rel in t['edit']:
            pristine = t['pristine'][rel] if isinstance(t['pristine'], dict) else os.path.join(t['pristine'], rel)
            hunks = hunks_for(read_lines(pristine), read_lines(os.path.join(t['patched'], rel)))
            for h in hunks:
                assert '\n'.join(read_lines(pristine)).count(h['old']) == 1, (addon, rel, 'ambiguous hunk', h['old'][:80])
            entries[rel] = hunks
            print('%-7s %-38s %d hunk(s)' % (addon, rel, len(hunks)))
        for rel in t['copy']:
            dest = os.path.join(HERE, 'files', addon, rel)
            os.makedirs(os.path.dirname(dest), exist_ok=True)
            shutil.copyfile(os.path.join(t['patched'], rel), dest)
            print('%-7s %-38s copied' % (addon, rel))
        kit[addon] = {'edit': entries, 'copy': t['copy']}
    with open(os.path.join(HERE, 'hunks.json'), 'w', encoding='latin-1') as f:
        json.dump(kit, f, indent=1, ensure_ascii=True)
    print('wrote hunks.json')


if __name__ == '__main__':
    main()
