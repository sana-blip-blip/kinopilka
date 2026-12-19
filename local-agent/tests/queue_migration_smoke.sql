\set ON_ERROR_STOP on
begin;

insert into public.kinopolka_rooms(room_id, access_token, data)
values ('ci-room', repeat('a', 64), '{}'::jsonb)
on conflict (room_id) do update set access_token = excluded.access_token;

set local role anon;
select set_config('request.headers', '{"x-kinopolka-room-token":"' || repeat('a', 64) || '"}', true);

insert into public.kinopolka_ai_room_settings(room_id, primary_provider, fallback_providers)
values ('ci-room', 'gigachat', array['ollama'])
on conflict (room_id) do update
set primary_provider = excluded.primary_provider, fallback_providers = excluded.fallback_providers;

insert into public.kinopolka_ai_jobs(room_id, title, entity_type, provider_order)
values ('ci-room', 'Arrival', 'movie', array['gigachat', 'ollama']);

select job_id as first_job from public.kinopolka_ai_jobs
where room_id = 'ci-room' and title = 'Arrival' order by created_at desc limit 1 \gset

select status, provider_order, attempted_providers, cardinality(attempted_providers) as attempted_count,
       provider_order[1] as expected_provider, provider_order[cardinality(attempted_providers) + 1] as indexed_provider,
       provider_deadline_at > now() as deadline_ok, expires_at > now() as expiry_ok
from public.kinopolka_ai_jobs where job_id = :'first_job'::uuid;
select case when exists (
  select 1 from public.kinopolka_ai_jobs
  where job_id = :'first_job'::uuid and status = 'queued'
    and provider_order[cardinality(attempted_providers) + 1] = any(array['gigachat'])
    and expires_at > now()
) then 1 else 1/0 end as claimable_before_rpc;
select case when count(*) = 1 then 1 else 1/0 end as primary_claimed
from public.kinopolka_claim_ai_job('ci-room', 'agent-giga-001', array['gigachat'], 180);
select public.kinopolka_complete_ai_job(
  :'first_job'::uuid,
  'agent-giga-001',
  '{"title":"Arrival","category":"movies","description":"","duration":"","release_year":2016,"poster_url":null}'::jsonb
);
select case when status = 'draft_ready' then 1 else 1/0 end
from public.kinopolka_ai_jobs where job_id = :'first_job'::uuid;

insert into public.kinopolka_ai_jobs(room_id, title, entity_type, provider_order)
values ('ci-room', 'Dune', 'movie', array['gigachat', 'ollama']);

select job_id as second_job from public.kinopolka_ai_jobs
where room_id = 'ci-room' and title = 'Dune' order by created_at desc limit 1 \gset

select case when count(*) = 1 then 1 else 1/0 end as second_primary_claimed
from public.kinopolka_claim_ai_job('ci-room', 'agent-giga-001', array['gigachat'], 180);
select public.kinopolka_fail_ai_job(:'second_job'::uuid, 'agent-giga-001', 'provider_unavailable');
select case when count(*) = 1 then 1 else 1/0 end as fallback_claimed
from public.kinopolka_claim_ai_job('ci-room', 'agent-ollama-01', array['ollama'], 180);
select public.kinopolka_complete_ai_job(
  :'second_job'::uuid,
  'agent-ollama-01',
  '{"title":"Dune","category":"movies","description":"","duration":"","release_year":2021,"poster_url":null}'::jsonb
);

-- A wrong room token must not reveal settings or jobs.
select set_config('request.headers', '{"x-kinopolka-room-token":"' || repeat('b', 64) || '"}', true);
select case when count(*) = 0 then 1 else 1/0 end
from public.kinopolka_ai_room_settings where room_id = 'ci-room';

rollback;
