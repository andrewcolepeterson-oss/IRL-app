-- Restricted moderation workflow. Only database operators may inspect or resolve reports.
alter table irl2_private.reports add column review_status text not null default 'pending' check(review_status in ('pending','dismissed','resolved'));
alter table irl2_private.reports add column reviewed_at timestamptz;
alter table irl2_private.account_reports add column review_status text not null default 'pending' check(review_status in ('pending','dismissed','resolved'));
alter table irl2_private.account_reports add column reviewed_at timestamptz;
alter table irl2_private.memories add column moderation_hidden boolean not null default false;
-- Hide removed shared content from all viewers, including owner galleries.
create or replace function irl2_private.can_read_memory(m irl2_private.memories,u uuid) returns boolean
language sql stable set search_path='' as $$
 select u is not null and not m.moderation_hidden and (m.user_id=u or (m.circle_id is not null and irl2_private.friends(m.user_id,u) and irl2_private.member(m.circle_id,u) and irl2_private.member(m.circle_id,m.user_id) and not exists(select 1 from irl2_private.reports r where r.memory_id=m.id and r.reporter_id=u)))
$$;
-- Deliberate deny-by-default: no client policies or table grants on moderation tables.
revoke all on all tables in schema irl2_private from public,anon,authenticated;
