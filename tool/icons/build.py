"""Dựng assets/fonts/WhaleIcons.ttf và lib/widgets/ic.dart từ icons.json.

Chạy: python tool/icons/build.py   (cần fonttools, numpy, opencv-python)

Icon dạng mảng (Phosphor) lấy thẳng đường viền. Icon dạng nét được vẽ ở độ
phân giải cao rồi dò viền, nên các nét chồng nhau thành một mảng liền.
"""
import json, math, re, xml.etree.ElementTree as ET
from pathlib import Path
import cv2, numpy as np
from fontTools.fontBuilder import FontBuilder
from fontTools.misc.transform import Transform
from fontTools.pens.cu2quPen import Cu2QuPen
from fontTools.pens.recordingPen import RecordingPen
from fontTools.pens.transformPen import TransformPen
from fontTools.pens.ttGlyphPen import TTGlyphPen
from fontTools.svgLib.path import parse_path

HERE = Path(__file__).parent
ROOT = HERE.parent.parent
UPM, PX = 1024, 128  # PX: số điểm ảnh cho một đơn vị của khung 24


def transform(s):
    t = Transform()
    for name, args in re.findall(r'(\w+)\(([^)]*)\)', s or ''):
        a = [float(x) for x in re.split(r'[\s,]+', args.strip())]
        if name == 'matrix': t = t.transform(a)
        elif name == 'translate': t = t.translate(*a)
        elif name == 'scale': t = t.scale(*a)
        elif name == 'rotate':
            if len(a) == 3: t = t.translate(a[1], a[2]).rotate(math.radians(a[0])).translate(-a[1], -a[2])
            else: t = t.rotate(math.radians(a[0]))
        else: raise ValueError(name)
    return t


def outline(el):
    g = lambda k, d=0: float(el.get(k, d))
    if el.tag == 'path': return el.get('d')
    if el.tag in ('circle', 'ellipse'):
        x, y, a, b = g('cx'), g('cy'), g('r') or g('rx'), g('r') or g('ry')
        return f'M{x-a} {y}A{a} {b} 0 1 0 {x+a} {y}A{a} {b} 0 1 0 {x-a} {y}Z'
    if el.tag == 'rect':
        x, y, w, h, r = g('x'), g('y'), g('width'), g('height'), g('rx')
        a = f'A{r} {r} 0 0 1 ' if r else 'L'
        return f'M{x+r} {y}H{x+w-r}{a}{x+w} {y+r}V{y+h-r}{a}{x+w-r} {y+h}H{x+r}{a}{x} {y+h-r}V{y+r}{a}{x+r} {y}Z'
    raise ValueError(el.tag)


def shapes(el, t=Transform(), fill='currentColor', stroke='none', w=1.0):
    t = t.transform(transform(el.get('transform')))
    fill, stroke, w = el.get('fill', fill), el.get('stroke', stroke), float(el.get('stroke-width', w))
    if el.tag in ('g', 'svg'):
        for c in el: yield from shapes(c, t, fill, stroke, w)
    else: yield outline(el), t, fill != 'none', stroke != 'none', w


def flatten(d, t, n=40):
    rec = RecordingPen(); parse_path(d, TransformPen(rec, t))
    out, cur = [], []
    for op, a in rec.value:
        if op == 'moveTo': cur = [a[0]]
        elif op == 'lineTo': cur.append(a[0])
        elif op in ('curveTo', 'qCurveTo'):
            p = np.array([cur[-1], *a], float); u = np.linspace(0, 1, n + 1)[1:, None]
            assert len(p) == (4 if op == 'curveTo' else 3)
            q = ((1-u)**3*p[0] + 3*u*(1-u)**2*p[1] + 3*u*u*(1-u)*p[2] + u**3*p[3]) if len(p) == 4 else ((1-u)**2*p[0] + 2*u*(1-u)*p[1] + u*u*p[2])
            cur += [tuple(x) for x in q]
        elif op == 'closePath': out.append((np.array(cur + [cur[0]], float), True)); cur = []
        elif op == 'endPath': out.append((np.array(cur, float), False)); cur = []
    return out


