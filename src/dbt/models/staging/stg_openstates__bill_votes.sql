-- OpenStates raw bills do not include nested vote arrays in the current load.
-- Returns empty result set; federal votes come from stg_congress__house/senate_votes.
select
    null::varchar   as bill_id,
    null::varchar   as vote_event_id,
    null::varchar   as motion_text,
    null::varchar   as result,
    null::date      as vote_date,
    null::varchar   as voter_name,
    null::varchar   as openstates_person_id,
    null::varchar   as vote_option,
    null::timestamp as load_at
where false
