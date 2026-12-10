-- Fieldwork connected beta; private tables, explicit audience, no public posting or location.
create table irl2_private.fw_profiles(user_id uuid primary key references public.profiles(id) on delete cascade,bio text not null default '' check(length(bio)<=140),avatar text not null default 'initials' check(avatar in ('initials','✳','☀','🌲','🌊','🏔','⚡','🌙','🪐','🎧','☾','✦','☘','◉','✿')));
create table irl2_private.fw_posts(id uuid primary key default gen_random_uuid(),user_id uuid not null references public.profiles(id) on delete cascade,session_id uuid references public.irl_secure_sessions(id) on delete set null,caption text not null default '' check(length(caption)<=500),photos text[] not null default '{}' check(cardinality(photos)<=4),viewers uuid[] not null default '{}' check(cardinality(viewers)<=20),created_at timestamptz not null default now(),hidden boolean not null default false);
create table irl2_private.fw_replies(id uuid primary key default gen_random_uuid(),post_id uuid not null references irl2_private.fw_posts(id) on delete cascade,user_id uuid not null references public.profiles(id) on delete cascade,body text not null check(length(body) between 1 and 280),created_at timestamptz not null default now(),hidden boolean not null default false);
create table irl2_private.fw_reactions(post_id uuid not null references irl2_private.fw_posts(id) on delete cascade,user_id uuid not null references public.profiles(id) on delete cascade,primary key(post_id,user_id));
create table irl2_private.fw_messages(id uuid primary key default gen_random_uuid(),sender uuid not null references public.profiles(id) on delete cascade,recipient uuid not null references public.profiles(id) on delete cascade,body text not null check(length(body) between 1 and 280),created_at timestamptz not null default now(),hidden boolean not null default false,check(sender<>recipient));
create table irl2_private.fw_reports(id uuid primary key default gen_random_uuid(),reporter uuid not null references public.profiles(id) on delete cascade,kind text not null check(kind in ('post','reply','message')),object_id uuid not null,reason text not null check(length(reason) between 1 and 200),created_at timestamptz not null default now(),review_status text not null default 'pending' check(review_status in ('pending','resolved','dismissed')),unique(reporter,kind,object_id));
alter table irl2_private.fw_profiles enable row level security;
alter table irl2_private.fw_posts enable row level security;
alter table irl2_private.fw_replies enable row level security;
alter table irl2_private.fw_reactions enable row level security;
alter table irl2_private.fw_messages enable row level security;
alter table irl2_private.fw_reports enable row level security;
revoke all on irl2_private.fw_profiles,irl2_private.fw_posts,irl2_private.fw_replies,irl2_private.fw_reactions,irl2_private.fw_messages,irl2_private.fw_reports from public,anon,authenticated;
create index fw_posts_owner_time on irl2_private.fw_posts(user_id,created_at desc);
create index fw_replies_post_time on irl2_private.fw_replies(post_id,created_at);
create index fw_messages_pair_time on irl2_private.fw_messages(sender,recipient,created_at desc);
create function irl2_private.fw_can_read(p irl2_private.fw_posts,u uuid) returns boolean language sql stable set search_path='' as $$
 select u is not null and not p.hidden and (p.user_id=u or (u=any(p.viewers) and irl2_private.friends(p.user_id,u) and not exists(select 1 from irl2_private.deletion_requests d where d.user_id=p.user_id) and not exists(select 1 from irl2_private.fw_reports r where r.reporter=u and r.kind='post' and r.object_id=p.id)))
