"""Stock receipt, direct issue, and issue history tabs."""

import sqlite3
from contextlib import closing
from decimal import Decimal, InvalidOperation
from html import escape

from PySide6.QtCore import QDate
from PySide6.QtWidgets import (
    QComboBox, QDateEdit, QFormLayout, QLabel, QLineEdit, QMessageBox, QPushButton,
    QSpinBox, QTableWidget, QTableWidgetItem, QVBoxLayout, QWidget,
)

from account_view import show_error
from reports_view import print_voucher


def today_input():
    field = QDateEdit(QDate.currentDate())
    field.setCalendarPopup(True)
    return field


def iso_date(field):
    return field.date().toString("yyyy-MM-dd")


def populate(combo, rows):
    selected = combo.currentData()
    combo.clear()
    for value, label in rows:
        combo.addItem(label, value)
    index = combo.findData(selected)
    if index >= 0:
        combo.setCurrentIndex(index)


class ReceiptView(QWidget):
    def __init__(self, inventory, session):
        super().__init__()
        self.inventory, self.session = inventory, session
        form = QFormLayout(self)
        self.warehouse, self.assignment, self.item = QComboBox(), QComboBox(), QComboBox()
        self.amount, self.reference, self.supplier, self.notes, self.expiry = (QLineEdit() for _ in range(5))
        self.date = today_input()
        self.expiry.setPlaceholderText("YYYY-MM-DD")
        for label, widget in (
            ("المستودع", self.warehouse), ("نوع التعيين", self.assignment), ("الصنف ووحدة القياس", self.item),
            ("الكمية المستلمة", self.amount), ("تاريخ التخزين", self.date), ("رقم المستند", self.reference),
            ("المورد", self.supplier), ("ملاحظات", self.notes), ("تاريخ الصلاحية (اختياري)", self.expiry),
        ):
            form.addRow(label, widget)
        self.assignment.currentIndexChanged.connect(self.reload_items)
        refresh = QPushButton("تحديث القوائم")
        refresh.clicked.connect(self.reload)
        form.addRow(refresh)
        save = QPushButton("تسجيل الوارد")
        save.clicked.connect(self.save)
        form.addRow(save)
        self.reload()

    def reload(self):
        with closing(self.inventory.accounts.connect()) as db:
            populate(self.warehouse, db.execute("SELECT id, name FROM warehouses ORDER BY name"))
            populate(self.assignment, db.execute("SELECT id, name FROM assignment_types ORDER BY name"))
        self.reload_items()

    def reload_items(self):
        with closing(self.inventory.accounts.connect()) as db:
            populate(self.item, db.execute("""
                SELECT items.id, items.name || ' — ' || measure FROM items JOIN assignment_items ON items.id = item_id
                WHERE assignment_id = ? ORDER BY items.name
            """, (self.assignment.currentData(),)))

    def save(self):
        try:
            number = self.inventory.receive(
                self.session, self.warehouse.currentData(), self.assignment.currentData(), self.item.currentData(),
                Decimal(self.amount.text().strip().replace("٫", ".")), iso_date(self.date),
                self.reference.text(), self.supplier.text(), self.notes.text(), self.expiry.text().strip(),
            )
            self.amount.clear()
            QMessageBox.information(self, "الوارد", f"تم تسجيل العملية رقم {number}.")
        except InvalidOperation:
            QMessageBox.warning(self, "الوارد", "أدخل كمية رقمية صحيحة.")
        except (ValueError, PermissionError, sqlite3.Error) as error:
            show_error(self, error)


