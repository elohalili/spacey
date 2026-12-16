#!/usr/bin/env python3
"""Generates the README artwork in docs/ (animated SVGs).

The galaxy geometry and the palette mirror Sources/Spacey/Galaxy.swift, so the
README matches the app icon, the menu bar glyph and the restore HUD.
Run: python3 scripts/readme-assets.py
"""
import math
import os

OUT = os.path.join(os.path.dirname(__file__), "..", "docs")

# Cosmos palette (Galaxy.swift)
DEEP, VIOLET, LAVENDER, CYAN, MINT = "#070A1F", "#B48CFF", "#D9CCFF", "#7FD3FF", "#7CFFC4"

# Galaxy geometry, glyph space: -1...1, y up.
R = 0.64
STARS = [(0.04, 0.90, 0.13), (-0.80, 0.50, 0.085), (-0.66, -0.68, 0.075), (0.70, -0.74, 0.11)]


def rng(seed):
    """Same LCG as the app's starfield, so the sky is deterministic."""
    while True:
        seed = (seed * 6364136223846793005 + 1442695040888963407) & 0xFFFFFFFFFFFFFFFF
        yield (seed >> 33) / float(1 << 31)


def arms_path(cx, cy, half):
    """Spiral arms + core as SVG path data, centred at (cx, cy), glyph space scaled by `half`."""
    def pt(x, y):
        return f"{cx + x * half:.2f},{cy - y * half:.2f}"   # flip y for SVG

    d = []
    c = 0.16 * R
    d.append(f"M{pt(-c, 0)}A{c * half:.2f},{c * half:.2f} 0 1,0 {pt(c, 0)}"
             f"A{c * half:.2f},{c * half:.2f} 0 1,0 {pt(-c, 0)}Z")
    sweep, r0, r1, wmax, knee, steps = 2.45, 0.44 * R, R, 0.235 * R, 0.20, 64
    for i in range(3):
        phi = i * 2 * math.pi / 3 + 0.35
        outer, inner = [], []
        for k in range(steps + 1):
            s = k / steps
            th = phi + s * sweep
            rr = r0 + (r1 - r0) * s ** 1.15
            if s < knee:
                e = (knee - s) / knee
                hw = wmax * math.sqrt(max(0.0, 1 - e * e))
            else:
                hw = wmax * math.cos((s - knee) / (1 - knee) * math.pi / 2) ** 1.1
            outer.append(pt((rr + hw) * math.cos(th), (rr + hw) * math.sin(th)))
            inner.append(pt((rr - hw) * math.cos(th), (rr - hw) * math.sin(th)))
        d.append("M" + "L".join(outer + inner[::-1]) + "Z")
    return "".join(d)


def sparkle_path(cx, cy, half, x, y, r):
    c = r * 0.14
    def pt(px, py):
        return f"{cx + (x + px) * half:.2f},{cy - (y + py) * half:.2f}"
    pts = [(0, r), (r, 0), (0, -r), (-r, 0)]
    ctl = [(c, c), (c, -c), (-c, -c), (-c, c)]
    d = "M" + pt(*pts[0])
    for i in range(4):
        d += f"Q{pt(*ctl[i])} {pt(*pts[(i + 1) % 4])}"
    return d + "Z"


def starfield(w, h, n, seed, max_r=1.6):
    rnd = rng(seed)
    out = []
    for i in range(n):
        x, y = next(rnd) * w, next(rnd) * h
        r = 0.4 + next(rnd) * max_r
        o = 0.25 + next(rnd) * 0.6
        dur = 2.5 + next(rnd) * 4
        delay = next(rnd) * 5
        cls = ' class="tw"' if i % 3 == 0 else ""
        style = f' style="animation-duration:{dur:.1f}s;animation-delay:-{delay:.1f}s"' if cls else ""
        out.append(f'<circle{cls}{style} cx="{x:.1f}" cy="{y:.1f}" r="{r:.2f}" fill="#fff" opacity="{o:.2f}"/>')
    return "\n    ".join(out)


FONT = "-apple-system, BlinkMacSystemFont, 'SF Pro Display', 'Segoe UI', Helvetica, Arial, sans-serif"

COMMON_STYLE = """
    .tw { animation: twinkle 4s ease-in-out infinite; }
    @keyframes twinkle { 0%,100% { opacity: .15 } 50% { opacity: .95 } }
    @media (prefers-reduced-motion: reduce) { * { animation: none !important; } }"""


