"""VEX Vortex logo generator — "the eddy".

One geometry, many outputs: the SVG master and every PNG (iOS app icon in
light/dark/tinted, the in-app logo tile, web/PWA icons) are drawn from the same
numbers, so they cannot drift apart.

    python tool/make_logo.py            # writes assets/branding, ios/…/AppIcon.appiconset, web/icons
    python tool/make_logo.py --preview  # writes only a contact sheet to the temp dir

The mark is the app's design language in miniature ("Riverbed", see CLAUDE.md
session 20): three tapering river currents curl into an eddy whose eye is a
droplet; a crest glint runs along the lead current, and the field carries the
same faint drifting bands as the app's water background. Colours are the app's
palette (colors.dart): deep river teal / glacial teal / foam / night river.
No text — it has to read at 60 px.

Requires Pillow + numpy.
"""
from __future__ import annotations

import math
import os
import sys
import tempfile
from dataclasses import dataclass

import numpy as np
from PIL import Image, ImageDraw

ROOT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'))


# ───────────────────────────── palettes ─────────────────────────────────────
def hexc(h: str) -> tuple[int, int, int]:
    h = h.lstrip('#')
    return int(h[0:2], 16), int(h[2:4], 16), int(h[4:6], 16)


@dataclass(frozen=True)
class Palette:
    bg_center: str
    bg_edge: str
    ribbons: tuple[str, str, str]   # lead, second, deep
    glint: str
    droplet: str
    band: str                       # drifting-band tint (drawn at low alpha)
    band_alpha: float


# Departure Board palette (DESIGN.md): flap-black field, letter-white lead
# current, amber-lamp second, steel deep current. (Was river teal before the
# session-25 redesign; the files were renamed eddy -> board so no browser can
# keep the old green copy.)
LIGHT = Palette('#23262B', '#0E0F11', ('#F4F2EC', '#F0A92B', '#5B5E63'),
                '#FFFFFF', '#F0A92B', '#A3A8B2', 0.07)
DARK = Palette('#1B1D21', '#0B0B0D', ('#F4F2EC', '#F0A92B', '#4B515B'),
               '#FFFFFF', '#F0A92B', '#A3A8B2', 0.06)
# iOS tints the luminance of this, so it is pure grey on black.
TINTED = Palette('#101010', '#000000', ('#FFFFFF', '#B4B4B4', '#6E6E6E'),
                 '#FFFFFF', '#FFFFFF', '#FFFFFF', 0.05)


# ───────────────────────────── geometry (unit square) ───────────────────────
CX = CY = 0.5


def smoothstep(a: float, b: float, x: np.ndarray) -> np.ndarray:
    t = np.clip((x - a) / (b - a), 0, 1)
    return t * t * (3 - 2 * t)


def ribbon(phase: float, *, r_out=0.415, r_eye=0.085, turns=1.30, w_max=0.082,
           n=260, offset=0.0):
    """A tapering current spiralling inward. Returns (centerline, polygon)."""
    t = np.linspace(0, 1, n)
    theta = phase + turns * 2 * math.pi * (t ** 0.9)
    r = r_eye + (r_out - r_eye) * (1 - t) ** 1.12
    # A whisper of wobble so it reads as moving water, not a drafted spiral.
    r = r * (1 + 0.012 * np.sin(11 * math.pi * t + phase))
    x = CX + r * np.cos(theta)
    y = CY + r * np.sin(theta)
    env = smoothstep(0.0, 0.13, t) * (1 - t) ** 0.62
    w = w_max * env
    dx, dy = np.gradient(x), np.gradient(y)
    norm = np.hypot(dx, dy) + 1e-12
    nx, ny = -dy / norm, dx / norm
    cx_, cy_ = x + nx * offset * w, y + ny * offset * w
    left = np.stack([cx_ + nx * w / 2, cy_ + ny * w / 2], 1)
    right = np.stack([cx_ - nx * w / 2, cy_ - ny * w / 2], 1)
    poly = np.concatenate([left, right[::-1]], 0)
    return np.stack([x, y], 1), poly, (nx, ny, w, t)


def glint_polygon(phase: float):
    """Thin highlight riding the outer edge of the lead current."""
    _, _, (nx, ny, w, t) = ribbon(phase)
    centre, _, _ = ribbon(phase)
    keep = (t > 0.16) & (t < 0.78)
    off = 0.30 * w                       # toward the outer edge
    px = centre[:, 0] + nx * off
    py = centre[:, 1] + ny * off
    gw = 0.0075 * np.sin(np.pi * np.clip((t - 0.16) / 0.62, 0, 1)) ** 0.8
    left = np.stack([px + nx * gw / 2, py + ny * gw / 2], 1)[keep]
    right = np.stack([px - nx * gw / 2, py - ny * gw / 2], 1)[keep]
    return np.concatenate([left, right[::-1]], 0)


