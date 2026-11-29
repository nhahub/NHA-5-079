-- =====================================================================
-- SILVER layer (v2): cleaned copy of the star schema, used for ANALYSIS / Power BI
--
--   staging.extracted_news   = bronze (raw JSON, never touched)
--   dw.*                     = raw star schema (kept as is)
--   ref.*                    = small lookup tables (governorates, places -> governorate)  [kept between runs]
--   silver.*                 = cleaned star schema   <-- Power BI reads from here
--
-- Run the WHOLE file in pgAdmin (Query Tool, F5) as the admin user on moi_crimes.
-- Safe to re-run: silver is dropped and rebuilt from dw every time.
--
-- Location cleaning (the big one):
--   * the city column is removed
--   * police station names are unified ("دائرة"/"شرطة" removed, أ/إ/آ -> ا, ى -> ي, ثاني -> ثان)
--   * when the governorate is NULL it is found from the place name (ref.place_governorate),
--     e.g. "مركز ادفو" -> أسوان. If nothing matches: 'unknown'
--   * NULL station / region -> 'unknown'
--   * to fix or add a place later:  INSERT INTO ref.place_governorate (place, governorate) VALUES ('اسم المكان','المحافظة');
--     then re-run this file.
-- =====================================================================

CREATE SCHEMA IF NOT EXISTS ref;

-- ---------- helper functions ------------------------------------------
CREATE OR REPLACE FUNCTION ref.norm_ar(t text) RETURNS text
LANGUAGE sql IMMUTABLE AS $$
  SELECT nullif(btrim(regexp_replace(translate(coalesce(t, ''), 'أإآىـ', 'اااي'), '\s+', ' ', 'g')), '')
$$;

CREATE OR REPLACE FUNCTION ref.norm_station(t text) RETURNS text
LANGUAGE sql IMMUTABLE AS $$
  SELECT nullif(btrim(regexp_replace(
           regexp_replace(
             regexp_replace(' ' || coalesce(ref.norm_ar(t), '') || ' ',
                            '\s+(شرطة|دائرة|دايرة)(?=\s)', ' ', 'g'),
             '\s+ثاني(?=\s)', ' ثان', 'g'),
           '\s+', ' ', 'g')), '')
$$;

-- ---------- reference tables ------------------------------------------
CREATE TABLE IF NOT EXISTS ref.governorate (name text PRIMARY KEY);
INSERT INTO ref.governorate (name) VALUES
 ('القاهرة'),('الجيزة'),('الإسكندرية'),('القليوبية'),('الشرقية'),('الدقهلية'),('الغربية'),('المنوفية'),
 ('البحيرة'),('كفر الشيخ'),('دمياط'),('بورسعيد'),('الإسماعيلية'),('السويس'),('شمال سيناء'),('جنوب سيناء'),
 ('الفيوم'),('بني سويف'),('المنيا'),('أسيوط'),('سوهاج'),('قنا'),('الأقصر'),('أسوان'),('البحر الأحمر'),
 ('الوادي الجديد'),('مطروح')
ON CONFLICT DO NOTHING;

-- place name (already normalized by ref.norm_ar) -> governorate.
-- kind = 'قسم' or 'مركز' when the same name exists in two governorates (the station must START with that word)
CREATE TABLE IF NOT EXISTS ref.place_governorate (
    place text NOT NULL, kind text, governorate text NOT NULL REFERENCES ref.governorate(name)
);
CREATE UNIQUE INDEX IF NOT EXISTS ux_place_gov ON ref.place_governorate (place, kind) NULLS NOT DISTINCT;

