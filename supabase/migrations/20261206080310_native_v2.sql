create table crawl_private.community_settings (
 crawl_id uuid primary key references public.crawls on delete cascade,
 voting_until timestamptz, awards_at timestamptz, tradition text not null default '',
 tribute text not null default '', recap text not null default '',
 check(length(tradition)<=3000 and length(tribute)<=3000 and length(recap)<=3000)
);
create table crawl_private.community_posts (
 id uuid primary key, crawl_id uuid not null, participant_id uuid not null, venue_id uuid,
 kind text not null check(kind in ('photo','message')),
 message text not null default '' check(length(message)<=600), path text unique,
 created_at timestamptz not null default now(), removed_at timestamptz,
 foreign key(crawl_id,participant_id) references public.participants(crawl_id,id) on delete cascade,
 foreign key(crawl_id,venue_id) references public.bars(crawl_id,id) on delete cascade,
 check((kind='photo' and path is not null) or (kind='message' and path is null and length(btrim(message))>0))
);
create index community_posts_timeline on crawl_private.community_posts(crawl_id,kind,created_at desc);
create table crawl_private.community_reactions (
 post_id uuid not null references crawl_private.community_posts on delete cascade,
 participant_id uuid not null references public.participants on delete cascade,
 reaction text not null check(reaction in ('love','cheer','santa')),
 primary key(post_id,participant_id,reaction)
);
create table crawl_private.santa_votes (
 crawl_id uuid not null, voter_id uuid not null, nominee_id uuid not null, updated_at timestamptz not null default now(),
 primary key(crawl_id,voter_id), foreign key(crawl_id,voter_id) references public.participants(crawl_id,id) on delete cascade,
 foreign key(crawl_id,nominee_id) references public.participants(crawl_id,id) on delete cascade, check(voter_id<>nominee_id)
);
create table crawl_private.crawl_awards (
 crawl_id uuid not null references public.crawls on delete cascade,
 award text not null check(award in ('best_santa','route_champion','water_champion')),
 participant_id uuid not null, winner_name text not null, score integer not null check(score>0),
 primary key(crawl_id,award,participant_id), foreign key(crawl_id,participant_id) references public.participants(crawl_id,id) on delete cascade
);
create table crawl_private.push_devices (
 token text primary key check(token~'^[a-f0-9]{32,512}$'),
 user_id uuid not null references auth.users on delete cascade,
 environment text not null check(environment in ('development','production')),
 updated_at timestamptz not null default now()
);
create index push_devices_user on crawl_private.push_devices(user_id);
create table crawl_private.push_jobs (
 id uuid primary key default gen_random_uuid(), crawl_id uuid not null references public.crawls on delete cascade,
 bar_id uuid, kind text not null check(kind in ('next_stop','announcement')),
 title text not null, message text not null, scheduled_at timestamptz not null, created_at timestamptz not null default now(),
 unique(crawl_id,bar_id,kind), foreign key(crawl_id,bar_id) references public.bars(crawl_id,id) on delete cascade
);
create table crawl_private.push_deliveries (
 job_id uuid not null references crawl_private.push_jobs on delete cascade, token text not null,
 state text not null check(state in ('sending','retry','sent','dead')),
 leased_at timestamptz not null default now(), attempts integer not null default 1, primary key(job_id,token)
);
do $$
declare t text;
begin
 foreach t in array array['community_settings','community_posts','community_reactions','santa_votes','crawl_awards','push_devices','push_jobs','push_deliveries'] loop
   execute format('alter table crawl_private.%I enable row level security',t);
 end loop;
end $$;

insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values('crawl-photos','crawl-photos',false,4000000,array['image/jpeg']);
update storage.buckets set allowed_mime_types=array['image/webp','image/jpeg'] where id='crawl-avatars';
create policy native_avatar_insert on storage.objects for insert to authenticated
with check(bucket_id='crawl-avatars' and name=auth.uid()::text||'/avatar.jpg');
create policy native_avatar_update on storage.objects for update to authenticated
using(bucket_id='crawl-avatars' and name=auth.uid()::text||'/avatar.jpg')
with check(bucket_id='crawl-avatars' and name=auth.uid()::text||'/avatar.jpg');
create policy native_avatar_delete on storage.objects for delete to authenticated
using(bucket_id='crawl-avatars' and name=auth.uid()::text||'/avatar.jpg');

