"""Builds ZygorTalentAdvisorCOA\\Data.lua from Ascension Sidekick's CoA leveling builds.

Inputs (in this folder):
  data.js     https://ascensionsidekick.com/data.js  (refresh with: curl -sSL -o data.js https://ascensionsidekick.com/data.js)
  nodes.tsv   the live CoA tree (ID, name, class, tab, spells, shape, parents, AE cost, TE cost, grant level, row
              gate, choice slot) from the client's CharacterAdvancement.dbc, by dump_nodes_dbc.py
  spells.tsv  name + description of every spell on those nodes (Spell.dbc), also by dump_nodes_dbc.py
  nodes-20261001.tsv  the 10/01 dump of the old CoATalentNodeData.lua (dump_nodes.lua), for its spell IDs
  aliases.tsv spec tab aliases (class file, internal tab name, display name) dumped by dump_aliases.lua
  build-fixes.tsv  hand-made fixes for builds the live tree no longer fits (see the file)

Sidekick's builds date from July 2026. Since then the tree has moved, renamed and replaced talents, and its
node labels don't always match their spells. Each pick goes to the node in its own tab whose spell fits it
best (see resolve_build). Then every build is checked against the tree's connections, since the game only
takes a talent that hangs from one already taken: a move that lands where the build can't reach goes back
(fix_unreachable_moves), build-fixes.tsv is applied, free talents a pick hangs from are added
(add_free_parents) and picks wait for their parent and for their row to open (order_path: a row needs 0, 8
or 23 points spent in its tree first). Data.lua is only written when every pick can be reached, every row is
open in time, no build takes two talents from one choice slot (the game takes only one of them) and every build
fits in 26 ability + 25 talent points. Every change is listed in resolve-report.txt.

  python build_ztacoa_data.py <output Data.lua>
"""
import json, re, sys, time

OUT = sys.argv[1]

t = open('data.js', encoding='utf-8').read()
D = json.loads(t[t.index('=') + 1:].strip().rstrip(';'))
LB = D['coaLevelBuilds']

def read_nodes(path):
    out = {}
    for line in open(path, encoding='utf-8', errors='replace'):
        f = line.rstrip('\n').split('\t')
        i, n, c, tab, sp = f[:5]
        nd = {'name': n, 'classFile': c, 'tab': tab, 'spells': [int(x) for x in sp.split(',') if x]}
        if len(f) >= 10:  # dump_nodes_dbc.py since 12/03
            nd.update(parents=[int(x) for x in f[6].split(',') if x], ae=int(f[7]), te=int(f[8]), grant=int(f[9]),
                      gate=int(f[10]) if len(f) > 10 else None, choice=int(f[11]) if len(f) > 11 else None)
        out.setdefault(int(i), nd)
    return out


nodes = read_nodes('nodes.tsv')               # the live tree
assert all(nd.get('gate') is not None for nd in nodes.values()), 'nodes.tsv has no row gates: rerun dump_nodes_dbc.py'
assert all(nd.get('choice') is not None for nd in nodes.values()), 'nodes.tsv has no choice slots: rerun dump_nodes_dbc.py'
old_nodes = read_nodes('nodes-20261001.tsv')  # 10/01: only its spell IDs are used
spells = {}
for line in open('spells.tsv', encoding='utf-8', errors='replace'):
    sid, sname, sdesc = line.rstrip('\n').split('\t')
    spells[int(sid)] = (sname, sdesc)


def norm(name):
    return (name or '').replace('\u2019', "'").strip().lower()


STOP = {'your', 'with', 'that', 'this', 'from', 'when', 'have', 'into', 'their', 'while', 'increases', 'increased', 'damage'}


def words(s):
    return set(w for w in re.findall(r'[a-z]{4,}', (s or '').lower()) if w not in STOP)


def similarity(a, b):
    a, b = words(a), words(b)
    return len(a & b) / max(1, len(a | b))


