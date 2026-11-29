-- =====================================================================
-- 04 · Ejecutar la Edge Function cada 5 minutos
-- En el SQL Editor reemplaza TU_PROJECT_REF y TU_CRON_SECRET.
-- No subas a GitHub este archivo con la clave real.
-- =====================================================================

create extension if not exists pg_cron;
create extension if not exists pg_net;

-- La URL y la clave se guardan cifradas en Vault.
select vault.create_secret(
  'https://TU_PROJECT_REF.supabase.co',
  'sae_project_url'
);

select vault.create_secret(
  'TU_CRON_SECRET',
  'sae_cron_secret'
);

select cron.schedule(
  'sae-enviar-notificaciones',
  '*/5 * * * *',
  $$
  select net.http_post(
    url := (
      select decrypted_secret from vault.decrypted_secrets
      where name = 'sae_project_url'
    ) || '/functions/v1/enviar-notificaciones',
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'Authorization', 'Bearer ' || (
        select decrypted_secret from vault.decrypted_secrets
        where name = 'sae_cron_secret'
      )
    ),
    body := '{}'::jsonb
  );
  $$
);

-- Ver ejecuciones:  select * from cron.job_run_details order by start_time desc limit 10;
-- Detenerlo:        select cron.unschedule('sae-enviar-notificaciones');