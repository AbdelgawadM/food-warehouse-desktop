"""SQLite persistence for the warehouse directory."""

import sqlite3
from contextlib import closing
from pathlib import Path


class WarehouseDirectory:
    def __init__(self, database_path: Path):
        self.database_path = database_path
        database_path.parent.mkdir(parents=True, exist_ok=True)
        with closing(self._connect()) as connection, connection:
            connection.execute("""
                CREATE TABLE IF NOT EXISTS warehouses (
                    id INTEGER PRIMARY KEY,
                    name TEXT NOT NULL UNIQUE CHECK (length(trim(name)) > 0)
                )
            """)

    def _connect(self) -> sqlite3.Connection:
        return sqlite3.connect(self.database_path)

    def names(self) -> list[str]:
        with closing(self._connect()) as connection:
            return [
                name
                for (name,) in connection.execute(
                    "SELECT name FROM warehouses ORDER BY name"
                )
            ]

    def add(self, name: str) -> bool:
        name = name.strip()
        if not name:
            raise ValueError("أدخل اسم المستودع.")

        with closing(self._connect()) as connection, connection:
            result = connection.execute(
                "INSERT INTO warehouses (name) VALUES (?) ON CONFLICT(name) DO NOTHING",
                (name,),
            )
            return result.rowcount == 1
