import importlib

import pytest
from fastapi.testclient import TestClient

import main

DOC_PATHS = ["/docs", "/redoc", "/openapi.json"]


@pytest.fixture
def load_app(monkeypatch):
    """Re-import main.py with a given ENVIRONMENT, since the docs are set at import time."""

    def _load(environment):
        if environment is None:
            monkeypatch.delenv("ENVIRONMENT", raising=False)
        else:
            monkeypatch.setenv("ENVIRONMENT", environment)
        return importlib.reload(main).app

    yield _load
    monkeypatch.undo()
    importlib.reload(main)


# Terraform sends "prod"/"dev", and unset must also hide them (default-deny)
@pytest.mark.parametrize("environment", ["prod", "dev", "production", None])
def test_docs_hidden_outside_development(load_app, environment):
    client = TestClient(load_app(environment))
    for path in DOC_PATHS:
        assert client.get(path).status_code == 404, path


def test_docs_shown_in_development(load_app):
    client = TestClient(load_app("development"))
    for path in DOC_PATHS:
        assert client.get(path).status_code == 200, path
