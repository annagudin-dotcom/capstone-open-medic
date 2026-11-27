# Reimbursed Drug Spending in France — Big Data Storage Capstone

**IAE Lyon 3 — M2 HSIM — Big Data Storage and Management**
Team: GUDIN · CANALE · JEUDY · DELOUZILIERE · KAABECHE

We turn two open-data providers (**Assurance Maladie – Open Medic** and **INSEE**) into a medallion pipeline (bronze → silver → gold), a **star-schema data warehouse in PostgreSQL** and **OLAP queries** that compute KPIs on reimbursed medicine spending in France.

**SDG alignment — Goal 3, Good health and well-being:** target 3.8 (universal health coverage and access to affordable medicines) and target 3.4 (non-communicable diseases such as diabetes, which we use as our demo slice).

**Intended users:** Assurance Maladie and regional health agencies (ARS) monitoring drug spending, generic substitution and regional inequalities; public-health analysts and students.

---

## 0. Data sources and releases

| Provider | Dataset | Releases used | Grain | Role |
|---|---|---|---|---|
| Assurance Maladie (SNDS) | **Open Medic** — complete base of interregime drug spending | `OPEN_MEDIC_2024` (~1.92 M rows), `OPEN_MEDIC_2025` (~1.87 M rows) | year × CIP13 drug × age group × sex × beneficiary region × prescriber specialty | Spending facts (boxes, amount reimbursed, reimbursable base) |
| Assurance Maladie | Open Medic CIP13 label file | 2024 | CIP13 | Drug labels |
| INSEE | Population estimates by region, sex and broad age group, 1975–2026 | 2024 and 2025 sheets | year × region × sex × age group | Denominator for per-capita KPIs |

Source URLs and download timestamps are listed in `URL ARCHIVES.docx`. In the final project they go into `catalog.json`.

> ⚠️ **Release caveat:** data.gouv.fr reports an anomaly in the *beneficiary region* of the Open Medic 2025 base, detected on 25/06/2026 and corrected on 10/07/2026. Our 2025 CSV is timestamped 07/07/2026, so we will re-download it and process the corrected file as a new snapshot. That also gives us a real case for the incremental-merge job. Regional 2025 figures below are provisional.

### Code lists used (Open Medic)
- `age`: 0 = 0–19 y, 20 = 20–59 y, 60 = 60 y+, 99 = unknown
- `sexe`: 1 = male, 2 = female, 9 = unknown
- `BEN_REG`: INSEE region code. Corsica is merged into 93 (PACA), all overseas regions into 5 (DROM), 99 = unknown
- `PSP_SPE`: prescriber specialty, e.g. 1 = general practice, 90 = salaried prescribers (mainly public hospitals), 99 = unknown
- `TOP_GEN`: 1 = generic, 4 = reference (brand) drug of a generic group, 0 = not in the generic repertoire, 9 = unknown. We inferred 4 = reference from the data (e.g. MOPRAL); this is to be confirmed in the ameli variable description.
- `GEN_NUM`: generic group number (0 = none). `BOITES` = boxes dispensed, `REM` = amount reimbursed (€), `BSE` = reimbursable base (€)

---

## 1. KPIs

| # | KPI | Formula | Source fields | Analysis axes | 2024 | 2025 |
|---|---|---|---|---|---|---|
| K1 | **Total reimbursed drug spending** and year-over-year growth | `SUM(REM)`; growth = (Yₙ − Yₙ₋₁) / Yₙ₋₁ | REM | time, region, ATC, age, sex, prescriber | 26.03 bn€ | 27.44 bn€ (**+5.4 %**) |
| K2 | **Reimbursed spending per inhabitant** by region | `SUM(REM) / SUM(population)`, unknown region excluded | REM, BEN_REG + INSEE population | time, region, age, sex | 364 € | 382 € (+4.9 %) |
| K3 | **Coverage rate** (share of the reimbursable base actually reimbursed) | `SUM(REM) / SUM(BSE)` | REM, BSE | time, region, ATC, age | 87.6 % | 87.3 % |
| K4 | **Generic penetration rate** | `SUM(BOITES WHERE TOP_GEN=1) / SUM(BOITES WHERE TOP_GEN IN (1,4))` | BOITES, TOP_GEN | time, region, ATC, prescriber | 83.3 % | 85.3 % |
| K5 | **Spending concentration by therapeutic class** and **average cost per box** | share = `SUM(REM)` of an ATC class / total; cost per box = `SUM(REM) / SUM(BOITES)` | REM, BOITES, ATC1–ATC5 | time, ATC hierarchy | top 3 ATC2 = 30.4 %; 10.99 €/box | top 3 ATC2 = 30.7 %; 11.79 €/box (+7.3 %) |
| K6 | **Share of spending prescribed by hospital (salaried) prescribers** | `SUM(REM WHERE PSP_SPE=90) / SUM(REM)` | REM, PSP_SPE | time, region, ATC | 49.3 % | 49.3 % |

