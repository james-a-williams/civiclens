select
    bioguideid                                  as bioguide_id,
    name                                        as member_name,
    partyname                                   as party,
    state,
    district,
    -- terms.item[0].startYear is the first year the member took office.
    -- Derive the congress number (111 = 2009, 112 = 2011, …).
    -- Members who started before the 111th Congress (2009) get null.
    iff(
        terms:item[0]:startYear::int >= 2009,
        111 + floor((terms:item[0]:startYear::int - 2009) / 2)::int,
        null
    )                                           as latest_congress,
    iff(
        terms:item[0]:chamber::string ilike '%senate%',
        'senate', 'house'
    )                                           as chamber,
    -- FEC candidate ID matched separately via stg_fec__candidates on name+state
    null::varchar                               as fec_candidate_id,
    updatedate::date                            as updated_at
from {{ source('raw', 'members') }}
where bioguideid is not null
