"""Authentication blueprint exposing a minimal registration flow."""
from __future__ import annotations

from http import HTTPStatus

from flask import Blueprint, jsonify, request
from sqlalchemy.exc import IntegrityError

from . import db
from .models import User

auth_bp = Blueprint("auth", __name__, url_prefix="/auth")


@auth_bp.route("/health", methods=["GET"])
def health_check():
    """Simple readiness endpoint for reverse proxies or uptime checks."""
    return {"status": "ok"}, HTTPStatus.OK


@auth_bp.route("/register", methods=["POST"])
def register_user():
    """Create a new user with a bcrypt-hashed password."""
    payload = request.get_json(silent=True) or {}
    email = payload.get("email")
    password = payload.get("password")

    if not email or not password:
        return (
            jsonify({"error": "email and password are required"}),
            HTTPStatus.BAD_REQUEST,
        )

    user = User(email=email)
    user.set_password(password)

    db.session.add(user)

    try:
        db.session.commit()
    except IntegrityError:
        db.session.rollback()
        return jsonify({"error": "email already registered"}), HTTPStatus.CONFLICT

    return jsonify({"id": user.id, "email": user.email}), HTTPStatus.CREATED
