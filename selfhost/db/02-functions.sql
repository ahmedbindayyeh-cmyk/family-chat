-- Family chat functions (same as the Supabase cloud project, 2026-12-19).
-- Every call from the app goes through one of these; each checks the member token itself.

create or replace function private.me(p_token text) returns uuid
language sql stable security definer set search_path to '' as $$
  select member_id from public.member_tokens where token_hash = encode(extensions.digest(p_token, 'sha256'), 'hex')
$$;

create or replace function private.on_call() returns trigger
language plpgsql security definer set search_path to '' as $$
begin
  perform net.http_post(
    url := (select value from private.settings where key = 'push_url'),
    body := json_build_object('call', new.id, 'secret', (select value from private.settings where key = 'hook_secret'))::jsonb,
    headers := '{"Content-Type":"application/json"}'::jsonb);
  return new;
end $$;

create or replace function private.on_message() returns trigger
language plpgsql security definer set search_path to '' as $$
begin
  perform net.http_post(
    url := (select value from private.settings where key = 'push_url'),
    body := json_build_object('id', new.id, 'secret', (select value from private.settings where key = 'hook_secret'))::jsonb,
    headers := '{"Content-Type":"application/json"}'::jsonb);
  return new;
end $$;

create or replace function public.answer_call(p_token text, p_id uuid, p_answer text) returns void
language plpgsql security definer set search_path to '' as $$
declare v uuid := private.me(p_token);
begin
  if v is null then raise exception 'not_member'; end if;
  if length(coalesce(p_answer,'')) < 10 or length(p_answer) > 100000 then raise exception 'bad_answer'; end if;
  update public.calls set answer = p_answer, status = 'accepted', updated_at = now()
  where id = p_id and callee = v and status = 'ringing';
  if not found then raise exception 'call_gone'; end if;
end $$;

create or replace function public.call_targets(p_secret text, p_call uuid) returns json
language plpgsql stable security definer set search_path to '' as $$
declare c record;
begin
  if p_secret is distinct from (select value from private.settings where key = 'hook_secret') then raise exception 'denied'; end if;
  select cl.id, cl.callee, cl.video, cl.status, m.name into c from public.calls cl join public.members m on m.id = cl.caller where cl.id = p_call;
  if not found or c.status <> 'ringing' then return null; end if;
  return json_build_object('name', c.name, 'video', c.video, 'id', c.id,
    'vapid_public', (select value from private.settings where key = 'vapid_public'),
    'vapid_private', (select value from private.settings where key = 'vapid_private'),
    'subs', (select coalesce(json_agg(json_build_object('endpoint', endpoint, 'p256dh', p256dh, 'auth', auth)), '[]') from public.push_subs where member_id = c.callee));
end $$;

create or replace function public.create_invite(p_token text) returns json
language plpgsql security definer set search_path to '' as $$
declare v uuid := private.me(p_token); t text := ''; e timestamptz := now() + interval '7 days';
  a text := 'ABCDEFGHJKMNPQRSTUVWXYZ23456789'; b bytea := extensions.gen_random_bytes(8); i int;
begin
  if v is null then raise exception 'not_member'; end if;
  delete from public.invites where expires_at < now();
  for i in 0..7 loop t := t || substr(a, (get_byte(b, i) % 31) + 1, 1); end loop;
  insert into public.invites(token_hash, created_by, expires_at) values (encode(extensions.digest(t, 'sha256'), 'hex'), v, e);
  return json_build_object('invite', t, 'expires_at', e);
end $$;

create or replace function public.delete_message(p_token text, p_id bigint) returns void
language plpgsql security definer set search_path to '' as $$
declare v uuid := private.me(p_token);
begin
  if v is null then raise exception 'not_member'; end if;
  delete from public.messages where id = p_id and member_id = v;
end $$;

create or replace function public.drop_push(p_secret text, p_endpoint text) returns void
language plpgsql security definer set search_path to '' as $$
begin
  if p_secret is distinct from (select value from private.settings where key = 'hook_secret') then raise exception 'denied'; end if;
  delete from public.push_subs where endpoint = p_endpoint;
end $$;

create or replace function public.end_call(p_token text, p_id uuid, p_status text default 'ended') returns void
language plpgsql security definer set search_path to '' as $$
declare v uuid := private.me(p_token); c record;
begin
  if v is null then raise exception 'not_member'; end if;
  select * into c from public.calls where id = p_id and v in (caller, callee);
  if not found or c.status in ('ended','declined','missed') then return; end if;
  update public.calls set status = case when c.status = 'ringing' then (case when v = c.callee then 'declined' else 'missed' end) else 'ended' end,
         updated_at = now() where id = p_id;
  if c.status = 'ringing' and v = c.caller then
    insert into public.messages(member_id, body) values (c.caller,
      case when c.video then '🎥 مكالمة فيديو فائتة' else '📞 مكالمة فائتة' end);
  end if;