def droplet_polygon(angle: float, r=0.040, tail=0.050, n=72):
    """Teardrop whose point trails along the spiral (the eye of the eddy)."""
    pts = []
    for i in range(n):
        a = 2 * math.pi * i / n
        # circle, with the 'tail' side pulled out into a point
        k = max(0.0, math.cos(a)) ** 3
        rr = r + tail * k
        pts.append((rr * math.cos(a), rr * math.sin(a)))
    ca, sa = math.cos(angle), math.sin(angle)
    return np.array([[CX + x * ca - y * sa, CY + x * sa + y * ca] for x, y in pts])


def band_polygon(y0: float, tilt: float, thick: float, amp: float, phase: float, n=120):
    """A wide, soft, sine-edged current drifting across the field (cf. the
    app's DotMeshBackground ribbons)."""
    xs = np.linspace(-0.2, 1.2, n)
    top = y0 + tilt * (xs - 0.5) + amp * np.sin(2 * math.pi * 1.1 * xs + phase)
    bot = top + thick + 0.35 * amp * np.sin(2 * math.pi * 1.1 * xs + phase + 1.2)
    return np.concatenate([np.stack([xs, top], 1), np.stack([xs, bot], 1)[::-1]], 0)


PHASES = (-1.18, -1.18 + 2 * math.pi / 3, -1.18 + 4 * math.pi / 3)


@dataclass
class Shapes:
    bands: list
    ribbons: list      # [(poly, colour index)], drawn deep → lead
    glint: np.ndarray
    droplet: np.ndarray


def build_shapes(scale: float = 1.0) -> Shapes:
    def tf(p):
        return CX + (p - CX) * scale

    ribs = [ribbon(PHASES[i])[1] for i in (2, 1, 0)]
    end = ribbon(PHASES[0])[0][-1]            # where the lead current reaches the eye
    eye_angle = math.atan2(end[1] - CY, end[0] - CX)
    return Shapes(
        bands=[band_polygon(0.26, 0.10, 0.20, 0.035, 0.4),
               band_polygon(0.62, -0.08, 0.17, 0.03, 2.3)],
        ribbons=[(tf(ribs[0]), 2), (tf(ribs[1]), 1), (tf(ribs[2]), 0)],
        glint=tf(glint_polygon(PHASES[1])),
        droplet=tf(droplet_polygon(eye_angle)),
    )


# ───────────────────────────── field shapes ─────────────────────────────────
def pebble_polygon(size: float, r_big: float, r_small: float, steps=40):
    """The app's pebble: big corners top-left + bottom-right, small elsewhere
    (VortexShapes.pebble 34/14/14/34, scaled)."""
    s = size
    pts = []

    def arc(cx, cy, r, a0, a1):
        for i in range(steps + 1):
            a = math.radians(a0 + (a1 - a0) * i / steps)
            pts.append((cx + r * math.cos(a), cy + r * math.sin(a)))

    arc(r_big, r_big, r_big, 180, 270)                    # TL
    arc(s - r_small, r_small, r_small, 270, 360)          # TR
    arc(s - r_big, s - r_big, r_big, 0, 90)               # BR
    arc(r_small, s - r_small, r_small, 90, 180)           # BL
    return pts


# ───────────────────────────── PNG rendering ────────────────────────────────
def radial_field(size: int, centre: str, edge: str) -> Image.Image:
    yy, xx = np.mgrid[0:size, 0:size].astype(np.float32) / (size - 1)
    d = np.clip(np.hypot(xx - 0.46, yy - 0.44) / 0.78, 0, 1)[..., None]
    c0 = np.array(hexc(centre), np.float32)
    c1 = np.array(hexc(edge), np.float32)
    rgb = c0 * (1 - d ** 1.15) + c1 * d ** 1.15
    return Image.fromarray(rgb.astype(np.uint8), 'RGB')


def render(pal: Palette, size: int, *, shape: str = 'full', scale: float = 1.0,
           ss: int = 4) -> Image.Image:
    """shape: 'full' = full-bleed square (iOS icon / maskable), 'pebble' = the
    app's pebble silhouette on transparency (in-app logo, web 'any' icons)."""
    S = size * ss
    sh = build_shapes(scale)
    img = radial_field(size, pal.bg_center, pal.bg_edge).resize((S, S), Image.BILINEAR).convert('RGBA')

    def P(poly):
        return [(float(x) * S, float(y) * S) for x, y in poly]

    def over(poly, rgb, alpha):
        layer = Image.new('RGBA', (S, S), (0, 0, 0, 0))
        ImageDraw.Draw(layer).polygon(P(poly), fill=(*hexc(rgb), int(255 * alpha)))
        return Image.alpha_composite(img, layer)

    for b in sh.bands:
        img = over(b, pal.band, pal.band_alpha)
    d = ImageDraw.Draw(img)
    for poly, idx in sh.ribbons:
        d.polygon(P(poly), fill=(*hexc(pal.ribbons[idx]), 255))
    img = over(sh.glint, pal.glint, 0.92)
    d = ImageDraw.Draw(img)
    d.polygon(P(sh.droplet), fill=(*hexc(pal.droplet), 255))

    img = img.resize((size, size), Image.LANCZOS)
    if shape == 'pebble':
        mask = Image.new('L', (S, S), 0)
        ImageDraw.Draw(mask).polygon(pebble_polygon(S, 0.30 * S, 0.12 * S), fill=255)
        mask = mask.resize((size, size), Image.LANCZOS)
        img.putalpha(mask)
        return img
    return img.convert('RGB')                              # no alpha: App Store rule


