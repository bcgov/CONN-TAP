{{ config(materialized='view') }}

-- Every TELUS line that carries money, with what kind of line it is. int_telus_ngta_spend
-- reads the lines that are not excluded and gives them a category.
--   line_type      excluded from spend: balance_forward, payment, tax, late_payment, sla_credit
--                  (from the exclusion lists); kept: unknown, hardware, usage, one_time_charge,
--                  or charge (everything else)
--   is_excluded    true for the lines that are not spend
--   contract_type  'non_ngta' when the line is on the Non-NGTA list, otherwise 'ngta'
-- $0 lines (about 9 in 10 TELUS lines) are left out: they add nothing to spend.

with source as (
    select
        *,
        -- Cleaned once per row for the exact-match lists below
        {{ text_key('source_service_description') }} as description_key
    from {{ ref('stg_telus_ngta_spend') }}
    where month_start is not null
        and spend_amount <> 0
),

-- ============================================================
-- Exclusion lists: lines that are not spend
-- ============================================================

telus_excluded_sections as (
    select statement_section, line_type from {{ ref('telus_excluded_sections') }}
),

telus_excluded_categories as (
    select statement_category, line_type from {{ ref('telus_excluded_categories') }}
),

telus_excluded_details as (
    select {{ text_key('detail_description') }} as detail_key, line_type from {{ ref('telus_excluded_details') }}
),

-- ============================================================
-- Description lists: lines that are kept
-- ============================================================

-- Descriptions that are kept but always counted as unknown, whatever the pricebook
-- or source_id says (eg: OneTime Credit).
telus_unknown_details as (
    select {{ text_key('detail_description') }} as detail_key from {{ ref('telus_unknown_details') }}
),

-- Hardware charges (eg: hardware purchase charge, TELUS Easy Payment).
-- Materialized so the patterns are cleaned once, not once per Telus row.
telus_hardware_details as materialized (
    select {{ text_key('detail_description') }} as detail_key from {{ ref('telus_hardware_details') }}
),

-- Usage charges (eg: 3 way call usage). When one of these lines matches no pricebook and
-- falls back to the source rule, it keeps the source category and gets the Usage
-- sub-category. Exact descriptions only.
telus_usage_details as (
    select {{ text_key('detail_description') }} as detail_key from {{ ref('telus_usage_details') }}
),

-- One-time charges (eg: connection charge). Same as usage charges, with the One Time
-- Charge sub-category. Exact descriptions only.
telus_one_time_charge_details as (
    select {{ text_key('detail_description') }} as detail_key from {{ ref('telus_one_time_charge_details') }}
),

-- Non-NGTA charges: charges that are not part of the NGTA contract (eg: 5G plans,
-- Yellow Pages ads). Entries are exact descriptions; '%' only where a number changes
-- from line to line (ADJUSTMENT CHARGE % DAYS USED, ORDER #%).
telus_non_ngta_details as (
    select {{ text_key('detail_description') }} as detail_key from {{ ref('telus_non_ngta_details') }}
),

-- ============================================================
-- Pattern lists, checked once per distinct description (not per line)
-- ============================================================

descriptions as (
    select distinct source_service_description as description from source
),

-- telus_excluded_details entries are LIKE patterns ('%' = anything, e.g. the amount
-- at the end of a late payment charge). A description that fits more than one
-- pattern takes one of them, so its lines are not counted twice.
excluded_descriptions as (
    select distinct on (descriptions.description)
        descriptions.description,
        excluded.line_type
    from descriptions
    join telus_excluded_details excluded on {{ text_key('descriptions.description') }} like excluded.detail_key
    order by descriptions.description, excluded.line_type
),

-- telus_hardware_details entries are LIKE patterns ('%' = variable suffix).
hardware_descriptions as (
    select distinct descriptions.description
    from descriptions
    join telus_hardware_details hardware on {{ text_key('descriptions.description') }} like hardware.detail_key
),

non_ngta_descriptions as (
    select distinct descriptions.description
    from descriptions
    join telus_non_ngta_details non_ngta on {{ text_key('descriptions.description') }} like non_ngta.detail_key
)

-- ============================================================
-- The line type. Exclusions first, then the description lists in the order
-- int_telus_ngta_spend uses them: hardware, usage, one-time charge, unknown.
-- ============================================================

select
    source.*,
    case
        when excluded_section.line_type is not null then excluded_section.line_type
        when excluded_category.line_type is not null then excluded_category.line_type
        when excluded_detail.line_type is not null then excluded_detail.line_type
        -- source_id 164 is TELUS's hardware code
        when source.source_service_id = '164' or hardware.description is not null then 'hardware'
        when usage_detail.detail_key is not null then 'usage'
        when one_time_charge_detail.detail_key is not null then 'one_time_charge'
        when unknown_detail.detail_key is not null then 'unknown'
        else 'charge'
    end as line_type,
    (
        excluded_section.line_type is not null
        or excluded_category.line_type is not null
        or excluded_detail.line_type is not null
    ) as is_excluded,
    case when non_ngta.description is not null then 'non_ngta' else 'ngta' end as contract_type
from source
left join telus_excluded_sections excluded_section on excluded_section.statement_section = source.statement_section
left join telus_excluded_categories excluded_category on excluded_category.statement_category = source.statement_category
left join excluded_descriptions excluded_detail on excluded_detail.description = source.source_service_description
left join telus_unknown_details unknown_detail on unknown_detail.detail_key = source.description_key
left join hardware_descriptions hardware on hardware.description = source.source_service_description
left join telus_usage_details usage_detail on usage_detail.detail_key = source.description_key
left join telus_one_time_charge_details one_time_charge_detail on one_time_charge_detail.detail_key = source.description_key
left join non_ngta_descriptions non_ngta on non_ngta.description = source.source_service_description
