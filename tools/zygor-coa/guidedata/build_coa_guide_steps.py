"""Build Guides/CoAStarterSteps.lua for coa-zygor: CoA classes in the starter guides.

2A: the class-gated starter steps also hold shared quests (e.g. Marshal McBride's "Investigate Echo Ridge"),
    so classes without a gated version (all CoA classes, Wildcard) never got them. One shared step is added
    before each gated run, hidden from the classes that have their own version.
2B: the CoA class letters each starter giver hands out, plus the turn-in at the class trainer. Each step is
    limited to its class and skips itself when the giver doesn't offer the letter (ZGV.CoAGuides:Offered).

The guide files are not changed: CoAGuides.lua adds the text to each guide's raw data when the add-on loads.

Usage: python build_coa_guide_steps.py <questie export .json.gz> <ZygorGuidesViewerRM folder> <output .lua>
Reads the export, the guide files and the client's map data (coords.py from questie-x); writes only the output.
"""
import gzip, json, os, re, sys

sys.path.insert(0, 'C:/Users/dotyt/tools/questie-x/coadb')  # coords.py: world position -> zone %, client DBCs
from coords import Zones

# CoA classes (ChrClasses ID -> UnitClass token)
COA = {12: 'BARBARIAN', 13: 'WITCHDOCTOR', 14: 'DEMONHUNTER', 15: 'WITCHHUNTER', 16: 'STORMBRINGER', 17: 'FLESHWARDEN',
       18: 'GUARDIAN', 19: 'MONK', 20: 'SONOFARUGAL', 21: 'RANGER', 22: 'CHRONOMANCER', 23: 'NECROMANCER',
       24: 'PYROMANCER', 25: 'CULTIST', 26: 'STARCALLER', 27: 'SUNCLERIC', 28: 'TINKER', 29: 'PROPHET', 30: 'REAPER',
       31: 'WILDWALKER', 32: 'SPIRITMAGE'}
COAMASK = sum(1 << (i - 1) for i in COA)
RACES = {0: None, 512: 'BloodElf', 1024: 'Draenei'}  # the letters' AllowableRaces values

A, H = 'Leveling/ZygorGuidesAlliance.lua', 'Leveling/ZygorGuidesHorde.lua'
# (file, guide title, giver, the letters' PrevQuestID, zone name, zone area, gap key)
# gap key: a shared quest inside the class-gated steps (2A); None = the guide has no such gap.
GUIDES = [
    (A, "Zygor's Alliance Leveling Guides\\Human (1-13)", 197, 7, 'Elwynn Forest', 12, 7),
    (A, "Zygor's Alliance Leveling Guides\\Night Elf (1-13)", 2079, 456, 'Teldrassil', 141, 456),
    (A, "Zygor's Alliance Leveling Guides\\Gnome (1-13)", 658, 179, 'Dun Morogh', 1, 179),
    (A, "Zygor's Alliance Leveling Guides\\Dwarf (1-13)", 658, 179, 'Dun Morogh', 1, 179),
    (A, "Zygor's Alliance Leveling Guides\\Draenei (1-13)", 16477, 9280, 'Azuremyst Isle', 3524, None),
    (H, "Zygor's Horde Leveling Guides\\Undead (1-13)", 1569, 364, 'Tirisfal Glades', 85, 364),
    (H, "Zygor's Horde Leveling Guides\\Tauren (1-13)", 2980, 747, 'Mulgore', 215, 747),
    (H, "Zygor's Horde Leveling Guides\\Orc (1-13)", 3143, 788, 'Durotar', 14, 788),
    (H, "Zygor's Horde Leveling Guides\\Troll (1-13)", 3143, 788, 'Durotar', 14, 788),
    (H, "Zygor's Horde Leveling Guides\\Blood Elf (1-13)", 15278, 8325, 'Eversong Woods', 3430, None),
    ('Retail/Leveling/ZygorLevelingHordeCLASSIC.lua',
     'Leveling Guides\\Starter Guides (1-12)\\Eversong Woods (1-13) [Blood Elf Starter]', 15278, 8325,
     'Eversong Woods', 3430, 8330),
]
STOCK = {'WARRIOR', 'PALADIN', 'HUNTER', 'ROGUE', 'PRIEST', 'SHAMAN', 'MAGE', 'WARLOCK', 'DRUID', 'DEATHKNIGHT'}
ONLY = re.compile(r'^\|?only\b')
GOTO_XY = re.compile(r'goto\s+[^\n|]*?(\d+(?:\.\d+)?),\s*(\d+(?:\.\d+)?)')


