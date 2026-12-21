{{ config(materialized='view') }}

with normalized as (
    select
        t.raw_id,
        t.ingestion_run_id,
        date_trunc('month', t.statement_date)::date as month_start,
        {{ clean_text('t.sheet_name') }} as organization_name,
        -- account_description is Telus's sub-organization (billing account); resolved to a sub_bge downstream.
        {{ clean_text('t.account_description') }} as sub_organization_name,
        lower({{ clean_text('t.source') }}) as source_service_family,
        lower({{ clean_text('t.statement_category') }}) as statement_category,
        lower({{ clean_text('t.statement_section') }}) as statement_section,
        -- The date part TELUS adds to plan names is dropped, so these lines match the same
        -- lists and pricebooks as the plan itself:
        --   'tsma 5gb shared add-on (nov 25 to dec 09)' -> 'tsma 5gb shared add-on'
        --   'tsma 1gb shared add-on (exp. jun 10 2025)' -> 'tsma 1gb shared add-on'
        regexp_replace(
            lower({{ clean_text('t.detail_description') }}),
            '\s*\((exp\. [^)]*|[a-z]{3} \d{2} to [a-z]{3} \d{2})\)$',
            ''
        ) as source_service_description,
        case
            when nullif(trim(t.source_id::text), '') ~ '^-?[0-9]+(\.[0-9]+)?$'
                then (trim(t.source_id::text)::numeric)::bigint::text
            else nullif(trim(t.source_id::text), '')
        end as source_service_id,
        coalesce(t.amount, 0)::numeric(19, 4) as spend_amount
    from {{ source('raw_data', 'raw_telus_spend') }} as t
),

-- The raw table has ~18M rows but far fewer distinct descriptions, so the codes and the
-- cleaned text are worked out once per description and joined back at the end.
-- Keeping them out of normalized also keeps that CTE small (Postgres writes it out in full).
description_ids as (
    select
        d.source_service_description,
        -- Codes written in the description (see the macro)
        {{ extract_telus_service_ids('d.source_service_description') }} as service_ids,
        -- The description cleaned for matching to the pricebooks (punctuation and the trailing '*' ignored)
        upper({{ clean_text('d.source_service_description', strip_punctuation=true) }}) as cleaned_description
    from (select distinct source_service_description from normalized) d
),

-- Each distinct name is looked up once: match_key is expensive, and calling it per raw row
-- made every query over this view take minutes. Same alias rows per name as a per-row join.
org_map as (
    select n.name, bm.bge_alias
    from (select distinct organization_name as name from normalized) n
    join {{ ref('bge_alias_map') }} bm
        on reference_data.match_key(bm.raw_name) = reference_data.match_key(n.name)
),

sub_map as (
    select n.name, sbm.sub_bge_alias
    from (select distinct sub_organization_name as name from normalized) n
    join (
        select distinct on (reference_data.match_key(raw_name))
               reference_data.match_key(raw_name) as mk, sub_bge_alias
        from {{ ref('sub_bge_alias_map') }}
    ) sbm
        on sbm.mk = reference_data.match_key(n.name)
)

select
    'telus'::text as vendor,
    'ngta'::text as source_system,
    'raw_telus_spend'::text as source_table,
    raw_id,
    ingestion_run_id,
    month_start,
    -- the cleaned tab name itself, for reports that work per tab (rpt_telus_ngta_monthly)
    normalized.organization_name as sheet_name,
    bm.bge_alias as organization_name,
    sbm.sub_bge_alias as sub_organization_name,
    source_service_family,
    normalized.source_service_description,
    source_service_id,
    -- A NULL description gets '{}', the same as the macro returns for it.
    coalesce(di.service_ids, '{}'::text[]) as service_ids,
    di.cleaned_description,
    statement_category,
    statement_section,
    'amount'::text as source_amount_name,
    spend_amount
from normalized
left join org_map bm on bm.name = normalized.organization_name
left join sub_map sbm on sbm.name = normalized.sub_organization_name
left join description_ids di on di.source_service_description = normalized.source_service_description
