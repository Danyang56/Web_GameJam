CREATE FUNCTION public.set_game_jam_display_name()
RETURNS trigger LANGUAGE plpgsql SET search_path = ''
AS $$
BEGIN
  IF NULLIF(btrim(NEW.raw_user_meta_data->>'name'), '') IS NULL THEN
    NEW.raw_user_meta_data := COALESCE(NEW.raw_user_meta_data, '{}'::jsonb)
      || jsonb_build_object('name', '参赛者 ' || left(NEW.id::text, 8));
  END IF;
  RETURN NEW;
END;
$$;

CREATE TRIGGER game_jam_display_name
BEFORE INSERT ON auth.users
FOR EACH ROW EXECUTE FUNCTION public.set_game_jam_display_name();
