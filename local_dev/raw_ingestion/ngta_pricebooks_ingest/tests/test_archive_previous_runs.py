"""Tests for archiving the previous version of a pricebook.

Run from the repo root:
    pytest local_dev/raw_ingestion/ngta_pricebooks_ingest/tests
"""

import sys
from pathlib import Path

# The loader uses root-relative imports (common, telus, rogers), like the Lambda zip.
sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import telus.ingest  # noqa: E402
from common import archive_previous_runs  # noqa: E402


class FakeCursor:
    """Records each statement. Returns new_run_id for the run INSERT and
    previous_run_rows for the previous-runs SELECT."""

    def __init__(self, previous_run_rows, new_run_id=50):
        self.previous_run_rows = previous_run_rows
        self.new_run_id = new_run_id
        self.statements = []

    def __enter__(self):
        return self

    def __exit__(self, *args):
        return False

    def execute(self, sql, params=None):
        self.statements.append((" ".join(sql.split()), params))

    def executemany(self, sql, params):
        self.statements.append((" ".join(sql.split()), params))

    def fetchone(self):
        return (self.new_run_id,)

    def fetchall(self):
        return self.previous_run_rows


class FakeConnection:
    def __init__(self, cursor):
        self.fake_cursor = cursor
        self.committed = False

    def cursor(self):
        return self.fake_cursor

    def commit(self):
        self.committed = True

    def rollback(self):
        pass


def deleted_tables(cur):
    return [sql.split()[2] for sql, _ in cur.statements if sql.startswith("DELETE FROM")]


def test_no_previous_runs_changes_nothing():
    cur = FakeCursor(previous_run_rows=[])

    archived = archive_previous_runs(
        cur,
        provider="telus",
        book_code="voice_and_data_v2",
        table_names=["raw_telus_v2_data_services_pricebook"],
        new_run_id=50,
    )

    assert archived == []
    lock, select = cur.statements
    assert lock == ("SELECT pg_advisory_xact_lock(hashtext(%s))", ("pricebook/telus/voice_and_data_v2",))
    assert select[0].startswith("SELECT pricebook_ingestion_run_id")
    assert select[1] == ("telus", "voice_and_data_v2")


def test_previous_runs_are_deleted_from_the_book_tables_and_archived():
    cur = FakeCursor(previous_run_rows=[(12,), (17,)])

    archived = archive_previous_runs(
        cur,
        provider="telus",
        book_code="voice_and_data_v2",
        table_names=[
            "raw_telus_v2_data_services_pricebook",
            "raw_telus_v2_voice_services_pricebook",
        ],
        new_run_id=50,
    )

    assert archived == [12, 17]

    lock, select, *deletes, update = cur.statements
    # The lock comes first, so a second load of the same book waits before
    # looking for the previous version.
    assert lock[0] == "SELECT pg_advisory_xact_lock(hashtext(%s))"
    assert "status = 'completed' AND archived_at IS NULL" in select[0]
    assert deletes == [
        (
            "DELETE FROM raw_data.raw_telus_v2_data_services_pricebook WHERE pricebook_ingestion_run_id = ANY(%s)",
            ([12, 17],),
        ),
        (
            "DELETE FROM raw_data.raw_telus_v2_voice_services_pricebook WHERE pricebook_ingestion_run_id = ANY(%s)",
            ([12, 17],),
        ),
    ]
    assert update[0].startswith(
        "UPDATE raw_data.pricebook_ingestion_run SET archived_at = now(), replaced_by_run_id = %s"
    )
    assert update[1] == (50, [12, 17])


def test_loading_voice_and_data_only_replaces_that_book(monkeypatch):
    # The workbook itself isn't read: parsing returns one row per table.
    monkeypatch.setattr(
        telus.ingest,
        "parse_workbook",
        lambda path, book: {
            "raw_telus_v2_data_services_pricebook": [{"service_id": "D1"}],
            "raw_telus_v2_voice_services_pricebook": [{"service_id": "V1"}],
            "raw_telus_v2_voice_long_distance_fees_pricebook": [{"service_id": "L1"}],
            "raw_telus_v2_voice_data_usage_rates_pricebook": [{"service_id": "U1"}],
        },
    )
    cur = FakeCursor(previous_run_rows=[(12,)])
    conn = FakeConnection(cur)

    telus.ingest.process_file(
        conn,
        Path("TCI NGTA Price Book Voice and Data v2.0.xlsx"),
        source_period=None,
        dry_run=False,
    )

    assert conn.committed
    previous_runs_select = next(s for s in cur.statements if "archived_at IS NULL" in s[0])
    assert previous_runs_select[1] == ("telus", "voice_and_data_v2")
    assert sorted(deleted_tables(cur)) == [
        "raw_data.raw_telus_v2_data_services_pricebook",
        "raw_data.raw_telus_v2_voice_data_usage_rates_pricebook",
        "raw_data.raw_telus_v2_voice_long_distance_fees_pricebook",
        "raw_data.raw_telus_v2_voice_services_pricebook",
    ]
