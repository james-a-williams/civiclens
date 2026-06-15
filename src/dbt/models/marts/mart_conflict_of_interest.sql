{# Two-factor conflict of interest score for elected federal officials.

   Factor 1 — Funding exposure (0–100):
     pac_pct_of_total: percentage of fundraising from PACs and political committees.

   Factor 2 — Vote alignment (0–1):
     For each industry sector a member oversees via committee assignments,
     average the fraction of passage votes they cast "yes" on industry-relevant
     bills. Averaged across their committee industries.
     Members with no vote data get a neutral alignment of 0.5.

   Final score = funding_exposure × vote_alignment

   Risk tiers (post-multiplication, scores are compressed vs. raw PAC%):
     High   (>=40): high PAC dependency AND votes consistently with funders
     Medium (>=15): elevated on one or both dimensions
     Low    (<15):  low PAC dependency or voting against industry interests

   Evidence description: plain-language summary shown in the UI. #}

with finance as (
    select
        member_key,
        cycle,
        total_receipts,
        pac_contributions,
        individual_itemized_contributions,
        individual_unitemized_contributions,
        party_contributions,
        candidate_self_funding,
        pac_pct_of_total
    from {{ ref('fct_member_finance') }}
    where total_receipts > 0
),

committee_context as (
    select
        member_key,
        listagg(distinct committee_name, ' · ')
            within group (order by committee_name)              as committees_served,
        listagg(distinct industry_category, ' · ')
            within group (order by industry_category)           as regulated_industries
    from {{ ref('fct_committee_memberships') }}
    group by member_key
),

-- Average vote alignment across the member's committee industry sectors.
-- Only counts sectors where the member has cast at least one relevant vote.
member_vote_alignment as (
    select
        va.member_key,
        avg(va.vote_alignment_score)                            as avg_vote_alignment,
        sum(va.total_passage_votes)                             as total_relevant_votes,
        listagg(
            va.industry_category || ': '
                || va.yes_votes::string || '/' || va.total_passage_votes::string
                || ' yes (' || round(va.vote_alignment_score * 100, 1)::string || '%)',
            ' | '
        ) within group (order by va.industry_category)         as vote_alignment_detail
    from {{ ref('fct_vote_alignment') }} va
    -- restrict to industries the member actually oversees
    inner join {{ ref('fct_committee_memberships') }} cm
        on  cm.member_key        = va.member_key
        and cm.industry_category = va.industry_category
    group by va.member_key
),

scored as (
    select
        f.member_key,
        f.cycle,
        f.total_receipts,
        f.pac_contributions,
        f.individual_itemized_contributions,
        f.individual_unitemized_contributions,
        f.party_contributions,
        f.candidate_self_funding,
        f.pac_pct_of_total                                      as funding_exposure_score,
        -- Neutral alignment (0.5) when no vote data is available
        coalesce(va.avg_vote_alignment, 0.5)                    as vote_alignment,
        -- Two-factor COI score: funding × alignment, rescaled to 0–100
        round(f.pac_pct_of_total * coalesce(va.avg_vote_alignment, 0.5), 2)
                                                                as coi_score,
        case
            when round(f.pac_pct_of_total * coalesce(va.avg_vote_alignment, 0.5), 2) >= 40 then 'High'
            when round(f.pac_pct_of_total * coalesce(va.avg_vote_alignment, 0.5), 2) >= 15 then 'Medium'
            else 'Low'
        end                                                     as risk_level,
        va.total_relevant_votes,
        va.vote_alignment_detail,
        cc.committees_served,
        cc.regulated_industries,
        'Received $' || to_varchar(round(f.pac_contributions, 0), '999,999,999')
            || ' from PACs ('
            || to_varchar(round(f.pac_pct_of_total, 1)) || '% of $'
            || to_varchar(round(f.total_receipts, 0), '999,999,999')
            || ' raised in ' || f.cycle::string || '). '
            || iff(
                va.avg_vote_alignment is not null,
                'Voted with industry interests '
                    || to_varchar(round(va.avg_vote_alignment * 100, 1))
                    || '% of the time on relevant bills. ',
                'No roll-call vote data available for alignment calculation. '
            )
            || iff(
                cc.committees_served is not null,
                'Sits on: ' || cc.committees_served || '. '
                    || 'These committees oversee: ' || cc.regulated_industries || '.',
                'No committee assignment data available yet.'
            )                                                   as evidence_description
    from finance f
    left join committee_context cc  on cc.member_key = f.member_key
    left join member_vote_alignment va on va.member_key = f.member_key
)

select
    member_key,
    cycle,
    coi_score,
    funding_exposure_score,
    vote_alignment,
    risk_level,
    total_relevant_votes,
    vote_alignment_detail,
    total_receipts,
    pac_contributions,
    individual_itemized_contributions,
    individual_unitemized_contributions,
    party_contributions,
    candidate_self_funding,
    committees_served,
    regulated_industries,
    evidence_description
from scored
