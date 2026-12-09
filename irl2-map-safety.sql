-- IRL2: activity landscape, safety and launch readiness. No coordinates or live location collected.
create table irl2_private.blocks(
 blocker uuid not null references public.profiles(id) on delete cascade,
 blocked uuid not null references public.profiles(id) on delete cascade,
 created_at timestamptz not null default now(),
 primary key(blocker,blocked), check(blocker<>blocked)
);
create table irl2_private.account_reports(
 reporter uuid not null references public.profiles(id) on delete cascade,
 subject uuid not null references public.profiles(id) on delete cascade,
 reason text not null check(char_length(reason) between 1 and 200),
 created_at timestamptz not null default now(),
 primary key(reporter,subject), check(reporter<>subject)
);
create table irl2_private.map_posts(
 user_id uuid primary key references public.profiles(id) on delete cascade,
 session_id uuid not null references public.irl_secure_sessions(id) on delete cascade,
 activity text not null check(activity in ('Soccer','Skiing','Golf','Studying','Exercise','Outdoors','Hangout','Other')),
 area text not null check(area in ('Mountains','Waterfront','Green spaces','Sports','Indoors','Other')),
 viewers uuid[] not null check(cardinality(viewers) between 1 and 7),
 visible_at timestamptz not null, expires_at timestamptz not null,
 created_at timestamptz not null default now()
);
create table irl2_private.deletion_requests(
 user_id uuid primary key references public.profiles(id) on delete cascade,
 requested_at timestamptz not null default now()
);
alter table irl2_private.blocks enable row level security;
alter table irl2_private.account_reports enable row level security;
alter table irl2_private.map_posts enable row level security;
alter table irl2_private.deletion_requests enable row level security;
revoke all on all tables in schema irl2_private from public,anon,authenticated;
create function irl2_private.is_blocked(a uuid,b uuid) returns boolean language sql stable set search_path='' as $$
 select exists(select 1 from irl2_private.blocks x where (x.blocker=a and x.blocked=b) or (x.blocker=b and x.blocked=a))
$$;
revoke all on function irl2_private.is_blocked(uuid,uuid) from public,anon,authenticated;
create function irl2_private.can_see_profile(p uuid) returns boolean language sql stable security definer set search_path='' as $$
 select auth.uid() is not null and not irl2_private.is_blocked(auth.uid(),p)
$$;
revoke all on function irl2_private.can_see_profile(uuid) from public,anon,authenticated;
grant execute on function irl2_private.can_see_profile(uuid) to authenticated;
alter policy "Profiles are viewable" on public.profiles using (irl2_private.can_see_profile(id));
create or replace function irl2_private.friends(a uuid,b uuid) returns boolean language sql stable set search_path='' as $$
 select a is not null and b is not null and not irl2_private.is_blocked(a,b) and exists(select 1 from public.irl_friend_requests f where f.status='accepted' and ((f.sender=a and f.recipient=b) or (f.sender=b and f.recipient=a)))
$$;
create function irl2_private.friend_guard() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if tg_op='UPDATE' and (new.sender<>old.sender or new.recipient<>old.recipient) then raise exception 'Cannot change request participants'; end if;
 if irl2_private.is_blocked(new.sender,new.recipient) then raise exception 'Friend request unavailable'; end if;
 return new;
end $$;
revoke all on function irl2_private.friend_guard() from public,anon,authenticated;
create trigger irl2_friend_guard before insert or update on public.irl_friend_requests for each row execute function irl2_private.friend_guard();
-- Trigger functions should not be API-callable.
revoke execute on function public.handle_new_user() from public,anon,authenticated;
-- Preserve existing authenticated RPCs and add a separate checked wrapper.
alter function irl2_private.social(text,jsonb) rename to social_core;
revoke all on function irl2_private.social_core(text,jsonb) from public,anon,authenticated;
create function irl2_private.social(p_action text,p_payload jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); f uuid; sid uuid; s public.irl_secure_sessions; v uuid[]; act text; area text; nm text; result jsonb; c jsonb;
begin
 if u is null or not exists(select 1 from public.profiles where id=u) then raise exception 'Not authenticated'; end if;
 p_payload:=coalesce(p_payload,'{}'::jsonb);
 if p_action='list' then
   result:=irl2_private.social_core('list',p_payload);
   -- Filter blocked peers from shared circle rosters as well as direct friendship-dependent views.
   select coalesce(jsonb_agg(jsonb_set(x,'{members}',(select coalesce(jsonb_agg(m),'[]'::jsonb) from jsonb_array_elements(x->'members') m where not irl2_private.is_blocked(u,(m->>'id')::uuid)))),'[]'::jsonb) into c from jsonb_array_elements(result->'circles') x;
   return result||jsonb_build_object('circles',c,
    'map_posts',coalesce((select jsonb_agg(jsonb_build_object('user_id',a.user_id,'activity',a.activity,'area',a.area,'author',coalesce(p.display_name,p.username),'visible_at',case when a.user_id=u then a.visible_at else null end,'expires_at',case when a.user_id=u then a.expires_at else null end)) from irl2_private.map_posts a join public.profiles p on p.id=a.user_id where a.expires_at>now() and (a.user_id=u or (a.visible_at<=now() and u=any(a.viewers) and irl2_private.friends(a.user_id,u)))),'[]'::jsonb),
    'blocks',coalesce((select jsonb_agg(jsonb_build_object('id',b.blocked,'name',coalesce(p.display_name,p.username))) from irl2_private.blocks b join public.profiles p on p.id=b.blocked where b.blocker=u),'[]'::jsonb),
    'deletion_requested',exists(select 1 from irl2_private.deletion_requests d where d.user_id=u));
 elsif p_action='map_share' then
   sid:=(p_payload->>'session_id')::uuid;
   select * into s from public.irl_secure_sessions where id=sid and user_id=u and completed and ended_at>now()-interval '24 hours';
   if not found then raise exception 'Choose a completed session from the last 24 hours'; end if;
   act:=p_payload->>'activity';area:=p_payload->>'area';
   if act is null or act not in ('Soccer','Skiing','Golf','Studying','Exercise','Outdoors','Hangout','Other') or area is null or area not in ('Mountains','Waterfront','Green spaces','Sports','Indoors','Other') then raise exception 'Choose an activity and area type'; end if;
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
end $$;
revoke all on function irl2_private.social(text,jsonb) from public,anon,authenticated;
grant execute on function irl2_private.social(text,jsonb) to authenticated;
-- Rebind wrapper after renaming the original function.
create or replace function public.irl2_social(p_action text,p_payload jsonb default '{}'::jsonb) returns jsonb language sql security invoker set search_path='' as $$
 select irl2_private.social(p_action,p_payload)
$$;
revoke all on function public.irl2_social(text,jsonb) from public,anon,authenticated;
grant execute on function public.irl2_social(text,jsonb) to authenticated;