INSERT INTO ref.place_governorate (place, kind, governorate)
SELECT ref.norm_ar(place), kind, gov FROM (VALUES
 -- governorate names themselves (also matches "بالقاهرة", "بالاسكندرية" ...)
 ('القاهرة',NULL,'القاهرة'),('الجيزة',NULL,'الجيزة'),('الإسكندرية',NULL,'الإسكندرية'),('القليوبية',NULL,'القليوبية'),
 ('الشرقية',NULL,'الشرقية'),('الدقهلية',NULL,'الدقهلية'),('الغربية',NULL,'الغربية'),('المنوفية',NULL,'المنوفية'),
 ('البحيرة',NULL,'البحيرة'),('كفر الشيخ',NULL,'كفر الشيخ'),('دمياط',NULL,'دمياط'),('بورسعيد',NULL,'بورسعيد'),
 ('الإسماعيلية',NULL,'الإسماعيلية'),('السويس',NULL,'السويس'),('شمال سيناء',NULL,'شمال سيناء'),('جنوب سيناء',NULL,'جنوب سيناء'),
 ('الفيوم',NULL,'الفيوم'),('بني سويف',NULL,'بني سويف'),('المنيا',NULL,'المنيا'),('أسيوط',NULL,'أسيوط'),
 ('سوهاج',NULL,'سوهاج'),('قنا',NULL,'قنا'),('الأقصر',NULL,'الأقصر'),('أسوان',NULL,'أسوان'),
 ('البحر الأحمر',NULL,'البحر الأحمر'),('الوادي الجديد',NULL,'الوادي الجديد'),('مطروح',NULL,'مطروح'),
 -- القاهرة
 ('مدينة نصر',NULL,'القاهرة'),('مصر الجديدة',NULL,'القاهرة'),('التجمع',NULL,'القاهرة'),('القاهرة الجديدة',NULL,'القاهرة'),
 ('الشروق',NULL,'القاهرة'),('بدر','قسم','القاهرة'),('المعادي',NULL,'القاهرة'),('حلوان',NULL,'القاهرة'),
 ('15 مايو',NULL,'القاهرة'),('المرج',NULL,'القاهرة'),('عين شمس',NULL,'القاهرة'),('الزيتون',NULL,'القاهرة'),
 ('شبرا',NULL,'القاهرة'),('روض الفرج',NULL,'القاهرة'),('الساحل',NULL,'القاهرة'),('الوايلي',NULL,'القاهرة'),
 ('الأزبكية',NULL,'القاهرة'),('عابدين',NULL,'القاهرة'),('السيدة زينب',NULL,'القاهرة'),('الدرب الأحمر',NULL,'القاهرة'),
 ('الجمالية','قسم','القاهرة'),('باب الشعرية',NULL,'القاهرة'),('بولاق',NULL,'القاهرة'),('الموسكي',NULL,'القاهرة'),
 ('الخليفة',NULL,'القاهرة'),('المقطم',NULL,'القاهرة'),('منشأة ناصر',NULL,'القاهرة'),('الزاوية الحمراء',NULL,'القاهرة'),
 ('حدائق القبة',NULL,'القاهرة'),('المطرية','قسم','القاهرة'),('النزهة',NULL,'القاهرة'),('السلام',NULL,'القاهرة'),
 ('الأميرية',NULL,'القاهرة'),('دار السلام','قسم','القاهرة'),('البساتين',NULL,'القاهرة'),('طرة',NULL,'القاهرة'),
 ('مصر القديمة',NULL,'القاهرة'),('قصر النيل',NULL,'القاهرة'),('الظاهر',NULL,'القاهرة'),('الضاهر',NULL,'القاهرة'),
 ('التبين',NULL,'القاهرة'),('الشرابية',NULL,'القاهرة'),('القطامية',NULL,'القاهرة'),('العاصمة الإدارية',NULL,'القاهرة'),
 ('أكاديمية الشرطة',NULL,'القاهرة'),
 -- الجيزة
 ('الهرم',NULL,'الجيزة'),('العجوزة',NULL,'الجيزة'),('الدقي',NULL,'الجيزة'),('إمبابة',NULL,'الجيزة'),
 ('بولاق الدكرور',NULL,'الجيزة'),('الوراق',NULL,'الجيزة'),('أوسيم',NULL,'الجيزة'),('كرداسة',NULL,'الجيزة'),
 ('أكتوبر',NULL,'الجيزة'),('الشيخ زايد',NULL,'الجيزة'),('الحوامدية',NULL,'الجيزة'),('البدرشين',NULL,'الجيزة'),
 ('العياط',NULL,'الجيزة'),('الصف','مركز','الجيزة'),('أطفيح',NULL,'الجيزة'),('أبو النمرس',NULL,'الجيزة'),
 ('أبوالنمرس',NULL,'الجيزة'),('منشأة القناطر',NULL,'الجيزة'),('الواحات البحرية',NULL,'الجيزة'),('الطالبية',NULL,'الجيزة'),
 ('العمرانية',NULL,'الجيزة'),('الأهرام',NULL,'الجيزة'),
 -- الإسكندرية
 ('المنتزه',NULL,'الإسكندرية'),('الرمل',NULL,'الإسكندرية'),('سيدي جابر',NULL,'الإسكندرية'),('محرم بك',NULL,'الإسكندرية'),
 ('اللبان',NULL,'الإسكندرية'),('الجمرك',NULL,'الإسكندرية'),('العطارين',NULL,'الإسكندرية'),('المنشية',NULL,'الإسكندرية'),
 ('كرموز',NULL,'الإسكندرية'),('باب شرق',NULL,'الإسكندرية'),('الدخيلة',NULL,'الإسكندرية'),('العجمي',NULL,'الإسكندرية'),
 ('العامرية',NULL,'الإسكندرية'),('برج العرب',NULL,'الإسكندرية'),('مينا البصل',NULL,'الإسكندرية'),('أبو قير',NULL,'الإسكندرية'),
 ('المندرة',NULL,'الإسكندرية'),('الورديان',NULL,'الإسكندرية'),('الأزاريطة',NULL,'الإسكندرية'),('سموحة',NULL,'الإسكندرية'),
 -- القليوبية
 ('بنها',NULL,'القليوبية'),('شبرا الخيمة',NULL,'القليوبية'),('القناطر الخيرية',NULL,'القليوبية'),('الخانكة',NULL,'القليوبية'),
 ('كفر شكر',NULL,'القليوبية'),('قليوب',NULL,'القليوبية'),('طوخ',NULL,'القليوبية'),('شبين القناطر',NULL,'القليوبية'),
 ('العبور',NULL,'القليوبية'),('الخصوص',NULL,'القليوبية'),
 -- الدقهلية
 ('المنصورة',NULL,'الدقهلية'),('طلخا',NULL,'الدقهلية'),('ميت غمر',NULL,'الدقهلية'),('دكرنس',NULL,'الدقهلية'),
 ('أجا',NULL,'الدقهلية'),('منية النصر',NULL,'الدقهلية'),('السنبلاوين',NULL,'الدقهلية'),('الجمالية','مركز','الدقهلية'),
 ('شربين',NULL,'الدقهلية'),('المطرية','مركز','الدقهلية'),('بلقاس',NULL,'الدقهلية'),('ميت سلسيل',NULL,'الدقهلية'),
 ('جمصة',NULL,'الدقهلية'),('المنزلة',NULL,'الدقهلية'),('تمي الأمديد',NULL,'الدقهلية'),('نبروه',NULL,'الدقهلية'),
 ('بني عبيد',NULL,'الدقهلية'),
 -- الشرقية
 ('الزقازيق',NULL,'الشرقية'),('العاشر من رمضان',NULL,'الشرقية'),('العاشر',NULL,'الشرقية'),('منيا القمح',NULL,'الشرقية'),
 ('بلبيس',NULL,'الشرقية'),('مشتول السوق',NULL,'الشرقية'),('القنايات',NULL,'الشرقية'),('أبو حماد',NULL,'الشرقية'),
 ('أبوحماد',NULL,'الشرقية'),('القرين',NULL,'الشرقية'),('ههيا',NULL,'الشرقية'),('أبو كبير',NULL,'الشرقية'),
 ('أبوكبير',NULL,'الشرقية'),('فاقوس',NULL,'الشرقية'),('الصالحية الجديدة',NULL,'الشرقية'),('الصالحية',NULL,'الشرقية'),
 ('ديرب نجم',NULL,'الشرقية'),('كفر صقر',NULL,'الشرقية'),('أولاد صقر',NULL,'الشرقية'),('الحسينية',NULL,'الشرقية'),
 ('صان الحجر',NULL,'الشرقية'),('الإبراهيمية',NULL,'الشرقية'),
 -- الغربية
 ('طنطا',NULL,'الغربية'),('المحلة الكبرى',NULL,'الغربية'),('المحلة',NULL,'الغربية'),('كفر الزيات',NULL,'الغربية'),
 ('زفتى',NULL,'الغربية'),('السنطة',NULL,'الغربية'),('قطور',NULL,'الغربية'),('بسيون',NULL,'الغربية'),('سمنود',NULL,'الغربية'),
 -- المنوفية
 ('شبين الكوم',NULL,'المنوفية'),('منوف',NULL,'المنوفية'),('سرس الليان',NULL,'المنوفية'),('أشمون',NULL,'المنوفية'),
 ('الباجور',NULL,'المنوفية'),('قويسنا',NULL,'المنوفية'),('بركة السبع',NULL,'المنوفية'),('تلا','مركز','المنوفية'),
 ('الشهداء','مركز','المنوفية'),('مدينة السادات',NULL,'المنوفية'),('السادات',NULL,'المنوفية'),
 -- البحيرة
 ('دمنهور',NULL,'البحيرة'),('كفر الدوار',NULL,'البحيرة'),('رشيد',NULL,'البحيرة'),('إدكو',NULL,'البحيرة'),
 ('أبو المطامير',NULL,'البحيرة'),('أبوالمطامير',NULL,'البحيرة'),('أبو حمص',NULL,'البحيرة'),('أبوحمص',NULL,'البحيرة'),
 ('الدلنجات',NULL,'البحيرة'),('المحمودية',NULL,'البحيرة'),('الرحمانية',NULL,'البحيرة'),('إيتاي البارود',NULL,'البحيرة'),
 ('حوش عيسى',NULL,'البحيرة'),('شبراخيت',NULL,'البحيرة'),('كوم حمادة',NULL,'البحيرة'),('بدر','مركز','البحيرة'),
 ('وادي النطرون',NULL,'البحيرة'),('وادى النطرون',NULL,'البحيرة'),('النوبارية',NULL,'البحيرة'),
 -- كفر الشيخ
 ('دسوق',NULL,'كفر الشيخ'),('فوه',NULL,'كفر الشيخ'),('مطوبس',NULL,'كفر الشيخ'),('بيلا',NULL,'كفر الشيخ'),
 ('الحامول',NULL,'كفر الشيخ'),('بلطيم',NULL,'كفر الشيخ'),('سيدي سالم',NULL,'كفر الشيخ'),('قلين',NULL,'كفر الشيخ'),
 ('الرياض','مركز','كفر الشيخ'),('برج البرلس',NULL,'كفر الشيخ'),
 -- دمياط
 ('فارسكور',NULL,'دمياط'),('كفر سعد',NULL,'دمياط'),('الزرقا',NULL,'دمياط'),('كفر البطيخ',NULL,'دمياط'),
 ('رأس البر',NULL,'دمياط'),('دمياط الجديدة',NULL,'دمياط'),('عزبة البرج',NULL,'دمياط'),
 -- بورسعيد
 ('المناخ',NULL,'بورسعيد'),('الضواحي',NULL,'بورسعيد'),('الشرق','قسم','بورسعيد'),('العرب','قسم','بورسعيد'),
 ('الزهور',NULL,'بورسعيد'),('بورفؤاد',NULL,'بورسعيد'),('بور فؤاد',NULL,'بورسعيد'),
 -- الإسماعيلية
 ('التل الكبير',NULL,'الإسماعيلية'),('القنطرة شرق',NULL,'الإسماعيلية'),('القنطرة غرب',NULL,'الإسماعيلية'),
 ('فايد',NULL,'الإسماعيلية'),('القصاصين',NULL,'الإسماعيلية'),('أبو صوير',NULL,'الإسماعيلية'),
 -- السويس
 ('الأربعين',NULL,'السويس'),('الجناين',NULL,'السويس'),('الجنابين',NULL,'السويس'),('الجنابيات',NULL,'السويس'),
 ('عتاقة',NULL,'السويس'),
 -- سيناء
 ('العريش',NULL,'شمال سيناء'),('الشيخ زويد',NULL,'شمال سيناء'),('رفح',NULL,'شمال سيناء'),('بئر العبد',NULL,'شمال سيناء'),
 ('الحسنة',NULL,'شمال سيناء'),('نخل',NULL,'شمال سيناء'),
 ('شرم الشيخ',NULL,'جنوب سيناء'),('دهب',NULL,'جنوب سيناء'),('طور سيناء',NULL,'جنوب سيناء'),('نويبع',NULL,'جنوب سيناء'),
 ('سانت كاترين',NULL,'جنوب سيناء'),('رأس سدر',NULL,'جنوب سيناء'),('أبو رديس',NULL,'جنوب سيناء'),('أبو زنيمة',NULL,'جنوب سيناء'),
 -- الفيوم / بني سويف / المنيا
 ('إطسا',NULL,'الفيوم'),('سنورس',NULL,'الفيوم'),('طامية',NULL,'الفيوم'),('إبشواي',NULL,'الفيوم'),('يوسف الصديق',NULL,'الفيوم'),
 ('الواسطى',NULL,'بني سويف'),('ناصر','مركز','بني سويف'),('إهناسيا',NULL,'بني سويف'),('ببا',NULL,'بني سويف'),
 ('سمسطا',NULL,'بني سويف'),('الفشن',NULL,'بني سويف'),
 ('ملوي',NULL,'المنيا'),('دير مواس',NULL,'المنيا'),('أبو قرقاص',NULL,'المنيا'),('أبوقرقاص',NULL,'المنيا'),
 ('مغاغة',NULL,'المنيا'),('بني مزار',NULL,'المنيا'),('سمالوط',NULL,'المنيا'),('مطاي',NULL,'المنيا'),('العدوة',NULL,'المنيا'),
 -- أسيوط / سوهاج / قنا
 ('ديروط',NULL,'أسيوط'),('منفلوط',NULL,'أسيوط'),('القوصية',NULL,'أسيوط'),('أبنوب',NULL,'أسيوط'),('أبو تيج',NULL,'أسيوط'),
 ('أبوتيج',NULL,'أسيوط'),('الغنايم',NULL,'أسيوط'),('ساحل سليم',NULL,'أسيوط'),('البداري',NULL,'أسيوط'),('صدفا',NULL,'أسيوط'),
 ('الفتح','مركز','أسيوط'),
 ('أخميم',NULL,'سوهاج'),('البلينا',NULL,'سوهاج'),('المراغة',NULL,'سوهاج'),('المنشاة','مركز','سوهاج'),
 ('دار السلام','مركز','سوهاج'),('جرجا',NULL,'سوهاج'),('جهينة',NULL,'سوهاج'),('ساقلتة',NULL,'سوهاج'),('طما',NULL,'سوهاج'),
 ('طهطا',NULL,'سوهاج'),('العسيرات',NULL,'سوهاج'),
 ('أبو تشت',NULL,'قنا'),('نجع حمادي',NULL,'قنا'),('دشنا',NULL,'قنا'),('الوقف','مركز','قنا'),('قفط',NULL,'قنا'),
 ('نقادة',NULL,'قنا'),('فرشوط',NULL,'قنا'),('قوص',NULL,'قنا'),
 -- الأقصر / أسوان
 ('إسنا',NULL,'الأقصر'),('أرمنت',NULL,'الأقصر'),('الزينية',NULL,'الأقصر'),('البياضية',NULL,'الأقصر'),('القرنة',NULL,'الأقصر'),
 ('الطود',NULL,'الأقصر'),
 ('كوم أمبو',NULL,'أسوان'),('دراو',NULL,'أسوان'),('إدفو',NULL,'أسوان'),('نصر النوبة',NULL,'أسوان'),('أبو سمبل',NULL,'أسوان'),
 ('البصيلية',NULL,'أسوان'),
 -- البحر الأحمر / الوادي الجديد / مطروح
 ('الغردقة',NULL,'البحر الأحمر'),('سفاجا',NULL,'البحر الأحمر'),('القصير',NULL,'البحر الأحمر'),('مرسى علم',NULL,'البحر الأحمر'),
 ('رأس غارب',NULL,'البحر الأحمر'),('الشلاتين',NULL,'البحر الأحمر'),('حلايب',NULL,'البحر الأحمر'),
 ('الخارجة',NULL,'الوادي الجديد'),('الداخلة',NULL,'الوادي الجديد'),('الفرافرة',NULL,'الوادي الجديد'),('باريس',NULL,'الوادي الجديد'),
 ('بلاط',NULL,'الوادي الجديد'),
 ('الحمام','مركز','مطروح'),('العلمين',NULL,'مطروح'),('الضبعة',NULL,'مطروح'),('سيدي براني',NULL,'مطروح'),
 ('السلوم',NULL,'مطروح'),('النجيلة',NULL,'مطروح'),('سيوة',NULL,'مطروح')
) v(place, kind, gov)
ON CONFLICT DO NOTHING;

