-- Group voice/video calls: every phone connects to every other phone (mesh), signalled through these tables.
create table if not exists public.group_calls (
  id uuid default gen_random_uuid() primary key,
  started_by uuid references public.members(id) on delete set null,
  video boolean default false not null,
  created_at timestamptz default now() not null,
  ended_at timestamptz
);
create table if not exists public.gc_members (
  call_id uuid not null references public.group_calls(id) on delete cascade,
  member_id uuid not null references public.members(id) on delete cascade,
  joined_at timestamptz default now() not null,
  last_seen timestamptz default now() not null,
  left_at timestamptz,
  primary key (call_id, member_id)
);
create table if not exists public.gc_signals (
  id bigint generated always as identity primary key,
  call_id uuid not null references public.group_calls(id) on delete cascade,
  from_member uuid not null references public.members(id) on delete cascade,
  to_member uuid not null references public.members(id) on delete cascade,
  kind text not null check (kind in ('offer','answer')),
  sdp text not null check (length(sdp) between 10 and 100000),
  created_at timestamptz default now() not null
);
create index if not exists gc_signals_to_idx on public.gc_signals (call_id, to_member, id);
alter table public.group_calls enable row level security;
alter table public.gc_members enable row level security;
alter table public.gc_signals enable row level security;
revoke all on public.group_calls, public.gc_members, public.gc_signals from anon, authenticated;

-- A participant counts as present while their phone keeps polling.
create or replace function private.gc_active_members(p_call uuid) returns json
language sql stable security definer set search_path to '' as $$
  select coalesce(json_agg(member_id order by joined_at), '[]') from public.gc_members
  where call_id = p_call and left_at is null and last_seen > now() - interval '20 seconds'
$$;

create or replace function public.gc_start(p_token text, p_video boolean) returns uuid
language plpgsql security definer set search_path to '' as $$
declare v uuid := private.me(p_token); r uuid; live uuid;
begin
  if v is null then raise exception 'not_member'; end if;
  -- One group call at a time: if one is already running, join that one.
  select g.id into live from public.group_calls g where g.ended_at is null
    and exists (select 1 from public.gc_members m where m.call_id = g.id and m.left_at is null and m.last_seen > now() - interval '20 seconds')
    order by g.created_at desc limit 1;
  if live is not null then return live; end if;
  update public.group_calls set ended_at = now() where ended_at is null;
  insert into public.group_calls(started_by, video) values (v, coalesce(p_video,false)) returning id into r;
  insert into public.gc_members(call_id, member_id) values (r, v);
  -- The chat message rings everyone through the normal push.
  insert into public.messages(member_id, body) values (v,
    case when p_video then '🎥 بدأ مكالمة فيديو جماعية، اضغط «انضم» فوق' else '📞 بدأ مكالمة صوتية جماعية، اضغط «انضم» فوق' end);
  return r;
end $$;

create or replace function public.gc_join(p_token text, p_id uuid) returns json
language plpgsql security definer set search_path to '' as $$
declare v uuid := private.me(p_token); g record;
begin
  if v is null then raise exception 'not_member'; end if;
  select * into g from public.group_calls where id = p_id;
  if not found or g.ended_at is not null then raise exception 'call_gone'; end if;
  -- Others' old offers/answers to me are stale on a (re)join.
  delete from public.gc_signals where call_id = p_id and (to_member = v or from_member = v);
  insert into public.gc_members(call_id, member_id) values (p_id, v)
  on conflict (call_id, member_id) do update set left_at = null, last_seen = now(), joined_at = now();
  return json_build_object('id', g.id, 'video', g.video, 'members', private.gc_active_members(p_id),
    'after', (select coalesce(max(id), 0) from public.gc_signals));
end $$;

create or replace function public.gc_signal(p_token text, p_id uuid, p_to uuid, p_kind text, p_sdp text) returns void
language plpgsql security definer set search_path to '' as $$
declare v uuid := private.me(p_token);
begin
  if v is null then raise exception 'not_member'; end if;
  if not exists (select 1 from public.gc_members where call_id = p_id and member_id = v and left_at is null) then raise exception 'not_in_call'; end if;
  insert into public.gc_signals(call_id, from_member, to_member, kind, sdp) values (p_id, v, p_to, p_kind, p_sdp);
end $$;

create or replace function public.gc_poll(p_token text, p_id uuid, p_after bigint default 0) returns json
language plpgsql security definer set search_path to '' as $$
declare v uuid := private.me(p_token); g record;
begin
  if v is null then raise exception 'not_member'; end if;
  select * into g from public.group_calls where id = p_id;
  if not found then return json_build_object('ended', true); end if;
  update public.gc_members set last_seen = now() where call_id = p_id and member_id = v and left_at is null;
  return json_build_object('ended', g.ended_at is not null, 'members', private.gc_active_members(p_id),
    'signals', (select coalesce(json_agg(json_build_object('id', id, 'from', from_member, 'kind', kind, 'sdp', sdp) order by id), '[]')
                from public.gc_signals where call_id = p_id and to_member = v and id > coalesce(p_after, 0)));
end $$;

create or replace function public.gc_leave(p_token text, p_id uuid) returns void
language plpgsql security definer set search_path to '' as $$
declare v uuid := private.me(p_token);
begin
  if v is null then raise exception 'not_member'; end if;
  update public.gc_members set left_at = now() where call_id = p_id and member_id = v;
  if not exists (select 1 from public.gc_members where call_id = p_id and left_at is null and last_seen > now() - interval '20 seconds') then
    update public.group_calls set ended_at = now() where id = p_id and ended_at is null;
    delete from public.gc_signals where call_id = p_id;
  end if;
end $$;

-- For the "join" bar: the running group call, if any.
create or replace function public.gc_active(p_token text) returns json
language plpgsql security definer set search_path to '' as $$
declare v uuid := private.me(p_token); g record; ms json;
begin
  if v is null then raise exception 'not_member'; end if;
  select * into g from public.group_calls where ended_at is null order by created_at desc limit 1;
  if not found then return null; end if;
  ms := private.gc_active_members(g.id);
  if json_array_length(ms) = 0 then
    update public.group_calls set ended_at = now() where id = g.id;
    return null;
  end if;
  return json_build_object('id', g.id, 'video', g.video, 'members', ms);
end $$;

revoke execute on all functions in schema private from public, anon, authenticated;
grant execute on function public.gc_start(text, boolean), public.gc_join(text, uuid), public.gc_signal(text, uuid, uuid, text, text),
  public.gc_poll(text, uuid, bigint), public.gc_leave(text, uuid), public.gc_active(text) to anon, authenticated;
