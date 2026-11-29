-- Idempotent: safe to run on every DAG run.
CREATE SCHEMA IF NOT EXISTS bronze;
CREATE SCHEMA IF NOT EXISTS staging;

-- BRONZE: raw scraped news, exactly the fields of extract_crime_news.py
CREATE TABLE IF NOT EXISTS bronze.raw_news (
    news_id          uuid        PRIMARY KEY,
    title            text        NOT NULL,
    full_details     text        NOT NULL,
    paragraphs_count integer,
    date_published   timestamptz,           -- UTC
    section_id       integer,
    image_url        text,
    source_url       text,
    ingested_at      timestamptz,
    loaded_at        timestamptz NOT NULL DEFAULT now()
);

-- STAGING: one LLM-extracted + cleaned JSON record per article (same shape as the old staging table)
CREATE TABLE IF NOT EXISTS staging.extracted_news (
    id             uuid        PRIMARY KEY,
    prompt_version text,
    payload        jsonb       NOT NULL,
    loaded_at      timestamptz NOT NULL DEFAULT now()
);

-- articles the LLM step could not process (bad text, schema error ...). attempts>=3 => not retried
CREATE TABLE IF NOT EXISTS staging.extraction_errors (
    news_id      uuid PRIMARY KEY,
    attempts     integer     NOT NULL DEFAULT 1,
    last_error   text,
    last_attempt timestamptz NOT NULL DEFAULT now()
);
