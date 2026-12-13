-- Publish service policy version 2026-11-24 matching assets/legal/service-policy.json
update public.service_policy_versions
set is_current = false
where is_current = true
  and version <> '2026-11-24';

insert into public.service_policy_versions (version, is_current, minimum_age, publication_ready)
values ('2026-11-24', true, 14, true)
on conflict (version) do update
set is_current = excluded.is_current,
    minimum_age = excluded.minimum_age,
    publication_ready = excluded.publication_ready;