# ───────────────────────────── SVG master ───────────────────────────────────
def svg(pal: Palette = LIGHT, shape: str = 'pebble') -> str:
    sh = build_shapes(1.0)

    def path(poly):
        pts = ' L'.join(f'{x * 1024:.1f},{y * 1024:.1f}' for x, y in poly)
        return f'M{pts} Z'

    clip = ''
    if shape == 'pebble':
        pts = ' L'.join(f'{x:.1f},{y:.1f}' for x, y in pebble_polygon(1024, 307, 123))
        clip = f'<clipPath id="tile"><path d="M{pts} Z"/></clipPath>'
    body = [f'<rect width="1024" height="1024" fill="url(#field)"/>']
    for b in sh.bands:
        body.append(f'<path d="{path(b)}" fill="{pal.band}" fill-opacity="{pal.band_alpha}"/>')
    for poly, idx in sh.ribbons:
        body.append(f'<path d="{path(poly)}" fill="{pal.ribbons[idx]}"/>')
    body.append(f'<path d="{path(sh.glint)}" fill="{pal.glint}" fill-opacity="0.92"/>')
    body.append(f'<path d="{path(sh.droplet)}" fill="{pal.droplet}"/>')
    group = '\n    '.join(body)
    wrap_open = '<g clip-path="url(#tile)">' if shape == 'pebble' else '<g>'
    return f'''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">
  <title>VEX Vortex</title>
  <defs>
    <radialGradient id="field" cx="0.46" cy="0.44" r="0.78">
      <stop offset="0" stop-color="{pal.bg_center}"/>
      <stop offset="1" stop-color="{pal.bg_edge}"/>
    </radialGradient>
    {clip}
  </defs>
  {wrap_open}
    {group}
  </g>
</svg>
'''


# ───────────────────────────── outputs ──────────────────────────────────────
def contact_sheet(path: str) -> None:
    tiles = [
        render(LIGHT, 512), render(DARK, 512), render(TINTED, 512),
        render(LIGHT, 512, shape='pebble'),
    ]
    sheet = Image.new('RGB', (512 * 4 + 50, 512 + 20 + 120), (236, 239, 230))
    for i, t in enumerate(tiles):
        sheet.paste(t, (10 + i * 522, 10), t if t.mode == 'RGBA' else None)
    # legibility strip: the light icon at real small sizes
    x = 10
    for s in (180, 120, 80, 60, 40, 29):
        t = render(LIGHT, s)
        sheet.paste(t, (x, 512 + 30))
        x += s + 16
    sheet.save(path)


def write_all() -> None:
    out_ios = os.path.join(ROOT, 'ios/Runner/Assets.xcassets/AppIcon.appiconset')
    out_web = os.path.join(ROOT, 'web')
    os.makedirs(os.path.join(ROOT, 'assets/branding'), exist_ok=True)
    os.makedirs(os.path.join(out_web, 'icons/board'), exist_ok=True)

    with open(os.path.join(ROOT, 'assets/branding/logo.svg'), 'w', encoding='utf-8') as f:
        f.write(svg(LIGHT, 'pebble'))

    # iOS: 1024, RGB, full-bleed, no pre-rounded corners (the OS masks it).
    render(LIGHT, 1024).save(os.path.join(out_ios, 'AppIcon.png'))
    render(DARK, 1024).save(os.path.join(out_ios, 'AppIcon-Dark.png'))
    render(TINTED, 1024).convert('L').convert('RGB').save(os.path.join(out_ios, 'AppIcon-Tinted.png'))

    # In-app logo (home tile): the pebble tile, transparent corners.
    render(LIGHT, 1024, shape='pebble').save(os.path.join(ROOT, 'assets/branding/logo_board.png'))

    # Web / PWA.
    render(LIGHT, 192, shape='pebble').save(os.path.join(out_web, 'icons/board/Icon-192.png'))
    render(LIGHT, 512, shape='pebble').save(os.path.join(out_web, 'icons/board/Icon-512.png'))
    # Maskable: full-bleed, mark inside the central ~72% safe zone.
    render(LIGHT, 192, scale=0.72).save(os.path.join(out_web, 'icons/board/Icon-maskable-192.png'))
    render(LIGHT, 512, scale=0.72).save(os.path.join(out_web, 'icons/board/Icon-maskable-512.png'))
    render(LIGHT, 160, shape='pebble').save(os.path.join(out_web, 'icons/board/splash-logo.png'))
    render(LIGHT, 64, shape='pebble').save(os.path.join(out_web, 'favicon-board.png'))
    print('wrote logo.svg, logo.png, 3 iOS icons, 5 web icons + favicon')


if __name__ == '__main__':
    if '--preview' in sys.argv:
        p = os.path.join(tempfile.gettempdir(), 'vex_logo_preview.png')
        contact_sheet(p)
        print(p)
    else:
        write_all()
