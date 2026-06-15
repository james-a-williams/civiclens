{{
    config(materialized='view')
}}

{# PAC and organizational contributions to matched FEC candidates.
   Loaded by civiclens-load --source fec-pac (FEC Schedule A, non-individual,
   top 100 by amount per candidate per cycle).

   Aggregates multiple transactions from the same contributor into one row and
   classifies each contributor into an industry category using keyword matching
   on the contributor's registered name (pac_industry_keywords seed). #}

with raw as (
    select
        candidate_id,
        contributor_name,
        contributor_id,
        entity_type,
        contribution_receipt_amount::decimal(18, 2) as contribution_amount,
        cycle::int                                  as cycle,
        load_at::timestamp_tz                       as load_at
    from {{ source('raw', 'fec_pac_contributions') }}
    where candidate_id is not null
      and contributor_name is not null
      and contribution_receipt_amount > 0
      -- Keep PAC and organizational donors only; COM/CCM are inter-committee
      -- transfers (joint fundraising funds, party transfers) — not industry donors
      and entity_type in ('PAC', 'ORG')
),

-- Aggregate multiple transactions from the same contributor to the same candidate
aggregated as (
    select
        candidate_id,
        contributor_name,
        contributor_id,
        entity_type,
        sum(contribution_amount) as total_contributed,
        cycle,
        max(load_at)             as load_at
    from raw
    group by candidate_id, contributor_name, contributor_id, entity_type, cycle
)

select
    a.candidate_id,
    a.contributor_name,
    a.contributor_id,
    a.entity_type,
    a.total_contributed,
    a.cycle,
    -- Best-match industry via contributor name keyword lookup (first match wins)
    min(k.industry_category) as industry_category,
    a.load_at
from aggregated a
left join {{ ref('pac_industry_keywords') }} k
    on lower(a.contributor_name) ilike '%' || lower(k.keyword) || '%'
group by
    a.candidate_id, a.contributor_name, a.contributor_id,
    a.entity_type, a.total_contributed, a.cycle, a.load_at
