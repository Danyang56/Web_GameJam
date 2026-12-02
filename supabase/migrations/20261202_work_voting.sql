alter table game_jam_showcase.settings add column test_voting_closes_at timestamptz;
alter table game_jam_showcase.votes
  add column voter_id uuid references auth.users(id) on delete set null,
  add column is_test boolean not null default false;
create index game_jam_showcase_votes_voter on game_jam_showcase.votes (voter_id, is_test);

create function game_jam_showcase.test_voting_open(settings game_jam_showcase.settings, observed_at timestamptz)
returns boolean language sql immutable set search_path = '' as $$
  select coalesce(
    game_jam_showcase.phase(observed_at, settings.opens_at, settings.closes_at) = 'scheduled'
    and observed_at >= settings.gallery_opens_at and observed_at < settings.test_voting_closes_at,
    false
  );
$$;

create or replace function public.get_game_jam_showcase()
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  settings game_jam_showcase.settings%rowtype;
  observed_at timestamptz;
  current_phase text;
  gallery_open boolean;
  voting_test boolean;
  projects jsonb := '[]';
  results jsonb;
  caller uuid := auth.uid();
  remaining integer;
  own_work uuid;
begin
  select * into strict settings from game_jam_showcase.settings for share;
  observed_at := clock_timestamp();
  voting_test := game_jam_showcase.test_voting_open(settings, observed_at);
  current_phase := case when voting_test then 'open'
    else game_jam_showcase.phase(observed_at, settings.opens_at, settings.closes_at) end;
  gallery_open := coalesce(observed_at >= settings.gallery_opens_at, false);

  if gallery_open then
    select coalesce(jsonb_agg(jsonb_build_object(
      'id', p.id, 'team_name', p.team_name, 'authors', p.authors, 'title', p.title,
      'description', p.description, 'download_url', p.download_url,
      'cover_url', p.cover_url, 'screenshots', p.screenshots
    ) order by p.published_at, p.id), '[]'::jsonb)
    into projects from game_jam_showcase.projects p where p.published;
  end if;

  if current_phase = 'open' and caller is not null then
    select greatest(3 - count(*), 0) into remaining from game_jam_showcase.votes v
    where v.voter_id = caller and v.is_test = voting_test;
    select p.id into own_work
    from public.profiles u join game_jam_showcase.projects p on p.team_id = u.team_id and p.published
    where u.id = caller;
  end if;

  if current_phase = 'closed' then
    select coalesce(jsonb_agg(to_jsonb(t) - 'published_at' order by t.published_at, t.project_id), '[]'::jsonb)
    into results from (
      select p.id as project_id, p.published_at,
        count(v.ballot_id) filter (where v.kind = 'player') as player_votes,
        count(v.ballot_id) filter (where v.kind = 'developer') as developer_votes
      from game_jam_showcase.projects p
      left join game_jam_showcase.votes v on v.project_id = p.id and not v.is_test
      where p.published
      group by p.id
    ) t;
  end if;

  return jsonb_build_object(
    'phase', current_phase, 'opens_at', settings.opens_at,
    'closes_at', case when voting_test then least(settings.test_voting_closes_at, settings.opens_at) else settings.closes_at end,
    'gallery_open', gallery_open, 'gallery_opens_at', settings.gallery_opens_at,
    'server_time', observed_at, 'projects', projects, 'results', results,
    'voting_test', voting_test, 'remaining_votes', remaining, 'own_project_id', own_work
  );
end;
$$;

