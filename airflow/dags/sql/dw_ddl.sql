CREATE SCHEMA IF NOT EXISTS dw;

-- ---------------------------------------------------------------------
-- DIMENSIONS
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS dw.dim_date (
    date_key     integer  PRIMARY KEY,               -- 20260927
    full_date    date     NOT NULL UNIQUE,
    day          smallint NOT NULL,
    month        smallint NOT NULL,
    month_name   text     NOT NULL,
    quarter      smallint NOT NULL,
    year         smallint NOT NULL,
    day_of_week  smallint NOT NULL,                  -- as produced by the script
    week_of_year smallint NOT NULL
);

CREATE TABLE IF NOT EXISTS dw.dim_news (
    news_key          integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    source_news_id    uuid        NOT NULL UNIQUE,
    title             text        NOT NULL,
    publication_date  timestamptz,
    source_url        text,
    image_url         text,
    section_id        integer,
    paragraphs_count  integer,
    raw_text_reference text,
    ingested_at       timestamp
);

CREATE TABLE IF NOT EXISTS dw.dim_location (
    location_key  integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    governorate   text,
    city          text,
    police_station text,
    region        text,
    country       text NOT NULL DEFAULT 'مصر',
    UNIQUE NULLS NOT DISTINCT (governorate, city, police_station)
);

CREATE TABLE IF NOT EXISTS dw.dim_crime_type (
    crime_type_key    integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    crime_category    text NOT NULL,
    crime_subcategory text,
    crime_type        text,
    UNIQUE NULLS NOT DISTINCT (crime_category, crime_subcategory, crime_type)
);

CREATE TABLE IF NOT EXISTS dw.dim_event (
    event_key  integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    event_type text NOT NULL UNIQUE
);

CREATE TABLE IF NOT EXISTS dw.dim_person (
    person_key           integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    person_role          text NOT NULL,              -- suspect / victim / official ...
    gender               text,                       -- male / female / unknown
    residence_governorate text,
    residence_region     text,
    UNIQUE NULLS NOT DISTINCT (person_role, gender, residence_governorate, residence_region)
);

CREATE TABLE IF NOT EXISTS dw.dim_item (
    item_key      integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    item_category text NOT NULL,
    item_type     text NOT NULL,
    UNIQUE (item_category, item_type)
);

-- ---------------------------------------------------------------------
-- FACT: one row per article/incident
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS dw.fact_incident (
    incident_key        integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    news_key            integer NOT NULL UNIQUE REFERENCES dw.dim_news(news_key),
    date_key            integer NOT NULL REFERENCES dw.dim_date(date_key),   -- publication date (Cairo)
    location_key        integer REFERENCES dw.dim_location(location_key),
    crime_type_key      integer REFERENCES dw.dim_crime_type(crime_type_key),
    event_key           integer REFERENCES dw.dim_event(event_key),

    incident_date       date,                       -- when it happened, if the text says so
    incident_date_text  text,
    incident_count      smallint NOT NULL DEFAULT 0,
    suspect_count       integer,
    victim_count        integer,
    injury_count        integer,
    death_count         integer,
    arrested_count      integer,
    seized_item_count   integer NOT NULL DEFAULT 0,
    financial_value     numeric(18,2),
    financial_value_basis text,
    is_criminal_incident boolean NOT NULL,

    legal_action        text,
    investigation_status text,
    description         text,
    location_text       text,
    event_description   text,
    crime_description   text,

    needs_review        text[] NOT NULL DEFAULT '{}',
    model               text,
    prompt_version      text,
    extracted_at        timestamp
);

-- ---------------------------------------------------------------------
-- BRIDGES
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS dw.bridge_incident_person (
    bridge_id          integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    incident_key       integer NOT NULL REFERENCES dw.fact_incident(incident_key) ON DELETE CASCADE,
    person_key         integer NOT NULL REFERENCES dw.dim_person(person_key),
    person_count       integer,
    person_description text,
    description        text                          -- extra free text about the person(s), mostly NULL
);

CREATE TABLE IF NOT EXISTS dw.bridge_incident_item (
    bridge_id     integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    incident_key  integer NOT NULL REFERENCES dw.fact_incident(incident_key) ON DELETE CASCADE,
    item_key      integer NOT NULL REFERENCES dw.dim_item(item_key),
    quantity      numeric(18,3),
    unit          text,
    quantity_note text,                             -- more_than / about / NULL
    status        text,                             -- seized / ...
    description   text
);

CREATE TABLE IF NOT EXISTS dw.bridge_incident_secondary_crime (
    bridge_id      integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    incident_key   integer NOT NULL REFERENCES dw.fact_incident(incident_key) ON DELETE CASCADE,
    crime_type_key integer NOT NULL REFERENCES dw.dim_crime_type(crime_type_key)
);

-- ---------------------------------------------------------------------
-- INDEXES on the foreign keys Power BI will join / filter on
-- ---------------------------------------------------------------------
CREATE INDEX IF NOT EXISTS ix_fact_date     ON dw.fact_incident(date_key);
CREATE INDEX IF NOT EXISTS ix_fact_location ON dw.fact_incident(location_key);
CREATE INDEX IF NOT EXISTS ix_fact_crime    ON dw.fact_incident(crime_type_key);
CREATE INDEX IF NOT EXISTS ix_fact_event    ON dw.fact_incident(event_key);
CREATE INDEX IF NOT EXISTS ix_bip_incident  ON dw.bridge_incident_person(incident_key);
CREATE INDEX IF NOT EXISTS ix_bii_incident  ON dw.bridge_incident_item(incident_key);
CREATE INDEX IF NOT EXISTS ix_bisc_incident ON dw.bridge_incident_secondary_crime(incident_key);
