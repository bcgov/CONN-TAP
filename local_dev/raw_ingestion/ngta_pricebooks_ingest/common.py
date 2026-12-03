"""Shared helpers for NGTA pricebook folder ingestion."""

from __future__ import annotations

from datetime import date
from pathlib import Path
from typing import Iterable, Literal, Optional

import pandas as pd

PG_SCHEMA = "raw_data"
Provider = Literal["telus", "rogers"]


def fq(ident: str) -> str:
    return f"{PG_SCHEMA}.{ident}"


def parse_period(s: Optional[str]) -> Optional[date]:
    if not s:
        return None
    ts = pd.to_datetime(s, errors="coerce")
    if pd.isna(ts):
        raise ValueError(f"Invalid --source-period: {s!r}")
    d = ts.date()
    return date(d.year, d.month, 1)


def provider_from_path(path: Path, root: Path, force: Optional[Provider]) -> Optional[Provider]:
    if force:
        return force
    try:
        rel = path.resolve().relative_to(root.resolve())
    except ValueError:
        return None
    for part in rel.parts[:-1]:
        low = part.casefold()
        if low == "telus":
            return "telus"
        if low == "rogers":
            return "rogers"
    return None


def iter_pricebook_files(folder: Path, recursive: bool) -> list[Path]:
    patterns = ("*.pdf", "*.xlsx", "*.xlsm")
    paths: list[Path] = []
    if recursive:
        for pat in patterns:
            paths.extend(folder.rglob(pat))
    else:
        for pat in patterns:
            paths.extend(folder.glob(pat))
        for sub in ("rogers", "telus"):
            subdir = folder / sub
            if subdir.is_dir():
                for pat in patterns:
                    paths.extend(subdir.glob(pat))
    return sorted(p for p in paths if not p.name.startswith("~$") and not p.name.startswith("."))


def archive_previous_runs(
    cur,
    *,
    provider: Provider,
    book_code: str,
    table_names: Iterable[str],
    new_run_id: int,
) -> list[int]:
    """Archive the previous version of one pricebook when a new one is loaded.

    Only this book is touched: its current completed run(s) are found by
    provider and book code, their rows are deleted from the book's own tables,
    and the runs get archived_at and replaced_by_run_id. Other books stay as
    they are.

    Call it inside the load's transaction, after the new rows are inserted, so
    readers see either the old version or the new one. The deleted rows are
    kept in the audit log (audit.record_version).

    Returns the ids of the archived runs.
    """
    # The lock is per book and is released when the transaction ends.
    cur.execute(
        "SELECT pg_advisory_xact_lock(hashtext(%s))",
        (f"pricebook/{provider}/{book_code}",),
    )

    cur.execute(
        f"""
        SELECT pricebook_ingestion_run_id
        FROM {fq('pricebook_ingestion_run')}
        WHERE provider = %s
          AND pricebook_feed = %s
          AND status = 'completed'
          AND archived_at IS NULL
        """,
        (provider, book_code),
    )
    previous_run_ids = [row[0] for row in cur.fetchall()]
    if not previous_run_ids:
        return []

    for table_name in table_names:
        cur.execute(
            f"DELETE FROM {fq(table_name)} WHERE pricebook_ingestion_run_id = ANY(%s)",
            (previous_run_ids,),
        )

    cur.execute(
        f"""
        UPDATE {fq('pricebook_ingestion_run')}
        SET archived_at = now(), replaced_by_run_id = %s
        WHERE pricebook_ingestion_run_id = ANY(%s)
        """,
        (new_run_id, previous_run_ids),
    )
    return previous_run_ids


def iter_pricebook_pdfs(folder: Path, recursive: bool) -> list[Path]:
    """Deprecated alias; use iter_pricebook_files."""
    return [p for p in iter_pricebook_files(folder, recursive) if p.suffix.lower() == ".pdf"]