end $$;

create or replace function public.event_add(p_token text, p_title text, p_day date, p_yearly boolean, p_kind text default 'event') returns void
language plpgsql security definer set search_path to '' as $$
declare v uuid := private.me(p_token);
begin
  if v is null then raise exception 'not_member'; end if;
  if coalesce(trim(p_title),'') = '' or p_day is null then raise exception 'bad_event'; end if;
  insert into public.events(title, day, yearly, kind, added_by) values (left(trim(p_title),80), p_day, coalesce(p_yearly,false), case when p_kind='birthday' then 'birthday' else 'event' end, v);
end $$;

create or replace function public.event_remove(p_token text, p_id bigint) returns void
language plpgsql security definer set search_path to '' as $$
declare v uuid := private.me(p_token);
begin
  if v is null then raise exception 'not_member'; end if;
  delete from public.events where id = p_id;
end $$;

create or replace function public.get_call(p_token text, p_id uuid) returns json
language plpgsql stable security definer set search_path to '' as $$
declare v uuid := private.me(p_token);
begin
  if v is null then raise exception 'not_member'; end if;
  return (select json_build_object('id', id, 'caller', caller, 'callee', callee, 'video', video, 'status', status, 'offer', offer, 'answer', answer, 'created_at', created_at)
          from public.calls where id = p_id and v in (caller, callee));
end $$;

create or replace function public.get_chat(p_token text, p_after bigint default 0) returns json
language plpgsql stable security definer set search_path to '' as $$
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
        select id, member_id, body, kind, audio_path, duration, image_path, video_path, img_w, img_h, lat, lng, reply_to, created_at from public.messages
        where id > p_after order by id desc limit 300) m),
    'reactions', (select coalesce(json_agg(json_build_object('m', message_id, 'u', member_id, 'e', emoji)), '[]')
                  from public.reactions where message_id >= v_min),
    'reads', (select coalesce(json_object_agg(member_id, last_read_id), '{}') from public.reads),
    'typing', (select coalesce(json_agg(member_id), '[]') from public.typing where member_id <> v and at > now() - interval '7 seconds'),
    'polls', (select coalesce(json_agg(json_build_object('m', p.message_id, 'q', p.question, 'o', p.options,
                 'v', (select coalesce(json_object_agg(member_id, opt), '{}') from public.poll_votes pv where pv.message_id = p.message_id))), '[]')
              from public.polls p where p.message_id >= v_min),
    'shopping', (select coalesce(json_agg(json_build_object('id', id, 'item', item, 'by', added_by, 'done', done, 'done_by', done_by) order by done, id desc), '[]') from public.shopping),
    'events', (select coalesce(json_agg(json_build_object('id', id, 'title', title, 'day', day, 'yearly', yearly, 'kind', kind, 'by', added_by) order by day), '[]') from public.events),
    'pin', (select json_build_object('m', p.message_id, 'by', p.pinned_by, 'msg', (select json_build_object('id', id, 'member_id', member_id, 'body', body, 'kind', kind, 'image_path', image_path, 'video_path', video_path, 'lat', lat) from public.messages where id = p.message_id)) from public.pinned p)
  );
end $$;

create or replace function public.get_vapid_public() returns text
language sql stable security definer set search_path to '' as $$
  select value from private.settings where key = 'vapid_public'
$$;

create or replace function public.join_family(p_code text, p_name text, p_color text) returns json
language plpgsql security definer set search_path to '' as $$
declare v_tok text; v_id uuid; v_name text := left(trim(p_name), 30);
begin
  if encode(extensions.digest(lower(trim(p_code)), 'sha256'), 'hex') is distinct from
     (select value from private.settings where key = 'family_code_hash') then
    raise exception 'wrong_code';
  end if;
  if v_name = '' then raise exception 'bad_name'; end if;
  select id into v_id from public.members where lower(trim(name)) = lower(v_name);
  if v_id is null then
    insert into public.members(name, color) values (v_name, coalesce(p_color, '#a8342a')) returning id into v_id;
  end if;
  v_tok := encode(extensions.gen_random_bytes(24), 'hex');
  insert into public.member_tokens(token_hash, member_id) values (encode(extensions.digest(v_tok, 'sha256'), 'hex'), v_id);
  return json_build_object('id', v_id, 'token', v_tok);
