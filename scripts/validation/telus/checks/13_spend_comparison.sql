-- =====================================================================
-- Telus month-over-month spend comparison
-- ---------------------------------------------------------------------
-- Call it with a year and a month, e.g.
--     SELECT * FROM raw_data.fn_telus_spend_comparison(2025, 6);
--
-- For every entity (sheet) it returns, per spend category:
--   * <category>_current               -> spend in the requested month
--   * <category>_previous              -> spend in the month before
--   * <category>_difference            -> current - previous
--   * <category>_diff_over_50_percent  -> 'y' when the absolute difference
--                                         is greater than 50% of the
--                                         current month's value, else 'n'
--
-- Categories: cellular_hardware, cellular_plans, data, voice, other, total
--
-- Reads dbt's intermediate.rpt_telus_ngta_monthly view, so the dbt staging and
-- intermediate views must exist before this file is loaded.
-- =====================================================================
CREATE OR REPLACE FUNCTION raw_data.fn_telus_spend_comparison(
  p_year  integer,
  p_month integer
)
RETURNS TABLE (
  provider                              text,
  entity_key                            text,
  report_month                          date,
  previous_month                        date,

  cellular_hardware_current             numeric,
  cellular_hardware_previous            numeric,
  cellular_hardware_difference          numeric,
  cellular_hardware_diff_over_50_percent text,

  cellular_plans_current                numeric,
  cellular_plans_previous               numeric,
  cellular_plans_difference             numeric,
  cellular_plans_diff_over_50_percent   text,

  data_current                          numeric,
  data_previous                         numeric,
  data_difference                       numeric,
  data_diff_over_50_percent             text,

  voice_current                         numeric,
  voice_previous                        numeric,
  voice_difference                      numeric,
  voice_diff_over_50_percent            text,

  other_current                         numeric,
  other_previous                        numeric,
  other_difference                      numeric,
  other_diff_over_50_percent            text,

  total_current                         numeric,
  total_previous                        numeric,
  total_difference                      numeric,
  total_diff_over_50_percent            text
)
LANGUAGE sql
STABLE
AS $$
-- The classification lives in dbt only: this reads the report view
-- (stg_telus_ngta_spend -> int_telus_ngta_spend -> rpt_telus_ngta_monthly), filtered to
-- the two months compared. rpt_telus_ngta_monthly is a table, so a newly ingested month is
-- included after the next dbt run (dbt run --select staging intermediate).
WITH monthly AS (
  SELECT
    sheet_name AS entity_key,
    month_start,
    cellular_hardware,
    cellular_plans,
    data_spend,
    voice_spend,
    other_spend,
    total_reported
  FROM intermediate.rpt_telus_ngta_monthly
  WHERE month_start IN (make_date(p_year, p_month, 1),
                        (make_date(p_year, p_month, 1) - interval '1 month')::date)
),
-- The requested month and the month immediately before it.
target AS (
  SELECT
    make_date(p_year, p_month, 1)                              AS cur_month,
    (make_date(p_year, p_month, 1) - interval '1 month')::date AS prev_month
),
cur AS (
  SELECT m.* FROM monthly m, target t WHERE m.month_start = t.cur_month
),
prev AS (
  SELECT m.* FROM monthly m, target t WHERE m.month_start = t.prev_month
),
-- Pair each entity's current and previous month side by side.
joined AS (
  SELECT
    COALESCE(c.entity_key, p.entity_key)         AS entity_key,
    t.cur_month                                  AS report_month,
    t.prev_month                                 AS previous_month,

    COALESCE(c.cellular_hardware, 0) AS ch_cur, COALESCE(p.cellular_hardware, 0) AS ch_prev,
    COALESCE(c.cellular_plans, 0)    AS cp_cur, COALESCE(p.cellular_plans, 0)    AS cp_prev,
    COALESCE(c.data_spend, 0)        AS dt_cur, COALESCE(p.data_spend, 0)        AS dt_prev,
    COALESCE(c.voice_spend, 0)       AS vc_cur, COALESCE(p.voice_spend, 0)       AS vc_prev,
    COALESCE(c.other_spend, 0)       AS ot_cur, COALESCE(p.other_spend, 0)       AS ot_prev,
    COALESCE(c.total_reported, 0)    AS tt_cur, COALESCE(p.total_reported, 0)    AS tt_prev
  FROM cur c
  FULL OUTER JOIN prev p ON c.entity_key = p.entity_key
  CROSS JOIN target t
)
SELECT
  'telus'::text AS provider,
  entity_key,
  report_month,
  previous_month,

  ch_cur, ch_prev, (ch_cur - ch_prev) AS cellular_hardware_difference,
  CASE WHEN ABS(ch_cur - ch_prev) > 0.5 * ABS(ch_cur) THEN 'y' ELSE 'n' END,

  cp_cur, cp_prev, (cp_cur - cp_prev) AS cellular_plans_difference,
  CASE WHEN ABS(cp_cur - cp_prev) > 0.5 * ABS(cp_cur) THEN 'y' ELSE 'n' END,

  dt_cur, dt_prev, (dt_cur - dt_prev) AS data_difference,
  CASE WHEN ABS(dt_cur - dt_prev) > 0.5 * ABS(dt_cur) THEN 'y' ELSE 'n' END,

  vc_cur, vc_prev, (vc_cur - vc_prev) AS voice_difference,
  CASE WHEN ABS(vc_cur - vc_prev) > 0.5 * ABS(vc_cur) THEN 'y' ELSE 'n' END,

  ot_cur, ot_prev, (ot_cur - ot_prev) AS other_difference,
  CASE WHEN ABS(ot_cur - ot_prev) > 0.5 * ABS(ot_cur) THEN 'y' ELSE 'n' END,

  tt_cur, tt_prev, (tt_cur - tt_prev) AS total_difference,
  CASE WHEN ABS(tt_cur - tt_prev) > 0.5 * ABS(tt_cur) THEN 'y' ELSE 'n' END
