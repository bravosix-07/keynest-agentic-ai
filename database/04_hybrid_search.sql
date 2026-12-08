-- =====================================================================
-- 04_hybrid_search.sql  -  ENHANCEMENT: keyword + vector search
-- Embeddings are weak on exact terms ("no-fee", "KN-AUS-004", "HOA").
-- Hybrid search merges full-text rank and vector rank (Reciprocal Rank Fusion).
-- =====================================================================

alter table public.property_knowledge_base
  add column if not exists fts tsvector
  generated always as (to_tsvector('english', content)) stored;

create index if not exists property_kb_fts_idx
  on public.property_knowledge_base using gin (fts);

create or replace function public.hybrid_match_documents(
  query_text      text,
  query_embedding vector,
  match_count     int   default 5,
  filter          jsonb default '{}'::jsonb,
  rrf_k           int   default 60          -- standard RRF damping constant
)
returns table (id bigint, content text, metadata jsonb, score float)
language sql
stable
as $$
  with vec as (
    select d.id, row_number() over (order by d.embedding <=> query_embedding) as rnk
    from public.property_knowledge_base d
    where (filter is null or filter = '{}'::jsonb or d.metadata @> filter)
    order by d.embedding <=> query_embedding
    limit match_count * 4
  ),
  kw as (
    select d.id, row_number() over (order by ts_rank_cd(d.fts, websearch_to_tsquery('english', query_text)) desc) as rnk
    from public.property_knowledge_base d
    where d.fts @@ websearch_to_tsquery('english', query_text)
      and (filter is null or filter = '{}'::jsonb or d.metadata @> filter)
    order by ts_rank_cd(d.fts, websearch_to_tsquery('english', query_text)) desc
    limit match_count * 4
  )
  select d.id, d.content, d.metadata,
         coalesce(1.0 / (rrf_k + vec.rnk), 0) + coalesce(1.0 / (rrf_k + kw.rnk), 0) as score
  from public.property_knowledge_base d
  left join vec on vec.id = d.id
  left join kw  on kw.id  = d.id
  where vec.id is not null or kw.id is not null
  order by score desc
  limit match_count
$$;

select pg_notify('pgrst', 'reload schema');
