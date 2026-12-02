create function public.list_archived_game_jam_works()
returns table (
  id uuid, title text, team_name text, authors text, published_at timestamptz,
  player_votes bigint, developer_votes bigint
) language plpgsql stable security definer set search_path = '' as $$
declare
  hide_votes boolean;
begin
  if not public.is_game_jam_admin() then
    raise exception 'Only the event administrator can read archived works' using errcode = '42501';
  end if;

  select game_jam_showcase.phase(statement_timestamp(), s.opens_at, s.closes_at) = 'open'
    into strict hide_votes from game_jam_showcase.settings s where s.singleton;

  return query
  select p.id, p.title, p.team_name, p.authors, p.published_at,
    case when not hide_votes then count(v.ballot_id) filter (where v.kind = 'player') end,
    case when not hide_votes then count(v.ballot_id) filter (where v.kind = 'developer') end
  from game_jam_showcase.projects p
  left join game_jam_showcase.votes v on v.project_id = p.id and not hide_votes
  where not p.published
  group by p.id
  order by p.published_at desc, p.id;
end;
$$;

revoke all on function public.list_archived_game_jam_works() from public, anon;
grant execute on function public.list_archived_game_jam_works() to authenticated;
