"""
extract_crime_news.py - BRONZE step: scrape the MOI "أهم القضايا" archive.

Output record format (UNCHANGED - extract_crime.py / the LLM step depends on it):
    news_id, title, full_details, paragraphs_count, date_published,
    section_id, image_url, source_url, ingested_at

Two ways to use this file
-------------------------
1. From Airflow / any Python code (no files, no side effects at import):
       from extract_crime_news import scrape_articles
       records, stats = scrape_articles(known_ids=ids_already_in_db, mode="incremental")

2. From the terminal (same behaviour as the old script, resumable JSON file):
       python extract_crime_news.py                      # full archive -> data/bronze_crime_news.json
       python extract_crime_news.py --mode incremental   # only what is new (stops when it meets known news)
       python extract_crime_news.py --start-page 1 --end-page 50

What changed compared with the first version (and why)
------------------------------------------------------
* No more logging.basicConfig / sys.stdout.reconfigure at import time (it broke Airflow's logger).
  Logging is configured only when you run the file from the terminal.
* Core logic (`scrape_articles`) is separated from file IO, so Airflow can use it without touching disk.
* An article whose body could not be fetched is NOT saved any more (before, an empty
  `full_details` was saved forever and the resume logic never retried it - the LLM step would
  later fail on it with "article has no text"). It is retried on the next run.
* The index pages are retried too (before, one network hiccup silently skipped 8 articles).
* The "stop when a page has 0 new" rule was wrong for backfill (a failed page stopped the whole run).
  Now: `backfill` walks the whole range; `incremental` stops after N consecutive pages whose articles are
  all already known.
* The total-pages probe no longer crashes on a bad response; if there is no probe the run
  simply goes on until an empty page (no hard-coded 588).
* Every record is validated (uuid, title, text length, date) before it is returned.
* Duplicated news_id inside one run are ignored; HTML parser falls back to html.parser if lxml is missing.
"""
from __future__ import annotations

import argparse
import json
import logging
import re
import sys
import time
import uuid
from datetime import datetime, timezone
from pathlib import Path

import requests
from bs4 import BeautifulSoup

logger = logging.getLogger("extract_bronze")

# --- CONFIGURATION ---------------------------------------------------------
INDEX_ENDPOINT = "https://www.moi.gov.eg/News/GetNews"
DETAILS_ENDPOINT = "https://www.moi.gov.eg/news/GetDetails"
SECTION_ID = 3  # أهم القضايا (Major Crime Cases)
ARTICLES_PER_PAGE = 8
MIN_TEXT_CHARS = 40  # shorter than this = the page did not really load

HEADERS = {
    "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36",
    "Accept": "application/json, text/javascript, */*; q=0.01",
    "X-Requested-With": "XMLHttpRequest",
    "Referer": "https://www.moi.gov.eg/",
}

try:  # lxml is faster, but html.parser works everywhere
    import lxml  # noqa: F401
    _PARSER = "lxml"
except ImportError:  # pragma: no cover
    _PARSER = "html.parser"


class ScrapeError(RuntimeError):
    """The site could not be reached at all (first index page failed)."""


# --- small helpers -----------------------------------------------------------
def parse_moi_date(date_raw):
    """'/Date(1790528008227)/' -> '2026-09-27 16:53:28' (UTC). Returns None if it cannot be parsed."""
    if not date_raw:
        return None
    match = re.search(r"-?\d+", str(date_raw))
    if not match:
        return None
    try:
        dt = datetime.fromtimestamp(int(match.group()) / 1000.0, tz=timezone.utc)
    except (ValueError, OverflowError, OSError):
        return None
    return dt.strftime("%Y-%m-%d %H:%M:%S")


def _now_utc_str():
    return datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M:%S")


def _get(session, url, *, params=None, timeout=12, max_retries=3):
    """GET with retries. Returns the Response (status 200) or None."""
    for attempt in range(1, max_retries + 1):
        try:
            resp = session.get(url, params=params, headers=HEADERS, timeout=timeout)
        except requests.RequestException as e:
            logger.warning("GET %s failed (attempt %d/%d): %s", url, attempt, max_retries, e)
            time.sleep(1.5 * attempt)
            continue
        if resp.status_code == 200:
            return resp
        if resp.status_code == 429:
            wait = 2 * attempt
            try:
                wait = max(wait, float(resp.headers.get("Retry-After", 0)))
            except (TypeError, ValueError):
                pass
            logger.warning("429 rate limit - backing off %.0fs", wait)
            time.sleep(wait)
        else:
            logger.warning("GET %s -> HTTP %s (attempt %d/%d)", url, resp.status_code, attempt, max_retries)
            time.sleep(1.0 * attempt)
    return None


