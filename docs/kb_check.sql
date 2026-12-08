-- Run in the Supabase SQL editor. Confirms the knowledge base is complete and not duplicated.

-- 1) Chunks per source document (expect all 9 files; roughly 15-30 chunks in total)
select metadata->>'source' as source, count(*) as chunks
from public.property_knowledge_base
group by 1 order by 1;

-- 2) Is the answer to rag-02 present? (expect at least 1 row)
select id, metadata->>'source' as source, left(content, 120) as starts_with
from public.property_knowledge_base
where content ilike '%photo ID%' or content ilike '%proof of income%';

-- 3) Duplicate chunks (expect 0 rows). Duplicates fill the top-k slots and crowd out other documents.
select left(content, 80) as chunk_start, count(*) as copies
from public.property_knowledge_base
group by content having count(*) > 1;