def guide_raw(path, title):
    """The guide's step text as Lua sees it (long strings turn CRLF into LF)."""
    t = open(path, encoding='utf-8').read().replace('\r\n', '\n')
    m = re.search(r'(?m)^ZygorGuidesViewer:RegisterGuide\("%s",' % re.escape(title.replace('\\', '\\\\')), t)
    assert m, 'guide not found: ' + title
    s = t.index('[[', m.end()) + 2
    if t[s] == '\n':
        s += 1
    return t[s:t.index(']]', s)]


def split_steps(raw):
    """[(start of 'step', start of its line, indent, text)] for each step."""
    ms = list(re.finditer(r'(?m)^([ \t]*)step\b', raw))
    out = []
    for i, m in enumerate(ms):
        end = ms[i + 1].start() if i + 1 < len(ms) else len(raw)
        out.append((m.end(1), m.start(), m.group(1), raw[m.end(1):end]))
    return out


def body_lines(text):
    return [ln.strip() for ln in text.split('\n')[1:] if ln.strip()]


def gated_req(text):
    """'Human Mage' for a step limited to stock race/class pairs, else None."""
    for ln in body_lines(text):
        if ONLY.match(ln):
            req = re.sub(r'^\|?only\s+(if\s+)?', '', ln).strip()
            words = set(re.findall(r'[A-Z]+', req.upper()))
            if words & STOCK and not re.search(r'(?i)\bnot\b|!', req):
                return req
    return None


def ids(line):
    return set(int(x) for x in re.findall(r'##(\d+)', line))


def step_text(lines, gi, si):
    return 'step\n' + ''.join(gi + ln + '\n' for ln in lines) + si