*Values are computed in Python on the full national files during the exploration step (first profiling, before the full silver cleaning). In 2025 the top 3 ATC2 classes are L01 antineoplastics (12.1 %), L04 immunosuppressants (11.1 %) and A10 diabetes drugs (7.5 %).*

**What these KPIs help decide:** where spending grows fastest and why (volume or price, via K5 cost per box), which regions lag on generic substitution (K4, a direct cost-saving lever), how much remains to be paid by patients and complementary insurance (K3), and how much city-pharmacy spending is actually driven by hospital prescriptions (K6).

---

## 2. Data warehouse schema (Gold layer)

### Architecture overview

```mermaid
flowchart LR
  A[Open Medic CSV 2024, 2025<br/>INSEE xlsx] -->|as-is + checksum| B[(bronze/)]
  B -->|clean, standardise, quality gates| C[(silver/)]
  C -->|COPY| D[(ODS schema<br/>PostgreSQL)]
  D -->|dims then facts, SCD2| E[(GOLD star schema)]
  E -->|OLAP queries / views| F[Tableau dashboard]
```

### Star schema: two facts, conformed dimensions

```mermaid
erDiagram
  DIM_TIME ||--o{ FACT_DRUG_DISPENSING : "time_key"
  DIM_DRUG ||--o{ FACT_DRUG_DISPENSING : "drug_key"
  DIM_REGION ||--o{ FACT_DRUG_DISPENSING : "region_key"
  DIM_AGE_GROUP ||--o{ FACT_DRUG_DISPENSING : "age_key"
  DIM_SEX ||--o{ FACT_DRUG_DISPENSING : "sex_key"
  DIM_PRESCRIBER ||--o{ FACT_DRUG_DISPENSING : "prescriber_key"
  DIM_TIME ||--o{ FACT_POPULATION : "time_key"
  DIM_REGION ||--o{ FACT_POPULATION : "region_key"
  DIM_AGE_GROUP ||--o{ FACT_POPULATION : "age_key"
  DIM_SEX ||--o{ FACT_POPULATION : "sex_key"

  FACT_DRUG_DISPENSING {
    int time_key FK
    int drug_key FK
    int region_key FK
    int age_key FK
    int sex_key FK
    int prescriber_key FK
    bigint boxes
    numeric amount_reimbursed
    numeric reimbursable_base
  }
  FACT_POPULATION {
    int time_key FK
    int region_key FK
    int age_key FK
    int sex_key FK
    bigint population
  }
  DIM_TIME {
    int time_key PK
    int year
    text release_label
  }
  DIM_DRUG {
    int drug_key PK
    text cip13 "business key"
    text drug_label
    text atc1_to_atc5 "codes and labels"
    int generic_status
    int generic_group
    int valid_from_year "SCD2"
    int valid_to_year "SCD2"
    bool is_current "SCD2"
  }
  DIM_REGION {
    int region_key PK
    int region_code
    text region_name
    text area
  }
  DIM_AGE_GROUP {
    int age_key PK
    int age_code
    text age_label
  }
  DIM_SEX {
    int sex_key PK
    int sex_code
    text sex_label
  }
  DIM_PRESCRIBER {
    int prescriber_key PK
    int prescriber_code
    text prescriber_label
    text sector
  }
```

Full DDL: [`sql/01_gold_schema.sql`](sql/01_gold_schema.sql). Load script (ODS → Gold): [`sql/02_load_gold_from_ods.sql`](sql/02_load_gold_from_ods.sql).

