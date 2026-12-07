-- migration-008-scoreboard-court-feed.sql
--
-- Shared score feed between Round Robin and the ScoreCaller iPhone app
-- (which drives the LED scoreboard over Bluetooth).
--
-- How it works
--   * An organizer creates a COURT LINK for (event, court). It holds a random
--     token. The token goes in a QR code on the court's match card, or a
--     signed-in organizer can create one from inside ScoreCaller.
--   * Whoever holds the token (the ScoreCaller phone, signed in or not) can:
--       - board_get_court(token)  -> the current + next match on that court,
--                                    with player names and the scoring rules
--       - board_post_score(...)   -> push the live, provisional score after
--                                    each rally
--     and nothing else. The token never grants table access; both RPCs are
--     security definer and scoped to that one event + court.
--   * Board scores land in rr_matches.live_score, NEVER in rr_matches.scores.
--     `scores` / `winner_side` / `status` stay the organizer's record.
--   * The organizer always wins: as soon as an organizer writes the score,
--     winner, or status of a match, a trigger sets board_locked = true and
--     the board can no longer post to that match. release_match_to_board()
--     lets the organizer hand it back.
--
-- Apply in the Supabase SQL editor after 007.

begin;

-- ---- 1) Live score columns on rr_matches ----------------------------------

alter table rr_matches
  add column if not exists live_score      jsonb,
  add column if not exists live_updated_at timestamptz,
  add column if not exists board_locked    boolean not null default false;

comment on column rr_matches.live_score is
  'Provisional score from a linked scoreboard (ScoreCaller). Shape: '
  '{side_a, side_b, serving_side, server_number, game_over, seq, device_id, '
  'link_id, updated_at}. Never authoritative; the organizer''s record is `scores`.';
comment on column rr_matches.board_locked is
  'True once an organizer has written score/winner/status. Board posts are '
  'refused until release_match_to_board() clears it.';

-- ---- 2) Court links -------------------------------------------------------

create table if not exists rr_court_links (
  id            uuid primary key default gen_random_uuid(),
  event_id      uuid not null references rr_events(id) on delete cascade,
  court         int  not null check (court >= 1),
  -- 64 hex chars from two v4 UUIDs (~244 random bits). gen_random_uuid() is
  -- core Postgres, so this needs no pgcrypto.
  token         text not null unique default (
                  replace(gen_random_uuid()::text, '-', '') ||
                  replace(gen_random_uuid()::text, '-', '')
                ),
  created_by    uuid references auth.users(id) on delete set null,
  created_at    timestamptz not null default now(),
  last_used_at  timestamptz,
  revoked_at    timestamptz
);

-- One live link per court; creating a new one revokes the old one.
create unique index if not exists rr_court_links_one_active
  on rr_court_links (event_id, court)
  where revoked_at is null;

alter table rr_court_links enable row level security;

-- Organizers of the event (and admins) can see and revoke links. Creation
-- goes through create_court_link() so the old link is revoked atomically.
drop policy if exists rr_court_links_select on rr_court_links;
create policy rr_court_links_select on rr_court_links for select
  using (rr_can_score(event_id));

drop policy if exists rr_court_links_update on rr_court_links;
create policy rr_court_links_update on rr_court_links for update
  using (rr_can_score(event_id)) with check (rr_can_score(event_id));

-- ---- 3) "Organizer always wins" trigger -----------------------------------
--
-- Any write to scores / winner_side / status that does NOT come from the
-- board RPC locks the match against further board posts. The board RPC marks
-- its own writes with a transaction-local setting.

create or replace function rr_matches_lock_on_organizer_write()
returns trigger
language plpgsql
as $$
begin
  if coalesce(current_setting('rr.board_write', true), '') = 'on' then
    return new;
  end if;
  if new.scores      is distinct from old.scores
  or new.winner_side is distinct from old.winner_side
  or new.status      is distinct from old.status then
    new.board_locked := true;
  end if;
  return new;
end;
$$;

drop trigger if exists rr_matches_lock_on_organizer_write_trg on rr_matches;
create trigger rr_matches_lock_on_organizer_write_trg
  before update on rr_matches
  for each row execute function rr_matches_lock_on_organizer_write();

-- ---- 4) Helpers -----------------------------------------------------------

-- Players on one side as [{id, full_name}], in the order stored on the match.
create or replace function rr_board_side(_ids uuid[])
returns jsonb
language sql
stable
security definer
set search_path = public
as $$
  select coalesce(
    jsonb_agg(jsonb_build_object('id', p.id, 'full_name', p.full_name)
              order by array_position(_ids, p.id)),
    '[]'::jsonb)
  from rr_players p
  where p.id = any(_ids);
