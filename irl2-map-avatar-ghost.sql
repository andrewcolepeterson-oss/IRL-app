-- Default-private map preferences and activity vocabulary. Existing updates are hidden until the owner opts in again.
create table irl2_private.map_preferences(user_id uuid primary key references public.profiles(id) on delete cascade,ghost boolean not null default true,avatar text not null default 'initials' check(avatar in ('initials','🌲','🌊','🏔️','⚡','🌙','☀️','🪐','🎧')));
alter table irl2_private.map_preferences enable row level security;
revoke all on irl2_private.map_preferences from public,anon,authenticated;
alter table irl2_private.activities drop constraint activities_activity_check, add constraint activities_activity_check check(activity in ('Soccer','Skiing','Golf','Studying','Exercise','Outdoors','Hangout','Other','Walking','Running','Cycling','Traveling'));
alter table irl2_private.map_posts drop constraint map_posts_activity_check, add constraint map_posts_activity_check check(activity in ('Soccer','Skiing','Golf','Studying','Exercise','Outdoors','Hangout','Other','Walking','Running','Cycling','Traveling'));
CREATE OR REPLACE FUNCTION irl2_private.social_core(p_action text, p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare u uuid:=auth.uid(); c uuid; f uuid; sid uuid; mid uuid; nm text; pic text; cap text; act text; sess public.irl_secure_sessions; owner uuid; result jsonb; ids uuid[];
begin
 if u is null then raise exception 'Not authenticated'; end if;
 if not exists(select 1 from public.profiles where id=u) then raise exception 'Profile required'; end if;
 p_payload:=coalesce(p_payload,'{}'::jsonb);
 if p_action='list' then
   select jsonb_build_object(
     'circles',coalesce((select jsonb_agg(jsonb_build_object('id',g.id,'name',g.name,'owner_id',g.owner_id,'my_status',me.status,'members',case when me.status='accepted' then (select coalesce(jsonb_agg(jsonb_build_object('id',m.user_id,'name',coalesce(p.display_name,p.username),'status',m.status) order by p.username),'[]'::jsonb) from irl2_private.members m join public.profiles p on p.id=m.user_id where m.circle_id=g.id and (m.status='accepted' or g.owner_id=u) and (m.user_id=g.owner_id or irl2_private.friends(g.owner_id,m.user_id))) else '[]'::jsonb end) order by g.created_at desc) from irl2_private.circles g join irl2_private.members me on me.circle_id=g.id and me.user_id=u where g.owner_id=u or irl2_private.friends(g.owner_id,u)),'[]'::jsonb),
     'badges',coalesce((select jsonb_agg(jsonb_build_object('user_id',a.user_id,'activity',a.activity,'shared',a.shared,'completed_at',a.completed_at)) from irl2_private.activities a where a.completed_at>now()-interval '24 hours' and (a.user_id=u or (a.shared and irl2_private.friends(a.user_id,u)))),'[]'::jsonb),
     'memories',coalesce((select jsonb_agg(to_jsonb(x) order by x.created_at desc) from (select m.id,m.user_id,m.session_id,m.circle_id,m.caption,m.created_at,coalesce(p.display_name,p.username) as author,s.target_minutes from irl2_private.memories m join public.profiles p on p.id=m.user_id join public.irl_secure_sessions s on s.id=m.session_id where irl2_private.can_read_memory(m,u) order by m.created_at desc limit 60) x),'[]'::jsonb)
   ) into result;
   return result;
 elsif p_action='create_circle' then
   nm:=trim(coalesce(p_payload->>'name',''));
   if char_length(nm) not between 1 and 40 then raise exception 'Choose a circle name'; end if;
   if (select count(*) from irl2_private.circles where owner_id=u)>=20 then raise exception 'Circle limit reached'; end if;
   select coalesce(array_agg(distinct x::uuid),'{}'::uuid[]) into ids from jsonb_array_elements_text(coalesce(p_payload->'friends','[]'::jsonb)) t(x);
   if cardinality(ids)>7 or exists(select 1 from unnest(ids) t(x) where x=u or not irl2_private.friends(x,u)) then raise exception 'Invite up to seven accepted friends'; end if;
   insert into irl2_private.circles(owner_id,name) values(u,nm) returning id into c;
   insert into irl2_private.members values(c,u,'accepted');
   insert into irl2_private.members select c,x,'invited' from unnest(ids) t(x);
   return jsonb_build_object('id',c);
 elsif p_action in ('invite','respond','leave','remove_member','rename') then
   c:=(p_payload->>'circle_id')::uuid;
   select owner_id into owner from irl2_private.circles where id=c for update;
   if not found then raise exception 'Circle unavailable'; end if;
   if p_action='respond' then
     if not irl2_private.friends(u,owner) or not exists(select 1 from irl2_private.members where circle_id=c and user_id=u and status='invited') then raise exception 'Invitation unavailable'; end if;
     if coalesce((p_payload->>'accept')::boolean,false) then update irl2_private.members set status='accepted' where circle_id=c and user_id=u; else delete from irl2_private.members where circle_id=c and user_id=u; end if;
   elsif p_action='leave' then
     if owner=u then delete from irl2_private.circles where id=c; else delete from irl2_private.members where circle_id=c and user_id=u; end if;
   else
     if owner<>u then raise exception 'Only the circle owner can do this'; end if;
     if p_action='rename' then
       nm:=trim(coalesce(p_payload->>'name','')); if char_length(nm) not between 1 and 40 then raise exception 'Choose a circle name'; end if;
       update irl2_private.circles set name=nm where id=c;
     else
       f:=(p_payload->>'friend_id')::uuid;
       if f is null or f=u then raise exception 'Invalid member'; end if;
       if p_action='invite' then
         if not irl2_private.friends(u,f) then raise exception 'Only accepted friends can be invited'; end if;
         if (select count(*) from irl2_private.members where circle_id=c)>=8 then raise exception 'Circle is full'; end if;
         insert into irl2_private.members values(c,f,'invited') on conflict do nothing;
       else delete from irl2_private.members where circle_id=c and user_id=f; end if;
     end if;
   end if;
   return '{}'::jsonb;
 elsif p_action='save_memory' then
   sid:=(p_payload->>'session_id')::uuid;
   select * into sess from public.irl_secure_sessions where id=sid and user_id=u and completed and group_id is not null;
   if not found then raise exception 'Complete a group session first'; end if;
   c:=nullif(p_payload->>'circle_id','')::uuid;
   if c is not null and not irl2_private.member(c,u) then raise exception 'Circle unavailable'; end if;
   if c is not null and not exists(select 1 from public.irl_group_members gm where gm.group_id=sess.group_id and gm.user_id<>u and gm.status='completed' and irl2_private.member(c,gm.user_id) and irl2_private.friends(u,gm.user_id)) then raise exception 'A friend in this circle must also complete this hangout'; end if;
   cap:=trim(coalesce(p_payload->>'caption','')); pic:=p_payload->>'image';
   if char_length(cap)>280 or pic is null or char_length(pic) not between 16 and 350000 or pic !~ '^/9j/[A-Za-z0-9+/]*={0,2}$' then raise exception 'Use a valid compressed JPEG and a short caption'; end if;
   if (select count(*) from irl2_private.memories where user_id=u)>=100 or (select count(*) from irl2_private.memories where session_id=sid)>=5 then raise exception 'Memory limit reached'; end if;
   insert into irl2_private.memories(user_id,session_id,circle_id,caption,image_jpeg) values(u,sid,c,cap,pic) returning id into mid;
   return jsonb_build_object('id',mid);
 elsif p_action in ('photo','delete_memory','unshare_memory','report_memory') then
   mid:=(p_payload->>'memory_id')::uuid;
   if p_action='photo' then
     select jsonb_build_object('image',m.image_jpeg) into result from irl2_private.memories m where m.id=mid and irl2_private.can_read_memory(m,u);
     if not found then raise exception 'Memory unavailable'; end if; return result;
   elsif p_action='delete_memory' then delete from irl2_private.memories where id=mid and user_id=u;
   elsif p_action='unshare_memory' then update irl2_private.memories set circle_id=null where id=mid and user_id=u;
   else
     if not exists(select 1 from irl2_private.memories m where m.id=mid and m.user_id<>u and irl2_private.can_read_memory(m,u)) then raise exception 'Memory unavailable'; end if;
     nm:=trim(coalesce(p_payload->>'reason',''));
     if char_length(nm) not between 1 and 200 then raise exception 'Enter a report reason'; end if;
     insert into irl2_private.reports values(mid,u,nm,now()) on conflict do nothing;
   end if;
   return '{}'::jsonb;
 elsif p_action='badge' then
   sid:=(p_payload->>'session_id')::uuid; act:=p_payload->>'activity';
   select * into sess from public.irl_secure_sessions where id=sid and user_id=u and completed and ended_at>now()-interval '24 hours';
   if not found then raise exception 'Choose a recently completed session'; end if;
   if act is null or act not in ('Soccer','Skiing','Golf','Studying','Exercise','Outdoors','Hangout','Other','Walking','Running','Cycling','Traveling') then raise exception 'Choose an activity'; end if;
   insert into irl2_private.activities(user_id,session_id,activity,shared,completed_at) values(u,sid,act,coalesce((p_payload->>'shared')::boolean,false),sess.ended_at) on conflict(user_id) do update set session_id=excluded.session_id,activity=excluded.activity,shared=excluded.shared,completed_at=excluded.completed_at;
   return '{}'::jsonb;
 elsif p_action='clear_badge' then delete from irl2_private.activities where user_id=u; return '{}'::jsonb;
 else raise exception 'Unknown action';
 end if;
end $function$;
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
end $function$;