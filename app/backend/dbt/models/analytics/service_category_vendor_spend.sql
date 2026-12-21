{{ config(materialized='materialized_view') }}

select
    dp.period_key,
    dp.calendar_year,
    dp.calendar_quarter,
    dp.fiscal_year,
    dp.fiscal_quarter,
    f.service_category_id,
    f.provider_id,
    sum(f.spend_amount)::numeric(19, 4) as spend_amount,
    (sum(f.spend_amount) / 1000000.0)::numeric(19, 6) as spend_millions
from {{ ref('fct_service_spend') }} f
join {{ ref('dim_period') }} dp on dp.period_key = f.period_key
-- Spend by service category: Non-NGTA lines have no service category, so they are left out
where f.contract_type <> 'non_ngta'
group by
    dp.period_key,
    dp.calendar_year,
    dp.calendar_quarter,
    dp.fiscal_year,
    dp.fiscal_quarter,
    f.service_category_id,
    f.provider_id
