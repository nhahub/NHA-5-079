-- dw_rebuild.sql : rebuild the raw star schema (dw.*) from staging.extracted_news.
-- Executed by the moi_silver DAG inside ONE transaction: if anything fails, the old gold data stays.
TRUNCATE dw.bridge_incident_secondary_crime, dw.bridge_incident_item, dw.bridge_incident_person,
         dw.fact_incident, dw.dim_news, dw.dim_location, dw.dim_crime_type, dw.dim_event,
         dw.dim_person, dw.dim_item, dw.dim_date RESTART IDENTITY CASCADE;

-- helper views over staging (temporary, die with the transaction) ----------------
CREATE TEMP VIEW v_news AS
SELECT s.id, s.payload AS p FROM staging.extracted_news s;

CREATE TEMP VIEW v_persons AS
SELECT v.id, e AS j
FROM v_news v,
     jsonb_array_elements(CASE WHEN jsonb_typeof(v.p->'persons') = 'array' THEN v.p->'persons' ELSE '[]'::jsonb END) e;

CREATE TEMP VIEW v_items AS
SELECT v.id, e AS j
FROM v_news v,
     jsonb_array_elements(CASE WHEN jsonb_typeof(v.p->'items') = 'array' THEN v.p->'items' ELSE '[]'::jsonb END) e;

CREATE TEMP VIEW v_secondary AS
SELECT v.id, e AS j
FROM v_news v,
     jsonb_array_elements(CASE WHEN jsonb_typeof(v.p->'secondary_crimes') = 'array' THEN v.p->'secondary_crimes' ELSE '[]'::jsonb END) e;

-- DIMENSIONS ------------------------------------------------------------------------
INSERT INTO dw.dim_date (date_key, full_date, day, month, month_name, quarter, year, day_of_week, week_of_year)
SELECT DISTINCT
    (p->'dim_date'->>'date_key')::int, (p->'dim_date'->>'full_date')::date,
    (p->'dim_date'->>'day')::smallint, (p->'dim_date'->>'month')::smallint,
    p->'dim_date'->>'month_name', (p->'dim_date'->>'quarter')::smallint,
    (p->'dim_date'->>'year')::smallint, (p->'dim_date'->>'day_of_week')::smallint,
    (p->'dim_date'->>'week_of_year')::smallint
FROM v_news
ON CONFLICT (date_key) DO NOTHING;

INSERT INTO dw.dim_news (source_news_id, title, publication_date, source_url, image_url,
                         section_id, paragraphs_count, raw_text_reference, ingested_at)
SELECT
    (p->'dim_news'->>'source_news_id')::uuid,
    COALESCE(p->'dim_news'->>'title', ''),
    (p->'dim_news'->>'publication_date')::timestamptz,
    p->'dim_news'->>'source_url', p->'dim_news'->>'image_url',
    (p->'dim_news'->>'section_id')::int, (p->'dim_news'->>'paragraphs_count')::int,
    p->'dim_news'->>'raw_text_reference',
    (p->'dim_news'->>'ingested_at')::timestamp
FROM v_news
ON CONFLICT (source_news_id) DO UPDATE SET
    title = EXCLUDED.title, publication_date = EXCLUDED.publication_date,
    source_url = EXCLUDED.source_url, image_url = EXCLUDED.image_url,
    section_id = EXCLUDED.section_id, paragraphs_count = EXCLUDED.paragraphs_count,
    raw_text_reference = EXCLUDED.raw_text_reference, ingested_at = EXCLUDED.ingested_at;

INSERT INTO dw.dim_location (governorate, city, police_station, region, country)
SELECT DISTINCT
    p->'dim_location'->>'governorate', p->'dim_location'->>'city',
    p->'dim_location'->>'police_station', p->'dim_location'->>'region',
    COALESCE(p->'dim_location'->>'country', 'مصر')
FROM v_news
ON CONFLICT (governorate, city, police_station) DO NOTHING;

INSERT INTO dw.dim_crime_type (crime_category, crime_subcategory, crime_type)
SELECT DISTINCT COALESCE(p->'dim_crime_type'->>'crime_category', 'unknown'),
       p->'dim_crime_type'->>'crime_subcategory', p->'dim_crime_type'->>'crime_type'
FROM v_news
ON CONFLICT (crime_category, crime_subcategory, crime_type) DO NOTHING;

INSERT INTO dw.dim_crime_type (crime_category, crime_subcategory, crime_type)
SELECT DISTINCT COALESCE(j->>'crime_category', 'unknown'), NULL, j->>'crime_type'
FROM v_secondary
ON CONFLICT (crime_category, crime_subcategory, crime_type) DO NOTHING;

INSERT INTO dw.dim_event (event_type)
SELECT DISTINCT COALESCE(p->'dim_event'->>'event_type', 'unknown') FROM v_news
ON CONFLICT (event_type) DO NOTHING;

INSERT INTO dw.dim_person (person_role, gender, residence_governorate, residence_region)
SELECT DISTINCT COALESCE(j->>'person_role', 'unknown'), j->>'gender',
       j->>'residence_governorate', j->>'residence_region'
