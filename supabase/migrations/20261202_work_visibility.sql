alter table game_jam_showcase.settings
  add column work_submissions_enabled boolean not null default true;

create or replace function game_jam_showcase.can_save_work(
  settings game_jam_showcase.settings, observed_at timestamptz, has_work boolean
) returns boolean language sql immutable set search_path = '' as $$
  select settings.work_submissions_enabled and (
    settings.submissions_close_at is null
    or observed_at < settings.submissions_close_at
    or (has_work and coalesce(observed_at >= settings.gallery_opens_at, false))
  );
$$;

create function public.get_game_jam_work_submissions_enabled()
returns boolean language sql stable security definer set search_path = '' as $$
  select s.work_submissions_enabled from game_jam_showcase.settings s where s.singleton;
$$;

revoke all on function public.get_game_jam_work_submissions_enabled() from public;
grant execute on function public.get_game_jam_work_submissions_enabled() to anon, authenticated;