$$;

-- Public shape of a match for the board.
create or replace function rr_board_match_json(m rr_matches)
returns jsonb
language sql
stable
security definer
set search_path = public
as $$
  select jsonb_build_object(
    'id',            m.id,
    'stage',         m.stage,
    'round',         m.round,
    'court',         m.court,
    'status',        m.status,
    'side_a',        rr_board_side(m.side_a_player_ids),
    'side_b',        rr_board_side(m.side_b_player_ids),
    'live_score',    m.live_score,
    'board_locked',  m.board_locked,
    -- The organizer's score, when they've entered one. When present it wins.
    'official',      case when m.board_locked or m.status not in ('scheduled', 'in_progress')
                          then jsonb_build_object(
                                 'status', m.status,
                                 'winner_side', m.winner_side,
                                 'scores', m.scores)
                          else null end
  );
$$;

-- The match a court should be playing now: in_progress first, then the
-- earliest scheduled one. Skips board-locked matches.
create or replace function rr_board_court_queue(_event_id uuid, _court int)
returns setof rr_matches
language sql
stable
security definer
set search_path = public
as $$
  select *
  from rr_matches
  where event_id = _event_id
    and court = _court
    and status in ('scheduled', 'in_progress')
    and not board_locked
  order by (status = 'in_progress') desc, round asc, scheduled_at asc nulls last, created_at asc;
$$;

revoke all on function rr_board_side(uuid[])              from public, anon, authenticated;
revoke all on function rr_board_match_json(rr_matches)     from public, anon, authenticated;
revoke all on function rr_board_court_queue(uuid, int)     from public, anon, authenticated;

-- ---- 5) Organizer RPCs ----------------------------------------------------

-- Create (or rotate) the link for a court. Returns the new row. Any earlier
-- link for the same court stops working immediately.
create or replace function create_court_link(_event_id uuid, _court int)
returns rr_court_links
language plpgsql
security definer
set search_path = public
as $$
declare
  _link rr_court_links;
begin
  if not rr_can_score(_event_id) then
    raise exception 'not allowed to link courts for this event'
      using errcode = '42501';
  end if;

  update rr_court_links
     set revoked_at = now()
   where event_id = _event_id and court = _court and revoked_at is null;

  insert into rr_court_links (event_id, court, created_by)
  values (_event_id, _court, auth.uid())
  returning * into _link;

  return _link;
end;
$$;

-- Hand a locked match back to the board (e.g. after clearing a mistyped
-- score). The organizer's `scores` are left untouched.
create or replace function release_match_to_board(_match_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  _event_id uuid;
begin
  select event_id into _event_id from rr_matches where id = _match_id;
  if _event_id is null or not rr_can_score(_event_id) then
    raise exception 'not allowed' using errcode = '42501';
  end if;

  perform set_config('rr.board_write', 'on', true);
  update rr_matches set board_locked = false where id = _match_id;
  perform set_config('rr.board_write', '', true);
end;
$$;

revoke all on function create_court_link(uuid, int)    from public, anon;
revoke all on function release_match_to_board(uuid)   from public, anon;
grant execute on function create_court_link(uuid, int)  to authenticated;
grant execute on function release_match_to_board(uuid) to authenticated;

-- ---- 6) Board RPCs (token-authenticated, callable signed out) ------------