def spell_of(node):  # (name, description) of the node's first spell: what the game's tooltip shows
    sp = nodes[node]['spells']
    return spells.get(sp[0], ('', '')) if sp else ('', '')


def live_name(node):
    return spell_of(node)[0] or nodes[node]['name']


def is_free(node):  # costs no points
    return nodes[node]['ae'] == 0 and nodes[node]['te'] == 0


def is_auto(node):  # granted by the game at a level (Sun Worship); free talents without one are picked (spec roots)
    return is_free(node) and nodes[node]['grant'] >= 1


def hangs_ok(node, have):
    """Can node be taken next to the talents in have? It needs one of its parents, or has none. Automatic
    talents count as there: the game grants them by level."""
    par = [x for x in nodes[node]['parents'] if x in nodes]
    return not par or any(x in have or is_auto(x) for x in par)


def resolve_build(picks, cfile):
    """Sidekick node ID -> (live node ID, how, why) for one build. Each pick only looks in its own tab (the tab
    decides AE or TE). A pick whose own node's spell still has its name keeps that node outright. For the rest, a
    node scores by how well its spell's description matches the text Sidekick quotes, plus 0.3 if its spell has
    the pick's name (0.15 for the node label or the pick's 10/01 spell), plus 0.05 for being Sidekick's own
    node. The best scores are taken first and each node is used once per build. A pick only moves to a node
    with a name match and a score of at least 0.3, or by description alone at 0.6 or more; otherwise it stays
    on its own node."""
    first = {}
    for p in picks:
        first.setdefault(p['id'], p)
    out, used = {}, set()
    for sid, p in first.items():  # unchanged talents first, so a merged or look-alike talent can't take their node
        if sid in nodes and nodes[sid]['classFile'] == cfile and norm(spell_of(sid)[0]) == norm(p['n']):
            out[sid] = (sid, 'same', 1.0)
            used.add(sid)
    scored = []
    for sid, p in first.items():
        if sid in out:
            continue
        want, why = norm(p['n']), p.get('why') or ''
        live, old = nodes.get(sid), old_nodes.get(sid, {})
        tab = (live or old).get('tab')
        old_spells = set(old.get('spells', [])) if norm(old.get('name')) == want else set()
        for i, nd in nodes.items():
            if nd['classFile'] != cfile or nd['tab'] != tab:
                continue
            sim = similarity(why, spell_of(i)[1])
            bonus = 0.3 if norm(spell_of(i)[0]) == want else 0.15 if (norm(nd['name']) == want or old_spells & set(nd['spells'])) else 0
            if i == sid:
                scored.append((sim + bonus + 0.05, sid, i, sim))
            elif bonus or sim >= 0.6:
                scored.append((sim + bonus, sid, i, sim))
    for total, sid, i, sim in sorted(scored, key=lambda x: -x[0]):
        if sid in out or i in used or (i != sid and total < 0.3):
            continue
        used.add(i)
        want = norm(first[sid]['n'])
        if i != sid:
            how = 'moved'
        elif want in (norm(spell_of(i)[0]), norm(nodes[i]['name'])):
            how = 'same'
        else:
            how = 'renamed' if sim >= 0.4 else 'replaced'
        out[sid] = (i, how, sim)
    for sid in first:
        if sid not in out:
            taken = nodes.get(sid) and sid in used
            out[sid] = (None, 'its node now holds %s, which this build takes elsewhere' % spell_of(sid)[0] if taken
                        else 'not in the live tree', 0)
    return out


def fix_unreachable_moves(resolved):
    """A pick moved onto a node that hangs from talents this build doesn't take goes back to Sidekick's own
    node (which now holds another talent), if that one can be reached. Repeats until nothing changes, since a
    pick going back frees the node another pick was moved from (Sun Cleric Blessings: Purity, then Pure Heart)."""
    while True:
        have = {r[0] for r in resolved.values() if r[0]}
        for sid, (node, how, sim) in resolved.items():
            if how == 'moved' and not hangs_ok(node, have) and sid in nodes and sid not in have \
                    and hangs_ok(sid, have - {node}):
                resolved[sid] = (sid, 'back', sim)
                break
        else:
            return


