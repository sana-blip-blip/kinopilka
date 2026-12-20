-- Reliable long-running local Ollama jobs: renewable leases and explicit retry.
create or replace function public.kinopolka_heartbeat_ai_job(
  p_job_id uuid,
  p_agent_id text,
  p_lease_seconds integer default 180
) returns boolean
language plpgsql security definer
set search_path = pg_catalog, public
as $$
declare
  v_job public.kinopolka_ai_jobs%rowtype;
begin
  if p_lease_seconds < 60 or p_lease_seconds > 300 then
    raise exception 'lease_seconds_invalid' using errcode = '22023';
  end if;
  select * into v_job
  from public.kinopolka_ai_jobs
  where job_id = p_job_id
  for update;
  if not found or not public.kinopolka_ai_room_token_valid(v_job.room_id) then
    raise exception 'job_not_found_or_unauthorized' using errcode = '42501';
  end if;
  if v_job.status <> 'processing'
     or v_job.lease_owner <> p_agent_id
     or v_job.lease_expires_at <= now() then
    return false;
  end if;
  update public.kinopolka_ai_jobs
    set lease_expires_at = now() + make_interval(secs => p_lease_seconds),
        provider_deadline_at = now() + make_interval(secs => p_lease_seconds),
        updated_at = now()
    where job_id = p_job_id;
  return true;
end;
$$;

create or replace function public.kinopolka_retry_ai_job(p_job_id uuid)
returns boolean
language plpgsql security definer
set search_path = pg_catalog, public
as $$
declare
  v_job public.kinopolka_ai_jobs%rowtype;
begin
  select * into v_job
  from public.kinopolka_ai_jobs
  where job_id = p_job_id
  for update;
  if not found or not public.kinopolka_ai_room_token_valid(v_job.room_id) then
    raise exception 'job_not_found_or_unauthorized' using errcode = '42501';
  end if;
  if v_job.status not in ('failed', 'cancelled') then
    return false;
  end if;
  update public.kinopolka_ai_jobs
    set status = 'queued',
        attempted_providers = '{}'::text[],
        assigned_provider = null,
        lease_owner = null,
        lease_expires_at = null,
        provider_deadline_at = now(),
        result = null,
        last_error_code = null,
        expires_at = now() + interval '7 days',
        updated_at = now()
    where job_id = p_job_id;
  return true;
end;
$$;

revoke all on function public.kinopolka_heartbeat_ai_job(uuid, text, integer) from public, authenticated;
revoke all on function public.kinopolka_retry_ai_job(uuid) from public, authenticated;
grant execute on function public.kinopolka_heartbeat_ai_job(uuid, text, integer) to anon;
grant execute on function public.kinopolka_retry_ai_job(uuid) to anon;
