\set ON_ERROR_STOP on
create function pg_temp.require(ok boolean, description text) returns void language plpgsql as $$
begin
 if ok is distinct from true then raise exception 'FAIL %',description; end if;
 raise notice 'PASS %',description;
end $$;

insert into auth.users values ('00000000-0000-4000-a000-000000000001'),('00000000-0000-4000-a000-000000000002'),('00000000-0000-4000-a000-000000000003');
insert into public.profiles(id,display_name) values ('00000000-0000-4000-a000-000000000001','Admin'),('00000000-0000-4000-a000-000000000002','Santa');
insert into public.crawls(id,slug,name,edition,year,starts_at,sharing_starts_at,sharing_ends_at,status)
values('10000000-0000-4000-a000-000000000001','native-test','Test Crawl',16,2026,now()-interval '1 minute',now()-interval '1 hour',now()+interval '1 hour','live');
insert into public.participants(id,crawl_id,user_id,role) values
 ('20000000-0000-4000-a000-000000000001','10000000-0000-4000-a000-000000000001','00000000-0000-4000-a000-000000000001','organiser'),
 ('20000000-0000-4000-a000-000000000002','10000000-0000-4000-a000-000000000001','00000000-0000-4000-a000-000000000002','participant');
insert into public.bars(id,crawl_id,position,name,planned_arrival)
values('40000000-0000-4000-a000-000000000001','10000000-0000-4000-a000-000000000001',1,'Test Bar',now()+interval '5 minutes');

set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-a000-000000000003',false);
do $$ begin
 perform public.crawl_community('community','{"slug":"native-test"}');
 raise exception 'Non-member reached community';
exception when insufficient_privilege then raise notice 'PASS non-members cannot read the community'; end $$;
select pg_temp.require(jsonb_array_length(public.crawl_community('archive','{}'))=0,'a non-member has no archive data');

select set_config('request.jwt.claim.sub','00000000-0000-4000-a000-000000000001',false);
select pg_temp.require((public.crawl_community('community_settings',jsonb_build_object('slug','native-test',
 'voting_until',now()+interval '10 minutes','tradition','A Wellington tradition','tribute','In our thoughts','recap','Great crawl')) ->>'ok')::bool,'organiser can configure voting and archive copy');
select pg_temp.require((public.crawl_community('schedule_reminder','{"slug":"native-test","venue":"40000000-0000-4000-a000-000000000001"}')->>'ok')::bool,'organiser can schedule a future stop reminder');

select set_config('request.jwt.claim.sub','00000000-0000-4000-a000-000000000002',false);
select pg_temp.require((public.crawl_community('post','{"slug":"native-test","id":"30000000-0000-4000-a000-000000000001","kind":"message","message":"Santa checking in"}')->>'ok')::bool,'participant can post a group message');
reset role; -- Storage writes accepted screened images using its server credentials.
insert into storage.objects(bucket_id,name) values('crawl-photos','10000000-0000-4000-a000-000000000001/20000000-0000-4000-a000-000000000002/30000000-0000-4000-a000-000000000002.jpg');
set role authenticated;
select pg_temp.require((public.crawl_community('post','{"slug":"native-test","id":"30000000-0000-4000-a000-000000000002","kind":"photo","message":"At the bar","venue":"40000000-0000-4000-a000-000000000001"}')->>'ok')::bool,'participant can publish a venue photo they uploaded');
select pg_temp.require((public.crawl_community('push_enable',jsonb_build_object('slug','native-test','token',repeat('a',64),'environment','development'))->>'ok')::bool,'participant can register a push token');
select pg_temp.require((public.crawl_event('checkin',jsonb_build_object('slug','native-test','at',now(),
 'id','50000000-0000-4000-a000-000000000001','bar','40000000-0000-4000-a000-000000000001'))->>'ok')::bool,'native check-in uses v1 event API');
select pg_temp.require((public.crawl_event('drink',jsonb_build_object('slug','native-test','at',now(),
 'id','50000000-0000-4000-a000-000000000002','type','water'))->>'ok')::bool,'native drink tracker uses v1 event API');

select set_config('request.jwt.claim.sub','00000000-0000-4000-a000-000000000003',false);
select pg_temp.require((select count(*) from storage.objects where bucket_id='crawl-photos')=0,'photo bytes are not visible to non-members');

