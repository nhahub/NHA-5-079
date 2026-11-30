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
        leaks = q(
            "SELECT count(*) FROM gold.fact_incident f "
            "JOIN gold.dim_event e ON f.event_key = e.event_key "
            "WHERE e.event_type IN ('administrative', 'rumor_denial')"
        )
        dup_news = q("SELECT count(*) - count(DISTINCT news_key) FROM gold.fact_incident")
        raw_units = q(
            "SELECT count(*) FROM gold.bridge_incident_item "
            "WHERE unit_clean IN ('كيلو جرام', 'كج', 'كيلو غرام', 'كيلوغرام', 'كغ', 'غرام', 'وحدة')"
        )
        max_drug_kg = float(
            q(
                "SELECT COALESCE(MAX(b.quantity_kg), 0) FROM gold.bridge_incident_item b "
                "JOIN gold.dim_item i ON b.item_key = i.item_key WHERE i.item_category = 'drugs'"
            )
        )
        zero_fin = q("SELECT count(*) FROM gold.fact_incident WHERE financial_value = 0")
        max_fin = float(q("SELECT COALESCE(MAX(financial_value), 0) FROM gold.fact_incident"))

        problems = []
        if gold < 1500 or gold > silver:
            problems.append(f"gold fact rows ({gold}) must be between 1500 and silver rows ({silver})")
        if q("SELECT count(*) FROM gold.fact_incident WHERE date_key IS NULL OR news_key IS NULL"):
            problems.append("gold fact rows with NULL date/news key")
        if leaks:
            problems.append(f"{leaks} administrative/rumor_denial leak rows in gold.fact_incident")
        if dup_news:
            problems.append(f"{dup_news} duplicate news_key rows in gold.fact_incident")
        if raw_units:
            problems.append(f"{raw_units} unnormalized unit_clean rows in gold.bridge_incident_item")
        if max_drug_kg >= 50000:
            problems.append(f"drug quantity_kg outlier ({max_drug_kg:,.2f} >= 50,000 kg)")
        if zero_fin:
            problems.append(f"{zero_fin} fake-zero financial_value rows in gold.fact_incident")
        if max_fin >= 5_000_000_000:
            problems.append(f"financial_value outlier ({max_fin:,.0f} >= 5B EGP)")

        print(
            f"gold check: silver_fact={silver} gold_fact={gold} (filtered {silver - gold} non-criminal) "
            f"max_drug_kg={max_drug_kg:,.2f} max_fin={max_fin:,.0f} {counts} problems={problems}"
        )
        if problems:
            raise AirflowFailException("; ".join(problems))

    check_inputs() >> build_gold() >> validate_gold()


moi_gold()
