{{
    config(materialized='table')
}}

{# For each (member, industry_category): what fraction of their passage votes
   on industry-relevant bills were "yes"?

   Covers federal roll-call votes only (house + senate XML sources).
   "yes" on a passage motion = aligned with the industry that sponsored the bill.

   Join path:
     vote → legis_num (normalized) → bill_sponsorships.policy_area
           → bill_policy_area_industry_map.industry_category
     vote → member identifier → dim_members.member_key
#}

with bill_industries as (
    select distinct
        s.congress,
        -- Normalize "H.R. 1234" → "HR 1234" to match vote legis_num format
        regexp_replace(
            upper(trim(replace(s.bill_type, '.', ''))) || ' ' || s.bill_number,
            '\\s+', ' '
        )                                       as bill_identifier,
        pm.industry_category
    from {{ ref('stg_congress__bill_sponsorships') }} s
    join {{ ref('bill_policy_area_industry_map') }} pm
        on s.policy_area = pm.policy_area
    where s.policy_area is not null
),

house_votes_flat as (
    select
        v.congress,
        v.bioguide_id,
        regexp_replace(
            upper(trim(replace(v.legis_num, '.', ''))),
            '\\s+', ' '
        )                                       as bill_identifier,
        v.vote_option,
        v.vote_date::date                       as vote_date
    from {{ ref('stg_congress__house_votes') }} v
    where v.bioguide_id is not null
      and v.legis_num is not null
      -- restrict to final passage votes only
      and lower(v.vote_question) ilike '%passage%'
),

senate_votes_flat as (
    select
        v.congress,
        -- "Last, First" → extract last name for the join below
        trim(split_part(v.voter_name, ',', 1))  as last_name,
        v.state,
        regexp_replace(
            upper(trim(replace(v.legis_num, '.', ''))),
            '\\s+', ' '
        )                                       as bill_identifier,
        v.vote_option,
        v.vote_date::date                       as vote_date
    from {{ ref('stg_congress__senate_votes') }} v
    where v.voter_name is not null
      and v.legis_num is not null
      and lower(v.vote_question) ilike '%passage%'
),

house_member_votes as (
    select
        m.member_key,
        bi.industry_category,
        v.vote_option,
        v.vote_date
    from house_votes_flat v
    join bill_industries bi
        on  bi.congress       = v.congress
        and bi.bill_identifier = v.bill_identifier
    join {{ ref('dim_members') }} m
        on m.bioguide_id = v.bioguide_id
),

senate_member_votes as (
    select
        m.member_key,
        bi.industry_category,
        v.vote_option,
        v.vote_date
    from senate_votes_flat v
    join bill_industries bi
        on  bi.congress       = v.congress
        and bi.bill_identifier = v.bill_identifier
    -- last_name match: dim_members.name is "First Last"; extract last name
    join {{ ref('dim_members') }} m
        on  m.chamber = 'senate'
        and upper(m.state) = upper(v.state)
        and upper(trim(split_part(m.name, ' ', -1))) = upper(v.last_name)
),

all_votes as (
    select * from house_member_votes
    union all
    select * from senate_member_votes
)

select
    member_key,
    industry_category,
    count(*)                                        as total_passage_votes,
    sum(iff(vote_option = 'yes', 1, 0))             as yes_votes,
    div0(
        sum(iff(vote_option = 'yes', 1, 0)),
        count(*)
    )                                               as vote_alignment_score
from all_votes
group by member_key, industry_category
