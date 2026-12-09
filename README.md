<div align="center">

# 🇪🇬 Egyptian MOI Crime Analytics Pipeline

### From unstructured Arabic press releases to a structured analytical warehouse

An end-to-end data engineering pipeline that collects crime-related articles from Egypt's Ministry of Interior website, extracts and structures information using an LLM, cleans and models the data in Azure PostgreSQL, and delivers interactive dashboards through Streamlit and Power BI to analyze reported crime across Egypt by type, location, and trends over time.

<p>
  <a href="https://egypt-crime-observatory.streamlit.app/">
    <img src="https://img.shields.io/badge/Live_Demo-Open_Observatory-FF4B4B?style=for-the-badge&logo=streamlit&logoColor=white" alt="Live Demo">
  </a>
</p>

<p>
  <img src="https://img.shields.io/badge/Python-3.11+-193657?logo=python&logoColor=white" alt="Python">
  <img src="https://img.shields.io/badge/Apache_Airflow-3.3-017CEE?logo=apacheairflow&logoColor=white" alt="Airflow">
  <img src="https://img.shields.io/badge/PostgreSQL-Azure-193657?logo=postgresql&logoColor=white" alt="PostgreSQL">
  <img src="https://img.shields.io/badge/Groq-LLM-E5A33C?logoColor=white" alt="Groq">
  <img src="https://img.shields.io/badge/Streamlit-Dashboard-FF4B4B?logo=streamlit&logoColor=white" alt="Streamlit">
  <img src="https://img.shields.io/badge/Power_BI-Analytics-E5A33C?logo=powerbi&logoColor=black" alt="Power BI">
</p>


</div>

---

<h2 align="center">Application Previews</h2>

<div align="center">
  <img src="docs/images/streamlit_overview.png" width="48%" alt="Streamlit Observatory Overview">
  <img src="docs/images/streamlit_geography.png" width="48%" alt="Streamlit Observatory Governorate Map">
  <p><em>Left: Live Streamlit Overview (5 KPIs and Monthly Release Trajectory). Right: 27-Governorate Map and Rankings in <a href="https://egypt-crime-observatory.streamlit.app/">Egypt Crime Observatory</a>.</em></p>
</div>

---

## 🧭 Navigation

