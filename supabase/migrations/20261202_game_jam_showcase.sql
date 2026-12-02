create schema game_jam_showcase;
revoke all on schema game_jam_showcase from public, anon, authenticated;

create table game_jam_showcase.settings (
  singleton boolean primary key default true check (singleton),
  submissions_close_at timestamptz,
  gallery_opens_at timestamptz,
  opens_at timestamptz,
  closes_at timestamptz,
  check (submissions_close_at is null or gallery_opens_at is null or submissions_close_at <= gallery_opens_at),
  check ((opens_at is null and closes_at is null) or
         (gallery_opens_at is not null and opens_at is not null and closes_at is not null
          and gallery_opens_at <= opens_at and opens_at < closes_at))
);

insert into game_jam_showcase.settings default values;

create table game_jam_showcase.projects (
  id uuid primary key default gen_random_uuid(),
  team_id uuid unique references public.teams(id) on delete set null,
  team_name text not null,
  authors text not null check (char_length(authors) between 1 and 200),
  title text not null check (char_length(title) between 1 and 80),
  description text not null check (char_length(description) between 1 and 3000),
  download_url text not null,
  cover_url text,
  screenshots text[] not null default '{}',
  published boolean not null default true,
  published_at timestamptz not null default now()
);

create table game_jam_showcase.votes (
  ballot_id uuid primary key,
  project_id uuid not null references game_jam_showcase.projects(id),
  kind text not null check (kind in ('player', 'developer')),
  cast_at timestamptz not null default clock_timestamp()
);

create index game_jam_showcase_votes_project on game_jam_showcase.votes (project_id);

alter table game_jam_showcase.settings enable row level security;
alter table game_jam_showcase.projects enable row level security;
alter table game_jam_showcase.votes enable row level security;

create function game_jam_showcase.phase(
  at_time timestamptz, opens_at timestamptz, closes_at timestamptz
) returns text language sql immutable set search_path = '' as $$
  select case
    when opens_at is null or at_time < opens_at then 'scheduled'
    when at_time < closes_at then 'open'
    else 'closed'
  end;
$$;

create function public.get_game_jam_showcase()
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  settings game_jam_showcase.settings%rowtype;
  observed_at timestamptz;
  current_phase text;
  gallery_open boolean;
  projects jsonb := '[]';
  results jsonb;
begin
  select * into strict settings from game_jam_showcase.settings for share;
  observed_at := clock_timestamp();
  current_phase := game_jam_showcase.phase(observed_at, settings.opens_at, settings.closes_at);
  gallery_open := coalesce(observed_at >= settings.gallery_opens_at, false);

  if gallery_open then
    select coalesce(jsonb_agg(jsonb_build_object(
      'id', p.id, 'team_name', p.team_name, 'authors', p.authors, 'title', p.title,
      'description', p.description, 'download_url', p.download_url,
      'cover_url', p.cover_url, 'screenshots', p.screenshots
    ) order by p.published_at, p.id), '[]'::jsonb)
    into projects from game_jam_showcase.projects p where p.published;
  end if;

  if current_phase = 'closed' then
    select coalesce(jsonb_agg(to_jsonb(t) - 'published_at' order by t.published_at, t.project_id), '[]'::jsonb)
    into results from (
      select p.id as project_id, p.published_at,
        count(v.ballot_id) filter (where v.kind = 'player') as player_votes,
        count(v.ballot_id) filter (where v.kind = 'developer') as developer_votes
      from game_jam_showcase.projects p
      left join game_jam_showcase.votes v on v.project_id = p.id
      where p.published
      group by p.id
    ) t;
  end if;

  return jsonb_build_object(
    'phase', current_phase, 'opens_at', settings.opens_at, 'closes_at', settings.closes_at,
    'gallery_open', gallery_open, 'gallery_opens_at', settings.gallery_opens_at,
    'server_time', observed_at, 'projects', projects, 'results', results
  );
end;
$$;