# build-fixes.tsv: (class token, spec) -> [(path, action, node, other node, note, ranks)]
FIXES = {}
for line in open('build-fixes.tsv', encoding='utf-8'):
    if line.strip() and not line.startswith('#'):
        f = (line.rstrip('\n').split('\t') + [''] * 8)[:8]
        FIXES.setdefault((f[0], f[1]), []).append((f[2], f[3], int(f[4]), int(f[5]) if f[5] else None, f[6],
                                                   int(f[7]) if f[7] else 1))


def entry(node, how, note, rank=1):  # a pick the generator adds itself
    kind = 'A' if nodes[node]['ae'] else 'T'
    return {'p': {'id': None, 'n': live_name(node), 'kind': kind, 'why': note}, 'node': node, 'rank': rank, 'how': how}


def shown(e):
    return e['p']['n'] if e['how'] == 'same' else live_name(e['node'])


def apply_fixes(key, paths, label):
    for path, action, node, other, note, ranks in FIXES.get(key, []):
        e = paths[path]
        at = [i for i, x in enumerate(e) if x['node'] == (other if action == 'add' else node)]
        assert at or (action == 'add' and other is None), \
            'build-fixes.tsv: %s %s %s %s %s: that node is not in the build' % (key + (path, action, other or node))
        if action == 'add':  # before `other`, or at the end; `ranks` ranks of it
            assert ranks <= len(nodes[node]['spells']), 'build-fixes.tsv: %s has %d rank(s)' % (node, len(nodes[node]['spells']))
            where = at[0] if at else len(e)
            e[where:where] = [entry(node, 'added', note, r) for r in range(1, ranks + 1)]
            report.append('ADDED     %s / %s: %s (node %d%s) - %s' % (label, path, live_name(node), node,
                                                                    ', %d ranks' % ranks if ranks > 1 else '', note))
        elif action == 'drop':
            report.append('DROPPED   %s / %s: %s (node %d, %d rank(s)) - %s' % (label, path, shown(e[at[0]]), node, len(at), note))
            for i in reversed(at):
                del e[i]
        elif action == 'swap':  # `other` takes the place of `node`'s first rank
            report.append('SWAPPED   %s / %s: %s (node %d) for %s (node %d) - %s' % (label, path, shown(e[at[0]]), node,
                                                                              live_name(other), other, note))
            e[at[0]] = entry(other, 'swapped', note)
            for i in reversed(at[1:]):
                del e[i]
        else:
            raise SystemExit('build-fixes.tsv: unknown action %r' % action)


def add_free_parents(paths, label):
    """A pick that hangs only from talents the build lacks gets a free one of them (no cost and no grant level,
    like Houndmaster's Whistle) right before it. Sidekick's builds list such free roots as picks too."""
    have = {x['node'] for e in paths.values() for x in e}
    for path, e in paths.items():
        i = 0
        while i < len(e):
            node = e[i]['node']
            if not is_auto(node) and not hangs_ok(node, have):
                free = [x for x in nodes[node]['parents'] if x in nodes and is_free(x) and hangs_ok(x, have)]
                if free:
                    note = 'Free. Added because %s hangs from it in the game\'s tree now.' % shown(e[i])
                    e.insert(i, entry(free[0], 'added', note))
                    have.add(free[0])
                    report.append('ADDED     %s / %s: %s (node %d) - %s' % (label, path, live_name(free[0]), free[0], note))
                    i += 1
            i += 1


def cost(node):
    return 0 if is_auto(node) else nodes[node]['ae'] + nodes[node]['te']


