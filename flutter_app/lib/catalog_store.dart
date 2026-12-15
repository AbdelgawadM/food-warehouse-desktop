import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const catalogMeasures = ['جرام', 'كيلوجرام', 'ملليلتر', 'لتر', 'قطعة', 'عبوة'];

typedef CatalogEntry = ({int id, String name, bool active});
typedef PortionEntry = ({String item, String amount, String measure});

class CatalogStore {
  CatalogStore(this._database);

  final Database _database;

  Future<void> initialize() async {
    await _database.transaction((txn) async {
      await txn.execute('''
        CREATE TABLE IF NOT EXISTS items (
          id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE
        )
      ''');
      await txn.execute('''
        CREATE TABLE IF NOT EXISTS assignment_types (
          id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE,
          active INTEGER NOT NULL DEFAULT 1 CHECK (active IN (0, 1))
        )
      ''');
      await txn.execute('''
        CREATE TABLE IF NOT EXISTS assignment_items (
          assignment_id INTEGER NOT NULL REFERENCES assignment_types(id) ON DELETE CASCADE,
          item_id INTEGER NOT NULL REFERENCES items(id),
          amount TEXT NOT NULL, measure TEXT NOT NULL,
          PRIMARY KEY (assignment_id, item_id)
        )
      ''');
      await txn.execute('''
        CREATE TABLE IF NOT EXISTS portion_history (
          id INTEGER PRIMARY KEY,
          assignment_id INTEGER NOT NULL REFERENCES assignment_types(id),
          item_id INTEGER NOT NULL REFERENCES items(id),
          old_amount TEXT NOT NULL, old_measure TEXT NOT NULL,
          new_amount TEXT NOT NULL, new_measure TEXT NOT NULL,
          changed_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
        )
      ''');
    });
  }

  Future<List<CatalogEntry>> entries({required bool assignments}) async {
    final rows = await _database.query(
      assignments ? 'assignment_types' : 'items',
      orderBy: 'name, id',
    );
    return [
      for (final row in rows)
        (id: row['id'] as int, name: row['name'] as String,
         active: !assignments || row['active'] == 1),
    ];
  }

  Future<void> saveName(
    String rawName, {
    required bool assignment,
    int? id,
    bool active = true,
  }) async {
    final name = rawName.trim();
    if (name.isEmpty) throw const FormatException('أدخل اسمًا صالحًا.');
    final table = assignment ? 'assignment_types' : 'items';
    final values = {'name': name, if (assignment) 'active': active ? 1 : 0};
    if (id == null) {
      await _database.insert(table, values);
    } else {
      final count = await _database.update(table, values, where: 'id = ?', whereArgs: [id]);
      if (count != 1) throw const FormatException('السجل غير متاح.');
    }
  }

  Future<List<PortionEntry>> portions(int assignment) async {
    final rows = await _database.rawQuery('''
      SELECT items.name, amount, measure FROM assignment_items
      JOIN items ON items.id = item_id WHERE assignment_id = ? ORDER BY items.name
    ''', [assignment]);
    return [
      for (final row in rows)
        (item: row['name'] as String, amount: row['amount'] as String,
         measure: row['measure'] as String),
    ];
  }

  Future<List<String>> history(int assignment) async {
    final rows = await _database.rawQuery('''
      SELECT items.name, old_amount, old_measure, new_amount, new_measure, changed_at
      FROM portion_history JOIN items ON items.id = item_id
      WHERE assignment_id = ? ORDER BY portion_history.id DESC
    ''', [assignment]);
    return [
      for (final row in rows)
        "${row['name']}: ${row['old_amount']} ${row['old_measure']} ← "
        "${row['new_amount']} ${row['new_measure']} · ${row['changed_at']} UTC",
    ];
  }

  static String decimal(String text) {
    var amount = text.trim().replaceAll('٫', '.');
    for (var digit = 0; digit < 10; digit++) {
      amount = amount
          .replaceAll(String.fromCharCode(0x660 + digit), '$digit')
          .replaceAll(String.fromCharCode(0x6F0 + digit), '$digit');
    }
    if (!RegExp(r'^(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)$').hasMatch(amount) ||
        !RegExp('[1-9]').hasMatch(amount)) {
      throw const FormatException('أدخل نصيبًا رقميًا أكبر من صفر.');
    }
    final parts = amount.split('.');
    final whole = parts.first.replaceFirst(RegExp(r'^0+'), '');
    final fraction = parts.length == 2
        ? parts.last.replaceFirst(RegExp(r'0+$'), '')
        : '';
    return '${whole.isEmpty ? '0' : whole}${fraction.isEmpty ? '' : '.$fraction'}';
  }

  Future<void> savePortion(int assignment, int item, String rawAmount, String measure) async {
    final amount = decimal(rawAmount);
    if (!catalogMeasures.contains(measure)) {
      throw const FormatException('اختر وحدة قياس صالحة.');
    }
    await _database.transaction((txn) async {
      final old = await txn.query('assignment_items', where: 'assignment_id = ? AND item_id = ?',
          whereArgs: [assignment, item]);
      if (old.isNotEmpty) {
        final previous = old.single;
        final oldAmount = previous['amount'] as String;
        if (_sameAmount(oldAmount, amount) && previous['measure'] == measure) return;
        await txn.insert('portion_history', {
          'assignment_id': assignment, 'item_id': item,
          'old_amount': oldAmount, 'old_measure': previous['measure'],
          'new_amount': amount, 'new_measure': measure,
        });
      }
      await txn.rawInsert('''
        INSERT INTO assignment_items (assignment_id, item_id, amount, measure)
        VALUES (?, ?, ?, ?) ON CONFLICT(assignment_id, item_id)
        DO UPDATE SET amount = excluded.amount, measure = excluded.measure
      ''', [assignment, item, amount, measure]);
    });
  }

  static bool _sameAmount(String oldAmount, String amount) {
    try {
      return decimal(oldAmount) == amount;
    } on FormatException {
      return oldAmount == amount;
    }
  }
}
