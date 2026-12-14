"""Transactional stock receipts and direct issues."""

import sqlite3
from contextlib import closing, contextmanager
from datetime import date
from decimal import Decimal

from accounts import Accounts
from issue_policy import plan_issue_line

MEASURE_SCALE = {
    "جرام": ("جرام", Decimal(1)),
    "كيلوجرام": ("جرام", Decimal(1000)),
    "ملليلتر": ("ملليلتر", Decimal(1)),
    "لتر": ("ملليلتر", Decimal(1000)),
    "قطعة": ("قطعة", Decimal(1)),
    "عبوة": ("عبوة", Decimal(1)),
}


class Inventory:
    def __init__(self, accounts):
        self.accounts = accounts
        with closing(accounts.connect()) as db:
            db.executescript("""
                CREATE TABLE IF NOT EXISTS stock_documents (
                    id INTEGER PRIMARY KEY,
                    kind TEXT NOT NULL CHECK(kind IN ('receipt', 'issue')),
                    warehouse_id INTEGER NOT NULL REFERENCES warehouses(id),
                    assignment_id INTEGER NOT NULL REFERENCES assignment_types(id),
                    unit_id INTEGER REFERENCES units(id),
                    operator_id INTEGER NOT NULL REFERENCES users(id),
                    operation_date TEXT NOT NULL,
                    reference TEXT,
                    supplier TEXT,
                    notes TEXT,
                    beneficiaries INTEGER,
                    days INTEGER
                );
                CREATE TABLE IF NOT EXISTS stock_lines (
                    id INTEGER PRIMARY KEY,
                    document_id INTEGER NOT NULL REFERENCES stock_documents(id),
                    item_id INTEGER NOT NULL REFERENCES items(id),
                    amount TEXT NOT NULL,
                    measure TEXT NOT NULL,
                    base_amount TEXT NOT NULL,
                    base_measure TEXT NOT NULL,
                    portion TEXT,
                    expires_on TEXT
                );
                CREATE INDEX IF NOT EXISTS stock_lines_item ON stock_lines(item_id, document_id);
            """)

    @contextmanager
    def write(self):
        with closing(self.accounts.connect()) as db, db:
            db.execute("BEGIN IMMEDIATE")
            yield db

    @staticmethod
    def to_base(amount, measure):
        if not amount.is_finite() or amount <= 0 or measure not in MEASURE_SCALE:
            raise ValueError("أدخل كمية موجبة ووحدة قياس صحيحة.")
        base_measure, scale = MEASURE_SCALE[measure]
        return amount * scale, base_measure

    @staticmethod
    def balance(db, warehouse_id, item_id, base_measure):
        rows = db.execute("""
            SELECT kind, base_amount FROM stock_lines
            JOIN stock_documents ON stock_documents.id = document_id
            WHERE warehouse_id = ? AND item_id = ? AND base_measure = ?
        """, (warehouse_id, item_id, base_measure))
        return sum((Decimal(value) if kind == "receipt" else -Decimal(value)
                    for kind, value in rows), Decimal(0))

    def receive(self, session, warehouse_id, assignment_id, item_id, amount, operation_date,
                reference="", supplier="", notes="", expires_on=None):
        date.fromisoformat(operation_date)
        if expires_on:
            date.fromisoformat(expires_on)
        with self.write() as db:
            Accounts.require(db, session, "admin", "manager")
            row = db.execute("""
                SELECT measure FROM assignment_items WHERE assignment_id = ? AND item_id = ?
            """, (assignment_id, item_id)).fetchone()
            if row is None:
                raise ValueError("الصنف غير مرتبط بنوع التعيين المحدد.")
            measure = row[0]
            base_amount, base_measure = self.to_base(amount, measure)
            document = db.execute("""
                INSERT INTO stock_documents(
                    kind, warehouse_id, assignment_id, operator_id, operation_date, reference, supplier, notes
                ) VALUES ('receipt', ?, ?, ?, ?, ?, ?, ?)
            """, (warehouse_id, assignment_id, session.account_id, operation_date,
                  reference.strip(), supplier.strip(), notes.strip()))
            db.execute("""
                INSERT INTO stock_lines(
                    document_id, item_id, amount, measure, base_amount, base_measure, expires_on
                ) VALUES (?, ?, ?, ?, ?, ?, ?)
            """, (document.lastrowid, item_id, str(amount), measure, str(base_amount),
                  base_measure, expires_on or None))
            return document.lastrowid

    def issue_lines(self, db, session, unit_id, assignment_id, beneficiaries, days):
        Accounts.require(db, session, "admin", "manager", "unit")
        actor = db.execute("SELECT role, unit_id FROM users WHERE id = ?", (session.account_id,)).fetchone()
        if actor[0] == "unit" and actor[1] != unit_id:
            raise PermissionError("يمكنك الصرف لوحدتك فقط.")
        warehouse = db.execute("SELECT warehouse_id FROM units WHERE id = ?", (unit_id,)).fetchone()
        if warehouse is None:
            raise ValueError("اختر وحدة صحيحة.")
        warehouse_id = warehouse[0]
        rows = db.execute("""
            SELECT item_id, items.name, amount, measure FROM assignment_items
            JOIN assignment_types ON assignment_types.id = assignment_id
            JOIN items ON items.id = item_id
            WHERE assignment_id = ? AND assignment_types.active = 1
            ORDER BY items.name
        """, (assignment_id,)).fetchall()
        if not rows:
            raise ValueError("اختر تعيينًا مفعّلًا له أصناف وأنصبة.")
        result = []
        for item_id, item_name, portion, measure in rows:
            planned = plan_issue_line(unit_warehouse_id=warehouse_id, item_id=item_id,
                                      portion=Decimal(portion), beneficiaries=beneficiaries, days=days)
            base_amount, base_measure = self.to_base(planned.quantity, measure)
            result.append((item_id, item_name, portion, measure, planned.quantity, base_amount, base_measure))
        return warehouse_id, result

    def preview(self, session, unit_id, assignment_id, beneficiaries, days):
        with closing(self.accounts.connect()) as db, db:
            db.execute("BEGIN")
            return self.issue_lines(db, session, unit_id, assignment_id, beneficiaries, days)[1]

    def issue(self, session, unit_id, assignment_id, beneficiaries, days, operation_date, reviewed_lines):
        date.fromisoformat(operation_date)
        with self.write() as db:
            warehouse_id, lines = self.issue_lines(db, session, unit_id, assignment_id, beneficiaries, days)
            if lines != reviewed_lines:
                raise ValueError("تغيرت الأنصبة بعد المراجعة. راجع الكميات مجددًا.")
            for item_id, item_name, _, _, _, base_amount, base_measure in lines:
                if self.balance(db, warehouse_id, item_id, base_measure) < base_amount:
                    raise ValueError(f"الرصيد غير كافٍ للصنف: {item_name}")
            document = db.execute("""
                INSERT INTO stock_documents(
                    kind, warehouse_id, assignment_id, unit_id, operator_id, operation_date, beneficiaries, days
                ) VALUES ('issue', ?, ?, ?, ?, ?, ?, ?)
            """, (warehouse_id, assignment_id, unit_id, session.account_id, operation_date, beneficiaries, days))
            db.executemany("""
                INSERT INTO stock_lines(
                    document_id, item_id, amount, measure, base_amount, base_measure, portion
                ) VALUES (?, ?, ?, ?, ?, ?, ?)
            """, ((document.lastrowid, item_id, str(amount), measure, str(base_amount), base_measure, portion)
                  for item_id, _, portion, measure, amount, base_amount, base_measure in lines))
            return document.lastrowid

    def history(self, session):
        with closing(self.accounts.connect()) as db:
            Accounts.require(db, session, "admin", "manager", "unit")
            return db.execute("""
                SELECT d.id, d.operation_date, units.name, assignment_types.name,
                       d.beneficiaries, d.days, items.name, l.amount, l.measure
                FROM stock_documents d JOIN stock_lines l ON l.document_id = d.id
                JOIN units ON units.id = d.unit_id JOIN items ON items.id = l.item_id
                JOIN assignment_types ON assignment_types.id = d.assignment_id
                WHERE d.kind = 'issue' AND (
                    (SELECT role FROM users WHERE id = ?) != 'unit'
                    OR d.unit_id = (SELECT unit_id FROM users WHERE id = ?))
                ORDER BY d.id DESC, l.id
            """, (session.account_id, session.account_id)).fetchall()
