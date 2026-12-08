-- Run manually on staging only after setting Edge Function secrets and
-- verifying a test recipient. Never run this file in production by accident.
-- Replace both placeholders before execution. Keep the actual secret out of
-- source control and shell history; prefer Supabase Dashboard/Vault UI.
create extension if not exists pg_cron with schema pg_catalog;
create extension if not exists pg_net with schema extensions;

select vault.create_secret('https://YOUR_PROJECT_REF.supabase.co',
  'maestro_invoice_project_url');
select vault.create_secret('REPLACE_WITH_RANDOM_WORKER_SECRET',
  'maestro_invoice_worker_secret');

select cron.schedule('maestro-invoice-worker-hourly', '17 * * * *', $$
  select net.http_post(
    url := (select decrypted_secret from vault.decrypted_secrets
      where name='maestro_invoice_project_url') || '/functions/v1/invoice-worker',
    headers := jsonb_build_object('Content-Type','application/json',
      'x-maestro-worker-secret',
      (select decrypted_secret from vault.decrypted_secrets
        where name='maestro_invoice_worker_secret')),
    body := '{}'::jsonb
  );
$$);