def order_path(paths, path, label):
    """Every pick comes after a talent it hangs from, and once its row is open (the row's gate: points spent in
    this tree). One that comes too early (Sidekick's order, or a talent the tree moved) waits until both are
    true; the build's order stays as it was otherwise. Automatic talents never wait: the game grants them by level."""
    have = {x['node'] for p, e in paths.items() if p != path for x in e}  # the other tree's picks
    out, waiting, spent = [], [], [0]

    def ready(x):
        n = x['node']
        if is_auto(n) or n in have:  # granted by level, or a later rank of a talent already in
            return True
        return hangs_ok(n, have) and spent[0] >= nodes[n]['gate']

    def place(x):
        out.append(x)
        have.add(x['node'])
        spent[0] += cost(x['node'])

    for x in paths[path]:
        early = any(w['node'] == x['node'] for w in waiting)  # a later rank of a waiting pick
        if not early and ready(x):
            place(x)
            released = True
            while released:
                released = False
                for w in waiting:
                    if ready(w):
                        why = ('its row needs %d points in this tree' % nodes[w['node']]['gate'] if w['why'] == 'row'
                               else 'it hangs from a talent placed later')
                        report.append('ORDER     %s / %s: %s%s now after %s (%s)' % (
                            label, path, shown(w), ' rank %d' % w['rank'] if w['rank'] > 1 else '', shown(out[-1]), why))
                        waiting.remove(w)
                        place(w)
                        released = True
                        break
        else:
            x['why'] = 'row' if not early and hangs_ok(x['node'], have) else 'parent'
            waiting.append(x)
    paths[path] = out + waiting  # anything still waiting is reported by check_build


def check_build(paths, label):
    problems = []
    for path, e in paths.items():
        have = {x['node'] for p, e2 in paths.items() if p != path for x in e2}
        spent = 0
        for x in e:
            n = x['node']
            if not is_auto(n) and n not in have:
                if not hangs_ok(n, have):
                    problems.append('%s / %s: %s (node %d) hangs from %s, none of them in the build before it' % (
                        label, path, shown(x), n, ', '.join('%s (%d)' % (live_name(p), p) for p in nodes[n]['parents'] if p in nodes)))
                elif spent < nodes[n]['gate']:
                    problems.append('%s / %s: %s (node %d) is in a row that needs %d points in this tree; the build has %d '
                                    'before it' % (label, path, shown(x), n, nodes[n]['gate'], spent))
            have.add(n)
            spent += cost(n)
    taken = {}  # (tab, choice slot) -> the first node the build takes there
    for e in paths.values():
        for x in e:
            n = x['node']
            if nodes[n]['choice']:
                first = taken.setdefault((nodes[n]['tab'], nodes[n]['choice']), n)
                if first != n:
                    problems.append('%s: %s (node %d) and %s (node %d) share one choice slot in the tree; the game takes '
                                    'only one of them' % (label, live_name(first), first, live_name(n), n))
    ae = sum(nodes[x['node']]['ae'] for e in paths.values() for x in e)
    te = sum(nodes[x['node']]['te'] for e in paths.values() for x in e)
    if ae > 26 or te > 25:
        problems.append('%s: needs %d ability + %d talent points, more than the 26 + 25 a level 60 has' % (label, ae, te))
    return problems, ae, te

aliases = {}
for line in open('aliases.tsv', encoding='utf-8'):
    cls, frm, to = line.rstrip('\n').split('\t')
    aliases.setdefault(cls, {})[frm] = to