### Grain (stated explicitly)
- **`fact_drug_dispensing`**: one row per **year × drug (CIP13) × beneficiary age group × sex × region × prescriber specialty**. This is the native Open Medic grain, so no information is lost. Measures are additive: `boxes`, `amount_reimbursed` (REM) and `reimbursable_base` (BSE). Ratios (K2–K6) are always computed from sums, never by averaging ratios.
- **`fact_population`**: one row per **year × region × age group × sex** (INSEE). It shares four **conformed dimensions** with the spending fact, which enables *drill-across* for per-capita KPIs.

### Dimensions and hierarchies
| Dimension | Hierarchy / attributes | Notes |
|---|---|---|
| `dim_drug` | ATC1 → ATC2 → ATC3 → ATC4 → ATC5 → CIP13; generic status, generic group | Hierarchy denormalised (star rather than snowflake) for simpler and faster OLAP joins. **SCD type 2** (see below). |
| `dim_region` | region → area (Metropolitan / Overseas / Unknown) | Open Medic codes; INSEE regions mapped onto them (Corsica → 93, the 5 DROM → 5). |
| `dim_age_group` | 0–19 / 20–59 / 60+ / unknown | INSEE classes (0–19, 20–39, 40–59, 60–74, 75+) are aggregated in silver to match Open Medic. |
| `dim_sex` | male / female / unknown | |
| `dim_prescriber` | specialty → sector (private practice / salaried-hospital / unknown) | Full PSP_SPE labels loaded from the ameli nomenclature. |
| `dim_time` | year (+ release label) | Open Medic is annual. Each yearly release is one snapshot. |

### SCD strategy
`dim_drug` uses **SCD type 2** (`valid_from_year`, `valid_to_year`, `is_current`). When the attributes of a CIP13 change from one release to the next, the old row is closed and a new version is inserted. Facts join to the version valid for their year. Real examples from our diabetes slice (20 CIP13 out of 557 changed between 2024 and 2025):

| cip13 | drug | 2024 version | 2025 version |
|---|---|---|---|
| 3400939632360 | VICTOZA (liraglutide) | *Not in generic repertoire* | **Reference drug (brand)**: a generic arrived, which matters for K4 |
| 3400930151099 | OZEMPIC 0.5 mg | label "SOLUTION INJECTABLE" | label "SOL INJ 1,5ML" |

The other dimensions are static reference lists (SCD type 0/1).

### Physical design
- Surrogate keys (`GENERATED ALWAYS AS IDENTITY`). The fact primary key is the full grain, so loads are **idempotent** (`ON CONFLICT DO NOTHING`; re-running the load adds no duplicates).
- B-tree indexes on fact foreign keys used for slicing (region, drug, prescriber) and on `dim_drug (atc2, atc3)`.
- Planned for the full volume (≈ 1.9 M rows per release): list partitioning of `fact_drug_dispensing` by `time_key` (one partition per release), and materialised KPI views for Tableau.

---

## 3. OLAP queries in natural language (KPI → query on the schema)

| KPI | Question | OLAP pattern | How it runs on the schema |
|---|---|---|---|
| K1 | *How much did the Assurance Maladie reimburse each year, and how fast is it growing — overall, then by region and by therapeutic class?* | Roll-up / drill-down on time, region and ATC; time intelligence (YoY) | Sum `amount_reimbursed` from `fact_drug_dispensing`, grouped by `dim_time.year` with `ROLLUP(year, region_name)` for subtotals. A `LAG()` window over years gives the year-over-year change. Drill down by adding `dim_drug.atc1 → atc2`. |
| K2 | *Which regions spend the most per inhabitant, and is the gap widening?* | **Drill-across** two facts through conformed dimensions + ranking | Aggregate spending by (year, region) from `fact_drug_dispensing` and population by (year, region) from `fact_population`, join on the shared `dim_time`/`dim_region` keys, divide, then `LAG()` for the yearly change and `DENSE_RANK()` to rank regions. Same query by age group to adjust for ageing (the 60+ account for ~59 % of spending). |
| K3 | *What share of the reimbursable base is actually paid by the Assurance Maladie, by age group and therapeutic class?* | Slice (one year) + dice (age × ATC) / pivot | Filter `dim_time.year = 2025`, group by `dim_age_group.age_label` and `dim_drug.atc2`, compute `SUM(amount_reimbursed) / SUM(reimbursable_base)`. Pivot age groups into columns in Tableau. |
| K4 | *What is the generic penetration rate in each region, which regions lag behind, and does it improve over time?* | Dice on generic status + roll-up + rank | Keep drugs with `dim_drug.generic_status IN (1,4)`, compute generic boxes / repertoire boxes per (year, region) with `ROLLUP` for the national value, and rank regions with `DENSE_RANK()`. Drill down to `generic_group` to find the molecules with the weakest substitution. |
| K5 | *Which therapeutic classes concentrate spending, and is growth driven by volume or by price?* | **Drill-down the ATC hierarchy** (ATC1 → ATC5 → CIP13) + top-N | `ROLLUP` on (atc3, atc5) to get each class's spending and its share of the grand total (window `SUM() OVER ()`); cost per box = `SUM(amount_reimbursed) / SUM(boxes)`. Compare years: an increase in boxes means volume, an increase in cost per box means price/mix. `RANK()` returns the top 10 molecules by growth. |
| K6 | *How much city-pharmacy spending comes from hospital prescriptions, and in which classes and regions?* | CUBE (prescriber sector × region), slice on year | `GROUP BY CUBE(dim_prescriber.sector, dim_region.region_name)` gives every combination with subtotals. The share = spending of the "Salaried (hospital)" sector / total for each region. |

