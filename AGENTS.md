# Repository Guidelines

This guide explains how to contribute to POGO and keep the stack consistent as we grow toward Docker-ready deployments.

## Project Structure & Module Organization
- `app/`: Flask application packages (`__init__.py`, blueprints, services, Lisp HTML generators).
- `templates/`: Lisp-authored HTML fragments compiled for Flask responses.
- `tests/`: Pytest suites mirroring `app/` modules; add integration cases under `tests/integration/`.
- `migrations/`: Database migrations managed via Flask-Migrate and targeting PostgreSQL.
- `deploy/`: NGINX, Gunicorn, and future Docker assets; keep environment-specific values in `.env` files.

## Environment & Dependencies
- Target Python 3.11. Create an isolated env: `python3 -m venv .venv && source .venv/bin/activate`.
- Install libraries from `requirements.txt`; pin versions when adding packages for reproducibility.
- For Lisp templating, coordinate shared utilities under `app/lisp/` and document any SBCL/CLISP tooling used.

## Build, Test, and Development Commands
- `pip install -r requirements.txt`: syncs the virtual environment.
- `flask --app app run --debug`: starts the development server.
- `pytest`: runs all automated tests; use `pytest tests/integration` for database-dependent suites.
- `flask db upgrade`: applies PostgreSQL migrations to the configured instance.

## Coding Style & Naming Conventions
- Follow PEP 8 with 4-space indents; run `black` and `isort` before commits.
- Name modules and packages with lowercase underscores; classes use PascalCase, functions use snake_case.
- Place Flask configs in `config.py`; environment overrides belong in `.env` files tracked via `example.env`.

## Testing Guidelines
- Prefer pytest fixtures for Postgres setup/teardown; isolate side effects with transactions.
- Name test files `test_<unit>.py` and functions `test_<behavior>`.
- Aim for ≥85% coverage on new modules; add integration tests when touching Gunicorn/NGINX boundaries.

## Commit & Pull Request Guidelines
- Write imperative commit subjects (~50 chars) and concise bodies explaining rationale and impact.
- Reference related issues in commit bodies or PR descriptions (`Refs #123`).
- PRs must describe changes, include local test results, and attach screenshots for UI-affecting work (e.g., Lisp-generated pages).

## Deployment Notes
- Use PostgreSQL for all environments; keep connection details in `DATABASE_URL`.
- Serve Flask via Gunicorn behind NGINX; store configs under `deploy/nginx/` and `deploy/gunicorn/`.
- Document any server-specific steps for Vulture Ubuntu hosts; ensure scripts stay idempotent for concurrent edits.
- Plan Docker artifacts under `deploy/docker/` so we can containerize the stack incrementally.