| Section | Contents |
| --- | --- |
| [Overview](#problem--outcome) | Problem statement and pipeline results |
| [Architecture](#system-architecture) | End-to-end architecture and processing steps |
| [Tech Stack](#tech-stack) | Tools and responsibilities |
| [Engineering Decisions](#key-engineering-decisions) | Design tradeoffs and reasoning |
| [Orchestration](#orchestration-airflow-33) | Scheduled + asset-triggered Airflow DAGs |
| [Data Model](#data-model--gold-star-schema) | PostgreSQL schemas, ERD, grain, and anti-fanout |
| [Data Quality](#data-quality-gate) | Six SQL checks, thresholds, and observed values |
| [Dashboards](#dashboards) | Streamlit web app and Power BI dashboard |
| [Setup](#how-to-run-locally) | Local setup and execution instructions |
| [Structure](#repository-structure) | Repository directory layout |
| [Limitations](#known-limitations--next-steps) | Current gaps and planned fixes |
| [Team & Data Source](#team) | Contributors and source disclaimer |

---

## Problem & Outcome

Egypt's Ministry of Interior (`moi.gov.eg`) publishes daily enforcement updates strictly as unstructured Arabic prose. Extracting structured facts with manual scripts or regex fails across Arabic spelling variations, mixed units (tons, kg, grams), multi-case campaigns vs. individual incidents, and non-criminal announcements.

This pipeline automates scraping, LLM structuring, Arabic text cleaning, unit/currency repair, and dimensional modeling so dashboards query clean warehouse tables rather than raw articles.

---

## System Architecture

<div align="center">
  <img src="docs/images/moi_architecture.png" width="100%" alt="Egyptian MOI Crime Intelligence Architecture">
  <p><em>End-to-end ingestion, LLM extraction, warehouse layers, orchestration, and serving architecture.</em></p>
</div>

### How Data Moves

1. **Fetch (`moi_bronze`):** Runs daily at `22:00` Cairo time, compares article UUIDs against `bronze.raw_news`, and inserts only new raw Arabic text and UTC timestamps. Skips downstream runs cleanly when zero new articles exist.
2. **Extract (`moi_extract`):** Triggered automatically after Bronze loads new rows. Sends up to `30` pending articles per run to Groq Cloud (`api.groq.com`, prompt `v4`) through a 1-slot pool (`groq_pool`) and upserts JSONB payloads into `staging.extracted_news`. Failing rows move to `staging.extraction_errors` and stop retrying after 3 attempts.
3. **Normalize (`moi_silver`):** Triggered after Staging updates. Rebuilds `dw.*` relational tables from JSONB, runs [silver_clean.sql](airflow/dags/sql/silver_clean.sql) to normalize Arabic characters and governorates/police stations, and asserts exact row parity (`staging == dw == silver`).
4. **Build Gold Star Schema (`moi_gold`):** Triggered after Silver validation. Executes [sql/build_gold.sql](sql/build_gold.sql) as database role `team` to filter non-criminal posts, repair Arabic comma/unit errors, and populate the 7-table `gold.*` schema.
5. **Validate (`validate_gold`):** Executes 6 SQL assertions on Gold inside `moi_gold` before publishing the final Airflow Asset.
6. **Serve:** Streamlit and Power BI read directly from the 7 `gold.*` tables with no raw Silver exposure.

> **Hosting boundary:** Docker Compose runs **only** the local Apache Airflow 3.3 stack (API server, scheduler, DAG processor, Celery workers, triggerer, Redis, and Airflow's internal PostgreSQL 16 metadata DB). Groq inference and Azure Database for PostgreSQL (`moi_crimes`) are external cloud services accessed over HTTPS/TLS.

---

## Tech Stack

| Layer | Tool | What It Does |
| --- | --- | --- |
| Ingestion & Scraping | Python 3.11+, `requests`, BeautifulSoup | Fetches MOI API pages incrementally and scrapes full Arabic article text |
| LLM Structuring | Groq API (`openai/gpt-oss-120b` via OpenAI SDK) | Extracts incidents, locations, crime types, and seized items from Arabic text |
| Data Warehouse | Azure Database for PostgreSQL (`moi_crimes`) | Stores Bronze, Staging, DW, Silver, and Gold Star Schema tables over SSL |
| Orchestration | Apache Airflow 3.3.2 (`CeleryExecutor`, Redis) | Four-DAG pipeline: scheduled ingestion plus asset-triggered downstream DAGs |
| Containers | Docker Compose | Hosts the local Airflow cluster and worker dependencies cleanly |
| Quality Checks | Python + SQL (`validate_gold()` & `pytest`) | Runs 6 data quality assertions on Gold before serving BI layers |
| Web Observatory | Streamlit + Plotly | Live bilingual (Arabic RTL / English) analytics app |
| BI Reporting | Power BI | Direct 7-table Star Schema model across 4 Arabic pages |

---

## Key Engineering Decisions

- **LLM extraction instead of regex:** Arabic press releases vary in phrasing, punctuation, and how drugs, locations, and suspect roles appear. Structured LLM prompting (`v4`) plus schema checks handles phrasing variety far more reliably than regex rules.
- **Raw text in `bronze` + JSONB in `staging` before relational unpacking:** Saving raw articles in `bronze.raw_news` and raw LLM JSON in `staging.extracted_news` lets us rebuild SQL normalization or re-run failed records without re-scraping `moi.gov.eg`.
- **Separate bridge table (`bridge_incident_item`) for seizures:** A single MOI release frequently lists multiple seized narcotics, weapons, or vehicles. Isolating items in a bridge table prevents join multiplication on arrest counts, deaths, and EGP values.
- **Four-DAG Airflow pipeline (scheduled ingestion + asset-triggered downstream):** Separating fetch, LLM extraction, Silver cleaning, and Gold modeling isolates failure boundaries; for instance, hitting Groq's daily free limit skips remaining articles cleanly without corrupting Bronze or Silver.
- **PostgreSQL SQL transforms instead of Spark:** On the current dataset (`2,172` Silver releases / `4,581` seized item rows as of `2026-12-09`), rebuilding Silver and Gold in PostgreSQL SQL completes in under a second (`~0.2–0.5s` observed) without cluster overhead.

---

## Orchestration (Airflow 3.3)

Four-DAG Apache Airflow pipeline combining scheduled daily ingestion with asset-triggered downstream processing:

```mermaid
flowchart LR
    Cron["Daily Cron<br/>22:00 Cairo"] --> D1["1. moi_bronze<br/>Scrape to bronze.raw_news"]
    D1 -->|Asset: bronze_raw_news| D2["2. moi_extract<br/>Groq API to staging.extracted_news"]
    D2 -->|Asset: staging_extracted_news| D3["3. moi_silver<br/>dw.* to silver.*"]
    D3 -->|Asset: silver_clean_star| D4["4. moi_gold<br/>build_gold.sql + 6 checks"]
```

| DAG | Trigger | Input -> Output | Behavior |
| --- | --- | --- | --- |
| [`moi_bronze`](airflow/dags/moi_bronze.py) | Daily cron `0 22 * * *` (Cairo) | `moi.gov.eg` -> `bronze.raw_news` | Skips known IDs (`ON CONFLICT DO NOTHING`); raises `AirflowSkipException` on empty days |
| [`moi_extract`](airflow/dags/moi_extract.py) | Asset `bronze_raw_news` | `bronze.raw_news` -> `staging.extracted_news` | Caps at `30`/run, 1-slot `groq_pool`, skips cleanly on Groq daily limit, dead-letters after 3 fails |
| [`moi_silver`](airflow/dags/moi_silver.py) | Asset `staging_extracted_news` | `staging` -> `dw.*` -> `silver.*` | Runs `dw_rebuild.sql` + `silver_clean.sql`, checks `staging == dw == silver` counts, grants `SELECT` to `team` |
| [`moi_gold`](airflow/dags/moi_gold.py) | Asset `silver_clean_star` | `silver.*` -> `gold.*` | Runs [sql/build_gold.sql](sql/build_gold.sql) as role `team` and fails the run if any Gold assertion fails |

<div align="center">
  <img src="docs/images/airflow_dags.png" width="100%" alt="Apache Airflow 3.3 Active DAGs UI">
  <p><em>Live Apache Airflow 3.3 UI showing all four active DAGs (<code>moi_bronze</code> on daily cron plus <code>moi_extract</code>, <code>moi_silver</code>, and <code>moi_gold</code> triggered by Airflow Assets).</em></p>
</div>

---

## Data Model & Gold Star Schema

Data moves across five PostgreSQL schemas with separate role permissions (`moi_crime` owns raw through Silver and grants `SELECT` on Silver; `team` owns Gold and powers read-only dashboards):

| Schema | Owner Role | Purpose |
| --- | --- | --- |
| `bronze` | `moi_crime` | Raw Arabic text, URLs, and UTC timestamps (`raw_news`, UUID PK) |
| `staging` | `moi_crime` | Groq JSONB payloads (`extracted_news`) and quarantined errors (`extraction_errors`) |
| `dw` | `moi_crime` | Initial 11-table relational unpack of staging JSON |
| `silver` | `moi_crime` | Cleaned 11-table relational schema with normalized Arabic text and locations |
| `gold` | `team` | Curated 7-table Star Schema filtered strictly to criminal press releases |

<div align="center">
  <img src="docs/images/gold_star_schema.png" width="100%" alt="Gold Layer Star Schema ERD">
  <p><em>Seven-table Gold Star Schema: <code>fact_incident</code>, <code>bridge_incident_item</code>, and five conformed dimensions.</em></p>
</div>

<div align="center">
  <img src="docs/images/pgadmin_gold_warehouse.png" width="100%" alt="Azure PostgreSQL Medallion Schemas and Gold Fact Table in pgAdmin 4">
  <p><em>Live Azure PostgreSQL warehouse in pgAdmin 4 showing the Medallion schemas (<code>bronze</code>, <code>staging</code>, <code>dw</code>, <code>silver</code>, <code>gold</code>) and <code>gold.fact_incident</code> query results.</em></p>
</div>

### Grain, Dimensions, and Anti-Fanout Rule

*(Row counts below reflect the live Azure warehouse on `2026-12-09` and grow automatically via daily `moi_bronze` -> `moi_gold` runs.)*

- **Fact table (`gold.fact_incident`, `1,900` rows):** Grain is **one row per verified criminal MOI press release** (`1:1` unique `news_key`, filtered to `is_criminal_incident = TRUE` and excluding `administrative` and `rumor_denial` event types). Holds casualty/arrest counts and cleaned `financial_value` (`is_financial_corrected`).
- **Bridge table (`gold.bridge_incident_item`, `4,581` rows):** Grain is **one seized item row per press release**. Converts Arabic tons/kg/grams into standardized `quantity_kg` and flags repairs with `is_unit_corrected`.
- **Dimensions (`5` tables):** `dim_date` (`537` rows), `dim_location` (`444` rows with `police_station_clean`), `dim_event` (`7` rows), `dim_item` (`1,231` rows, joined via the bridge only), and `dim_crime_type` (`1,846` rows).
  - *Note on `dim_crime_type` cardinality:* While `crime_category` uses a controlled classification (mapped cleanly into 6 core Arabic categories + category codes in Silver), `dim_crime_type` inherits unique combinations of `(crime_category, crime_subcategory, crime_type)` including granular Arabic subcategories from `dw.dim_crime_type` and secondary offenses (`1,846` rows across `2,172` releases).
- **Anti-fanout rule:** Because `fact_incident` -> `bridge_incident_item` is `1 : N`, release counts, arrests, deaths, and EGP values must always be summed from `gold.fact_incident` alone without joining `gold.bridge_incident_item`.

---

## Data Quality Gate

Six SQL checks run both automatically at the end of `moi_gold` inside [`validate_gold()`](airflow/dags/moi_gold.py) and via `pytest` in [`tests/test_gold_quality.py`](tests/test_gold_quality.py):

| Check | What It Verifies | Enforced Threshold | Observed Live Value (`2026-12-09`) |
| --- | --- | --- | --- |
| Gold completeness | Gold fact rows sit within expected bounds with zero NULL keys | `>= 1,500` and `<=` Silver count | `1,900` rows, `0` NULL `date_key`/`news_key` |
| Non-criminal leaks | Zero `administrative` or `rumor_denial` rows in `gold.fact_incident` | `== 0` | `0` leaks |
| Grain uniqueness | Every `news_key` appears once in `gold.fact_incident` | `0` duplicates | `0` duplicates |
| Unit normalization | Unnormalized Arabic unit spellings eliminated from `unit_clean` | `0` raw variants | `0` raw variants |
| Weight outliers | Drug `quantity_kg` free of 1,000x ton/gram errors | `< 50,000 kg` per item row | Max `4,000.00 kg` |
| Financial cleanup | No fake-zero EGP rows and no billion-scale Arabic comma errors | `0` zeros and `< 5,000,000,000 EGP` | `0` zeros, max `1.4B EGP` |

> **Scope of validation:** Here, "verified" means a press release passed automated criminal-event classification (`is_criminal_incident = TRUE`, excluding `administrative` and `rumor_denial`) and SQL quality checks, not independent field verification of police reports.

---

## Dashboards

### 1. Streamlit Live Observatory
- **Live URL:** [https://egypt-crime-observatory.streamlit.app/](https://egypt-crime-observatory.streamlit.app/)
- **Source:** [dashboard/app.py](dashboard/app.py), [dashboard/db.py](dashboard/db.py), [dashboard/charts.py](dashboard/charts.py), [dashboard/labels.py](dashboard/labels.py)
- **What it includes:**
  - Arabic RTL and Bilingual (`AR · EN`) toggle across 6 tabs: Overview, Geography, Operations, Contraband, Data Quality, and Case Dossier.
  - Scope filter separating single-incident releases from multi-case enforcement campaigns (`is_aggregate_report`).
  - Interactive 27-governorate map, monthly trends, lethality rates across event types, and case search with links back to source releases.
  - Executes two separate cached queries (`load_incidents` and `load_items`, `ttl=600s`) so item rows never double-count release or arrest metrics.

### 2. Power BI Executive Dashboard
- **Workbook:** [powerbi/moi_eg.pbix](powerbi/moi_eg.pbix) connects directly to all 7 `gold.*` tables in Azure PostgreSQL across 4 Arabic report pages backed by dedicated `Table_Measures` DAX calculations.

<div align="center">
  <img src="powerbi/screenshots/01_overview.jpeg" width="48%" alt="Power BI Overview Page (النظرة العامة)">
  <img src="powerbi/screenshots/02_geography_and_crimes.jpeg" width="48%" alt="Power BI Geography and Crimes Page (التحليل الجغرافي والجرائم)">
  <p><em>Left: Overview (<code>النظرة العامة</code>). Right: Geography &amp; Crime Categories (<code>التحليل الجغرافي والجرائم</code>).</em></p>
</div>

<details>
<summary><strong>View remaining Power BI pages (Seizures &amp; Police Stations)</strong></summary>
<br>
<div align="center">
  <img src="powerbi/screenshots/03_seizures_and_campaigns.jpeg" width="48%" alt="Power BI Seizures and Campaigns Page (المضبوطات والحملات)">
  <img src="powerbi/screenshots/04_police_stations_and_details.jpeg" width="48%" alt="Power BI Police Stations and Details Page (الاستكشاف التفصيلي وأقسام الشرطة)">
  <p><em>Left: Seizures &amp; Campaigns (<code>المضبوطات والحملات</code>). Right: Police Stations &amp; Details (<code>الاستكشاف التفصيلي وأقسام الشرطة</code>).</em></p>
</div>
</details>

---

## How to Run Locally

### 1. Environment Setup

```bash
git clone https://github.com/nhahub/NHA-5-079.git
cd NHA-5-079

python -m venv .venv
# Windows PowerShell: .venv\Scripts\Activate.ps1
# Linux / macOS: source .venv/bin/activate
pip install -r requirements.txt

cp .env.example .env
# Populate PGHOST, PGPORT, PGDATABASE, PGUSER, PGPASSWORD, PGSSLMODE
```

### 2. Rebuild Gold & Run Quality Tests

> [!WARNING]
> **Database rebuild warning:** `sql/build_gold.sql` runs `DROP TABLE IF EXISTS gold.* CASCADE` and rebuilds all 7 Gold tables cleanly from `silver.*`. Always point `.env` at a **development or test database** before testing schema or SQL edits so you do not overwrite production analytics tables during live dashboard traffic.

```bash
python src/run_gold.py
pytest tests/ -v
```

### 3. Launch the Streamlit Observatory Locally

```bash
streamlit run dashboard/app.py
```

### 4. Run the Airflow Stack (Docker Compose)

Detailed Airflow setup instructions live in [airflow/README.md](airflow/README.md). Quick start:

```bash
cd airflow
docker compose up -d --build
```

In the Airflow UI (`http://localhost:8080`):
1. Add PostgreSQL connections `azure_pg` (admin role for Bronze/Staging/DW/Silver) and `azure_pg_team` (`team` role for Gold) with `{"sslmode": "require"}`.
2. Add Airflow Variable `GROQ_API_KEY`.
3. Create Pool `groq_pool` with `1` slot.
4. Unpause `moi_bronze`, `moi_extract`, `moi_silver`, and `moi_gold`.

---

## Repository Structure

<details>
<summary><strong>📁 View Repository Structure</strong></summary>

```text
NHA-5-079/
├── airflow/
│   ├── docker-compose.yaml          # Airflow 3.3.2 Celery cluster, Redis, local metadata PG16
│   ├── Dockerfile                   # Extends apache/airflow:3.3.2 with pipeline packages
│   ├── requirements.txt             # Dependencies installed inside the Airflow image
│   ├── dags/
│   │   ├── moi_bronze.py            # DAG 1: scheduled daily scrape -> bronze.raw_news
│   │   ├── moi_extract.py           # DAG 2: asset-triggered Groq LLM -> staging.extracted_news
│   │   ├── moi_silver.py            # DAG 3: asset-triggered staging -> dw.* -> silver.*
│   │   ├── moi_gold.py              # DAG 4: asset-triggered build_gold.sql + 6 checks
│   │   ├── moi_lib/                 # Scraper client, v4 Groq extractor, DB & Asset definitions
│   │   └── sql/                     # Bronze/Staging DDL, DW rebuild, Silver cleaning SQL
│   └── scripts/                     # One-time helper for loading historical Bronze JSON files
├── sql/
│   └── build_gold.sql               # Builds the 7 Gold Star Schema tables, constraints, and repairs
├── src/
│   └── run_gold.py                  # Standalone CLI runner for sql/build_gold.sql
├── dashboard/
│   ├── app.py                       # Bilingual / Arabic RTL Streamlit observatory
│   ├── charts.py                    # Plotly charts and CARTO Egypt governorate map
│   ├── db.py                        # Separate cached Gold fact & bridge queries (10m TTL)
│   └── labels.py                    # Governorate coordinates, AR/EN labels, and formatters
├── powerbi/
│   ├── moi_eg.pbix                  # 4-page Arabic Power BI Desktop report linked to gold.*
│   └── screenshots/                 # Page previews for Overview, Geography, Seizures & Stations
├── tests/
│   └── test_gold_quality.py         # pytest suite matching validate_gold() assertions
├── ingestion/                       # Legacy standalone CLI & Dockerfile used for historical backfill
├── docs/
│   ├── images/
│   │   ├── moi_architecture.png       # System architecture diagram (+ editable .drawio source)
│   │   ├── gold_star_schema.png       # Gold Star Schema ERD (+ editable .drawio source)
│   │   ├── airflow_dags.png           # Live Apache Airflow 3.3 active DAGs screenshot
│   │   ├── pgadmin_gold_warehouse.png # Live Azure PostgreSQL Medallion & Gold table screenshot
│   │   ├── streamlit_overview.png     # Streamlit Observatory Overview screenshot
│   │   └── streamlit_geography.png    # Streamlit Observatory Governorate map screenshot
│   ├── infographic/
│   │   └── MOI_Crime_Analytics_Infographic.pdf  # 16:9 single-slide project infographic (+ .png)
│   ├── presentation/
│   │   └── MOI_Crime_Analytics_Presentation.pdf # Final graduation defense slide deck (+ .pptx)
│   └── *.pdf                        # Phase 1-7 project documentation deliverables
├── .env.example                     # PostgreSQL connection variable template
└── requirements.txt                 # Local Python environment dependencies
```

</details>

---

## Known Limitations & Next Steps

- **Groq free-tier rate ceiling:** Daily extraction caps at `30` articles per run (`moi_daily_llm_cap`), throttling multi-thousand article backfills without split API keys.
- **High `dim_crime_type` cardinality (`1,846` rows):** Granular free-text `crime_subcategory` values sit alongside the core `crime_category` grouping; future normalization could consolidate sparse subcategories into fewer canonical groups.
- **No formal precision/recall LLM benchmark:** Extraction quality is guarded through schema validation, null audits, and outlier rules rather than scored against a labeled evaluation sample.
- **Full-table Silver/Gold rebuilds & live-DB tests:** `silver_clean.sql` and `build_gold.sql` drop and rebuild tables in seconds at ~2K rows, but would require incremental merges at larger scale; `pytest` also checks live Azure PostgreSQL directly without an isolated CI mock database yet.

---

## Team

| Team Member | LinkedIn |
| --- | --- |
| **Ahmed Ali** | [linkedin.com/in/ahmedaliy](https://www.linkedin.com/in/ahmedaliy/) |
| **Omar Elhadidi** | [linkedin.com/in/omar-elhadidi-de](https://www.linkedin.com/in/omar-elhadidi-de/) |
| **Mahmoud Ibrahim** | [linkedin.com/in/eng--mahmoud-ibrahim](https://www.linkedin.com/in/eng--mahmoud-ibrahim/) |
| **Shahd Hagag** | [linkedin.com/in/shahd-hagag-92a3a1328](https://www.linkedin.com/in/shahd-hagag-92a3a1328/) |
| **Sondos Ahmed** | [linkedin.com/in/sondos-ahmed-habiba](https://www.linkedin.com/in/sondos-ahmed-habiba/) |
| **Konoz Nashaat** | [linkedin.com/in/konoznashaat](https://www.linkedin.com/in/konoznashaat/) |

---

## Data Source & Disclaimer

This is an independent academic graduation project built under the **Digital Egypt Pioneers Initiative (DEPI)**. It collects and analyzes publicly available press releases published by Egypt's Ministry of Interior (`moi.gov.eg`) and is **not** an official system, publication, or endorsement of Egypt's Ministry of Interior.
