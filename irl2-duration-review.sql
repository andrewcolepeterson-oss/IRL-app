-- REVIEW DRAFT ONLY. Do not execute against production before staging tests.

-- Changes duration checks; existing completion and server-side XP logic remain unchanged.

BEGIN;

ALTER TABLE public.irl_secure_sessions DROP CONSTRAINT irl_secure_sessions_target_minutes_check, ADD CONSTRAINT irl_secure_sessions_target_minutes_check CHECK (target_minutes BETWEEN 1 AND 180);

ALTER TABLE public.irl_group_sessions DROP CONSTRAINT irl_group_supported_minutes;

CREATE OR REPLACE FUNCTION public.irl_start_secure(p_minutes integer)
 RETURNS irl_secure_sessions
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE r public.irl_secure_sessions;
BEGIN
 IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
 IF p_minutes IS NULL OR p_minutes NOT BETWEEN 1 AND 180 THEN RAISE EXCEPTION 'Invalid duration'; END IF;
 SELECT * INTO r FROM public.irl_secure_sessions WHERE user_id=auth.uid() AND ended_at IS NULL;
 IF FOUND THEN RETURN r; END IF;
 INSERT INTO public.irl_secure_sessions(user_id,target_minutes) VALUES(auth.uid(),p_minutes) RETURNING * INTO r;
 RETURN r;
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
 IF EXISTS(SELECT 1 FROM public.irl_secure_sessions s WHERE s.user_id=u AND s.ended_at IS NULL) THEN RAISE EXCEPTION 'Finish your active session first'; END IF;
 INSERT INTO public.irl_group_sessions(host_id,target_minutes) VALUES(u,p_minutes) RETURNING id INTO g;
 INSERT INTO public.irl_group_members(group_id,user_id,status,joined_at) VALUES(g,u,'joined',clock_timestamp());
 INSERT INTO public.irl_group_members(group_id,user_id) SELECT g,x.id FROM (SELECT DISTINCT unnest(p_friends) AS id) x;
 RETURN g;
END; $function$;

REVOKE ALL ON FUNCTION public.irl_start_secure(integer) FROM PUBLIC, anon;

REVOKE ALL ON FUNCTION public.irl_group_create(integer,uuid[]) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.irl_start_secure(integer) TO authenticated;

GRANT EXECUTE ON FUNCTION public.irl_group_create(integer,uuid[]) TO authenticated;

COMMIT;

-- After tests pass, set IRL_CUSTOM_DURATION_READY to true in the preview frontend.

