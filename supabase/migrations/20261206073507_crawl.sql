create schema if not exists crawl_private;
revoke all on schema crawl_private from public, anon, authenticated;
grant usage on schema crawl_private to authenticated;

create table public.profiles (
  id uuid primary key references auth.users on delete cascade,
  display_name text not null check (length(btrim(display_name)) between 1 and 45),
  avatar_path text, created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);
create table public.crawls (
  id uuid primary key default gen_random_uuid(), slug text not null unique, name text not null,
  edition integer not null, year integer not null, timezone text not null default 'Pacific/Auckland',
  starts_at timestamptz not null, sharing_starts_at timestamptz not null, sharing_ends_at timestamptz not null,
  status text not null default 'draft' check (status in ('draft','scheduled','live','finished')),
  active_bar_id uuid, organiser_contact text, taxi_url text, rideshare_url text,
  created_at timestamptz not null default now(), check (sharing_starts_at < sharing_ends_at)
);
create table public.participants (
  id uuid primary key default gen_random_uuid(), crawl_id uuid not null references public.crawls on delete cascade,
  user_id uuid not null references auth.users on delete cascade, role text not null default 'participant' check(role in ('participant','organiser')),
  status text not null default 'active' check(status in ('active','removed','banned')),
  location_sharing_enabled boolean not null default false, share_drink_total boolean not null default false,
  quick_drink text check (quick_drink in ('beer','cider','wine','cocktail','shot','other_alcohol','other_non_alcohol')),
  joined_at timestamptz not null default now(), unique(crawl_id,user_id), unique(crawl_id,id)
);
create table public.bars (
  id uuid primary key default gen_random_uuid(), crawl_id uuid not null references public.crawls on delete cascade,
  position integer not null check(position > 0), name text not null check(length(btrim(name)) between 1 and 100),
  address text check(length(address) <= 240), latitude double precision check(latitude between -90 and 90),
  longitude double precision check(longitude between -180 and 180), planned_arrival timestamptz,
  status text not null default 'upcoming' check(status in ('upcoming','visited','optional','skipped','removed')),
  created_at timestamptz not null default now(), unique(crawl_id,id), check((latitude is null) = (longitude is null))
);
alter table public.crawls add foreign key (id,active_bar_id) references public.bars(crawl_id,id);
create index bars_route on public.bars(crawl_id,position,id);

create table public.participant_locations (
  participant_id uuid primary key, crawl_id uuid not null, latitude double precision not null check(latitude between -90 and 90),
  longitude double precision not null check(longitude between -180 and 180), accuracy_metres double precision not null check(accuracy_metres between 0 and 100000),
  captured_at timestamptz not null, received_at timestamptz not null default now(),
  foreign key(crawl_id,participant_id) references public.participants(crawl_id,id) on delete cascade
);
create table public.check_ins (
  id uuid primary key, participant_id uuid not null, crawl_id uuid not null, bar_id uuid not null,
  checked_in_at timestamptz not null, unique(participant_id,bar_id),
  foreign key(crawl_id,participant_id) references public.participants(crawl_id,id) on delete cascade,
  foreign key(crawl_id,bar_id) references public.bars(crawl_id,id)
);
create index check_ins_venue on public.check_ins(crawl_id,bar_id);
create table public.drink_logs (
  id uuid primary key, crawl_id uuid not null, participant_id uuid not null,
  drink_type text not null check(drink_type in ('beer','cider','wine','cocktail','shot','other_alcohol','water','other_non_alcohol')),
  logged_at timestamptz not null, received_at timestamptz not null default now(), deleted_at timestamptz,
  foreign key(crawl_id,participant_id) references public.participants(crawl_id,id) on delete cascade
);
create index drink_owner on public.drink_logs(participant_id,logged_at desc);
create table public.announcements (
 id uuid primary key default gen_random_uuid(), crawl_id uuid not null references public.crawls on delete cascade,
 author_id uuid references auth.users on delete set null, message text not null check(length(btrim(message)) between 1 and 480),
 created_at timestamptz not null default now(), expires_at timestamptz, dismissed_at timestamptz
);
create table public.invitations (
 id uuid primary key default gen_random_uuid(), crawl_id uuid not null references public.crawls on delete cascade,
 token_hash bytea not null unique, expires_at timestamptz not null, max_uses integer check(max_uses between 1 and 100),
 uses integer not null default 0, revoked_at timestamptz, created_at timestamptz not null default now()
);
create table public.admin_audit_logs (
 id uuid primary key default gen_random_uuid(), crawl_id uuid not null references public.crawls on delete cascade,
 actor_id uuid references auth.users on delete set null, action text not null, target_id uuid, metadata jsonb not null default '{}',
 created_at timestamptz not null default now()
);
create table crawl_private.invite_attempts (
 user_id uuid primary key references auth.users on delete cascade, window_start timestamptz not null, attempts integer not null
);
create table public.event_changes (
 crawl_id uuid primary key references public.crawls on delete cascade, changed_at timestamptz not null default now()
);

