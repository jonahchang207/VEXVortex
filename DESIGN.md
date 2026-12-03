---
name: VEX Vortex
description: The VEX V5 competition read as a departure board, set over moving water.
colors:
  flap-black: "#0E0F11"
  steel-frame: "#1B1D21"
  steel-frame-raised: "#23262B"
  frame-rule: "#2F3238"
  letter-white: "#F4F2EC"
  steel-light: "#A3A8B2"
  amber-lamp: "#F0A92B"
  pale-steel: "#E4E6E9"
  enamel-panel: "#F7F7F5"
  enamel-raised: "#FFFFFF"
  panel-rule: "#C6CAD0"
  ink-black: "#15171A"
  steel-mid: "#4B515B"
  burnt-amber: "#8A5600"
  flap: "#0B0B0D"
  flap-hinge: "#2A2D33"
  alliance-red: "#C9443B"
  alliance-blue: "#3E78D6"
  signal-green: "#3E9B5F"
  stale-amber: "#D48A1B"
  water-night: "#5B5E63"
  water-day: "#7D838C"
typography:
  display:
    fontFamily: "Barlow Condensed"
    fontSize: "36px"
    fontWeight: 700
    lineHeight: 1.15
    letterSpacing: "1.0px"
    fontFeature: "tnum"
  headline:
    fontFamily: "Barlow Condensed"
    fontSize: "24px"
    fontWeight: 700
    lineHeight: 1.15
    letterSpacing: "0.6px"
    fontFeature: "tnum"
  title:
    fontFamily: "Barlow Condensed"
    fontSize: "18px"
    fontWeight: 600
    lineHeight: 1.15
    letterSpacing: "0.3px"
    fontFeature: "tnum"
  body:
    fontFamily: "Barlow"
    fontSize: "14px"
    fontWeight: 400
    lineHeight: 1.4
  label:
    fontFamily: "Barlow Condensed"
    fontSize: "13px"
    fontWeight: 600
    lineHeight: 1.15
    letterSpacing: "1.0px"
    fontFeature: "tnum"
  caption:
    fontFamily: "Barlow Condensed"
    fontSize: "15px"
    fontWeight: 600
    lineHeight: 1.15
    letterSpacing: "1.8px"
  flap:
    fontFamily: "Barlow Condensed"
    fontSize: "20px"
    fontWeight: 700
    lineHeight: 1
rounded:
  cell: "3px"
  plate: "4px"
  panel: "6px"
spacing:
  xs: "4px"
  sm: "8px"
  md: "12px"
  lg: "16px"
  xl: "24px"
  section: "28px"
components:
  panel:
    backgroundColor: "{colors.steel-frame}"
    rounded: "{rounded.panel}"
    padding: "16px"
  panel-raised:
    backgroundColor: "{colors.steel-frame-raised}"
    rounded: "{rounded.panel}"
    padding: "16px 18px 18px"
  board-row:
    backgroundColor: "{colors.steel-frame}"
    textColor: "{colors.letter-white}"
    typography: "{typography.title}"
    padding: "10px 12px"
  flap-cell:
    backgroundColor: "{colors.flap}"
    textColor: "{colors.letter-white}"
    typography: "{typography.flap}"
    rounded: "{rounded.cell}"
  flap-cell-lit:
    backgroundColor: "{colors.flap}"
    textColor: "{colors.amber-lamp}"
    rounded: "{rounded.cell}"
  button-plate:
    backgroundColor: "{colors.steel-frame}"
    textColor: "{colors.letter-white}"
    typography: "{typography.label}"
    rounded: "{rounded.plate}"
    padding: "14px 22px"
  button-lamp:
    backgroundColor: "{colors.amber-lamp}"
    textColor: "{colors.ink-black}"
    typography: "{typography.label}"
    rounded: "{rounded.plate}"
    padding: "14px 22px"
  input:
    backgroundColor: "{colors.steel-frame}"
    textColor: "{colors.letter-white}"
    typography: "{typography.body}"
    rounded: "{rounded.plate}"
  search-field:
    backgroundColor: "{colors.steel-frame}"
    textColor: "{colors.letter-white}"
    rounded: "{rounded.panel}"
    height: "38px"
    width: "260px"
  level-tag:
    textColor: "{colors.steel-light}"
    typography: "{typography.label}"
    rounded: "{rounded.cell}"
    padding: "3px 7px"
  icon-plate:
    backgroundColor: "{colors.steel-frame-raised}"
    textColor: "{colors.steel-light}"
    rounded: "{rounded.plate}"
    size: "34px"
  top-tab:
    textColor: "{colors.steel-light}"
    typography: "{typography.caption}"
    height: "56px"
    padding: "0 14px"
  top-tab-selected:
    textColor: "{colors.amber-lamp}"
  phone-tab-bar:
    backgroundColor: "{colors.flap}"
    textColor: "{colors.steel-light}"
    height: "64px"
