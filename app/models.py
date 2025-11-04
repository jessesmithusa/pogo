"""Database models for the authentication demo."""
from __future__ import annotations

from datetime import datetime

from sqlalchemy import func

from . import bcrypt, db


class User(db.Model):
    """Stores login credentials with a bcrypt-hashed password."""

    __tablename__ = "users"

    id = db.Column(db.Integer, primary_key=True)
    email = db.Column(db.String(255), unique=True, nullable=False)
    password_hash = db.Column(db.String(128), nullable=False)
    created_at = db.Column(db.DateTime, nullable=False, default=datetime.utcnow)
    updated_at = db.Column(
        db.DateTime, nullable=False, default=datetime.utcnow, onupdate=datetime.utcnow
    )

    def set_password(self, raw_password: str) -> None:
        """Generate and store a bcrypt hash for the provided password."""
        self.password_hash = bcrypt.generate_password_hash(raw_password).decode()

    def check_password(self, candidate: str) -> bool:
        """Return True if the provided password matches the stored hash."""
        return bcrypt.check_password_hash(self.password_hash, candidate)

    def __repr__(self) -> str:  # pragma: no cover
        return f"<User {self.email}>"