The SQL of three of these queries (K1+K2, K4, K3+K5) is in [`sql/03_olap_queries.sql`](sql/03_olap_queries.sql) and runs in the notebook (section B).

---

## Data quality findings (silver rules)

Found while profiling the raw files. Each finding becomes a silver transformation or a quality gate:

| Finding | 2024 | 2025 | Silver rule |
|---|---|---|---|
| Amounts use `.` as thousands separator and `,` as decimal separator (`1.761,57`) | ✔ | ✔ | Parse with `thousands='.'`, `decimal=','` → numeric |
| Mixed text encodings: cp1252 apostrophes in 2024, UTF-8 read as Latin-1 in 2025, unrecoverable accents in 2025 ATC1 labels | 43,552 rows | 53,430 rows | Re-decode, normalise case/whitespace, take canonical ATC labels from a reference list |
| Missing ATC4 labels | 0 | 961 rows | Fill from the ATC reference |
| Duplicate rows at the declared grain | 0 | 8 | Quality gate: aggregate or reject to `ods_rejects` |
| Negative amounts (regularisations) | 55 rows | 6 rows | Keep (they are real corrections) but flag and count |
| Unknown codes (age 99, sex 9, region 99) | region 99 = 3.9 % of REM | 4.1 % of REM | Keep as "Unknown" members; excluded from per-capita KPIs |
| Changed drug attributes between releases | — | 20/557 CIP13 in A10 | SCD2 on `dim_drug` |

---

## Repository content

```
.
├── README.md
├── notebooks/
│   └── GUDIN_CANALE_JEUDY_DELOUZILIERE_KAABECHE.ipynb   # session notebook (OLAP challenge) + section B: our Gold schema
├── sql/
│   ├── 01_gold_schema.sql        # ODS + Gold DDL (PK/FK, surrogate keys, indexes)
│   ├── 02_load_gold_from_ods.sql # dims → SCD2 → facts (idempotent)
│   └── 03_olap_queries.sql       # 3 OLAP queries tied to the KPIs
└── data/sample/                  # silver extract used for the demo
    ├── open_medic_A10_silver.csv.gz      # Open Medic 2024+2025, ATC2 = A10 (diabetes drugs), 134,123 rows
    ├── drug_reference_A10_silver.csv     # drug attributes per release (cleaned labels)
    └── insee_population_silver.csv       # INSEE population conformed to Open Medic codes
```

The full Open Medic files (~470 MB each) are not stored in GitHub; they are downloaded from the sources above into `bronze/`.

### How to run the notebook (Google Colab)
1. Open `notebooks/…ipynb` in Colab and run the install cell.
2. Paste your Aiven **Service URI** when asked (it is never written in the notebook).
3. Part A replays the OLAP challenge (T1–T10). Part B clones this repository, creates the `ods` and `gold` schemas, loads the diabetes sample and runs the three KPI queries.

## Next steps
Bronze/silver folders and `catalog.json` · Talend jobs (ingest → incremental merge with the corrected 2025 release → DW build → orchestration) · KPI views and Tableau dashboard · run registry and tests.