def hero():
    W, H, rad = 1280, 420, 28
    gx, gy, half = 250, 210, 150
    arms = arms_path(gx, gy, half)
    sparkles = "\n      ".join(
        f'<path class="sp" style="animation-delay:-{i * 0.7:.1f}s;transform-origin:{gx + x * half:.1f}px {gy - y * half:.1f}px" '
        f'd="{sparkle_path(gx, gy, half, x, y, r)}"/>'
        for i, (x, y, r) in enumerate(STARS))
    return f"""<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}" role="img" aria-label="Spacey: Because Apple Wouldn't!">
  <title>Spacey: Because Apple Wouldn't!</title>
  <style>{COMMON_STYLE}
    .spin {{ animation: spin 40s linear infinite; transform-origin: {gx}px {gy}px; }}
    @keyframes spin {{ to {{ transform: rotate(360deg) }} }}
    .sp {{ fill: #fff; filter: url(#starGlow); animation: pulse 3.2s ease-in-out infinite; }}
    @keyframes pulse {{ 0%,100% {{ transform: scale(1); opacity: 1 }} 50% {{ transform: scale(.7); opacity: .65 }} }}
    .shimmer {{ animation: slide 3.5s ease-in-out infinite; }}
    @keyframes slide {{ from {{ transform: translateX(-420px) }} to {{ transform: translateX(560px) }} }}
    .title {{ font: 800 112px {FONT}; letter-spacing: -3px; }}
    .tag {{ font: 700 38px {FONT}; letter-spacing: -0.5px; }}
    .sub {{ font: 500 20px {FONT}; letter-spacing: 0.4px; }}
  </style>
  <defs>
    <clipPath id="card"><rect width="{W}" height="{H}" rx="{rad}"/></clipPath>
    <linearGradient id="bg" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0" stop-color="#33227A"/><stop offset=".55" stop-color="#141238"/><stop offset="1" stop-color="{DEEP}"/>
    </linearGradient>
    <radialGradient id="neb1"><stop offset="0" stop-color="#9B5CFF" stop-opacity=".6"/><stop offset="1" stop-color="#9B5CFF" stop-opacity="0"/></radialGradient>
    <radialGradient id="neb2"><stop offset="0" stop-color="#3CB8FF" stop-opacity=".32"/><stop offset="1" stop-color="#3CB8FF" stop-opacity="0"/></radialGradient>
    <radialGradient id="neb3"><stop offset="0" stop-color="#8E5BFF" stop-opacity=".35"/><stop offset="1" stop-color="#8E5BFF" stop-opacity="0"/></radialGradient>
    <linearGradient id="armFill" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0" stop-color="#fff"/><stop offset=".5" stop-color="{LAVENDER}"/><stop offset="1" stop-color="{CYAN}"/>
    </linearGradient>
    <linearGradient id="text" x1="0" y1="0" x2="1" y2="0">
      <stop offset="0" stop-color="#fff"/><stop offset=".55" stop-color="{LAVENDER}"/><stop offset="1" stop-color="{CYAN}"/>
    </linearGradient>
    <linearGradient id="tagFill" x1="0" y1="0" x2="1" y2="0">
      <stop offset="0" stop-color="{VIOLET}"/><stop offset="1" stop-color="{CYAN}"/>
    </linearGradient>
    <linearGradient id="rim" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0" stop-color="{VIOLET}" stop-opacity=".75"/><stop offset=".5" stop-color="{CYAN}" stop-opacity=".35"/><stop offset="1" stop-color="#fff" stop-opacity=".08"/>
    </linearGradient>
    <linearGradient id="shine" x1="0" y1="0" x2="1" y2="0">
      <stop offset="0" stop-color="{VIOLET}" stop-opacity="0"/><stop offset=".45" stop-color="{VIOLET}"/><stop offset=".55" stop-color="{CYAN}"/><stop offset="1" stop-color="{CYAN}" stop-opacity="0"/>
    </linearGradient>
    <filter id="glow" x="-50%" y="-50%" width="200%" height="200%">
      <feGaussianBlur in="SourceAlpha" stdDeviation="14" result="b"/><feFlood flood-color="{VIOLET}" flood-opacity=".9"/>
      <feComposite operator="in" in2="b"/>
      <feMerge><feMergeNode/><feMergeNode in="SourceGraphic"/></feMerge>
    </filter>
    <filter id="starGlow" x="-100%" y="-100%" width="300%" height="300%">
      <feGaussianBlur stdDeviation="5" result="b"/><feMerge><feMergeNode in="b"/><feMergeNode in="SourceGraphic"/></feMerge>
    </filter>
  </defs>
  <g clip-path="url(#card)">
    <rect width="{W}" height="{H}" fill="url(#bg)"/>
    <circle cx="{gx - 10}" cy="{gy - 20}" r="330" fill="url(#neb1)"/>
    <circle cx="{W - 220}" cy="{H + 40}" r="420" fill="url(#neb2)"/>
    <circle cx="{W - 80}" cy="-40" r="260" fill="url(#neb3)"/>
    {starfield(W, H, 160, 0x5EACE)}
    <g class="spin" filter="url(#glow)"><path d="{arms}" fill="url(#armFill)"/></g>
    <g>
      {sparkles}
    </g>
    <text x="470" y="200" class="title" fill="url(#text)">Spacey</text>
    <text x="476" y="272" class="tag" fill="url(#tagFill)">Because Apple Wouldn't!</text>
    <text x="478" y="316" class="sub" fill="#fff" fill-opacity=".68">Windows back on the right display, Space and spot. SIP stays on.</text>
    <rect x="478" y="344" width="560" height="4" rx="2" fill="#fff" fill-opacity=".10"/>
    <svg x="478" y="344" width="560" height="4"><rect class="shimmer" width="420" height="4" rx="2" fill="url(#shine)"/></svg>
  </g>
  <rect x="1" y="1" width="{W - 2}" height="{H - 2}" rx="{rad - 1}" fill="none" stroke="url(#rim)" stroke-width="2"/>
</svg>
"""


