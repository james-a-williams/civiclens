import argparse
import logging
import time
from datetime import datetime, timezone

import pandas as pd
from dotenv import load_dotenv
from snowflake.connector.pandas_tools import write_pandas

from .census import CensusConnector
from .congress_api import CongressAPIConnector
from .fec import FECConnector
from .ny_boe import NYBOEConnector
from .nyc_cfb import NYCCFBConnector
from .openstates import OpenStatesConnector
from .snowflake_client import get_raw_connection

logger = logging.getLogger(__name__)


def load_table(conn, records: list[dict], table_name: str, overwrite: bool = False) -> None:
    if not records:
        logger.warning("load_table: no records for %s, skipping", table_name)
        return
    df = pd.DataFrame(records)
    df["load_at"] = datetime.now(timezone.utc)
    df.columns = df.columns.str.upper().str.replace(" ", "_")
    df = df.loc[:, df.columns.notna()]  # drop phantom columns from trailing CSV commas
    write_pandas(
        conn, df, table_name.upper(),
        auto_create_table=True, overwrite=overwrite, use_logical_type=True,
    )
    logger.info(
        "load_table: %s %d rows → %s",
        "overwrote" if overwrite else "appended",
        len(df), table_name,
    )


def load_connector_data(
    conn, tables: dict[str, list[dict]], overwrite: bool = False
) -> None:
    for table_name, records in tables.items():
        load_table(conn, records, table_name, overwrite=overwrite)


CONNECTORS = [
    (CongressAPIConnector, "CONGRESS_API_KEY"),
    (FECConnector, "FEC_API_KEY"),
    (OpenStatesConnector, "OPENSTATES_API_KEY"),
    (CensusConnector, "CENSUS_API_KEY"),
    (NYBOEConnector, ""),
    (NYCCFBConnector, ""),
]

FEC_PAC_CYCLE = 2024


def load_fec_pac_contributions(conn, cycle: int = FEC_PAC_CYCLE) -> None:
    """Fetch top PAC contributions for every matched FEC candidate and load to Snowflake.

    Looks up each candidate's principal campaign committee_id from raw.candidates,
    then queries Schedule A receipts by committee_id (the correct receiving-side filter).
    Stores candidate_id alongside each record for the dbt join to dim_members.
    """
    from .snowflake_client import get_marts_connection

    marts_conn = get_marts_connection()
    try:
        cur = marts_conn.cursor()
        cur.execute(
            "select distinct fec_candidate_id from dim_members where fec_candidate_id is not null"
        )
        candidate_ids = [r[0] for r in cur.fetchall()]
    finally:
        marts_conn.close()

    # Look up principal committee IDs from raw candidates table
    raw_cur = conn.cursor()
    placeholders = ",".join(["%s"] * len(candidate_ids))
    raw_cur.execute(
        "select candidate_id, principal_committees[0]:committee_id::string "
        f"from candidates where candidate_id in ({placeholders})",
        candidate_ids,
    )
    committee_map: dict[str, str] = {}
    for cid, cmid in raw_cur.fetchall():
        if cmid:
            committee_map[cid] = cmid

    n = len(committee_map)
    logger.info("fec-pac: fetching contributions for %d candidates cycle=%d", n, cycle)
    connector = FECConnector()
    all_records: list[dict] = []
    for i, (cid, cmid) in enumerate(committee_map.items(), 1):
        try:
            records = connector.get_pac_contributions(cid, cmid, cycle=cycle)
            all_records.extend(records)
            if i % 50 == 0:
                logger.info("fec-pac: %d/%d done (%d records)", i, n, len(all_records))
        except Exception as exc:
            logger.warning("fec-pac: skipping %s — %s", cid, exc)
        time.sleep(1)  # stay under FEC API burst limit (~60 req/min for API keys)

    logger.info("fec-pac: total %d PAC contribution records", len(all_records))
    load_table(conn, all_records, "fec_pac_contributions", overwrite=True)


def load_all() -> None:
    parser = argparse.ArgumentParser(description="Load CivicLens raw data into Snowflake")
    parser.add_argument(
        "--source",
        metavar="NAME",
        help=(
            "Run only this source (e.g. census, fec, fec-pac). "
            "fec-pac fetches Schedule A PAC contributions for matched candidates. "
            "Omit to run all standard sources."
        ),
    )
    parser.add_argument(
        "--full-refresh",
        action="store_true",
        help="Truncate each table before writing (use for clean re-sync of current data).",
    )
    args = parser.parse_args()

    load_dotenv()
    conn = get_raw_connection()
    try:
        if args.source == "fec-pac":
            load_fec_pac_contributions(conn)
            return

        for connector_cls, _ in CONNECTORS:
            name = connector_cls.SOURCE_NAME
            if args.source and name != args.source:
                continue
            logger.info("load_all: starting %s", name)
            connector = connector_cls()
            tables = connector.fetch_all()
            counts = {t: len(r) for t, r in tables.items()}
            logger.info("load_all: %s tables=%s", name, counts)
            load_connector_data(conn, tables, overwrite=args.full_refresh)
            logger.info("load_all: finished %s", name)

        if not args.source:
            load_fec_pac_contributions(conn)
    finally:
        conn.close()
