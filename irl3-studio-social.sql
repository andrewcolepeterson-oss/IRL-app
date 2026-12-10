-- IRL Studio: optional, friends-only planning and non-monetary Circle time goals.
create table irl2_private.studio_plans(
 id uuid primary key default gen_random_uuid(),
 circle_id uuid not null references irl2_private.circles(id) on delete cascade,
 host_id uuid not null references public.profiles(id) on delete cascade,
 kind text not null check(kind in ('Hangout','Game night','Dinner','Outdoor time','Study together','Sports')),
 starts_at timestamptz not null,
 minutes integer not null check(minutes between 1 and 180),
 viewers uuid[] not null check(cardinality(viewers) between 1 and 7),
 created_at timestamptz not null default now()
);
create table irl2_private.studio_rsvps(
 plan_id uuid not null references irl2_private.studio_plans(id) on delete cascade,
 user_id uuid not null references public.profiles(id) on delete cascade,
 primary key(plan_id,user_id)
);
create table irl2_private.studio_contributions(
 session_id uuid primary key references public.irl_secure_sessions(id) on delete cascade,
 circle_id uuid not null references irl2_private.circles(id) on delete cascade,
 user_id uuid not null references public.profiles(id) on delete cascade,
 viewers uuid[] not null check(cardinality(viewers) between 1 and 7),
 created_at timestamptz not null default now()
);
alter table irl2_private.studio_plans enable row level security;
alter table irl2_private.studio_rsvps enable row level security;
alter table irl2_private.studio_contributions enable row level security;
revoke all on irl2_private.studio_plans,irl2_private.studio_rsvps,irl2_private.studio_contributions from public,anon,authenticated;
create function irl2_private.studio(p_action text,p_payload jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); c uuid; plan uuid; sid uuid; v uuid[]; t timestamptz; duration integer; k text; s public.irl_secure_sessions; q irl2_private.studio_plans; out_json jsonb;
begin
 if u is null or not exists(select 1 from public.profiles where id=u) then raise exception 'Not authenticated'; end if;
 c:=(p_payload->>'circle_id')::uuid;
 if not irl2_private.member(c,u) then raise exception 'Circle unavailable'; end if;
 if p_action='list' then
   return jsonb_build_object(
   'plans',coalesce((select jsonb_agg(jsonb_build_object('id',p.id,'kind',p.kind,'starts_at',p.starts_at,'minutes',p.minutes,'host',coalesce(h.display_name,h.username),'mine',p.host_id=u,'going',exists(select 1 from irl2_private.studio_rsvps r where r.plan_id=p.id and r.user_id=u),'rsvp_count',(select count(*) from irl2_private.studio_rsvps r where r.plan_id=p.id and r.user_id=any(p.viewers) and irl2_private.member(c,r.user_id) and irl2_private.friends(p.host_id,r.user_id) and (r.user_id=u or irl2_private.friends(u,r.user_id)))) order by p.starts_at)
      from irl2_private.studio_plans p join public.profiles h on h.id=p.host_id where p.circle_id=c and p.starts_at>now() and irl2_private.member(c,p.host_id) and not exists(select 1 from irl2_private.deletion_requests d where d.user_id=p.host_id) and (p.host_id=u or (u=any(p.viewers) and irl2_private.friends(u,p.host_id)))),'[]'::jsonb),
   'time_pot',coalesce((select sum(ss.target_minutes) from irl2_private.studio_contributions x join public.irl_secure_sessions ss on ss.id=x.session_id where x.circle_id=c and ss.completed and ss.ended_at>now()-interval '7 days' and irl2_private.member(c,x.user_id) and not exists(select 1 from irl2_private.deletion_requests d where d.user_id=x.user_id) and (x.user_id=u or (u=any(x.viewers) and irl2_private.friends(u,x.user_id)))),0),
   'contributed',coalesce((select jsonb_agg(x.session_id) from irl2_private.studio_contributions x where x.circle_id=c and x.user_id=u),'[]'::jsonb));
 elsif p_action='cancel_plan' then
   delete from irl2_private.studio_plans where id=(p_payload->>'plan_id')::uuid and circle_id=c and host_id=u;
   return '{}'::jsonb;
 elsif p_action='retract' then
   delete from irl2_private.studio_contributions where session_id=(p_payload->>'session_id')::uuid and circle_id=c and user_id=u;
   return '{}'::jsonb;
 elsif p_action='create_plan' then
   if exists(select 1 from irl2_private.deletion_requests where user_id=u) then raise exception 'Account deletion requested'; end if;
   k:=p_payload->>'kind'; t:=(p_payload->>'starts_at')::timestamptz; duration:=(p_payload->>'minutes')::integer;
   if t is null or t<=now() or t>now()+interval '30 days' or duration is null or duration not between 1 and 180 or k is null or k not in ('Hangout','Game night','Dinner','Outdoor time','Study together','Sports') then raise exception 'Choose an activity, duration and date in the next 30 days'; end if;
   perform pg_advisory_xact_lock(hashtextextended(u::text,3));
   if (select count(*) from irl2_private.studio_plans p where p.host_id=u and p.starts_at>now())>=10 then raise exception 'Maximum ten upcoming plans'; end if;
   select coalesce(array_agg(distinct x::uuid),'{}'::uuid[]) into v from jsonb_array_elements_text(coalesce(p_payload->'viewers','[]'::jsonb)) t(x);
   if cardinality(v) not between 1 and 7 or exists(select 1 from unnest(v) t(x) where x=u or not irl2_private.member(c,x) or not irl2_private.friends(u,x)) then raise exception 'Select accepted Circle friends'; end if;
   insert into irl2_private.studio_plans(circle_id,host_id,kind,starts_at,minutes,viewers) values(c,u,k,t,duration,v);
   return '{}'::jsonb;
 elsif p_action in ('rsvp','withdraw') then
   select * into q from irl2_private.studio_plans where id=(p_payload->>'plan_id')::uuid and circle_id=c and starts_at>now();
   if not found or q.host_id=u or not u=any(q.viewers) or not irl2_private.member(c,q.host_id) or not irl2_private.friends(u,q.host_id) or exists(select 1 from irl2_private.deletion_requests where user_id=q.host_id) then raise exception 'Invitation unavailable'; end if;
   if p_action='rsvp' then insert into irl2_private.studio_rsvps(plan_id,user_id) values(q.id,u) on conflict do nothing;
   else delete from irl2_private.studio_rsvps where plan_id=q.id and user_id=u; end if;
   return '{}'::jsonb;
 elsif p_action='contribute' then
   if exists(select 1 from irl2_private.deletion_requests where user_id=u) then raise exception 'Account deletion requested'; end if;
   sid:=(p_payload->>'session_id')::uuid;
   select * into s from public.irl_secure_sessions where id=sid and user_id=u and completed and group_id is not null and ended_at>now()-interval '7 days';
   if not found then raise exception 'Choose a completed group session from the last seven days'; end if;
   if not exists(select 1 from public.irl_group_members m where m.group_id=s.group_id and m.user_id<>u and m.status='completed' and irl2_private.member(c,m.user_id) and irl2_private.friends(u,m.user_id)) then raise exception 'A Circle friend must also complete this hangout'; end if;
   select coalesce(array_agg(m.user_id),'{}'::uuid[]) into v from irl2_private.members m where m.circle_id=c and m.user_id<>u and irl2_private.member(c,m.user_id) and irl2_private.friends(u,m.user_id);
   if cardinality(v) not between 1 and 7 then raise exception 'No eligible Circle friends'; end if;
   insert into irl2_private.studio_contributions(session_id,circle_id,user_id,viewers) values(sid,c,u,v) on conflict(session_id) do nothing;
   if not found then raise exception 'This session already contributes to a Circle'; end if;
   return '{}'::jsonb;
 else raise exception 'Unknown Studio action'; end if;
end $$;
revoke all on function irl2_private.studio(text,jsonb) from public,anon,authenticated;
grant execute on function irl2_private.studio(text,jsonb) to authenticated;
create function public.irl3_studio(p_action text,p_payload jsonb default '{}'::jsonb) returns jsonb
language sql security invoker set search_path='' as $$ select irl2_private.studio(p_action,p_payload) $$;
revoke all on function public.irl3_studio(text,jsonb) from public,anon,authenticated;
grant execute on function public.irl3_studio(text,jsonb) to authenticated;