-- =====================================================================
-- SILVER: rebuilt from scratch on every run
-- =====================================================================
DROP SCHEMA IF EXISTS silver CASCADE;
CREATE SCHEMA silver;

CREATE TABLE silver.dim_date (
    date_key integer PRIMARY KEY, full_date date NOT NULL UNIQUE, day smallint, month smallint,
    month_name text, quarter smallint, year smallint, day_of_week smallint, week_of_year smallint
);

CREATE TABLE silver.dim_news (
    news_key integer PRIMARY KEY, source_news_id uuid NOT NULL UNIQUE, title text,
    publication_date timestamptz, source_url text, image_url text, section_id integer,
    paragraphs_count integer, raw_text_reference text, ingested_at timestamp
);

CREATE TABLE silver.dim_location (
    location_key integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    governorate text NOT NULL,              -- 'unknown' when it could not be found
    police_station text NOT NULL,           -- 'unknown' when the article gave none
    region text NOT NULL,                   -- 'unknown' when governorate unknown
    country text NOT NULL DEFAULT 'مصر',
    is_multi_place boolean NOT NULL DEFAULT false,  -- station text lists several places ( - / ، )
    governorate_source text NOT NULL,       -- extracted / place_match / unknown
    UNIQUE (governorate, police_station)
);

