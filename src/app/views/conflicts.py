import re

import pandas as pd
import streamlit as st
from api_client import get, to_float

st.title("Conflicts of Interest")
st.caption(
    "Federal officials ranked by sector-specific PAC funding that overlaps with their "
    "committee oversight duties. Score = sector PAC money ÷ total raised."
)

# ── Filters ────────────────────────────────────────────────────────────────────

col1, col2, col3 = st.columns([1, 1, 2])
with col1:
    chamber_sel = st.selectbox("Chamber", ["All", "House", "Senate"])
with col2:
    risk_sel = st.selectbox("Risk level", ["All", "High", "Medium", "Low"])

chamber_param = chamber_sel.lower() if chamber_sel != "All" else None
risk_param = risk_sel if risk_sel != "All" else None

# ── Fetch ──────────────────────────────────────────────────────────────────────

data = get("/conflicts", chamber=chamber_param, risk=risk_param, limit=200)
results = data.get("results", [])

if not results:
    st.info("No conflicts found matching these filters.")
    st.stop()

with col3:
    st.caption(f"Showing {len(results)} official{'s' if len(results) != 1 else ''}")

# ── Build display table ────────────────────────────────────────────────────────

RISK_ICON = {"High": "🔴", "Medium": "🟡", "Low": "🟢"}

def _short_committees(text: str | None) -> str:
    if not text:
        return ""
    # Strip "House/Senate Committee on " prefix and truncate
    parts = [re.sub(r"^(House|Senate) Committee on ", "", c.strip())
             for c in text.split("·")]
    joined = " · ".join(parts)
    return joined[:70] + "…" if len(joined) > 70 else joined


def _top_donors_preview(overlap_detail: str | None, n: int = 2) -> str:
    """Extract first n donor names across all sectors from overlap_detail."""
    if not overlap_detail:
        return ""
    names = []
    for sector_block in overlap_detail.split(" | "):
        parts = sector_block.split(": ", 1)
        if len(parts) < 2:
            continue
        for entry in parts[1].split("), "):
            # "DONOR NAME ($10,000" → "DONOR NAME"
            name = entry.split(" ($")[0].strip().title()
            if name:
                names.append(name)
            if len(names) >= n:
                break
        if len(names) >= n:
            break
    return ", ".join(names)


display_rows = []
for r in results:
    display_rows.append({
        "Risk": RISK_ICON.get(r.get("risk_level", ""), "") + " " + r.get("risk_level", ""),
        "Score": to_float(r.get("coi_score")),
        "Name": r.get("name", ""),
        "Party": (r.get("party") or "")[:1],  # D / R / I
        "St": r.get("state", ""),
        "Chamber": r.get("chamber", "").title(),
        "Committees": _short_committees(r.get("committees_served")),
        "Key donors": _top_donors_preview(r.get("overlap_detail")),
    })

df = pd.DataFrame(display_rows)

table_state = st.dataframe(
    df,
    hide_index=True,
    use_container_width=True,
    on_select="rerun",
    selection_mode="single-row",
    column_config={
        "Risk": st.column_config.TextColumn("Risk", width="small"),
        "Score": st.column_config.NumberColumn("Score %", format="%.1f%%", width="small"),
        "Name": st.column_config.TextColumn("Official", width="medium"),
        "Party": st.column_config.TextColumn("", width="small"),
        "St": st.column_config.TextColumn("State", width="small"),
        "Chamber": st.column_config.TextColumn("Chamber", width="small"),
        "Committees": st.column_config.TextColumn("Committees", width="large"),
        "Key donors": st.column_config.TextColumn("Key donors", width="large"),
    },
)

# ── Detail panel ───────────────────────────────────────────────────────────────

selected = table_state.selection.rows
if not selected:
    st.caption("↑ Click any row to see the breakdown.")
    st.stop()

r = results[selected[0]]
risk = r.get("risk_level", "Low")
score = to_float(r.get("coi_score"))
overlap = to_float(r.get("overlap_pac_total")) or 0
total = to_float(r.get("total_receipts")) or 0

st.divider()

with st.container(border=True):
    left, right = st.columns([3, 1])
    with left:
        chamber_badge = {"senate": "🟦 Senator", "house": "🟩 Rep."}.get(
            r.get("chamber", ""), ""
        )
        st.subheader(r.get("name", ""))
        st.caption(
            f"{chamber_badge} · {r.get('party', '')} · {r.get('state', '')} "
            f"· {r.get('cycle', '')} cycle"
        )
    with right:
        if r.get("member_key"):
            if st.button("→ Full profile", use_container_width=True):
                st.session_state["member_key"] = r["member_key"]
                st.switch_page("views/member_profile.py")

    # Score metrics
    m1, m2, m3 = st.columns(3)
    m1.metric(
        f"{RISK_ICON.get(risk, '')} Sector overlap",
        f"{score:.1f}%" if score is not None else "—",
        help="Sector PAC money ÷ total raised",
    )
    m2.metric(
        "From sector PACs",
        f"${overlap:,.0f}" if overlap else "—",
        help="Total from PACs in industries matching committee jurisdiction",
    )
    m3.metric(
        "Total raised",
        f"${total:,.0f}" if total else "—",
    )

    # Committee + regulated industries
    if r.get("committees_served"):
        st.markdown(
            f"**Committees:** {r['committees_served']}  \n"
            f"**Oversees:** {r.get('regulated_industries', '—')}"
        )

    # Donor breakdown by sector
    overlap_detail = r.get("overlap_detail")
    if overlap_detail:
        st.markdown("#### Sector-matched donors")
        for sector_block in overlap_detail.split(" | "):
            parts = sector_block.split(": ", 1)
            if len(parts) < 2:
                continue
            sector_label, donor_str = parts
            st.markdown(f"**{sector_label}**")
            donor_rows = []
            for entry in donor_str.split("), "):
                # "DONOR NAME ($10,000" or "DONOR NAME ($10,000)"
                entry = entry.rstrip(")")
                m = re.match(r"^(.+?) \(\$([0-9,]+(?:\.\d+)?)\)?\s*$", entry.strip())
                if m:
                    donor_rows.append({
                        "Donor": m.group(1).strip().title(),
                        "Amount": float(m.group(2).replace(",", "")),
                    })
                else:
                    # fallback: just show raw
                    donor_rows.append({"Donor": entry.strip().title(), "Amount": None})
            if donor_rows:
                donor_df = pd.DataFrame(donor_rows)
                st.dataframe(
                    donor_df,
                    hide_index=True,
                    use_container_width=True,
                    column_config={
                        "Donor": st.column_config.TextColumn("PAC / Org", width="large"),
                        "Amount": st.column_config.NumberColumn(
                            "Contributed", format="$%,.0f", width="small"
                        ),
                    },
                )
    else:
        st.info(r.get("evidence_description", "No sector-matched donor data available."))
