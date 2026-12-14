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


class PeriodReports(QWidget):
    """Read-only reports over actual committed stock movements."""

    REPORTS = (
        ("التخزين", ("رقم العملية", "التاريخ", "المستودع", "نوع التعيين", "الصنف", "الكمية",
                     "القياس", "المورد", "المستند")),
        ("الصرف التفصيلي", ("رقم العملية", "التاريخ", "الوحدة", "نوع التعيين", "المستفيدون",
                            "الأيام", "الصنف", "الكمية", "القياس")),
        ("إجمالي صرف الوحدات", ()),
        ("الاستهلاك الداخلي", ("رقم العملية", "التاريخ", "المستودع", "المستفيدون", "الصنف", "الكمية", "القياس")),
    )

    def __init__(self, inventory, session):
        super().__init__()
        from PySide6.QtCore import QDate
        from PySide6.QtWidgets import QComboBox, QDateEdit, QFormLayout, QLineEdit

        self.inventory, self.session = inventory, session
        layout = QVBoxLayout(self)
        form = QFormLayout()
        layout.addLayout(form)
        self.report = QComboBox()
        self.report.addItems([name for name, _ in self.REPORTS])
        self.start, self.end = QDateEdit(QDate.currentDate()), QDateEdit(QDate.currentDate())
        self.start.setDate(QDate.currentDate().addDays(1 - QDate.currentDate().day()))
        for field in (self.start, self.end):
            field.setCalendarPopup(True)
        self.period = QComboBox()
        self.period.addItems(("شهري", "يومي", "أسبوعي", "سنوي", "مخصص"))
        self.search = QLineEdit()
        self.summary = QLabel()
        for label, field in (("التقرير", self.report), ("الفترة", self.period), ("من", self.start),
                             ("إلى", self.end), ("بحث بالصنف أو الوحدة", self.search)):
            form.addRow(label, field)
        self.period.currentIndexChanged.connect(self.set_period)
        self.table = QTableWidget()
        self.table.setEditTriggers(QTableWidget.EditTrigger.NoEditTriggers)
        layout.addWidget(self.summary)
        layout.addWidget(self.table)
        for label, callback in (("عرض التقرير", self.refresh), ("Excel", self.save_excel),
                                ("حفظ PDF", lambda: self.print_report(True)), ("طباعة", lambda: self.print_report(False))):
            button = QPushButton(label)
            button.clicked.connect(callback)
            layout.addWidget(button)
        self.refresh()

    def set_period(self, index):
        from PySide6.QtCore import QDate

        now = QDate.currentDate()
        start = {
            0: QDate(now.year(), now.month(), 1),
            1: now,
            2: now.addDays(1 - now.dayOfWeek()),
            3: QDate(now.year(), 1, 1),
        }.get(index)
        if start is not None:
            self.start.setDate(start)
            self.end.setDate(now)

    def read_rows(self):
        from collections import defaultdict
        from decimal import Decimal

        start, end = (field.date().toString("yyyy-MM-dd") for field in (self.start, self.end))
        if start > end:
            raise ValueError("تاريخ البداية يجب أن يسبق تاريخ النهاية.")
        index = self.report.currentIndex()
        title, headers = self.REPORTS[index]
        needle = self.search.text().strip().casefold()
        with closing(self.inventory.accounts.connect()) as db:
            Accounts.require(db, self.session, "admin", "manager")
            if index == 0:
                rows = db.execute("""
                    SELECT d.id, operation_date, warehouses.name, assignment_types.name,
                           items.name, amount, measure, supplier, reference
                    FROM stock_documents d JOIN stock_lines l ON l.document_id = d.id
                    JOIN items ON items.id = l.item_id JOIN warehouses ON warehouses.id = warehouse_id
                    JOIN assignment_types ON assignment_types.id = assignment_id
                    WHERE d.kind = 'receipt' AND operation_date BETWEEN ? AND ?
                    ORDER BY operation_date, d.id, l.id
                """, (start, end)).fetchall()
                rows = [row for row in rows if needle in row[4].casefold()]
            elif index in (1, 2):
                rows = db.execute("""
                    SELECT d.id, operation_date, units.name, assignment_types.name, beneficiaries,
                           days, items.name, amount, measure, base_amount, base_measure
                    FROM stock_documents d JOIN stock_lines l ON l.document_id = d.id
                    JOIN items ON items.id = l.item_id JOIN units ON units.id = unit_id
                    JOIN assignment_types ON assignment_types.id = assignment_id
                    WHERE d.kind = 'issue' AND operation_date BETWEEN ? AND ?
                    ORDER BY operation_date, d.id, l.id
                """, (start, end)).fetchall()
                rows = [row for row in rows if needle in row[2].casefold() or needle in row[6].casefold()]
                if index == 2:
                    grouped = defaultdict(lambda: defaultdict(Decimal))
                    columns = sorted({(row[6], row[10]) for row in rows})
                    for row in rows:
                        grouped[row[2]][row[6], row[10]] += Decimal(row[9])
                    headers = ("الوحدة", *(f"{name} ({measure})" for name, measure in columns))
                    rows = [(unit, *(grouped[unit][column] for column in columns)) for unit in sorted(grouped)]
                else:
                    rows = [row[:9] for row in rows]
            else:
                rows = db.execute("""
                    SELECT d.id, operation_date, warehouses.name, beneficiaries, items.name, amount, measure
                    FROM internal_documents d JOIN internal_lines l ON d.id = document_id
                    JOIN warehouses ON warehouses.id = warehouse_id JOIN items ON items.id = item_id
                    WHERE kind = 'consumption' AND operation_date BETWEEN ? AND ?
                    ORDER BY operation_date, d.id, l.id
                """, (start, end)).fetchall()
                rows = [row for row in rows if needle in row[4].casefold()]
        return f"{title} | {start} — {end}", headers, rows

    def refresh(self):
        from account_view import show_error
        try:
            title, headers, rows = self.read_rows()
        except (ValueError, PermissionError) as error:
            show_error(self, error)
            return
        self.summary.setText(f"{title} | عدد الصفوف {len(rows)}")
        self.table.setRowCount(len(rows))
        self.table.setColumnCount(len(headers))
        self.table.setHorizontalHeaderLabels(headers)
        for index, row in enumerate(rows):
            for column, value in enumerate(row):
                self.table.setItem(index, column, QTableWidgetItem("" if value is None else str(value)))

    def save_excel(self):
        from openpyxl import Workbook
        from account_view import show_error

        try:
            title, headers, rows = self.read_rows()
            filename, _ = QFileDialog.getSaveFileName(self, "حفظ Excel", "report.xlsx", "Excel (*.xlsx)")
            if not filename:
                return
            book = Workbook()
            sheet = book.active
            sheet.sheet_view.rightToLeft = True
            sheet.append([title])
            sheet.append(headers)
            for index, row in enumerate(rows, 3):
                for column, value in enumerate(row, 1):
                    cell = sheet.cell(index, column, value)
                    if isinstance(value, str):
                        cell.data_type = "s"
            book.save(filename if filename.lower().endswith(".xlsx") else filename + ".xlsx")
        except (OSError, ValueError, PermissionError) as error:
            show_error(self, error)

    def print_report(self, pdf):
        from account_view import show_error
        try:
            title, headers, rows = self.read_rows()
        except (ValueError, PermissionError) as error:
            show_error(self, error)
            return
        printer = QPrinter(QPrinter.PrinterMode.HighResolution)
        printer.setPageOrientation(QPageLayout.Orientation.Landscape)
        if pdf:
            filename, _ = QFileDialog.getSaveFileName(self, "حفظ PDF", "report.pdf", "PDF (*.pdf)")
            if not filename:
                return
            printer.setOutputFormat(QPrinter.OutputFormat.PdfFormat)
            printer.setOutputFileName(filename if filename.lower().endswith(".pdf") else filename + ".pdf")
        elif not QPrintDialog(printer, self).exec():
            return
        document = QTextDocument()
        heading = "".join(f"<th>{escape(str(cell))}</th>" for cell in headers)
        body = "".join("<tr>" + "".join(f"<td>{escape(str(cell if cell is not None else ''))}</td>"
                                       for cell in row) + "</tr>" for row in rows)
        document.setHtml(f'<div dir="rtl"><h2>{escape(title)}</h2><table border="1" cellspacing="0" '
                         f'cellpadding="3" width="100%"><tr>{heading}</tr>{body}</table></div>')
        document.print_(printer)