CREATE TABLE silver.dim_crime_type (
    crime_type_key integer PRIMARY KEY, crime_category text NOT NULL, crime_category_ar text,
    crime_subcategory text, crime_type text
);

CREATE TABLE silver.dim_event (
    event_key integer PRIMARY KEY, event_type text NOT NULL UNIQUE, event_type_ar text
);

CREATE TABLE silver.dim_person (
    person_key integer PRIMARY KEY, person_role text NOT NULL, gender text,
    residence_governorate text, residence_region text
);

CREATE TABLE silver.dim_item (
    item_key integer PRIMARY KEY, item_category text NOT NULL, item_type text NOT NULL
);

CREATE TABLE silver.fact_incident (
    incident_key integer PRIMARY KEY,
    news_key integer NOT NULL UNIQUE REFERENCES silver.dim_news(news_key),
    date_key integer NOT NULL REFERENCES silver.dim_date(date_key),
    location_key integer NOT NULL REFERENCES silver.dim_location(location_key),
    crime_type_key integer REFERENCES silver.dim_crime_type(crime_type_key),
    event_key integer REFERENCES silver.dim_event(event_key),
    incident_date date,
    incident_date_text text,
    report_type text NOT NULL,              -- single_incident / aggregate_report / non_criminal
    is_aggregate_report boolean NOT NULL,   -- true = one article summarising many cases (campaign)
    is_criminal_incident boolean NOT NULL,
    incident_count smallint,                -- raw value from the extraction
    incident_count_clean smallint,          -- = incident_count, but 0 for aggregate reports
    campaign_case_count integer,            -- = incident_count for aggregate reports, else 0
    suspect_count integer, victim_count integer, injury_count integer, death_count integer,
    arrested_count integer, seized_item_count integer,
    financial_value numeric(18,2), financial_value_basis text,
    legal_action text, investigation_status text,
    description text, location_text text, event_description text, crime_description text,
    needs_review text[] NOT NULL DEFAULT '{}',
    model text, prompt_version text, extracted_at timestamp
);