def fetch_article_details(session, news_id, section_id=SECTION_ID, max_retries=3):
    """Full body of one article -> (text joined by blank lines, list of paragraphs). ('', []) on failure."""
    resp = _get(session, DETAILS_ENDPOINT, params={"newsId": news_id, "sectionId": section_id},
                timeout=12, max_retries=max_retries)
    if resp is None:
        return "", []
    soup = BeautifulSoup(resp.text, _PARSER)
    paragraphs = []
    for p in soup.find_all("p"):
        if p.find_parent("nav") or p.find_parent("footer"):
            continue
        text = p.get_text(strip=True)
        if not text or "القائمة الرئيسية" in text or "جميع الحقوق محفوظة" in text:
            continue
        paragraphs.append(text)
    return ("\n\n".join(paragraphs), paragraphs) if paragraphs else ("", [])


def build_record(article, full_text, paragraphs):
    """Same fields, same order, same formats as the original script."""
    news_id = article["newsId"]
    return {
        "news_id": news_id,
        "title": (article.get("title") or "").strip(),
        "full_details": full_text,
        "paragraphs_count": len(paragraphs),
        "date_published": parse_moi_date(article.get("datePublished")),
        "section_id": SECTION_ID,
        "image_url": article.get("imagePathLarge") or article.get("image"),
        "source_url": f"{DETAILS_ENDPOINT}?newsId={news_id}&sectionId={SECTION_ID}",
        "ingested_at": _now_utc_str(),
    }


def validate_record(rec):
    """Return a list of problems (empty list = the record is good for the LLM step)."""
    problems = []
    try:
        uuid.UUID(str(rec.get("news_id")))
    except (ValueError, AttributeError, TypeError):
        problems.append("news_id is not a valid uuid")
    if not (rec.get("title") or "").strip():
        problems.append("empty title")
    if len((rec.get("full_details") or "").strip()) < MIN_TEXT_CHARS:
        problems.append("full_details empty or too short")
    if not rec.get("date_published"):
        problems.append("date_published missing")
    else:
        try:
            datetime.strptime(rec["date_published"], "%Y-%m-%d %H:%M:%S")
        except ValueError:
            problems.append("date_published has a wrong format")
    return problems


# --- the scraper ---------------------------------------------------------------
def scrape_articles(known_ids=None, mode="incremental", start_page=1, end_page=None, delay=0.25,
                    max_pages=None, max_new=None, stop_after_known_pages=1, session=None, on_page=None):
    """
    Scrape the archive. No file IO here.

    known_ids   news_ids that are already stored (they are skipped, never downloaded again)
    mode        "incremental": newest first, stop after `stop_after_known_pages` consecutive pages
                               that contain only known articles (the normal daily run)
                "backfill"   : walk start_page..end_page (end_page None = to the end of the archive)
    max_pages   safety cap on how many pages one call may read
    max_new     stop once this many new valid records were collected
    on_page     optional callback(list_of_new_records_of_this_page) - e.g. to checkpoint to disk

    Returns (records, stats). `records` = only NEW, VALID records. Raises ScrapeError if page 1
    cannot be read at all (so that Airflow shows a red task instead of a silent "0 new").
    """
    if mode not in ("incremental", "backfill"):
        raise ValueError("mode must be 'incremental' or 'backfill'")
    known = {str(k) for k in (known_ids or [])}
    session = session or requests.Session()
    stats = {"mode": mode, "pages_scanned": 0, "new": 0, "skipped_empty_text": 0, "rejected": 0,
             "failed_pages": [], "total_count": None, "stopped_because": "end_of_range"}

    # probe: total number of articles / pages (only informative; failure is not fatal)
    last_page = end_page
    probe = _get(session, INDEX_ENDPOINT, params={"sectionId": SECTION_ID, "pageIndex": 1}, timeout=10)
    if probe is None:
        raise ScrapeError("moi.gov.eg did not answer (index page 1 failed after retries)")
    try:
        total = (probe.json().get("pager") or {}).get("totalCount")
        if isinstance(total, int) and total > 0:
            stats["total_count"] = total
            site_pages = (total + ARTICLES_PER_PAGE - 1) // ARTICLES_PER_PAGE
            last_page = site_pages if end_page is None else min(end_page, site_pages)
            logger.info("Archive: %s articles / %s pages", f"{total:,}", site_pages)
    except ValueError:
        logger.warning("Probe response was not JSON - will stop at the first empty page instead")

    records, seen_this_run, known_pages_in_a_row = [], set(), 0
    page = start_page
    while last_page is None or page <= last_page:
        if max_pages is not None and stats["pages_scanned"] >= max_pages:
            stats["stopped_because"] = "max_pages"
            break
        resp = _get(session, INDEX_ENDPOINT, params={"sectionId": SECTION_ID, "pageIndex": page}, timeout=12)
        if resp is None:
            logger.error("Index page %s failed after retries - skipping it", page)
            stats["failed_pages"].append(page)
            page += 1
            continue
        try:
            results = resp.json().get("results") or []
        except ValueError:
            logger.error("Index page %s is not JSON - skipping it", page)
            stats["failed_pages"].append(page)
            page += 1
            continue
        stats["pages_scanned"] += 1
        if not results:
            stats["stopped_because"] = "empty_page"
            logger.info("Page %s is empty - end of archive", page)
            break

        page_new, unknown_on_page = [], 0
        for article in results:
            news_id = article.get("newsId")
            if not news_id or news_id in seen_this_run:
                continue
            seen_this_run.add(news_id)
            if str(news_id) in known:
                continue
            unknown_on_page += 1
            text, paragraphs = fetch_article_details(session, news_id)
            rec = build_record(article, text, paragraphs)
            problems = validate_record(rec)
            if problems:
                if not text.strip():
                    stats["skipped_empty_text"] += 1
                else:
                    stats["rejected"] += 1
                logger.warning("Not saved %s: %s (will be retried next run)", news_id, "; ".join(problems))
                time.sleep(delay)
                continue
            page_new.append(rec)
            time.sleep(delay)
            if max_new is not None and stats["new"] + len(page_new) >= max_new:
                break

        records.extend(page_new)
        stats["new"] += len(page_new)
        if on_page and page_new:
            on_page(page_new)
        logger.info("Page %s | +%d new | total new this run: %d", page, len(page_new), stats["new"])

        if max_new is not None and stats["new"] >= max_new:
            stats["stopped_because"] = "max_new"
            break
        if mode == "incremental":
            known_pages_in_a_row = known_pages_in_a_row + 1 if unknown_on_page == 0 else 0
            if known_pages_in_a_row >= stop_after_known_pages:
                stats["stopped_because"] = "caught_up"
                break
        page += 1

    logger.info("Scrape finished: %s", stats)
    return records, stats


