"""Add Usage and One Time Charge sub-categories under Voice, Data and Cellular.

Revision ID: 017_usage_sub_category
Revises: 016_pricebook_archived_runs
Create Date: 2026-12-10

The analysts' usage and one-time charge lists (dbt seeds telus_usage_details and
telus_one_time_charge_details) mark TELUS lines that take their category from the
source rule. A sub-category points at one category, so each of the three categories
the source rule gives gets its own Usage and One Time Charge row.
"""
from typing import Sequence, Union

from alembic import op

revision: str = "017_usage_sub_category"
down_revision: Union[str, None] = "016_pricebook_archived_runs"
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None


def upgrade() -> None:
    op.execute(
        """
        INSERT INTO reference_data.service_sub_category (service_category_id, code, name, bill_type)
        SELECT sc.id, v.code, v.name, v.bill_type
        FROM (VALUES
            ('voice',    'voice_usage',              'Usage',           'Voice'),
            ('data',     'data_usage',               'Usage',           'Data'),
            ('cellular', 'cellular_usage',           'Usage',           'Cellular'),
            ('voice',    'voice_one_time_charge',    'One Time Charge', 'Voice'),
            ('data',     'data_one_time_charge',     'One Time Charge', 'Data'),
            ('cellular', 'cellular_one_time_charge', 'One Time Charge', 'Cellular')
        ) AS v (category_code, code, name, bill_type)
        JOIN reference_data.service_category sc ON sc.code = v.category_code
        ON CONFLICT (code) DO NOTHING
        """
    )


def downgrade() -> None:
    # Only removable once nothing points at it: analytics rows still using it
    # need a dbt run to move off first.
    op.execute(
        """
        DELETE FROM reference_data.service_sub_category
        WHERE code IN (
            'voice_usage', 'data_usage', 'cellular_usage',
            'voice_one_time_charge', 'data_one_time_charge', 'cellular_one_time_charge'
        )
        """
    )