CREATE TABLE silver.bridge_incident_person (
    bridge_id integer PRIMARY KEY,
    incident_key integer NOT NULL REFERENCES silver.fact_incident(incident_key) ON DELETE CASCADE,
    person_key integer NOT NULL REFERENCES silver.dim_person(person_key),
    person_count integer, person_description text, description text
);

CREATE TABLE silver.bridge_incident_item (
    bridge_id integer PRIMARY KEY,
    incident_key integer NOT NULL REFERENCES silver.fact_incident(incident_key) ON DELETE CASCADE,
    item_key integer NOT NULL REFERENCES silver.dim_item(item_key),
    quantity numeric(18,3), unit text, quantity_note text, status text, description text
);

CREATE TABLE silver.bridge_incident_secondary_crime (
    bridge_id integer PRIMARY KEY,
    incident_key integer NOT NULL REFERENCES silver.fact_incident(incident_key) ON DELETE CASCADE,
    crime_type_key integer NOT NULL REFERENCES silver.dim_crime_type(crime_type_key)
);

CREATE INDEX ix_s_fact_date     ON silver.fact_incident(date_key);
CREATE INDEX ix_s_fact_location ON silver.fact_incident(location_key);
CREATE INDEX ix_s_fact_crime    ON silver.fact_incident(crime_type_key);
CREATE INDEX ix_s_fact_event    ON silver.fact_incident(event_key);
CREATE INDEX ix_s_bip_incident  ON silver.bridge_incident_person(incident_key);
CREATE INDEX ix_s_bii_incident  ON silver.bridge_incident_item(incident_key);

