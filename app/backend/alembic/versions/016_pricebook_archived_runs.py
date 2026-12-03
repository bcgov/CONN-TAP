"""Archive a pricebook run when a newer load of the same book replaces it.

Revision ID: 016_pricebook_archived_runs
Revises: 015_audit_log
Create Date: 2026-12-03

Loading a pricebook workbook replaces only that book (provider + book code,
e.g. telus voice_and_data_v2). The loader deletes the rows of the book's
previous run from the book's own tables, so readers only see the current
version. Other books are not touched. The deleted rows are kept in the audit
log (audit.record_version, migration 015). The previous run row stays, with:

- archived_at: when it was replaced. archived_at IS NULL marks the current
  version of a book. status still only says how the load went (running,
  completed).
- replaced_by_run_id: the run that replaced it.

archived_at follows the standard column names (*_at is a time, *_by is an
app.users.id). There is no archived_by: loads run from the Lambda or a script,
not as an app user.
"""
from typing import Sequence, Union

from alembic import op

revision: str = "016_pricebook_archived_runs"
down_revision: Union[str, None] = "015_audit_log"
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None


def upgrade() -> None:
    op.execute(
        """
        ALTER TABLE raw_data.pricebook_ingestion_run
            ADD COLUMN archived_at timestamptz,
            ADD COLUMN replaced_by_run_id bigint
                REFERENCES raw_data.pricebook_ingestion_run (pricebook_ingestion_run_id)
        """
    )


def downgrade() -> None:
    op.execute(
        """
        ALTER TABLE raw_data.pricebook_ingestion_run
            DROP COLUMN IF EXISTS replaced_by_run_id,
            DROP COLUMN IF EXISTS archived_at
        """
    )
