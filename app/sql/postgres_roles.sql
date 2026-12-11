-- Hardened least-privilege roles & credcheck password policy for PostgreSQL 16.
-- Run as superuser (postgres):
--   psql -U postgres -d campus -v admin_pw="'...'" -v rw_pw="'...'" -v ro_pw="'...'" -v repl_pw="'...'" -f postgres_roles.sql
-- Passwords come from AWS SSM Parameter Store at boot, never from git.

SET password_encryption = 'scram-sha-256';

CREATE EXTENSION IF NOT EXISTS credcheck;

ALTER SYSTEM SET credcheck.password_min_length = 13;
ALTER SYSTEM SET credcheck.password_min_special = 1;
ALTER SYSTEM SET credcheck.password_min_digit = 1;
ALTER SYSTEM SET credcheck.password_min_upper = 1;
ALTER SYSTEM SET credcheck.password_min_lower = 1;
SELECT pg_reload_conf();

CREATE ROLE admin LOGIN PASSWORD :admin_pw CREATEROLE;
CREATE ROLE app_rw LOGIN PASSWORD :rw_pw CONNECTION LIMIT 50;
CREATE ROLE app_ro LOGIN PASSWORD :ro_pw CONNECTION LIMIT 15;
CREATE ROLE replicator WITH REPLICATION LOGIN PASSWORD :repl_pw CONNECTION LIMIT 5;

REVOKE ALL ON DATABASE campus FROM PUBLIC;
GRANT CONNECT ON DATABASE campus TO admin, app_rw, app_ro;

REVOKE CREATE ON SCHEMA public FROM PUBLIC;
GRANT USAGE, CREATE ON SCHEMA public TO admin;
GRANT USAGE ON SCHEMA public TO app_rw, app_ro;

-- Schema created by admin (never by app_rw)
CREATE TABLE IF NOT EXISTS public.items (
    id SERIAL PRIMARY KEY,
    title VARCHAR(200) NOT NULL,
    description TEXT NOT NULL DEFAULT '',
    created_at TIMESTAMP NOT NULL DEFAULT (NOW() AT TIME ZONE 'UTC'),
    attachment_key VARCHAR(300),
    attachment_name VARCHAR(200),
    attachment_type VARCHAR(100)
);

ALTER TABLE public.items OWNER TO admin;
ALTER SEQUENCE public.items_id_seq OWNER TO admin;

-- Least-privilege DML only for app_rw (NO CREATE, NO DROP, NO TRUNCATE)
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM PUBLIC;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.items TO app_rw;
GRANT USAGE, SELECT ON SEQUENCE public.items_id_seq TO app_rw;

-- Read-only for app_ro
GRANT SELECT ON TABLE public.items TO app_ro;

ALTER DEFAULT PRIVILEGES FOR ROLE admin IN SCHEMA public
    GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO app_rw;
ALTER DEFAULT PRIVILEGES FOR ROLE admin IN SCHEMA public
    GRANT SELECT ON TABLES TO app_ro;