# Site class name -> in-game class token (2nd return of UnitClass) and CoA class file name.
CLASSES = {
    'Barbarian': ('BARBARIAN', 'Barbarian'), 'Witch Doctor': ('WITCHDOCTOR', 'WitchDoctor'),
    'Felsworn': ('DEMONHUNTER', 'DemonHunter'), 'Witch Hunter': ('WITCHHUNTER', 'WitchHunter'),
    'Stormbringer': ('STORMBRINGER', 'Stormbringer'), 'Knight of Xoroth': ('FLESHWARDEN', 'KnightOfXoroth'),
    'Guardian': ('GUARDIAN', 'Guardian'), 'Templar': ('MONK', 'Monk'), 'Bloodmage': ('SONOFARUGAL', 'SonOfArugal'),
    'Ranger': ('RANGER', 'Ranger'), 'Chronomancer': ('CHRONOMANCER', 'Chronomancer'),
    'Necromancer': ('NECROMANCER', 'Necromancer'), 'Pyromancer': ('PYROMANCER', 'Pyromancer'),
    'Cultist': ('CULTIST', 'Cultist'), 'Starcaller': ('STARCALLER', 'Starcaller'), 'Sun Cleric': ('SUNCLERIC', 'SunCleric'),
    'Tinker': ('TINKER', 'Tinker'), 'Venomancer': ('PROPHET', 'Venomancer'), 'Reaper': ('REAPER', 'Reaper'),
    'Primalist': ('WILDWALKER', 'Primalist'), 'Runemaster': ('SPIRITMAGE', 'Runemaster'),
}
missing = set(LB) - set(CLASSES)
assert not missing, 'unmapped site classes: %s' % missing


def lua_str(s):
    s = (s or '').replace('\\', '\\\\').replace('"', '\\"').replace('\r', '').replace('\n', ' ')
    return '"' + s + '"'


def pick_lua(p, node, rank, how):
    nd = nodes[node]
    p = dict(p)
    if how != 'same':  # show the talent's name in the game, not Sidekick's old one
        name = live_name(node)
        if how == 'replaced':
            p['why'] = 'Sidekick\'s pick "%s" is no longer in the game; this node now holds %s.' % (p['n'], name)
        elif how == 'back':
            p['why'] = ('Sidekick\'s pick "%s" now hangs from a talent this build doesn\'t take; its old spot '
                        'holds %s.' % (p['n'], name))
        p['n'] = name
    # Cost and automatic grant come from the talent on this node now, not from Sidekick's pick: where two
    # talents swapped places, a paid talent and an automatic one can swap too (Cultist Deep Secrets).
    p['ae'], p['te'] = nd['ae'], nd['te']
    p['auto'] = is_auto(node)
    p['rl'] = nd['grant'] if p['auto'] else None
    parts = ['n=%s' % lua_str(p['n']), 'node=%d' % node, 'kind="%s"' % (p.get('kind') or 'T'),
             'spells={%s}' % ','.join(str(s) for s in nd['spells'])]
    if rank > 1: parts.append('rank=%d' % rank)
    for k in ('lvl', 'rl', 'ae', 'te'):
        if p.get(k): parts.append('%s=%d' % (k, p[k]))
    if p.get('auto'): parts.append('auto=true')
    if p.get('why'): parts.append('why=%s' % lua_str(p['why'][:240]))
    return '{' + ', '.join(parts) + '}'


