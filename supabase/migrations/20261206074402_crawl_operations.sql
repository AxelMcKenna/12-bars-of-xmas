create extension if not exists pg_cron;
select cron.schedule('xmas-location-retention','* * * * *','select crawl_private.purge_locations()');

create table crawl_private.organiser_claims (
  crawl_id uuid primary key references public.crawls on delete cascade,
  token_hash bytea not null unique, expires_at timestamptz not null
);
alter table crawl_private.organiser_claims enable row level security;

create function crawl_private.claim_organiser(body jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
  uid uuid := auth.uid();
  claim crawl_private.organiser_claims%rowtype;
  e public.crawls%rowtype;
  token text := lower(btrim(coalesce(body->>'code','')));
  display text := btrim(coalesce(body->>'name',''));
  attempts_count integer;
  ts timestamptz := clock_timestamp();
begin
  if uid is null then raise exception 'Sign in required' using errcode='42501'; end if;
  perform pg_advisory_xact_lock(hashtextextended(uid::text,1));
  insert into crawl_private.invite_attempts values(uid,ts,1)
  on conflict(user_id) do update set attempts=case when invite_attempts.window_start<ts-interval '15 minutes' then 1 else invite_attempts.attempts+1 end,
  window_start=case when invite_attempts.window_start<ts-interval '15 minutes' then ts else invite_attempts.window_start end returning attempts into attempts_count;
  if attempts_count>10 then return jsonb_build_object('error','Too many attempts. Try again in 15 minutes.'); end if;
  if token !~ '^org_[a-f0-9]{48}$' then return jsonb_build_object('error','This organiser invitation is invalid or expired.'); end if;
  select * into e from public.crawls where slug=coalesce(body->>'slug','2026');
  if e.id is null then return jsonb_build_object('error','This organiser invitation is invalid or expired.'); end if;
  perform pg_advisory_xact_lock(hashtextextended(e.id::text,0));
  select * into claim from crawl_private.organiser_claims where crawl_id=e.id and token_hash=sha256(convert_to(token,'UTF8')) and expires_at>ts for update;
  if claim.crawl_id is null or exists(select 1 from public.participants where crawl_id=e.id and role='organiser' and status='active') then
    return jsonb_build_object('error','This organiser invitation is invalid or expired.');
  end if;
  if exists(select 1 from public.participants where crawl_id=e.id and user_id=uid and status<>'active') then
    return jsonb_build_object('error','Your event access has been removed.');
  end if;
  if not exists(select 1 from public.profiles where id=uid) then
    if length(display) not between 1 and 45 then return jsonb_build_object('error','Enter a display name.'); end if;
    insert into public.profiles(id,display_name) values(uid,display);
  end if;
  insert into public.participants(crawl_id,user_id,role) values(e.id,uid,'organiser')
  on conflict(crawl_id,user_id) do update set role='organiser';
  delete from crawl_private.organiser_claims where crawl_id=e.id;
  insert into public.admin_audit_logs(crawl_id,actor_id,action) values(e.id,uid,'claim_organiser');
  insert into public.event_changes values(e.id,ts) on conflict(crawl_id) do update set changed_at=excluded.changed_at;
  return jsonb_build_object('ok',true);
end $$;
revoke all on function crawl_private.claim_organiser(jsonb) from public, anon, authenticated;
grant execute on function crawl_private.claim_organiser(jsonb) to authenticated;
create function public.claim_crawl_organiser(body jsonb) returns jsonb
language sql security invoker set search_path='' as $$ select crawl_private.claim_organiser(body); $$;
revoke all on function public.claim_crawl_organiser(jsonb) from public, anon;
grant execute on function public.claim_crawl_organiser(jsonb) to authenticated;
