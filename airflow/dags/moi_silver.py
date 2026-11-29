"""
moi_silver  -  staging.extracted_news -> dw.* (raw star) -> silver.* (cleaned star)

  guard -> rebuild_dw -> clean_silver -> validate_silver      (emits Asset `silver_clean_star`)

* Triggered by the asset `staging_extracted_news` (moi_extract wrote new rows).
* rebuild_dw   = dw_rebuild.sql   (TRUNCATE + INSERT in one transaction, reads staging.extracted_news)
* clean_silver = silver_clean.sql (drops and rebuilds schema silver from dw: station names, governorates, report_type ...)
* Runs as the admin connection `azure_pg` (owner of dw / silver). The script ends with GRANT SELECT ... TO team.
"""
from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import pendulum
from airflow.sdk import dag, task

try:
    from airflow.sdk.exceptions import AirflowFailException
except ImportError:
    from airflow.exceptions import AirflowFailException

from moi_lib.assets import STAGING_EXTRACTED, SILVER_CLEAN

CAIRO = pendulum.timezone("Africa/Cairo")


@dag(
    dag_id="moi_silver",
    schedule=[STAGING_EXTRACTED],
    start_date=pendulum.datetime(2026, 11, 1, tz=CAIRO),
    catchup=False,
    max_active_runs=1,
    default_args={"owner": "ahmed", "retries": 1, "retry_delay": pendulum.duration(minutes=3)},
    tags=["moi", "silver"],
    doc_md=__doc__,
)
def moi_silver():

    @task
    def guard():
        """silver_clean.sql drops schema silver. Refuse to run while LLM output still lives there."""
        from moi_lib.db import run_sql_file, fetch_all
        run_sql_file("bronze_staging_ddl.sql")
        run_sql_file("dw_ddl.sql")
        if fetch_all("SELECT to_regclass('silver.extracted_news') IS NOT NULL")[0][0]:
            raise AirflowFailException(
                "silver.extracted_news still exists - run sql/migrate_to_staging.sql first (it would be dropped).")
        n = fetch_all("SELECT count(*) FROM staging.extracted_news")[0][0]
        if n == 0:
            raise AirflowFailException("staging.extracted_news is empty")
        print(f"staging.extracted_news has {n} rows")

    @task
    def rebuild_dw():
        from moi_lib.db import run_sql_file
        run_sql_file("dw_rebuild.sql")

    @task
    def clean_silver():
        from moi_lib.db import run_sql_file
        run_sql_file("silver_clean.sql")

    @task(outlets=[SILVER_CLEAN])
    def validate_silver():
        from moi_lib.db import fetch_all
        q = lambda sql: fetch_all(sql)[0][0]  # noqa: E731
        staging, dw, silver = (q("SELECT count(*) FROM staging.extracted_news"),
                               q("SELECT count(*) FROM dw.fact_incident"),
                               q("SELECT count(*) FROM silver.fact_incident"))
        problems = []
        if not (staging == dw == silver):
            problems.append(f"row counts differ: staging={staging} dw={dw} silver={silver}")
        if q("SELECT count(*) FROM silver.fact_incident WHERE date_key IS NULL OR news_key IS NULL"):
            problems.append("silver fact rows with NULL date/news key")
        if q("SELECT count(*) FROM (SELECT news_key FROM silver.fact_incident GROUP BY 1 HAVING count(*) > 1) x"):
            problems.append("grain broken: more than one fact row per article")
        unknown = q("SELECT count(*) FROM silver.dim_location WHERE governorate = 'unknown'")
        print(f"silver check: staging={staging} dw={dw} silver={silver} unknown_governorate_places={unknown} problems={problems}")
        if problems:
            raise AirflowFailException("; ".join(problems))

    guard() >> rebuild_dw() >> clean_silver() >> validate_silver()


moi_silver()
