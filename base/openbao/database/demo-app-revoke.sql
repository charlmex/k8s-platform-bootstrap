SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE usename = '{{name}}';
SET LOCAL ROLE openbao_users;
DROP ROLE IF EXISTS "{{name}}";
