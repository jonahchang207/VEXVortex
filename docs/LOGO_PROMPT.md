# VEX Vortex — logo ("the eddy")

The logo is **generated from code**, not from an image-generation prompt:
`tool/make_logo.py` draws the SVG master and every PNG from one set of numbers, so
the iOS icons, the in-app tile and the web/PWA icons can never drift apart.

```
python tool/make_logo.py            # rewrite every asset (needs Pillow + numpy)
python tool/make_logo.py --preview  # contact sheet only → %TEMP%\vex_logo_preview.png
```

## The idea

The app's "Riverbed" design language in one mark: three tapering river currents curl
into an eddy; its eye is a droplet whose tail trails into the lead current; a thin
crest glint rides the glacial current (the same glint the app's water background
draws); the field carries two faint drifting bands like the background ribbons. No
text, no letters — it reads at 29 px.

Palette is the app's own (`lib/ui/theme/colors.dart`):

| Role | Light icon | Dark icon | Tinted icon |
|---|---|---|---|
| Field (radial) | `#2B7D70` → `#0F3A34` (deep river teal) | `#13231E` → `#060A09` (night river) | `#101010` → `#000000` |
| Lead current | `#FAFCF6` foam | `#E9F1EB` foam | `#FFFFFF` |
| Second current + glint | `#8FD3C0` + white | `#7BC7B4` glacial + white | `#B4B4B4` + white |
| Deep current | `#3F9786` | `#2F8576` | `#6E6E6E` |

## Where each file goes

| File | Use |
|---|---|
| `assets/branding/logo.svg` | Vector master (pebble-clipped) |
| `assets/branding/logo_eddy.png` | In-app tile on Home (`_LogoTile`) — the **pebble** silhouette (big corners top-left + bottom-right, like `VortexShapes.pebble`) on transparency |
| `ios/Runner/Assets.xcassets/AppIcon.appiconset/AppIcon.png`, `-Dark.png`, `-Tinted.png` | iOS 1024×1024, **RGB, no alpha**, full-bleed square (the OS applies its own mask). Tinted is pure grey (R=G=B) because iOS tints luminance |
| `web/icons/eddy/Icon-192.png`, `Icon-512.png`, `splash-logo.png`, `web/favicon-eddy.png` | Web "any" icons — pebble on transparency |
| `web/icons/eddy/Icon-maskable-192.png`, `-512.png` | PWA maskable — full-bleed, mark scaled to the central 72% safe zone |

## Tuning

Everything visual is a named constant at the top of `make_logo.py` (palettes) or a
keyword argument of `ribbon()` (`turns`, `w_max`, `r_out`, `r_eye`). After editing,
run `--preview` and look at the small sizes first — if the eddy stops reading at
29 px, the currents are too fat or too many.

The previous logo (dark hexagonal glass shards, from the pre-"Riverbed" theme) was
replaced on 2026-10-17; it no longer matched the palette or the shape language.