class IssueView(QWidget):
    def __init__(self, inventory, session):
        super().__init__()
        self.inventory, self.session = inventory, session
        layout = QVBoxLayout(self)
        self.heading = QLabel()
        layout.addWidget(self.heading)
        form = QFormLayout()
        layout.addLayout(form)
        self.unit, self.assignment = QComboBox(), QComboBox()
        self.beneficiaries, self.days = QSpinBox(), QSpinBox()
        for field in (self.beneficiaries, self.days):
            field.setRange(1, 999999)
        self.date = today_input()
        for label, widget in (
            ("الوحدة", self.unit), ("نوع التعيين", self.assignment), ("عدد المستفيدين", self.beneficiaries),
            ("عدد الأيام", self.days), ("تاريخ الصرف", self.date),
        ):
            form.addRow(label, widget)
        self.review = QTableWidget(0, 4)
        self.review.setHorizontalHeaderLabels(("الصنف", "نصيب الفرد", "وحدة القياس", "الكمية"))
        self.review.setEditTriggers(QTableWidget.EditTrigger.NoEditTriggers)
        layout.addWidget(self.review)
        self.approve = QPushButton("اعتماد الصرف")
        self.approve.clicked.connect(self.approve_issue)
        for label, action in (("تحديث القوائم", self.reload), ("مراجعة الكميات", self.calculate)):
            button = QPushButton(label)
            button.clicked.connect(action)
            layout.addWidget(button)
        layout.addWidget(self.approve)
        for signal in (self.unit.currentIndexChanged, self.assignment.currentIndexChanged,
                       self.beneficiaries.valueChanged, self.days.valueChanged, self.date.dateChanged):
            signal.connect(self.invalidate)
        self.reload()

    def invalidate(self):
        self.heading.setText(
            f"<center><b>صرف {escape(self.unit.currentText())} {iso_date(self.date)}</b></center><hr>"
        )
        self.lines = None
        self.review.setRowCount(0)
        self.approve.setEnabled(False)

    def reload(self):
        with closing(self.inventory.accounts.connect()) as db:
            populate(self.unit, db.execute(
                "SELECT id, name FROM units WHERE ? IS NULL OR id = ? ORDER BY name",
                (self.session.unit_id, self.session.unit_id),
            ))
            populate(self.assignment, db.execute(
                "SELECT id, name FROM assignment_types WHERE active = 1 ORDER BY name"
            ))
        self.invalidate()

    def selection(self):
        return (self.session, self.unit.currentData(), self.assignment.currentData(),
                self.beneficiaries.value(), self.days.value())

    def calculate(self):
        try:
            self.lines = self.inventory.preview(*self.selection())
            self.review.setRowCount(len(self.lines))
            for row, (_, name, portion, measure, quantity, _, _) in enumerate(self.lines):
                for column, value in enumerate((name, portion, measure, quantity)):
                    self.review.setItem(row, column, QTableWidgetItem(str(value)))
            self.approve.setEnabled(True)
        except (ValueError, PermissionError, sqlite3.Error) as error:
            self.invalidate()
            show_error(self, error)

    def approve_issue(self):
        if self.lines is None:
            return
        if QMessageBox.question(self, "تأكيد", "اعتماد العملية وخصم الكميات؟") != QMessageBox.StandardButton.Yes:
            return
        try:
            number = self.inventory.issue(*self.selection(), iso_date(self.date), self.lines)
        except (ValueError, PermissionError, sqlite3.Error) as error:
            self.invalidate()
            show_error(self, error)
        else:
            self.invalidate()
            QMessageBox.information(self, "الصرف", f"تم تسجيل العملية رقم {number}.")


class IssueHistory(QWidget):
    def __init__(self, inventory, session):
        super().__init__()
        self.inventory, self.session = inventory, session
        layout = QVBoxLayout(self)
        labels = ("رقم العملية", "التاريخ", "الوحدة", "التعيين", "المستفيدون", "الأيام", "الصنف", "الكمية", "القياس")
        self.table = QTableWidget(0, len(labels))
        self.table.setHorizontalHeaderLabels(labels)
        self.table.setEditTriggers(QTableWidget.EditTrigger.NoEditTriggers)
        layout.addWidget(self.table)
        self.table.setSelectionBehavior(QTableWidget.SelectionBehavior.SelectRows)
        for label, pdf in (("حفظ إذن الصرف PDF", True), ("طباعة إذن الصرف", False)):
            button = QPushButton(label)
            button.clicked.connect(lambda checked=False, pdf=pdf: self.output(pdf))
            layout.addWidget(button)
        refresh = QPushButton("تحديث السجل")
        refresh.clicked.connect(self.refresh)
        layout.addWidget(refresh)
        self.refresh()

    def output(self, pdf):
        row = self.table.currentRow()
        if row < 0:
            QMessageBox.warning(self, "إذن الصرف", "اختر عملية من السجل أولًا.")
            return
        number = self.table.item(row, 0).text()
        try:
            rows = [entry for entry in self.inventory.history(self.session) if str(entry[0]) == number]
        except (PermissionError, sqlite3.Error) as error:
            show_error(self, error)
            return
        if rows:
            print_voucher(self, rows, pdf)

    def refresh(self):
        try:
            rows = self.inventory.history(self.session)
        except (PermissionError, sqlite3.Error) as error:
            show_error(self, error)
            return
        self.table.setRowCount(len(rows))
        for row, values in enumerate(rows):
            for column, value in enumerate(values):
                self.table.setItem(row, column, QTableWidgetItem(str(value)))
