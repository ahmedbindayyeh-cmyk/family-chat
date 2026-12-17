alter table public.messages add column if not exists reply_to bigint references public.messages(id) on delete set null;
alter table public.messages add column if not exists image_path text;
alter table public.messages add column if not exists img_w int;
alter table public.messages add column if not exists img_h int;
create index if not exists messages_reply_to_idx on public.messages(reply_to);
alter table public.members add column if not exists mute_until timestamptz;

create table if not exists public.typing(member_id uuid primary key references public.members(id) on delete cascade, at timestamptz not null default now());
alter table public.typing enable row level security;
create table if not exists public.polls(message_id bigint primary key references public.messages(id) on delete cascade, question text not null check (char_length(question) between 1 and 200), options jsonb not null);
create table if not exists public.poll_votes(message_id bigint references public.polls(message_id) on delete cascade, member_id uuid references public.members(id) on delete cascade, opt int not null, primary key(message_id, member_id));
alter table public.polls enable row level security;
alter table public.poll_votes enable row level security;
create table if not exists public.shopping(id bigint generated always as identity primary key, item text not null check (char_length(item) between 1 and 120), added_by uuid references public.members(id) on delete set null, done boolean not null default false, done_by uuid references public.members(id) on delete set null, created_at timestamptz not null default now());
alter table public.shopping enable row level security;
create table if not exists public.events(id bigint generated always as identity primary key, title text not null check (char_length(title) between 1 and 80), day date not null, yearly boolean not null default false, kind text not null default 'event' check (kind in ('event','birthday')), added_by uuid references public.members(id) on delete set null, created_at timestamptz not null default now());
alter table public.events enable row level security;

create or replace function public.send_text(p_token text, p_body text, p_reply_to bigint default null)
returns bigint language plpgsql security definer set search_path to '' as $$
declare v uuid := private.me(p_token); r bigint;
begin
  if v is null then raise exception 'not_member'; end if;
  if coalesce(trim(p_body),'') = '' then raise exception 'empty'; end if;
  insert into public.messages(member_id, body, reply_to)
  values (v, left(trim(p_body), 4000), (select id from public.messages where id = p_reply_to)) returning id into r;
  delete from public.typing where member_id = v;
  return r;
end $$;

create or replace function public.send_voice2(p_token text, p_path text, p_duration integer, p_reply_to bigint default null)
returns bigint language plpgsql security definer set search_path to '' as $$
declare v uuid := private.me(p_token); r bigint;
begin
  if v is null then raise exception 'not_member'; end if;
  if p_path !~ ('^' || v::text || '/[0-9a-f-]{36}\.(m4a|webm|ogg)$') then raise exception 'bad_path'; end if;
  insert into public.messages(member_id, body, kind, audio_path, duration, reply_to)
  values (v, '', 'voice', p_path, greatest(0, least(coalesce(p_duration,0), 3600)), (select id from public.messages where id = p_reply_to)) returning id into r;
  return r;
end $$;

create or replace function public.send_photo(p_token text, p_path text, p_caption text default '', p_w int default null, p_h int default null, p_reply_to bigint default null)
returns bigint language plpgsql security definer set search_path to '' as $$
declare v uuid := private.me(p_token); r bigint;
begin
  if v is null then raise exception 'not_member'; end if;
  if p_path !~ ('^' || v::text || '/[0-9a-f-]{36}\.(jpg|png|webp|gif)$') then raise exception 'bad_path'; end if;
  insert into public.messages(member_id, body, image_path, img_w, img_h, reply_to)
  values (v, left(trim(coalesce(p_caption,'')), 2000), p_path, least(greatest(p_w,1),10000), least(greatest(p_h,1),10000),
          (select id from public.messages where id = p_reply_to)) returning id into r;
  delete from public.typing where member_id = v;
  return r;
end $$;

create or replace function public.send_poll(p_token text, p_question text, p_options text[])
returns bigint language plpgsql security definer set search_path to '' as $$
declare v uuid := private.me(p_token); r bigint; opts jsonb;
begin
  if v is null then raise exception 'not_member'; end if;
  select coalesce(jsonb_agg(left(trim(o),80)), '[]'::jsonb) into opts from unnest(p_options) o where trim(o) <> '';
  if coalesce(trim(p_question),'') = '' or jsonb_array_length(opts) < 2 or jsonb_array_length(opts) > 10 then raise exception 'bad_poll'; end if;
  insert into public.messages(member_id, body) values (v, left(trim(p_question),200)) returning id into r;
  insert into public.polls(message_id, question, options) values (r, left(trim(p_question),200), opts);
  return r;
