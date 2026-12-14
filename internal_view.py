"""Arabic entry and separate history for production and internal consumption."""

import sqlite3
from contextlib import closing
from decimal import Decimal, InvalidOperation

from PySide6.QtWidgets import (
    QComboBox, QFormLayout, QLineEdit, QMessageBox, QPushButton, QSpinBox,
    QTableWidget, QTableWidgetItem, QVBoxLayout, QWidget,
)

from account_view import show_error
from catalog import MEASURES
from inventory_view import iso_date, populate, today_input

DIRECTIONS = {"used": "مستهلك", "produced": "ناتج", "waste": "فاقد من الخام"}


class InternalView(QWidget):
    def __init__(self, inventory, session, kind):
        super().__init__()
        self.inventory, self.session, self.kind = inventory, session, kind
        layout = QVBoxLayout(self)
        form = QFormLayout()
        layout.addLayout(form)
        self.warehouse = QComboBox()
        self.item = QComboBox()
        self.date = today_input()
        self.beneficiaries = QSpinBox()
        self.beneficiaries.setRange(1, 999999)
        self.direction, self.measure = QComboBox(), QComboBox()
        for key in (DIRECTIONS if kind == "production" else ("used",)):
            self.direction.addItem(DIRECTIONS[key], key)
        self.measure.addItems(MEASURES)
        self.amount = QLineEdit()
        form.addRow("المستودع", self.warehouse)
        form.addRow("التاريخ", self.date)
        if kind == "consumption":
            form.addRow("عدد المستفيدين", self.beneficiaries)
        for label, widget in (("الصنف", self.item), ("نوع البند", self.direction),
                              ("الكمية", self.amount), ("القياس", self.measure)):
            form.addRow(label, widget)
        self.pending = self.table(("الصنف", "النوع", "الكمية", "القياس"))
        self.history = self.table(("رقم العملية", "التاريخ", "المستودع", "المستفيدون",
                                   "الصنف", "النوع", "الكمية", "القياس"))
        for label, action in (("تحديث القوائم والسجل", self.reload), ("إضافة بند", self.add_line),
                              ("حذف البند المحدد", self.remove_line)):
            button = QPushButton(label)
            button.clicked.connect(action)
            layout.addWidget(button)
        layout.addWidget(self.pending)
        save = QPushButton("اعتماد العملية")
        save.clicked.connect(self.save)
        layout.addWidget(save)
        layout.addWidget(self.history)
        self.lines = []
        self.reload()

    @staticmethod
    def table(headers):
        table = QTableWidget(0, len(headers))
        table.setHorizontalHeaderLabels(headers)
        table.setEditTriggers(QTableWidget.EditTrigger.NoEditTriggers)
        return table

    @staticmethod
    def fill(table, rows):
        table.setRowCount(len(rows))
        for row, values in enumerate(rows):
            for column, value in enumerate(values):
                table.setItem(row, column, QTableWidgetItem("" if value is None else str(value)))

    def reload(self):
        with closing(self.inventory.accounts.connect()) as db:
            populate(self.warehouse, db.execute("SELECT id, name FROM warehouses ORDER BY name"))
            populate(self.item, db.execute("SELECT id, name FROM items ORDER BY name"))
            results = db.execute("""
                SELECT d.id, operation_date, warehouses.name, beneficiaries, items.name,
                       direction, amount, measure
                FROM internal_documents d JOIN internal_lines l ON d.id = document_id
                JOIN warehouses ON warehouses.id = warehouse_id JOIN items ON items.id = item_id
                WHERE kind = ? ORDER BY d.id DESC, l.id
            """, (self.kind,)).fetchall()
        self.fill(self.history, [(*row[:5], DIRECTIONS[row[5]], *row[6:]) for row in results])

    def update_pending(self):
        self.fill(self.pending, [(name, DIRECTIONS[direction], amount, measure)
                                 for name, _, direction, amount, measure in self.lines])

    def add_line(self):
        try:
            key = self.item.currentData()
            if key is None:
                raise ValueError("اختر الصنف.")
            quantity = Decimal(self.amount.text().strip().replace("٫", "."))
            measure = self.measure.currentText()
            self.inventory.to_base(quantity, measure)
            self.lines.append((self.item.currentText(), key, self.direction.currentData(), quantity, measure))
            self.amount.clear()
            self.update_pending()
        except InvalidOperation:
            show_error(self, ValueError("أدخل كمية رقمية صحيحة."))
        except ValueError as error:
            show_error(self, error)

    def remove_line(self):
        row = self.pending.currentRow()
        if row >= 0:
            del self.lines[row]
            self.update_pending()

    def save(self):
        if QMessageBox.question(self, "تأكيد", "اعتماد العملية وتحديث الرصيد؟") != QMessageBox.StandardButton.Yes:
            return
        try:
            self.inventory.record_internal(
                self.session, self.warehouse.currentData(), self.kind, iso_date(self.date),
                [line[1:] for line in self.lines],
                self.beneficiaries.value() if self.kind == "consumption" else None,
            )
        except (PermissionError, ValueError, sqlite3.Error) as error:
            show_error(self, error)
        else:
            self.lines.clear()
            self.update_pending()
            self.reload()
