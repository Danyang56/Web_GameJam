BEGIN;

CREATE TABLE public.game_jam_admins (
  user_id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE
);
ALTER TABLE public.game_jam_admins ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.game_jam_admins FROM anon, authenticated;

CREATE FUNCTION public.is_game_jam_admin()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM public.game_jam_admins WHERE user_id = auth.uid())
$$;
REVOKE ALL ON FUNCTION public.is_game_jam_admin() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.is_game_jam_admin() TO authenticated;

CREATE TABLE public.game_jam_schedule (
  id boolean PRIMARY KEY DEFAULT true CHECK (id),
  opens_at timestamptz NOT NULL,
  closes_at timestamptz NOT NULL CHECK (closes_at > opens_at)
);
INSERT INTO public.game_jam_schedule (opens_at, closes_at)
VALUES ('2026-12-05 00:00:00+08', '2026-12-13 20:00:00+08');
ALTER TABLE public.game_jam_schedule ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.game_jam_schedule FROM anon, authenticated;

CREATE FUNCTION public.get_game_jam_window()
RETURNS TABLE (opens_at timestamptz, closes_at timestamptz)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$ SELECT opens_at, closes_at FROM public.game_jam_schedule WHERE id $$;
REVOKE ALL ON FUNCTION public.get_game_jam_window() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_game_jam_window() TO anon, authenticated;

CREATE FUNCTION public.require_game_jam_open()
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.game_jam_schedule
    WHERE id AND statement_timestamp() >= opens_at AND statement_timestamp() < closes_at
  ) THEN RAISE EXCEPTION '当前不在报名与组队开放时间内'; END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.require_game_jam_open() FROM PUBLIC;

CREATE FUNCTION public.check_game_jam_signup()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  -- Dashboard invitations can provision staff accounts before registration.
  IF NEW.invited_at IS NULL THEN PERFORM public.require_game_jam_open(); END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER game_jam_signup_window BEFORE INSERT ON auth.users
FOR EACH ROW EXECUTE FUNCTION public.check_game_jam_signup();

ALTER TABLE public.profiles ALTER COLUMN password_changed SET DEFAULT true;
ALTER TABLE public.teams ADD COLUMN pending_joins uuid[] NOT NULL DEFAULT '{}';
ALTER TABLE public.teams ADD COLUMN likes integer NOT NULL DEFAULT 0;
ALTER TABLE public.teams ALTER COLUMN max_size DROP DEFAULT;
UPDATE public.teams SET max_size = NULL, locked = false;

DROP POLICY profiles_select ON public.profiles;
DROP POLICY profiles_update_own ON public.profiles;
DROP POLICY profiles_insert_own ON public.profiles;
CREATE POLICY profiles_select_allowed ON public.profiles FOR SELECT TO authenticated
  USING (id = auth.uid() OR (SELECT public.is_game_jam_admin()));
CREATE POLICY profiles_update_allowed ON public.profiles FOR UPDATE TO authenticated
  USING (id = auth.uid() OR (SELECT public.is_game_jam_admin()))
  WITH CHECK (id = auth.uid() OR (SELECT public.is_game_jam_admin()));
REVOKE ALL ON public.profiles FROM anon, authenticated;
GRANT SELECT, UPDATE ON public.profiles TO authenticated;

CREATE FUNCTION public.guard_game_jam_profile()
RETURNS trigger LANGUAGE plpgsql SET search_path = ''
AS $$
BEGIN
  IF current_user = 'authenticated' AND NOT public.is_game_jam_admin()
     AND (NEW.id, NEW.email, NEW.team_id, NEW.approved, NEW.checked_in, NEW.admin_notes, NEW.created_at)
       IS DISTINCT FROM (OLD.id, OLD.email, OLD.team_id, OLD.approved, OLD.checked_in, OLD.admin_notes, OLD.created_at)
  THEN RAISE EXCEPTION '此报名字段仅管理员或组队流程可更新'; END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER game_jam_protected_profile BEFORE UPDATE ON public.profiles
