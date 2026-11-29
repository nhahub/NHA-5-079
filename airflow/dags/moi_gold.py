"""
moi_gold  -  silver.* -> gold.* (the tables Power BI reads)

  check_inputs -> build_gold -> validate_gold                (emits Asset `gold_star_schema`)

* Triggered by the asset `silver_clean_star` (moi_silver finished).
* build_gold runs the TEAM's sql/build_gold.sql UNCHANGED, as the Postgres role `team` (owner of gold.*),
  through the Airflow connection `azure_pg_team`. Table/column names stay as Power BI expects.
* The SQL file is read from the project folder mounted in docker (/workspace/project/sql/build_gold.sql);
  override with Variable GOLD_SQL_PATH.
"""
from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import pendulum
from airflow.sdk import dag, task, Variable

try:
    from airflow.sdk.exceptions import AirflowFailException
except ImportError:
    from airflow.exceptions import AirflowFailException

from moi_lib.assets import SILVER_CLEAN, GOLD_STAR

CAIRO = pendulum.timezone("Africa/Cairo")
TEAM = "azure_pg_team"
DEFAULT_SQL = "/workspace/project/sql/build_gold.sql"


@dag(
    dag_id="moi_gold",
    schedule=[SILVER_CLEAN],
    start_date=pendulum.datetime(2026, 11, 1, tz=CAIRO),
    catchup=False,
    max_active_runs=1,
    default_args={"owner": "ahmed", "retries": 1, "retry_delay": pendulum.duration(minutes=3)},
    tags=["moi", "gold", "powerbi"],
    doc_md=__doc__,
)
def moi_gold():

    @task
    def check_inputs():
        from moi_lib.db import fetch_all
        n = fetch_all("SELECT count(*) FROM silver.fact_incident", conn_id=TEAM)[0][0]
        if n == 0:
            raise AirflowFailException("silver.fact_incident is empty (or role team has no SELECT on silver)")
        path = Path(Variable.get("GOLD_SQL_PATH", default=DEFAULT_SQL))
        if not path.exists():
            raise AirflowFailException(f"{path} not found - is the project folder mounted in docker-compose?")
        print(f"silver.fact_incident={n}; gold script={path}")

    @task
    def build_gold():
        from moi_lib.db import connection
        sql = Path(Variable.get("GOLD_SQL_PATH", default=DEFAULT_SQL)).read_text(encoding="utf-8")
        with connection(TEAM) as conn, conn.cursor() as cur:
            cur.execute(sql)  # the script has its own BEGIN/COMMIT

    @task(outlets=[GOLD_STAR])
    def validate_gold():
        from moi_lib.db import fetch_all
        q = lambda sql: fetch_all(sql, conn_id=TEAM)[0][0]  # noqa: E731
        silver, gold = q("SELECT count(*) FROM silver.fact_incident"), q("SELECT count(*) FROM gold.fact_incident")
        counts = {t: q(f"SELECT count(*) FROM gold.{t}") for t in
                  ("dim_date", "dim_location", "dim_crime_type", "dim_event", "dim_item", "bridge_incident_item")}
        problems = []
        if gold == 0 or gold > silver:
            problems.append(f"gold fact rows ({gold}) must be between 1 and silver rows ({silver})")
        if q("SELECT count(*) FROM gold.fact_incident WHERE date_key IS NULL OR news_key IS NULL"):
            problems.append("gold fact rows with NULL date/news key")
        print(f"gold check: silver_fact={silver} gold_fact={gold} (filtered {silver - gold} non-criminal) {counts} problems={problems}")
        if problems:
            raise AirflowFailException("; ".join(problems))

    check_inputs() >> build_gold() >> validate_gold()


moi_gold()
