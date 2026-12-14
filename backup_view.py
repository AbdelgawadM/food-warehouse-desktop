"""Administrative SQLite backup and restore."""

import sqlite3
from contextlib import closing
from pathlib import Path
from tempfile import NamedTemporaryFile

from PySide6.QtWidgets import QFileDialog, QMessageBox, QPushButton, QVBoxLayout, QWidget

from account_view import show_error
from accounts import Accounts


def copy_database(source, destination):
    if source.resolve() == destination.resolve():
        raise ValueError("اختر ملفًا مختلفًا عن قاعدة البيانات الحالية.")
    with closing(sqlite3.connect(source.as_uri() + "?mode=ro", uri=True)) as src:
        with closing(sqlite3.connect(destination)) as dst:
            src.backup(dst)


def backup_database(accounts, session, destination):
    with closing(accounts.connect()) as db:
        Accounts.require(db, session, "admin")
    if destination.resolve() == accounts.path.resolve():
        raise ValueError("اختر ملفًا مختلفًا عن قاعدة البيانات الحالية.")
    with NamedTemporaryFile(dir=destination.parent, suffix=".sqlite3", delete=False) as handle:
        temporary = Path(handle.name)
    try:
        copy_database(accounts.path.resolve(), temporary)
        temporary.replace(destination)
    finally:
        temporary.unlink(missing_ok=True)


def restore_database(accounts, session, source):
    with closing(accounts.connect()) as db:
        Accounts.require(db, session, "admin")
        expected = {row[0] for row in db.execute(
            "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'"
        )}
    if source.resolve() == accounts.path.resolve():
        raise ValueError("اختر ملف نسخة احتياطية مختلفًا.")
    with NamedTemporaryFile(suffix=".sqlite3", delete=False) as handle:
        snapshot = Path(handle.name)
    try:
        copy_database(source.resolve(), snapshot)
        with closing(sqlite3.connect(snapshot)) as db:
            actual = {row[0] for row in db.execute("SELECT name FROM sqlite_master WHERE type = 'table'")}
            if not expected <= actual or db.execute("PRAGMA quick_check").fetchone() != ("ok",):
                raise ValueError("ملف النسخة الاحتياطية غير صالح أو من إصدار مختلف.")
            if db.execute("PRAGMA foreign_key_check").fetchone():
                raise ValueError("النسخة الاحتياطية تحتوي على مراجع بيانات غير صالحة.")
            if db.execute("SELECT 1 FROM users WHERE role = 'admin' AND active = 1").fetchone() is None:
                raise ValueError("النسخة لا تحتوي على حساب مدير مفعّل.")
        copy_database(snapshot, accounts.path)
    finally:
        snapshot.unlink(missing_ok=True)


class BackupView(QWidget):
    def __init__(self, accounts, session):
        super().__init__()
        self.accounts, self.session = accounts, session
        layout = QVBoxLayout(self)
        for label, action in (("إنشاء نسخة احتياطية", self.backup), ("استعادة نسخة احتياطية", self.restore)):
            button = QPushButton(label)
            button.clicked.connect(action)
            layout.addWidget(button)
        layout.addStretch()

    def backup(self):
        filename, _ = QFileDialog.getSaveFileName(self, "حفظ النسخة", "warehouse-backup.sqlite3", "SQLite (*.sqlite3)")
        if not filename:
            return
        try:
            backup_database(self.accounts, self.session, Path(filename))
        except (OSError, ValueError, PermissionError, sqlite3.Error) as error:
            show_error(self, error)
        else:
            QMessageBox.information(self, "النسخ الاحتياطي", "تم حفظ النسخة الاحتياطية.")

    def restore(self):
        filename, _ = QFileDialog.getOpenFileName(self, "اختيار النسخة", "", "SQLite (*.sqlite3)")
        if not filename:
            return
        if QMessageBox.question(
            self, "تأكيد الاستعادة", "ستحل النسخة المختارة محل البيانات الحالية ويُغلق التطبيق. متابعة؟"
        ) != QMessageBox.StandardButton.Yes:
            return
        try:
            restore_database(self.accounts, self.session, Path(filename))
        except (OSError, ValueError, PermissionError, sqlite3.Error) as error:
            show_error(self, error)
        else:
            QMessageBox.information(self, "النسخ الاحتياطي", "تمت الاستعادة. افتح البرنامج وسجّل الدخول من جديد.")
            self.window().close()
