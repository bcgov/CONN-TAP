{{ config(materialized='view') }}

-- line_type and category_rule (what kind of line it is, and which rule decided its
-- category) are only worked out for TELUS NGTA so far; the other sources leave them empty.
-- contract_type is the contract the spend is under: ngta, non_ngta (TELUS lines on the
-- Non-NGTA list, which have no service category) or tsma.

-- Rogers
with rogers as (
    select
        *,
        null::text as sub_category_code,
        null::text as line_type,
        null::text as category_rule,
        'ngta'::text as contract_type
    from {{ ref('int_rogers_ngta_spend') }}
),

-- Telus (the columns shared with the other sources)
telus_ngta as (
    select
        vendor,
        source_system,
        source_table,
        raw_id,
        month_start,
        organization_name,
        sub_organization_name,
        lookup_code,
        spend_amount,
        sub_category_code,
        line_type,
        category_rule,
        contract_type
    from {{ ref('int_telus_ngta_spend') }}
),

-- TSMA and TSMA Lite
tsma as (
    select
        vendor,
        source_system,
        source_table,
        raw_id,
        month_start,
        organization_name,
        sub_organization_name,
        coalesce(tsma_service_tower, source_service_family) as lookup_code,
        spend_amount,
        null::text as sub_category_code,
        null::text as line_type,
        null::text as category_rule,
        'tsma'::text as contract_type
    from {{ ref('stg_tsma_spend') }}
),

-- TSMA Other
tsma_other as (
    select
        vendor,
        source_system,
        source_table,
        raw_id,
        month_start,
        organization_name,
        sub_organization_name,
        source_service_family as lookup_code,
        spend_amount,
        null::text as sub_category_code,
        null::text as line_type,
        null::text as category_rule,
        'tsma'::text as contract_type
    from {{ ref('stg_tsma_other_spend') }}
),

unioned as (
    select * from rogers
    union all
    select * from telus_ngta
    union all
    select * from tsma
    union all
    select * from tsma_other
),

-- ECC is not a BGE in our system -- it's a ministry under Gov BC. Reports show it at
-- BGE level, so we rewrite those rows here (school districts under ECC are already
-- split to 'School Districts' upstream, so only ministry spend is left as 'ECC').
unioned_ecc_fixed as (
    select
        vendor,
        source_system,
        source_table,
        raw_id,
        month_start,
        case when organization_name = 'ECC' then 'Gov BC' else organization_name end as organization_name,
        case when organization_name = 'ECC' then 'Education and Child Care' else sub_organization_name end as sub_organization_name,
        lookup_code,
        spend_amount,
        sub_category_code,
        line_type,
        category_rule,
        contract_type
    from unioned
)

select
    -- lookup_code is part of the id because one raw row can give several lines
    -- (a Rogers cellular bill splits into plans and hardware in int_rogers_ngta_spend).
    md5(concat_ws('|', u.vendor, u.source_system, u.source_table, u.raw_id::text, u.lookup_code)) as spend_line_item_id,
    p.id        as provider_id,
    u.source_system,
    u.source_table,
    u.raw_id,
    u.month_start as period_key,
    u.organization_name,
    u.sub_organization_name,
    coalesce(sb.bge_id, b.id) as bge_id,
    coalesce(sc.service_category_id, cat.id) as service_category_id,
    ssc.id      as service_sub_category_id,
    u.lookup_code,
    u.line_type,
    u.category_rule,
    u.contract_type,
    sb.id       as sub_bge_id,
    u.spend_amount
from unioned_ecc_fixed u
left join {{ source('reference_data', 'provider') }} p on p.code = u.vendor
-- Matched on provider too: TELUS and Rogers both use source_system 'ngta', so a
-- code alone could pick up the other provider's mapping.
left join {{ source('reference_data', 'service_code') }} sc
    on sc.source_system = u.source_system
    and sc.code = u.lookup_code
    and sc.provider_id = p.id
-- A lookup_code that is already a category code (TELUS pricebook match) needs no service code.
left join {{ source('reference_data', 'service_category') }} cat on cat.code = u.lookup_code
left join {{ source('reference_data', 'service_sub_category') }} ssc on ssc.code = u.sub_category_code
-- organization_name / sub_organization_name arrive already alias-resolved from the
-- staging models, so here we only resolve the canonical code to its reference id.
left join {{ source('reference_data', 'bge') }} b on reference_data.norm_key(b.code) = reference_data.norm_key(u.organization_name)
left join {{ source('reference_data', 'sub_bge') }} sb on reference_data.norm_key(sb.code) = reference_data.norm_key(u.sub_organization_name)
where u.month_start is not null
    and u.spend_amount <> 0
