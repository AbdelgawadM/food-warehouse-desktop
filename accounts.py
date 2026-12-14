"""Local accounts, password verification, and unit membership."""

import hashlib
import hmac
import secrets
from contextlib import closing
from dataclasses import dataclass
import sqlite3


@dataclass(frozen=True)
class Session:
    account_id: int
    role: str
    unit_id: int | None


class Accounts:
    def __init__(self, path):
        self.path = path
        with closing(self.connect()) as db:
            db.executescript("""
                CREATE TABLE IF NOT EXISTS units (
                    id INTEGER PRIMARY KEY,
                    name TEXT NOT NULL UNIQUE,
                    commander TEXT NOT NULL,
                    warehouse_id INTEGER NOT NULL REFERENCES warehouses(id)
                );
                CREATE TABLE IF NOT EXISTS users (
                    id INTEGER PRIMARY KEY,
                    username TEXT NOT NULL UNIQUE,
                    salt BLOB NOT NULL,
                    password_hash BLOB NOT NULL,
                    role TEXT NOT NULL CHECK(role IN ('admin', 'manager', 'unit')),
                    unit_id INTEGER UNIQUE REFERENCES units(id),
                    active INTEGER NOT NULL DEFAULT 1 CHECK(active IN (0, 1)),
                    CHECK((role = 'unit') = (unit_id IS NOT NULL))
                );
            """)

    def connect(self):
        db = sqlite3.connect(self.path)
        db.execute("PRAGMA foreign_keys = ON")
        return db

    @staticmethod
    def digest(password, salt):
        return hashlib.scrypt(password.encode(), salt=salt, n=2**15, r=8, p=3, maxmem=64*1024**2)

    @classmethod
    def insert_user(cls, db, username, password, role, unit_id=None):
        username = username.strip().casefold()
        if not username or not password:
            raise ValueError("أدخل اسم المستخدم وكلمة المرور.")
        salt = secrets.token_bytes(16)
        db.execute(
            "INSERT INTO users(username, salt, password_hash, role, unit_id) VALUES (?, ?, ?, ?, ?)",
            (username, salt, cls.digest(password, salt), role, unit_id),
        )

    def needs_setup(self):
        with closing(self.connect()) as db:
            return db.execute("SELECT 1 FROM users LIMIT 1").fetchone() is None

    def bootstrap_admin(self, username, password):
        with closing(self.connect()) as db, db:
            db.execute("BEGIN IMMEDIATE")
            if db.execute("SELECT 1 FROM users LIMIT 1").fetchone():
                raise PermissionError("تم إعداد مدير النظام بالفعل.")
            self.insert_user(db, username, password, "admin")

    def sign_in(self, username, password):
        with closing(self.connect()) as db:
            row = db.execute(
                "SELECT id, role, unit_id, salt, password_hash, active FROM users WHERE username = ?",
                (username.strip().casefold(),),
            ).fetchone()
        if row is None:
            self.digest(password, bytes(16))
            return None
        account_id, role, unit_id, salt, stored, active = row
        if hmac.compare_digest(self.digest(password, salt), stored) and active:
            return Session(account_id, role, unit_id)
        return None

    @staticmethod
    def require(db, session, *roles):
        row = db.execute("SELECT role FROM users WHERE id = ? AND active = 1",
                         (session.account_id,)).fetchone()
        if row is None or row[0] not in roles:
            raise PermissionError("الحساب لا يملك صلاحية تنفيذ هذه العملية.")

    def create_manager(self, session, username, password):
        with closing(self.connect()) as db, db:
            db.execute("BEGIN IMMEDIATE")
            self.require(db, session, "admin")
            self.insert_user(db, username, password, "manager")

    def register_unit(self, name, commander, warehouse_id, username, password):
        name, commander = name.strip(), commander.strip()
        if not name or not commander or warehouse_id is None:
            raise ValueError("أدخل اسم الوحدة والقائد واختر المستودع.")
        with closing(self.connect()) as db, db:
            cursor = db.execute("INSERT INTO units(name, commander, warehouse_id) VALUES (?, ?, ?)",
                                (name, commander, warehouse_id))
            self.insert_user(db, username, password, "unit", cursor.lastrowid)

    def change_password(self, session, current, new):
        if not new:
            raise ValueError("أدخل كلمة المرور الجديدة.")
        with closing(self.connect()) as db, db:
            db.execute("BEGIN IMMEDIATE")
            self.require(db, session, "admin", "manager", "unit")
            salt, stored = db.execute("SELECT salt, password_hash FROM users WHERE id = ?",
                                      (session.account_id,)).fetchone()
            if not hmac.compare_digest(self.digest(current, salt), stored):
                raise ValueError("كلمة المرور الحالية غير صحيحة.")
            new_salt = secrets.token_bytes(16)
            db.execute("UPDATE users SET salt = ?, password_hash = ? WHERE id = ?",
                       (new_salt, self.digest(new, new_salt), session.account_id))

    def set_unit_active(self, session, unit_id, active):
        with closing(self.connect()) as db, db:
            db.execute("BEGIN IMMEDIATE")
            self.require(db, session, "admin")
            db.execute("UPDATE users SET active = ? WHERE unit_id = ?", (active, unit_id))

    def list_units(self, session):
        with closing(self.connect()) as db:
            self.require(db, session, "admin", "manager")
            return db.execute("""
                SELECT units.id, units.name, units.commander, warehouses.name, users.active
                FROM units JOIN warehouses ON warehouses.id = units.warehouse_id
                JOIN users ON users.unit_id = units.id ORDER BY units.name
            """).fetchall()