-- Look up what's on a court. Returns:
-- { ok, court, event: {id, name, sport, mode, status, scoring_template},
--   current: <match>|null, next: <match>|null }
-- or { ok: false, reason: 'invalid_link' }.
create or replace function board_get_court(_token text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  _link    rr_court_links;
  _event   rr_events;
  _current rr_matches;
  _next    rr_matches;
begin
  select * into _link from rr_court_links
   where token = _token and revoked_at is null;
  if not found then
    return jsonb_build_object('ok', false, 'reason', 'invalid_link');
  end if;

  select * into _event from rr_events where id = _link.event_id;

  select * into _current from rr_board_court_queue(_link.event_id, _link.court) limit 1;
  select * into _next    from rr_board_court_queue(_link.event_id, _link.court) offset 1 limit 1;

  update rr_court_links set last_used_at = now() where id = _link.id;

  return jsonb_build_object(
    'ok',    true,
    'court', _link.court,
    'event', jsonb_build_object(
      'id',               _event.id,
      'name',             _event.name,
      'sport',            _event.sport,
      'mode',             _event.mode,
      'status',           _event.status,
      'scoring_template', _event.scoring_template
    ),
    'current', case when _current.id is null then null else rr_board_match_json(_current) end,
    'next',    case when _next.id    is null then null else rr_board_match_json(_next)    end
  );
end;
$$;

-- Push the board's live score for one match.
--
--   _match_id       the match the phone is scoring (from board_get_court).
--                   Required so a score queued offline can't land on the
--                   court's NEXT match.
--   _side_a/_side_b points for Round Robin's side A / side B (the app maps
--                   its left/right to A/B before posting).
--   _serving_side   'a' | 'b' | null
--   _server_number  1 | 2 | null (side-out doubles only)
--   _game_over      true once the board thinks the game is won. This does
--                   NOT complete the match; the organizer confirms it.
--   _seq            increasing number per device. Older or repeated posts
--                   from the same device are ignored, so an offline queue
--                   can be replayed safely.
--   _device_id      any stable id for the phone (e.g. identifierForVendor).
--
-- Returns { ok: true, applied: bool, match: <match> } or
--         { ok: false, reason: 'invalid_link' | 'wrong_court' |
--                              'organizer_locked' | 'match_closed' |
--                              'bad_score', match?: <match> }.
create or replace function board_post_score(
  _token         text,
  _match_id      uuid,
  _side_a        int,
  _side_b        int,
  _serving_side  text    default null,
  _server_number int     default null,
  _game_over     boolean default false,
  _seq           bigint  default null,
  _device_id     text    default null
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  _link  rr_court_links;
  _m     rr_matches;
  _prev  jsonb;
  _now   timestamptz := now();
begin
  select * into _link from rr_court_links
   where token = _token and revoked_at is null;
  if not found then
    return jsonb_build_object('ok', false, 'reason', 'invalid_link');
  end if;

  -- Row lock so concurrent posts and organizer edits serialize.
  select * into _m from rr_matches where id = _match_id for update;
  if not found or _m.event_id <> _link.event_id or _m.court is distinct from _link.court then
    return jsonb_build_object('ok', false, 'reason', 'wrong_court');
  end if;

  if _m.board_locked then
    return jsonb_build_object('ok', false, 'reason', 'organizer_locked',
                              'match', rr_board_match_json(_m));
  end if;
  if _m.status not in ('scheduled', 'in_progress') then
    return jsonb_build_object('ok', false, 'reason', 'match_closed',
                              'match', rr_board_match_json(_m));
  end if;

  if _side_a is null or _side_b is null
     or _side_a < 0 or _side_b < 0 or _side_a > 99 or _side_b > 99
     or (_serving_side is not null and _serving_side not in ('a', 'b'))
     or (_server_number is not null and _server_number not in (1, 2))
     or (_device_id is not null and length(_device_id) > 100) then
    return jsonb_build_object('ok', false, 'reason', 'bad_score');
  end if;

  -- Drop stale or repeated posts from the same device.
  _prev := _m.live_score;
  if _seq is not null and _prev is not null
     and (_prev->>'device_id') is not distinct from _device_id
     and (_prev->>'seq') is not null
     and _seq <= (_prev->>'seq')::bigint then
    return jsonb_build_object('ok', true, 'applied', false,
                              'match', rr_board_match_json(_m));
  end if;

  perform set_config('rr.board_write', 'on', true);

  update rr_matches
     set live_score = jsonb_build_object(
           'side_a',        _side_a,
           'side_b',        _side_b,
           'serving_side',  _serving_side,
           'server_number', _server_number,
           'game_over',     coalesce(_game_over, false),
           'seq',           _seq,
           'device_id',     _device_id,
           'link_id',       _link.id,
           'updated_at',    _now),
         live_updated_at = _now,
         -- First board point marks the match live in Round Robin.
         status = case when status = 'scheduled' then 'in_progress' else status end
   where id = _m.id
  returning * into _m;

  perform set_config('rr.board_write', '', true);

  update rr_court_links set last_used_at = _now where id = _link.id;

  return jsonb_build_object('ok', true, 'applied', true,
                            'match', rr_board_match_json(_m));
end;
$$;

revoke all on function board_get_court(text) from public;
revoke all on function board_post_score(text, uuid, int, int, text, int, boolean, bigint, text) from public;
grant execute on function board_get_court(text) to anon, authenticated;
grant execute on function board_post_score(text, uuid, int, int, text, int, boolean, bigint, text)
  to anon, authenticated;

commit;