select set_config('request.jwt.claim.sub','00000000-0000-4000-a000-000000000001',false);
select pg_temp.require((select count(*) from storage.objects where bucket_id='crawl-photos')=1,'another member can view the published photo');
select pg_temp.require(public.crawl_community('community','{"slug":"native-test","kind":"photo"}')->'posts'->0->>'venue'='Test Bar','photo appears in the bar timeline');
select pg_temp.require(public.crawl_community('community','{"slug":"native-test","kind":"message"}')->'posts'->0->>'message'='Santa checking in','chat reaches another member');
select pg_temp.require((public.crawl_community('reaction','{"slug":"native-test","id":"30000000-0000-4000-a000-000000000001","reaction":"cheer","enabled":true}')->>'ok')::bool,'participant can react');
select pg_temp.require(public.crawl_community('community','{"slug":"native-test","kind":"message"}')->'posts'->0->'reactions'->0->>'count'='1','reactions are aggregated');
select pg_temp.require((public.crawl_community('vote','{"slug":"native-test","nominee":"20000000-0000-4000-a000-000000000002"}')->>'ok')::bool,'Best Santa vote is accepted');

set role service_role;
select pg_temp.require(jsonb_array_length(public.crawl_push_work('claim','{}'))=1,'push worker leases the upcoming reminder');
select pg_temp.require(jsonb_array_length(public.crawl_push_work('claim','{}'))=0,'another worker cannot immediately duplicate the lease');

set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-a000-000000000002',false);
select pg_temp.require((public.crawl_event('share_location','{"slug":"native-test","enabled":true}')->>'ok')::bool,'participant authorises location sharing');
select pg_temp.require((public.crawl_event('location',jsonb_build_object('slug','native-test','lat',-41.3,'lng',174.7,'accuracy',30,'captured',now()))->>'ok')::bool,'fresh location publishes during the window');
select set_config('request.jwt.claim.sub','00000000-0000-4000-a000-000000000001',false);
select pg_temp.require(jsonb_array_length(public.crawl_event('snapshot','{"slug":"native-test"}')->'locations')=1,'member sees latest location only');
select pg_temp.require((public.crawl_community('report_post','{"slug":"native-test","id":"30000000-0000-4000-a000-000000000001"}')->>'ok')::bool,'member can flag a post');
select pg_temp.require((public.crawl_community('community','{"slug":"native-test","kind":"message"}')->'posts'->0->>'reported')::bool,'organiser sees the report');
select pg_temp.require((public.crawl_community('block_author','{"slug":"native-test","id":"30000000-0000-4000-a000-000000000001"}')->>'ok')::bool,'member can block an author');
select pg_temp.require(jsonb_array_length(public.crawl_community('community','{"slug":"native-test","kind":"photo"}')->'posts')=0,'blocked photos disappear from the feed');
select pg_temp.require((select count(*) from storage.objects where bucket_id='crawl-photos')=0,'blocked photo bytes are private');
select pg_temp.require(jsonb_array_length(public.crawl_event('snapshot','{"slug":"native-test"}')->'locations')=0,'block removes the other pin');
select pg_temp.require((public.crawl_event('event_update','{"slug":"native-test","status":"finished"}')->>'ok')::bool,'organiser can close the crawl');
select pg_temp.require(jsonb_array_length(public.crawl_event('snapshot','{"slug":"native-test"}')->'locations')=0,'closing removes live location data');
select pg_temp.require((public.crawl_community('community_settings','{"slug":"native-test","voting_until":null}')->>'ok')::bool,'organiser closes voting');
select pg_temp.require((public.crawl_community('publish_awards','{"slug":"native-test"}')->>'ok')::bool,'finalised crawl publishes awards');
select pg_temp.require(jsonb_array_length(public.crawl_community('archive','{}')->0->'awards')=3,'archive includes Best Santa, route and water awards');
select pg_temp.require(public.crawl_community('archive','{}')->0->>'tribute'='In our thoughts','archive includes tribute');
select pg_temp.require((public.crawl_community('new_year','{"slug":"native-test","year":2027,"starts_at":"2027-12-18T00:00:00Z"}')->>'ok')::bool,'organiser can create next year without a new app build');
select pg_temp.require(jsonb_array_length(public.crawl_community('catalogue','{}'))=2,'organiser account carries over to the new draft');
