CREATE OR REPLACE FUNCTION public.irl_group_list()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
 SELECT COALESCE(jsonb_agg(jsonb_build_object(
   'id',g.id,'host_id',g.host_id,'target_minutes',g.target_minutes,'status',g.status,
   'created_at',g.created_at,'started_at',g.started_at,'ended_at',g.ended_at,'my_status',me.status,
   'members',(SELECT COALESCE(jsonb_agg(jsonb_build_object('user_id',m.user_id,'status',m.status,'xp',m.xp,'username',p.username,'display_name',p.display_name) ORDER BY (m.user_id=g.host_id) DESC,p.username),'[]'::jsonb)
     FROM public.irl_group_members m JOIN public.profiles p ON p.id=m.user_id
     WHERE m.group_id=g.id AND NOT irl2_private.is_blocked(auth.uid(),m.user_id) AND (m.user_id=auth.uid() OR m.user_id=g.host_id OR me.status IN ('joined','completed'))),
   'my_session_id',(SELECT s.id FROM public.irl_secure_sessions s WHERE s.group_id=g.id AND s.user_id=auth.uid())
 ) ORDER BY g.created_at DESC),'[]'::jsonb)
 FROM public.irl_group_sessions g JOIN public.irl_group_members me ON me.group_id=g.id AND me.user_id=auth.uid()
 WHERE auth.uid() IS NOT NULL AND NOT irl2_private.is_blocked(auth.uid(),g.host_id) AND me.status IN ('invited','joined','completed','left')
 AND (g.status IN ('waiting','active') OR g.ended_at>=now()-interval '7 days');
$function$;

CREATE OR REPLACE FUNCTION public.irl_group_start(p_group uuid)
 RETURNS timestamp with time zone
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE u uuid := auth.uid(); g public.irl_group_sessions; t timestamptz;
BEGIN
 IF u IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
 SELECT * INTO g FROM public.irl_group_sessions WHERE id=p_group AND host_id=u FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Lobby unavailable'; END IF;
 IF g.status='active' THEN RETURN g.started_at; END IF;
 IF g.status<>'waiting' THEN RAISE EXCEPTION 'Lobby unavailable'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.irl_group_members m WHERE m.group_id=g.id AND m.user_id<>u AND m.status='joined') THEN RAISE EXCEPTION 'Wait for a friend to join'; END IF;
 IF EXISTS(SELECT 1 FROM public.irl_group_members m WHERE m.group_id=g.id AND m.status='joined' AND m.user_id<>u AND NOT EXISTS(
   SELECT 1 FROM public.irl_friend_requests f WHERE f.status='accepted' AND ((f.sender=u AND f.recipient=m.user_id) OR (f.recipient=u AND f.sender=m.user_id))
 )) THEN RAISE EXCEPTION 'A participant is no longer your friend; recreate the lobby'; END IF;
 IF EXISTS(SELECT 1 FROM public.irl_group_members a JOIN public.irl_group_members b ON a.group_id=b.group_id AND a.user_id<>b.user_id WHERE a.group_id=g.id AND a.status='joined' AND b.status='joined' AND irl2_private.is_blocked(a.user_id,b.user_id)) THEN RAISE EXCEPTION 'A participant is unavailable; recreate the lobby'; END IF;
 IF EXISTS(SELECT 1 FROM public.irl_group_members m JOIN public.irl_secure_sessions s ON s.user_id=m.user_id AND s.ended_at IS NULL WHERE m.group_id=g.id AND m.status='joined') THEN RAISE EXCEPTION 'A participant already has an active session'; END IF;
 t:=clock_timestamp();
 INSERT INTO public.irl_secure_sessions(user_id,target_minutes,started_at,group_id)
 SELECT m.user_id,g.target_minutes,t,g.id FROM public.irl_group_members m WHERE m.group_id=g.id AND m.status='joined' ORDER BY m.user_id;
 UPDATE public.irl_group_members SET status='declined' WHERE group_id=g.id AND status='invited';
 UPDATE public.irl_group_sessions SET status='active',started_at=t WHERE id=g.id;
 RETURN t;
END; $function$;

CREATE OR REPLACE FUNCTION public.irl_group_create(p_minutes integer, p_friends uuid[])
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE u uuid := auth.uid(); g uuid;
BEGIN
 IF u IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
 IF p_minutes IS NULL OR p_minutes NOT BETWEEN 1 AND 180 THEN RAISE EXCEPTION 'Invalid duration'; END IF;
 IF p_friends IS NULL OR cardinality(p_friends) NOT BETWEEN 1 AND 7 THEN RAISE EXCEPTION 'Choose 1 to 7 friends'; END IF;
 IF EXISTS(SELECT 1 FROM unnest(p_friends) AS x(id) WHERE x.id IS NULL OR x.id=u OR NOT EXISTS(
   SELECT 1 FROM public.irl_friend_requests f WHERE f.status='accepted'
   AND ((f.sender=u AND f.recipient=x.id) OR (f.recipient=u AND f.sender=x.id))
 )) THEN RAISE EXCEPTION 'Only accepted friends can be invited'; END IF;
 IF EXISTS(SELECT 1 FROM unnest(p_friends) a JOIN unnest(p_friends) b ON a<>b WHERE irl2_private.is_blocked(a,b)) THEN RAISE EXCEPTION 'A participant is unavailable'; END IF;
 IF EXISTS(SELECT 1 FROM public.irl_secure_sessions s WHERE s.user_id=u AND s.ended_at IS NULL) THEN RAISE EXCEPTION 'Finish your active session first'; END IF;
 INSERT INTO public.irl_group_sessions(host_id,target_minutes) VALUES(u,p_minutes) RETURNING id INTO g;
 INSERT INTO public.irl_group_members(group_id,user_id,status,joined_at) VALUES(g,u,'joined',clock_timestamp());
 INSERT INTO public.irl_group_members(group_id,user_id) SELECT g,x.id FROM (SELECT DISTINCT unnest(p_friends) AS id) x;
 RETURN g;
END; $function$;