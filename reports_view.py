"""Stock balances and printable Arabic issue vouchers."""

from contextlib import closing
from html import escape

from PySide6.QtGui import QTextDocument
from PySide6.QtPrintSupport import QPrintDialog, QPrinter
from PySide6.QtGui import QPageLayout
from PySide6.QtWidgets import (
    QFileDialog, QLabel, QPushButton, QTableWidget, QTableWidgetItem, QVBoxLayout, QWidget,
)

from accounts import Accounts


class StockOverview(QWidget):
    def __init__(self, inventory, session):
        super().__init__()
        self.inventory, self.session = inventory, session
        layout = QVBoxLayout(self)
        self.summary = QLabel()
        layout.addWidget(self.summary)
        self.table = QTableWidget(0, 4)
        self.table.setHorizontalHeaderLabels(("المستودع", "الصنف", "الرصيد", "القياس"))
        self.table.setEditTriggers(QTableWidget.EditTrigger.NoEditTriggers)
        self.table.setSortingEnabled(True)
        layout.addWidget(self.table)
        button = QPushButton("تحديث الأرصدة")
        button.clicked.connect(self.refresh)
        layout.addWidget(button)
        self.refresh()

    def refresh(self):
        with closing(self.inventory.accounts.connect()) as db, db:
            db.execute("BEGIN")
            Accounts.require(db, self.session, "admin", "manager")
            keys = db.execute("""
                WITH balances(warehouse_id, item_id, base_measure) AS (
                    SELECT d.warehouse_id, l.item_id, l.base_measure
                    FROM stock_lines l JOIN stock_documents d ON d.id = l.document_id
                    UNION
                    SELECT d.warehouse_id, l.item_id, l.base_measure
                    FROM internal_lines l JOIN internal_documents d ON d.id = l.document_id
                )
                SELECT warehouses.name, items.name, balances.warehouse_id, balances.item_id, base_measure
                FROM balances JOIN warehouses ON warehouses.id = balances.warehouse_id
                JOIN items ON items.id = balances.item_id ORDER BY warehouses.name, items.name
            """).fetchall()
            balances = [
                (warehouse, name, self.inventory.balance(db, warehouse_id, item_id, measure), measure)
                for warehouse, name, warehouse_id, item_id, measure in keys
            ]
            count = db.execute("SELECT COUNT(*) FROM items").fetchone()[0]
            unit_count = db.execute("SELECT COUNT(*) FROM units").fetchone()[0]
            monthly = dict(db.execute("""
                SELECT kind, COUNT(*) FROM stock_documents
                WHERE substr(operation_date, 1, 7) = strftime('%Y-%m', 'now', 'localtime')
                GROUP BY kind
            """))
        self.summary.setText(
            f"الأصناف: {count}   |   الوحدات: {unit_count}   |   "
            f"وارد الشهر: {monthly.get('receipt', 0)}   |   صرف الشهر: {monthly.get('issue', 0)}"
        )
        self.table.setSortingEnabled(False)
        self.table.setRowCount(len(balances))
        for row, values in enumerate(balances):
            for column, value in enumerate(values):
                self.table.setItem(row, column, QTableWidgetItem(str(value)))
        self.table.setSortingEnabled(True)


def voucher_document(rows):
    number, operation_date, unit, assignment, beneficiaries, days, *_ = rows[0]
    body = "".join(
        f"<tr><td>{escape(item)}</td><td>{escape(amount)}</td><td>{escape(measure)}</td></tr>"
        for _, _, _, _, _, _, item, amount, measure in rows
    )
    document = QTextDocument()
    document.setHtml(f"""
        <div dir="rtl" style="font-size:12pt">
          <h2 align="center">صرف {escape(unit)} {escape(operation_date)}</h2>
          <hr>
          <p>رقم الإذن {number} &nbsp; | &nbsp; نوع التعيين {escape(assignment)} &nbsp; |
             &nbsp; عدد المستفيدين {beneficiaries} &nbsp; | &nbsp; عدد الأيام {days}</p>
          <table border="1" cellspacing="0" cellpadding="4" width="100%">
            <tr><th>الصنف</th><th>الكمية</th><th>وحدة القياس</th></tr>
            {body}
          </table>
          <p>توقيع المستلم ____________________ &nbsp; &nbsp;
             توقيع المسؤول عن الصرف ____________________</p>
        </div>
    """)
    return document


def print_voucher(parent, rows, pdf):
    printer = QPrinter(QPrinter.PrinterMode.HighResolution)
    printer.setPageOrientation(QPageLayout.Orientation.Landscape)
    if pdf:
        filename, _ = QFileDialog.getSaveFileName(parent, "حفظ إذن الصرف", "issue.pdf", "PDF (*.pdf)")
        if not filename:
            return
        if not filename.lower().endswith(".pdf"):
            filename += ".pdf"
        printer.setOutputFormat(QPrinter.OutputFormat.PdfFormat)
        printer.setOutputFileName(filename)
    elif not QPrintDialog(printer, parent).exec():
        return
    voucher_document(rows).print_(printer)