end $$;

create or replace function public.join_invite(p_invite text, p_name text, p_color text) returns json
language plpgsql security definer set search_path to '' as $$
declare v_tok text; v_id uuid; v_name text := left(trim(p_name), 30);
  raw text := trim(coalesce(p_invite,'')); norm text := upper(regexp_replace(coalesce(p_invite,''), '[^A-Za-z0-9]', '', 'g'));
begin
  if not exists (select 1 from public.invites where expires_at > now() and token_hash in
      (encode(extensions.digest(norm, 'sha256'), 'hex'), encode(extensions.digest(raw, 'sha256'), 'hex'))) then
    perform pg_sleep(0.5);
    raise exception 'bad_invite';
  end if;
  if v_name = '' then raise exception 'bad_name'; end if;
  select id into v_id from public.members where lower(trim(name)) = lower(v_name);
  if v_id is null then
    insert into public.members(name, color) values (v_name, coalesce(p_color, '#a8342a')) returning id into v_id;
  end if;
  v_tok := encode(extensions.gen_random_bytes(24), 'hex');
  insert into public.member_tokens(token_hash, member_id) values (encode(extensions.digest(v_tok, 'sha256'), 'hex'), v_id);
  return json_build_object('id', v_id, 'token', v_tok);
end $$;

create or replace function public.mark_read(p_token text, p_id bigint) returns void
language plpgsql security definer set search_path to '' as $$
declare v uuid := private.me(p_token);
begin
  if v is null then raise exception 'not_member'; end if;
  insert into public.reads(member_id, last_read_id) values (v, p_id)
  on conflict (member_id) do update set last_read_id = greatest(public.reads.last_read_id, excluded.last_read_id);
end $$;

create or replace function public.pin_message(p_token text, p_id bigint) returns void
language plpgsql security definer set search_path to '' as $$
declare v uuid := private.me(p_token);
begin
  if v is null then raise exception 'not_member'; end if;
  if p_id is null then delete from public.pinned;
  else
    insert into public.pinned(id, message_id, pinned_by, at) select 1, id, v, now() from public.messages where id = p_id
    on conflict (id) do update set message_id = excluded.message_id, pinned_by = excluded.pinned_by, at = now();
  end if;
end $$;

