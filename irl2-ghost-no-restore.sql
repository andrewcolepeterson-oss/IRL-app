CREATE OR REPLACE FUNCTION irl2_private.social(p_action text, p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare u uuid:=auth.uid(); f uuid; sid uuid; s public.irl_secure_sessions; v uuid[]; act text; area text; nm text; result jsonb; c jsonb;
begin
 if u is null or not exists(select 1 from public.profiles where id=u) then raise exception 'Not authenticated'; end if;
 p_payload:=coalesce(p_payload,'{}'::jsonb);
 if p_action='list' then
   result:=irl2_private.social_core('list',p_payload);
   -- Filter blocked peers from shared circle rosters as well as direct friendship-dependent views.
   select coalesce(jsonb_agg(jsonb_set(x,'{members}',(select coalesce(jsonb_agg(m),'[]'::jsonb) from jsonb_array_elements(x->'members') m where not irl2_private.is_blocked(u,(m->>'id')::uuid)))),'[]'::jsonb) into c from jsonb_array_elements(result->'circles') x;
   return result||jsonb_build_object('circles',c,
    'map_posts',coalesce((select jsonb_agg(jsonb_build_object('user_id',a.user_id,'activity',a.activity,'area',a.area,'author',coalesce(p.display_name,p.username),'avatar',coalesce((select mp.avatar from irl2_private.map_preferences mp where mp.user_id=a.user_id),'initials'),'visible_at',case when a.user_id=u then a.visible_at else null end,'expires_at',case when a.user_id=u then a.expires_at else null end)) from irl2_private.map_posts a join public.profiles p on p.id=a.user_id where a.expires_at>now() and exists(select 1 from irl2_private.map_preferences mp where mp.user_id=a.user_id and not mp.ghost) and (a.user_id=u or (a.visible_at<=now() and u=any(a.viewers) and irl2_private.friends(a.user_id,u)))),'[]'::jsonb),
    'blocks',coalesce((select jsonb_agg(jsonb_build_object('id',b.blocked,'name',coalesce(p.display_name,p.username))) from irl2_private.blocks b join public.profiles p on p.id=b.blocked where b.blocker=u),'[]'::jsonb),
    'deletion_requested',exists(select 1 from irl2_private.deletion_requests d where d.user_id=u),'map_preferences',coalesce((select jsonb_build_object('ghost',mp.ghost,'avatar',mp.avatar) from irl2_private.map_preferences mp where mp.user_id=u),jsonb_build_object('ghost',true,'avatar','initials')));
 elsif p_action='map_preferences' then
   if coalesce(p_payload->>'avatar','initials') not in ('initials','🌲','🌊','🏔️','⚡','🌙','☀️','🪐','🎧') then raise exception 'Choose an avatar'; end if;
   if not exists(select 1 from irl2_private.map_preferences where user_id=u) then delete from irl2_private.map_posts where user_id=u; end if;
   insert into irl2_private.map_preferences(user_id,ghost,avatar) values(u,coalesce((p_payload->>'ghost')::boolean,true),coalesce(p_payload->>'avatar','initials')) on conflict(user_id) do update set ghost=excluded.ghost,avatar=excluded.avatar;
   if coalesce((p_payload->>'ghost')::boolean,true) then delete from irl2_private.map_posts where user_id=u; end if;
   return '{}'::jsonb;
 elsif p_action='map_share' then
   if not exists(select 1 from irl2_private.map_preferences mp where mp.user_id=u and not mp.ghost) then raise exception 'Turn off Ghost Mode to share'; end if;
   sid:=(p_payload->>'session_id')::uuid;
   select * into s from public.irl_secure_sessions where id=sid and user_id=u and completed and ended_at>now()-interval '24 hours';
   if not found then raise exception 'Choose a completed session from the last 24 hours'; end if;
   act:=p_payload->>'activity';area:=p_payload->>'area';
   if act is null or act not in ('Soccer','Skiing','Golf','Studying','Exercise','Outdoors','Hangout','Other','Walking','Running','Cycling','Traveling') or area is null or area not in ('Mountains','Waterfront','Green spaces','Sports','Indoors','Other') then raise exception 'Choose an activity and area type'; end if;
   select coalesce(array_agg(distinct x::uuid),'{}'::uuid[]) into v from jsonb_array_elements_text(coalesce(p_payload->'viewers','[]'::jsonb)) t(x);
   if cardinality(v) not between 1 and 7 or exists(select 1 from unnest(v) t(x) where not irl2_private.friends(x,u)) then raise exception 'Choose one to seven accepted friends'; end if;
   -- No place names, coordinates, addresses, device location, or exact timestamps disclosed to friends.
   insert into irl2_private.map_posts(user_id,session_id,activity,area,viewers,visible_at,expires_at)
   values(u,sid,act,area,v,greatest(now(),s.ended_at+interval '1 hour'),greatest(now(),s.ended_at+interval '1 hour')+interval '24 hours')
   on conflict(user_id) do update set session_id=excluded.session_id,activity=excluded.activity,area=excluded.area,viewers=excluded.viewers,visible_at=excluded.visible_at,expires_at=excluded.expires_at,created_at=now();
   return '{}'::jsonb;
 elsif p_action='map_clear' then delete from irl2_private.map_posts where user_id=u; return '{}'::jsonb;
 elsif p_action in ('block','unblock','report_account') then
   f:=(p_payload->>'friend_id')::uuid;
   if f is null or f=u or not exists(select 1 from public.profiles where id=f) then raise exception 'Account unavailable'; end if;
   if p_action='block' then
     insert into irl2_private.blocks(blocker,blocked) values(u,f) on conflict do nothing;
     delete from public.irl_friend_requests where (sender=u and recipient=f) or (sender=f and recipient=u);
     delete from irl2_private.members m using irl2_private.circles g where m.circle_id=g.id and ((g.owner_id=u and m.user_id=f) or (g.owner_id=f and m.user_id=u));
     update public.irl_group_members m set status=case when m.status='invited' then 'declined' else 'left' end
       from public.irl_group_sessions g where g.id=m.group_id and g.status='waiting' and m.status in ('joined','invited') and ((g.host_id=u and m.user_id=f) or (g.host_id=f and m.user_id=u));
     update irl2_private.map_posts set viewers=array_remove(viewers,f) where user_id=u and f=any(viewers) and cardinality(viewers)>1;
     delete from irl2_private.map_posts where user_id=u and viewers=array[f];
   elsif p_action='unblock' then delete from irl2_private.blocks where blocker=u and blocked=f;
   else
     nm:=trim(coalesce(p_payload->>'reason',''));
     if char_length(nm) not between 1 and 200 then raise exception 'Enter a reason'; end if;
     insert into irl2_private.account_reports(reporter,subject,reason) values(u,f,nm) on conflict(reporter,subject) do nothing;
   end if;
   return '{}'::jsonb;
 elsif p_action='request_deletion' then
   update irl2_private.map_preferences set ghost=true where user_id=u;
   insert into irl2_private.deletion_requests(user_id) values(u) on conflict do nothing;
   delete from irl2_private.map_posts where user_id=u;
   update irl2_private.activities set shared=false where user_id=u;
   update irl2_private.memories set circle_id=null where user_id=u;
   update public.irl_feed_preferences set sharing_enabled=false where user_id=u;
   return '{}'::jsonb;
 elsif p_action='cancel_deletion' then delete from irl2_private.deletion_requests where user_id=u; return '{}'::jsonb;
 elsif p_action='save_memory' then
   if p_payload->>'image' is null or char_length(p_payload->>'image')>350000 then raise exception 'Invalid image'; end if;
   if substring(decode(p_payload->>'image','base64') from 1 for 3)<>decode('ffd8ff','hex') then raise exception 'Choose a JPEG'; end if;
   return irl2_private.social_core(p_action,p_payload);
 else return irl2_private.social_core(p_action,p_payload);
 end if;
end $function$
