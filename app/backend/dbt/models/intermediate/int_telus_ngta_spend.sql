{{ config(materialized='view') }}

-- Gives each TELUS spend line a category, so int_service_spend_line_items stays vendor-agnostic:
--   0. Non-NGTA lines are not counted towards any service tower: no category. They are
--      reported under their contract type (contract_type = 'non_ngta') instead.
--   1. the pricebooks and the LTO list
--   2. hardware
--   3. the usage and one-time charge lists: the category from the source rule
--      (Wireless -> Cellular, then the source_id's category), the sub-category from the list
--   4. anything left is unknown (the unknown list, and lines nothing matched)
--
-- FALLBACK OFF (temporary): the old source rule is used only for lines on the usage and
-- one-time charge lists. For every other line it is switched off, so lines that no pricebook
-- or list matches are unknown. The switched-off lines are marked "FALLBACK OFF" below.

-- TELUS lines with their line type (int_telus_ngta_line_types). Excluded lines
-- (balance forward, payments, taxes, ...) are not spend and are left out here.
with spend_lines as (
    select * from {{ ref('int_telus_ngta_line_types') }}
    where not is_excluded
),

-- TELUS's own service codes and their category, for the source rule (step 3).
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

-- TLS charge descriptions (the LTO list) and their TLS sub-category. More entries are added as TELUS provides them.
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
-- 1. The line's pricebook service ID: the first of these found in the pricebook
--    a. a code written in the description; when there are several, the longest
--    b. the plan name, from the plan name list (GoBC V&D ULNA 5GB -> XPULNA5GB)
--    c. the whole cleaned description (TLS IDs are names)
-- ============================================================

code_matches as (
    select distinct on (codes.service_ids)
        codes.service_ids,
        pricebook.service_id
    from (select distinct service_ids from spend_lines) codes
    cross join unnest(codes.service_ids) as code
    join pricebook_ids pricebook on pricebook.service_id = code
    order by codes.service_ids, length(code) desc, code
),

-- When more than one plan name pattern fits, the longest pattern wins.
plan_name_matches as (
    select distinct on (descriptions.description)
        descriptions.description,
        plan_name.service_id
    from (select distinct source_service_description as description from spend_lines) descriptions
    join plan_names plan_name on {{ text_key('descriptions.description') }} like plan_name.pattern
    order by descriptions.description, length(plan_name.pattern) desc, plan_name.pattern
),

spend_with_service_id as (
    select
        spend.*,
        -- Hardware lines (source_id 164 or on the hardware list), used in step 2 only when
        -- no pricebook matched: source_id 164 or a Wireless line is cellular hardware,
        -- any other line is ancillary hardware.
        case
            when spend.line_type = 'hardware' and spend.source_service_id = '164' then 'cellular_hardware'
            when spend.line_type = 'hardware' and spend.source_service_family = 'wireless' then 'cellular_hardware'
            when spend.line_type = 'hardware' then 'ancillary_hardware'
        end as hardware_category_code,
        coalesce(code_match.service_id, plan_match.service_id, description_match.service_id) as pricebook_service_id
    from spend_lines spend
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
-- 2. The line's category, first match wins:
--    0. Non-NGTA lines: no category, whatever else matches
--    a. TLS: the TLS pricebook, then the LTO list
--    b. the other pricebooks: by service ID, then by rate plan / service / description
--    c. hardware
--    d. usage and one-time charge lists: the source rule's category (Wireless -> Cellular,
--       then the source_id's category) with the list's Usage or One Time Charge sub-category
--    e. the unknown list, and anything left: unknown
-- ============================================================

categorised_spend as (
    select
        spend.*,
        case
            -- Non-NGTA lines don't count towards any service tower
            when spend.contract_type = 'non_ngta' then null

            when pricebook.service_category_code = 'time_limited_services' then pricebook.service_category_code
            when lto.service_category_code is not null then lto.service_category_code
            when pricebook.service_category_code is not null then pricebook.service_category_code
            when pricebook_name.service_category_code is not null then pricebook_name.service_category_code

            when spend.hardware_category_code is not null then spend.hardware_category_code

            -- Usage and one-time charge lists: the source rule's category
            when spend.line_type in ('usage', 'one_time_charge') and spend.source_service_family = 'wireless' then 'cellular'
            when spend.line_type in ('usage', 'one_time_charge') and source_rule.service_category_code is not null
                then source_rule.service_category_code

            -- FALLBACK OFF: the source rule for every other line
            -- when spend.source_service_family = 'wireless' then 'cellular'
            -- when source_rule.service_category_code is not null then source_rule.service_category_code
            -- === TEMPORARY (TODO remove): PHSA Other -> Data, until TELUS confirms the classification ===
            -- when spend.organization_name = 'PHSA' then 'data'

            -- The unknown list, and anything left
            else 'unknown'
        end as lookup_code,
        -- Same steps as lookup_code above. TLS lines get their TLS sub-category; lines on the
        -- usage or one-time charge list get the Usage or One Time Charge sub-category of the
        -- source rule's category.
        case
            when spend.contract_type = 'non_ngta' then null
            when pricebook.service_category_code = 'time_limited_services' then pricebook.sub_category_code
            when lto.service_category_code is not null then lto.sub_category_code
            when pricebook.service_category_code is not null then null
            when pricebook_name.service_category_code is not null then null
            when spend.hardware_category_code is not null then null

            when spend.line_type = 'usage' then
                case
                    when spend.source_service_family = 'wireless' then 'cellular_usage'
                    when source_rule.service_category_code = 'voice' then 'voice_usage'
                    when source_rule.service_category_code = 'data' then 'data_usage'
                    when source_rule.service_category_code = 'cellular' then 'cellular_usage'
                end

            when spend.line_type = 'one_time_charge' then
                case
                    when spend.source_service_family = 'wireless' then 'cellular_one_time_charge'
                    when source_rule.service_category_code = 'voice' then 'voice_one_time_charge'
                    when source_rule.service_category_code = 'data' then 'data_one_time_charge'
                    when source_rule.service_category_code = 'cellular' then 'cellular_one_time_charge'
                end
        end as sub_category_code,
        -- Which of the steps in lookup_code above decided the category, for reporting.
        case
            when spend.contract_type = 'non_ngta' then 'non_ngta_list'
            when pricebook.service_category_code = 'time_limited_services' then 'tls_pricebook'
            when lto.service_category_code is not null then 'lto_list'
            when pricebook.service_category_code is not null then 'pricebook_service_id'
            when pricebook_name.service_category_code is not null then 'pricebook_name'
            -- source_id 164 or on the hardware list
            when spend.hardware_category_code is not null then 'hardware'
            when spend.line_type = 'usage'
                and (spend.source_service_family = 'wireless' or source_rule.service_category_code is not null)
                then 'usage_list'
            when spend.line_type = 'one_time_charge'
                and (spend.source_service_family = 'wireless' or source_rule.service_category_code is not null)
                then 'one_time_charge_list'
            when spend.line_type = 'unknown' then 'unknown_list'
            else 'no_match'
        end as category_rule
    from spend_with_service_id spend
    left join pricebook_ids pricebook on pricebook.service_id = spend.pricebook_service_id
    left join lto_list lto on lto.charge_description = spend.cleaned_description
    left join pricebook_names pricebook_name on pricebook_name.name = spend.cleaned_description
    left join source_id_categories source_rule on source_rule.code = spend.source_service_id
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
    line_type,
    category_rule,
    contract_type,
    spend_amount
from categorised_spend