FROM joined
ORDER BY entity_key;
$$;
-- =====================================================================
-- Telus month-over-month Sub-BGE spend comparison
-- ---------------------------------------------------------------------
-- One row per BGE (sheet_name) and Sub-BGE (account_description).
-- The comparison uses total billed amount from raw_data.raw_telus_spend.
-- A FULL OUTER JOIN keeps Sub-BGEs that are new or removed this month.
-- =====================================================================
CREATE OR REPLACE FUNCTION raw_data.fn_telus_sub_bge_spend_comparison(
  p_year  integer,
  p_month integer
)
RETURNS TABLE (
  provider                    text,
  bge                         text,
  sub_bge                     text,
  report_month                date,
  previous_month              date,
  total_current               numeric,
  total_previous              numeric,
  total_difference            numeric,
  percent_change              numeric,
  total_diff_over_50_percent  text
)
LANGUAGE sql
STABLE
AS $$
WITH target AS (
  SELECT
    make_date(p_year, p_month, 1) AS cur_month,
    (make_date(p_year, p_month, 1) - interval '1 month')::date AS prev_month
),
monthly AS (
  SELECT
    NULLIF(BTRIM(sheet_name), '') AS bge,
    COALESCE(
      NULLIF(BTRIM(account_description), ''),
      '(Blank Account Description)'
    ) AS sub_bge,
    date_trunc(
      'month',
      CAST(month AS timestamp)
    )::date AS month_start,
    SUM(COALESCE(amount, 0))::numeric AS total_spend
  FROM raw_data.raw_telus_spend
  WHERE month ~ '^\d{4}-\d{2}-\d{2}'
    AND NULLIF(BTRIM(sheet_name), '') IS NOT NULL
  GROUP BY 1,2,3
),
cur AS (
  SELECT bge, sub_bge, total_spend
  FROM monthly m, target t
  WHERE m.month_start = t.cur_month
),
prev AS (
  SELECT bge, sub_bge, total_spend
  FROM monthly m, target t
  WHERE m.month_start = t.prev_month
),
joined AS (
  SELECT
    COALESCE(c.bge, p.bge) AS bge,
    COALESCE(c.sub_bge, p.sub_bge) AS sub_bge,
    t.cur_month AS report_month,
    t.prev_month AS previous_month,
    COALESCE(c.total_spend, 0)::numeric AS total_current,
    COALESCE(p.total_spend, 0)::numeric AS total_previous
  FROM cur c
  FULL OUTER JOIN prev p
    ON c.bge = p.bge
   AND c.sub_bge = p.sub_bge
  CROSS JOIN target t
)
SELECT
  'telus'::text AS provider,
  bge,
  sub_bge,
  report_month,
  previous_month,
  total_current,
  total_previous,
  (total_current - total_previous)::numeric AS total_difference,
  CASE
    WHEN total_previous = 0 AND total_current = 0 THEN 0::numeric
    WHEN total_previous = 0 THEN NULL::numeric
    ELSE ROUND(((total_current - total_previous) / ABS(total_previous)) * 100, 2)
  END AS percent_change,
  CASE
    WHEN ABS(total_current - total_previous) > 0.5 * ABS(total_current)
      THEN 'y'
    ELSE 'n'
  END AS total_diff_over_50_percent
FROM joined
ORDER BY bge, sub_bge;
$$;