# --- file helpers (only used by the command line) ----------------------------------
def load_json_records(path):
    path = Path(path)
    if not path.exists():
        return {}
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as e:
        logger.warning("Could not read %s (%s) - starting fresh", path, e)
        return {}
    return {r["news_id"]: r for r in data if isinstance(r, dict) and r.get("news_id")}


def save_json_records(records_by_id, path):
    """Atomic write: a crash in the middle never corrupts the file."""
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(list(records_by_id.values()), ensure_ascii=False, indent=2), encoding="utf-8")
    tmp.replace(path)


def extract_crime_cases(start_page=1, end_page=None, output_path=None, delay=0.25, mode="backfill"):
    """Backwards-compatible wrapper of the old function: resumable, checkpoint after every page."""
    if output_path is None:
        output_path = Path(__file__).resolve().parent.parent / "data" / "bronze_crime_news.json"
    output_path = Path(output_path)
    store = load_json_records(output_path)
    logger.info("Found %d previously saved articles in %s", len(store), output_path)

    def checkpoint(new_records):
        for r in new_records:
            store[r["news_id"]] = r
        save_json_records(store, output_path)

    try:
        scrape_articles(known_ids=store.keys(), mode=mode, start_page=start_page, end_page=end_page,
                        delay=delay, on_page=checkpoint)
    except KeyboardInterrupt:
        logger.warning("Paused by user - checkpoint is already saved (%d articles).", len(store))
    save_json_records(store, output_path)
    logger.info("Bronze file: %s | articles: %d", output_path, len(store))
    return list(store.values())


def main(argv=None):
    for stream in (sys.stdout, sys.stderr):  # Windows consoles: print Arabic without crashing
        try:
            stream.reconfigure(encoding="utf-8", errors="replace")
        except Exception:  # noqa: BLE001
            pass
    logging.basicConfig(level=logging.INFO, format="%(asctime)s | %(levelname)-8s | %(message)s",
                        datefmt="%Y-%m-%d %H:%M:%S", handlers=[logging.StreamHandler(sys.stdout)])
    ap = argparse.ArgumentParser(description="Scrape MOI crime news into a bronze JSON file")
    ap.add_argument("--output", help="default: <project>/data/bronze_crime_news.json")
    ap.add_argument("--mode", choices=["backfill", "incremental"], default="backfill")
    ap.add_argument("--start-page", type=int, default=1)
    ap.add_argument("--end-page", type=int, default=None)
    ap.add_argument("--delay", type=float, default=0.25)
    args = ap.parse_args(argv)
    try:
        extract_crime_cases(args.start_page, args.end_page, args.output, args.delay, args.mode)
    except ScrapeError as e:
        raise SystemExit(f"ERROR: {e}")


if __name__ == "__main__":
    main()
