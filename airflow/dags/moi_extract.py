"""
moi_extract  -  LLM extraction: bronze.raw_news -> staging.extracted_news

  ensure_tables -> find_pending -> extract_one (one mapped task per article) -> quality_check
                                                                              (emits Asset `staging_extracted_news`)

* Triggered by the asset `bronze_raw_news` (i.e. right after moi_bronze loaded something).
* At most Variable `moi_daily_llm_cap` articles per run (default 30) - the Groq free tier
  allows ~35-40 articles/day. The pool `groq_pool` (1 slot) makes them run one at a time.
* If Groq says "daily limit" the remaining articles are skipped (not failed) and picked up
  by the next run, because find_pending always selects what is still missing.
* One bad article never fails the DAG: it is written to staging.extraction_errors (3 attempts max).
"""
from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))  # so `import moi_lib` works wherever the dags folder is

import json
import os

import pendulum
from airflow.sdk import dag, task, Variable, get_current_context

try:
    from airflow.sdk.exceptions import AirflowSkipException, AirflowFailException
except ImportError:  # older 3.x
    from airflow.exceptions import AirflowSkipException, AirflowFailException

from moi_lib.assets import BRONZE_RAW_NEWS, STAGING_EXTRACTED

CAIRO = pendulum.timezone("Africa/Cairo")


@dag(
    dag_id="moi_extract",
    schedule=[BRONZE_RAW_NEWS],
    start_date=pendulum.datetime(2026, 11, 1, tz=CAIRO),
    catchup=False,
    max_active_runs=1,
    default_args={"owner": "ahmed"},
    tags=["moi", "staging", "llm"],
    doc_md=__doc__,
)
def moi_extract():

    @task
    def ensure_tables():
        from moi_lib.db import run_sql_file
        run_sql_file("bronze_staging_ddl.sql")

    @task
    def find_pending() -> list[str]:
        from moi_lib.db import fetch_all

        cap = int(Variable.get("moi_daily_llm_cap", default=30))
        rows = fetch_all(
            """SELECT b.news_id FROM bronze.raw_news b
               WHERE NOT EXISTS (SELECT 1 FROM staging.extracted_news s WHERE s.id = b.news_id)
                 AND NOT EXISTS (SELECT 1 FROM staging.extraction_errors e
                                 WHERE e.news_id = b.news_id AND e.attempts >= 3)
               ORDER BY b.date_published DESC
               LIMIT %s""",
            (cap,),
        )
        ids = [str(r[0]) for r in rows]
        print(f"{len(ids)} articles to extract (cap {cap})")
        return ids

    @task(pool="groq_pool", retries=1, retry_delay=pendulum.duration(minutes=2),
          execution_timeout=pendulum.duration(minutes=20))
    def extract_one(news_id: str) -> str:
        from moi_lib.db import connection

        # the key + model come from Airflow (Variables or env), the extractor reads them from env at import time
        key = Variable.get("GROQ_API_KEY", default=os.getenv("GROQ_API_KEY"))
        if not key:
            raise AirflowFailException("Variable GROQ_API_KEY is not set")
        os.environ["LLM_API_KEY"] = key
        os.environ.setdefault("LLM_MODEL", Variable.get("LLM_MODEL", default="openai/gpt-oss-120b"))
        from moi_lib import extract_crime as ec  # v4 prompt + cleaning rules

        with connection() as conn, conn.cursor() as cur:
            cur.execute("""SELECT news_id, title, full_details, paragraphs_count,
                                  to_char(date_published AT TIME ZONE 'UTC', 'YYYY-MM-DD HH24:MI:SS'),
                                  section_id, image_url, source_url,
                                  to_char(ingested_at AT TIME ZONE 'UTC', 'YYYY-MM-DD HH24:MI:SS')
                           FROM bronze.raw_news WHERE news_id = %s""", (news_id,))
            r = cur.fetchone()
        article = dict(zip(["news_id", "title", "full_details", "paragraphs_count", "date_published",
                            "section_id", "image_url", "source_url", "ingested_at"], r))
        article["news_id"] = str(article["news_id"])

        try:
            rec = ec.process(0, article, "bronze.raw_news")
        except ec.DailyLimit as e:
            raise AirflowSkipException(f"Groq daily limit reached - the rest waits for the next run ({str(e)[:120]})")
        except Exception as e:  # noqa: BLE001  one bad article must not fail the DAG
            with connection() as conn, conn.cursor() as cur:
                cur.execute(
                    """INSERT INTO staging.extraction_errors (news_id, attempts, last_error)
                       VALUES (%s, 1, %s)
                       ON CONFLICT (news_id) DO UPDATE SET attempts = staging.extraction_errors.attempts + 1,
                           last_error = EXCLUDED.last_error, last_attempt = now()""",
                    (news_id, str(e)[:500]))
            return f"error: {str(e)[:100]}"

        with connection() as conn, conn.cursor() as cur:
            cur.execute(
                """INSERT INTO staging.extracted_news (id, prompt_version, payload) VALUES (%s, %s, %s::jsonb)
                   ON CONFLICT (id) DO UPDATE SET prompt_version = EXCLUDED.prompt_version,
                       payload = EXCLUDED.payload, loaded_at = now()""",
                (news_id, rec.get("prompt_version"), json.dumps(rec, ensure_ascii=False)))
            cur.execute("DELETE FROM staging.extraction_errors WHERE news_id = %s", (news_id,))
        return "ok"

    @task(trigger_rule="all_done", outlets=[STAGING_EXTRACTED])
    def quality_check():
        """Looks at what THIS run wrote. No new rows -> skipped (so gold does not run for nothing)."""
        from moi_lib.db import fetch_all

        started = get_current_context()["dag_run"].start_date
        ok = fetch_all("SELECT count(*) FROM staging.extracted_news WHERE loaded_at >= %s", (started,))[0][0]
        err = fetch_all("SELECT count(*) FROM staging.extraction_errors WHERE last_attempt >= %s", (started,))[0][0]
        review = fetch_all("""SELECT count(*) FROM staging.extracted_news
                              WHERE loaded_at >= %s AND jsonb_array_length(COALESCE(payload->'needs_review','[]'::jsonb)) > 0""",
                           (started,))[0][0]
        print(f"this run: extracted={ok} errors={err} flagged_for_review={review}")
        if ok == 0 and err > 0:
            raise AirflowFailException(f"all {err} attempted articles failed - check staging.extraction_errors")
        if ok == 0:
            raise AirflowSkipException("nothing new was extracted in this run")

    t = ensure_tables()
    pending = find_pending()
    t >> pending
    extract_one.expand(news_id=pending) >> quality_check()


moi_extract()
