UPDATE public.game_jam_schedule
SET opens_at = LEAST(opens_at, '2026-12-01 00:00:00+08'::timestamptz)
WHERE id;
