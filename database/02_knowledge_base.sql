-- =====================================================================
-- 02_knowledge_base.sql  -  UNSTRUCTURED data source (vector store)
-- Questions it answers: policies, neighborhoods, process, "which is better"
-- =====================================================================

create extension if not exists vector;

create table if not exists public.property_knowledge_base (
  id          bigserial primary key,
  content     text         not null,
  embedding   vector(1536) not null,        -- text-embedding-3-small / ada-002 = 1536
  metadata    jsonb        not null default '{}'::jsonb,
  created_at  timestamptz  not null default now()
);

-- Approximate-nearest-neighbour index. The original project had none, so
-- every search scanned the whole table.
create index if not exists property_kb_embedding_idx
  on public.property_knowledge_base using hnsw (embedding vector_cosine_ops);

-- Index so metadata filters (e.g. {"doc_type":"policy"}) stay fast.
create index if not exists property_kb_metadata_idx
  on public.property_knowledge_base using gin (metadata);

-- n8n's Supabase Vector Store node requires EXACTLY this signature:
--   match_documents(filter jsonb, match_count int, query_embedding vector)
create or replace function public.match_documents(
  filter          jsonb,
  match_count     int,
  query_embedding vector
)
returns table (id bigint, content text, metadata jsonb, similarity float)
language sql
stable
as $$
  select d.id, d.content, d.metadata,
         1 - (d.embedding <=> query_embedding) as similarity
  from public.property_knowledge_base d
  where (filter is null or filter = '{}'::jsonb or d.metadata @> filter)
  order by d.embedding <=> query_embedding
  limit match_count
$$;

-- RLS on. n8n's vector node should use the SERVICE ROLE key (bypasses RLS),
-- so we deliberately add no public policy: anon can't read or write documents.
alter table public.property_knowledge_base enable row level security;

select pg_notify('pgrst', 'reload schema');
