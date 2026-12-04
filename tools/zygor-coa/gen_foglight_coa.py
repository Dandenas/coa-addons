"""Generates ZygorGuidesViewerRM\\FoglightCoAData.lua: the world map pieces Zygor's Foglight (reveal the whole
map) has no data for on CoA. That's new CoA maps such as Pale Reach, and pieces CoA added to or changed in
existing zones. Read-only on the client: the map tables come from the client's own WorldMapArea.dbc /
WorldMapOverlay.dbc (the highest patch that has them), and only pieces whose textures exist in the client
are written. Re-run after client updates, then re-run make_kit.py.

    python gen_foglight_coa.py "D:\\COA Client" > report.txt
"""
import os, re, struct, sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from mpq import MPQ  # noqa: E402  (tools\zygor-coa\mpq.py)

SEP = chr(92)
TILE = 256


def archives(data):
    """Client archives, lowest priority first: base, locale, locale patches, then Data\\patch-*.MPQ by name
    (the CoA patches override the stock locale tables; the highest patch name wins)."""
    base, locale, patches = [], [], []
    for root, _, files in os.walk(data):
        for n in files:
            if not n.lower().endswith('.mpq'):
                continue
            p = os.path.join(root, n)
            if os.path.dirname(p) == data and n.lower().startswith('patch'):
                patches.append(p)
            elif os.path.dirname(p) == data:
                base.append(p)
            else:
                locale.append(p)
    key = lambda p: os.path.basename(p).lower()
    out = []
    for p in sorted(base, key=key) + sorted(locale, key=key) + sorted(patches, key=key):
        try:
            out.append((os.path.relpath(p, data), MPQ(p)))
        except Exception as e:  # unreadable archive: say so, carry on
            print('skipped %s: %s' % (os.path.relpath(p, data), e), file=sys.stderr)
    return out


def newest(arcs, member):
    found = None
    for name, a in arcs:
        if a.find(member) is not None:
            found = (name, a)
    if not found:
        raise SystemExit('no archive has ' + member)
    return found[0], found[1].read(member)


def dbc(raw):
    magic, nrec, nfield, size, _ = struct.unpack('<4s4I', raw[:20])
    assert magic == b'WDBC', magic
    rows = [struct.unpack('<%dI' % nfield, raw[20 + i * size:20 + (i + 1) * size]) for i in range(nrec)]
    strings = raw[20 + nrec * size:]
    return rows, lambda o: strings[o:strings.index(b'\0', o)].decode('utf-8', 'replace')


def foglight_data(path):
    """Foglight.data as {map: {TEXTURE: (w, h, x, y)}} plus each texture key as Foglight spells it, read from the
    Lua source (a few keys are mixed case, e.g. AltarOfMamToth; a change must keep that spelling or the piece is drawn twice)."""
    src = open(path, encoding='utf-8', errors='replace').read()
    body = src[src.index('Foglight.data = {'):]
    data, spelled, cur = {}, {}, None
    for line in body.splitlines()[1:]:
        mz = re.match(r"^\t\['([^']+)'\]=\{", line)
        me = re.match(r"^\t\t\['([^']+)'\]=\{(\d+),(\d+),(\d+),(\d+)\}", line)
        if mz:
            cur = mz.group(1)
            data[cur] = {}
            spelled[cur] = {}
        elif me and cur:
            data[cur][me.group(1).upper()] = tuple(int(x) for x in me.groups()[1:])
            spelled[cur][me.group(1).upper()] = me.group(1)
        elif line.startswith('}'):
            break
    return data, spelled