---

# Design System: VEX Vortex

## Overview

**Creative North Star: "The Departure Board"**

VEX Vortex reads the competition the way a concourse board reads a station: every match, event and team is a row, ranked by time or by rank, legible at a glance across a loud gym. Values that are the board's "destinations" (match codes, ranks, countdowns, the wordmark) sit on black split-flap cells that flip in a left-to-right cascade when they change. Everything else is set in tall condensed capitals on matte steel panels, with hairline rules between rows.

The board hangs over moving water. The running-water backdrop is the one element the owner made binding: four translucent current ribbons drifting on a 36-second loop with scroll parallax, recoloured as steel-grey water. The water lives only in the backdrop; every panel above it is solid and opaque.

The system is dense, flat and quiet. Colour carries meaning, not decoration: amber is a lamp that is either lit (on field, live, selected) or not there at all; red and blue are always the VEX alliances; green appears only on the connection dot. It refuses the category default of stacked rounded cards on a soft gradient.

**Key Characteristics:**
- Lists are boards: one grouped steel panel per list, rows separated by inset hairlines, never a stack of cards.
- Split-flap cells for codes, ranks and countdowns; black in both appearances.
- Barlow Condensed capitals with tabular figures for every heading, label and number; Barlow for running text.
- Small, square-shouldered radii (6 / 4 / 3). No glass, no glow, no panel gradients.
- Amber means on field / live / selected and nothing else.
- The board is dark, always. The app ships dark-only: there is no appearance setting and nothing follows the OS scheme. The daylight palette (pale steel, black ink, black flaps) stays defined in `colors.dart` and under test for the contrast pairs, but it is not reachable from the UI.

## Colors

A steel-and-black board palette with one lamp colour and two alliance colours; every pair is recomputed by `test/contrast_test.dart` in both appearances.

### Primary
- **Amber Lamp** (amber-lamp, the shipping appearance): the only accent. Lights the selected top tab and its 2px underline, the selected phone tab, the ON FIELD status word, the Lamp dot, your own team's rank on its flaps, focus rings, the selected season chip outline, and the filled lamp button. Anything filled with it takes ink-black text.
- **Burnt Amber** (burnt-amber, light appearance): the lamp's edge in daylight, because raw amber cannot be text on a light panel. Takes white text when filled.

### Secondary
- **Alliance Red** (alliance-red) and **Alliance Blue** (alliance-blue): the VEX alliances, and only the alliances. They appear as 3px vertical rules in front of each alliance in a match row, and as text (via the text-grade `onTint` derivative) on winning scores and on the model's odds split. Alliance red doubles as the alert/offline colour and is the only hue an icon plate keeps.

### Tertiary
- **Signal Green** (signal-green): appears only on the connection dot (connected). Takes ink-black text if ever filled.
- **Stale Amber** (stale-amber): fill grade for the "cached data" banner and the cached connection state; a status colour, not the lamp.