-- ---------- load (one transaction) -----------------------------------------
BEGIN;

INSERT INTO silver.dim_date   SELECT * FROM dw.dim_date;
INSERT INTO silver.dim_news   SELECT * FROM dw.dim_news;
INSERT INTO silver.dim_person SELECT * FROM dw.dim_person;
INSERT INTO silver.dim_item   SELECT * FROM dw.dim_item;

INSERT INTO silver.dim_event (event_key, event_type, event_type_ar)
SELECT event_key, event_type,
       CASE event_type
            WHEN 'enforcement_campaign'      THEN 'حملة أمنية'
            WHEN 'arrest_operation'          THEN 'عملية ضبط'
            WHEN 'viral_claim_investigation' THEN 'كشف ملابسات منشور متداول'
            WHEN 'armed_clash'               THEN 'تبادل إطلاق نار'
            WHEN 'rumor_denial'              THEN 'تكذيب شائعة'
            WHEN 'administrative'            THEN 'نشاط إداري'
            WHEN 'other'                     THEN 'أخرى'
            ELSE event_type END
FROM dw.dim_event;

INSERT INTO silver.dim_crime_type (crime_type_key, crime_category, crime_category_ar, crime_subcategory, crime_type)
SELECT crime_type_key, crime_category,
       CASE crime_category
            WHEN 'drugs'                THEN 'مخدرات'
            WHEN 'weapons_firearms'     THEN 'أسلحة وذخائر'
            WHEN 'theft_robbery'        THEN 'سرقة وسطو'
            WHEN 'violence_assault'     THEN 'عنف واعتداء'
            WHEN 'kidnapping_extortion' THEN 'خطف وابتزاز'
            WHEN 'non_criminal'         THEN 'غير جنائي'
            ELSE crime_category END,
       crime_subcategory, crime_type
