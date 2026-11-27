-- =====================================================================
-- Gold layer - star schema (PostgreSQL)
-- Project: Reimbursed drug spending in France (Open Medic + INSEE)
-- Two fact tables share conformed dimensions (time, region, age, sex)
-- =====================================================================

CREATE SCHEMA IF NOT EXISTS ods;   -- staging for the standardised silver files
CREATE SCHEMA IF NOT EXISTS gold;  -- dimensional model used by OLAP queries

-- ---------- ODS / staging (one table per silver file) ----------
DROP TABLE IF EXISTS ods.open_medic CASCADE;
CREATE TABLE ods.open_medic (
  year               INT     NOT NULL,
  cip13              TEXT    NOT NULL,
  age_code           INT     NOT NULL,
  sex_code           INT     NOT NULL,
  region_code        INT     NOT NULL,
  prescriber_code    INT     NOT NULL,
  boxes              BIGINT,
  amount_reimbursed  NUMERIC(16,2),
  reimbursable_base  NUMERIC(16,2)
);

DROP TABLE IF EXISTS ods.drug_reference CASCADE;
CREATE TABLE ods.drug_reference (
  cip13 TEXT, drug_label TEXT,
  atc1 TEXT, atc1_label TEXT, atc2 TEXT, atc2_label TEXT, atc3 TEXT, atc3_label TEXT,
  atc4 TEXT, atc4_label TEXT, atc5 TEXT, atc5_label TEXT,
  generic_status INT, generic_group INT, year INT
);

DROP TABLE IF EXISTS ods.population CASCADE;
CREATE TABLE ods.population (
  year INT, region_code INT, age_code INT, sex_code INT, population BIGINT
);

-- ---------- Gold dimensions ----------
DROP TABLE IF EXISTS gold.fact_drug_dispensing, gold.fact_population,
  gold.dim_time, gold.dim_region, gold.dim_age_group, gold.dim_sex,
  gold.dim_prescriber, gold.dim_drug CASCADE;

CREATE TABLE gold.dim_time (
  time_key      INT  GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  year          INT  NOT NULL UNIQUE,
  release_label TEXT NOT NULL            -- e.g. 'OPEN_MEDIC_2025'
);

CREATE TABLE gold.dim_region (
  region_key  INT  GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  region_code INT  NOT NULL UNIQUE,      -- Open Medic BEN_REG (INSEE region code)
  region_name TEXT NOT NULL,
  area        TEXT NOT NULL CHECK (area IN ('Metropolitan','Overseas','Unknown'))
);

CREATE TABLE gold.dim_age_group (
  age_key   INT  GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  age_code  INT  NOT NULL UNIQUE,        -- 0, 20, 60, 99
  age_label TEXT NOT NULL,
  age_min   INT,
  age_max   INT
);

CREATE TABLE gold.dim_sex (
  sex_key   INT  GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  sex_code  INT  NOT NULL UNIQUE,        -- 1, 2, 9
  sex_label TEXT NOT NULL
);

CREATE TABLE gold.dim_prescriber (
  prescriber_key   INT  GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  prescriber_code  INT  NOT NULL UNIQUE, -- PSP_SPE
  prescriber_label TEXT NOT NULL,
  sector           TEXT NOT NULL         -- 'Private practice', 'Salaried (hospital)', 'Unknown'
);

-- Drug dimension: ATC hierarchy denormalised (star), history kept with SCD type 2
CREATE TABLE gold.dim_drug (
  drug_key             INT  GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  cip13                TEXT NOT NULL,     -- business key
  drug_label           TEXT NOT NULL,
  atc1 TEXT, atc1_label TEXT,
  atc2 TEXT, atc2_label TEXT,
  atc3 TEXT, atc3_label TEXT,
  atc4 TEXT, atc4_label TEXT,
  atc5 TEXT, atc5_label TEXT,
  generic_status       INT,               -- TOP_GEN
  generic_status_label TEXT,
  generic_group        INT,               -- GEN_NUM (0 = no generic group)
  valid_from_year      INT  NOT NULL,
  valid_to_year        INT  NOT NULL DEFAULT 9999,
  is_current           BOOLEAN NOT NULL DEFAULT TRUE,
  UNIQUE (cip13, valid_from_year)
);

-- ---------- Gold facts ----------
-- Grain: one row per year x drug (CIP13) x beneficiary age group x sex x region x prescriber specialty
CREATE TABLE gold.fact_drug_dispensing (
  time_key          INT NOT NULL REFERENCES gold.dim_time(time_key),
  drug_key          INT NOT NULL REFERENCES gold.dim_drug(drug_key),
  region_key        INT NOT NULL REFERENCES gold.dim_region(region_key),
  age_key           INT NOT NULL REFERENCES gold.dim_age_group(age_key),
  sex_key           INT NOT NULL REFERENCES gold.dim_sex(sex_key),
  prescriber_key    INT NOT NULL REFERENCES gold.dim_prescriber(prescriber_key),
  boxes             BIGINT        NOT NULL,
  amount_reimbursed NUMERIC(16,2) NOT NULL,   -- REM
  reimbursable_base NUMERIC(16,2) NOT NULL,   -- BSE
  PRIMARY KEY (time_key, drug_key, region_key, age_key, sex_key, prescriber_key)
);

-- Grain: one row per year x region x age group x sex (INSEE, conformed to Open Medic codes)
CREATE TABLE gold.fact_population (
  time_key   INT NOT NULL REFERENCES gold.dim_time(time_key),
  region_key INT NOT NULL REFERENCES gold.dim_region(region_key),
  age_key    INT NOT NULL REFERENCES gold.dim_age_group(age_key),
  sex_key    INT NOT NULL REFERENCES gold.dim_sex(sex_key),
  population BIGINT NOT NULL,
  PRIMARY KEY (time_key, region_key, age_key, sex_key)
);

-- Indexes aligned with the OLAP workload (slices by region, drug, prescriber)
CREATE INDEX ON gold.fact_drug_dispensing (region_key);
CREATE INDEX ON gold.fact_drug_dispensing (drug_key);
CREATE INDEX ON gold.fact_drug_dispensing (prescriber_key);
CREATE INDEX ON gold.dim_drug (atc2, atc3);
