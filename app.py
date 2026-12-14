"""Arabic desktop entry point."""

import sqlite3
import sys
from pathlib import Path

from PySide6.QtCore import Qt, QStandardPaths
from PySide6.QtWidgets import (
    QApplication, QLabel, QLineEdit, QListWidget, QMessageBox,
    QPushButton, QTabWidget, QVBoxLayout, QWidget,
)

from account_view import AccountView, LoginDialog
from accounts import Accounts
from backup_view import BackupView
from catalog import Catalog
from catalog_view import CatalogView
from internal_view import InternalView
from inventory import Inventory
from inventory_view import IssueHistory, IssueView, ReceiptView
from reports_view import PeriodReports, StockOverview
from storage import WarehouseDirectory


class WarehouseWindow(QWidget):
    def __init__(self, directory: WarehouseDirectory):
        super().__init__()
        self.directory = directory
        self.setWindowTitle("نظام إدارة المستودعات الغذائية")
        self.resize(600, 400)
        self.names = QListWidget()
        self.name_input = QLineEdit()
        self.name_input.setPlaceholderText("اسم المستودع")
        self.name_input.setAccessibleName("اسم المستودع")

        add_button = QPushButton("إضافة مستودع")
        add_button.clicked.connect(self.add_warehouse)
        self.name_input.returnPressed.connect(self.add_warehouse)

        layout = QVBoxLayout(self)
        layout.addWidget(QLabel("المستودعات"))
        layout.addWidget(self.names)
        layout.addWidget(self.name_input)
        layout.addWidget(add_button)
        self.refresh()

    def refresh(self):
        names = self.directory.names()
        self.names.clear()
        self.names.addItems(names)

    def add_warehouse(self):
        try:
            if not self.directory.add(self.name_input.text()):
                QMessageBox.information(self, "المستودعات", "اسم المستودع موجود بالفعل.")
                return
            self.name_input.clear()
            self.refresh()
        except ValueError as error:
            QMessageBox.warning(self, "المستودعات", str(error))
        except sqlite3.Error:
            QMessageBox.critical(self, "المستودعات", "تعذّر الوصول إلى قاعدة البيانات.")


def main() -> int:
    app = QApplication(sys.argv)
    app.setOrganizationName("FoodWarehouse")
    app.setApplicationName("FoodWarehouseDesktop")
    app.setLayoutDirection(Qt.LayoutDirection.RightToLeft)
    data_dir = QStandardPaths.writableLocation(QStandardPaths.StandardLocation.AppLocalDataLocation)
    try:
        if not data_dir:
            raise OSError("Application data directory unavailable")
        database_path = Path(data_dir) / "warehouse.sqlite3"
        directory = WarehouseDirectory(database_path)
        accounts = Accounts(database_path)
        login = LoginDialog(accounts)
        if not login.exec():
            return 0
        session = login.session
        catalog = Catalog(database_path)
        inventory = Inventory(accounts)
        window = QTabWidget()
        window.setWindowTitle("نظام إدارة المستودعات الغذائية")
        window.resize(820, 680)
        if session.role == "admin":
            window.addTab(WarehouseWindow(directory), "المستودعات")
            window.addTab(CatalogView(catalog), "الأصناف والتعيين")
        if session.role in ("admin", "manager"):
            window.addTab(StockOverview(inventory, session), "أرصدة المخزون")
            window.addTab(PeriodReports(inventory, session), "التقارير")
            window.addTab(ReceiptView(inventory, session), "الوارد")
            window.addTab(InternalView(inventory, session, "consumption"), "الاستهلاك الداخلي")
        if session.role == "admin":
            window.addTab(InternalView(inventory, session, "production"), "الإنتاج")
        window.addTab(IssueView(inventory, session), "الصرف")
        window.addTab(IssueHistory(inventory, session), "سجل الصرف")
        window.addTab(AccountView(accounts, session), "الحساب")
        if session.role == "admin":
            window.addTab(BackupView(accounts, session), "النسخ الاحتياطي")
    except (OSError, sqlite3.Error):
        QMessageBox.critical(None, "المستودعات", "تعذّر فتح قاعدة بيانات التطبيق.")
        return 1
    window.show()
    return app.exec()


if __name__ == "__main__":
    sys.exit(main())
