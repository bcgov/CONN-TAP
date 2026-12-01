"""Which TAP roles can see each dataset (DMP-211)."""
import pytest

from app.core.roles import ORG_ADMIN, ORG_USER, TO_ADMIN, TO_VIEWER
from app.datasets import registry

EXPECTED_ROLES = {
    "spend-by-bge": (TO_ADMIN,),
    "spend-summary": (TO_ADMIN, ORG_ADMIN, ORG_USER),
    "total-spend-over-time": (TO_ADMIN, TO_VIEWER, ORG_ADMIN, ORG_USER),
    "spend-by-sector": (TO_ADMIN, TO_VIEWER),
    "isp-spending": (TO_ADMIN, TO_VIEWER),
    "isp-spend-indicators": (TO_ADMIN, TO_VIEWER, ORG_ADMIN, ORG_USER),
    "service-category-spend-plotly": (TO_ADMIN, TO_VIEWER),
}


@pytest.mark.parametrize("dataset_id, roles", EXPECTED_ROLES.items())
def test_dataset_required_roles(dataset_id: str, roles: tuple[str, ...]) -> None:
    dataset = registry.get(dataset_id)
    assert dataset is not None, f"dataset {dataset_id} was not registered"
    assert dataset.required_roles == roles
