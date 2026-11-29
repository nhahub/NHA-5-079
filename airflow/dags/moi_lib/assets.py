from airflow.sdk import Asset

# logical names only (nothing reads these URIs); the schedule of the next DAG is "when this asset is updated"
BRONZE_RAW_NEWS = Asset(name="bronze_raw_news", uri="moi://bronze/raw_news")
STAGING_EXTRACTED = Asset(name="staging_extracted_news", uri="moi://staging/extracted_news")
SILVER_CLEAN = Asset(name="silver_clean_star", uri="moi://silver/clean_star")
GOLD_STAR = Asset(name="gold_star_schema", uri="moi://gold/star_schema")
