-- OpenStates raw bills do not include nested sponsorship arrays in the current load.
-- Returns empty result set; federal sponsorships come from stg_congress__bill_sponsorships.
select
    null::varchar   as bill_id,
    null::varchar   as sponsor_name,
    null::varchar   as entity_type,
    null::boolean   as is_primary,
    null::varchar   as classification,
    null::varchar   as openstates_person_id,
    null::timestamp as load_at
where false
