from app import create_app, db
from app.models import User


def test_password_hash_roundtrip(tmp_path):
    database_uri = f"sqlite:///{tmp_path}/test.db"
    app = create_app({"SQLALCHEMY_DATABASE_URI": database_uri})
    with app.app_context():
        db.create_all()
        user = User(email="person@example.com")
        user.set_password("super-secret")
        db.session.add(user)
        db.session.commit()

        fetched = db.session.get(User, user.id)
        assert fetched is not None
        assert fetched.check_password("super-secret") is True
        assert fetched.check_password("wrong") is False