do $$
declare table_name text;
begin
 foreach table_name in array array['profiles','crawls','participants','bars','participant_locations','check_ins','drink_logs','announcements','invitations','admin_audit_logs','event_changes'] loop
   execute format('alter table public.%I enable row level security',table_name);
   execute format('revoke all on public.%I from anon, authenticated',table_name);
 end loop;
end $$;
alter table crawl_private.invite_attempts enable row level security;

create function crawl_private.can_read_event(event_id uuid) returns boolean
language sql stable security definer set search_path = '' as $$
 select exists(select 1 from public.participants p join public.crawls c on c.id=p.crawl_id
 where p.user_id=auth.uid() and p.crawl_id=event_id and p.status='active' and (c.status <> 'draft' or p.role='organiser'));
$$;
revoke all on function crawl_private.can_read_event(uuid) from public;
grant execute on function crawl_private.can_read_event(uuid) to authenticated;
grant select on public.event_changes to authenticated;
create policy event_summaries on public.event_changes for select to authenticated using (crawl_private.can_read_event(crawl_id));
alter publication supabase_realtime add table public.event_changes;

create function crawl_private.event_api(op text, body jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
 uid uuid := auth.uid();
 e public.crawls%rowtype;
 me public.participants%rowtype;
 invite public.invitations%rowtype;
 prof public.profiles%rowtype;
 venue public.bars%rowtype;
 target public.participants%rowtype;
 target_id uuid;
 event_slug text := coalesce(body->>'slug','2026');
 happened timestamptz;
 token text;
 attempt_count integer;
 direction integer;
 neighbour public.bars%rowtype;
 result jsonb := '{}'::jsonb;
 new_status text;
 state_at timestamptz := clock_timestamp();
begin
 if uid is null then raise exception 'Sign in required' using errcode = '42501'; end if;
 select * into prof from public.profiles where id=uid;
 if op='bootstrap' then
   select p.* into me from public.participants p join public.crawls c on c.id=p.crawl_id
   where p.user_id=uid and c.slug=event_slug and p.status='active' and (c.status<>'draft' or p.role='organiser');
   return jsonb_build_object('profile',case when prof.id is not null then to_jsonb(prof) end,'member',me.id is not null);
 end if;
 if op='join' then
   perform pg_advisory_xact_lock(hashtextextended(uid::text,1));
   insert into crawl_private.invite_attempts values(uid,state_at,1)
   on conflict(user_id) do update set attempts=case when invite_attempts.window_start < state_at-interval '15 minutes' then 1 else invite_attempts.attempts+1 end,
   window_start=case when invite_attempts.window_start < state_at-interval '15 minutes' then state_at else invite_attempts.window_start end returning attempts into attempt_count;
   if attempt_count>10 then return jsonb_build_object('error','Too many attempts. Try again in 15 minutes.'); end if;
   token := lower(btrim(coalesce(body->>'code','')));
   if length(token)<>24 then return jsonb_build_object('error','Enter a valid invitation code.'); end if;
   select i.* into invite from public.invitations i join public.crawls c on c.id=i.crawl_id
   where i.token_hash=sha256(convert_to(token,'UTF8')) and i.revoked_at is null and i.expires_at>state_at and c.slug=event_slug and c.status in ('scheduled','live') for update of i;
   if invite.id is null then return jsonb_build_object('error','This invitation is invalid or expired.'); end if;
   select * into me from public.participants where crawl_id=invite.crawl_id and user_id=uid;
   if me.id is not null then
     if me.status<>'active' then return jsonb_build_object('error','Your event access has been removed.'); end if;
     return jsonb_build_object('ok',true);
   end if;
   if invite.max_uses is not null and invite.uses>=invite.max_uses then return jsonb_build_object('error','This invitation has no uses left.'); end if;
   if prof.id is null then
     insert into public.profiles(id,display_name) values(uid,btrim(coalesce(body->>'name','')));
   end if;
   insert into public.participants(crawl_id,user_id) values(invite.crawl_id,uid);
   update public.invitations set uses=uses+1 where id=invite.id;
   insert into public.event_changes values(invite.crawl_id,state_at) on conflict(crawl_id) do update set changed_at=excluded.changed_at;
   return jsonb_build_object('ok',true);
 end if;

 select * into e from public.crawls where slug=event_slug;
 if e.id is null then raise exception 'Event not available' using errcode='42501'; end if;
 if op <> 'snapshot' then
   perform pg_advisory_xact_lock(hashtextextended(e.id::text,0));
   select * into e from public.crawls where id=e.id;
   state_at := clock_timestamp();
 end if;
 select * into me from public.participants where crawl_id=e.id and user_id=uid and status='active';
 if me.id is null or (e.status='draft' and me.role<>'organiser') then raise exception 'Event access required' using errcode='42501'; end if;

 if op='snapshot' then
   return jsonb_build_object(
    'event',to_jsonb(e), 'me',to_jsonb(me), 'profile',to_jsonb(prof),
    'bars',coalesce((select jsonb_agg(to_jsonb(b)||jsonb_build_object('checkins',(
     select count(*) from public.check_ins ci join public.participants k on k.id=ci.participant_id and k.status='active' where ci.bar_id=b.id
    )) order by b.position,b.id) from public.bars b where b.crawl_id=e.id and b.status<>'removed'),'[]'),
    'checkins',coalesce((select jsonb_agg(to_jsonb(ci) order by ci.checked_in_at desc) from public.check_ins ci where ci.participant_id=me.id),'[]'),
    'drinks',coalesce((select jsonb_agg(to_jsonb(d) order by d.logged_at desc,d.id) from public.drink_logs d where d.participant_id=me.id and d.deleted_at is null),'[]'),
    'announcements',coalesce((select jsonb_agg(to_jsonb(a) order by a.created_at desc) from public.announcements a where a.crawl_id=e.id and a.dismissed_at is null and (me.role='organiser' or a.expires_at is null or a.expires_at>state_at)),'[]'),
    'locations',case when e.status in ('scheduled','live') and state_at>=e.sharing_starts_at and state_at<e.sharing_ends_at then coalesce((
      select jsonb_agg(to_jsonb(l)) from public.participant_locations l join public.participants p on p.id=l.participant_id
      where l.crawl_id=e.id and p.status='active' and p.location_sharing_enabled and l.received_at>state_at-interval '15 minutes'
     ),'[]') else '[]'::jsonb end,
    'scoreboard',coalesce((select jsonb_agg(row_data order by bars desc,water desc,row_data->>'name',row_data->>'id') from (
      select jsonb_build_object('id',p.id,'name',coalesce(pf.display_name,'Santa'),'avatar_path',pf.avatar_path,'bars',ci.bars,'water',d.water,
       'drinks',case when p.share_drink_total then d.drinks end,
       'checkin',ci.latest) as row_data, ci.bars, d.water
      from public.participants p left join public.profiles pf on pf.id=p.user_id
      cross join lateral (select count(*) as bars,(array_agg(b.name order by cc.checked_in_at desc,cc.id))[1] as latest
       from public.check_ins cc join public.bars b on b.id=cc.bar_id where cc.participant_id=p.id and b.status<>'removed') ci
      cross join lateral (select count(*) filter(where drink_type='water') water,count(*) filter(where drink_type in ('beer','cider','wine','cocktail','shot','other_alcohol')) drinks
       from public.drink_logs d where d.participant_id=p.id and d.deleted_at is null) d
      where p.crawl_id=e.id and p.status='active'
     ) ranked),'[]'),
    'people',case when me.role='organiser' then coalesce((select jsonb_agg(jsonb_build_object('id',p.id,'role',p.role,'status',p.status,'name',coalesce(pf.display_name,'Santa')) order by p.joined_at)
       from public.participants p left join public.profiles pf on pf.id=p.user_id where p.crawl_id=e.id),'[]') else '[]'::jsonb end,
    'invites',case when me.role='organiser' then coalesce((select jsonb_agg(to_jsonb(i)-'token_hash' order by i.created_at desc)
       from public.invitations i where i.crawl_id=e.id),'[]') else '[]'::jsonb end
   );
 end if;

 if op in ('drink','undo','checkin') then
   happened := (body->>'at')::timestamptz;
   if happened is null or happened<e.starts_at-interval '2 hours' or happened>state_at+interval '2 minutes' then raise exception 'This action is outside the crawl'; end if;
   if e.status='finished' then
     select max(created_at) into happened from public.admin_audit_logs where crawl_id=e.id and action='finish';
     if happened is null or (body->>'at')::timestamptz>happened or state_at>happened+interval '3 days' then raise exception 'The crawl has finished'; end if;
   elsif e.status<>'live' then raise exception 'The crawl is not live yet';
   end if;
   if op='drink' then
     insert into public.drink_logs(id,crawl_id,participant_id,drink_type,logged_at)
     values((body->>'id')::uuid,e.id,me.id,body->>'type',(body->>'at')::timestamptz) on conflict(id) do nothing;
     if not exists(select 1 from public.drink_logs where id=(body->>'id')::uuid and participant_id=me.id and drink_type=body->>'type') then raise exception 'This log could not be saved'; end if;
   elsif op='undo' then
     update public.drink_logs set deleted_at=coalesce(deleted_at,state_at) where id=(body->>'target')::uuid and participant_id=me.id;
     if not found then raise exception 'This entry was not found'; end if;
   else
     select * into venue from public.bars where id=(body->>'bar')::uuid and crawl_id=e.id and status not in ('skipped','removed');
     if venue.id is null then raise exception 'This stop is unavailable'; end if;
     insert into public.check_ins values((body->>'id')::uuid,me.id,e.id,venue.id,(body->>'at')::timestamptz) on conflict do nothing;
     if not exists(select 1 from public.check_ins where participant_id=me.id and bar_id=venue.id) then raise exception 'Check-in could not be saved'; end if;
   end if;
 elsif op='privacy' then
   update public.participants set share_drink_total=coalesce((body->>'share')::boolean,share_drink_total),
     quick_drink=case when body ? 'quick' then nullif(body->>'quick','') else quick_drink end where id=me.id;
 elsif op='profile' then
   if body ? 'avatar' and body->>'avatar' is not null and body->>'avatar' <> uid::text||'/avatar.webp' then raise exception 'Invalid avatar path'; end if;
   insert into public.profiles(id,display_name,avatar_path) values(uid,coalesce(nullif(btrim(body->>'name'),''),prof.display_name),case when body ? 'avatar' then body->>'avatar' else prof.avatar_path end)
   on conflict(id) do update set display_name=excluded.display_name,avatar_path=excluded.avatar_path,updated_at=state_at;
 elsif op in ('share_location','location') then
   if op='share_location' and not coalesce((body->>'enabled')::boolean,false) then
     update public.participants set location_sharing_enabled=false where id=me.id;
     delete from public.participant_locations where participant_id=me.id;
   else
     if e.status not in ('scheduled','live') or state_at<e.sharing_starts_at or state_at>=e.sharing_ends_at then raise exception 'The location sharing window is closed'; end if;
     if op='share_location' then
       update public.participants set location_sharing_enabled=true where id=me.id;
     else
       if not me.location_sharing_enabled then raise exception 'Location sharing is off' using errcode='42501'; end if;
       happened := (body->>'captured')::timestamptz;
       if happened is null or happened<state_at-interval '2 minutes' or happened>state_at+interval '30 seconds' then raise exception 'Get a fresh location and try again'; end if;
       insert into public.participant_locations values(me.id,e.id,(body->>'lat')::double precision,(body->>'lng')::double precision,(body->>'accuracy')::double precision,happened,state_at)
       on conflict(participant_id) do update set latitude=excluded.latitude,longitude=excluded.longitude,accuracy_metres=excluded.accuracy_metres,captured_at=excluded.captured_at,received_at=excluded.received_at
       where participant_locations.captured_at<excluded.captured_at;
     end if;
   end if;
 else
   if me.role<>'organiser' then raise exception 'Organiser access required' using errcode='42501'; end if;
   if op='event_update' then
     new_status := coalesce(body->>'status',e.status);
     if e.status='finished' and new_status<>'finished' then raise exception 'Finished events cannot be reopened'; end if;
     update public.crawls set status=new_status,sharing_starts_at=coalesce((body->>'sharing_starts_at')::timestamptz,e.sharing_starts_at),
       sharing_ends_at=coalesce((body->>'sharing_ends_at')::timestamptz,e.sharing_ends_at),
       organiser_contact=case when body ? 'contact' then nullif(btrim(body->>'contact'),'') else e.organiser_contact end,
       taxi_url=case when body ? 'taxi' then nullif(body->>'taxi','') else e.taxi_url end,
       rideshare_url=case when body ? 'rideshare' then nullif(body->>'rideshare','') else e.rideshare_url end
       where id=e.id returning * into e;
     if new_status in ('finished','draft') or state_at<e.sharing_starts_at or state_at>=e.sharing_ends_at then
       delete from public.participant_locations where crawl_id=e.id;
       update public.participants set location_sharing_enabled=false where crawl_id=e.id and location_sharing_enabled;
     end if;
     if new_status='finished' and not exists(select 1 from public.admin_audit_logs where crawl_id=e.id and action='finish') then
       insert into public.admin_audit_logs(crawl_id,actor_id,action,created_at) values(e.id,uid,'finish',state_at);
     end if;
   elsif op in ('active_bar','bar_change','bar_order') then
     target_id := (body->>'id')::uuid;
     if target_id is not null then select * into venue from public.bars where id=target_id and crawl_id=e.id and status<>'removed'; end if;
     if target_id is not null and venue.id is null then raise exception 'Venue not available'; end if;
     if op='active_bar' then
       if venue.id is null or venue.status='skipped' then raise exception 'Choose an available venue'; end if;
       update public.bars set status='visited' where id=e.active_bar_id and id<>venue.id and status='upcoming';
       update public.bars set status='upcoming' where id=venue.id and status='visited';
       update public.crawls set active_bar_id=venue.id where id=e.id;
     elsif op='bar_change' then
       new_status := coalesce(body->>'status','upcoming');
       if venue.id is null then
         insert into public.bars(crawl_id,position,name,address,latitude,longitude,planned_arrival,status)
         values(e.id,coalesce((select max(position) from public.bars where crawl_id=e.id),0)+1,btrim(body->>'name'),nullif(body->>'address',''),(body->>'lat')::double precision,(body->>'lng')::double precision,(body->>'arrival')::timestamptz,new_status)
         returning id into target_id;
       else
         if new_status in ('skipped','removed') and e.active_bar_id=venue.id then update public.crawls set active_bar_id=null where id=e.id; end if;
         update public.bars set name=coalesce(nullif(btrim(body->>'name'),''),name),address=case when body ? 'address' then nullif(body->>'address','') else address end,
           latitude=case when body ? 'lat' then (body->>'lat')::double precision else latitude end,
           longitude=case when body ? 'lng' then (body->>'lng')::double precision else longitude end,
           planned_arrival=case when body ? 'arrival' then (body->>'arrival')::timestamptz else planned_arrival end,status=new_status where id=venue.id;
       end if;
     else
       if venue.id is null then raise exception 'Choose a venue'; end if;
       direction := (body->>'direction')::integer;
       if direction not in (-1,1) or direction is null then raise exception 'Invalid movement'; end if;
       if direction=-1 then select * into neighbour from public.bars where crawl_id=e.id and status<>'removed' and position<venue.position order by position desc limit 1;
       else select * into neighbour from public.bars where crawl_id=e.id and status<>'removed' and position>venue.position order by position limit 1; end if;
       update public.bars set position=case when id=venue.id then neighbour.position else venue.position end
       where neighbour.id is not null and id in (venue.id,neighbour.id);
     end if;
   elsif op='invite_create' then
     token := replace(gen_random_uuid()::text,'-','');
     token := substr(token,1,24);
     insert into public.invitations(crawl_id,token_hash,expires_at,max_uses)
     values(e.id,sha256(convert_to(token,'UTF8')),coalesce((body->>'expires')::timestamptz,state_at+interval '7 days'),(body->>'uses')::integer) returning id into target_id;
     result := jsonb_build_object('code',token);
   elsif op='invite_revoke' then
     target_id := (body->>'id')::uuid;
     update public.invitations set revoked_at=state_at where id=target_id and crawl_id=e.id;
     if not found then raise exception 'Invitation not found'; end if;
   elsif op='person_update' then
     target_id := (body->>'id')::uuid;
     select * into target from public.participants where id=target_id and crawl_id=e.id;
     if target.id is null or target.user_id=uid then raise exception 'Choose another participant'; end if;
     update public.participants set role=coalesce(body->>'role',role),status=coalesce(body->>'status',status),
       location_sharing_enabled=case when body->>'status' in ('removed','banned') then false else location_sharing_enabled end where id=target_id;
     if body->>'status' in ('removed','banned') then delete from public.participant_locations where participant_id=target_id; end if;
   elsif op='announcement' then
     target_id := (body->>'id')::uuid;
     if target_id is null then
       insert into public.announcements(crawl_id,author_id,message,expires_at) values(e.id,uid,btrim(body->>'message'),(body->>'expires')::timestamptz) returning id into target_id;
     else
       update public.announcements set message=coalesce(nullif(btrim(body->>'message'),''),message),
       expires_at=case when body ? 'expires' then (body->>'expires')::timestamptz else expires_at end,
       dismissed_at=case when body->>'remove'='true' then state_at else dismissed_at end where id=target_id and crawl_id=e.id;
       if not found then raise exception 'Announcement not found'; end if;
     end if;
   else raise exception 'Unknown action';
   end if;
   insert into public.admin_audit_logs(crawl_id,actor_id,action,target_id) values(e.id,uid,op,target_id);
 end if;

 insert into public.event_changes values(e.id,state_at) on conflict(crawl_id) do update set changed_at=excluded.changed_at;
 return result||jsonb_build_object('ok',true);
end $$;
revoke all on function crawl_private.event_api(text,jsonb) from public, anon, authenticated;
grant execute on function crawl_private.event_api(text,jsonb) to authenticated;
create function public.crawl_event(op text, body jsonb default '{}'::jsonb) returns jsonb
language sql security invoker set search_path = '' as $$ select crawl_private.event_api(op,body); $$;
revoke all on function public.crawl_event(text,jsonb) from public, anon;
grant execute on function public.crawl_event(text,jsonb) to authenticated;

create function crawl_private.purge_locations() returns void
language sql security definer set search_path = '' as $$
 delete from public.participant_locations l using public.crawls c
 where l.crawl_id=c.id and (c.status not in ('live','scheduled') or now()>=c.sharing_ends_at or l.received_at<now()-interval '15 minutes');
 update public.participants p set location_sharing_enabled=false from public.crawls c
 where p.crawl_id=c.id and p.location_sharing_enabled and (c.status not in ('live','scheduled') or now()>=c.sharing_ends_at);
$$;
revoke all on function crawl_private.purge_locations() from public, anon, authenticated;

insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values('crawl-avatars','crawl-avatars',false,300000,array['image/webp']);
create function crawl_private.can_view_avatar(owner_id text) returns boolean
language sql stable security definer set search_path='' as $$
 select owner_id=auth.uid()::text or exists (
   select 1 from public.participants me join public.participants other on me.crawl_id=other.crawl_id
   where me.user_id=auth.uid() and me.status='active' and other.status='active' and other.user_id::text=owner_id
     and crawl_private.can_read_event(me.crawl_id)
 );
$$;
revoke all on function crawl_private.can_view_avatar(text) from public;
grant execute on function crawl_private.can_view_avatar(text) to authenticated;
create policy avatar_select on storage.objects for select to authenticated
using(bucket_id='crawl-avatars' and crawl_private.can_view_avatar((storage.foldername(name))[1]));
create policy avatar_insert on storage.objects for insert to authenticated
with check(bucket_id='crawl-avatars' and name=auth.uid()::text||'/avatar.webp');
create policy avatar_update on storage.objects for update to authenticated
using(bucket_id='crawl-avatars' and name=auth.uid()::text||'/avatar.webp')
with check(bucket_id='crawl-avatars' and name=auth.uid()::text||'/avatar.webp');
create policy avatar_delete on storage.objects for delete to authenticated
using(bucket_id='crawl-avatars' and name=auth.uid()::text||'/avatar.webp');

insert into public.crawls(slug,name,edition,year,starts_at,sharing_starts_at,sharing_ends_at,status)
values('2026','12 Bars of Xmas',16,2026,'2026-12-19 13:00:00+13','2026-12-19 12:00:00+13','2026-12-19 23:59:00+13','scheduled');
insert into public.bars(crawl_id,position,name,status)
select c.id,v.position,v.name,case when v.position in(2,8) then 'optional' else 'upcoming' end
from public.crawls c cross join (values (1,'Southern Cross'),(2,'Havana'),(3,'Rogue & Vagabond'),(4,'Scopa'),(5,'Bristol'),(6,'JJ Murphys'),(7,'LBQ'),(8,'Arborist'),(9,'Heineken'),(10,'R Bar'),(11,'El Barrio'),(12,'Dirty Little Secret'),(13,'Welsh Bar')) v(position,name) where c.slug='2026';
