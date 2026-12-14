"""Arabic catalog editor."""

import sqlite3
from decimal import Decimal, InvalidOperation

from PySide6.QtCore import Qt
from PySide6.QtWidgets import (
    QCheckBox, QComboBox, QFormLayout, QInputDialog, QLabel, QLineEdit, QMessageBox,
    QPushButton, QTableWidget, QTableWidgetItem, QVBoxLayout, QWidget,
)

from catalog import MEASURES


class CatalogView(QWidget):
    def __init__(self, catalog):
        super().__init__()
        self.catalog = catalog
        self.assignment = QComboBox()
        self.item = QComboBox()
        self.name = QLineEdit()
        self.active = QCheckBox("مفعّل")
        self.amount = QLineEdit()
        self.measure = QComboBox()
        self.measure.addItems(MEASURES)
        self.table = self.make_table(("الصنف", "نصيب الفرد", "الوحدة"))
        self.log = self.make_table(("الصنف", "النصيب السابق", "الوحدة", "النصيب الجديد", "الوحدة", "التاريخ UTC"))

        layout = QVBoxLayout(self)
        form = QFormLayout()
        form.addRow("نوع التعيين", self.assignment)
        form.addRow("الاسم", self.name)
        form.addRow(self.active)
        form.addRow(self.button("إضافة نوع تعيين", self.add_assignment))
        form.addRow(self.button("حفظ بيانات التعيين", self.update_assignment))
        form.addRow("الصنف", self.item)
        form.addRow(self.button("إضافة صنف", self.add_item))
        form.addRow("نصيب الفرد", self.amount)
        form.addRow("وحدة القياس", self.measure)
        form.addRow(self.button("حفظ النصيب", self.save_portion))
        layout.addLayout(form)
        layout.addWidget(QLabel("أصناف التعيين وأنصبتها"))
        layout.addWidget(self.table)
        layout.addWidget(QLabel("سجل تعديل الأنصبة"))
        layout.addWidget(self.log)
        self.assignment.currentIndexChanged.connect(self.show_assignment)
        self.reload()

    @staticmethod
    def button(label, callback):
        widget = QPushButton(label)
        widget.clicked.connect(callback)
        return widget

    @staticmethod
    def make_table(headers):
        table = QTableWidget(0, len(headers))
        table.setHorizontalHeaderLabels(headers)
        table.setEditTriggers(QTableWidget.EditTrigger.NoEditTriggers)
        table.horizontalHeader().setStretchLastSection(True)
        return table

    @staticmethod
    def fill(table, rows):
        table.setRowCount(len(rows))
        for row, values in enumerate(rows):
            for column, value in enumerate(values):
                table.setItem(row, column, QTableWidgetItem(str(value)))

    def reload(self):
        assignment_id = self.assignment.currentData()
        item_id = self.item.currentData()
        self.assignment.blockSignals(True)
        try:
            self.assignment.clear()
            for key, name, active in self.catalog.assignments():
                self.assignment.addItem(name if active else f"{name} (متوقف)", key)
                self.assignment.setItemData(self.assignment.count() - 1, (name, active), Qt.ItemDataRole.UserRole + 1)
            index = self.assignment.findData(assignment_id)
            if index >= 0:
                self.assignment.setCurrentIndex(index)
        finally:
            self.assignment.blockSignals(False)
        self.item.clear()
        for key, name in self.catalog.items():
            self.item.addItem(name, key)
        index = self.item.findData(item_id)
        if index >= 0:
            self.item.setCurrentIndex(index)
        self.show_assignment()

    def show_assignment(self):
        assignment_id = self.assignment.currentData()
        name, active = self.assignment.currentData(Qt.ItemDataRole.UserRole + 1) or ("", False)
        self.name.setText(name)
        self.active.setChecked(bool(active))
        self.fill(self.table, self.catalog.portions(assignment_id))
        self.fill(self.log, self.catalog.history(assignment_id))

    def run_write(self, action):
        try:
            action()
            self.reload()
        except (ValueError, InvalidOperation):
            QMessageBox.warning(self, "راجع البيانات", "أدخل اسمًا أو نصيبًا صالحًا.")
        except sqlite3.IntegrityError:
            QMessageBox.warning(self, "راجع البيانات", "الاسم مكرر أو البيانات غير متاحة.")
        except sqlite3.Error:
            QMessageBox.critical(self, "قاعدة البيانات", "تعذّر حفظ البيانات.")

    def add_assignment(self):
        name, accepted = QInputDialog.getText(self, "نوع تعيين جديد", "الاسم")
        if accepted:
            self.run_write(lambda: self.catalog.save_assignment(name))

    def update_assignment(self):
        key = self.assignment.currentData()
        if key is not None:
            self.run_write(lambda: self.catalog.save_assignment(self.name.text(), key, self.active.isChecked()))

    def add_item(self):
        name, accepted = QInputDialog.getText(self, "صنف جديد", "اسم الصنف")
        if accepted:
            self.run_write(lambda: self.catalog.add_item(name))

    def save_portion(self):
        assignment_id, item_id = self.assignment.currentData(), self.item.currentData()
        if assignment_id is None or item_id is None:
            QMessageBox.warning(self, "راجع البيانات", "اختر نوع التعيين والصنف أولًا.")
            return
        self.run_write(lambda: self.catalog.save_portion(
            assignment_id, item_id, Decimal(self.amount.text().strip().replace("٫", ".")),
            self.measure.currentText(),
        ))
