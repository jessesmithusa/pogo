"""Flask application factory and shared extensions."""
from flask import Flask
from flask_bcrypt import Bcrypt
from flask_migrate import Migrate
from flask_sqlalchemy import SQLAlchemy

from .config import Config

# Shared extensions initialized without app context
bcrypt = Bcrypt()
db = SQLAlchemy()
migrate = Migrate()

def create_app(config_overrides: dict | None = None) -> Flask:
    """Configure, register extensions, and return a Flask app."""
    app = Flask(__name__)
    app.config.from_object(Config)

    if config_overrides:
        app.config.update(config_overrides)

    bcrypt.init_app(app)
    db.init_app(app)
    migrate.init_app(app, db)

    from .routes import auth_bp

    app.register_blueprint(auth_bp)
    return app
