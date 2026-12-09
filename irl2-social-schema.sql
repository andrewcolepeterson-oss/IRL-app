-- IRL2 private Circles, Memories and voluntary completed-activity badges.
-- Additive schema; no existing accounts, sessions or friendship records are modified.
create schema irl2_private;
revoke all on schema irl2_private from public, anon, authenticated;
grant usage on schema irl2_private to authenticated;

create table irl2_private.circles (
 id uuid primary key default gen_random_uuid(),
 owner_id uuid not null references public.profiles(id) on delete cascade,
 name text not null check(char_length(trim(name)) between 1 and 40),
 created_at timestamptz not null default now()
);
create table irl2_private.members (
 circle_id uuid not null references irl2_private.circles(id) on delete cascade,
 user_id uuid not null references public.profiles(id) on delete cascade,
 status text not null check(status in ('invited','accepted')),
 primary key(circle_id,user_id)
);
create index irl2_members_user on irl2_private.members(user_id,status);
create table irl2_private.memories (
 id uuid primary key default gen_random_uuid(),
 user_id uuid not null references public.profiles(id) on delete cascade,
 session_id uuid not null references public.irl_secure_sessions(id) on delete cascade,
 circle_id uuid references irl2_private.circles(id) on delete set null,
 caption text not null default '' check(char_length(caption)<=280),
 image_jpeg text not null check(char_length(image_jpeg) between 16 and 350000),
 created_at timestamptz not null default now()
);
create index irl2_memories_owner on irl2_private.memories(user_id,created_at desc);
create index irl2_memories_circle on irl2_private.memories(circle_id);
create table irl2_private.activities (
 user_id uuid primary key references public.profiles(id) on delete cascade,
 session_id uuid not null references public.irl_secure_sessions(id) on delete cascade,
 activity text not null check(activity in ('Soccer','Skiing','Golf','Studying','Exercise','Outdoors','Hangout','Other')),
 shared boolean not null default false,
 completed_at timestamptz not null
);
create table irl2_private.reports (
 memory_id uuid not null references irl2_private.memories(id) on delete cascade,
 reporter_id uuid not null references public.profiles(id) on delete cascade,
 reason text not null check(char_length(reason) between 1 and 200),
 created_at timestamptz not null default now(),
 primary key(memory_id,reporter_id)
);
alter table irl2_private.circles enable row level security;
alter table irl2_private.members enable row level security;
alter table irl2_private.memories enable row level security;
alter table irl2_private.activities enable row level security;
alter table irl2_private.reports enable row level security;
revoke all on all tables in schema irl2_private from public, anon, authenticated;
create function irl2_private.friends(a uuid,b uuid) returns boolean
language sql stable set search_path='' as $$
 select a is not null and b is not null and exists(select 1 from public.irl_friend_requests f where f.status='accepted' and ((f.sender=a and f.recipient=b) or (f.sender=b and f.recipient=a)))
$$;
create function irl2_private.member(c uuid,u uuid) returns boolean
language sql stable set search_path='' as $$
 select exists(select 1 from irl2_private.circles g join irl2_private.members m on m.circle_id=g.id where g.id=c and m.user_id=u and m.status='accepted' and (g.owner_id=u or irl2_private.friends(g.owner_id,u)))
$$;
create function irl2_private.can_read_memory(m irl2_private.memories,u uuid) returns boolean
language sql stable set search_path='' as $$
 select u is not null and (m.user_id=u or (m.circle_id is not null and irl2_private.friends(m.user_id,u) and irl2_private.member(m.circle_id,u) and irl2_private.member(m.circle_id,m.user_id) and not exists(select 1 from irl2_private.reports r where r.memory_id=m.id and r.reporter_id=u)))
$$;
revoke all on all functions in schema irl2_private from public, anon, authenticated;

create function irl2_private.social(p_action text,p_payload jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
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
   if act is null or act not in ('Soccer','Skiing','Golf','Studying','Exercise','Outdoors','Hangout','Other') then raise exception 'Choose an activity'; end if;
   insert into irl2_private.activities(user_id,session_id,activity,shared,completed_at) values(u,sid,act,coalesce((p_payload->>'shared')::boolean,false),sess.ended_at) on conflict(user_id) do update set session_id=excluded.session_id,activity=excluded.activity,shared=excluded.shared,completed_at=excluded.completed_at;
   return '{}'::jsonb;
 elsif p_action='clear_badge' then delete from irl2_private.activities where user_id=u; return '{}'::jsonb;
 else raise exception 'Unknown action';
 end if;
end $$;
revoke all on function irl2_private.social(text,jsonb) from public, anon, authenticated;
grant execute on function irl2_private.social(text,jsonb) to authenticated;
create function public.irl2_social(p_action text,p_payload jsonb default '{}'::jsonb) returns jsonb
language sql security invoker set search_path='' as $$
 select irl2_private.social(p_action,p_payload)
$$;
revoke all on function public.irl2_social(text,jsonb) from public, anon, authenticated;
grant execute on function public.irl2_social(text,jsonb) to authenticated;
