# Product

<!-- impeccable:product-schema 1 -->

## Platform

web

(The same Flutter UI also ships as the team's iPhone app, built on CodeMagic and sideloaded. Design decisions apply to both: the website at desktop and phone widths, and the iPhone app.)

## Users

- **Our team at events** (the owner's 5–6 person VEX V5 team): at a competition, on phones and a laptop in the pits or the stands, between matches. Job: when is our next match, where do we rank right now, what is likely to happen, and Tournament Mode left open on a second screen.
- **Scouting and alliance picks**: the same team (and any team) before and during alliance selection, comparing other teams' ratings, form, skills, forecasts and history to decide who to pick or who will pick them.
- **Any VEX team**: public visitors looking up a team, an event, the season's rankings and skills leaderboards.

## Product Purpose

VEX Vortex is a VEX V5 Robotics Competition statistics app: every team, event, match, ranking, skills run and award of the current and recent seasons, plus its own match predictions, forecasts and ratings. Success is that a competitor gets the answer to "what's happening and what will happen" faster and more clearly than from RobotEvents or other VEX apps.

## Positioning

It computes its own predictions instead of displaying someone else's: a server-side TrueSkill + neural-net model prices every match of every current-season event before it is played (frozen pre-match odds are scored publicly, ~66% of winners called this season), and each event gets a forecast — projected standings with rank odds, projected alliances, exact title odds — even before a schedule exists. Live events refresh about every minute.

## Operating Context

- Used live at competitions (noisy gyms, phones, intermittent connectivity) and at home for scouting.
- Data comes from the team's own server (a mirror of the VEX/RobotEvents API plus prediction tables); the apps never call the VEX API directly.
- VEX vocabulary the UI must use correctly: qualification matches (Q), eliminations, alliances (red/blue), WP/AP/SP, skills (driver/auton), Signature events, divisions, awards, TrueSkill.
- Scope is VEX V5 Robotics Competition only (no VEX IQ, VEX U).

## Capabilities and Constraints

- Home (next competition, season events, live events, season leaders, prediction scorecard), Search (teams, events, SKUs), Leaderboards (skills, TrueSkill), Settings, team pages (events, skills, awards, outlook), event pages (matches, rankings, teams, skills, awards, forecast), Tournament Mode, sign-in and saved teams/events.
- iPhone-only features: notifications, Live Activities / Dynamic Island, Siri. The web shows them as "iPhone only".
- Built in Flutter (web + iOS from one codebase); fonts and assets must be bundled (no external font hosts).
- Red and blue are VEX alliance colours and must keep that meaning.

## Brand Commitments

- Name: VEX Vortex.
- The moving wave (running-water) background stays — the one visual element the owner made binding for the redesign. Everything else (colours, logo, type, components, navigation) is open.

## Evidence on Hand

Real live data (teams, events, matches, rankings, skills, predictions, scorecard) from the MacServer. No testimonials, user counts or press — never invent them.

## Product Principles

1. The answer first: what is happening and what will happen, before raw tables.
2. Live is a first-class state: an event in progress should look and behave differently from a finished one.
3. Honest numbers: predictions carry their uncertainty and their track record.
4. Fast at the event: one hand, a glance, poor signal.