FOR EACH ROW EXECUTE FUNCTION public.guard_game_jam_profile();

DROP POLICY teams_select ON public.teams;
DROP POLICY teams_insert ON public.teams;
DROP POLICY teams_update_leader ON public.teams;
CREATE POLICY teams_admin_select ON public.teams FOR SELECT TO authenticated
  USING ((SELECT public.is_game_jam_admin()));
CREATE POLICY teams_admin_delete ON public.teams FOR DELETE TO authenticated
  USING ((SELECT public.is_game_jam_admin()));
REVOKE ALL ON public.teams FROM anon, authenticated;
GRANT SELECT, DELETE ON public.teams TO authenticated;

CREATE VIEW public.game_jam_team_directory AS
SELECT t.id, t.name, t.leader_id, t.avatar, t.project_idea, t.created_at,
       CASE WHEN t.leader_id = auth.uid() THEN t.contact_email END AS contact_email,
       CASE WHEN t.leader_id = auth.uid() THEN t.pending_joins
            WHEN auth.uid() = ANY(t.pending_joins) THEN ARRAY[auth.uid()]
            ELSE ARRAY[]::uuid[] END AS pending_joins,
       (SELECT count(*) FROM public.profiles AS p WHERE p.team_id = t.id) AS member_count
FROM public.teams AS t;
REVOKE ALL ON public.game_jam_team_directory FROM anon, authenticated;
GRANT SELECT ON public.game_jam_team_directory TO anon, authenticated;

CREATE VIEW public.game_jam_participant_directory AS
SELECT p.id, p.name, p.role, p.avatar, p.bio, p.team_id, p.looking_for_team, p.created_at
FROM public.profiles AS p
JOIN auth.users AS u ON u.id = p.id
WHERE u.email_confirmed_at IS NOT NULL;
REVOKE ALL ON public.game_jam_participant_directory FROM anon, authenticated;
GRANT SELECT ON public.game_jam_participant_directory TO authenticated;

CREATE FUNCTION public.save_game_jam_team(
  p_team_id uuid, p_name text, p_contact text, p_project_idea text
) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  caller uuid := auth.uid();
  saved_team_id uuid;
  current_team uuid;
BEGIN
  IF caller IS NULL THEN RAISE EXCEPTION '请先登录'; END IF;
  PERFORM public.require_game_jam_open();
  IF coalesce(length(btrim(p_name)), 0) NOT BETWEEN 1 AND 80
     OR coalesce(length(btrim(p_contact)), 0) NOT BETWEEN 1 AND 200
     OR coalesce(length(p_project_idea), 0) > 1000
  THEN RAISE EXCEPTION '请填写有效的队名和队长联系方式'; END IF;

  IF p_team_id IS NULL THEN
    SELECT p.team_id INTO current_team FROM public.profiles AS p WHERE p.id = caller FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION '请先完成报名'; END IF;
    IF current_team IS NOT NULL THEN RAISE EXCEPTION '你已经加入了一支队伍'; END IF;
    INSERT INTO public.teams (name, leader_id, contact_email, project_idea)
    VALUES (btrim(p_name), caller, btrim(p_contact), nullif(btrim(p_project_idea), ''))
    RETURNING id INTO saved_team_id;
    UPDATE public.profiles SET team_id = saved_team_id, looking_for_team = false WHERE id = caller;
  ELSE
    UPDATE public.teams SET name = btrim(p_name), contact_email = btrim(p_contact),
                           project_idea = nullif(btrim(p_project_idea), '')
      WHERE id = p_team_id AND leader_id = caller RETURNING id INTO saved_team_id;
    IF NOT FOUND THEN RAISE EXCEPTION '只有队长可以修改队伍'; END IF;
  END IF;
  RETURN saved_team_id;
END;
$$;

