

/*
  UniBridge backend fixes
  ---------------------------------------------------------------------------
  Everything here is additive and safe to run on an existing database. Run the
  whole file once in the Supabase SQL editor, after schema.sql, notifications.sql,
  group-messages.sql and profile-courses.sql.

  What it does, in order:
    1. Stops duplicate `events` rows from the create-on-demand race.
    2. Adds the foreign-key indexes every hot query was missing.
    3. Notifies students about connection requests, not just messages.
    4. Stops blocked students from sending connection requests.
    5. Keeps `updated_at` honest.
    6. SECURITY: requires an accepted request before a connection can exist.
*/

-- ---------------------------------------------------------------------------
-- 1. One row per sample event
--
-- The client creates an `events` row the first time anybody joins an event or
-- asks for a buddy there, matching on name. Two students doing that at the same
-- moment both saw "no row" and both inserted, splitting the attendee list
-- across two events. The unique index makes the loser's insert fail so the
-- client can re-read the winner's row.
--
-- If this errors with "could not create unique index", you already have
-- duplicates; the DELETE below keeps the oldest row of each name. Review it
-- before running — it removes rows.
-- ---------------------------------------------------------------------------

-- delete from public.events e
-- using public.events keeper
-- where e.name = keeper.name and e.created_at > keeper.created_at;

create unique index if not exists events_name_key on public.events (name);

-- ---------------------------------------------------------------------------
-- 2. Indexes for the queries the app actually runs
--
-- Postgres does not index foreign keys for you. Every one of these columns is
-- filtered on at least once per page load.
-- ---------------------------------------------------------------------------

create index if not exists connection_requests_receiver_status_idx
  on public.connection_requests (receiver_id, status);
create index if not exists connection_requests_sender_status_idx
  on public.connection_requests (sender_id, status);
create index if not exists connections_user_a_idx on public.connections (user_a);
create index if not exists connections_user_b_idx on public.connections (user_b);
create index if not exists saved_profiles_saver_idx on public.saved_profiles (saver_id);
create index if not exists event_attendees_user_idx on public.event_attendees (user_id);
create index if not exists event_attendees_event_buddy_idx
  on public.event_attendees (event_id) where needs_buddy;
create index if not exists event_buddy_requests_event_status_idx
  on public.event_buddy_requests (event_id, status);
create index if not exists event_buddy_group_members_user_idx
  on public.event_buddy_group_members (user_id);
create index if not exists event_buddy_groups_event_idx on public.event_buddy_groups (event_id);
create index if not exists blocks_blocked_user_idx on public.blocks (blocked_user_id);

-- ---------------------------------------------------------------------------
-- 3. Connection-request notifications
--
-- Only messages raised a notification, so a student had no way to learn that
-- somebody had asked to connect — the bell stayed empty until they happened to
-- open the Connections tab.
-- ---------------------------------------------------------------------------

create or replace function public.create_connection_request_notification()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  sender_name text;
  receiver_name text;
begin
  select full_name into sender_name from public.profiles where id = new.sender_id;

  -- A brand new request, or one reopened after a decline.
  if (tg_op = 'INSERT' or old.status is distinct from new.status) and new.status = 'pending' then
    insert into public.notifications (user_id, actor_id, kind, title, body, href)
    values (
      new.receiver_id,
      new.sender_id,
      'request',
      coalesce(sender_name, 'A UniBridge student') || ' wants to connect',
      coalesce(left(new.message, 180), 'Open Connections to accept or decline.'),
      '/connections'
    );
  end if;

  -- The sender hears back when it is accepted.
  if tg_op = 'UPDATE' and old.status is distinct from new.status and new.status = 'accepted' then
    select full_name into receiver_name from public.profiles where id = new.receiver_id;

    insert into public.notifications (user_id, actor_id, kind, title, body, href)
    values (
      new.sender_id,
      new.receiver_id,
      'request',
      coalesce(receiver_name, 'A UniBridge student') || ' accepted your request',
      'You can message each other now.',
      '/connections'
    );
  end if;

  return new;
end;
$$;

drop trigger if exists on_connection_request_notify on public.connection_requests;

create trigger on_connection_request_notify
after insert or update on public.connection_requests
for each row execute function public.create_connection_request_notification();

-- ---------------------------------------------------------------------------
-- 4. Blocking actually blocks
--
-- `blocks` hid a profile from Discover but nothing stopped a direct insert into
-- connection_requests, so a blocked student could still appear in the other
-- person's request list.
-- ---------------------------------------------------------------------------

drop policy if exists "connection request send" on public.connection_requests;

create policy "connection request send" on public.connection_requests
for insert to authenticated
with check (
  sender_id = auth.uid()
  and receiver_id <> auth.uid()
  and not exists (
    select 1 from public.blocks b
    where (b.blocker_id = receiver_id and b.blocked_user_id = auth.uid())
       or (b.blocker_id = auth.uid() and b.blocked_user_id = receiver_id)
  )
);

-- ---------------------------------------------------------------------------
-- 5. updated_at
--
-- Every table carries the column and nothing ever moved it off the insert time.
-- ---------------------------------------------------------------------------

create or replace function public.touch_updated_at()
returns trigger
language plpgsql
as $$
begin
  new.updated_at := now();
  return new;
end;
$$;

do $$
declare
  target text;
begin
  foreach target in array array[
    'universities', 'profiles', 'courses', 'connection_requests',
    'events', 'survival_guides', 'reports'
  ]
  loop
    execute format('drop trigger if exists touch_%1$s_updated_at on public.%1$I', target);
    execute format(
      'create trigger touch_%1$s_updated_at before update on public.%1$I
       for each row execute function public.touch_updated_at()',
      target
    );
  end loop;
end $$;

-- ---------------------------------------------------------------------------
-- 6. A connection requires an accepted request  ** security fix **
--
-- The old policy was:
--
--     create policy "connections participants insert" on public.connections
--     for insert to authenticated with check (user_a = auth.uid() or user_b = auth.uid());
--
-- which only checked that you were one of the two people in the row. Any
-- signed-in student could therefore insert `(me, anyone)` straight into
-- `connections` and start messaging that person, because the message policy
-- trusts the connection row. That skips the request/accept consent step the
-- whole product is built on.
--
-- This replacement requires an accepted connection_request between the two
-- people, in either direction, before the row can exist.
-- ---------------------------------------------------------------------------

drop policy if exists "connections participants insert" on public.connections;

create policy "connections participants insert" on public.connections
for insert to authenticated
with check (
  (user_a = auth.uid() or user_b = auth.uid())
  and exists (
    select 1 from public.connection_requests r
    where r.status = 'accepted'
      and (
        (r.sender_id = user_a and r.receiver_id = user_b)
        or (r.sender_id = user_b and r.receiver_id = user_a)
      )
  )
);

-- Messages also stop the moment either side blocks the other.
drop policy if exists "connection messages participants send" on public.connection_messages;

create policy "connection messages participants send" on public.connection_messages
for insert to authenticated
with check (
  sender_id = auth.uid()
  and exists (
    select 1 from public.connections c
    where c.id = connection_messages.connection_id
      and (c.user_a = auth.uid() or c.user_b = auth.uid())
      and not exists (
        select 1 from public.blocks b
        where (b.blocker_id = c.user_a and b.blocked_user_id = c.user_b)
           or (b.blocker_id = c.user_b and b.blocked_user_id = c.user_a)
      )
  )
);
