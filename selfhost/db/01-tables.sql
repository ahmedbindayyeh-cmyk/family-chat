-- Family chat schema (same as the Supabase cloud project, 2026-12-19).
create extension if not exists pg_net;
create schema if not exists private;

create table private.settings (
  key text primary key,
  value text not null
);
create table public.members (
  id uuid default gen_random_uuid() primary key,
  name text not null check (char_length(name) between 1 and 30),
  color text default '#a8342a' not null,
  created_at timestamptz default now() not null,
  mute_until timestamptz
);
create unique index members_name_ci on public.members (lower(trim(name)));
create table public.member_tokens (
  token_hash text primary key,
  member_id uuid not null references public.members(id) on delete cascade,
  created_at timestamptz default now() not null
);
create index member_tokens_member_id_idx on public.member_tokens (member_id);
create table public.invites (
  token_hash text primary key,
  created_by uuid references public.members(id) on delete cascade,
  expires_at timestamptz not null,
  created_at timestamptz default now() not null
);
create table public.messages (
  id bigint generated always as identity primary key,
  member_id uuid not null references public.members(id) on delete cascade,
  body text not null,
  created_at timestamptz default now() not null,
  kind text default 'text' not null check (kind in ('text','voice')),
  audio_path text,
  duration integer,
  reply_to bigint references public.messages(id) on delete set null,
  image_path text,
  img_w integer,
  img_h integer,
  video_path text,
  lat double precision,
  lng double precision,
  constraint messages_body_check check (char_length(body) <= 4000 and (kind <> 'text' or char_length(body) >= 1 or image_path is not null or video_path is not null))
);
create index messages_member_id_idx on public.messages (member_id);
create index messages_reply_to_idx on public.messages (reply_to);
create table public.pinned (
  id integer default 1 primary key check (id = 1),
  message_id bigint references public.messages(id) on delete cascade,
  pinned_by uuid references public.members(id) on delete set null,
  at timestamptz default now() not null
);
create table public.polls (
  message_id bigint primary key references public.messages(id) on delete cascade,
  question text not null check (char_length(question) between 1 and 200),
  options jsonb not null
);
create table public.poll_votes (
  message_id bigint not null references public.polls(message_id) on delete cascade,
  member_id uuid not null references public.members(id) on delete cascade,
  opt integer not null,
  primary key (message_id, member_id)
);
create table public.push_subs (
  id bigint generated always as identity primary key,
  member_id uuid not null references public.members(id) on delete cascade,
  endpoint text not null unique,
  p256dh text not null,
  auth text not null,
  created_at timestamptz default now() not null
);
create index push_subs_member_id_idx on public.push_subs (member_id);
create table public.reactions (
  message_id bigint not null references public.messages(id) on delete cascade,
  member_id uuid not null references public.members(id) on delete cascade,
  emoji text not null check (char_length(emoji) between 1 and 16),
  primary key (message_id, member_id)
);
create index reactions_member_id_idx on public.reactions (member_id);
create table public.reads (
  member_id uuid primary key references public.members(id) on delete cascade,
  last_read_id bigint default 0 not null
);
create table public.typing (
  member_id uuid primary key references public.members(id) on delete cascade,
  at timestamptz default now() not null
);
create table public.shopping (
  id bigint generated always as identity primary key,
  item text not null check (char_length(item) between 1 and 120),
  added_by uuid references public.members(id) on delete set null,
  done boolean default false not null,
  done_by uuid references public.members(id) on delete set null,
  created_at timestamptz default now() not null
);
create table public.events (
  id bigint generated always as identity primary key,
  title text not null check (char_length(title) between 1 and 80),
  day date not null,
  yearly boolean default false not null,
  kind text default 'event' not null check (kind in ('event','birthday')),
  added_by uuid references public.members(id) on delete set null,
  created_at timestamptz default now() not null
);
create table public.calls (
  id uuid default gen_random_uuid() primary key,
  caller uuid not null references public.members(id) on delete cascade,
  callee uuid not null references public.members(id) on delete cascade,
  video boolean default false not null,
  status text default 'ringing' not null check (status in ('ringing','accepted','ended','declined','missed')),
  offer text,
  answer text,
  created_at timestamptz default now() not null,
  updated_at timestamptz default now() not null
);
create index calls_callee_idx on public.calls (callee, created_at desc);

-- Tables are reached only through the functions below: row level security on, no policies.
alter table public.members enable row level security;
alter table public.member_tokens enable row level security;
alter table public.invites enable row level security;
alter table public.messages enable row level security;
alter table public.pinned enable row level security;
alter table public.polls enable row level security;
alter table public.poll_votes enable row level security;
alter table public.push_subs enable row level security;
alter table public.reactions enable row level security;
alter table public.reads enable row level security;
alter table public.typing enable row level security;
alter table public.shopping enable row level security;
alter table public.events enable row level security;
alter table public.calls enable row level security;
revoke all on all tables in schema public from anon, authenticated;
revoke all on schema private from anon, authenticated;

