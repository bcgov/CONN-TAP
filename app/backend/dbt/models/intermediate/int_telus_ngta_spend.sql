{{ config(materialized='view') }}

-- Applies Telus NGTA-specific exclusion rules so int_service_spend_line_items stays vendor-agnostic,
-- then gives each line a category: TLS first, then the other TELUS pricebooks,
-- then, when nothing matched, hardware and then the old source rule.

with source as (
    select * from {{ ref('stg_telus_ngta_spend') }}
),

-- ============================================================
-- Exclusion lists
-- ============================================================

telus_excluded_categories as (
    select statement_category from {{ ref('telus_excluded_categories') }}
),

telus_excluded_details as (
    select {{ text_key('detail_description') }} as detail_key from {{ ref('telus_excluded_details') }}
),

-- Materialized so the patterns are cleaned once, not once per Telus row.
telus_hardware_details as materialized (
    select {{ text_key('detail_description') }} as detail_key from {{ ref('telus_hardware_details') }}
),

telus_excluded_sections as (
    select statement_section from {{ ref('telus_excluded_sections') }}
),

-- Descriptions that are kept but always counted as unknown, whatever the pricebook
-- or source_id says (eg: OneTime Credit).
telus_unknown_details as (
    select {{ text_key('detail_description') }} as detail_key from {{ ref('telus_unknown_details') }}
),

