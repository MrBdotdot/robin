-- Checks for migration-008 (scoreboard court feed). Every check raises on
-- failure, so a clean run means everything passed. See README.md.
\set ON_ERROR_STOP 1
\set QUIET 1
insert into auth.users values ('00000000-0000-0000-0000-000000000001'),('00000000-0000-0000-0000-000000000002');
insert into rr_memberships values ('00000000-0000-0000-0000-000000000001','admin'),('00000000-0000-0000-0000-000000000002','participant');
insert into rr_players (id, full_name) values
  ('10000000-0000-0000-0000-000000000001','Ann Lee'),('10000000-0000-0000-0000-000000000002','Bo Kim'),
  ('10000000-0000-0000-0000-000000000003','Cy Diaz'),('10000000-0000-0000-0000-000000000004','Di Ono');
insert into rr_events (id,name,sport,mode,status,scoring_template) values
  ('20000000-0000-0000-0000-000000000001','Tues','pickleball','doubles_americano','live','{"type":"first_to_points","points_to":11,"win_by":2}');
insert into rr_matches (id,event_id,round,court,side_a_player_ids,side_b_player_ids) values
 ('30000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-000000000001',1,1,'{10000000-0000-0000-0000-000000000002,10000000-0000-0000-0000-000000000001}','{10000000-0000-0000-0000-000000000003,10000000-0000-0000-0000-000000000004}'),
 ('30000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-000000000001',2,1,'{10000000-0000-0000-0000-000000000001,10000000-0000-0000-0000-000000000003}','{10000000-0000-0000-0000-000000000002,10000000-0000-0000-0000-000000000004}'),
 ('30000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-000000000001',1,2,'{10000000-0000-0000-0000-000000000001}','{10000000-0000-0000-0000-000000000002}');

create function pg_temp.check(ok boolean, what text) returns void language plpgsql as $$
begin if ok is not true then raise exception 'FAILED: %', what; end if; raise notice 'ok: %', what; end $$;
grant execute on function pg_temp.check(boolean, text) to anon, authenticated;

-- Participants can't create links.
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false) \g /dev/null
do $$ begin perform create_court_link('20000000-0000-0000-0000-000000000001',1); raise exception 'FAILED: participant created a link';
exception when insufficient_privilege then raise notice 'ok: participant refused'; end $$;

-- Admin creates a link, then rotates it.
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000001',false) \g /dev/null
select token as old_token from create_court_link('20000000-0000-0000-0000-000000000001',1) \gset
select token from create_court_link('20000000-0000-0000-0000-000000000001',1) \gset
reset role;

set role anon; select set_config('request.jwt.claim.sub','',false) \g /dev/null
select pg_temp.check(board_get_court(:'old_token')->>'reason' = 'invalid_link', 'rotated link stops working') \g /dev/null
do $$ begin perform 1 from rr_court_links; raise exception 'FAILED: anon read rr_court_links';
exception when insufficient_privilege then raise notice 'ok: anon has no table access'; end $$;
do $$ begin perform create_court_link('20000000-0000-0000-0000-000000000001',1); raise exception 'FAILED: anon created a link';
exception when insufficient_privilege then raise notice 'ok: anon cannot create links'; end $$;

select board_get_court(:'token') as court \gset
select pg_temp.check((:'court'::jsonb)->'current'->>'id' = '30000000-0000-0000-0000-000000000001', 'current = round 1 on court 1') \g /dev/null
select pg_temp.check((:'court'::jsonb)->'next'->>'id' = '30000000-0000-0000-0000-000000000002', 'next = round 2 on court 1') \g /dev/null
select pg_temp.check((:'court'::jsonb)->'current'->'side_a'->0->>'full_name' = 'Bo Kim', 'names come back in stored order') \g /dev/null
select pg_temp.check((:'court'::jsonb)->'event'->'scoring_template'->>'points_to' = '11', 'scoring template included') \g /dev/null

select pg_temp.check(board_post_score(:'token','30000000-0000-0000-0000-000000000003',1,0)->>'reason' = 'wrong_court', 'cannot score another court') \g /dev/null
select pg_temp.check(board_post_score(:'token','30000000-0000-0000-0000-000000000001',1,0,'a',1,false,1,'dev1')->'match'->>'status' = 'in_progress', 'first point marks match in progress') \g /dev/null
select pg_temp.check(board_post_score(:'token','30000000-0000-0000-0000-000000000001',0,0,'a',2,false,1,'dev1')->>'applied' = 'false', 'repeated seq ignored') \g /dev/null
select pg_temp.check(board_post_score(:'token','30000000-0000-0000-0000-000000000001',2,0,'a',1,false,2,'dev1')->'match'->'live_score'->>'side_a' = '2', 'newer seq applied') \g /dev/null
select pg_temp.check(board_post_score(:'token','30000000-0000-0000-0000-000000000001',-1,0)->>'reason' = 'bad_score', 'bad score refused') \g /dev/null
reset role;

-- Organizer types the final score through the normal app path.
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000001',false) \g /dev/null
update rr_matches set status='completed', winner_side='a', scores='{"side_a":11,"side_b":4}' where id='30000000-0000-0000-0000-000000000001';
select pg_temp.check(board_locked, 'organizer write locks the match') from rr_matches where id='30000000-0000-0000-0000-000000000001' \g /dev/null
select pg_temp.check(scores->>'side_a' = '11', 'organizer score kept') from rr_matches where id='30000000-0000-0000-0000-000000000001' \g /dev/null
reset role;

set role anon; select set_config('request.jwt.claim.sub','',false) \g /dev/null
select pg_temp.check(board_post_score(:'token','30000000-0000-0000-0000-000000000001',3,0,'a',1,false,3,'dev1')->>'reason' = 'organizer_locked', 'board refused after organizer edit') \g /dev/null
select pg_temp.check(board_get_court(:'token')->'current'->>'id' = '30000000-0000-0000-0000-000000000002', 'court moves on to the next match') \g /dev/null
reset role;

-- Organizer clears the score and hands the match back.
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000001',false) \g /dev/null
update rr_matches set status='scheduled', winner_side=null, scores=null where id='30000000-0000-0000-0000-000000000001';
select release_match_to_board('30000000-0000-0000-0000-000000000001') \g /dev/null
reset role;
set role anon;
select pg_temp.check(board_post_score(:'token','30000000-0000-0000-0000-000000000001',4,0,'a',1,false,4,'dev1')->>'applied' = 'true', 'board can post again after release') \g /dev/null
reset role;
\echo ALL MIGRATION-008 CHECKS PASSED