CREATE FUNCTION public.update_game_jam_join_request(p_team_id uuid, p_action text, p_user_id uuid DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  caller uuid := auth.uid();
  target_user uuid;
  team public.teams%ROWTYPE;
BEGIN
  IF caller IS NULL THEN RAISE EXCEPTION '请先登录'; END IF;
  PERFORM public.require_game_jam_open();
  SELECT * INTO team FROM public.teams WHERE id = p_team_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION '队伍不存在'; END IF;
  IF p_action IN ('request', 'cancel') THEN
    target_user := caller;
  ELSIF p_action IN ('approve', 'reject', 'kick') AND team.leader_id = caller
        AND p_user_id IS NOT NULL AND p_user_id <> caller THEN
    target_user := p_user_id;
  ELSE
    RAISE EXCEPTION '只有队长可以处理其他成员的申请';
  END IF;

  IF p_action = 'request' THEN
    IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = caller AND team_id IS NULL)
      THEN RAISE EXCEPTION '请先完成报名并退出当前队伍'; END IF;
    IF NOT (caller = ANY(team.pending_joins)) THEN
      UPDATE public.teams SET pending_joins = array_append(pending_joins, caller) WHERE id = p_team_id;
    END IF;
    RETURN;
  ELSIF p_action = 'approve' THEN
    IF NOT (target_user = ANY(team.pending_joins)) THEN RAISE EXCEPTION '未找到这条入队申请'; END IF;
    UPDATE public.profiles SET team_id = p_team_id, looking_for_team = false
      WHERE id = target_user AND team_id IS NULL;
    IF NOT FOUND THEN RAISE EXCEPTION '该参赛者已加入其他队伍'; END IF;
  ELSIF p_action = 'kick' THEN
    UPDATE public.profiles SET team_id = NULL WHERE id = target_user AND team_id = p_team_id;
  END IF;
  UPDATE public.teams SET pending_joins = array_remove(pending_joins, target_user) WHERE id = p_team_id;
END;
$$;

-- Keep the original leave flow. Close its write window with the same schedule.
ALTER FUNCTION public.leave_team(uuid) RENAME TO leave_team_internal;
REVOKE ALL ON FUNCTION public.leave_team_internal(uuid) FROM PUBLIC, anon, authenticated;
CREATE FUNCTION public.leave_team(p_team_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM public.require_game_jam_open();
  PERFORM 1 FROM public.teams WHERE id = p_team_id FOR UPDATE;
  PERFORM public.leave_team_internal(p_team_id);
END;
$$;

REVOKE ALL ON FUNCTION public.save_game_jam_team(uuid, text, text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.update_game_jam_join_request(uuid, text, uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.leave_team(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.save_game_jam_team(uuid, text, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.update_game_jam_join_request(uuid, text, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.leave_team(uuid) TO authenticated;

-- This event uses the original browse, request and approval workflow.
REVOKE EXECUTE ON FUNCTION public.invite_to_team(uuid, uuid, text) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.respond_to_invite(uuid, boolean) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.cancel_invite(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON public.team_invitations, public.admin_config, public.submissions, public.redeem_codes FROM anon, authenticated;

DROP POLICY announcements_select ON public.announcements;
DROP POLICY announcements_manage ON public.announcements;
CREATE POLICY announcements_active ON public.announcements FOR SELECT USING (active);
CREATE POLICY announcements_admin ON public.announcements FOR ALL TO authenticated
  USING ((SELECT public.is_game_jam_admin())) WITH CHECK ((SELECT public.is_game_jam_admin()));
GRANT SELECT ON public.announcements TO anon;
GRANT SELECT, INSERT, UPDATE ON public.announcements TO authenticated;

-- The original Realtime client listens to these two base tables. Directory
-- refresh also polls because underlying RLS can hide a changed row.
ALTER PUBLICATION supabase_realtime ADD TABLE public.profiles, public.teams, public.announcements;
COMMIT;
