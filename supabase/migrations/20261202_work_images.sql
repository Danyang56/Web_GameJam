insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('game-jam-work-images', 'game-jam-work-images', true, 5242880,
        array['image/jpeg', 'image/png', 'image/webp']);

create function public.can_upload_game_jam_work_image(object_name text)
returns boolean language sql security definer set search_path = '' as $$
  select exists (
    select 1
    from public.teams t
    cross join game_jam_showcase.settings s
    where s.singleton
      and t.leader_id = auth.uid()
      and t.id::text = split_part(object_name, '/', 1)
      and object_name ~ '^[0-9a-f-]{36}/[0-9a-f-]{36}\.(jpg|png|webp)$'
      and (s.submissions_close_at is null or clock_timestamp() < s.submissions_close_at)
  );
$$;

revoke all on function public.can_upload_game_jam_work_image(text) from public, anon;
grant execute on function public.can_upload_game_jam_work_image(text) to authenticated;

create policy "Captains upload Game Jam work images"
on storage.objects for insert to authenticated
with check (
  bucket_id = 'game-jam-work-images'
  and public.can_upload_game_jam_work_image(name)
);
