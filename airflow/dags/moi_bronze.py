"""
moi_bronze  -  scrape new MOI crime news -> bronze.raw_news

  ensure_tables -> scrape -> validate -> load_bronze  (emits Asset `bronze_raw_news`)

Runs every day 22:00 Cairo time. The asset event at the end triggers `moi_extract`.
"""
from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))  # so `import moi_lib` works wherever the dags folder is

import pendulum
from airflow.sdk import dag, task, Variable

try:
    from airflow.sdk.exceptions import AirflowSkipException
except ImportError:  # older 3.x
    from airflow.exceptions import AirflowSkipException

from moi_lib.assets import BRONZE_RAW_NEWS

CAIRO = pendulum.timezone("Africa/Cairo")


@dag(
    dag_id="moi_bronze",
    schedule="0 22 * * *",
    start_date=pendulum.datetime(2026, 11, 1, tz=CAIRO),
    catchup=False,
    max_active_runs=1,
    default_args={"owner": "ahmed", "retries": 2, "retry_delay": pendulum.duration(minutes=5)},
    tags=["moi", "bronze"],
    doc_md=__doc__,
)
def moi_bronze():

    @task
    def ensure_tables():
        from moi_lib.db import run_sql_file
        run_sql_file("bronze_staging_ddl.sql")

    @task(execution_timeout=pendulum.duration(minutes=30))
    def scrape() -> list[dict]:
        """Only NEW articles (the ids already in bronze.raw_news are skipped). Small list -> XCom."""
        from moi_lib.db import fetch_all
        from moi_lib.extract_crime_news import scrape_articles

        known = [str(r[0]) for r in fetch_all("SELECT news_id FROM bronze.raw_news")]
        records, stats = scrape_articles(
            known_ids=known,
            mode="incremental",
            max_pages=int(Variable.get("moi_scrape_max_pages", default=10)),
            max_new=int(Variable.get("moi_scrape_max_new", default=200)),
        )
        print(f"scrape stats: {stats}")
        return records

    @task
    def validate(records: list[dict]) -> list[dict]:
        from moi_lib.extract_crime_news import validate_record

        if not records:
            raise AirflowSkipException("no new articles today - nothing to load")
        bad = {r["news_id"]: validate_record(r) for r in records if validate_record(r)}
        if bad:
            raise ValueError(f"{len(bad)} invalid records: {bad}")
        ids = [r["news_id"] for r in records]
        if len(ids) != len(set(ids)):
            raise ValueError("duplicate news_id inside the batch")
        return records

    @task(outlets=[BRONZE_RAW_NEWS])
    def load_bronze(records: list[dict]) -> int:
        from moi_lib.db import connection

        rows = [
            (r["news_id"], r["title"], r["full_details"], r["paragraphs_count"],
             r["date_published"] + "+00", r["section_id"], r["image_url"], r["source_url"],
             r["ingested_at"] + "+00")
            for r in records
        ]
        with connection() as conn, conn.cursor() as cur:
            # executemany works with both psycopg2 and psycopg3 (the Airflow 3.3 Postgres provider may hand us psycopg3,
            # where psycopg2.extras.execute_values fails with: 'Connection' object has no attribute 'encoding')
            cur.executemany(
                """INSERT INTO bronze.raw_news (news_id, title, full_details, paragraphs_count,
                       date_published, section_id, image_url, source_url, ingested_at)
                   VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s) ON CONFLICT (news_id) DO NOTHING""",
                rows,
            )
            cur.execute("SELECT count(*) FROM bronze.raw_news")
            total = cur.fetchone()[0]
        print(f"bronze.raw_news: sent {len(rows)} rows, table now has {total}")
        return len(rows)

    t = ensure_tables()
    recs = scrape()
    t >> recs
    load_bronze(validate(recs))


moi_bronze()