create function public.cast_game_jam_vote(p_project_id uuid, p_kind text, p_ballot_id uuid)
returns text language plpgsql security definer set search_path = '' as $$
declare
  settings game_jam_showcase.settings%rowtype;
  observed_at timestamptz;
  current_phase text;
begin
  if p_kind is null or p_kind not in ('player', 'developer') or p_ballot_id is null or p_project_id is null then
    raise exception 'Invalid ballot' using errcode = '22023';
  end if;

  select * into strict settings from game_jam_showcase.settings for update;
  if exists (
    select 1 from game_jam_showcase.votes
    where ballot_id = p_ballot_id and project_id = p_project_id and kind = p_kind
  ) then
    return 'already_recorded';
  end if;

  observed_at := clock_timestamp();
  current_phase := game_jam_showcase.phase(observed_at, settings.opens_at, settings.closes_at);
  if current_phase <> 'open' then
    return current_phase;
  end if;

  insert into game_jam_showcase.votes (ballot_id, project_id, kind, cast_at)
  select p_ballot_id, id, p_kind, observed_at
  from game_jam_showcase.projects
  where id = p_project_id and published
  on conflict do nothing;

  if found then
    return 'recorded';
  end if;
  return 'unavailable';
end;
$$;

create function public.get_my_game_jam_work(p_team_id uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'id', p.id, 'team_name', p.team_name, 'authors', p.authors, 'title', p.title,
    'description', p.description, 'download_url', p.download_url,
    'cover_url', p.cover_url, 'screenshots', p.screenshots
  )
  from game_jam_showcase.projects p
  join public.teams t on t.id = p.team_id
  where t.id = p_team_id and t.leader_id = auth.uid();
$$;

create function public.save_game_jam_work(
  p_team_id uuid, p_title text, p_description text, p_authors text,
  p_download_url text, p_cover_url text, p_screenshots text[]
) returns uuid language plpgsql security definer set search_path = '' as $$
declare
  selected_team_name text;
  project_id uuid;
  deadline timestamptz;
begin
  select t.name into selected_team_name from public.teams t
  where t.id = p_team_id and t.leader_id = auth.uid() for share;
  if not found then
    raise exception 'Only the team leader can submit a work' using errcode = '42501';
  end if;

  select submissions_close_at into strict deadline from game_jam_showcase.settings for share;
  if clock_timestamp() >= deadline then
    raise exception 'Submissions are closed' using errcode = '22023', detail = 'submissions_closed';
  end if;

  if p_download_url is null or p_download_url !~* '^https?://[^[:space:]]+$'
     or (p_cover_url is not null and p_cover_url !~* '^https?://[^[:space:]]+$')
     or coalesce(cardinality(p_screenshots), 0) = 0
     or exists (select 1 from unnest(p_screenshots) image where image is null or image !~* '^https?://[^[:space:]]+$') then
    raise exception 'Invalid download or image URL' using errcode = '22023';
  end if;

  insert into game_jam_showcase.projects (team_id, team_name, authors, title, description, download_url, cover_url, screenshots)
  values (p_team_id, selected_team_name, trim(p_authors), trim(p_title), trim(p_description), p_download_url, p_cover_url, p_screenshots)
  on conflict (team_id) do update set
    team_name = excluded.team_name, authors = excluded.authors,
    title = excluded.title, description = excluded.description,
    download_url = excluded.download_url, cover_url = excluded.cover_url, screenshots = excluded.screenshots
  returning id into project_id;
  return project_id;
end;
$$;

revoke all on function public.get_game_jam_showcase() from public;
revoke all on function public.cast_game_jam_vote(uuid, text, uuid) from public;
revoke all on function public.get_my_game_jam_work(uuid) from public, anon;
revoke all on function public.save_game_jam_work(uuid, text, text, text, text, text, text[]) from public, anon;
grant execute on function public.get_game_jam_showcase() to anon, authenticated;
grant execute on function public.cast_game_jam_vote(uuid, text, uuid) to anon, authenticated;
grant execute on function public.get_my_game_jam_work(uuid) to authenticated;
grant execute on function public.save_game_jam_work(uuid, text, text, text, text, text, text[]) to authenticated;
