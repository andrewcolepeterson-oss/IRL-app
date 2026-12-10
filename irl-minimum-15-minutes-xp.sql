CREATE OR REPLACE FUNCTION public.irl_finish_secure(p_id uuid, p_cancel boolean)
 RETURNS irl_secure_sessions
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE r public.irl_secure_sessions; gid uuid; t timestamptz;
BEGIN
 IF auth.uid() IS NULL OR p_cancel IS NULL THEN RAISE EXCEPTION 'Invalid request'; END IF;
 SELECT s.group_id INTO gid FROM public.irl_secure_sessions s WHERE s.id=p_id AND s.user_id=auth.uid();
 IF NOT FOUND THEN RAISE EXCEPTION 'Session not found'; END IF;
 IF gid IS NOT NULL THEN PERFORM 1 FROM public.irl_group_sessions g WHERE g.id=gid FOR UPDATE; END IF;
 SELECT * INTO r FROM public.irl_secure_sessions WHERE id=p_id AND user_id=auth.uid() FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Session not found'; END IF;
 IF r.ended_at IS NOT NULL THEN RETURN r; END IF;
 t:=clock_timestamp();
 IF NOT p_cancel AND t<r.started_at+make_interval(mins=>r.target_minutes) THEN RAISE EXCEPTION 'Timer not finished'; END IF;
 UPDATE public.irl_secure_sessions SET ended_at=t,completed=NOT p_cancel,xp=CASE WHEN p_cancel OR target_minutes<15 THEN 0 ELSE target_minutes+10 END WHERE id=r.id RETURNING * INTO r;
 IF r.group_id IS NOT NULL THEN
   UPDATE public.irl_group_members SET status=CASE WHEN r.completed THEN 'completed' ELSE 'left' END,
     completed_at=CASE WHEN r.completed THEN t ELSE NULL END,xp=r.xp WHERE group_id=r.group_id AND user_id=r.user_id;
   IF NOT EXISTS(SELECT 1 FROM public.irl_group_members m WHERE m.group_id=r.group_id AND m.status='joined') THEN
     UPDATE public.irl_group_sessions SET status=CASE WHEN EXISTS(SELECT 1 FROM public.irl_group_members m WHERE m.group_id=r.group_id AND m.status='completed') THEN 'completed' ELSE 'cancelled' END,ended_at=t WHERE id=r.group_id AND status='active';
   END IF;
 END IF;
 RETURN r;
END; $function$
