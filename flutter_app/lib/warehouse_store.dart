import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class Warehouse {
  const Warehouse(this.id, this.name);

  final int id;
  final String name;
}

class WarehouseStore {
  WarehouseStore(this._database);

  final Database _database;

  static Future<WarehouseStore> open(String path) async {
    final database = await databaseFactoryFfi.openDatabase(path);
    try {
      await database.execute('PRAGMA foreign_keys = ON');
      await database.execute('''
        CREATE TABLE IF NOT EXISTS warehouses (
          id INTEGER PRIMARY KEY,
          name TEXT NOT NULL UNIQUE CHECK (length(trim(name)) > 0)
        )
      ''');
      return WarehouseStore(database);
    } catch (_) {
      await database.close();
      rethrow;
    }
  }

  Future<List<Warehouse>> list() async {
    final rows = await _database.query('warehouses', orderBy: 'name, id');
    return [
      for (final row in rows)
        Warehouse(row['id'] as int, row['name'] as String),
    ];
  }

  Future<bool> add(String rawName) async {
    final name = rawName.trim();
    if (name.isEmpty) throw ArgumentError.value(rawName, 'name');
    return _database.transaction((transaction) async {
      await transaction.rawInsert(
        'INSERT INTO warehouses (name) VALUES (?) '
        'ON CONFLICT(name) DO NOTHING',
        [name],
      );
      final rows = await transaction.rawQuery('SELECT changes() AS count');
      return rows.single['count'] == 1;
    });
  }

  Future<void> close() => _database.close();
}