lines = [
    '-- Generated by tools\\zygor-coa\\talentdata\\build_ztacoa_data.py on %s. Do not edit by hand.' % time.strftime('%Y-%m-%d'),
    '-- Leveling builds: Ascension Sidekick (https://ascensionsidekick.com), the CoA community build site.',
    '-- Node -> spell IDs: the CoA client\'s DBFilesClient\\CharacterAdvancement.dbc (the server uses the same file).',
    '-- Sidekick\'s July picks are matched to the talents in the game now; every change is listed in resolve-report.txt.',
    '-- Each pick: n = name, node = tree node ID, kind = A (ability) / T (talent), spells = one spell per rank,',
    '-- rank = which rank this pick asks for, lvl = suggested level, rl = auto-granted at level, ae/te = cost.',
    'ZygorTalentAdvisorCOA_Data = {',
    '\tsource = "Ascension Sidekick (ascensionsidekick.com)",',
    '\tgenerated = "%s",' % time.strftime('%Y-%m-%d'),
    '\tclasses = {',
]
picks = 0
report = []
problems = []
done_fixes = set()
for site_name, (token, cfile) in sorted(CLASSES.items(), key=lambda kv: kv[1][0]):
    specs = LB.get(site_name)
    if not specs: continue
    lines.append('\t\t["%s"] = { name = %s, classFile = "%s",' % (token, lua_str(site_name), cfile))
    al = aliases.get(cfile, {})
    lines.append('\t\t\taliases = {%s},' % ', '.join('[%s]=%s' % (lua_str(k), lua_str(v)) for k, v in sorted(al.items())))
    lines.append('\t\t\tspecs = {')
    for spec, b in sorted(specs.items()):
        lines.append('\t\t\t\t[%s] = { role = %s, keystone = %s,' % (lua_str(spec), lua_str(b.get('role')), lua_str((b.get('keystone') or '')[:200])))
        resolved = resolve_build(b.get('classPath', []) + b.get('specPath', []), cfile)
        fix_unreachable_moves(resolved)
        paths = {}
        for path in ('classPath', 'specPath'):
            seen, e = {}, []
            for p in b.get(path, []):
                seen[p['id']] = seen.get(p['id'], 0) + 1
                rank = seen[p['id']]
                node, how, sim = resolved[p['id']]
                where = '%s / %s / %s: %s (Sidekick node %d)' % (site_name, spec, path, p['n'], p['id'])
                if node is None:
                    report.append('LEFT OUT  %s rank %d - %s' % (where, rank, how))
                    continue
                if rank > len(nodes[node]['spells']):
                    report.append('LEFT OUT  %s rank %d - the live talent has %d rank(s)' % (where, rank, len(nodes[node]['spells'])))
                    continue
                if how != 'same' and rank == 1:
                    report.append('%-9s %s -> node %d %s (%s)' % (how.upper(), where, node, live_name(node),
                                  'its moved spot hangs from talents this build doesn\'t take' if how == 'back'
                                  else 'description match %.2f' % sim))
                e.append({'p': p, 'node': node, 'rank': rank, 'how': how})
            paths[path] = e
        label = '%s / %s' % (site_name, spec)
        apply_fixes((token, spec), paths, label)
        done_fixes.add((token, spec))
        add_free_parents(paths, label)
        for path in paths:
            order_path(paths, path, label)
        found, ae, te = check_build(paths, label)
        problems += found
        if ae < 26 or te < 25:
            report.append('SPARE     %s: %d ability + %d talent point(s) left at level 60' % (label, 26 - ae, 25 - te))
        for path in ('classPath', 'specPath'):
            lines.append('\t\t\t\t\t%s = {' % path)
            for x in paths[path]:
                lines.append('\t\t\t\t\t\t%s,' % pick_lua(x['p'], x['node'], x['rank'], x['how']))
                picks += 1
            lines.append('\t\t\t\t\t},')
        lines.append('\t\t\t\t},')
    lines.append('\t\t\t},')
    lines.append('\t\t},')
lines += ['\t},', '}']
problems += ['build-fixes.tsv: no build %s %s' % k for k in set(FIXES) - done_fixes]
open('resolve-report.txt', 'w', encoding='utf-8').write('\n'.join(report + ['PROBLEM   ' + x for x in problems]) + '\n')
if problems:
    print('\n'.join(problems))
    sys.exit('%d problem(s): Data.lua NOT written. Fix them in build-fixes.tsv (see resolve-report.txt).' % len(problems))
open(OUT, 'w', encoding='utf-8', newline='\r\n').write('\n'.join(lines) + '\n')
print('wrote', OUT, '| classes', len(CLASSES), '| picks', picks,
      ' '.join('| %s %d' % (k.lower(), sum(r.startswith(k) for r in report))
               for k in ('MOVED', 'RENAMED', 'REPLACED', 'BACK', 'LEFT OUT', 'ADDED', 'DROPPED', 'SWAPPED', 'ORDER', 'SPARE')),
      '(see resolve-report.txt)')