-- Analysts' Non-NGTA list: charges that are not part of the NGTA contract (eg: 5G plans,
-- Yellow Pages ads). Entries are exact descriptions; '%' only where a number changes
-- from line to line (ADJUSTMENT CHARGE % DAYS USED, ORDER #%).
telus_non_ngta_details as (
    select {{ text_key('detail_description') }} as detail_key from {{ ref('telus_non_ngta_details') }}
),

-- Analysts' usage list: when one of these lines matches nothing and falls back to the
-- source rule, it keeps the source category and gets the Usage sub-category.
-- Exact descriptions only.
telus_usage_details as (
    select {{ text_key('detail_description') }} as detail_key from {{ ref('telus_usage_details') }}
),

-- Analysts' one-time charge list: same as the usage list, with the One Time Charge
-- sub-category. Exact descriptions only.
telus_one_time_charge_details as (
    select {{ text_key('detail_description') }} as detail_key from {{ ref('telus_one_time_charge_details') }}
),

-- TELUS's own service codes and their category, for the old rule (step 4).
-- Filtered by provider because Rogers shares the 'ngta' source_system.
source_id_categories as (
    select sc.code, cat.code as service_category_code
    from {{ source('reference_data', 'service_code') }} sc
    join {{ source('reference_data', 'provider') }} p on p.id = sc.provider_id
    join {{ source('reference_data', 'service_category') }} cat on cat.id = sc.service_category_id
    where sc.source_system = 'ngta'
        and p.code = 'telus'
),

-- ============================================================
-- Pricebooks
-- ============================================================

-- Pricebook match by service ID. An ID in more than one pricebook takes the first one (TLS first).
-- TODO: an ID on more than one TLS tab gets the sub-category of either tab; waiting on
-- TELUS to say which tab is right.
pricebook_ids as (
    select distinct on (service_id)
        service_id,
        service_category_code,
        sub_category_code
    from {{ ref('stg_telus_pricebook_services') }}
    order by service_id, priority
),

-- Pricebook match by rate plan / service / description, when the service ID didn't match.
pricebook_names as (
    select distinct on (name)
        name,
        service_category_code
    from (
        select rate_plan as name, service_category_code, priority from {{ ref('stg_telus_pricebook_services') }}
        union all
        select service, service_category_code, priority from {{ ref('stg_telus_pricebook_services') }}
        union all
        select description, service_category_code, priority from {{ ref('stg_telus_pricebook_services') }}
    ) names
    where name is not null
    order by name, priority
),

-- Bill descriptions and the pricebook service ID each one stands for (GoBC V&D ULNA 5GB -> XPULNA5GB).
-- Entries are LIKE patterns ('%' = anything), cleaned the same way as the bill description.
plan_names as (
    select
        {{ text_key('description_pattern') }} as pattern,
        -- cleaned the same way as the pricebook IDs (TEL-7010 -> 'TEL 7010')
        upper({{ clean_text('service_id', strip_punctuation=true) }}) as service_id
    from {{ ref('telus_service_id_mapping_list') }}
),

-- Analysts' list of TLS charge descriptions/LTO list, this will be provided when there are more entries to include.
-- Matched exactly, both sides cleaned the same way (punctuation and the bill's trailing '*' ignored).
-- distinct: some entries differ only by punctuation ('..., 1ST QTR MILE' and '... 1ST QTR MILE')
-- and become the same once cleaned; without it those bill lines would be counted twice.
lto_list as (
    select distinct
        upper({{ clean_text('charge_description', strip_punctuation=true) }}) as charge_description,
        'time_limited_services'::text as service_category_code,
        sub_category_code
    from {{ ref('telus_tls_charge_descriptions') }}
),

-- ============================================================
-- 1. Exclusions: the lines that are kept
-- ============================================================

-- Descriptions on the exclusion list, checked once per distinct description (not per line).
-- telus_excluded_details entries are LIKE patterns ('%' = anything, e.g. the amount
-- at the end of a late payment charge).
excluded_descriptions as (
    select distinct descriptions.description
    from (select distinct source_service_description as description from source) descriptions
    join telus_excluded_details excluded on {{ text_key('descriptions.description') }} like excluded.detail_key
),

filtered as (
    select
        *,
        -- Cleaned once per row for the hardware check below
        {{ text_key('source_service_description') }} as description_key
    from source
    where
        month_start is not null

        -- Drop excluded sections (eg: carry-forward balance)
        and coalesce(statement_section, '') not in (
            select statement_section from telus_excluded_sections
        )

        -- Drop tax, late payment charges and other explicitly excluded line items
        and (
            source_service_description is null
            or source_service_description not in (select description from excluded_descriptions)
        )

        -- Category exclusions apply even to hardware descriptions and source_id 164.
        and coalesce(statement_category, '') not in (
            select statement_category from telus_excluded_categories
        )
),

-- ============================================================
-- 2. Hardware (used only when no pricebook matched, before the old rule)
--    a. source_id 164                         -> cellular hardware
--    b. hardware description on a Wireless line -> cellular hardware
--    c. hardware description on any other line  -> ancillary hardware
-- ============================================================

-- Descriptions on the hardware list, checked once per distinct description (not per line).
-- telus_hardware_details entries are LIKE patterns ('%' = variable suffix).
hardware_descriptions as (
    select distinct descriptions.description
    from (select distinct source_service_description as description from filtered) descriptions
    join telus_hardware_details h on {{ text_key('descriptions.description') }} like h.detail_key
),

-- Descriptions on the Non-NGTA list, checked once per distinct description (not per line).
non_ngta_descriptions as (
    select distinct descriptions.description
    from (select distinct source_service_description as description from filtered) descriptions
    join telus_non_ngta_details non_ngta on {{ text_key('descriptions.description') }} like non_ngta.detail_key
),

-- ============================================================
-- 3. The line's pricebook service ID: the first of these found in the pricebook
--    a. a code written in the description; when there are several, the longest
--    b. the plan name, from the plan name list (GoBC V&D ULNA 5GB -> XPULNA5GB)
--    c. the whole cleaned description (TLS IDs are names)
-- ============================================================

code_matches as (
    select distinct on (codes.service_ids)
        codes.service_ids,
        pricebook.service_id
    from (select distinct service_ids from filtered) codes
    cross join unnest(codes.service_ids) as code
    join pricebook_ids pricebook on pricebook.service_id = code
    order by codes.service_ids, length(code) desc, code
),

-- When more than one plan name pattern fits, the longest pattern wins.
plan_name_matches as (
    select distinct on (descriptions.description)
        descriptions.description,
        plan_name.service_id
    from (select distinct source_service_description as description from filtered) descriptions
    join plan_names plan_name on {{ text_key('descriptions.description') }} like plan_name.pattern
    order by descriptions.description, length(plan_name.pattern) desc, plan_name.pattern
),

spend_with_service_id as (
    select
        spend.*,
        case
            when spend.source_service_id = '164' then 'cellular_hardware'
            when hardware.description is not null and spend.source_service_family = 'wireless' then 'cellular_hardware'
            when hardware.description is not null then 'ancillary_hardware'
        end as hardware_category_code,
        coalesce(code_match.service_id, plan_match.service_id, description_match.service_id) as pricebook_service_id
    from filtered spend
    left join hardware_descriptions hardware
        on hardware.description = spend.source_service_description
    left join code_matches code_match
        on code_match.service_ids = spend.service_ids
    left join plan_name_matches plan_name_match
        on plan_name_match.description = spend.source_service_description
    left join pricebook_ids plan_match
        on plan_match.service_id = plan_name_match.service_id
    left join pricebook_ids description_match
        on description_match.service_id = spend.cleaned_description
),

-- ============================================================
-- 4. The line's category. Descriptions on the unknown list are always unknown.
--    Then TLS: the TLS pricebook, then the LTO list.
--    Then the other pricebooks: by service ID, then by rate plan / service / description.
--    No pricebook match: hardware (step 2), then the old rule (Wireless -> Cellular,
--    then the source_id's category). Old-rule lines on the usage or one-time charge
--    list get the Usage or One Time Charge sub-category of that category.
-- ============================================================

categorised_spend as (
    select
        spend.*,
        case
            when unknown_detail.detail_key is not null then 'unknown'
            when pricebook.service_category_code = 'time_limited_services' then pricebook.service_category_code
            when lto.service_category_code is not null then lto.service_category_code
            when pricebook.service_category_code is not null then pricebook.service_category_code
            when pricebook_name.service_category_code is not null then pricebook_name.service_category_code

            -- No pricebook match: hardware, then the old rule
            when spend.hardware_category_code is not null then spend.hardware_category_code
            when spend.source_service_family = 'wireless' then 'cellular'
            when old_rule.service_category_code is not null then old_rule.service_category_code
            -- === TEMPORARY (TODO remove): PHSA Other -> Data, until TELUS confirms the classification ===
            when spend.organization_name = 'PHSA' then 'data'
            else 'unknown'
        end as lookup_code,
        -- Same steps as lookup_code above. TLS lines get their TLS sub-category; lines that
        -- fall back to the old rule get Usage or One Time Charge when they are on that list.
        case
            when unknown_detail.detail_key is not null then null
            when pricebook.service_category_code = 'time_limited_services' then pricebook.sub_category_code
            when lto.service_category_code is not null then lto.sub_category_code
            when pricebook.service_category_code is not null then null
            when pricebook_name.service_category_code is not null then null
            when spend.hardware_category_code is not null then null

            -- Old rule: usage list
            when usage_detail.detail_key is not null then
                case
                    when spend.source_service_family = 'wireless' then 'cellular_usage'
                    when old_rule.service_category_code = 'voice' then 'voice_usage'
                    when old_rule.service_category_code = 'data' then 'data_usage'
                    when old_rule.service_category_code = 'cellular' then 'cellular_usage'
                end

            -- Old rule: one-time charge list
            when one_time_charge_detail.detail_key is not null then
                case
                    when spend.source_service_family = 'wireless' then 'cellular_one_time_charge'
                    when old_rule.service_category_code = 'voice' then 'voice_one_time_charge'
                    when old_rule.service_category_code = 'data' then 'data_one_time_charge'
                    when old_rule.service_category_code = 'cellular' then 'cellular_one_time_charge'
                end
        end as sub_category_code,
        -- Lines on the analysts' Non-NGTA list. Not used further down yet.
        case when non_ngta.description is not null then 'non_ngta' else 'ngta' end as contract_type
    from spend_with_service_id spend
    left join telus_unknown_details unknown_detail on unknown_detail.detail_key = spend.description_key
    left join telus_usage_details usage_detail on usage_detail.detail_key = spend.description_key
    left join telus_one_time_charge_details one_time_charge_detail on one_time_charge_detail.detail_key = spend.description_key
    left join non_ngta_descriptions non_ngta on non_ngta.description = spend.source_service_description
    left join pricebook_ids pricebook on pricebook.service_id = spend.pricebook_service_id
    left join lto_list lto on lto.charge_description = spend.cleaned_description
    left join pricebook_names pricebook_name on pricebook_name.name = spend.cleaned_description
    left join source_id_categories old_rule on old_rule.code = spend.source_service_id
)

select
    vendor,
    source_system,
    source_table,
    raw_id,
    month_start,
    sheet_name,
    organization_name,
    sub_organization_name,
    lookup_code,
    sub_category_code,
    contract_type,
    spend_amount
from categorised_spend
