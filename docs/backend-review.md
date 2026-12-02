# UniBridge backend review

A read of the data layer (`lib/supabase/`, `app/api/`, `app/auth/`, `proxy.ts`, `supabase/*.sql`)
as it stood before this pass, what was changed, and what is worth doing next.

Items are ordered by how much they matter, not by how hard they are.

---

## 1. Fixed in this pass

### 1.1 Security — anyone could message anyone (`supabase/backend-fixes.sql` §6)

The insert policy on `connections` was:

```sql
with check (user_a = auth.uid() or user_b = auth.uid())
```

It checked only that you were *one of the two people in the row*. Any signed-in
student could insert `(me, any-other-student)` directly into `connections` with
the anon key, and `connection_messages` would then accept messages on it,
because the message policy trusts the connection row. The entire
request → accept → consent flow could be skipped with one API call.

The replacement requires an `accepted` row in `connection_requests` between the
two people, in either direction, before the connection row can exist. The
message-send policy additionally refuses when either side has blocked the other.

**This needs the SQL run against your database to take effect — the app code
cannot enforce it.**

### 1.2 Re-sending a connection request threw a duplicate-key error

`connection_requests` is `unique (sender_id, receiver_id)` but keyed on `id`.
`.upsert({...})` with no `onConflict` resolves against the **primary key**, so
the second request to the same person (after a decline, say) tried to insert a
brand-new row and hit the unique constraint. The client swallowed the error, so
the UI showed "Request sent" and nothing had happened.

Fixed by naming the conflict target in `sendRemoteConnectionRequest`.
`event_buddy_requests` had the identical shape and the identical bug.

### 1.3 Every helper made a network round trip to the auth server

`currentUser()` called `supabase.auth.getUser()`, which is a request to
Supabase Auth — not a local read. Nearly every function in `user-sync.ts` calls
it. Opening one conversation ran it four times (load → resolve connection →
resolve name → subscribe), each a full round trip before any data was fetched.

Now it reads the stored session once per tab and caches the result, clearing on
`onAuthStateChange`. Authorisation is unaffected: the id only shapes the query,
and Postgres still checks every row against RLS.

### 1.4 Three queries that asked the database to map ids to themselves

`localStudentIdsFromProfileIds()` took a list of profile ids, queried `profiles`
for them, and returned… the same ids. It ran three times per page load
(saved, requested, accepted/pending/declined). Removed.

### 1.5 Connection and event id lookups repeated on every call

`connectionIdForStudent()` costs two or three queries and ran once per
load/send/subscribe. `eventUuidFromLocalId()` costs a query plus a possible
insert and runs from every buddy helper. Both are now memoised per tab; the
caches clear on auth change.

### 1.6 Duplicate event rows under concurrency

`eventUuidFromLocalId()` did read-then-insert with no constraint behind it. Two
students opening the same event at the same moment both saw "no row" and both
inserted, splitting that event's attendees and buddy groups across two rows.
The SQL file adds `events_name_key`; the client now re-reads after a failed
insert.

### 1.7 The AI routes were open to the internet

`/api/assistant` and `/api/dashboard-chat` had no auth check and no rate limit.
Both spend money on your Groq key on every call, and the URLs are trivially
discoverable. They now require a session and allow 15 requests per minute per
account (`lib/api-guard.ts`). `/api/assistant` also no longer throws on a
malformed JSON body.

The limiter is in-memory, so it is per server instance. On a single Vercel
region that is enough to stop a runaway client; see §3.6.

### 1.8 Empty profiles scored as matches

`calculateMatchScore` compared `major` and `studyStyle` with `===`, so two
profiles that had both fields blank scored 20 points against each other. A
brand-new account with nothing filled in therefore ranked *above* a real
partial match in Discover. Blank values now never count as a match.

### 1.9 Missing indexes, `updated_at`, and request notifications

Also in `supabase/backend-fixes.sql`:

- Indexes on every foreign key the hot queries filter on (`connections.user_a`,
  `connection_requests.receiver_id`, `saved_profiles.saver_id`, and nine more).
  Postgres does not create these for you.
- `updated_at` triggers. Every table had the column; nothing ever moved it off
  the insert timestamp.
- Notifications for connection requests and acceptances. Only *messages*
  notified, so a pending request was invisible until the student happened to
  open the Connections tab.
- Blocked students can no longer send connection requests.

---

## 2. Recommended next, in priority order

### 2.1 Every student's email address is readable by every other student

`fetchRemoteDiscoverProfiles` selects `email` for all profiles, and the RLS
policy allows it. The app only needs the email for two things: the "Stony Brook
verified" badge, and excluding yourself from your own results.

Both can be done without exposing the address:

```sql
alter table public.profiles
  add column if not exists is_campus_email boolean
  generated always as (lower(email) like '%@stonybrook.edu') stored;
```

Then select `is_campus_email` instead of `email` in the Discover query, compare
on `id` instead of email to exclude yourself, and revoke the column:

```sql
create view public.discoverable_profiles with (security_invoker = true) as
  select id, full_name, avatar_url, major, academic_year, country, languages,
         courses, preferred_activities, study_style, preferred_study_times,
         student_status, bio, show_country, show_languages, show_courses,
         same_university_only, university_id, is_campus_email
  from public.profiles;
```

This is a small change in `user-sync.ts` and `verified-badge.tsx` and removes a
whole class of scraping risk.

### 2.2 Cached state is keyed per browser, not per account

`lib/*-store.ts` write to `unibridge.profile`, `unibridge.connections`, and so
on. Sign out, sign in as somebody else on the same machine, and the previous
student's profile, saved ids, and connection ids render until the remote fetch
replaces them — and `mergeUniqueIds` *unions* local with remote, so the stale
ids never go away.

