-- =====================================================================
-- OLAP queries on the Gold layer (one per KPI family)
-- =====================================================================

-- Q1 - KPI 1 & 2: reimbursed spending per inhabitant by region and year,
--      with year-over-year change (drill-across two facts + time intelligence)
WITH spend AS (
  SELECT t.year, r.region_name, SUM(f.amount_reimbursed) AS reimbursed
  FROM gold.fact_drug_dispensing f
  JOIN gold.dim_time   t ON t.time_key   = f.time_key
  JOIN gold.dim_region r ON r.region_key = f.region_key
  WHERE r.area <> 'Unknown'
  GROUP BY t.year, r.region_name
),
pop AS (
  SELECT t.year, r.region_name, SUM(p.population) AS population
  FROM gold.fact_population p
  JOIN gold.dim_time   t ON t.time_key   = p.time_key
  JOIN gold.dim_region r ON r.region_key = p.region_key
  GROUP BY t.year, r.region_name
),
per_cap AS (
  SELECT s.year, s.region_name, s.reimbursed, p.population,
         ROUND(s.reimbursed / p.population, 2) AS reimbursed_per_inhabitant
  FROM spend s JOIN pop p USING (year, region_name)
)
SELECT year, region_name, reimbursed, population, reimbursed_per_inhabitant,
       ROUND(100.0 * (reimbursed_per_inhabitant
             - LAG(reimbursed_per_inhabitant) OVER w)
             / NULLIF(LAG(reimbursed_per_inhabitant) OVER w, 0), 2) AS yoy_pct
FROM per_cap
WINDOW w AS (PARTITION BY region_name ORDER BY year)
ORDER BY year, reimbursed_per_inhabitant DESC;

-- Q2 - KPI 4: generic penetration rate by year and region, with subtotals (ROLLUP)
--      and a ranking of regions inside each year (DENSE_RANK)
WITH pen AS (
  SELECT t.year, r.region_name,
         SUM(f.boxes) FILTER (WHERE d.generic_status = 1)      AS generic_boxes,
         SUM(f.boxes) FILTER (WHERE d.generic_status IN (1,4)) AS repertoire_boxes
  FROM gold.fact_drug_dispensing f
  JOIN gold.dim_time   t ON t.time_key   = f.time_key
  JOIN gold.dim_region r ON r.region_key = f.region_key
  JOIN gold.dim_drug   d ON d.drug_key   = f.drug_key
  WHERE r.area <> 'Unknown'
  GROUP BY ROLLUP (t.year, r.region_name)
)
SELECT COALESCE(year::text, 'ALL YEARS') AS year, COALESCE(region_name, 'ALL REGIONS') AS region,
       generic_boxes, repertoire_boxes,
       ROUND(100.0 * generic_boxes / NULLIF(repertoire_boxes, 0), 2) AS generic_penetration_pct,
       CASE WHEN region_name IS NOT NULL AND year IS NOT NULL THEN
            DENSE_RANK() OVER (PARTITION BY year, (region_name IS NULL)
                               ORDER BY 1.0 * generic_boxes / NULLIF(repertoire_boxes, 0) DESC)
       END AS rank_in_year
FROM pen
ORDER BY year NULLS LAST, region_name NULLS LAST;

-- Q3 - KPI 3 & 5: drill-down in the ATC hierarchy (level 3 -> level 5) for the last year:
--      spending, share of total, coverage rate (REM/BSE) and cost per box
WITH agg AS (
  SELECT d.atc3, d.atc3_label, d.atc5, d.atc5_label,
         GROUPING(d.atc3)          AS is_grand_total,
         SUM(f.amount_reimbursed)  AS reimbursed,
         SUM(f.reimbursable_base)  AS reimbursable_base,
         SUM(f.boxes)              AS boxes
  FROM gold.fact_drug_dispensing f
  JOIN gold.dim_time t ON t.time_key = f.time_key
  JOIN gold.dim_drug d ON d.drug_key = f.drug_key
  WHERE t.year = (SELECT MAX(year) FROM gold.dim_time)
  GROUP BY ROLLUP ((d.atc3, d.atc3_label), (d.atc5, d.atc5_label))
)
SELECT COALESCE(atc3, 'TOTAL') AS atc3, atc3_label,
       COALESCE(atc5, CASE WHEN atc3 IS NOT NULL THEN 'subtotal' END) AS atc5, atc5_label,
       reimbursed,
       ROUND(100.0 * reimbursed / SUM(reimbursed) FILTER (WHERE is_grand_total = 1) OVER (), 2) AS share_pct,
       ROUND(100.0 * reimbursed / NULLIF(reimbursable_base, 0), 2) AS coverage_rate_pct,
       ROUND(reimbursed / NULLIF(boxes, 0), 2) AS cost_per_box
FROM agg
ORDER BY agg.atc3 NULLS LAST, (agg.atc5 IS NULL), reimbursed DESC;