create function public.cast_game_jam_vote(p_project_id uuid, p_ballot_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  caller uuid := auth.uid();
  settings game_jam_showcase.settings%rowtype;
  observed_at timestamptz;
  current_phase text;
  voting_test boolean;
  voter_team uuid;
  entry_team uuid;
  remaining integer;
begin
  if caller is null then
    raise exception 'Sign in to vote' using errcode = '42501';
  end if;
  if p_ballot_id is null or p_project_id is null then
    raise exception 'Invalid ballot' using errcode = '22023';
  end if;

  perform pg_advisory_xact_lock(hashtextextended('game-jam-voter:' || caller::text, 0));
  select * into strict settings from game_jam_showcase.settings for share;
  observed_at := clock_timestamp();
  voting_test := game_jam_showcase.test_voting_open(settings, observed_at);
  current_phase := case when voting_test then 'open'
    else game_jam_showcase.phase(observed_at, settings.opens_at, settings.closes_at) end;
  if current_phase = 'open' then
    select greatest(3 - count(*), 0) into remaining from game_jam_showcase.votes v
    where v.voter_id = caller and v.is_test = voting_test;
  end if;

  if exists (
    select 1 from game_jam_showcase.votes
    where ballot_id = p_ballot_id and project_id = p_project_id and voter_id = caller
  ) then
    return jsonb_build_object('status', 'already_recorded', 'remaining', remaining);
  end if;
  if current_phase <> 'open' then
    return jsonb_build_object('status', current_phase, 'remaining', null);
  end if;

  select p.team_id into entry_team from game_jam_showcase.projects p
  where p.id = p_project_id and p.published;
  if not found then
    return jsonb_build_object('status', 'unavailable', 'remaining', remaining);
  end if;
  select p.team_id into voter_team from public.profiles p where p.id = caller for share;
  if voter_team is not null and voter_team = entry_team then
    return jsonb_build_object('status', 'own_work', 'remaining', remaining);
  end if;
  if remaining = 0 then
    return jsonb_build_object('status', 'quota_used', 'remaining', 0);
  end if;

  insert into game_jam_showcase.votes (ballot_id, project_id, kind, cast_at, voter_id, is_test)
  values (p_ballot_id, p_project_id, case when voter_team is null then 'player' else 'developer' end,
          observed_at, caller, voting_test)
  on conflict do nothing;
  if not found then
    return jsonb_build_object('status', 'unavailable', 'remaining', remaining);
  end if;
  return jsonb_build_object('status', 'recorded', 'remaining', remaining - 1);
end;
$$;

-- Previous clients still use the same authorization and quota.
create or replace function public.cast_game_jam_vote(p_project_id uuid, p_kind text, p_ballot_id uuid)
returns text language sql security definer set search_path = '' as $$
  select case result->>'status' when 'quota_used' then 'unavailable' when 'own_work' then 'unavailable'
    else result->>'status' end
  from public.cast_game_jam_vote(p_project_id, p_ballot_id) as result;
$$;

revoke all on function public.cast_game_jam_vote(uuid, text, uuid) from anon;
revoke all on function public.cast_game_jam_vote(uuid, uuid) from public, anon;
grant execute on function public.cast_game_jam_vote(uuid, uuid) to authenticated;

-- Keep both sets of ballots available to event administrators.
create function public.list_archived_game_jam_work_counts()
returns table (
  id uuid, title text, team_name text, authors text, published_at timestamptz,
  player_votes bigint, developer_votes bigint, test_player_votes bigint, test_developer_votes bigint
) language plpgsql stable security definer set search_path = '' as $$
declare
  hide_votes boolean;
begin
  if not public.is_game_jam_admin() then
    raise exception 'Only the event administrator can read archived works' using errcode = '42501';
  end if;

  select game_jam_showcase.phase(statement_timestamp(), s.opens_at, s.closes_at) = 'open'
      or game_jam_showcase.test_voting_open(s, statement_timestamp())
    into strict hide_votes from game_jam_showcase.settings s where s.singleton;

  return query
  select p.id, p.title, p.team_name, p.authors, p.published_at,
    case when not hide_votes then count(v.ballot_id) filter (where not v.is_test and v.kind = 'player') end,
    case when not hide_votes then count(v.ballot_id) filter (where not v.is_test and v.kind = 'developer') end,
    case when not hide_votes then count(v.ballot_id) filter (where v.is_test and v.kind = 'player') end,
    case when not hide_votes then count(v.ballot_id) filter (where v.is_test and v.kind = 'developer') end
  from game_jam_showcase.projects p
  left join game_jam_showcase.votes v on v.project_id = p.id and not hide_votes
  where not p.published
  group by p.id
  order by p.published_at desc, p.id;
end;
$$;

-- Previous clients also keep test ballots separate and respect the display window.
create or replace function public.list_archived_game_jam_works()
returns table (
  id uuid, title text, team_name text, authors text, published_at timestamptz,
  player_votes bigint, developer_votes bigint
) language sql stable security definer set search_path = '' as $$
  select w.id, w.title, w.team_name, w.authors, w.published_at, w.player_votes, w.developer_votes
  from public.list_archived_game_jam_work_counts() w;
$$;

revoke all on function public.list_archived_game_jam_work_counts() from public, anon;
grant execute on function public.list_archived_game_jam_work_counts() to authenticated;