Fix: prefix every storage key with the user id, and clear the whole
`unibridge.*` namespace on sign-out. The sign-out action is the natural place.

### 2.3 Optimistic writes report success even when the write failed

The pattern throughout the stores is:

```ts
saveActions({ ...actions, requestedIds: [...] });   // local, always succeeds
void import("...").then(({ sendRemoteConnectionRequest }) => {
  void sendRemoteConnectionRequest(studentId);      // remote, result discarded
});
```

Every remote helper returns `undefined` on failure and logs nothing. If RLS
rejects the write, the button still flips to "Request sent" and the student
believes it worked until they reload.

Fix: have the helpers return a success flag, await it, and roll the local state
back with a visible error when it fails. The UI now has `Alert` for exactly
this.

### 2.4 Profile photos are base64 data URLs inside a Postgres column

`profiles.avatar_url` holds the whole JPEG (~15–25 KB at the current 320px /
q0.72). Discover selects it for every profile, so the payload grows linearly
with the student body and the rows are never cacheable. Supabase Storage with a
public `avatars` bucket and a stored path would cut the Discover response by an
order of magnitude and let the CDN serve the images.

### 2.5 Discover fetches the entire `profiles` table, unfiltered

```ts
await supabase.from("profiles").select("…")   // no .range(), no .limit()
```

Filtering and sorting then happen in the browser. That is fine for a launch
cohort and quietly fatal at a few thousand students. Move search server-side:

```sql
alter table public.profiles
  add column if not exists search_vector tsvector
  generated always as (
    to_tsvector('english',
      coalesce(full_name,'') || ' ' || coalesce(major,'') || ' ' ||
      coalesce(bio,'') || ' ' || array_to_string(courses,' '))
  ) stored;

create index profiles_search_idx on public.profiles using gin (search_vector);
```

and page with `.range(from, to)`.

### 2.6 Rate limiting is per instance

`lib/api-guard.ts` keeps counters in a module-level `Map`. Serverless scales
horizontally, so N instances means N × the limit, and a cold start resets it.
For anything beyond a demo, move the counter into Redis/Upstash or a Supabase
table keyed on `(user_id, window_start)`.

### 2.7 Reports are collected and discarded

The settings page gathers a reason and details, sets `reportSubmitted` to true,
and throws the content away. `public.reports` exists, has an insert policy, and
is never written to. Either wire the form to it or remove the promise from the
UI — right now it tells students their report is "submitted for review" when
nobody can see it.

Same story for `ai_assistant_history`: the table exists and nothing writes to it.

### 2.8 Profile writes are never validated server-side

`lib/validation.ts` defines `onboardingSchema`, `connectionRequestSchema`, and
`eventBuddySchema`. Only the two AI routes use their schemas; the profile and
onboarding paths write straight to Postgres from the browser with whatever the
form contained. There is nothing stopping a 50,000-character bio or 400
"courses" except the column type.

Two options, in increasing order of rigour:

1. Add `check` constraints in SQL (`length(bio) <= 600`,
   `array_length(courses, 1) <= 20`) — cheap, and the database is the only
   layer that cannot be bypassed.
2. Move profile writes behind a server action that parses with Zod first. This
   also gives you the audit point that §2.3 and §2.7 both want.

### 2.9 Events live in a TypeScript file and are mirrored into the database by name

`lib/sample-data.ts` is the source of truth; `events` rows are created lazily
and matched on `name`. Renaming an event in the TS file orphans every attendee
and buddy group attached to the old row. The calendar should be seeded into
Postgres and read from there, with `lib/sample-data.ts` reduced to a seed
script. (The table and `seed.sql` already exist for this.)

### 2.10 Smaller things

- `SUPABASE_SERVICE_ROLE_KEY` is in `.env.example` but nothing reads it. Remove
  it until something does — a service-role key in an env file is a liability
  with no upside.
- `__tests__/middleware.test.ts` asserts against a copy-pasted literal of the
  protected-route list, not the real one in `proxy.ts`. It passes whatever
  `proxy.ts` says. Export the array and test the actual value.
- The `declined` status is recorded but a declined request can only be reopened
  by the sender re-sending (now that §1.2 is fixed). Worth deciding explicitly
  whether a decline should be permanent.
- `connection_messages` has a `length(body) <= 2000` check; the composer does
  not enforce it, so a long paste fails at the database with a silent return.
  Add `maxLength` to the textarea.
- `supabase/` has eight loose `.sql` files applied by hand in an undocumented
  order. Supabase CLI migrations (`supabase/migrations/NNNN_name.sql`) would
  make the schema reproducible — right now a new environment requires knowing
  which files to run and in which sequence.

---

## 3. What is already good

Worth saying, because these are the parts most student projects get wrong:

- **RLS is on for every table**, with per-table policies rather than a blanket
  `using (true)`. The gap in §1.1 was a logic error inside an otherwise careful
  design, not an absence of one.
- **`proxy.ts` uses `getClaims()`**, verifying the JWT locally instead of
  calling the auth server on every navigation. That is the right call and the
  comment explaining why it changed is the kind of note that saves the next
  person an afternoon.
- **The auth callback handles the error cases** — provider errors, a missing
  code, unconfigured environment — and routes to onboarding when the profile is
  incomplete, rather than assuming the happy path.
- **`handle_new_auth_user_profile`** creates the profile row from a trigger with
  `security definer` and a pinned `search_path`, which is both the correct
  pattern and the secure one.
- **`GROQ_MODEL` is centralised** with a comment explaining the outage it
  caused when it drifted. Both AI routes log the model name on failure.
- **The discover-profile cache** (30s TTL with in-flight de-duplication) is a
  real fix for a real problem — four components mounting the same fetch.