create function crawl_private.photo_can_read(object_path text) returns boolean
language sql stable security definer set search_path='' as $$
 select exists(select 1 from crawl_private.community_posts p
 where p.path=object_path and p.removed_at is null and crawl_private.can_read_event(p.crawl_id));
$$;
create function crawl_private.photo_can_upload(object_path text) returns boolean
language sql stable security definer set search_path='' as $$
 select exists(select 1 from public.crawls c join public.participants p on p.crawl_id=c.id
 where p.user_id=auth.uid() and p.status='active' and c.status='live'
 and split_part(object_path,'/',1)=c.id::text and split_part(object_path,'/',2)=p.id::text
 and object_path~'^[a-f0-9-]{36}/[a-f0-9-]{36}/[a-f0-9-]{36}\.jpg$');
$$;
revoke all on function crawl_private.photo_can_read(text),crawl_private.photo_can_upload(text) from public,anon;
grant execute on function crawl_private.photo_can_read(text),crawl_private.photo_can_upload(text) to authenticated;
create policy crawl_photo_read on storage.objects for select to authenticated
using(bucket_id='crawl-photos' and (crawl_private.photo_can_read(name) or
 (crawl_private.photo_can_upload(name))));
create policy crawl_photo_upload on storage.objects for insert to authenticated
with check(bucket_id='crawl-photos' and crawl_private.photo_can_upload(name));
create policy crawl_photo_delete_draft on storage.objects for delete to authenticated
using(bucket_id='crawl-photos' and crawl_private.photo_can_upload(name) and not crawl_private.photo_can_read(name));

