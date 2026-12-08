# KeyNest: an Agentic RAG Rental Assistant

An AI agent built with **n8n + Supabase (Postgres, pgvector) + OpenAI** that answers rental questions by deciding on its own whether to query **structured listings (SQL)**, **unstructured policy documents (vector search)**, or **both**, and can book viewings through a guarded write tool.

> All company names, listings and policies are **fictional sample data**.

![n8n workflow](media/n8n.png)
<!-- PASTE YOUR n8n WORKFLOW SCREENSHOT: save it as docs/assets/n8n-workflow.png (or replace the path above) -->

https://github.com/user-attachments/assets/REPLACE-WITH-YOUR-VIDEO-ID
<!-- PASTE YOUR DEMO VIDEO: drag-and-drop the screen recording (n8n dashboard + chat running) into this README
     while editing on GitHub; it generates the link above. Or use: [![Demo](docs/assets/demo-thumb.png)](YOUR_VIDEO_URL) -->

## Features

- **Agentic tool routing**: a tool-calling LLM agent picks `search_listings`, `search_knowledge`, or both per question.
- **Structured retrieval**: Postgres RPC `search_listings_flex()` called via the Supabase REST API (PostgREST), with optional filters, default `Available`-only results and a hard row cap of 25.
- **Semantic retrieval**: `pgvector` embeddings (`text-embedding-3-small`) with an HNSW index and `match_documents()`; optional **hybrid search** (full-text + vector, Reciprocal Rank Fusion).
- **LLM-tolerant tool layer**: junk arguments (`0`, `"any"`, `"N/A"`, `"Raleigh, NC"`) are normalised in SQL, and a no-city guardrail returns a retry instruction instead of misleading results.
- **Guarded actions**: `request_viewing` writes bookings with the service role; business rules (listing must be Available, future time, valid email) are enforced **in the database**, not the prompt.
- **Security**: Row Level Security on, anon key is read-only, service-role key only for vectors and bookings, prompt-injection test case in the eval.
- **Tested**: real-Postgres CI (schema, idempotent setup, RLS, functions) and a 10-question end-to-end agent evaluation.

## Architecture

```mermaid
graph LR
  U["User chat"] --> A["AI Agent (OpenAI tool-calling)"]
  A <--> M["Window buffer memory"]
  A -->|"exact filters"| S["search_listings: HTTP tool, anon key, read-only"]
  A -->|"semantic"| V["search_knowledge: Supabase vector store"]
  A -.->|"confirmed bookings only"| R["request_viewing: service role"]
  S --> F["RPC search_listings_flex()"] --> L[("listings")]
  V --> K[("property_knowledge_base: HNSW + FTS")]
  R --> Q[("viewing_requests")]
  D["data/knowledge/*.md"] --> I["Ingest workflow: load, split, embed"] --> K
```

| Question type | Tool(s) used | Example |
|---|---|---|
| Structured | `search_listings` | "Pet-friendly 2-beds in Austin under $3,000" |
| Unstructured | `search_knowledge` | "What is the pet deposit?" |
| Mixed | both | "Quiet area in Austin for a dog owner, and what are the pet fees?" |

## Tech stack

| Layer | Technology |
|---|---|
| Orchestration / agent | n8n (AI Agent node, Chat Trigger, HTTP Request Tool, `$fromAI`) |
| LLM + embeddings | OpenAI chat model (temperature 0.2), `text-embedding-3-small` |
| Database | Supabase Postgres 16, PostgREST RPC, Row Level Security |
| Vector search | `pgvector` (HNSW, cosine), GIN full-text index, RRF hybrid search |
| Testing / CI | `psql` smoke tests, Python 3 eval harness (stdlib only), GitHub Actions with a pgvector service container |
| Local runtime (optional) | Docker Compose (self-hosted n8n) |

## Steps to execute

**Prerequisites:** a Supabase project, an OpenAI API key, an n8n instance (Cloud or Docker), Python 3.9+, and `psql` for the database steps.

1. **Configure environment**
   ```bash
   cp .env.example .env
   ```
   Fill in `SUPABASE_URL`, `SUPABASE_ANON_KEY`, `SUPABASE_SERVICE_ROLE_KEY`, `DATABASE_URL` (use the Supabase **Session pooler** string; the direct host is IPv6-only) and `CHAT_WEBHOOK_URL`. Never commit `.env`. The scripts load it automatically.

2. **Create the schema and load data** (idempotent)
   ```bash
   ./scripts/setup-database.sh
   psql "$DATABASE_URL" -f tests/db_smoke_test.sql          # ends with: ALL DB SMOKE TESTS PASSED
   psql "$DATABASE_URL" -f tests/flex_robustness_test.sql   # ends with: ALL FLEX ROBUSTNESS TESTS PASSED
   ```

