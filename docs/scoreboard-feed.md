# Scoreboard feed (Round Robin ⇄ ScoreCaller)

How the ScoreCaller iPhone app (which drives the LED scoreboard over Bluetooth)
reads a court's matches from Round Robin and posts live scores back. Added in
`migrations/migration-008-scoreboard-court-feed.sql`.

## The idea

- An organizer creates a **court link** for one court of one event. It holds a
  random 64-character token.
- The token is the only credential the phone needs. It can read that court's
  current and next match and post a live score to them. It can't read or
  change anything else. Creating a new link for the court revokes the old one.
- The board's score goes into `rr_matches.live_score`. It never touches
  `scores`, `winner_side` or `status` (apart from moving a scheduled match to
  `in_progress` on the first point).
- **The organizer always wins.** Any organizer write to a match's score,
  winner or status sets `board_locked = true`, and the board's posts to that
  match are refused from then on. `release_match_to_board(match_id)` hands it
  back.
- `game_over: true` from the board does not complete the match. The organizer
  confirms the result as today.

## Getting a token

- **QR code (primary):** the organizer calls `create_court_link(event_id, court)`
  from Round Robin and shows `courtLinkUrl(token)` (`<app origin>/court/<token>`)
  as a QR code. ScoreCaller takes the last path segment as the token.
- **Pick in the app:** an organizer signed in to ScoreCaller with their Round
  Robin magic link can call `create_court_link` themselves. Same token flow
  from there.

## Calling it from ScoreCaller

These are Supabase RPCs, so they're plain HTTPS POSTs to PostgREST with the
project's public anon key (the same one the web app ships):

```
POST {SUPABASE_URL}/rest/v1/rpc/board_get_court
apikey: {ANON_KEY}
Content-Type: application/json

{"_token": "<token>"}
```

Or with the Supabase Swift package: `client.rpc("board_get_court", params: ["_token": token])`.

### `board_get_court(_token)`

```json
{
  "ok": true,
  "court": 1,
  "event": {
    "id": "…", "name": "Tuesday night", "sport": "pickleball",
    "mode": "doubles_americano", "status": "live",
    "scoring_template": {"type": "first_to_points", "points_to": 11, "win_by": 2}
  },
  "current": {
    "id": "…", "stage": "group_rr", "round": 1, "court": 1, "status": "scheduled",
    "side_a": [{"id": "…", "full_name": "Bo Kim"}, {"id": "…", "full_name": "Ann Lee"}],
    "side_b": [{"id": "…", "full_name": "Cy Diaz"}, {"id": "…", "full_name": "Di Ono"}],
    "live_score": null,
    "board_locked": false,
    "official": null
  },
  "next": { "…same shape…" }
}
```

`current` is the court's `in_progress` match, or else its earliest scheduled
one. Matches the organizer has locked are skipped. Either can be `null`.
`official` is set when the organizer has entered a result; show that instead of
the board's number. A bad or revoked token returns
`{"ok": false, "reason": "invalid_link"}`.

### `board_post_score(...)`

| Param | Type | Notes |
|---|---|---|
| `_token` | text | Court link token |
| `_match_id` | uuid | `current.id` from `board_get_court`. Required so a queued score can't land on the next match |
| `_side_a`, `_side_b` | int 0–99 | Points for Round Robin's side A and side B. ScoreCaller maps its left/right to A/B using the pre-match swap setting |
| `_serving_side` | `"a"` / `"b"` / null | |
| `_server_number` | 1 / 2 / null | Side-out doubles only |
| `_game_over` | bool | Board thinks the game is won |
| `_seq` | int | Increases with every post from this device. Repeats and older numbers are ignored, so an offline queue can be replayed safely |
| `_device_id` | text ≤ 100 | Any stable id for the phone, e.g. `identifierForVendor` |

Post the whole score each time (not a delta). Responses:

- `{"ok": true, "applied": true, "match": {…}}`: saved.
- `{"ok": true, "applied": false, "match": {…}}`: stale or repeated `_seq`; drop it from the queue.
- `{"ok": false, "reason": "organizer_locked", "match": {…}}`: the organizer has taken over. Stop posting to this match and show `match.official`.
- `{"ok": false, "reason": "match_closed", "match": {…}}`: the match is finished or cancelled. Call `board_get_court` to move to the next match.
- `{"ok": false, "reason": "wrong_court" | "bad_score" | "invalid_link"}`: drop the post. On `invalid_link`, ask to scan again.

## Organizer side (Round Robin web app)

`src/lib/boardFeed.ts` has `createCourtLink`, `releaseMatchToBoard`,
`courtLinkUrl`, `parseLiveScore` and `displayLiveScore`. `MatchCard` shows the
board's live score while a match is in progress and the organizer hasn't
entered one.

## Not in this change yet

- QR code on the match card, and a button for `release_match_to_board`.
- Realtime updates on the event page (the live score appears on reload).
- A rally vs side-out option on the event's scoring template.
- ScoreCaller itself: linking, the pre-match side swap screen and the offline queue.