create function crawl_private.community_api(op text, body jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
 uid uuid := auth.uid();
 e public.crawls%rowtype;
 me public.participants%rowtype;
 cfg crawl_private.community_settings%rowtype;
 post crawl_private.community_posts%rowtype;
 target uuid;
 venue public.bars%rowtype;
 file_path text;
 sent_at timestamptz := clock_timestamp();
begin
 if uid is null then raise exception 'Sign in required' using errcode='42501'; end if;
 if op='catalogue' then
  return coalesce((select jsonb_agg(jsonb_build_object('id',c.id,'slug',c.slug,'year',c.year,'name',c.name,'status',c.status) order by c.starts_at desc)
   from public.crawls c join public.participants p on p.crawl_id=c.id
   where p.user_id=uid and p.status='active' and (c.status<>'draft' or p.role='organiser')),'[]');
 end if;
 if op='archive' then
  return coalesce((select jsonb_agg(entry order by starts_at desc) from (
   select c.starts_at,jsonb_build_object('id',c.id,'slug',c.slug,'year',c.year,'edition',c.edition,'name',c.name,
    'starts_at',c.starts_at,'recap',coalesce(s.recap,''),'tradition',coalesce(s.tradition,''),'tribute',coalesce(s.tribute,''),
    'checked_in',(select count(*) from public.check_ins ci where ci.participant_id=p.id),
    'water',(select count(*) from public.drink_logs d where d.participant_id=p.id and deleted_at is null and drink_type='water'),
    'drinks',(select count(*) from public.drink_logs d where d.participant_id=p.id and deleted_at is null and drink_type not in ('water','other_non_alcohol')),
    'participants',(select count(*) from public.participants pp where pp.crawl_id=c.id and pp.status='active'),
    'awards',coalesce((select jsonb_agg(jsonb_build_object('id',a.participant_id::text||a.award,'award',a.award,'name',a.winner_name,'score',a.score) order by a.award,a.winner_name)
        from crawl_private.crawl_awards a where a.crawl_id=c.id),'[]')) entry
   from public.participants p join public.crawls c on c.id=p.crawl_id left join crawl_private.community_settings s on s.crawl_id=c.id
   where p.user_id=uid and p.status='active' and c.status='finished'
  ) history),'[]');
 end if;
 if op='push_disable' then
  delete from crawl_private.push_devices where user_id=uid and token=lower(body->>'token');
  return jsonb_build_object('ok',true);
 end if;

 select * into e from public.crawls where slug=coalesce(body->>'slug','2026');
 if e.id is null then raise exception 'Event access required' using errcode='42501'; end if;
 if op<>'community' then
  perform pg_advisory_xact_lock(hashtextextended(e.id::text,0));
  select * into e from public.crawls where id=e.id;
  sent_at := clock_timestamp();
 end if;
 select * into me from public.participants where user_id=uid and crawl_id=e.id and status='active';
 if me.id is null or (e.status='draft' and me.role<>'organiser') then raise exception 'Event access required' using errcode='42501'; end if;
 select * into cfg from crawl_private.community_settings where crawl_id=e.id;

 if op='community' then
  return jsonb_build_object(
    'posts',coalesce((select jsonb_agg(entry order by created_at desc,id desc) from (
      select p.created_at,p.id,jsonb_build_object('id',p.id,'kind',p.kind,'name',coalesce(profile.display_name,'Santa'),
       'mine',p.participant_id=me.id,'message',p.message,'path',p.path,'venue',b.name,'created_at',p.created_at,
       'reactions',coalesce((select jsonb_agg(jsonb_build_object('reaction',reaction,'count',n,'mine',mine) order by reaction)
        from (select r.reaction,count(*) n,bool_or(r.participant_id=me.id) mine from crawl_private.community_reactions r
          join public.participants actor on actor.id=r.participant_id and actor.status='active'
          where r.post_id=p.id group by r.reaction) counts),'[]')) as entry
      from (select * from crawl_private.community_posts where crawl_id=e.id and removed_at is null
            and kind=case when body->>'kind'='message' then 'message' else 'photo' end
            and (nullif(body->>'before','') is null or (created_at,id)<((body->>'before')::timestamptz,(body->>'before_id')::uuid))
            order by created_at desc,id desc limit 50) p
      join public.participants a on a.id=p.participant_id and a.status='active' left join public.profiles profile on profile.id=a.user_id
      left join public.bars b on b.id=p.venue_id
    ) latest),'[]'),
    'voting_until',cfg.voting_until,'awards_at',cfg.awards_at,'tradition',coalesce(cfg.tradition,''),'tribute',coalesce(cfg.tribute,''),'recap',coalesce(cfg.recap,''),
    'my_vote',(select nominee_id from crawl_private.santa_votes where crawl_id=e.id and voter_id=me.id),
    'awards',coalesce((select jsonb_agg(jsonb_build_object('id',a.participant_id::text||a.award,'award',a.award,'name',a.winner_name,'score',a.score) order by a.award,a.winner_name)
        from crawl_private.crawl_awards a where a.crawl_id=e.id),'[]')
  );
 elsif op='post' then
  if e.status<>'live' then raise exception 'Posting opens during the crawl'; end if;
  if (select count(*) from crawl_private.community_posts where participant_id=me.id and created_at>sent_at-interval '1 minute')>=10 then
    raise exception 'Give it a moment before posting again';
  end if;
  target := (body->>'id')::uuid;
  select * into post from crawl_private.community_posts where id=target;
  if post.id is not null then
   if post.participant_id<>me.id then raise exception 'Post not available'; end if;
   return jsonb_build_object('ok',true);
  end if;
  if body->>'kind'='photo' then
   file_path := e.id::text||'/'||me.id::text||'/'||target::text||'.jpg';
   if not exists(select 1 from storage.objects where bucket_id='crawl-photos' and name=file_path) then raise exception 'Photo has not been uploaded'; end if;
  end if;
  insert into crawl_private.community_posts(id,crawl_id,participant_id,venue_id,kind,message,path)
  values(target,e.id,me.id,(body->>'venue')::uuid,body->>'kind',btrim(coalesce(body->>'message','')),file_path);
 elsif op='remove_post' then
  update crawl_private.community_posts set removed_at=sent_at where id=(body->>'id')::uuid and crawl_id=e.id
   and removed_at is null and (participant_id=me.id or me.role='organiser');
  if not found then raise exception 'Post not available'; end if;
 elsif op='reaction' then
  select * into post from crawl_private.community_posts where id=(body->>'id')::uuid and crawl_id=e.id and removed_at is null
   and exists(select 1 from public.participants where id=participant_id and status='active');
  if post.id is null then raise exception 'Post not available'; end if;
  if coalesce((body->>'enabled')::boolean,false) then
   insert into crawl_private.community_reactions values(post.id,me.id,body->>'reaction') on conflict do nothing;
  else delete from crawl_private.community_reactions where post_id=post.id and participant_id=me.id and reaction=body->>'reaction';
  end if;
 elsif op='vote' then
  if cfg.voting_until is null or cfg.voting_until<=sent_at or cfg.awards_at is not null or e.status not in ('live','finished') then raise exception 'Voting is closed'; end if;
  target := (body->>'nominee')::uuid;
  if not exists(select 1 from public.participants where id=target and crawl_id=e.id and status='active' and id<>me.id) then raise exception 'Choose another participant'; end if;
  insert into crawl_private.santa_votes values(e.id,me.id,target,sent_at)
  on conflict(crawl_id,voter_id) do update set nominee_id=excluded.nominee_id,updated_at=excluded.updated_at;
 elsif op='native_avatar' then
   file_path := uid::text||'/avatar.jpg';
   if not exists(select 1 from storage.objects where bucket_id='crawl-avatars' and name=file_path) then raise exception 'Avatar has not been uploaded'; end if;
   update public.profiles set avatar_path=file_path,updated_at=sent_at where id=uid;
 elsif op='push_enable' then
  insert into crawl_private.push_devices(token,user_id,environment)
  values(lower(body->>'token'),uid,body->>'environment')
  on conflict(token) do update set user_id=excluded.user_id,environment=excluded.environment,updated_at=sent_at;
  return jsonb_build_object('ok',true);
 else
  if me.role<>'organiser' then raise exception 'Organiser access required' using errcode='42501'; end if;
  if op='new_year' then
   if not ((body->>'year')::int between e.year+1 and e.year+3) then raise exception 'Choose a future crawl year'; end if;
   insert into public.crawls(slug,name,edition,year,starts_at,sharing_starts_at,sharing_ends_at,status)
   values(body->>'year',e.name,e.edition+((body->>'year')::int-e.year),(body->>'year')::int,
    (body->>'starts_at')::timestamptz,(body->>'starts_at')::timestamptz-interval '1 hour',
    date_trunc('day',(body->>'starts_at')::timestamptz,'Pacific/Auckland')+interval '1 day'-interval '1 minute','draft')
   returning id into target;
   insert into public.participants(crawl_id,user_id,role) values(target,uid,'organiser');
  elsif op='community_settings' then
   insert into crawl_private.community_settings(crawl_id,voting_until,tradition,tribute,recap)
   values(e.id,(body->>'voting_until')::timestamptz,coalesce(body->>'tradition',''),coalesce(body->>'tribute',''),coalesce(body->>'recap',''))
   on conflict(crawl_id) do update set
    voting_until=case when community_settings.awards_at is null and body ? 'voting_until' then excluded.voting_until else community_settings.voting_until end,
    tradition=case when body ? 'tradition' then excluded.tradition else community_settings.tradition end,
    tribute=case when body ? 'tribute' then excluded.tribute else community_settings.tribute end,
    recap=case when body ? 'recap' then excluded.recap else community_settings.recap end;
  elsif op='publish_awards' then
   if e.status<>'finished' then raise exception 'Close the crawl before publishing awards'; end if;
   if cfg.awards_at is not null then return jsonb_build_object('ok',true); end if;
   if cfg.voting_until>sent_at then raise exception 'Close Best Santa voting before publishing awards'; end if;
   insert into crawl_private.crawl_awards(crawl_id,award,participant_id,winner_name,score)
   select e.id,award,participant_id,display_name,score from (
    select counted.*,dense_rank() over(partition by award order by score desc) ranking from (
     select 'best_santa' award,v.nominee_id participant_id,pf.display_name,count(*)::int score
     from crawl_private.santa_votes v join public.participants p on p.id=v.nominee_id and p.status='active'
     join public.participants voter on voter.id=v.voter_id and voter.status='active' join public.profiles pf on pf.id=p.user_id
     where v.crawl_id=e.id group by v.nominee_id,pf.display_name
     union all
     select 'route_champion',p.id,pf.display_name,count(*)::int
     from public.check_ins ci join public.participants p on p.id=ci.participant_id and p.status='active'
     join public.bars b on b.id=ci.bar_id and b.status not in ('removed','skipped') join public.profiles pf on pf.id=p.user_id
     where ci.crawl_id=e.id group by p.id,pf.display_name
     union all
     select 'water_champion',p.id,pf.display_name,count(*)::int
     from public.drink_logs d join public.participants p on p.id=d.participant_id and p.status='active' join public.profiles pf on pf.id=p.user_id
     where d.crawl_id=e.id and d.drink_type='water' and d.deleted_at is null group by p.id,pf.display_name
    ) counted
   ) ranked where ranking=1;
   insert into crawl_private.community_settings(crawl_id,awards_at) values(e.id,sent_at)
     on conflict(crawl_id) do update set awards_at=excluded.awards_at,voting_until=null;
  elsif op='schedule_reminder' then
   select * into venue from public.bars where id=(body->>'venue')::uuid and crawl_id=e.id and status not in ('removed','skipped','visited') and id is distinct from e.active_bar_id;
   if e.status not in ('scheduled','live') or venue.planned_arrival is null or venue.planned_arrival<=sent_at then raise exception 'Set a future arrival for the next venue'; end if;
   insert into crawl_private.push_jobs(crawl_id,bar_id,kind,title,message,scheduled_at)
   values(e.id,venue.id,'next_stop','Next watering hole',venue.name,greatest(sent_at,venue.planned_arrival-interval '10 minutes'))
   on conflict(crawl_id,bar_id,kind) do update set message=excluded.message,scheduled_at=excluded.scheduled_at;
  elsif op='push_announcement' then
   select id into target from public.announcements where id=(body->>'id')::uuid and crawl_id=e.id and dismissed_at is null
    and (expires_at is null or expires_at>sent_at);
   if target is null or e.status not in ('scheduled','live') then raise exception 'Announcement not available'; end if;
   insert into crawl_private.push_jobs(crawl_id,kind,title,message,scheduled_at)
   values(e.id,'announcement','Crawl announcement','Open 12 Bars of Xmas for the update.',sent_at);
  else raise exception 'Unknown action';
  end if;
  insert into public.admin_audit_logs(crawl_id,actor_id,action,target_id) values(e.id,uid,op,target);
 end if;
 insert into public.event_changes values(e.id,sent_at) on conflict(crawl_id) do update set changed_at=excluded.changed_at;
 return jsonb_build_object('ok',true);
end $$;
revoke all on function crawl_private.community_api(text,jsonb) from public,anon,authenticated;
grant execute on function crawl_private.community_api(text,jsonb) to authenticated;
create function public.crawl_community(op text, body jsonb default '{}'::jsonb) returns jsonb
language sql security invoker set search_path='' as $$ select crawl_private.community_api(op,body); $$;
revoke all on function public.crawl_community(text,jsonb) from public,anon;
grant execute on function public.crawl_community(text,jsonb) to authenticated;

create function crawl_private.push_work(op text, body jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
begin
 if op='claim' then
  perform pg_advisory_xact_lock(hashtextextended('xmas-push-outbox',0));
  return coalesce((with candidates as (
   select j.id job_id,d.token,d.environment,j.title,j.message,j.kind,j.scheduled_at
   from crawl_private.push_jobs j join public.crawls c on c.id=j.crawl_id and c.status in ('scheduled','live')
   join public.participants p on p.crawl_id=c.id and p.status='active'
   join crawl_private.push_devices d on d.user_id=p.user_id
   left join public.bars b on b.id=j.bar_id
   left join crawl_private.push_deliveries q on q.job_id=j.id and q.token=d.token
   where j.scheduled_at<=now() and j.scheduled_at>now()-interval '15 minutes'
    and (j.bar_id is null or (b.status not in ('removed','skipped','visited') and b.id is distinct from c.active_bar_id and b.planned_arrival>now()
       and j.scheduled_at>=b.planned_arrival-interval '10 minutes'))
    and (q.job_id is null or (q.state in ('sending','retry') and q.leased_at<now()-interval '90 seconds' and q.attempts<4))
   order by j.scheduled_at limit 100
  ), leased as (
   insert into crawl_private.push_deliveries(job_id,token,state)
   select job_id,token,'sending' from candidates
   on conflict(job_id,token) do update set state='sending',leased_at=now(),attempts=push_deliveries.attempts+1
   returning job_id,token
  ) select jsonb_agg(to_jsonb(c)) from candidates c join leased l using(job_id,token)),'[]');
 elsif op='ack' then
  update crawl_private.push_deliveries set state=body->>'state' where job_id=(body->>'job_id')::uuid and token=body->>'token' and state='sending';
  if body->>'state'='dead' then delete from crawl_private.push_devices where token=body->>'token'; end if;
  return jsonb_build_object('ok',true);
 end if;
 raise exception 'Unknown operation';
end $$;
revoke all on function crawl_private.push_work(text,jsonb) from public,anon,authenticated;
grant usage on schema crawl_private to service_role;
grant execute on function crawl_private.push_work(text,jsonb) to service_role;
create function public.crawl_push_work(op text,body jsonb default '{}'::jsonb) returns jsonb
language sql security invoker set search_path='' as $$ select crawl_private.push_work(op,body); $$;
revoke all on function public.crawl_push_work(text,jsonb) from public,anon,authenticated;
grant execute on function public.crawl_push_work(text,jsonb) to service_role;
