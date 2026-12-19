-- Runs once, on the database's first start: gives the service roles the generated password.
\set pgpass `echo "$POSTGRES_PASSWORD"`
alter user authenticator with password :'pgpass';
alter user supabase_storage_admin with password :'pgpass';
alter user supabase_admin with password :'pgpass';
