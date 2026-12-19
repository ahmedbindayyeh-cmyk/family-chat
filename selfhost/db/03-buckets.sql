-- Run after the storage service has started (it creates storage.buckets).
-- Storage buckets (public read, uploads go through the functions with the service key).
insert into storage.buckets (id, name, public, file_size_limit) values
  ('photos','photos',true, 8388608), ('voice','voice',true, 10485760), ('videos','videos',true, 52428800)
on conflict (id) do nothing;