def trace(items, view):
    k = PX * 24 / view
    im = np.zeros((PX * 24, PX * 24), np.uint8)
    for d, t, fill, stroke, w in items:
        for p, _ in flatten(d, t):
            q = np.round(p * k * 16).astype(np.int32).reshape(-1, 1, 2)
            if fill: cv2.fillPoly(im, [q], 255, shift=4)
            if stroke: cv2.polylines(im, [q], False, 255, round(w * k), shift=4)
    cs, tree = cv2.findContours(im, cv2.RETR_CCOMP, cv2.CHAIN_APPROX_NONE)
    pen = TTGlyphPen(None)
    for c, h in zip(cs, tree[0]):
        c = c[:, 0].astype(float)
        if len(c) < 40: continue
        r = 9  # làm mượt bậc thang của điểm ảnh
        s = np.stack([np.convolve(np.r_[c[-r:, i], c[:, i], c[:r, i]], np.ones(2*r+1)/(2*r+1), 'valid') for i in (0, 1)], 1)
        a = cv2.approxPolyDP(s.astype(np.float32).reshape(-1, 1, 2), .55, True)[:, 0]
        pts = [(round(float(x + .5) / (PX*24) * UPM), round(UPM - float(y + .5) / (PX*24) * UPM)) for x, y in a]
        area = sum(x0*y1 - x1*y0 for (x0, y0), (x1, y1) in zip(pts, pts[1:] + pts[:1]))
        if (area > 0) == (h[3] < 0): pts.reverse()  # viền ngoài theo chiều kim đồng hồ, lỗ ngược lại
        pen.moveTo(pts[0]); [pen.lineTo(p) for p in pts[1:]]; pen.closePath()
    return pen.glyph()


def direct(items, view):
    k = UPM / view; pen = TTGlyphPen(None); cu = Cu2QuPen(pen, .6)
    for d, t, *_ in items: parse_path(d, TransformPen(cu, Transform(k, 0, 0, -k, 0, UPM).transform(t)))
    return pen.glyph()


icons = json.loads((HERE / 'icons.json').read_text('utf8'))
names, glyphs, cmap = ['.notdef'], {'.notdef': TTGlyphPen(None).glyph()}, {}
for i, (n, v) in enumerate(icons.items()):
    items = list(shapes(ET.fromstring(f'<g>{v["s"]}</g>')))
    g = n.replace('-', '_'); names.append(g); cmap[0xE000 + i] = g
    glyphs[g] = trace(items, v['v']) if any(x[3] for x in items) else direct(items, v['v'])
fb = FontBuilder(UPM, isTTF=True)
fb.setupGlyphOrder(names); fb.setupCharacterMap(cmap); fb.setupGlyf(glyphs)
fb.setupHorizontalMetrics({n: (UPM, getattr(glyphs[n], 'xMin', 0) or 0) for n in names})
fb.setupHorizontalHeader(ascent=UPM, descent=0)
fb.setupNameTable({'familyName': 'WhaleIcons', 'styleName': 'Regular'})
fb.setupOS2(sTypoAscender=UPM, sTypoDescender=0, sTypoLineGap=0, usWinAscent=UPM, usWinDescent=0); fb.setupPost()
fb.save(ROOT / 'assets/fonts/WhaleIcons.ttf')

camel = lambda n: re.sub(r'-(\w)', lambda m: m[1].upper(), n)
L = ["import 'package:flutter/widgets.dart';", '', '/// Icon của app. Tệp này do tool/icons/build.py sinh ra, đừng sửa tay.', 'abstract final class Ic {']
L += [f"  static const {camel(n)} = IconData(0x{0xE000+i:x}, fontFamily: 'WhaleIcons');" for i, n in enumerate(icons)]
L += ['', '  /// Icon theo mã bộ phận của Nắn dáng.', '  static const parts = <String, IconData>{']
L += [f"    '{n[5:]}': {camel(n)}," for n in icons if n.startswith('part-')] + ['  };', '}', '']
(ROOT / 'lib/widgets/ic.dart').write_text('\n'.join(L), 'utf8', newline='\n')
print(len(icons), 'icon', (ROOT / 'assets/fonts/WhaleIcons.ttf').stat().st_size, 'byte')
