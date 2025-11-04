"""Application configuration defaults."""
from __future__ import annotations

import os
from pathlib import Path

BASE_DIR = Path(__file__).resolve().parent.parent


class Config:
    """Base configuration suitable for local development."""

    SECRET_KEY = os.environ.get("SECRET_KEY", "change-me")
    SQLALCHEMY_DATABASE_URI = os.environ.get(
        "DATABASE_URL",
        "postgresql+psycopg://postgres:postgres@localhost:5432/pogo",
    )
    SQLALCHEMY_TRACK_MODIFICATIONS = False
    # Allow Flask to load .env files during local development
    FLASK_ENV_FILE = BASE_DIR / ".env"
