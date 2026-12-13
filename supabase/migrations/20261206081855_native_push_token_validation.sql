
alter table crawl_private.push_devices drop constraint push_devices_token_check;
alter table crawl_private.push_devices add constraint push_devices_token_check
check(length(token) between 32 and 512 and token !~ '[^a-f0-9]');

create or replace function crawl_private.photo_can_read(object_path text) returns boolean
language sql stable security definer set search_path='' as $$
 select exists(select 1 from crawl_private.community_posts p join public.participants author on author.id=p.participant_id and author.status='active'
 where p.path=object_path and p.removed_at is null and crawl_private.can_read_event(p.crawl_id));
$$;
