"""DB helpers. The connection lives in Airflow (Admin > Connections, id `azure_pg`), never in code."""
from __future__ import annotations

from contextlib import contextmanager
from pathlib import Path

from airflow.providers.postgres.hooks.postgres import PostgresHook

CONN_ID = "azure_pg"
SQL_DIR = Path(__file__).resolve().parent.parent / "sql"


def read_sql(name: str) -> str:
    return (SQL_DIR / name).read_text(encoding="utf-8")


@contextmanager
def connection(conn_id: str = CONN_ID):
    """One transaction: commit on success, rollback on any error."""
    conn = PostgresHook(postgres_conn_id=conn_id).get_conn()
    try:
        yield conn
        conn.commit()
    except Exception:
        conn.rollback()
        raise
    finally:
        conn.close()


def run_sql_file(name: str, conn_id: str = CONN_ID):
    with connection(conn_id) as conn, conn.cursor() as cur:
        cur.execute(read_sql(name))


def fetch_all(sql: str, params=None, conn_id: str = CONN_ID):
    with connection(conn_id) as conn, conn.cursor() as cur:
        cur.execute(sql, params)
        return cur.fetchall()
