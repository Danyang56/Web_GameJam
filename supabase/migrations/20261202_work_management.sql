create function game_jam_showcase.can_save_work(
  settings game_jam_showcase.settings, observed_at timestamptz, has_work boolean
) returns boolean language sql immutable set search_path = '' as $$
  select settings.submissions_close_at is null
    or observed_at < settings.submissions_close_at
    or (has_work and coalesce(observed_at >= settings.gallery_opens_at, false));
$$;

create function public.save_game_jam_work(
  p_team_id uuid, p_title text, p_description text, p_authors text,
  p_download_url text, p_cover_url text, p_screenshots text[], p_project_id uuid
) returns uuid language plpgsql security definer set search_path = '' as $$
declare
  selected_team_name text;
  project_id uuid;
  project_published boolean;
  settings game_jam_showcase.settings%rowtype;
begin
  select t.name into selected_team_name from public.teams t
  where t.id = p_team_id and t.leader_id = auth.uid() for update;
  if not found then
    raise exception 'Only the team leader can submit a work' using errcode = '42501';
  end if;

  select p.id, p.published into project_id, project_published
  from game_jam_showcase.projects p where p.team_id = p_team_id;
  if project_id is distinct from p_project_id then
    raise exception 'Work has changed' using errcode = '22023', detail = 'work_changed';
  end if;

  select * into strict settings from game_jam_showcase.settings for share;
  if not game_jam_showcase.can_save_work(settings, clock_timestamp(), coalesce(project_published, false)) then
    raise exception 'Submissions are closed' using errcode = '22023', detail = 'submissions_closed';
  end if;

  if p_download_url is null or p_download_url !~* '^https?://[^[:space:]]+$'
     or (p_cover_url is not null and p_cover_url !~* '^https?://[^[:space:]]+$')
     or coalesce(cardinality(p_screenshots), 0) = 0
     or exists (select 1 from unnest(p_screenshots) image where image is null or image !~* '^https?://[^[:space:]]+$') then
    raise exception 'Invalid download or image URL' using errcode = '22023';
  end if;

  if project_id is null then
    insert into game_jam_showcase.projects (team_id, team_name, authors, title, description, download_url, cover_url, screenshots)
    values (p_team_id, selected_team_name, trim(p_authors), trim(p_title), trim(p_description), p_download_url, p_cover_url, p_screenshots)
    returning id into project_id;
  else
    update game_jam_showcase.projects p
    set team_name = selected_team_name, authors = trim(p_authors), title = trim(p_title),
        description = trim(p_description), download_url = p_download_url, cover_url = p_cover_url,
        screenshots = p_screenshots
    where p.id = project_id;
  end if;
  return project_id;
end;
$$;

-- Keep the previous frontend's API available for rollback.
create or replace function public.save_game_jam_work(
  p_team_id uuid, p_title text, p_description text, p_authors text,
  p_download_url text, p_cover_url text, p_screenshots text[]
) returns uuid language sql security definer set search_path = '' as $$
  select public.save_game_jam_work(
    p_team_id, p_title, p_description, p_authors, p_download_url, p_cover_url, p_screenshots,
    (select p.id from game_jam_showcase.projects p where p.team_id = p_team_id)
  );
$$;

create function public.withdraw_game_jam_work(p_team_id uuid, p_project_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform 1 from public.teams t
  where t.id = p_team_id and t.leader_id = auth.uid() for update;
  if not found then
    raise exception 'Only the team leader can withdraw a work' using errcode = '42501';
  end if;

  -- Serialize with voting. Keep the withdrawn project ID for existing ballots.
  perform 1 from game_jam_showcase.settings where singleton for update;
  update game_jam_showcase.projects p
  set published = false, team_id = null
  where p.id = p_project_id and p.team_id = p_team_id;
  if not found then
    raise exception 'Work has changed' using errcode = '22023', detail = 'work_changed';
  end if;
end;
$$;

create or replace function public.can_upload_game_jam_work_image(object_name text)
returns boolean language sql security definer set search_path = '' as $$
  select exists (
    select 1
    from public.teams t
    cross join game_jam_showcase.settings s
    left join game_jam_showcase.projects p on p.team_id = t.id and p.published
    where s.singleton
      and t.leader_id = auth.uid()
      and t.id::text = split_part(object_name, '/', 1)
      and object_name ~ '^[0-9a-f-]{36}/[0-9a-f-]{36}\.(jpg|png|webp)$'
      and game_jam_showcase.can_save_work(s, clock_timestamp(), p.id is not null)
  );
$$;

revoke all on function public.save_game_jam_work(uuid, text, text, text, text, text, text[], uuid) from public, anon;
revoke all on function public.withdraw_game_jam_work(uuid, uuid) from public, anon;
grant execute on function public.save_game_jam_work(uuid, text, text, text, text, text, text[], uuid) to authenticated;
grant execute on function public.withdraw_game_jam_work(uuid, uuid) to authenticated;