end $$;

create or replace function public.vote(p_token text, p_id bigint, p_opt int)
returns void language plpgsql security definer set search_path to '' as $$
declare v uuid := private.me(p_token); n int;
begin
  if v is null then raise exception 'not_member'; end if;
  select jsonb_array_length(options) into n from public.polls where message_id = p_id;
  if n is null then raise exception 'no_poll'; end if;
  if p_opt is null or p_opt < 0 then
    delete from public.poll_votes where message_id = p_id and member_id = v;
  elsif p_opt < n then
    insert into public.poll_votes values (p_id, v, p_opt) on conflict (message_id, member_id) do update set opt = excluded.opt;
  end if;
end $$;

create or replace function public.set_typing(p_token text, p_on boolean default true)
returns void language plpgsql security definer set search_path to '' as $$
declare v uuid := private.me(p_token);
begin
  if v is null then raise exception 'not_member'; end if;
  if p_on then insert into public.typing values (v, now()) on conflict (member_id) do update set at = now();
  else delete from public.typing where member_id = v; end if;
end $$;

create or replace function public.set_mute(p_token text, p_minutes int)
returns timestamptz language plpgsql security definer set search_path to '' as $$
declare v uuid := private.me(p_token); t timestamptz;
begin
  if v is null then raise exception 'not_member'; end if;
  t := case when coalesce(p_minutes,0) <= 0 then null when p_minutes >= 5000000 then 'infinity'::timestamptz else now() + make_interval(mins => p_minutes) end;
  update public.members set mute_until = t where id = v;
  return t;
end $$;

create or replace function public.shop_add(p_token text, p_item text) returns void language plpgsql security definer set search_path to '' as $$
declare v uuid := private.me(p_token);
begin
  if v is null then raise exception 'not_member'; end if;
  if coalesce(trim(p_item),'') = '' then return; end if;
  insert into public.shopping(item, added_by) values (left(trim(p_item),120), v);
end $$;
create or replace function public.shop_toggle(p_token text, p_id bigint) returns void language plpgsql security definer set search_path to '' as $$
declare v uuid := private.me(p_token);
begin
  if v is null then raise exception 'not_member'; end if;
  update public.shopping set done = not done, done_by = case when done then null else v end where id = p_id;
end $$;
create or replace function public.shop_remove(p_token text, p_id bigint) returns void language plpgsql security definer set search_path to '' as $$
declare v uuid := private.me(p_token);
begin
  if v is null then raise exception 'not_member'; end if;
  if p_id is null then delete from public.shopping where done; else delete from public.shopping where id = p_id; end if;
end $$;

create or replace function public.event_add(p_token text, p_title text, p_day date, p_yearly boolean, p_kind text default 'event') returns void language plpgsql security definer set search_path to '' as $$
declare v uuid := private.me(p_token);
begin
  if v is null then raise exception 'not_member'; end if;
  if coalesce(trim(p_title),'') = '' or p_day is null then raise exception 'bad_event'; end if;
  insert into public.events(title, day, yearly, kind, added_by) values (left(trim(p_title),80), p_day, coalesce(p_yearly,false), case when p_kind='birthday' then 'birthday' else 'event' end, v);
end $$;
create or replace function public.event_remove(p_token text, p_id bigint) returns void language plpgsql security definer set search_path to '' as $$
declare v uuid := private.me(p_token);
begin
  if v is null then raise exception 'not_member'; end if;
  delete from public.events where id = p_id;
end $$;

