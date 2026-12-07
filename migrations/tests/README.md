# SQL tests

Runs a migration against a throwaway local Postgres (16+) with a small stand-in
for the Supabase schema. Not a replacement for trying it on Supabase, but it
checks the permission and "organizer always wins" rules.

```sh
createdb rr_test
psql -d rr_test -f migrations/tests/supabase-stub.sql
psql -d rr_test -v ON_ERROR_STOP=1 -f migrations/migration-008-scoreboard-court-feed.sql
psql -d rr_test -f migrations/tests/migration-008-test.sql   # ends with "ALL ... PASSED"
dropdb rr_test
```
