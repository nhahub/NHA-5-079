"""
load_existing_bronze.py - ONE-OFF (not an Airflow task): put the articles you already scraped into
bronze.raw_news, (the already-extracted articles are moved by dags/sql/migrate_to_staging.sql).

Run it once, from your PC, BEFORE you unpause the DAGs (so the daily scraper does not re-download 4,700 articles).

    pip install psycopg2-binary
    python load_existing_bronze.py --bronze data/bronze_crime_all_news.json
    (password: env PGPASSWORD, or it asks)

--bronze can be a single .json file (list of records) or a folder of .json files.
"""
import argparse, getpass, json, os, sys
from pathlib import Path

import psycopg2
from psycopg2.extras import execute_values

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "dags" / "moi_lib"))
from extract_crime_news import validate_record  # noqa: E402

DDL = (Path(__file__).resolve().parent.parent / "dags" / "sql" / "bronze_staging_ddl.sql").read_text(encoding="utf-8")


def read_records(path: Path):
    files = sorted(path.glob("*.json")) if path.is_dir() else [path]
    out = {}
    for f in files:
        data = json.loads(f.read_text(encoding="utf-8"))
        if isinstance(data, dict):
            data = data.get("results") or data.get("articles") or [data]
        for r in data:
            if isinstance(r, dict) and r.get("news_id"):
                out[str(r["news_id"])] = r
    return list(out.values())


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bronze", required=True)
    ap.add_argument("--host", default=os.getenv("PGHOST", "mo-crime.postgres.database.azure.com"))
    ap.add_argument("--dbname", default=os.getenv("PGDATABASE", "moi_crimes"))
    ap.add_argument("--user", default=os.getenv("PGUSER", "moi_crime"))
    ap.add_argument("--sslmode", default=os.getenv("PGSSLMODE", "require"))
    ap.add_argument("--port", default=os.getenv("PGPORT", "5432"))
    a = ap.parse_args()

    recs = read_records(Path(a.bronze))
    good, bad = [], []
    for r in recs:
        (bad if validate_record(r) else good).append(r)
    print(f"read {len(recs)} records | valid {len(good)} | invalid (not loaded, e.g. empty text) {len(bad)}")
    for r in bad[:5]:
        print("   invalid:", r["news_id"], validate_record(r))

    pw = os.getenv("PGPASSWORD") or getpass.getpass("PostgreSQL password: ")
    conn = psycopg2.connect(host=a.host, port=a.port, dbname=a.dbname, user=a.user, password=pw, sslmode=a.sslmode)
    with conn, conn.cursor() as cur:
        cur.execute(DDL)
        execute_values(cur, """INSERT INTO bronze.raw_news (news_id, title, full_details, paragraphs_count, date_published,
                                   section_id, image_url, source_url, ingested_at) VALUES %s ON CONFLICT (news_id) DO NOTHING""",
                       [(r["news_id"], r["title"], r["full_details"], r.get("paragraphs_count"), r["date_published"] + "+00",
                         r.get("section_id"), r.get("image_url"), r.get("source_url"),
                         (r.get("ingested_at") or r["date_published"]) + "+00") for r in good], page_size=200)
        print("bronze.raw_news: inserted", cur.rowcount)
        cur.execute("SELECT (SELECT count(*) FROM bronze.raw_news), (SELECT count(*) FROM staging.extracted_news)")
        b, s = cur.fetchone()
        print(f"now: bronze={b}  silver={s}  (articles still waiting for the LLM: {b - s}; staging = LLM output)")
    conn.close()


if __name__ == "__main__":
    main()
