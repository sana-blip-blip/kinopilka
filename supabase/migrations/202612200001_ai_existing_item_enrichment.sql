-- Optional target metadata for enriching an existing library item.
-- Existing create-card jobs remain compatible: both columns are nullable.
alter table public.kinopolka_ai_jobs
  add column if not exists target_item_id text,
  add column if not exists existing_data jsonb;

alter table public.kinopolka_ai_jobs
  drop constraint if exists kinopolka_ai_jobs_target_item_valid;

alter table public.kinopolka_ai_jobs
  add constraint kinopolka_ai_jobs_target_item_valid check (
    (target_item_id is null and existing_data is null)
    or (
      target_item_id is not null
      and char_length(target_item_id) between 1 and 100
      and target_item_id ~ '^[A-Za-z0-9_-]+$'
      and jsonb_typeof(existing_data) = 'object'
      and octet_length(existing_data::text) <= 10000
    )
  );

comment on column public.kinopolka_ai_jobs.target_item_id is
  'Existing room library item ID to enrich after human approval; null means create a new item.';
comment on column public.kinopolka_ai_jobs.existing_data is
  'Small metadata snapshot supplied to the local model for an existing-item enrichment job.';