def divider():
    W, H = 1280, 28
    return f"""<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}" aria-hidden="true">
  <style>{COMMON_STYLE}
    .shimmer {{ animation: slide 4s ease-in-out infinite; }}
    @keyframes slide {{ from {{ transform: translateX(-500px) }} to {{ transform: translateX({W}px) }} }}
  </style>
  <defs>
    <linearGradient id="track" x1="0" y1="0" x2="1" y2="0">
      <stop offset="0" stop-color="{VIOLET}" stop-opacity="0"/><stop offset=".5" stop-color="{VIOLET}" stop-opacity=".35"/><stop offset="1" stop-color="{CYAN}" stop-opacity="0"/>
    </linearGradient>
    <linearGradient id="shine" x1="0" y1="0" x2="1" y2="0">
      <stop offset="0" stop-color="{VIOLET}" stop-opacity="0"/><stop offset=".45" stop-color="{VIOLET}"/><stop offset=".55" stop-color="{CYAN}"/><stop offset="1" stop-color="{CYAN}" stop-opacity="0"/>
    </linearGradient>
  </defs>
  <rect y="{H / 2 - 1}" width="{W}" height="2" fill="url(#track)"/>
  <rect class="shimmer" y="{H / 2 - 1.5}" width="500" height="3" rx="1.5" fill="url(#shine)"/>
  <path d="{sparkle_path(W / 2, H / 2, 60, 0, 0, 0.2)}" fill="{VIOLET}"/>
</svg>
"""


def footer():
    W, H = 1280, 160
    gx, gy, half = W / 2, 70, 44
    return f"""<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}" role="img" aria-label="Made with spite and AI">
  <style>{COMMON_STYLE}
    .spin {{ animation: spin 30s linear infinite; transform-origin: {gx}px {gy}px; }}
    @keyframes spin {{ to {{ transform: rotate(360deg) }} }}
    .t {{ font: 600 17px {FONT}; letter-spacing: 3px; }}
  </style>
  <defs>
    <linearGradient id="bg" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0" stop-color="#141238"/><stop offset=".5" stop-color="{DEEP}"/><stop offset="1" stop-color="#2B1D63"/>
    </linearGradient>
    <linearGradient id="armFill" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0" stop-color="#fff"/><stop offset=".5" stop-color="{LAVENDER}"/><stop offset="1" stop-color="{CYAN}"/>
    </linearGradient>
    <radialGradient id="neb"><stop offset="0" stop-color="#9B5CFF" stop-opacity=".5"/><stop offset="1" stop-color="#9B5CFF" stop-opacity="0"/></radialGradient>
  </defs>
  <clipPath id="c"><rect width="{W}" height="{H}" rx="24"/></clipPath>
  <g clip-path="url(#c)">
  <rect width="{W}" height="{H}" fill="url(#bg)"/>
  <ellipse cx="{gx}" cy="{gy}" rx="300" ry="140" fill="url(#neb)"/>
  {starfield(W, H, 70, 0xC0FFEE, 1.2)}
  </g>
  <g class="spin"><path d="{arms_path(gx, gy, half)}" fill="url(#armFill)"/></g>
  <text x="{gx}" y="{H - 18}" text-anchor="middle" class="t" fill="{LAVENDER}" fill-opacity=".8">MADE WITH SPITE · BUILT BY AI · BLAME ACCORDINGLY</text>
</svg>
"""


if __name__ == "__main__":
    os.makedirs(OUT, exist_ok=True)
    for name, svg in [("hero.svg", hero()), ("divider.svg", divider()), ("footer.svg", footer())]:
        with open(os.path.join(OUT, name), "w") as f:
            f.write(svg)
        print("wrote docs/" + name)