def main(export, addon, out):
    d = json.load(gzip.open(export, 'rt', encoding='utf-8'))
    Q = {q['ID']: q for q in d['quests']}
    C = {c['entry']: c for c in d['creatures']}
    zones = Zones()
    for mp in zones.rects:  # same filter as build_coadb.py: drop CoA's small sub-maps
        zones.rects[mp] = [r for r in zones.rects[mp] if r[0] < 10000 or r[1] - r[2] >= 3000]

    def where(npc, area):
        for s in C[npc].get('spawns') or []:
            loc = zones.locate(s['map'], s['position_x'], s['position_y'], {area})
            if loc and loc[0] == area:
                return round(loc[1], 1), round(loc[2], 1)
        return None

    def clean(s):
        assert not re.search(r'[|\n\]#]', s), 'odd character in ' + repr(s)
        return s

    mask = lambda q: ((q.get('addon') or {}).get('AllowableClasses') or 0) & 0xFFFFFFFF
    letters, injects, report = {}, [], []
    for f, title, giver, prev, zname, area, gapkey in GUIDES:
        raw = guide_raw(os.path.join(addon, 'Guides', f), title)
        steps = split_steps(raw)
        texts = [s[3] for s in steps]
        inj = {}  # step index -> text inserted before it
        gi = re.match(r'\n([ \t]*)', texts[0][texts[0].index('\n'):]).group(1)

        # 2A: the shared step
        A_text, giver_xy = '', None
        if gapkey:
            var = [i for i, t in enumerate(texts) if gated_req(t) and re.search(r'##%d\b' % gapkey, t)]
            assert len(var) >= 2, (title, var)
            run = var[0]
            while run > 0 and gated_req(texts[run - 1]):
                run -= 1
            common = set.intersection(*[set().union(*(ids(ln) for ln in body_lines(texts[i]))) for i in var])
            base = body_lines(texts[var[-1]])
            shared = [ln for ln in base if not ONLY.match(ln) and ids(ln) <= common]
            reqs = []
            for i in var:
                for r in gated_req(texts[i]).split(','):
                    if r.strip() not in reqs:
                        reqs.append(r.strip())
            bar = '|' if any(ln.startswith('|only') for ln in base) else ''
            shared.append(bar + 'only if not ' + ','.join(reqs))
            A_text = step_text(shared, gi, steps[run][2])
            inj[run] = A_text
            report.append('%s: shared step before step %d (gated %s): %s' % (
                title.split('\\')[-1], run + 1, [i + 1 for i in var],
                ' | '.join(ln for ln in shared if '##' in ln or 'only' in ln)))

        # 2B: letters, right after the step that turns in the giver's unlock quest
        turnin = re.compile(r'turnin [^\n]*##%d\b' % prev)
        if turnin.search(A_text):
            src = A_text
        else:
            k = [i for i, t in enumerate(texts) if turnin.search(t) and not gated_req(t)][0]
            src = texts[k]
        gx, gy = GOTO_XY.search(src).groups()
        qs = sorted((q for q in Q.values() if mask(q) and not (mask(q) & ~COAMASK)
                     and giver in q['starters']['creature']
                     and (q.get('addon') or {}).get('PrevQuestID') == prev),
                    key=lambda q: ([COA[c] for c in COA if mask(q) & (1 << (c - 1))], q['ID']))
        B = []
        far = []
        for q in qs:
            cls = [COA[c] for c in COA if mask(q) & (1 << (c - 1))]
            race = RACES[q.get('AllowableRaces') or 0]
            req = ','.join((race + ' ' if race else '') + c for c in cls)
            end = q['enders']['creature']
            assert end, q['ID']
            pos = [(e, where(e, area)) for e in end]
            e, xy = ([p for p in pos if p[1]] or [(end[0], None)])[0]
            assert xy, 'trainer %d not in %s' % (e, zname)
            dist = ((xy[0] - float(gx)) ** 2 + (xy[1] - float(gy)) ** 2) ** .5
            if dist > 6:
                far.append('%s %s %.1f,%.1f (%.0f%% away)' % (cls[0], C[e]['name'], xy[0], xy[1], dist))
            only = ['only ' + req, 'only if ZGV.CoAGuides:Offered(%d)' % q['ID']]
            B.append(step_text(['goto %s,%s,%s' % (zname, gx, gy), '.talk %s##%d' % (clean(C[giver]['name']), giver),
                                '..accept %s##%d' % (clean(q['LogTitle']), q['ID'])] + only, gi, steps[0][2]))
            B.append(step_text(['goto %s,%s,%s' % (zname, xy[0], xy[1]), '.talk %s##%d' % (clean(C[e]['name']), e),
                                '..turnin %s##%d' % (q['LogTitle'], q['ID'])] + only, gi, steps[0][2]))
            letters[q['ID']] = (giver, C[giver]['name'], prev, q['LogTitle'], q['MinLevel'], ','.join(cls), race)
        B = ''.join(B)
        if turnin.search(A_text):
            inj[run] = A_text + B
        else:
            inj[k + 1] = B + inj.get(k + 1, '')
        report.append('%s: %d letters at %s%s' % (title.split('\\')[-1], len(qs), C[giver]['name'],
                                                   ('; far trainers: ' + '; '.join(far)) if far else ''))

        for i, text in sorted(inj.items()):
            anchor = texts[i].rstrip()
            assert raw.count(anchor) == 1, ('anchor not unique', title, i)
            assert ']==]' not in anchor + text
            injects.append((title, anchor, text))

    L = ['-- Generated by build_coa_guide_steps.py (coa-zygor). Do not edit by hand: re-run the generator.',
         '-- Source: %s (core %s, exported %s)' % (os.path.basename(export), d['meta'].get('core_commit', '?')[:8],
                                                  d['meta'].get('exported_at', '?')[:10]),
         '-- Adds CoA class letters and the shared starter quests to the starter guides; see CoAGuides.lua.',
         'local CoAGuides = ZygorGuidesViewer and ZygorGuidesViewer.CoAGuides',
         'if not CoAGuides then return end',
         '',
         '-- [quest] = { giver, giver name, unlock quest, title, min level, class(es), race }',
         'CoAGuides:AddLetters({']
    for qid in sorted(letters):
        g, gn, p, t, ml, cl, r = letters[qid]
        L.append('\t[%d] = { %d, "%s", %d, "%s", %d, "%s"%s },' % (qid, g, gn, p, t.replace('"', '\\"'), ml, cl,
                                                                   ', "%s"' % r if r else ''))
    L += ['})', '', 'CoAGuides:Inject({']
    for title, anchor, text in injects:
        L.append('\t{ "%s",' % title.replace('\\', '\\\\'))
        L.append('[==[%s]==],' % anchor)
        L.append('[==[%s]==] },' % text)
    L.append('})')
    open(out, 'w', encoding='utf-8', newline='\r\n').write('\n'.join(L) + '\n')
    print('\n'.join(report))
    print('%d letters, %d insertions -> %s' % (len(letters), len(injects), out))


if __name__ == '__main__':
    main(*sys.argv[1:4])
