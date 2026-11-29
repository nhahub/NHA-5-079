# MOI crime pipeline - Airflow 3

dags/
  moi_bronze.py   scrape -> validate -> bronze.raw_news                (06:00 Cairo, daily)
  moi_extract.py  LLM (Groq, v4 prompt) -> staging.extracted_news       (after bronze loaded rows; 30 articles/run)
  moi_silver.py   staging -> dw.* -> silver.* (silver_clean.sql)       (after extract wrote rows)
  moi_gold.py     silver.* -> gold.* via the team's sql/build_gold.sql (as role `team`)  -> Power BI
  moi_lib/        scraper, extract_crime.py (your v4), db.py, assets.py
  sql/            ddl, dw_rebuild, silver_clean, migrate_to_staging (one-off)
scripts/load_existing_bronze.py   one-off: load the 4,700 scraped articles into bronze
tests/e2e_local.py                OLD local test (before the rename) - not updated

## Run
1. Copy `dags/*` into your Airflow `dags/` folder (keep `moi_lib/` and `sql/` inside it).
2. Replace `dags/moi_lib/extract_crime.py` with YOUR repo copy (ingestion/src/extract_crime.py).
3. Build the image with requirements.txt (docker-compose: `build: .` instead of `image:`) and `docker compose up -d --build`.
4. Admin > Connections > add: id `azure_pg`, type Postgres, host mo-crime.postgres.database.azure.com, schema moi_crimes,
   login moi_crime, password ..., port 5432, Extra {"sslmode": "require"}.
5. Admin > Variables: GROQ_API_KEY (required); optional moi_daily_llm_cap=30, moi_scrape_max_pages=10, LLM_MODEL.
6. Admin > Pools: create `groq_pool` with 1 slot.
7. From your PC, once: python scripts/load_existing_bronze.py --bronze data/bronze_crime_all_news.json
8. Admin > Connections: add a 2nd connection `azure_pg_team` (same host/db, login `team`, its password, Extra {"sslmode":"require"}).
9. ONE-OFF: run dags/sql/migrate_to_staging.sql in pgAdmin (moves LLM output silver.* -> staging.*); then DROP the 2 old silver tables.
10. Unpause the 4 DAGs. Trigger moi_silver manually once (builds dw + silver), then moi_gold. After that it is automatic.
The gold script is read from /workspace/project/sql/build_gold.sql (docker mounts the repo); change with Variable GOLD_SQL_PATH.
