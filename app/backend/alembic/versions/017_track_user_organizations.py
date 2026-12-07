"""Audit log: track organization assignments.

Revision ID: 017_track_user_organizations
Revises: 016_pricebook_archived_runs
Create Date: 2026-12-07

Every organization a TO admin assigns to or removes from a user
(app.user_organizations) is now kept in audit.record_version (migration 015).

The admin who made the change is the row's assigned_by (in the logged record).
The admin page replaces a user's organization in one statement, so the old
organization's DELETE and the new one's INSERT share the same updated_at.
updated_by stays empty: the frontend does not set tap.user_id.
"""
from typing import Sequence, Union

from alembic import op

revision: str = "017_track_user_organizations"
down_revision: Union[str, None] = "016_pricebook_archived_runs"
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None


def upgrade() -> None:
    op.execute("SELECT audit.enable_tracking('app.user_organizations')")


def downgrade() -> None:
    # Stops tracking. Rows already in the log are kept.
    op.execute("SELECT audit.disable_tracking('app.user_organizations')")
