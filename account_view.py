"""Qt login, first-run setup and account administration."""

from contextlib import closing
import sqlite3

from PySide6.QtWidgets import (
    QComboBox, QDialog, QDialogButtonBox, QFormLayout, QInputDialog, QLabel, QLineEdit,
    QMessageBox, QPushButton, QVBoxLayout, QWidget,
)


def show_error(parent, error):
    if isinstance(error, sqlite3.IntegrityError):
        message = "الاسم أو الحساب مستخدم بالفعل، أو البيانات المرتبطة غير متاحة."
    elif isinstance(error, sqlite3.Error):
        message = "تعذّر تنفيذ العملية في قاعدة البيانات."
    else:
        message = str(error)
    QMessageBox.warning(parent, "الحسابات", message)


def password_field():
    widget = QLineEdit()
    widget.setEchoMode(QLineEdit.EchoMode.Password)
    return widget


class LoginDialog(QDialog):
    def __init__(self, accounts):
        super().__init__()
        self.accounts = accounts
        self.session = None
        self.setup = accounts.needs_setup()
        self.setWindowTitle("إعداد مدير النظام" if self.setup else "تسجيل الدخول")
        self.username = QLineEdit()
        self.password = password_field()
        form = QFormLayout(self)
        form.addRow("اسم المستخدم", self.username)
        form.addRow("كلمة المرور", self.password)
        buttons = QDialogButtonBox(QDialogButtonBox.StandardButton.Ok | QDialogButtonBox.StandardButton.Cancel)
        buttons.accepted.connect(self.submit)
        buttons.rejected.connect(self.reject)
        form.addRow(buttons)
        if not self.setup:
            register = QPushButton("تسجيل وحدة")
            register.clicked.connect(self.register)
            form.addRow(register)

    def submit(self):
        username, password = self.username.text(), self.password.text()
        try:
            if self.setup:
                self.accounts.bootstrap_admin(username, password)
                self.setup = False
            self.session = self.accounts.sign_in(username, password)
            if self.session:
                self.accept()
            else:
                show_error(self, ValueError("بيانات الدخول غير صحيحة أو الحساب متوقف."))
        except (ValueError, PermissionError, sqlite3.Error) as error:
            show_error(self, error)

    def register(self):
        UnitDialog(self.accounts, self).exec()


class UnitDialog(QDialog):
    def __init__(self, accounts, parent):
        super().__init__(parent)
        self.accounts = accounts
        self.setWindowTitle("تسجيل وحدة")
        form = QFormLayout(self)
        self.name = QLineEdit()
        self.commander = QLineEdit()
        self.warehouse = QComboBox()
        with closing(accounts.connect()) as db:
            for key, name in db.execute("SELECT id, name FROM warehouses ORDER BY name"):
                self.warehouse.addItem(name, key)
        self.username = QLineEdit()
        self.password = password_field()
        for label, field in (
            ("اسم الوحدة", self.name), ("اسم القائد", self.commander),
            ("المستودع", self.warehouse), ("اسم المستخدم", self.username),
            ("كلمة المرور", self.password),
        ):
            form.addRow(label, field)
        save = QPushButton("تسجيل")
        save.clicked.connect(self.save)
        form.addRow(save)

    def save(self):
        try:
            self.accounts.register_unit(
                self.name.text(), self.commander.text(), self.warehouse.currentData(),
                self.username.text(), self.password.text(),
            )
            self.accept()
        except (ValueError, sqlite3.Error) as error:
            show_error(self, error)


class AccountView(QWidget):
    def __init__(self, accounts, session):
        super().__init__()
        self.accounts = accounts
        self.session = session
        layout = QVBoxLayout(self)
        change = QPushButton("تغيير كلمة المرور")
        change.clicked.connect(self.change_password)
        layout.addWidget(change)

        if session.role == "admin":
            manager = QPushButton("إضافة مسؤول مستودع")
            manager.clicked.connect(self.add_manager)
            layout.addWidget(manager)
            self.units = QComboBox()
            layout.addWidget(QLabel("حسابات الوحدات"))
            layout.addWidget(self.units)
            for label, active in (("تعطيل حساب الوحدة", False), ("تفعيل حساب الوحدة", True)):
                button = QPushButton(label)
                button.clicked.connect(lambda checked=False, active=active: self.set_active(active))
                layout.addWidget(button)
            self.refresh()
        layout.addStretch()

    def refresh(self):
        self.units.clear()
        for key, name, commander, warehouse, active in self.accounts.list_units(self.session):
            status = "مفعّل" if active else "متوقف"
            self.units.addItem(f"{name} — {commander} — {warehouse} — {status}", key)

    def set_active(self, active):
        unit_id = self.units.currentData()
        if unit_id is None:
            return
        if QMessageBox.question(self, "تأكيد", "تغيير حالة حساب الوحدة؟") != QMessageBox.StandardButton.Yes:
            return
        try:
            self.accounts.set_unit_active(self.session, unit_id, active)
            self.refresh()
        except (PermissionError, sqlite3.Error) as error:
            show_error(self, error)

    def add_manager(self):
        username, ok = QInputDialog.getText(self, "مسؤول المستودع", "اسم المستخدم")
        if not ok:
            return
        password, ok = QInputDialog.getText(self, "مسؤول المستودع", "كلمة المرور", QLineEdit.EchoMode.Password)
        if ok:
            try:
                self.accounts.create_manager(self.session, username, password)
            except (ValueError, PermissionError, sqlite3.Error) as error:
                show_error(self, error)

    def change_password(self):
        current, ok = QInputDialog.getText(self, "كلمة المرور", "كلمة المرور الحالية", QLineEdit.EchoMode.Password)
        if not ok:
            return
        new, ok = QInputDialog.getText(self, "كلمة المرور", "كلمة المرور الجديدة", QLineEdit.EchoMode.Password)
        if ok:
            try:
                self.accounts.change_password(self.session, current, new)
            except (ValueError, PermissionError, sqlite3.Error) as error:
                show_error(self, error)
            else:
                QMessageBox.information(self, "الحسابات", "تم تغيير كلمة المرور.")