$$;
revoke all on function irl2_private.fw_can_read(irl2_private.fw_posts,uuid) from public,anon,authenticated;
create function irl2_private.fieldwork(a text,j jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); k uuid; f uuid; sid uuid; p irl2_private.fw_posts; v uuid[]; imgs text[]; body text; av text; result jsonb;
begin
 if u is null or not exists(select 1 from public.profiles where id=u) then raise exception 'Not authenticated'; end if;
 j:=coalesce(j,'{}');
 if a='list' then
  return jsonb_build_object(
   'profile',(select jsonb_build_object('id',x.id,'name',x.display_name,'handle',x.username,'bio',coalesce(fp.bio,''),'avatar',coalesce(fp.avatar,'initials')) from public.profiles x left join irl2_private.fw_profiles fp on fp.user_id=x.id where x.id=u),
   'friends',coalesce((select jsonb_agg(jsonb_build_object('id',x.id,'name',coalesce(x.display_name,x.username),'handle',x.username,'symbol',coalesce(fp.avatar,'initials'),'status',case when r.status='accepted' then 'friend' when r.sender=u then 'outgoing' else 'incoming' end)) from public.irl_friend_requests r join public.profiles x on x.id=case when r.sender=u then r.recipient else r.sender end left join irl2_private.fw_profiles fp on fp.user_id=x.id where (r.sender=u or r.recipient=u) and not irl2_private.is_blocked(u,x.id) and not exists(select 1 from irl2_private.deletion_requests d where d.user_id=x.id)),'[]'::jsonb),
   'posts',coalesce((select jsonb_agg(jsonb_build_object('id',p1.id,'owner',case when p1.user_id=u then 'self' else p1.user_id::text end,'at',extract(epoch from p1.created_at)*1000,'caption',p1.caption,'sessionId',p1.session_id,'session',case when s.id is not null and s.completed then jsonb_build_object('mins',s.target_minutes,'activity',case when s.group_id is null then 'Solo session' else 'Group hangout' end,'xp',s.xp) else null end,'audience',case when cardinality(p1.viewers)=0 then 'private' else 'friends' end,'viewers',case when p1.user_id=u then to_jsonb(p1.viewers) else '[]'::jsonb end,'photoCount',cardinality(p1.photos),'reacted',exists(select 1 from irl2_private.fw_reactions r where r.post_id=p1.id and r.user_id=u),'replies',coalesce((select jsonb_agg(jsonb_build_object('id',rr.id,'author',case when rr.user_id=u then 'self' else rr.user_id::text end,'text',rr.body,'at',extract(epoch from rr.created_at)*1000) order by rr.created_at) from (select r.* from irl2_private.fw_replies r where r.post_id=p1.id and not r.hidden and (r.user_id=u or (irl2_private.friends(u,r.user_id) and not exists(select 1 from irl2_private.deletion_requests d where d.user_id=r.user_id))) and not exists(select 1 from irl2_private.fw_reports f where f.reporter=u and f.kind='reply' and f.object_id=r.id) order by r.created_at desc limit 30) rr),'[]'::jsonb)) order by p1.created_at desc) from (select pp.* from irl2_private.fw_posts pp where irl2_private.fw_can_read(pp,u) order by pp.created_at desc limit 30) p1 left join public.irl_secure_sessions s on s.id=p1.session_id),'[]'::jsonb));
 elsif a='photo' then
  select * into p from irl2_private.fw_posts where id=(j->>'post_id')::uuid;
  if not found or not irl2_private.fw_can_read(p,u) then raise exception 'Post unavailable'; end if;
  return to_jsonb(p.photos);
 elsif a='chat' then
  f:=(j->>'friend_id')::uuid;
  if not irl2_private.friends(u,f) or exists(select 1 from irl2_private.deletion_requests d where d.user_id=f) then raise exception 'Conversation unavailable'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id',m.id,'friendId',f,'mine',m.sender=u,'text',m.body,'at',extract(epoch from m.created_at)*1000) order by m.created_at) from (select * from irl2_private.fw_messages x where ((x.sender=u and x.recipient=f) or (x.sender=f and x.recipient=u)) and not x.hidden and not exists(select 1 from irl2_private.fw_reports r where r.reporter=u and r.kind='message' and r.object_id=x.id) order by x.created_at desc limit 60) m),'[]'::jsonb);
 elsif a='delete_post' then delete from irl2_private.fw_posts where id=(j->>'post_id')::uuid and user_id=u; return '{}';
 elsif a='private_post' then update irl2_private.fw_posts set viewers='{}' where id=(j->>'post_id')::uuid and user_id=u; return '{}';
 elsif a='delete_reply' then delete from irl2_private.fw_replies where id=(j->>'reply_id')::uuid and user_id=u; return '{}';
 elsif a='delete_message' then delete from irl2_private.fw_messages where id=(j->>'message_id')::uuid and sender=u; return '{}';
 end if;
 if exists(select 1 from irl2_private.deletion_requests where user_id=u) then raise exception 'Account deletion requested'; end if;
 perform pg_advisory_xact_lock(hashtextextended(u::text,44));
 if a='profile' then
  body:=trim(coalesce(j->>'name',''));av:=coalesce(j->>'avatar','initials');
  if length(body) not between 1 and 36 or length(coalesce(j->>'bio',''))>140 then raise exception 'Invalid profile'; end if;
  update public.profiles set display_name=body where id=u;
  insert into irl2_private.fw_profiles(user_id,bio,avatar) values(u,coalesce(j->>'bio',''),av) on conflict(user_id) do update set bio=excluded.bio,avatar=excluded.avatar;
 elsif a='post' then
  k:=nullif(j->>'post_id','')::uuid;sid:=nullif(j->>'session_id','')::uuid;body:=trim(coalesce(j->>'caption',''));
  if sid is not null and not exists(select 1 from public.irl_secure_sessions s where s.id=sid and s.user_id=u and s.completed) then raise exception 'Choose your completed session'; end if;
  select coalesce(array_agg(distinct x::uuid),'{}') into v from jsonb_array_elements_text(coalesce(j->'viewers','[]')) t(x);
  select coalesce(array_agg(x),'{}') into imgs from jsonb_array_elements_text(coalesce(j->'photos','[]')) t(x);
  if cardinality(v)>20 or exists(select 1 from unnest(v) x where not irl2_private.friends(u,x)) then raise exception 'Choose accepted friends'; end if;
  if cardinality(imgs)>4 or exists(select 1 from unnest(imgs) x where length(x)>180000 or x not like 'data:image/jpeg;base64,%' or substring(decode(split_part(x,',',2),'base64') from 1 for 3)<>decode('ffd8ff','hex')) then raise exception 'Invalid photo'; end if;
  if length(body)>500 or (body='' and cardinality(imgs)=0 and sid is null) then raise exception 'Add a note, picture or session'; end if;
  if k is null then
   if (select count(*) from irl2_private.fw_posts where user_id=u and created_at>now()-interval '1 day')>=10 or (select count(*) from irl2_private.fw_posts where user_id=u)>=100 then raise exception 'Post limit reached'; end if;
   insert into irl2_private.fw_posts(user_id,session_id,caption,photos,viewers) values(u,sid,body,imgs,v) returning id into k;
  else
   update irl2_private.fw_posts set session_id=sid,caption=body,photos=imgs,viewers=v where id=k and user_id=u and not hidden;
   if not found then raise exception 'Post unavailable'; end if;
  end if;
  return jsonb_build_object('id',k);
 elsif a in ('reply','react') then
  k:=(j->>'post_id')::uuid;select * into p from irl2_private.fw_posts where id=k;
  if not found or not irl2_private.fw_can_read(p,u) then raise exception 'Post unavailable'; end if;
  if a='react' then
   if exists(select 1 from irl2_private.fw_reactions where post_id=k and user_id=u) then delete from irl2_private.fw_reactions where post_id=k and user_id=u;
   else insert into irl2_private.fw_reactions values(k,u); end if;
  else
   if (select count(*) from irl2_private.fw_replies where user_id=u and created_at>now()-interval '1 hour')>=30 then raise exception 'Reply limit reached'; end if;
   insert into irl2_private.fw_replies(post_id,user_id,body) values(k,u,trim(j->>'text'));
  end if;
 elsif a='message' then
  f:=(j->>'friend_id')::uuid;
  if not irl2_private.friends(u,f) or exists(select 1 from irl2_private.deletion_requests where user_id=f) then raise exception 'Conversation unavailable'; end if;
  if (select count(*) from irl2_private.fw_messages where sender=u and created_at>now()-interval '1 hour')>=60 then raise exception 'Message limit reached'; end if;
  insert into irl2_private.fw_messages(sender,recipient,body) values(u,f,trim(j->>'text'));
 elsif a='report' then
  k:=(j->>'object_id')::uuid;body:=trim(coalesce(j->>'reason',''));
  if not ((j->>'kind'='post' and exists(select 1 from irl2_private.fw_posts p2 where p2.id=k and p2.user_id<>u and irl2_private.fw_can_read(p2,u))) or (j->>'kind'='reply' and exists(select 1 from irl2_private.fw_replies r join irl2_private.fw_posts p2 on p2.id=r.post_id where r.id=k and r.user_id<>u and irl2_private.fw_can_read(p2,u) and irl2_private.friends(u,r.user_id))) or (j->>'kind'='message' and exists(select 1 from irl2_private.fw_messages m where m.id=k and m.recipient=u))) then raise exception 'Report unavailable'; end if;
  insert into irl2_private.fw_reports(reporter,kind,object_id,reason) values(u,j->>'kind',k,body) on conflict(reporter,kind,object_id) do nothing;
 elsif a='request_friend' then
  select id into f from public.profiles where username=lower(trim(j->>'username')) and id<>u;
  if f is null or irl2_private.is_blocked(u,f) or exists(select 1 from irl2_private.deletion_requests where user_id=f) then raise exception 'Account unavailable'; end if;
  if exists(select 1 from public.irl_friend_requests where (sender=u and recipient=f) or (sender=f and recipient=u)) then raise exception 'Request already exists'; end if;
  if (select count(*) from public.irl_friend_requests where sender=u and status='pending')>=20 then raise exception 'Pending request limit'; end if;
  insert into public.irl_friend_requests(sender,recipient,status) values(u,f,'pending');
 elsif a='accept_friend' then
  update public.irl_friend_requests set status='accepted' where recipient=u and sender=(j->>'friend_id')::uuid and status='pending';
 elsif a='remove_friend' then
  f:=(j->>'friend_id')::uuid;delete from public.irl_friend_requests where (sender=u and recipient=f) or (sender=f and recipient=u);
 else raise exception 'Unknown action';
 end if;
 return '{}';
end $$;
revoke all on function irl2_private.fieldwork(text,jsonb) from public,anon,authenticated;
grant execute on function irl2_private.fieldwork(text,jsonb) to authenticated;
create function public.irl_fieldwork(a text,j jsonb default '{}') returns jsonb language sql security invoker set search_path='' as $$ select irl2_private.fieldwork(a,j) $$;
revoke all on function public.irl_fieldwork(text,jsonb) from public,anon,authenticated;
grant execute on function public.irl_fieldwork(text,jsonb) to authenticated;