create or replace function public.push_targets(p_secret text, p_message bigint) returns json
language plpgsql stable security definer set search_path to '' as $$
declare m record;
begin
  if p_secret is distinct from (select value from private.settings where key = 'hook_secret') then raise exception 'denied'; end if;
  select msg.id, msg.member_id, msg.body, msg.kind, msg.image_path, msg.video_path, mem.name into m
  from public.messages msg join public.members mem on mem.id = msg.member_id where msg.id = p_message;
  if not found then return null; end if;
  return json_build_object(
    'name', m.name,
    'body', case when m.kind = 'voice' then '🎤 رسالة صوتية'
                 when m.image_path is not null then '📷 صورة' || case when m.body <> '' then ': ' || m.body else '' end
                 when m.video_path is not null then '🎥 فيديو' || case when m.body <> '' then ': ' || m.body else '' end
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

create or replace function public.react(p_token text, p_id bigint, p_emoji text) returns void
language plpgsql security definer set search_path to '' as $$
declare v uuid := private.me(p_token);
begin
  if v is null then raise exception 'not_member'; end if;
  if p_emoji is null or p_emoji = '' then
    delete from public.reactions where message_id = p_id and member_id = v;
  else
    insert into public.reactions(message_id, member_id, emoji) values (p_id, v, left(p_emoji, 16))
    on conflict (message_id, member_id) do update set emoji = excluded.emoji;
  end if;
end $$;

create or replace function public.ringing(p_token text) returns json
language plpgsql stable security definer set search_path to '' as $$
declare v uuid := private.me(p_token);
begin
  if v is null then raise exception 'not_member'; end if;
  return (select coalesce(json_agg(json_build_object('id', id, 'caller', caller, 'video', video) order by created_at desc), '[]')
          from public.calls where callee = v and status = 'ringing' and created_at > now() - interval '45 seconds');
end $$;

create or replace function public.save_push(p_token text, p_endpoint text, p_p256dh text, p_auth text) returns void
language plpgsql security definer set search_path to '' as $$
declare v uuid := private.me(p_token);
begin
  if v is null then raise exception 'not_member'; end if;
  if p_endpoint !~ '^https://' then raise exception 'bad_endpoint'; end if;
  insert into public.push_subs(member_id, endpoint, p256dh, auth) values (v, p_endpoint, p_p256dh, p_auth)
  on conflict (endpoint) do update set member_id = excluded.member_id, p256dh = excluded.p256dh, auth = excluded.auth;
end $$;

create or replace function public.send_location(p_token text, p_lat double precision, p_lng double precision, p_note text default '') returns bigint
language plpgsql security definer set search_path to '' as $$
declare v uuid := private.me(p_token); r bigint;
begin
  if v is null then raise exception 'not_member'; end if;
  if p_lat is null or p_lng is null or abs(p_lat) > 90 or abs(p_lng) > 180 then raise exception 'bad_location'; end if;
  insert into public.messages(member_id, body, lat, lng)
  values (v, '📍 ' || coalesce(nullif(left(trim(coalesce(p_note,'')), 200), ''), 'موقعي'), p_lat, p_lng) returning id into r;
  delete from public.typing where member_id = v;
  return r;
end $$;

create or replace function public.send_message(p_token text, p_body text) returns bigint
language plpgsql security definer set search_path to '' as $$
declare v uuid := private.me(p_token); r bigint;
begin
  if v is null then raise exception 'not_member'; end if;
  insert into public.messages(member_id, body) values (v, left(trim(p_body), 4000)) returning id into r;
  return r;
end $$;

create or replace function public.send_photo(p_token text, p_path text, p_caption text default '', p_w integer default null, p_h integer default null, p_reply_to bigint default null) returns bigint
language plpgsql security definer set search_path to '' as $$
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

create or replace function public.send_poll(p_token text, p_question text, p_options text[]) returns bigint
language plpgsql security definer set search_path to '' as $$
declare v uuid := private.me(p_token); r bigint; opts jsonb;
begin
  if v is null then raise exception 'not_member'; end if;
  select coalesce(jsonb_agg(left(trim(o),80)), '[]'::jsonb) into opts from unnest(p_options) o where trim(o) <> '';
  if coalesce(trim(p_question),'') = '' or jsonb_array_length(opts) < 2 or jsonb_array_length(opts) > 10 then raise exception 'bad_poll'; end if;
  insert into public.messages(member_id, body) values (v, left(trim(p_question),200)) returning id into r;
  insert into public.polls(message_id, question, options) values (r, left(trim(p_question),200), opts);
  return r;
end $$;

create or replace function public.send_text(p_token text, p_body text, p_reply_to bigint default null) returns bigint
language plpgsql security definer set search_path to '' as $$
declare v uuid := private.me(p_token); r bigint;
begin
  if v is null then raise exception 'not_member'; end if;
  if coalesce(trim(p_body),'') = '' then raise exception 'empty'; end if;
  insert into public.messages(member_id, body, reply_to)
  values (v, left(trim(p_body), 4000), (select id from public.messages where id = p_reply_to)) returning id into r;
  delete from public.typing where member_id = v;
  return r;
end $$;

create or replace function public.send_video(p_token text, p_path text, p_caption text default '', p_w integer default null, p_h integer default null, p_duration integer default null, p_reply_to bigint default null) returns bigint
language plpgsql security definer set search_path to '' as $$
declare v uuid := private.me(p_token); r bigint;
begin
  if v is null then raise exception 'not_member'; end if;
  if p_path !~ ('^' || v::text || '/[0-9a-f-]{36}\.(mp4|mov|webm)$') then raise exception 'bad_path'; end if;
  insert into public.messages(member_id, body, video_path, img_w, img_h, duration, reply_to)
  values (v, left(trim(coalesce(p_caption,'')), 2000), p_path, least(greatest(p_w,1),10000), least(greatest(p_h,1),10000),
          greatest(0, least(coalesce(p_duration,0), 36000)), (select id from public.messages where id = p_reply_to)) returning id into r;
  delete from public.typing where member_id = v;
  return r;
end $$;

create or replace function public.send_voice(p_token text, p_path text, p_duration integer) returns bigint
language plpgsql security definer set search_path to '' as $$
declare v uuid := private.me(p_token); r bigint;
begin
  if v is null then raise exception 'not_member'; end if;
  if p_path !~ ('^' || v::text || '/[0-9a-f-]{36}\.(m4a|webm|ogg)$') then raise exception 'bad_path'; end if;
  insert into public.messages(member_id, body, kind, audio_path, duration)
  values (v, '', 'voice', p_path, greatest(0, least(coalesce(p_duration,0), 3600))) returning id into r;
  return r;
end $$;

create or replace function public.send_voice2(p_token text, p_path text, p_duration integer, p_reply_to bigint default null) returns bigint
language plpgsql security definer set search_path to '' as $$
declare v uuid := private.me(p_token); r bigint;
begin
  if v is null then raise exception 'not_member'; end if;
  if p_path !~ ('^' || v::text || '/[0-9a-f-]{36}\.(m4a|webm|ogg)$') then raise exception 'bad_path'; end if;
  insert into public.messages(member_id, body, kind, audio_path, duration, reply_to)
  values (v, '', 'voice', p_path, greatest(0, least(coalesce(p_duration,0), 3600)), (select id from public.messages where id = p_reply_to)) returning id into r;
  return r;
end $$;

create or replace function public.set_mute(p_token text, p_minutes integer) returns timestamptz
language plpgsql security definer set search_path to '' as $$
declare v uuid := private.me(p_token); t timestamptz;
begin
  if v is null then raise exception 'not_member'; end if;
  t := case when coalesce(p_minutes,0) <= 0 then null when p_minutes >= 5000000 then 'infinity'::timestamptz else now() + make_interval(mins => p_minutes) end;
  update public.members set mute_until = t where id = v;
  return t;
end $$;

create or replace function public.set_typing(p_token text, p_on boolean default true) returns void
language plpgsql security definer set search_path to '' as $$
declare v uuid := private.me(p_token);
begin
  if v is null then raise exception 'not_member'; end if;
  if p_on then insert into public.typing values (v, now()) on conflict (member_id) do update set at = now();
  else delete from public.typing where member_id = v; end if;
end $$;

create or replace function public.shop_add(p_token text, p_item text) returns void
language plpgsql security definer set search_path to '' as $$
declare v uuid := private.me(p_token);
begin
  if v is null then raise exception 'not_member'; end if;
  if coalesce(trim(p_item),'') = '' then return; end if;
  insert into public.shopping(item, added_by) values (left(trim(p_item),120), v);
end $$;

create or replace function public.shop_remove(p_token text, p_id bigint) returns void
language plpgsql security definer set search_path to '' as $$
declare v uuid := private.me(p_token);
begin
  if v is null then raise exception 'not_member'; end if;
  if p_id is null then delete from public.shopping where done; else delete from public.shopping where id = p_id; end if;
end $$;

create or replace function public.shop_toggle(p_token text, p_id bigint) returns void
language plpgsql security definer set search_path to '' as $$
declare v uuid := private.me(p_token);
begin
  if v is null then raise exception 'not_member'; end if;
  update public.shopping set done = not done, done_by = case when done then null else v end where id = p_id;
end $$;

create or replace function public.start_call(p_token text, p_callee uuid, p_video boolean, p_offer text) returns uuid
language plpgsql security definer set search_path to '' as $$
declare v uuid := private.me(p_token); r uuid;
begin
  if v is null then raise exception 'not_member'; end if;
  if p_callee = v or not exists (select 1 from public.members where id = p_callee) then raise exception 'bad_callee'; end if;
  if length(coalesce(p_offer,'')) < 10 or length(p_offer) > 100000 then raise exception 'bad_offer'; end if;
  update public.calls set status = 'missed', updated_at = now() where status = 'ringing' and created_at < now() - interval '60 seconds';
  insert into public.calls(caller, callee, video, offer) values (v, p_callee, coalesce(p_video,false), p_offer) returning id into r;
  return r;
end $$;

create or replace function public.update_me(p_token text, p_name text, p_color text) returns void
language plpgsql security definer set search_path to '' as $$
declare v uuid := private.me(p_token);
begin
  if v is null then raise exception 'not_member'; end if;
  if exists (select 1 from public.members where lower(trim(name)) = lower(trim(p_name)) and id <> v) then
    raise exception 'name_taken';
  end if;
  update public.members set name = left(trim(p_name), 30), color = p_color where id = v;
end $$;

create or replace function public.vote(p_token text, p_id bigint, p_opt integer) returns void
language plpgsql security definer set search_path to '' as $$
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

create or replace function public.who_am_i(p_token text) returns uuid
language sql stable security definer set search_path to '' as $$ select private.me(p_token) $$;

create trigger messages_push after insert on public.messages for each row execute function private.on_message();
create trigger calls_push after insert on public.calls for each row execute function private.on_call();

-- Only the app's public functions are callable from outside; the private helpers are not.
revoke execute on all functions in schema public from public;
grant usage on schema public to anon, authenticated;
grant execute on all functions in schema public to anon, authenticated;
revoke execute on all functions in schema private from public, anon, authenticated;
