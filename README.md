# RespecTracker (WoW: Forever)

A lightweight World of Warcraft: Forever addon (`Interface: 16001`) that tracks your **Class Talent** (Dual Spec shared cost) and **Legacy Tree** respec dates, costs, and rolling **7-day cost decay timers** directly inside both talent panels.

## Features

- **Embedded Decay Timers:** Displays a compact decay countdown directly next to the Search bar on both:
  - **Class Talents** (`PlayerSpellsFrame.TalentsFrame`) — shared cost & timer across Dual Spec.
  - **Legacy Tree** (`LegacySystemFrame.TreePage`) — separate cost & timer, only visible on the Talent Tree tab.
- **Detailed Hover Tooltip:** Hover either timer to view:
  - Last respec date & time (including active spec for Class Talents)
  - Last paid cost & estimated next respec cost
  - Exact countdown & date of the next cost reduction, plus time to full decay
- **Automatic Trainer Tracking:** Detects Class Talent and Legacy Tree resets at the class trainer via gossip & confirmation hooks, syncing observed costs automatically.
- **Manual Entry:** Click either timer bar (or use `/respec`) to log a previous respec date and optional gold cost.

## Installation

1. Copy the `RespecTracker` folder into your WoW: Forever AddOns directory:
   ```text
   World of Warcraft\_forever_\Interface\AddOns\RespecTracker\
   ```
2. Restart the game or run `/reload`.

## Usage

- **Hover** a timer bar for full respec and decay details.
- **Click** a timer bar to manually set a respec date (e.g. `2026-12-01 18:30`, `2026-12-01 25g`, `3d`, or `today`).

### Slash Commands

| Command | Description |
| --- | --- |
| `/respec` (or `/rt`) | Print current Class & Legacy respec status to chat |
| `/respec set <date> [gold]` | Manually set Class Talent respec (e.g. `/respec set 2026-12-01 18:30 25g` or `/respec set 3d`) |
| `/respec legacy set <date> [gold]` | Manually set Legacy Tree respec |
| `/respec clear` / `/respec legacy clear` | Clear stored respec data for the current character |
| `/respec decay <days>` | Change the rolling decay interval (default: `7`) |
| `/respec debug` | Toggle debug logging for trainer gossip & confirmation events |

## Limitations

- The WoW API does not expose historical respec timestamps from the server. Respecs made **before** installing the addon must be entered manually once; all subsequent respecs are tracked automatically per character.
