"""Assignment catalog and portion history stored in SQLite."""

import sqlite3
from contextlib import closing
from decimal import Decimal
from pathlib import Path

MEASURES = ("جرام", "كيلوجرام", "ملليلتر", "لتر", "قطعة", "عبوة")


class Catalog:
    def __init__(self, path: Path):
        self.path = path
        with closing(self._connect()) as db:
            db.executescript("""
                CREATE TABLE IF NOT EXISTS items (
                    id INTEGER PRIMARY KEY,
                    name TEXT NOT NULL UNIQUE
                );
                CREATE TABLE IF NOT EXISTS assignment_types (
                    id INTEGER PRIMARY KEY,
                    name TEXT NOT NULL UNIQUE,
                    active INTEGER NOT NULL DEFAULT 1 CHECK (active IN (0, 1))
                );
                CREATE TABLE IF NOT EXISTS assignment_items (
                    assignment_id INTEGER REFERENCES assignment_types(id) ON DELETE CASCADE,
                    item_id INTEGER REFERENCES items(id),
                    amount TEXT NOT NULL,
                    measure TEXT NOT NULL,
                    PRIMARY KEY (assignment_id, item_id)
                );
                CREATE TABLE IF NOT EXISTS portion_history (
                    id INTEGER PRIMARY KEY,
                    assignment_id INTEGER NOT NULL REFERENCES assignment_types(id),
                    item_id INTEGER NOT NULL REFERENCES items(id),
                    old_amount TEXT NOT NULL,
                    old_measure TEXT NOT NULL,
                    new_amount TEXT NOT NULL,
                    new_measure TEXT NOT NULL,
                    changed_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
                );
            """)

    def _connect(self):
        db = sqlite3.connect(self.path)
        db.execute("PRAGMA foreign_keys = ON")
        return db

    def assignments(self):
        with closing(self._connect()) as db:
            return db.execute("SELECT id, name, active FROM assignment_types ORDER BY name").fetchall()

    def items(self):
        with closing(self._connect()) as db:
            return db.execute("SELECT id, name FROM items ORDER BY name").fetchall()

    def save_assignment(self, name, assignment_id=None, active=True):
        name = name.strip()
        if not name:
            raise ValueError("أدخل اسم التعيين.")
        with closing(self._connect()) as db, db:
            if assignment_id is None:
                db.execute("INSERT INTO assignment_types(name) VALUES (?)", (name,))
            else:
                db.execute(
                    "UPDATE assignment_types SET name = ?, active = ? WHERE id = ?",
                    (name, active, assignment_id),
                )

    def add_item(self, name):
        name = name.strip()
        if not name:
            raise ValueError("أدخل اسم الصنف.")
        with closing(self._connect()) as db, db:
            db.execute("INSERT INTO items(name) VALUES (?)", (name,))

    def portions(self, assignment_id):
        with closing(self._connect()) as db:
            return db.execute("""
                SELECT items.name, amount, measure FROM assignment_items
                JOIN items ON items.id = item_id
                WHERE assignment_id = ? ORDER BY items.name
            """, (assignment_id,)).fetchall()

    def history(self, assignment_id):
        with closing(self._connect()) as db:
            return db.execute("""
                SELECT items.name, old_amount, old_measure, new_amount, new_measure, changed_at
                FROM portion_history JOIN items ON items.id = item_id
                WHERE assignment_id = ? ORDER BY portion_history.id DESC
            """, (assignment_id,)).fetchall()

    def save_portion(self, assignment_id, item_id, amount: Decimal, measure):
        if not amount.is_finite() or amount <= 0 or measure not in MEASURES:
            raise ValueError("أدخل نصيبًا موجبًا واختر وحدة قياس معروفة.")

        key = (assignment_id, item_id)
        with closing(self._connect()) as db, db:
            db.execute("BEGIN IMMEDIATE")
            previous = db.execute("""
                SELECT amount, measure FROM assignment_items
                WHERE assignment_id = ? AND item_id = ?
            """, key).fetchone()
            if previous and (Decimal(previous[0]), previous[1]) == (amount, measure):
                return

            amount_text = str(amount)
            db.execute("""
                INSERT INTO assignment_items(assignment_id, item_id, amount, measure)
                VALUES (?, ?, ?, ?)
                ON CONFLICT(assignment_id, item_id)
                DO UPDATE SET amount = excluded.amount, measure = excluded.measure
            """, (*key, amount_text, measure))
            if previous:
                db.execute("""
                    INSERT INTO portion_history(
                        assignment_id, item_id, old_amount, old_measure, new_amount, new_measure
                    ) VALUES (?, ?, ?, ?, ?, ?)
                """, (*key, *previous, amount_text, measure))
