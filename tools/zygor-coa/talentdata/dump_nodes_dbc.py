"""Dumps CoA's talent tree nodes from the client's DBFilesClient\\CharacterAdvancement.dbc into nodes.tsv
(ID, name, class file, tab, spells, node shape, parents, AE cost, TE cost, auto-grant level, row gate, choice slot).
The talent window and the server both use this file (the server's copy had the same sha256 on 2026-12-03).

  python dump_nodes_dbc.py "D:\\COA Client\\Data" nodes.tsv nodes-20261001.tsv

The third file is the 10/01 dump of the old CoATalentNodeData.lua. It only supplies tab names for tab IDs
(the DBC stores tabs as numbers); a tab it doesn't know is written as "tab<ID>".
"""
import glob
import os
import struct
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'))
from mpq import MPQ  # noqa: E402

DATA, OUT, OLD = sys.argv[1], sys.argv[2], sys.argv[3]
NAME = 'DBFilesClient\\CharacterAdvancement.dbc'
CLASS_FILES = {14: 'Barbarian', 15: 'WitchDoctor', 16: 'DemonHunter', 17: 'WitchHunter', 18: 'Stormbringer',
               19: 'KnightOfXoroth', 20: 'Guardian', 21: 'Monk', 22: 'SonOfArugal', 23: 'Ranger',
               24: 'Chronomancer', 25: 'Necromancer', 26: 'Pyromancer', 27: 'Cultist', 28: 'Starcaller',
               29: 'SunCleric', 30: 'Tinker', 31: 'Primalist', 32: 'Reaper', 33: 'Venomancer', 34: 'Runemaster'}
# WDBC record offsets, worked out 2026-12-03 (692-byte records, 179 fields).
OFF_SPELLS, OFF_CLASS, OFF_TAB, OFF_NAME, OFF_SHAPE = 20, 128, 132, 188, 612
OFF_AE, OFF_TE, OFF_GRANT = 56, 60, 104  # point cost per rank; level the game grants a free talent at (0 = picked)
# The talents a node hangs from (it needs one of them): up to 5 node IDs from byte 415, ended by a 0. Checked
# against the October Chronomancer tree (all 46 nodes match) and the Sun Cleric Load that stopped at Purity.
OFF_PARENTS, MAX_PARENTS = 415, 5
# Row gate: points that must be spent in the node's tab before it can be taken (0, 8 or 23 in every CoA tree on
# 12/03). Seen in game: a level 60 Blessings Load with 22 points above the last row showed that row locked, "1".
OFF_GATE = 156
# Choice slot: talents with the same non-zero value here share one spot in the tree (the node with arrows), and only
# one of them can be taken. 0 = a normal node. On 12/04 all 295 slots' talents had the same column/row (floats at
# 398/402). Seen in game: Vizier's Lifemender was refused next to Melioration, which shares its slot.
OFF_CHOICE = 116

# The last patch (in name order) that has the file wins, like the client's own patch order.
blob, src = None, None
for p in sorted(glob.glob(os.path.join(DATA, '*.MPQ')) + glob.glob(os.path.join(DATA, '*.mpq')), key=str.lower):
    try:
        b = MPQ(p).read(NAME)
    except Exception:
        b = None
    if b:
        blob, src = b, p
assert blob, 'CharacterAdvancement.dbc not found in ' + DATA
magic, nrec, nfld, rsz, ssz = struct.unpack_from('<4s4I', blob, 0)
assert magic == b'WDBC' and rsz == 692 and nfld == 179, 'unexpected DBC layout %r %d %d' % (magic, nfld, rsz)
sb = 20 + nrec * rsz
strings = blob[sb:sb + ssz]


def text(off):
    return strings[off:strings.find(b'\0', off)].decode('utf-8', 'replace') if off else ''


old_tab_of = {}
for line in open(OLD, encoding='latin-1'):
    f = line.rstrip('\n').split('\t')
    old_tab_of[int(f[0])] = f[3]
tab_name = {}
rows = []
for i in range(nrec):
    r = blob[20 + i * rsz: 20 + (i + 1) * rsz]
    u = lambda off: struct.unpack_from('<I', r, off)[0]  # noqa: E731
    cls = CLASS_FILES.get(u(OFF_CLASS))
    if not cls:
        continue  # stock-class and other non-CoA entries
    nid, tab = u(0), u(OFF_TAB)
    if nid in old_tab_of:
        tab_name.setdefault(tab, old_tab_of[nid])
    spells = [x for x in struct.unpack_from('<9I', r, OFF_SPELLS) if x]
    parents = []
    for k in range(MAX_PARENTS):
        x = u(OFF_PARENTS + 4 * k)
        if not x:
            break
        parents.append(x)
    rows.append((nid, text(u(OFF_NAME)), cls, tab, spells, text(u(OFF_SHAPE)), parents, u(OFF_AE), u(OFF_TE), u(OFF_GRANT),
                 u(OFF_GATE), u(OFF_CHOICE)))
with open(OUT, 'w', encoding='utf-8', newline='\n') as out:
    for nid, name, cls, tab, spells, shape, parents, ae, te, grant, gate, choice in sorted(rows):
        out.write('%d\t%s\t%s\t%s\t%s\t%s\t%s\t%d\t%d\t%d\t%d\t%d\n' % (nid, name.replace('\t', ' '), cls, tab_name.get(tab, 'tab%d' % tab),
                                                              ','.join(map(str, spells)), shape, ','.join(map(str, parents)),
                                                              ae, te, grant, gate, choice))
print('nodes', len(rows), 'from', os.path.basename(src), '| tabs named', len(tab_name))

# spells.tsv next to nodes.tsv: name + description (Spell.dbc) of every spell on those nodes. The build
# generator compares them with Sidekick's text, because node labels and positions have changed since July.
want = set(s for row in rows for s in row[4])
sblob = None
for p in sorted(glob.glob(os.path.join(DATA, '*.MPQ')) + glob.glob(os.path.join(DATA, '*.mpq')), key=str.lower):
    try:
        b = MPQ(p).read('DBFilesClient\\Spell.dbc')
    except Exception:
        b = None
    if b:
        sblob = b
assert sblob, 'Spell.dbc not found in ' + DATA
magic, snrec, snfld, srsz, sssz = struct.unpack_from('<4s4I', sblob, 0)
ssb = 20 + snrec * srsz
sstrings = sblob[ssb:ssb + sssz]


def stext(off):
    return sstrings[off:sstrings.find(b'\0', off)].decode('utf-8', 'replace') if 0 < off < len(sstrings) else ''


srec = {struct.unpack_from('<I', sblob, 20 + i * srsz)[0]: 20 + i * srsz for i in range(snrec)}
fireball = [stext(struct.unpack_from('<I', sblob, srec[133] + off)[0]) for off in range(0, srsz, 4)]
NAME_OFF = 4 * fireball.index('Fireball')
DESC_OFF = 4 * next(k for k, s in enumerate(fireball) if 'fiery ball' in s.lower())
found = 0
with open(os.path.join(os.path.dirname(OUT) or '.', 'spells.tsv'), 'w', encoding='utf-8', newline='\n') as out:
    for sid in sorted(want):
        if sid in srec:
            name, desc = (stext(struct.unpack_from('<I', sblob, srec[sid] + off)[0]) for off in (NAME_OFF, DESC_OFF))
            out.write('%d\t%s\t%s\n' % (sid, name.replace('\t', ' '), ' '.join(desc.split())))
            found += 1
print('spells', found, 'of', len(want))
