import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warehouse_flutter/warehouse_store.dart';

void main() {
  sqfliteFfiInit();

  test('persists Arabic names and rejects blank and duplicate names', () async {
    final directory = await Directory.systemTemp.createTemp('warehouse_test_');
    addTearDown(() => directory.delete(recursive: true));
    final filename = path.join(directory.path, 'warehouse.sqlite3');
    final store = await WarehouseStore.open(filename);
    try {
      expect(await store.list(), isEmpty);
      expect(await store.add('  المستودع الرئيسي  '), isTrue);
      expect(await store.add('المستودع الرئيسي'), isFalse);
      await expectLater(store.add('  '), throwsArgumentError);
    } finally {
      await store.close();
    }

    final reopened = await WarehouseStore.open(filename);
    try {
      expect((await reopened.list()).single.name, 'المستودع الرئيسي');
    } finally {
      await reopened.close();
    }
  });

  test('keeps existing warehouse IDs and leaves other tables intact', () async {
    final directory = await Directory.systemTemp.createTemp(
      'warehouse_existing_',
    );
    addTearDown(() => directory.delete(recursive: true));
    final filename = path.join(directory.path, 'warehouse.sqlite3');
    final seeded = await databaseFactoryFfi.openDatabase(filename);
    await seeded.execute(
      'CREATE TABLE warehouses (id INTEGER PRIMARY KEY, name TEXT UNIQUE)',
    );
    await seeded.execute("INSERT INTO warehouses VALUES (42, 'مستودع قديم')");
    await seeded.execute('CREATE TABLE units (id INTEGER PRIMARY KEY)');
    await seeded.execute('INSERT INTO units VALUES (7)');

    await seeded.close();
    final store = await WarehouseStore.open(filename);
    try {
      expect((await store.list()).single.id, 42);
      expect(await store.add('مستودع جديد'), isTrue);
    } finally {
      await store.close();
    }
    final checked = await databaseFactoryFfi.openDatabase(filename);
    try {
      expect((await checked.query('units')).single['id'], 7);
    } finally {
      await checked.close();
    }
  });
}