def main():
    client = sys.argv[1]
    data_dir = os.path.join(client, 'Data')
    zygor = os.path.join(client, 'Interface', 'AddOns', 'ZygorGuidesViewerRM')
    out_path = sys.argv[2] if len(sys.argv) > 2 else os.path.join(zygor, 'FoglightCoAData.lua')
    foglight = sys.argv[3] if len(sys.argv) > 3 else os.path.join(zygor, 'Foglight.lua')

    arcs = archives(data_dir)
    wma_src, wma_raw = newest(arcs, 'DBFilesClient' + SEP + 'WorldMapArea.dbc')
    wmo_src, wmo_raw = newest(arcs, 'DBFilesClient' + SEP + 'WorldMapOverlay.dbc')
    at_src, at_raw = newest(arcs, 'DBFilesClient' + SEP + 'AreaTable.dbc')
    print('WorldMapArea.dbc from %s, WorldMapOverlay.dbc from %s, AreaTable.dbc from %s' % (wma_src, wmo_src, at_src))

    rows, s = dbc(at_raw)
    area_name = {r[0]: s(r[11]) for r in rows}
    rows, s = dbc(wma_raw)
    maps = {r[0]: (s(r[3]), area_name.get(r[2], '')) for r in rows}
    rows, s = dbc(wmo_raw)
    client_pieces = {}  # map file -> {TEXTURE: (w, h, x, y, texture as written)}
    for r in rows:
        tex = s(r[8])
        if not tex or r[1] not in maps:
            continue
        mapfile = maps[r[1]][0]
        piece = (r[9], r[10], r[11], r[12], tex)
        have = client_pieces.setdefault(mapfile, {}).get(tex.upper())
        if have and have[:4] != piece[:4]:
            print('warning: %s %s listed twice with different sizes, kept the first' % (mapfile, tex))
            continue
        client_pieces[mapfile][tex.upper()] = piece

    zyg, spelled = foglight_data(foglight)
    zyg_key = {k.lower(): k for k in zyg}
    out, skipped = {}, []
    for mapfile in sorted(client_pieces, key=str.lower):
        key = zyg_key.get(mapfile.lower(), mapfile)
        known = zyg.get(key, {})
        for up, (w, h, x, y, tex) in sorted(client_pieces[mapfile].items()):
            if known.get(up) == (w, h, x, y):
                continue
            tiles = ((w + TILE - 1) // TILE) * ((h + TILE - 1) // TILE)
            paths = ['Interface' + SEP + 'WorldMap' + SEP + mapfile + SEP + tex + str(i) + '.blp' for i in range(1, tiles + 1)]
            if not all(any(a.find(p) is not None for _, a in arcs) for p in paths):
                skipped.append('%s %s' % (mapfile, tex))
                continue
            name = spelled.get(key, {}).get(up, up)
            out.setdefault(key, {})[name] = (w, h, x, y, up in known)

    names = {}
    for mid, (mapfile, area) in maps.items():
        if area and mapfile.lower() in {k.lower() for k in out}:
            names.setdefault(mapfile.lower(), area)

    lines = [
        '-- coa-zygor: world map pieces for Foglight (reveal the whole map) that its own data lacks on CoA: new CoA maps',
        '-- (Pale Reach etc.) and pieces CoA added to or changed in existing zones. Foglight shows only the pieces in',
        '-- Foglight.data, so these maps stayed fogged, and the new areas in extended zones never showed, not even explored.',
        '-- GENERATED by tools\\zygor-coa\\gen_foglight_coa.py from the client\'s %s (%s); re-run after client updates.' % ('WorldMapOverlay.dbc', wmo_src),
        '-- Pieces without textures in the client are left out.',
        'local Foglight = ZygorGuidesViewer and ZygorGuidesViewer.Foglight',
        'if not (Foglight and Foglight.data) then return end',
        '',
        'local add = {',
    ]
    total = 0
    for key in sorted(out, key=str.lower):
        pieces = out[key]
        new_map = key not in zyg
        changed = sum(1 for v in pieces.values() if v[4])
        parts = ['new map, %d pieces' % len(pieces)] if new_map else \
            (['%d added by CoA' % (len(pieces) - changed)] if len(pieces) > changed else []) + \
            (['%d resized by CoA' % changed] if changed else [])
        note = (names.get(key.lower()) or key) + ' (' + ', '.join(parts) + ')'
        lines.append("\t['%s']={ -- %s" % (key, note))
        for up in sorted(pieces):
            w, h, x, y = pieces[up][:4]
            lines.append("\t\t['%s']={%d,%d,%d,%d}," % (up, w, h, x, y))
            total += 1
        lines.append('\t},')
    lines += [
        '}',
        '',
        'for map,pieces in pairs(add) do',
        '\tlocal t = Foglight.data[map]',
        '\tif not t then t = {} Foglight.data[map] = t end',
        '\tfor tex,v in pairs(pieces) do t[tex] = v end',
        'end',
        '',
    ]
    with open(out_path, 'w', encoding='utf-8', newline='\n') as f:
        f.write('\n'.join(lines))
    print('wrote %s: %d pieces on %d maps' % (out_path, total, len(out)))
    for key in sorted(out, key=str.lower):
        print('  %-14s %-24s %d' % (key, names.get(key.lower(), ''), len(out[key])))
    print('left out (no textures in the client): %d' % len(skipped))
    for x in skipped:
        print('  ' + x)


if __name__ == '__main__':
    main()
