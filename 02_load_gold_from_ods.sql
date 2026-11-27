-- =====================================================================
-- ODS -> Gold load (run after the silver files are copied into ods.*)
-- Dimensions first, then facts with surrogate-key lookups.
-- In the final project this logic is implemented as Talend jobs.
-- =====================================================================

-- dim_time
INSERT INTO gold.dim_time (year, release_label)
SELECT DISTINCT year, 'OPEN_MEDIC_' || year FROM ods.open_medic
ON CONFLICT (year) DO NOTHING;

-- dim_region (Open Medic merges Corsica into PACA and all overseas regions into code 5)
INSERT INTO gold.dim_region (region_code, region_name, area) VALUES
 (11,'Île-de-France','Metropolitan'), (24,'Centre-Val de Loire','Metropolitan'),
 (27,'Bourgogne-Franche-Comté','Metropolitan'), (28,'Normandie','Metropolitan'),
 (32,'Hauts-de-France','Metropolitan'), (44,'Grand Est','Metropolitan'),
 (52,'Pays de la Loire','Metropolitan'), (53,'Bretagne','Metropolitan'),
 (75,'Nouvelle-Aquitaine','Metropolitan'), (76,'Occitanie','Metropolitan'),
 (84,'Auvergne-Rhône-Alpes','Metropolitan'),
 (93,'Provence-Alpes-Côte d''Azur et Corse','Metropolitan'),
 (5,'Overseas regions (DROM)','Overseas'), (99,'Unknown region','Unknown')
ON CONFLICT (region_code) DO NOTHING;

INSERT INTO gold.dim_age_group (age_code, age_label, age_min, age_max) VALUES
 (0,'0-19 years',0,19), (20,'20-59 years',20,59), (60,'60 years and over',60,NULL), (99,'Unknown age',NULL,NULL)
ON CONFLICT (age_code) DO NOTHING;

INSERT INTO gold.dim_sex (sex_code, sex_label) VALUES (1,'Male'), (2,'Female'), (9,'Unknown')
ON CONFLICT (sex_code) DO NOTHING;

-- dim_prescriber: main codes labelled; the full PSP_SPE nomenclature comes from the ameli variable description
INSERT INTO gold.dim_prescriber (prescriber_code, prescriber_label, sector)
SELECT DISTINCT o.prescriber_code,
       CASE o.prescriber_code
            WHEN 1  THEN 'General practice'
            WHEN 90 THEN 'Salaried prescribers (mainly public hospitals)'
            WHEN 99 THEN 'Unknown'
            ELSE 'Specialty code ' || o.prescriber_code END,
       CASE WHEN o.prescriber_code = 90 THEN 'Salaried (hospital)'
            WHEN o.prescriber_code IN (98, 99) THEN 'Unknown'
            ELSE 'Private practice' END
FROM ods.open_medic o
ON CONFLICT (prescriber_code) DO NOTHING;

-- dim_drug, SCD type 2: a new version each time the attributes of a CIP13 change between releases
WITH versions AS (
  SELECT DISTINCT ON (cip13, drug_label, atc5, generic_status, generic_group)
         cip13, drug_label, atc1, atc1_label, atc2, atc2_label, atc3, atc3_label,
         atc4, atc4_label, atc5, atc5_label, generic_status, generic_group,
         year AS valid_from_year
  FROM ods.drug_reference
  ORDER BY cip13, drug_label, atc5, generic_status, generic_group, year
)
INSERT INTO gold.dim_drug (cip13, drug_label, atc1, atc1_label, atc2, atc2_label, atc3, atc3_label,
                           atc4, atc4_label, atc5, atc5_label, generic_status, generic_status_label,
                           generic_group, valid_from_year)
SELECT cip13, drug_label, atc1, atc1_label, atc2, atc2_label, atc3, atc3_label,
       atc4, atc4_label, atc5, atc5_label, generic_status,
       CASE generic_status WHEN 0 THEN 'Not in generic repertoire'
                           WHEN 1 THEN 'Generic'
                           WHEN 4 THEN 'Reference drug (brand)'
                           ELSE 'Unknown' END,
       generic_group, valid_from_year
FROM versions
ON CONFLICT (cip13, valid_from_year) DO NOTHING;

-- close previous versions (valid_to = start of the next version - 1)
UPDATE gold.dim_drug d
SET valid_to_year = n.next_from - 1, is_current = FALSE
FROM (SELECT drug_key,
             LEAD(valid_from_year) OVER (PARTITION BY cip13 ORDER BY valid_from_year) AS next_from
      FROM gold.dim_drug) n
WHERE d.drug_key = n.drug_key AND n.next_from IS NOT NULL;

-- fact_drug_dispensing (idempotent thanks to the grain primary key)
INSERT INTO gold.fact_drug_dispensing
SELECT t.time_key, d.drug_key, r.region_key, a.age_key, s.sex_key, p.prescriber_key,
       o.boxes, o.amount_reimbursed, o.reimbursable_base
FROM ods.open_medic o
JOIN gold.dim_time       t ON t.year = o.year
JOIN gold.dim_drug       d ON d.cip13 = o.cip13
                          AND o.year BETWEEN d.valid_from_year AND d.valid_to_year
JOIN gold.dim_region     r ON r.region_code = o.region_code
JOIN gold.dim_age_group  a ON a.age_code = o.age_code
JOIN gold.dim_sex        s ON s.sex_code = o.sex_code
JOIN gold.dim_prescriber p ON p.prescriber_code = o.prescriber_code
ON CONFLICT DO NOTHING;

-- fact_population
INSERT INTO gold.fact_population
SELECT t.time_key, r.region_key, a.age_key, s.sex_key, o.population
FROM ods.population o
JOIN gold.dim_time      t ON t.year = o.year
JOIN gold.dim_region    r ON r.region_code = o.region_code
JOIN gold.dim_age_group a ON a.age_code = o.age_code
JOIN gold.dim_sex       s ON s.sex_code = o.sex_code
ON CONFLICT DO NOTHING;