FROM v_persons
ON CONFLICT (person_role, gender, residence_governorate, residence_region) DO NOTHING;

INSERT INTO dw.dim_item (item_category, item_type)
SELECT DISTINCT COALESCE(j->>'item_category', 'other'), COALESCE(j->>'item_type', '')
FROM v_items
ON CONFLICT (item_category, item_type) DO NOTHING;

-- FACT -----------------------------------------------------------------------
INSERT INTO dw.fact_incident (
    news_key, date_key, location_key, crime_type_key, event_key,
    incident_date, incident_date_text, incident_count,
    suspect_count, victim_count, injury_count, death_count, arrested_count,
    seized_item_count, financial_value, financial_value_basis, is_criminal_incident,
    legal_action, investigation_status, description,
    location_text, event_description, crime_description,
    needs_review, model, prompt_version, extracted_at)
SELECT
    n.news_key,
    (v.p->'dim_date'->>'date_key')::int,
    l.location_key, ct.crime_type_key, ev.event_key,
    (f->>'incident_date')::date, f->>'incident_date_text',
    COALESCE((f->>'incident_count')::smallint, 0),
    (f->>'suspect_count')::int, (f->>'victim_count')::int, (f->>'injury_count')::int,
    (f->>'death_count')::int, (f->>'arrested_count')::int,
    COALESCE((f->>'seized_item_count')::int, 0),
    (f->>'financial_value')::numeric, f->>'financial_value_basis',
    COALESCE((f->>'is_criminal_incident')::boolean, false),
    f->>'legal_action', f->>'investigation_status', f->>'description',
    v.p->'dim_location'->>'location_text', v.p->'dim_event'->>'event_description',
    v.p->'dim_crime_type'->>'description',
    CASE WHEN jsonb_typeof(v.p->'needs_review') = 'array'
         THEN ARRAY(SELECT jsonb_array_elements_text(v.p->'needs_review')) ELSE '{}'::text[] END,
    v.p->>'model', v.p->>'prompt_version', (v.p->>'extracted_at')::timestamp
FROM v_news v
CROSS JOIN LATERAL (SELECT v.p->'fact_incident' AS f) x
JOIN dw.dim_news n ON n.source_news_id = v.id
JOIN dw.dim_location l
  ON  l.governorate    IS NOT DISTINCT FROM v.p->'dim_location'->>'governorate'
  AND l.city           IS NOT DISTINCT FROM v.p->'dim_location'->>'city'
  AND l.police_station IS NOT DISTINCT FROM v.p->'dim_location'->>'police_station'
JOIN dw.dim_crime_type ct
  ON  ct.crime_category    = COALESCE(v.p->'dim_crime_type'->>'crime_category', 'unknown')
  AND ct.crime_subcategory IS NOT DISTINCT FROM v.p->'dim_crime_type'->>'crime_subcategory'
  AND ct.crime_type        IS NOT DISTINCT FROM v.p->'dim_crime_type'->>'crime_type'
JOIN dw.dim_event ev ON ev.event_type = COALESCE(v.p->'dim_event'->>'event_type', 'unknown');

-- BRIDGES ---------------------------------------------------------------------------------------
INSERT INTO dw.bridge_incident_person (incident_key, person_key, person_count, person_description, description)
SELECT fi.incident_key, dp.person_key, (vp.j->>'count')::int, vp.j->>'person_description', vp.j->>'description'
FROM v_persons vp
JOIN dw.dim_news n ON n.source_news_id = vp.id
JOIN dw.fact_incident fi ON fi.news_key = n.news_key
JOIN dw.dim_person dp
  ON  dp.person_role = COALESCE(vp.j->>'person_role', 'unknown')
  AND dp.gender                IS NOT DISTINCT FROM vp.j->>'gender'
  AND dp.residence_governorate IS NOT DISTINCT FROM vp.j->>'residence_governorate'
  AND dp.residence_region      IS NOT DISTINCT FROM vp.j->>'residence_region';

INSERT INTO dw.bridge_incident_item (incident_key, item_key, quantity, unit, quantity_note, status, description)
SELECT fi.incident_key, di.item_key, (vi.j->>'quantity')::numeric, vi.j->>'unit',
       vi.j->>'quantity_note', vi.j->>'status', vi.j->>'description'
FROM v_items vi
JOIN dw.dim_news n ON n.source_news_id = vi.id
JOIN dw.fact_incident fi ON fi.news_key = n.news_key
JOIN dw.dim_item di
  ON  di.item_category = COALESCE(vi.j->>'item_category', 'other')
  AND di.item_type     = COALESCE(vi.j->>'item_type', '');

INSERT INTO dw.bridge_incident_secondary_crime (incident_key, crime_type_key)
SELECT fi.incident_key, ct.crime_type_key
FROM v_secondary vs
JOIN dw.dim_news n ON n.source_news_id = vs.id
JOIN dw.fact_incident fi ON fi.news_key = n.news_key
JOIN dw.dim_crime_type ct
  ON  ct.crime_category    = COALESCE(vs.j->>'crime_category', 'unknown')
  AND ct.crime_subcategory IS NULL
  AND ct.crime_type        IS NOT DISTINCT FROM vs.j->>'crime_type';