FROM dw.dim_crime_type;

-- ---------- location ----------------------------------------------------------
-- governorate -> region, taken from the data itself (most common region per governorate)
CREATE TEMP TABLE _gov_region ON COMMIT DROP AS
SELECT governorate, region FROM (
    SELECT g.name AS governorate, l.region,
           row_number() OVER (PARTITION BY g.name ORDER BY count(*) DESC) AS rn
    FROM dw.dim_location l
    JOIN ref.governorate g ON ref.norm_ar(g.name) = ref.norm_ar(l.governorate)
    WHERE l.region IS NOT NULL
    GROUP BY g.name, l.region) x
WHERE rn = 1;

CREATE TEMP TABLE _loc_res ON COMMIT DROP AS
SELECT m.old_key, m.station, m.region_raw, m.country, m.is_multi,
       coalesce(m.g_canon, m.g_place, nullif(btrim(m.gov_raw), ''), 'unknown') AS governorate,
       CASE WHEN m.g_canon IS NOT NULL OR nullif(btrim(m.gov_raw), '') IS NOT NULL THEN 'extracted'
            WHEN m.g_place IS NOT NULL THEN 'place_match'
            ELSE 'unknown' END AS gov_source
FROM (
    SELECT l.location_key AS old_key, l.governorate AS gov_raw, l.region AS region_raw, l.country,
           ref.norm_station(l.police_station) AS station,
           coalesce(ref.norm_station(l.police_station), '') ~ '( - |/|،)' AS is_multi,
           (SELECT g.name FROM ref.governorate g WHERE ref.norm_ar(g.name) = ref.norm_ar(l.governorate)) AS g_canon,
           pm.governorate AS g_place
    FROM dw.dim_location l
    LEFT JOIN LATERAL (
        -- text to search = city + station (the city column is used only here, then dropped)
        SELECT p.governorate
        FROM ref.place_governorate p,
             LATERAL (SELECT ' ' || coalesce(ref.norm_ar(l.city), '') || ' ' ||
                             coalesce(ref.norm_station(l.police_station), '') || ' ' AS txt) t
        WHERE (p.kind IS NULL OR coalesce(ref.norm_station(l.police_station), '') LIKE p.kind || ' %')
          AND (t.txt LIKE '% ' || p.place || ' %' OR t.txt LIKE '% ب' || p.place || ' %')
        ORDER BY LEAST(NULLIF(strpos(t.txt, ' ' || p.place || ' '), 0),
                       NULLIF(strpos(t.txt, ' ب' || p.place || ' '), 0)),
                 length(p.place) DESC
        LIMIT 1
    ) pm ON true
) m;