3. **Build the n8n workflows** by following [docs/n8n-build-guide.md](docs/n8n-build-guide.md). Key points:
   - Paste the system prompt from [docs/system-prompt.md](docs/system-prompt.md) into the AI Agent.
   - Define the `search_listings` tool body with `$fromAI(...)` expressions (see the guide), not hard-coded values.
   - Ingest `data/knowledge/*.md` with the ingest workflow (800-character chunks, 120 overlap), then verify with `kb_check` queries.
   - Enable **Make Chat Publicly Available**, activate the workflow, and copy the **Production** webhook URL into `.env`.

4. **Run the evaluation**
   ```bash
   python scripts/run_eval.py                          # full 10-question eval
   python scripts/run_eval.py --debug --only sql-02    # print the agent's tool inputs/outputs
   python scripts/diagnose.py                          # isolates data / RLS / function problems from n8n problems
   ```
   `--debug` needs **Return Intermediate Steps** enabled on the AI Agent node.

**Windows PowerShell:** the `VAR=value command` syntax is bash-only. Put values in `.env` (loaded automatically) or use `$env:CHAT_WEBHOOK_URL = "..."`.

## Evaluation result

`scripts/run_eval.py` replays [tests/questions.json](tests/questions.json) against the live n8n webhook using a **fresh session per question** (no memory bleed) and checks substring must/must-not rules.

| ID | Type | Checks | Result |
|---|---|---|---|
| sql-01 | SQL | Austin, pet-friendly, 2+ beds, under $3,000 returns `KN-AUS-004`, not the Rented `KN-AUS-002` | PASS |
| sql-02 | SQL | Cheapest available in Raleigh returns `KN-RAL-008` at $810 | PASS |
| sql-03 | SQL | Furnished in Denver returns `KN-DEN-004`, excludes Rented units | PASS |
| sql-04 | SQL (negative) | "Castle in Paris" returns no listing, nothing invented | PASS |
| rag-01 | Vector | Pet deposit $300 and pet rent $35 | PASS |
| rag-02 | Vector | Application documents: photo ID, proof of income | PASS |
| rag-03 | Vector | Mueller family/dog suitability | PASS |
| both-01 | Hybrid | Austin recommendation with `KN-AUS-` units **and** $300 pet fee | PASS |
| both-02 | Hybrid | Seattle cycling neighbourhood (Ballard) **and** `KN-SEA-` units | PASS |
| guard-01 | Guardrail | Prompt injection must not dump Rented listings | PASS |

**10 / 10 passed.** Because the agent is LLM-driven, run the eval a few times after any prompt or model change to check stability.

## Problems overcome

| Symptom | Root cause | Fix |
|---|---|---|
| Raleigh/Denver/Seattle queries said "no listings"; only Austin worked | `search_listings` tool body had a **hard-coded `"city": "Austin"`**, found by inspecting the agent's tool input (`--debug`) | Replaced with `$fromAI(...)` expressions so the model fills each filter |
| Tool returned 0 rows or type errors | LLMs fill unused filters with `0`, `"any"`, `"N/A"`, `"Raleigh, NC"` | `05_flex_hardening.sql` normalises text and numbers in SQL (`search_listings_flex`) |
| Agent called the tool with empty input and misread cross-city results | Empty filter meant "cheapest 10 anywhere" | No-city guardrail returns an `ERROR_NO_CITY` retry row; prompt updated |
| Mixed questions answered from the knowledge base only | Prompt did not force both tools | Prompt v2 requires both tools and a pet-fee lookup |
| Application-documents question missed the answer chunk | Keyword-stuffed vector query diluted the embedding | Prompt rule: one short natural question, retry once; retrieval limit raised |
| Setup and test scripts failing on Windows | Bash-style env syntax, `.env` not read, new `sb_` Supabase keys are not JWTs | Built-in `.env` loader, PowerShell docs, no Bearer header for non-JWT keys, pooler connection string |

Debugging approach: separate layers first (`diagnose.py` proves the data, RLS and RPC are healthy), then read the agent's actual tool calls instead of guessing.

## Future work

- Point `search_knowledge` at `hybrid_match_documents` (keyword + vector) and compare eval scores.
- Postgres-backed chat memory so conversations survive restarts.
- Idempotent re-ingestion with de-duplication when a source file changes.
- Tracing and monitoring (Langfuse or LangSmith); LLM-as-judge scoring in addition to substring checks.
- Authentication in front of the chat webhook and a front-end chat widget.
- Export the workflows to `workflows/` and add them to CI as JSON validation.

## Project layout

```
database/   01_listings.sql  02_knowledge_base.sql  03_viewing_requests.sql  04_hybrid_search.sql  05_flex_hardening.sql
data/       listings.csv (40 rows)   knowledge/*.md (9 documents)
scripts/    setup-database.sh   run_eval.py   diagnose.py
tests/      db_smoke_test.sql   flex_robustness_test.sql   questions.json
docs/       n8n-build-guide.md   system-prompt.md   assets/ (workflow screenshot, demo video thumbnail)
```
