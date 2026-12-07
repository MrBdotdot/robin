# Design system

Round Robin's look is the source of the shared design system used by ScoreCaller and the LED court board:
https://claude.ai/artifact/GYZCmBTBkkCKWuTkqSrzuF

Tokens live in `src/index.css` (HSL triplets) and `tailwind.config.js`. When you change one, update the artifact's `tokens.json` and ScoreCaller's `Design/Theme.swift` (repo MrBdotdot/led-scoreboard) too.

- Lime (`accent` / `live`) means "happening now". Violet (`primary`) is the brand and the one main action per screen.
- `side-a` / `side-b` color a team's name and score everywhere scores show, so the web, the phone and the board agree.
- `alert` red is only for a missed voice call; `success` green only for small connected / applied marks next to words.
