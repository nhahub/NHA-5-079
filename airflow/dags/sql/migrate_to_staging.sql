-- ONE-OFF (run once in pgAdmin as moi_crime, BEFORE the new DAGs run):
-- moves the LLM output from silver.* to staging.* so silver can be rebuilt by silver_clean.sql
CREATE SCHEMA IF NOT EXISTS staging;
CREATE TABLE IF NOT EXISTS staging.extracted_news (
    id uuid PRIMARY KEY, prompt_version text, payload jsonb NOT NULL, loaded_at timestamptz NOT NULL DEFAULT now());
CREATE TABLE IF NOT EXISTS staging.extraction_errors (
    news_id uuid PRIMARY KEY, attempts integer NOT NULL DEFAULT 1, last_error text, last_attempt timestamptz NOT NULL DEFAULT now());

DO $$
BEGIN
  IF to_regclass('silver.extracted_news') IS NOT NULL THEN
    INSERT INTO staging.extracted_news (id, prompt_version, payload, loaded_at)
      SELECT id, prompt_version, payload, loaded_at FROM silver.extracted_news ON CONFLICT (id) DO NOTHING;
  END IF;
  IF to_regclass('silver.extraction_errors') IS NOT NULL THEN
    INSERT INTO staging.extraction_errors SELECT * FROM silver.extraction_errors ON CONFLICT (news_id) DO NOTHING;
  END IF;
END $$;

SELECT (SELECT count(*) FROM staging.extracted_news) AS staging_rows,
       (SELECT count(*) FROM silver.extracted_news)  AS silver_rows_old;   -- staging_rows must be >= silver_rows_old
-- only after the two numbers look right:
-- DROP TABLE silver.extracted_news, silver.extraction_errors;