### Neutral
- **Flap Black** (flap-black): the dark board background behind the water.
- **Steel Frame** (steel-frame): every dark panel and grouped list; **Steel Frame Raised** (steel-frame-raised) is the half-step lighter surface for the lead panel, a highlighted (your team's) row, icon plates and the switch track.
- **Frame Rule** (frame-rule): dark hairlines, panel edges, the top bar's bottom border.
- **Letter White** (letter-white) and **Steel Light** (steel-light): primary and secondary dark ink. Section captions, column headers, level tags, field names and statuses read in steel light.
- **Pale Steel** (pale-steel), **Enamel Panel** (enamel-panel), **Enamel Raised** (enamel-raised), **Panel Rule** (panel-rule), **Ink Black** (ink-black), **Steel Mid** (steel-mid): the same roles in the light appearance.
- **Flap** (flap) with **Flap Hinge** (flap-hinge): the split-flap cell and its 1px centre split. Same in both appearances; tooltips use the flap surface too.
- **Night Water** (water-night) and **Day Water** (water-day): the colour of the current ribbons, painted at 4.5–8% opacity over the background.

### Named Rules
**The Lamp Rule.** Amber means on field, live or selected. Event levels (Signature, Worlds), panel heads, icon badges and section captions are steel. If a thing is not happening now and is not the current selection, it is not amber.

**The Alliance Rule.** Red and blue are the VEX alliances. Never use them for categories, charts of unrelated data, or decoration; never put alliance blue on a link.

**The Text-Grade Rule.** Semantic hues are fill grade. As text on a wash of themselves they go through `VortexColors.onTint` (lightened 28% toward white in dark, darkened 50% toward black in light). A new colour pair ships only when `test/contrast_test.dart` covers it.

## Typography

**Display Font:** Barlow Condensed (bundled, weights 500/600/700)
**Body Font:** Barlow (bundled, weights 400/500/600/700)

**Character:** The condensed face is the board's voice: tall capitals, tracked labels, tabular figures so ranks and scores line up in columns. Barlow is its plain-spoken sibling for sentences, venues and dates.

### Hierarchy
- **Display** (700, 36–56px, 1.15, tracked 1.0–1.5px): rarely used; the greeting headline sits one step down.
- **Headline** (700, 24–34px, 1.15, tracked 0.6–1.0px): screen titles, app bar titles (24px), the lead event name in capitals.
- **Title** (600–700, 16–22px, 1.15, tracked 0.3–0.4px): row titles (event names, alliances at 18px), final scores at 22px.
- **Body** (Barlow 400, 12.5/14/16px, 1.4): dates, venues, explanatory sentences, empty and error states.
- **Label** (600, 12–15px, tracked 1.0–1.2px, uppercase in use): statuses (FINAL, IN 33 DAYS, NO RESULT), column headers (1.6px), level tags, buttons (1.4px).
- **Caption** (600, 15px, tracked 1.8px, uppercase, steel ink): section headers and panel heads; desktop top tabs use the same style.
- **Flap** (700, 14–26px, line height 1): characters inside split-flap cells only; the cell is 0.86 × size wide and 1.36 × size tall with a 0.12 × size gap.

### Named Rules
**The Board Voice Rule.** Every number, code, label and heading is Barlow Condensed with tabular figures. Barlow appears only for running text.

**The Caption Rule.** A section header is a tracked uppercase condensed caption in steel ink (labelLarge, 1.8px tracking), 28px above and 10px below. It titles the panel beneath it; it is never a decorative line above another heading.

## Layout

One widget tree, three layouts. Compact (under 700px) is the phone: single column, a standard bottom tab bar. Medium (700–1099px) and expanded (1100px and up) add the desktop top bar (56px: flap wordmark, four text tabs, live search field at 1000px and wider, connection dot) and centre the content under a cap: 860px medium; expanded is fluid, 90% of the window clamped between 1280 and 1760px. Desktop type scales 1.0 to 1.12 between 1440 and 2200px windows.

Expanded home is a board plus a side column: the main board on the left, a narrow column of panels (Live now, Season leaders, Model record) on the right. Master–detail panes use a 420px master column. Event and team pages put a sidebar (glance panel and a vertical section menu) beside the section when the pane is 980px or wider.

Rows switch to their columnar variant above 640px (rankings, skills, team lists) and 560px (match rows: code 132 · red 240 · blue 240 · field · status 210, with a matching column header row). Below that, a match row stacks into two lines: code, field and status, then each alliance with its score.

Spacing rhythm is 4 / 8 / 12 / 16 / 24, with 28px above section captions. Rows pad 10px vertical by 12px horizontal; panels pad 16px; the lead panel pads 16/18. Two-column grids use 12px gutters and equal-height rows. Pages end with `scrollEndPadding` (safe-area bottom + 24px) so the last row clears the floating navigation.

## Elevation & Depth

Flat by construction. Depth comes from tone, not shadow: background, then a steel panel one step lighter, then a raised panel half a step lighter again, with a 1px frame rule around every panel. In the dark appearance panels carry no shadow at all. In the light appearance a panel carries one faint settling shadow so enamel separates from pale steel. The only true elevation is an overlay that floats over content (the search results panel).

The backdrop is the only layer with motion and the only place a gradient lives: a near-imperceptible vertical depth wash (lighter at the top, a few percent deeper at the bottom) under the four current ribbons, each with a 1px crest line.

### Shadow Vocabulary
- **Enamel settle** (`box-shadow: 0 1px 6px rgba(0,0,0,0.08)`): light-appearance panels only.
- **Overlay lift** (`box-shadow: 0 12px 28px rgba(0,0,0,0.45)` dark / `rgba(0,0,0,0.16)` light): the floating search results panel.

### Named Rules
**The Water Below Rule.** The water lives in the backdrop, never in the panels. Panels are opaque; no blur, no translucency, no sheen, no glow.

**The No-Bounce Rule.** Boards don't bounce. Hover lights a panel's frame toward amber (120ms ease-out); press is an opacity dip (to 0.78 on panels, 0.7 on rows); nothing scales or springs.

## Shapes

Square-shouldered and small. Three radii only: 6px for panels, grouped lists, the search field and the bottom sheet's top edge; 4px for plates (buttons, inputs, icon plates, row hover highlights); 3px for chips, level tags, tooltips, checkboxes and flap cells (2px on flaps smaller than 14px). Every panel has a 1px hairline frame (0.5px on grouped light panels). Row dividers inside a grouped panel are 0.5px hairlines inset 16px from each side. Alliance rules are 3px wide, 16–18px tall bars. The only circles are the Lamp dot, the connection dot, and the soft icon well in empty and error states.

## Components

### Buttons
Square-shouldered plates with tracked condensed capitals.
- **Shape:** plate radius (4px).
- **Plate (default):** outlined steel; frame-rule border, primary ink, labelLarge tracked 1.4px. Used for actions like Set team number and Enter Tournament Mode.
- **Lamp (filled):** amber-lamp fill with ink-black text (burnt amber with white in light), 14px × 22px padding. Defined in the theme; see Do's and Don'ts for where it belongs.
- **Text:** plate radius, labelLarge tracked 1.2px, no fill.
- **Hover / Focus:** keyboard focus draws a 2px amber ring outside the shape; no ripple (splash disabled app-wide).

### Chips
- **Level tag:** a 3px-radius outline plate in frame-rule, steel-light label text, 3px × 7px padding. Levels are never hue-coded.
- **Status chip:** a 15% wash of a semantic colour with `onTint` text at 700 weight; an untinted chip is a 30% wash of steel ink.
- **Selected season chip / in-page tab:** amber outline or a faint amber wash with amber label; unselected are steel plates.

### Cards / Containers
- **Corner Style:** panel radius (6px).
- **Background:** steel-frame (enamel-panel in light); emphasized panels use the raised step.
- **Shadow Strategy:** none in dark; enamel settle in light (see Elevation & Depth).
- **Border:** 1px frame rule; hover blends it 65% toward amber; keyboard focus makes it a 2px amber ring.
- **Internal Padding:** 16px.

### Board (grouped list)
The defining container. Every list renders as one panel: the first row carries the top corners, the last the bottom corners, and rows between share side edges with a 0.5px hairline divider inset 16px. A row inside a board has no surface of its own; hover and focus draw an inset 4px-radius highlight (8% amber wash; focus adds a 1.5px amber border). Your own team's row keeps a 6% amber wash.

### Match row
Code on flaps (minimum 3 cells, padded right), red and blue alliances each behind a 3px rule (winner in full ink at 700, loser dimmed to steel), field in steel caps, and a status column: FINAL with the score (winning number in alliance colour), or the clock with an ODDS split in red/blue at label size. A match on the field lights the Lamp and the word ON FIELD in amber at title weight. Your team is underlined in amber. Tapping opens a bottom sheet listing the four teams by alliance.

### Event departure row
A date block (day on flaps over the month in caps), the event name and a venue line, and a right-hand status column: TODAY with the Lamp, IN n DAYS with the number on flaps, TOMORROW, or PAST, above a steel level tag. Past events dim to steel ink and steel flap ink. As the lead panel it becomes the raised panel: name in headline capitals and the countdown on 26px flaps.

### Inputs / Fields
- **Style:** filled with the panel colour, 1px frame-rule border, plate radius, dense.
- **Focus:** border becomes 1.5px amber; cursor and selection are amber.
- **Live search (desktop):** 38px high, 6px radius, 260px wide growing to 340px on focus, with a `/` key hint plate; results drop into an overlay panel.

### Navigation
- **Desktop top bar:** 56px, flap-black (enamel in light) with a bottom frame rule; flap wordmark VEX VORTEX at 18px; tabs HOME · SEARCH · RANKS · SETTINGS as tracked condensed captions in steel, primary ink on hover, the open tab amber with a 2px amber underline.
- **Phone tab bar:** standard four-destination bar, 64px, flap black in dark (enamel in light), a top frame rule, no pill indicator; the selected icon and label light amber, the rest steel.

### Split-flap cell (signature)
Black flap (flap) with a 1px frame-rule edge and a 1px hinge line across the middle, letter-white characters (amber for a lit value such as your own rank). When a value changes, each changed character folds to the hinge and the new one falls open (220ms ease-in), each cell starting 45ms after the one to its left. Reduce Motion swaps instantly. Blank flaps pad a column so ranks right-align and codes left-align.

### Lamp
An 8–10px amber dot beside a status word: the visual for "on field / live / in session". Never decorative.

## Do's and Don'ts

### Do:
- **Do** render every list as one grouped board panel with inset hairline dividers.
- **Do** put match codes, ranks and countdowns on split-flap cells, and keep flaps black in both appearances.
- **Do** reserve amber for on field, live and selected; keep levels, panel heads, icon plates and captions steel.
- **Do** mark alliances with 3px red and blue rules, and use red/blue for nothing else.
- **Do** use only the 6 / 4 / 3 radii.
- **Do** set every number in Barlow Condensed with tabular figures.
- **Do** add every new colour pair to `test/contrast_test.dart` before shipping it.
- **Do** keep the moving water in the backdrop on every screen, and honour Reduce Motion (currents freeze, flaps swap instantly).

### Don't:
- **Don't** stack separate rounded cards for a list.
- **Don't** add glass, blur, translucent panels, glow or gradients to panels and components; the backdrop's depth wash is the only gradient.
- **Don't** hue-code event levels (Signature and Worlds are steel plates).
- **Don't** use green anywhere but the connection dot.
- **Don't** add new filled amber buttons for actions that are not live or selected; the steel plate is the default action.
- **Don't** set running text in flaps or in condensed capitals; sentences are Barlow.
- **Don't** introduce colour literals outside `lib/ui/theme/colors.dart`.