create or replace function public.get_chat(p_token text, p_after bigint default 0)
returns json language plpgsql stable security definer set search_path to '' as $$
declare v uuid := private.me(p_token); v_min bigint;
begin
  if v is null then raise exception 'not_member'; end if;
  select coalesce(min(id), 0) into v_min from (select id from public.messages order by id desc limit 500) x;
  return json_build_object(
    'me', v,
    'mute_until', (select mute_until from public.members where id = v),
    'members', (select coalesce(json_agg(json_build_object('id', id, 'name', name, 'color', color)), '[]') from public.members),
    'ids', (select coalesce(json_agg(id), '[]') from (select id from public.messages order by id desc limit 500) x),
    'messages', (select coalesce(json_agg(m order by m.id), '[]') from (
        select id, member_id, body, kind, audio_path, duration, image_path, img_w, img_h, reply_to, created_at from public.messages
        where id > p_after order by id desc limit 300) m),
    'reactions', (select coalesce(json_agg(json_build_object('m', message_id, 'u', member_id, 'e', emoji)), '[]')
                  from public.reactions where message_id >= v_min),
    'reads', (select coalesce(json_object_agg(member_id, last_read_id), '{}') from public.reads),
    'typing', (select coalesce(json_agg(member_id), '[]') from public.typing where member_id <> v and at > now() - interval '7 seconds'),
    'polls', (select coalesce(json_agg(json_build_object('m', p.message_id, 'q', p.question, 'o', p.options,
                 'v', (select coalesce(json_object_agg(member_id, opt), '{}') from public.poll_votes pv where pv.message_id = p.message_id))), '[]')
              from public.polls p where p.message_id >= v_min),
    'shopping', (select coalesce(json_agg(json_build_object('id', id, 'item', item, 'by', added_by, 'done', done, 'done_by', done_by) order by done, id desc), '[]') from public.shopping),
    'events', (select coalesce(json_agg(json_build_object('id', id, 'title', title, 'day', day, 'yearly', yearly, 'kind', kind, 'by', added_by) order by day), '[]') from public.events)
  );
end $$;

create or replace function public.push_targets(p_secret text, p_message bigint)
returns json language plpgsql stable security definer set search_path to '' as $$
declare m record;
begin
  if p_secret is distinct from (select value from private.settings where key = 'hook_secret') then raise exception 'denied'; end if;
  select msg.id, msg.member_id, msg.body, msg.kind, msg.image_path, mem.name into m
  from public.messages msg join public.members mem on mem.id = msg.member_id where msg.id = p_message;
  if not found then return null; end if;
  return json_build_object(
    'name', m.name,
    'body', case when m.kind = 'voice' then '🎤 رسالة صوتية'
                 when m.image_path is not null then '📷 صورة' || case when m.body <> '' then ': ' || m.body else '' end
                 when exists (select 1 from public.polls where message_id = m.id) then '📊 استطلاع: ' || m.body
                 else m.body end,
    'vapid_public', (select value from private.settings where key = 'vapid_public'),
    'vapid_private', (select value from private.settings where key = 'vapid_private'),
    'subs', (select coalesce(json_agg(json_build_object('endpoint', s.endpoint, 'p256dh', s.p256dh, 'auth', s.auth, 'mention', x.mentioned)), '[]')
             from public.push_subs s join public.members r on r.id = s.member_id
             cross join lateral (select (strpos(m.body, '@' || r.name) > 0 or strpos(m.body, '@الكل') > 0) as mentioned) x
             where s.member_id <> m.member_id
               and (r.mute_until is null or r.mute_until < now() or x.mentioned)));
end $$;

insert into storage.buckets(id, name, public, file_size_limit, allowed_mime_types)
values ('photos', 'photos', true, 8388608, array['image/jpeg','image/png','image/webp','image/gif'])
on conflict (id) do nothing;

-- later the same day: videos and invite QR
-- messages.video_path; messages_body_check allows empty body when image_path or video_path is set
-- bucket `videos` (public, 50 MB); edge fn video-upload-url returns a signed upload URL; RPC send_video
-- table invites(token_hash, created_by, expires_at) + RPCs create_invite (7 days) and join_invite
-- pin + location: messages.lat/lng; table pinned (single row); RPCs pin_message, send_location (body '📍 ...'); get_chat returns pin

-- 2026-12-17 calls: table public.calls (caller, callee, video, status ringing/accepted/ended/declined/missed,
-- offer, answer); RPCs start_call, get_call, answer_call, end_call, ringing, call_targets;
-- trigger calls_push -> private.on_call -> push edge function {call, secret} rings the callee.
-- A caller hanging up (or timing out) while ringing posts a "missed call" message.
