{# Conflict of interest score for elected federal officials.

   COI Score (0–100): percentage of total fundraising that came from PACs and
   organizational donors whose industry overlaps with the member's committee
   jurisdictions. Higher = more sector-specific PAC dependency.

   Industry classification: contributor names are keyword-matched against the
   pac_industry_keywords seed (approximate — covers ~30-50% of PAC donations by
   name recognition). The score reflects only classifiable overlap donations;
   unclassified PAC contributions appear in total_pac_contributions but not in
   the overlap score.

   Risk tiers:
     High   (>=8):  significant sector-specific PAC overlap
     Medium (>=3):  moderate sector-specific PAC dependency
     Low    (<3):   low or undetected overlap

   When fec_pac_contributions is not yet loaded, coi_score falls back to 0
   with an evidence note prompting the data load. #}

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
            within group (order by committee_name)                  as committees_served,
        listagg(distinct industry_category, ' · ')
            within group (order by industry_category)               as regulated_industries
    from {{ ref('fct_committee_memberships') }}
    where industry_category is not null
    group by member_key
),

-- Industry set per member: one row per (member_key, industry_category) for JOIN
member_industries as (
    select distinct member_key, industry_category
    from {{ ref('fct_committee_memberships') }}
    where industry_category is not null
),

-- PAC contributions aggregated by (candidate → member, industry, cycle)
pac_by_industry as (
    select
        m.member_key,
        p.cycle,
        p.industry_category,
        sum(p.total_contributed)                                    as sector_pac_total,
        listagg(
            p.contributor_name || ' ($' ||
            to_varchar(round(p.total_contributed, 0), '999,999,999') || ')',
            ', '
        ) within group (order by p.total_contributed desc)         as contributor_list
    from {{ ref('stg_fec__pac_contributions') }} p
    join {{ ref('dim_members') }} m on m.fec_candidate_id = p.candidate_id
    where p.industry_category is not null
    group by m.member_key, p.cycle, p.industry_category
),

-- Keep only PAC contributions where donor industry matches a committee jurisdiction.
-- Use substring matching so broader committee categories (e.g. "Energy / Utilities /
-- Telecom / Pharma") correctly match narrower PAC categories (e.g. "Energy / Utilities").
overlap_pac as (
    select
        pb.member_key,
        pb.cycle,
        sum(pb.sector_pac_total)                                    as overlap_pac_total,
        listagg(
            pb.industry_category || ': ' || pb.contributor_list,
            ' | '
        ) within group (order by pb.sector_pac_total desc)         as overlap_detail
    from pac_by_industry pb
    join member_industries mi
        on mi.member_key = pb.member_key
       and (
           mi.industry_category = pb.industry_category
           -- Broader committee category contains narrower PAC category
           or mi.industry_category ilike '%' || pb.industry_category || '%'
       )
    group by pb.member_key, pb.cycle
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
        coalesce(o.overlap_pac_total, 0)                            as overlap_pac_total,
        round(
            div0(coalesce(o.overlap_pac_total, 0), f.total_receipts) * 100,
            1
        )                                                           as coi_score,
        case
            when round(div0(coalesce(o.overlap_pac_total, 0), f.total_receipts) * 100, 1) >= 8
                then 'High'
            when round(div0(coalesce(o.overlap_pac_total, 0), f.total_receipts) * 100, 1) >= 3
                then 'Medium'
            else 'Low'
        end                                                         as risk_level,
        cc.committees_served,
        cc.regulated_industries,
        -- Plain-language evidence summary
        iff(
            o.overlap_pac_total is null,
            -- Data not yet loaded
            'Received $' || to_varchar(round(f.pac_contributions, 0), '999,999,999')
                || ' total from PACs in ' || f.cycle::string || '. '
                || 'Run civiclens-load --source fec-pac to compute sector-specific overlap scores. '
                || iff(
                    cc.committees_served is not null,
                    'Committees: ' || cc.committees_served || '.',
                    'No committee assignment data available yet.'
                ),
            -- Overlap data available
            'Received $' || to_varchar(round(o.overlap_pac_total, 0), '999,999,999')
                || ' from PACs in industries matching committee jurisdictions ('
                || round(div0(o.overlap_pac_total, f.total_receipts) * 100, 1)::string
                || '% of $' || to_varchar(round(f.total_receipts, 0), '999,999,999')
                || ' raised in ' || f.cycle::string || '). '
                || iff(
                    cc.committees_served is not null,
                    'Committees: ' || cc.committees_served || '. '
                        || 'Regulated industries: ' || cc.regulated_industries || '. ',
                    'No committee assignment data. '
                )
                || 'Key sector donors: ' || o.overlap_detail || '.'
        )                                                           as evidence_description
    from finance f
    left join committee_context cc on cc.member_key = f.member_key
    left join overlap_pac o
        on o.member_key = f.member_key and o.cycle = f.cycle
)

select
    member_key,
    cycle,
    coi_score,
    risk_level,
    total_receipts,
    pac_contributions,
    individual_itemized_contributions,
    individual_unitemized_contributions,
    party_contributions,
    candidate_self_funding,
    overlap_pac_total,
    committees_served,
    regulated_industries,
    evidence_description,
    -- Structured donor breakdown for the COI rankings detail panel:
    -- format: "Industry: Donor1 ($X), Donor2 ($Y) | Industry2: ..."
    iff(coi_score > 0, (
        select listagg(
            pb2.industry_category || ': ' || pb2.contributor_list,
            ' | '
        ) within group (order by pb2.sector_pac_total desc)
        from pac_by_industry pb2
        join member_industries mi2
            on mi2.member_key = scored.member_key
           and (
               mi2.industry_category = pb2.industry_category
               or mi2.industry_category ilike '%' || pb2.industry_category || '%'
           )
        where pb2.member_key = scored.member_key
          and pb2.cycle = scored.cycle
    ), null)                                                        as overlap_detail
from scored