INSERT INTO silver.dim_location (governorate, police_station, region, country, is_multi_place, governorate_source)
SELECT r.governorate,
       coalesce(r.station, 'unknown'),
       coalesce(max(gr.region), max(r.region_raw), 'unknown'),
       coalesce(max(r.country), 'مصر'),
       bool_or(r.is_multi),
       min(r.gov_source)
FROM _loc_res r
LEFT JOIN _gov_region gr ON gr.governorate = r.governorate
GROUP BY r.governorate, coalesce(r.station, 'unknown');

-- ---------- fact -------------------------------------------------------------------
CREATE TEMP TABLE _params ON COMMIT DROP AS SELECT 10 AS aggregate_threshold;  -- change here if needed

INSERT INTO silver.fact_incident (
    incident_key, news_key, date_key, location_key, crime_type_key, event_key,
    incident_date, incident_date_text, report_type, is_aggregate_report, is_criminal_incident,
    incident_count, incident_count_clean, campaign_case_count,
    suspect_count, victim_count, injury_count, death_count, arrested_count, seized_item_count,
    financial_value, financial_value_basis, legal_action, investigation_status,
    description, location_text, event_description, crime_description,
    needs_review, model, prompt_version, extracted_at)
SELECT
    f.incident_key, f.news_key, f.date_key, sl.location_key, f.crime_type_key, f.event_key,
    CASE WHEN f.incident_date BETWEEN d.full_date - 366 AND d.full_date THEN f.incident_date END,
    f.incident_date_text,
    CASE WHEN NOT f.is_criminal_incident THEN 'non_criminal'
         WHEN a.is_agg THEN 'aggregate_report'
         ELSE 'single_incident' END,
    a.is_agg, f.is_criminal_incident,
    f.incident_count,
    CASE WHEN a.is_agg THEN 0 ELSE f.incident_count END,
    CASE WHEN a.is_agg THEN f.incident_count ELSE 0 END,
    f.suspect_count, f.victim_count, f.injury_count, f.death_count, f.arrested_count, f.seized_item_count,
    f.financial_value, f.financial_value_basis, f.legal_action, f.investigation_status,
    f.description, f.location_text, f.event_description, f.crime_description,
    CASE WHEN f.incident_date IS NOT NULL
          AND NOT (f.incident_date BETWEEN d.full_date - 366 AND d.full_date)
         THEN array_append(f.needs_review, 'incident_date_out_of_range') ELSE f.needs_review END,
    f.model, f.prompt_version, f.extracted_at
FROM dw.fact_incident f
JOIN dw.dim_date  d ON d.date_key = f.date_key
JOIN dw.dim_event e ON e.event_key = f.event_key
JOIN _loc_res     r ON r.old_key = f.location_key
JOIN silver.dim_location sl
  ON  sl.governorate    = r.governorate
  AND sl.police_station = coalesce(r.station, 'unknown')
CROSS JOIN _params p
CROSS JOIN LATERAL (
    SELECT (e.event_type = 'enforcement_campaign'
            AND coalesce(f.incident_count, 0) >= p.aggregate_threshold) AS is_agg) a;

INSERT INTO silver.bridge_incident_person          SELECT * FROM dw.bridge_incident_person;
INSERT INTO silver.bridge_incident_item            SELECT * FROM dw.bridge_incident_item;
INSERT INTO silver.bridge_incident_secondary_crime SELECT * FROM dw.bridge_incident_secondary_crime;

COMMIT;

-- ---------- view for "normal incident" analysis (criminal, without giant campaign reports) -----
CREATE OR REPLACE VIEW silver.v_fact_analysis AS
SELECT * FROM silver.fact_incident
WHERE is_criminal_incident AND NOT is_aggregate_report;

-- ---------- permissions for the team ----------------------------------------------------------
GRANT USAGE ON SCHEMA silver, ref TO team;
GRANT SELECT ON ALL TABLES IN SCHEMA silver TO team;
GRANT SELECT ON ALL TABLES IN SCHEMA ref TO team;

-- ---------- checks (run these after the script) ------------------------------------------------
-- 1) fact rows must be equal:
--    SELECT (SELECT count(*) FROM dw.fact_incident) AS dw_fact, (SELECT count(*) FROM silver.fact_incident) AS silver_fact;
-- 2) how were governorates found?
--    SELECT governorate_source, count(*) AS places FROM silver.dim_location GROUP BY 1;
-- 3) the stations that are still unknown (send me this list):
--    SELECT string_agg(police_station, E'\n' ORDER BY police_station) FROM silver.dim_location WHERE governorate = 'unknown';
