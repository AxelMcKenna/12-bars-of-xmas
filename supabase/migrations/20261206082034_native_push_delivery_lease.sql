create or replace function crawl_private.push_work(op text, body jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare jobs jsonb;
begin
 if op='claim' then
  perform pg_advisory_xact_lock(hashtextextended('xmas-push-outbox',0));
  with candidates as (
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
  ) select coalesce(jsonb_agg(to_jsonb(c)),'[]') into jobs from candidates c join leased l using(job_id,token);
  return jobs;
 elsif op='ack' then
  update crawl_private.push_deliveries set state=body->>'state' where job_id=(body->>'job_id')::uuid and token=body->>'token' and state='sending';
  if body->>'state'='dead' then delete from crawl_private.push_devices where token=body->>'token'; end if;
  return jsonb_build_object('ok',true);
 end if;
 raise exception 'Unknown operation';
end $$;
