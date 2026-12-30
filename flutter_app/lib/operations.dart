import 'dart:convert';
import 'dart:math';
import 'package:cryptography/cryptography.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'catalog_store.dart';

typedef RowData = Map<String, Object?>;

class Account {
  const Account(this.id, this.username, this.role, this.warehouse, this.unit);
  final int id;
  final String username, role;
  final int? warehouse, unit;
  bool get admin => role == 'admin';
  bool get manager => role == 'manager';
  bool get unitUser => role == 'unit';
}

class Quantity {
  static const scale = 1000000;
  static String base(String unit) => switch (unit) {
    'كيلوجرام' || 'جرام' => 'جرام',
    'لتر' || 'ملليلتر' => 'ملليلتر',
    'قطعة' || 'عبوة' => unit,
    _ => throw const FormatException('وحدة قياس غير صالحة'),
  };
  static int parse(String value, String unit) {
    final decimal = CatalogStore.decimal(value);
    final parts = decimal.split('.');
    final fraction = parts.length > 1 ? parts[1] : '';
    if (fraction.length > 6) throw const FormatException('الحد الأقصى 6 خانات عشرية');
    final factor = unit == 'كيلوجرام' || unit == 'لتر' ? 1000 : 1;
    base(unit);
    final n = (BigInt.parse(parts[0]) * BigInt.from(scale) +
        BigInt.parse(fraction.padRight(6, '0'))) * BigInt.from(factor);
    if (n > BigInt.from(9000000000000000) || n <= BigInt.zero) {
      throw const FormatException('كمية خارج النطاق');
    }
    return n.toInt();
  }
  static String show(int value) {
    final sign = value < 0 ? '-' : '';
    final n = value.abs();
    final fraction = (n % scale).toString().padLeft(6, '0').replaceFirst(RegExp(r'0+$'), '');
    return '$sign${n ~/ scale}${fraction.isEmpty ? '' : '.$fraction'}';
  }
}

class StockLine {
  const StockLine(this.item, this.amount, this.measure, {this.expiry, this.loss = '0'});
  final int item;
  final String amount, measure, loss;
  final String? expiry;
}

class Operations {
  Operations(this.db);
  final Database db;
  static const kinds = {
    'receipt':'وارد','issue':'صرف','internal':'استهلاك داخلي',
    'production':'إنتاج','opening':'رصيد افتتاحي','adjustment_in':'تسوية إضافة','adjustment_out':'تسوية خصم',
  };
  static String today() => DateTime.now().toIso8601String().substring(0, 10);
  static String date(String input) {
    final parsed = DateTime.tryParse(input);
    if (parsed == null || input.length != 10 || parsed.toIso8601String().substring(0,10) != input) {
      throw const FormatException('التاريخ مطلوب بصيغة YYYY-MM-DD');
    }
    return input;
  }

  Future<void> initialize() async {
    await db.transaction((t) async {
      for (final sql in [
        '''CREATE TABLE IF NOT EXISTS operating_units (
          id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE, leader TEXT NOT NULL,
          warehouse_id INTEGER NOT NULL REFERENCES warehouses(id), active INTEGER NOT NULL DEFAULT 1)''',
        '''CREATE TABLE IF NOT EXISTS app_users (
          id INTEGER PRIMARY KEY, username TEXT NOT NULL COLLATE NOCASE UNIQUE,
          password_hash TEXT NOT NULL, role TEXT NOT NULL CHECK(role IN ('admin','manager','unit')),
          warehouse_id INTEGER REFERENCES warehouses(id), unit_id INTEGER UNIQUE REFERENCES operating_units(id),
          active INTEGER NOT NULL DEFAULT 1)''',
        '''CREATE TABLE IF NOT EXISTS audit_log (
          id INTEGER PRIMARY KEY, actor_id INTEGER REFERENCES app_users(id), action TEXT NOT NULL,
          detail TEXT NOT NULL, created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP)''',
        '''CREATE TABLE IF NOT EXISTS stock_operations (
          id INTEGER PRIMARY KEY AUTOINCREMENT, kind TEXT NOT NULL, warehouse_id INTEGER NOT NULL REFERENCES warehouses(id),
          unit_id INTEGER REFERENCES operating_units(id), assignment_id INTEGER REFERENCES assignment_types(id),
          unit_name TEXT, assignment_name TEXT, people INTEGER, days INTEGER,
          day TEXT NOT NULL, document TEXT, supplier TEXT, notes TEXT, actor_id INTEGER NOT NULL REFERENCES app_users(id),
          created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP)''',
        '''CREATE TABLE IF NOT EXISTS stock_lines (
          id INTEGER PRIMARY KEY, operation_id INTEGER NOT NULL REFERENCES stock_operations(id),
          item_id INTEGER NOT NULL REFERENCES items(id), item_name TEXT NOT NULL,
          quantity INTEGER NOT NULL CHECK(quantity != 0), measure TEXT NOT NULL,
          portion TEXT, portion_measure TEXT, expiry TEXT, loss INTEGER NOT NULL DEFAULT 0)''',
        '''CREATE TABLE IF NOT EXISTS stock_lots (
          id INTEGER PRIMARY KEY, line_id INTEGER NOT NULL UNIQUE REFERENCES stock_lines(id),
          warehouse_id INTEGER NOT NULL REFERENCES warehouses(id), item_id INTEGER NOT NULL REFERENCES items(id),
          expiry TEXT, remaining INTEGER NOT NULL CHECK(remaining >= 0))''',
        '''CREATE TABLE IF NOT EXISTS stock_thresholds (
          warehouse_id INTEGER NOT NULL REFERENCES warehouses(id), item_id INTEGER NOT NULL REFERENCES items(id),
          quantity INTEGER NOT NULL CHECK(quantity >= 0), measure TEXT NOT NULL,
          PRIMARY KEY(warehouse_id,item_id))''',
        'CREATE TABLE IF NOT EXISTS supplier_sources (warehouse_id INTEGER NOT NULL REFERENCES warehouses(id), name TEXT NOT NULL, PRIMARY KEY(warehouse_id,name))',
        'CREATE INDEX IF NOT EXISTS lines_operation ON stock_lines(operation_id)',
        'CREATE INDEX IF NOT EXISTS lots_stock ON stock_lots(warehouse_id,item_id,remaining)',
      ]) { await t.execute(sql); }
      for(final table in ['app_users','stock_operations']){
        final cols=await t.rawQuery('PRAGMA table_info($table)');
        if(!cols.any((c)=>c['name']=='leader')) await t.execute('ALTER TABLE $table ADD COLUMN leader TEXT');
      }
      final unitCols=await t.rawQuery('PRAGMA table_info(operating_units)');
      for(final entry in const {'issue_period':"TEXT NOT NULL DEFAULT 'unscheduled'",'issue_count':'INTEGER NOT NULL DEFAULT 1','issue_notes':"TEXT NOT NULL DEFAULT ''"}.entries){
        if(!unitCols.any((c)=>c['name']==entry.key))await t.execute('ALTER TABLE operating_units ADD COLUMN ${entry.key} ${entry.value}');
      }
      await seedSuppliers(t);
      await normalizeAccounts(t);
    });
  }
  static Future<void> seedSuppliers(DatabaseExecutor t) async {
    await t.execute("INSERT OR IGNORE INTO supplier_sources(warehouse_id,name) SELECT warehouse_id,trim(supplier) FROM stock_operations WHERE kind='receipt' AND trim(COALESCE(supplier,''))!=''");
  }
  Future<List<RowData>> suppliers(Account actor) async {
    final a=await _guard(db,actor);
    return db.query('supplier_sources',where:a.admin?null:'warehouse_id=?',whereArgs:a.admin?null:[a.warehouse],orderBy:'name');
  }
  Future<void> saveSupplier(Account actor,String name) => db.transaction((t) async {
    final a=await _keeper(t,actor);
    if(name.trim().isEmpty)throw const FormatException('اسم الجهة الموردة مطلوب');
    await t.insert('supplier_sources',{'warehouse_id':a.warehouse,'name':name.trim()},conflictAlgorithm:ConflictAlgorithm.ignore);
    await audit(t,a.id,'supplier',name.trim());
  });
  static const issuePeriods={'unscheduled':'غير محدد','daily':'يومي','weekly':'أسبوعي','monthly':'شهري'};
  static String issueRateLabel(RowData row){
    final period=row['issue_period']?.toString()??'unscheduled';
    if(period=='unscheduled')return 'غير محدد';
    return '${row['issue_count']} مرة ${issuePeriods[period]??""}';
  }
  // Preserve historical actor IDs; retire obsolete and duplicate logins.
  static Future<void> normalizeAccounts(DatabaseExecutor t) async {
    await t.execute("UPDATE app_users SET active=0 WHERE role='unit'");
    for(final role in ['admin','manager']){
      await t.rawUpdate("UPDATE app_users SET active=0 WHERE role=? AND active=1 AND id NOT IN (SELECT id FROM app_users WHERE role=? AND active=1 ORDER BY id LIMIT 1)",[role,role]);
    }
  }
  static Future<String> _hash(String password, [List<int>? existingSalt]) async {
    final salt = existingSalt ?? List<int>.generate(16, (_) => Random.secure().nextInt(256));
    final algorithm = Pbkdf2(macAlgorithm: Hmac.sha256(), iterations: 600000, bits: 256);
    final key = await algorithm.deriveKey(secretKey: SecretKey(utf8.encode(password)), nonce: salt);
    return '${base64Encode(salt)}:${base64Encode(await key.extractBytes())}';
  }
  static Future<bool> _verify(String password, String stored) async {
    final parts = stored.split(':');
    if (parts.length != 2) return false;
    final actual = utf8.encode(await _hash(password, base64Decode(parts.first)));
    final expected = utf8.encode(stored);
    if (actual.length != expected.length) return false;
    var diff = 0;
    for (var i=0;i<actual.length;i++) { diff |= actual[i] ^ expected[i]; }
    return diff == 0;
  }
  static void _credentials(String username, String password) {
    if (username.trim().isEmpty || password.trim().isEmpty) {
      throw const FormatException('اسم المستخدم وكلمة المرور مطلوبان');
    }
  }
  static Future<void> audit(DatabaseExecutor t, int? actor, String action, Object detail) async {
    await t.insert('audit_log', {'actor_id':actor,'action':action,'detail':detail.toString()});
  }
  Future<bool> needsSetup() async => (await db.query('app_users', limit:1)).isEmpty;
  Future<void> setup(String username, String password) async {
    _credentials(username,password);
    final hash = await _hash(password);
    await db.transaction((t) async {
      if ((await t.query('app_users',limit:1)).isNotEmpty) throw const FormatException('تم إعداد التطبيق بالفعل');
      final id = await t.insert('app_users',{'username':username.trim(),'password_hash':hash,'role':'admin'});
      await audit(t,id,'setup','إعداد مدير النظام');
    });
  }
  Future<Account> _account(DatabaseExecutor t, int id) async {
    final rows = await t.rawQuery('''SELECT u.*, o.warehouse_id AS unit_warehouse, o.active AS unit_active
       FROM app_users u LEFT JOIN operating_units o ON o.id=u.unit_id WHERE u.id=? AND u.active=1''',[id]);
    if (rows.isEmpty || !['admin','manager'].contains(rows.first['role'])) {
      throw const FormatException('الحساب غير متاح');
    }
    final r=rows.first;
    return Account(id,r['username'] as String,r['role'] as String,
      (r['role']=='unit' ? r['unit_warehouse'] : r['warehouse_id']) as int?,r['unit_id'] as int?);
  }
  Future<Account> authenticate(String username,String password) async {
    final rows=await db.query('app_users',where:"username=? COLLATE NOCASE AND active=1 AND role IN ('admin','manager')",whereArgs:[username.trim()]);
    if (rows.isEmpty || !await _verify(password,rows.first['password_hash'] as String)) {
      throw const FormatException('اسم المستخدم أو كلمة المرور غير صحيحين');
    }
    return _account(db,rows.first['id'] as int);
  }
  Future<Account> _guard(DatabaseExecutor t, Account actor, {bool admin=false, int? warehouse, bool unitAllowed=false}) async {
    final fresh=await _account(t,actor.id);
    if ((admin && !fresh.admin) || (!unitAllowed && fresh.unitUser) ||
        (warehouse!=null && !fresh.admin && fresh.warehouse!=warehouse)) {
      throw const FormatException('لا توجد صلاحية لهذه العملية');
    }
    return fresh;
  }
  Future<void> requireAdmin(DatabaseExecutor executor, Account actor) async {
    await _guard(executor, actor, admin:true);
  }
  Future<void> deleteAssignment(Account actor,int id) async {
    await db.transaction((t) async {
      await _guard(t,actor,admin:true);
      final used=await t.query('stock_operations',where:'assignment_id=?',whereArgs:[id],limit:1);
      final history=await t.query('portion_history',where:'assignment_id=?',whereArgs:[id],limit:1);
      if(used.isNotEmpty || history.isNotEmpty) throw const FormatException('التعيين له سجل سابق؛ أوقفه بدلاً من حذفه');
      await t.delete('assignment_types',where:'id=?',whereArgs:[id]);
      await audit(t,actor.id,'assignment_delete','تعيين $id');
    });
  }
  Future<void> saveCatalogName(Account actor,String rawName,{required bool assignment,int? id,bool active=true}) async {
    final name=rawName.trim();
    if(name.isEmpty) throw const FormatException('الاسم مطلوب');
    await db.transaction((t) async {
      await _guard(t,actor,admin:true);
      final table=assignment?'assignment_types':'items';
      final values={'name':name,if(assignment)'active':active?1:0};
      if(id==null){id=await t.insert(table,values);}
      else if(await t.update(table,values,where:'id=?',whereArgs:[id])!=1){throw const FormatException('السجل غير متاح');}
      await audit(t,actor.id,'catalog',' $table $id: $name');
    });
  }
  Future<void> saveCatalogPortion(Account actor,int assignment,int item,String raw,String measure) async {
    await importCatalogById(actor,assignment,item,raw,measure);
  }
  Future<void> _ensureMeasure(DatabaseExecutor t,int item,String measure,{int? exceptAssignment}) async {
    final base=Quantity.base(measure);
    final rows=await t.rawQuery('SELECT measure FROM assignment_items WHERE item_id=? AND (? IS NULL OR assignment_id!=?)',[item,exceptAssignment,exceptAssignment]);
    final lines=await t.query('stock_lines',columns:['measure'],where:'item_id=?',whereArgs:[item],limit:1);
    final thresholds=await t.query('stock_thresholds',columns:['measure'],where:'item_id=?',whereArgs:[item]);
    if(rows.any((r)=>Quantity.base(r['measure'] as String)!=base)||[...lines,...thresholds].any((r)=>r['measure']!=base)){
      throw const FormatException('وحدة قياس الصنف يجب أن تكون من نفس النوع في جميع التعيينات والمستودعات');
    }
  }
  Future<void> importCatalogById(Account actor,int assignment,int item,String raw,String measure) async {
    final amount=CatalogStore.decimal(raw);
    Quantity.parse(amount,measure);
    await db.transaction((t) async {
      await _guard(t,actor,admin:true);
      await _ensureMeasure(t,item,measure,exceptAssignment:assignment);
      final old=await t.query('assignment_items',where:'assignment_id=? AND item_id=?',whereArgs:[assignment,item]);
      if(old.isNotEmpty && old.single['amount']==amount && old.single['measure']==measure)return;
      if(old.isNotEmpty){
        await t.insert('portion_history',{'assignment_id':assignment,'item_id':item,'old_amount':old.single['amount'],
          'old_measure':old.single['measure'],'new_amount':amount,'new_measure':measure});
      }
      await t.rawInsert('INSERT INTO assignment_items(assignment_id,item_id,amount,measure) VALUES(?,?,?,?) ON CONFLICT(assignment_id,item_id) DO UPDATE SET amount=excluded.amount, measure=excluded.measure',[assignment,item,amount,measure]);
      await audit(t,actor.id,'portion','تعيين $assignment، صنف $item: $amount $measure');
    });
  }
  Future<void> changePassword(Account actor,String old,String password) async {
    _credentials(actor.username,password);
    final rows=await db.query('app_users',where:'id=? AND active=1',whereArgs:[actor.id]);
    if(rows.isEmpty || !await _verify(old,rows.first['password_hash'] as String)) throw const FormatException('كلمة المرور غير صحيحة');
    final hash=await _hash(password);
    await db.transaction((t) async {
      await _guard(t,actor,unitAllowed:true);
      await t.update('app_users',{'password_hash':hash},where:'id=?',whereArgs:[actor.id]);
      await audit(t,actor.id,'password','تغيير كلمة المرور');
    });
  }
  Future<void> saveAccount(Account actor,{required int id,required String username,required String password,
    required String role}) async {
    if(!['admin','manager'].contains(role)||username.trim().isEmpty)throw const FormatException('بيانات الحساب غير صالحة');
    if(password.isNotEmpty)_credentials(username,password);
    final hash=password.isEmpty?null:await _hash(password);
    await db.transaction((t) async {
      await _guard(t,actor,admin:true);
      final existing=await t.query('app_users',where:'id=? AND role=? AND active=1',whereArgs:[id,role]);
      if(existing.isEmpty)throw const FormatException('الحساب غير متاح');
      await t.update('app_users',{'username':username.trim(),if(hash!=null)'password_hash':hash},where:'id=?',whereArgs:[id]);
      await audit(t,actor.id,'account','تعديل حساب $id: $username ($role)');
    });
  }
  Future<List<RowData>> users(Account actor) async {
    await _guard(db,actor,admin:true);
    return db.query('app_users',columns:['id','username','role','active','warehouse_id','leader'],
      where:"active=1 AND role IN ('admin','manager')",orderBy:'role');
  }
  Future<List<RowData>> warehouses(Account actor) async {
    final a=await _guard(db,actor,unitAllowed:true);
    return db.query('warehouses',where:a.admin?null:'id=?',whereArgs:a.admin?null:[a.warehouse],orderBy:'name');
  }
  Future<List<RowData>> units(Account actor) async {
    final a=await _guard(db,actor,unitAllowed:true);
    return db.query('operating_units',where:a.admin?'active=1':a.unitUser?'active=1 AND id=?':'active=1 AND warehouse_id=?',
      whereArgs:a.admin?null:[a.unitUser?a.unit:a.warehouse],orderBy:'name');
  }
  Future<Account> _keeper(DatabaseExecutor t,Account actor) async {
    final a=await _guard(t,actor);
    if(a.role!='manager') throw const FormatException('لا توجد صلاحية لهذه العملية');
    return a;
  }
  Future<bool> needsKeeper() async =>
    (await db.query('app_users',where:"role='admin' AND active=1",limit:1)).isNotEmpty &&
    (await db.query('app_users',where:"role='manager' AND active=1",limit:1)).isEmpty;
  Future<bool> keeperNeedsWarehouse() async => (await db.query('warehouses',limit:1)).isEmpty;
  Future<void> registerKeeper(String username,String password,String leader,{String warehouseName=''}) async {
    _credentials(username,password);
    if(leader.trim().isEmpty) throw const FormatException('اسم قائد الوحدة مطلوب');
    final hash=await _hash(password);
    await db.transaction((t) async {
      if((await t.query('app_users',where:"role='admin' AND active=1",limit:1)).isEmpty)throw const FormatException('يجب إعداد المدير أولاً');
      if((await t.query('app_users',where:"role='manager' AND active=1",limit:1)).isNotEmpty) throw const FormatException('حساب مسؤول المستودع موجود بالفعل');
      final ws=await t.query('warehouses',orderBy:'id',limit:1);
      if(ws.isEmpty&&warehouseName.trim().isEmpty)throw const FormatException('اسم المستودع مطلوب');
      final warehouse=ws.isEmpty?await t.insert('warehouses',{'name':warehouseName.trim()}):ws.first['id'] as int;
      final id=await t.insert('app_users',{'username':username.trim(),'password_hash':hash,'role':'manager','warehouse_id':warehouse,'leader':leader.trim(),'active':1});
      await audit(t,id,'account','إنشاء حساب مسؤول المستودع');
    });
  }
  Future<String> leaderName(Account actor) async => ((await db.query('app_users',where:'id=?',whereArgs:[actor.id])).single['leader']??'') as String;
  Future<void> setLeader(Account actor,String name) => db.transaction((t) async {
    await _keeper(t,actor);
    if(name.trim().isEmpty) throw const FormatException('اسم قائد الوحدة مطلوب');
    final old=(await t.query('app_users',where:'id=?',whereArgs:[actor.id])).single['leader'];
    await t.update('app_users',{'leader':name.trim()},where:'id=?',whereArgs:[actor.id]);
    await audit(t,actor.id,'leader','تغيير القائد من ${old??''} إلى ${name.trim()}');
  });
  Future<void> saveUnit(Account actor,String name,{int? id,String? period,int? count,String? notes}) => db.transaction((t) async {
    final a=await _keeper(t,actor);
    if(name.trim().isEmpty || name.trim()=='الاستهلاك الداخلي') throw const FormatException('اسم الوحدة مطلوب وغير محجوز');
    if((await t.query('operating_units',where:'name=? AND id!=?',whereArgs:[name.trim(),id??0])).isNotEmpty) throw const FormatException('الاسم موجود بالفعل');
    if(period!=null&&(!issuePeriods.containsKey(period)||count==null||count<1||count>365))throw const FormatException('معدل الصرف غير صالح');
    final values={'name':name.trim(),if(period!=null)'issue_period':period,if(period!=null)'issue_count':count,if(notes!=null)'issue_notes':notes.trim()};
    if(id==null){ await t.insert('operating_units',{...values,'leader':'','warehouse_id':a.warehouse,'active':1}); }
    else if(await t.update('operating_units',values,where:'id=? AND warehouse_id=? AND active=1',whereArgs:[id,a.warehouse])!=1){throw const FormatException('الوحدة غير متاحة');}
    await audit(t,actor.id,'unit',name.trim());
  });
  Future<List<RowData>> items(Account actor) async {
    await _guard(db,actor,unitAllowed:true);
    return db.query('items',orderBy:'name');
  }
  Future<List<RowData>> assignments(Account actor) async {
    await _guard(db,actor,unitAllowed:true);
    return db.query('assignment_types',where:'active=1',orderBy:'name');
  }

  Future<List<RowData>> _quote(DatabaseExecutor t,int assignment,int people,int days) async {
    if(people<=0 || days<=0 || people>1000000 || days>3660) throw const FormatException('عدد الأفراد والأيام غير صالح');
    final rows=await t.rawQuery('''SELECT ai.item_id,i.name,ai.amount,ai.measure FROM assignment_items ai
      JOIN items i ON i.id=ai.item_id JOIN assignment_types a ON a.id=ai.assignment_id
      WHERE ai.assignment_id=? AND a.active=1 ORDER BY i.name''',[assignment]);
    if(rows.isEmpty) throw const FormatException('التعيين غير متاح أو لا يحتوي أصنافًا');
    return [for(final r in rows) {...r,'quantity':_multiply(Quantity.parse(r['amount'] as String,r['measure'] as String),people,days),
      'base':Quantity.base(r['measure'] as String)}];
  }
  static int _multiply(int value,int people,int days){
    final n=BigInt.from(value)*BigInt.from(people)*BigInt.from(days);
    if(n>BigInt.from(9000000000000000)) throw const FormatException('الكمية المطلوبة خارج النطاق');
    return n.toInt();
  }
  Future<List<RowData>> quote(Account actor,int assignment,int people,int days) async {
    final a=await _guard(db,actor);
    return (await _quote(db,assignment,people,days)).map((r)=>_reviewRow(r,a.admin)).toList();
  }
  static RowData _reviewRow(RowData row,bool admin)=>admin?row:({...row}..remove('amount')..remove('measure'));
  Future<RowData> _header(DatabaseExecutor t,int id) async => (await t.query('stock_operations',where:'id=?',whereArgs:[id])).single;

  Future<void> _line(Transaction t,int op,int item,int quantity,String measure,
      {String? expiry,String? portion,String? portionMeasure,int loss=0,bool allowExpired=false}) async {
    final header=await _header(t,op);
    final warehouse=header['warehouse_id'] as int;
    final itemRow=(await t.query('items',where:'id=?',whereArgs:[item])).single;
    final historical=await t.rawQuery('SELECT DISTINCT measure FROM stock_lines WHERE item_id=?',[item]);
    final threshold=await t.query('stock_thresholds',where:'item_id=?',whereArgs:[item]);
    await _ensureMeasure(t,item,measure);
    if(historical.any((r)=>r['measure']!=measure)||threshold.any((r)=>r['measure']!=measure)){
      throw FormatException('وحدة قياس غير متوافقة للصنف ${itemRow['name']}');
    }
    final id=await t.insert('stock_lines',{'operation_id':op,'item_id':item,'item_name':itemRow['name'],
      'quantity':quantity,'measure':measure,'expiry':expiry,'portion':portion,'portion_measure':portionMeasure,'loss':loss});
    if(quantity>0){
      await t.insert('stock_lots',{'line_id':id,'warehouse_id':warehouse,'item_id':item,'expiry':expiry,'remaining':quantity});
      return;
    }
    final lots=await t.rawQuery('''SELECT id,remaining FROM stock_lots WHERE warehouse_id=? AND item_id=? AND remaining>0
      AND (?=1 OR expiry IS NULL OR expiry>=?) ORDER BY expiry IS NULL,expiry,id''',[warehouse,item,allowExpired?1:0,today()]);
    var remaining=-quantity;
    for(final lot in lots){
      final available=lot['remaining'] as int;
      final used=min(available,remaining);
      await t.update('stock_lots',{'remaining':available-used},where:'id=?',whereArgs:[lot['id']]);
      remaining-=used;
      if(remaining==0)break;
    }
    if(remaining!=0) throw FormatException('الرصيد المتاح غير كافٍ: ${itemRow['name']}');
  }
  Future<int> issue(Account actor,{int? unit,Set<int>? items,required int assignment,required int people,required int days,
      required String day,required List<RowData> reviewed}) => db.transaction((t) async {
    date(day);
    if(day.compareTo(today())>0)throw const FormatException('لا يمكن اعتماد حركة بتاريخ مستقبلي');
    final fresh=await _keeper(t,actor);
    final warehouse=fresh.warehouse!;
    final units=unit==null?<RowData>[]:await t.query('operating_units',where:'id=? AND active=1 AND warehouse_id=?',whereArgs:[unit,warehouse]);
    if(unit!=null&&units.isEmpty)throw const FormatException('الوحدة غير متاحة');
    final u=units.firstOrNull;
    final kind=u==null?'internal':'issue';
    final all=await _quote(t,assignment,people,days);
    final lines=all.where((l)=>items==null||items.contains(l['item_id'])).toList();
    if(lines.isEmpty||(items!=null&&lines.length!=items.length))throw const FormatException('اختر صنفًا صالحًا واحدًا على الأقل');
    final boss=(await t.query('app_users',where:'id=?',whereArgs:[fresh.id])).single;
    if(jsonEncode(lines.map((r)=>_reviewRow(r,false)).toList())!=jsonEncode(reviewed)) throw const FormatException('تغيرت الكميات؛ أعد مراجعة الصرف');
    final type=(await t.query('assignment_types',where:'id=?',whereArgs:[assignment])).single;
    final op=await t.insert('stock_operations',{'kind':kind,'leader':boss['leader'],'warehouse_id':warehouse,'unit_id':unit,'assignment_id':assignment,
      'unit_name':u==null?'الاستهلاك الداخلي':u['name'],'assignment_name':type['name'],'people':people,'days':days,'day':day,'actor_id':actor.id});
    for(final r in lines){
      await _line(t,op,r['item_id'] as int,-(r['quantity'] as int),r['base'] as String,
        portion:r['amount'] as String,portionMeasure:r['measure'] as String);
    }
    await audit(t,actor.id,kind,'صرف رقم $op');
    return op;
  });

  Future<int> move(Account actor,{required String kind,required int warehouse,required String day,
    required List<StockLine> lines,List<StockLine> outputs=const[],int? people,int? assignment,
    String document='',String supplier='',String notes=''}) => db.transaction((t) async {
    return _move(t,actor,kind:kind,warehouse:warehouse,day:day,lines:lines,outputs:outputs,people:people,
      assignment:assignment,document:document,supplier:supplier,notes:notes);
  });
  Future<int> _move(Transaction t,Account actor,{required String kind,required int warehouse,required String day,
    required List<StockLine> lines,List<StockLine> outputs=const[],int? people,int? assignment,
    String document='',String supplier='',String notes=''}) async {
    date(day);
    if(day.compareTo(today())>0)throw const FormatException('لا يمكن اعتماد حركة بتاريخ مستقبلي');
    if(!kinds.containsKey(kind)||['issue','internal'].contains(kind)||lines.isEmpty) throw const FormatException('بيانات الحركة غير مكتملة');
    final admin=['opening','adjustment_in','adjustment_out','production'].contains(kind);
    await _guard(t,actor,admin:admin,warehouse:warehouse);
    if(kind=='receipt')await _keeper(t,actor);
    if(kind=='receipt' && (document.trim().isEmpty || supplier.trim().isEmpty || assignment==null)) {
      throw const FormatException('نوع التعيين والمستند والمورد مطلوبون');
    }
    if(kind=='production' && outputs.isEmpty) throw const FormatException('أدخل المنتج النهائي');
    if(kind.startsWith('adjustment') && notes.trim().isEmpty) throw const FormatException('سبب التسوية مطلوب');
    String? assignmentName;
    if(assignment!=null){
      final a=await t.query('assignment_types',where:'id=? AND active=1',whereArgs:[assignment]);
      if(a.isEmpty)throw const FormatException('التعيين غير متاح');
      assignmentName=a.single['name'] as String;
      if(kind=='receipt'){
        final members=await t.query('assignment_items',where:'assignment_id=?',whereArgs:[assignment]);
        if(lines.any((l)=>!members.any((m)=>m['item_id']==l.item))) throw const FormatException('الصنف غير تابع للتعيين');
      }
    }
    if(kind=='receipt')await t.insert('supplier_sources',{'warehouse_id':warehouse,'name':supplier.trim()},conflictAlgorithm:ConflictAlgorithm.ignore);
    final op=await t.insert('stock_operations',{'kind':kind,'warehouse_id':warehouse,'day':day,'actor_id':actor.id,
      'assignment_id':assignment,'assignment_name':assignmentName,'people':people,'document':document.trim(),'supplier':supplier.trim(),'notes':notes.trim()});
    final positive=['receipt','opening','adjustment_in'].contains(kind);
    for(final line in lines){
      if(kind=='opening'){
        final rows=await t.rawQuery('''SELECT 1 FROM stock_lines l JOIN stock_operations o ON o.id=l.operation_id
          WHERE o.warehouse_id=? AND l.item_id=? LIMIT 1''',[warehouse,line.item]);
        if(rows.isNotEmpty)throw const FormatException('الرصيد الافتتاحي يسبق أي حركة للصنف');
      }
      final q=Quantity.parse(line.amount,line.measure);
      final loss=line.loss.trim()=='0'?0:Quantity.parse(line.loss,line.measure);
      if(loss>q || (loss>0 && kind!='production'))throw const FormatException('الفاقد غير صالح');
      await _line(t,op,line.item,positive?q:-q,Quantity.base(line.measure),
        expiry:positive && line.expiry!=null && line.expiry!.isNotEmpty?date(line.expiry!):null,
        loss:loss,allowExpired:kind=='adjustment_out');
    }
    for(final line in outputs){
      if(kind!='production')throw const FormatException('الناتج خاص بالإنتاج');
      await _line(t,op,line.item,Quantity.parse(line.amount,line.measure),Quantity.base(line.measure),
        expiry:line.expiry!=null && line.expiry!.isNotEmpty?date(line.expiry!):null);
    }
    await audit(t,actor.id,kind,'حركة رقم $op');
    return op;
  }
  Future<void> setThreshold(Account actor,int warehouse,int item,String amount,String measure) async {
    await db.transaction((t) async {
      await _guard(t,actor,admin:true,warehouse:warehouse);
      final base=Quantity.base(measure);
      await _ensureMeasure(t,item,measure);
      final old=await t.query('stock_lines',columns:['measure'],where:'item_id=?',whereArgs:[item],limit:1);
      if(old.isNotEmpty && old.single['measure']!=base)throw const FormatException('وحدة قياس غير متوافقة');
      await t.insert('stock_thresholds',{'warehouse_id':warehouse,'item_id':item,
        'quantity':amount.trim()=='0'?0:Quantity.parse(amount,measure),'measure':base},conflictAlgorithm:ConflictAlgorithm.replace);
      await audit(t,actor.id,'threshold','مستودع $warehouse، صنف $item');
    });
  }
  Future<List<RowData>> balances(Account actor) async {
    final a=await _guard(db,actor);
    return db.rawQuery('''WITH keys AS (
      SELECT o.warehouse_id,l.item_id,l.measure FROM stock_lines l JOIN stock_operations o ON o.id=l.operation_id
      UNION SELECT warehouse_id,item_id,measure FROM stock_thresholds
      UNION SELECT w.id,ai.item_id,CASE ai.measure WHEN 'كيلوجرام' THEN 'جرام' WHEN 'لتر' THEN 'ملليلتر' ELSE ai.measure END
      FROM warehouses w CROSS JOIN assignment_items ai
      WHERE NOT EXISTS(SELECT 1 FROM stock_lines l JOIN stock_operations o ON o.id=l.operation_id WHERE o.warehouse_id=w.id AND l.item_id=ai.item_id)
        AND NOT EXISTS(SELECT 1 FROM stock_thresholds th WHERE th.warehouse_id=w.id AND th.item_id=ai.item_id)
    ), balances AS (
      SELECT o.warehouse_id,l.item_id,SUM(l.quantity) balance,
        SUM(CASE WHEN l.quantity>0 THEN l.quantity ELSE 0 END) incoming,
        SUM(CASE WHEN l.quantity<0 THEN -l.quantity ELSE 0 END) outgoing,
        SUM(CASE WHEN o.kind='receipt' THEN l.quantity ELSE 0 END) received,
        SUM(CASE WHEN o.kind='issue' THEN -l.quantity ELSE 0 END) issued,
        SUM(CASE WHEN o.kind IN ('issue','internal','production') AND l.quantity<0 THEN -l.quantity ELSE 0 END) consumed
      FROM stock_lines l JOIN stock_operations o ON o.id=l.operation_id GROUP BY o.warehouse_id,l.item_id
    )
    SELECT k.*,w.name warehouse,i.name item,(SELECT GROUP_CONCAT(a.name,'، ') FROM assignment_items ai JOIN assignment_types a ON a.id=ai.assignment_id WHERE ai.item_id=k.item_id) assignments,COALESCE(b.balance,0) balance,
      COALESCE(b.incoming,0) incoming,COALESCE(b.outgoing,0) outgoing,COALESCE(b.received,0) received,COALESCE(b.issued,0) issued,COALESCE(b.consumed,0) consumed,COALESCE(th.quantity,0) threshold,
      COALESCE((SELECT SUM(remaining) FROM stock_lots x WHERE x.warehouse_id=k.warehouse_id AND x.item_id=k.item_id AND x.expiry<?),0) expired
    FROM keys k JOIN warehouses w ON w.id=k.warehouse_id JOIN items i ON i.id=k.item_id
      LEFT JOIN balances b ON b.warehouse_id=k.warehouse_id AND b.item_id=k.item_id
      LEFT JOIN stock_thresholds th ON th.warehouse_id=k.warehouse_id AND th.item_id=k.item_id
    WHERE (? IS NULL OR k.warehouse_id=?) ORDER BY w.name,i.name''',[today(),a.admin?null:a.warehouse,a.admin?null:a.warehouse]);
  }
  Future<List<RowData>> expiryAlerts(Account actor) async {
    final a=await _guard(db,actor);
    final until=DateTime.now().add(const Duration(days:30)).toIso8601String().substring(0,10);
    return db.rawQuery('''SELECT w.name warehouse,i.name item,x.expiry,x.remaining,l.measure
      FROM stock_lots x JOIN warehouses w ON w.id=x.warehouse_id JOIN items i ON i.id=x.item_id JOIN stock_lines l ON l.id=x.line_id
      WHERE x.remaining>0 AND x.expiry<=? AND (? IS NULL OR x.warehouse_id=?) ORDER BY x.expiry''',[until,a.admin?null:a.warehouse,a.admin?null:a.warehouse]);
  }
  Future<List<RowData>> history(Account actor,{String from='',String to='',String kind='',String search=''}) async {
    final a=await _guard(db,actor,unitAllowed:true);
    if(from.isNotEmpty)date(from); if(to.isNotEmpty)date(to);
    if(from.isNotEmpty && to.isNotEmpty && from.compareTo(to)>0)throw const FormatException('الفترة غير صالحة');
    return db.rawQuery('''SELECT o.*,w.name warehouse,u.username actor,
      (SELECT COUNT(*) FROM stock_lines l WHERE l.operation_id=o.id) line_count
      FROM stock_operations o JOIN warehouses w ON w.id=o.warehouse_id JOIN app_users u ON u.id=o.actor_id
      WHERE (? IS NULL OR o.warehouse_id=?) AND (? IS NULL OR (o.unit_id=? AND o.kind='issue'))
        AND (?='' OR o.day>=?) AND (?='' OR o.day<=?) AND (?='' OR o.kind=?)
        AND (?='' OR (CASE WHEN o.kind='internal' THEN 'الاستهلاك الداخلي' ELSE COALESCE(o.unit_name,'') END) LIKE ? OR w.name LIKE ? OR EXISTS(
          SELECT 1 FROM stock_lines l WHERE l.operation_id=o.id AND l.item_name LIKE ?))
      ORDER BY o.day DESC,o.id DESC''',[a.admin||a.unitUser?null:a.warehouse,a.admin||a.unitUser?null:a.warehouse,a.unitUser?a.unit:null,a.unitUser?a.unit:null,
        from,from,to,to,kind,kind,search,'%$search%','%$search%','%$search%']);
  }
  Future<List<RowData>> details(Account actor,int id) async {
    final a=await _guard(db,actor,unitAllowed:true);
    final h=await _header(db,id);
    if(a.manager && h['warehouse_id']!=a.warehouse || a.unitUser && (h['unit_id']!=a.unit||h['kind']!='issue')) {
      throw const FormatException('لا توجد صلاحية لعرض العملية');
    }
    final rows=await db.query('stock_lines',where:'operation_id=?',whereArgs:[id],orderBy:'id');
    return a.admin?rows:rows.map((r)=>(<String,Object?>{...r}..remove('portion')..remove('portion_measure'))).toList();
  }
  Future<List<RowData>> periodStock(Account actor,{required String from,required String to,String search=''}) async {
    final a=await _guard(db,actor);
    date(from);date(to);
    if(from.compareTo(to)>0)throw const FormatException('الفترة غير صالحة');
    return db.rawQuery("""
      SELECT w.name warehouse,l.item_name item,l.measure,
        SUM(CASE WHEN o.day<? THEN l.quantity WHEN o.kind='opening' THEN l.quantity ELSE 0 END) opening,
        SUM(CASE WHEN o.day>=? AND o.kind='receipt' THEN l.quantity ELSE 0 END) receipts,
        SUM(CASE WHEN o.day>=? AND o.kind='issue' THEN -l.quantity ELSE 0 END) issued,
        SUM(CASE WHEN o.day>=? AND o.kind='internal' THEN -l.quantity ELSE 0 END) internal,
        SUM(CASE WHEN o.day>=? AND o.kind='production' THEN l.quantity ELSE 0 END) production,
        SUM(CASE WHEN o.day>=? AND o.kind IN ('adjustment_in','adjustment_out') THEN l.quantity ELSE 0 END) adjustments,
        SUM(l.quantity) closing
      FROM stock_lines l JOIN stock_operations o ON o.id=l.operation_id
        JOIN warehouses w ON w.id=o.warehouse_id
      WHERE o.day<=? AND (? IS NULL OR o.warehouse_id=?) AND l.item_name LIKE ?
      GROUP BY o.warehouse_id,l.item_id,l.measure ORDER BY w.name,l.item_name
    """,[from,from,from,from,from,from,to,a.admin?null:a.warehouse,a.admin?null:a.warehouse,'%$search%']);
  }
  Future<List<RowData>> reportLines(Account actor,{String from='',String to='',String kind='',String search=''}) async {
    final headers=await history(actor,from:from,to:to,kind:kind,search:search);
    final result=<RowData>[];
    for(final h in headers){
      for(final l in await details(actor,h['id'] as int)){
        if(search.isNotEmpty && ![l['item_name'],h['warehouse'],h['kind']=='internal'?'الاستهلاك الداخلي':h['unit_name']].any((x)=>(x??'').toString().contains(search)))continue;
        result.add({...h,...l,'operation':h['id'],if(h['kind']=='internal')'unit_name':'الاستهلاك الداخلي'});
      }
    }
    return result;
  }
  Future<List<RowData>> unitIssueReport(Account actor,{String from='',String to='',String search='',String unit='',Set<String> days=const {}}) async {
    final rows=await reportLines(actor,from:days.isEmpty?from:'',to:days.isEmpty?to:'',search:search);
    final selected=rows.where((r)=>(days.isEmpty||days.contains(r['day']))&&
      (r['kind']=='issue'||r['kind']=='internal')&&
      (unit.isEmpty||(unit=='internal'?r['kind']=='internal':r['kind']=='issue'&&r['unit_id'].toString()==unit))).toList();
    selected.sort((a,b)=>(a['day'] as String).compareTo(b['day'] as String));
    return selected;
  }
  static List<RowData> unitIssueTotals(List<RowData> rows){
    final totals=<(int,String),RowData>{};
    for(final r in rows){
      final key=(r['item_id'] as int,r['measure'] as String);
      final previous=totals[key];
      totals[key]={'item_name':r['item_name'],'measure':r['measure'],'quantity':((previous?['quantity'] as int?) ?? 0)-(r['quantity'] as int)};
    }
    return totals.values.toList();
  }
  Future<List<RowData>> auditRows(Account actor) async {
    await _guard(db,actor,admin:true);
    return db.rawQuery('''SELECT a.*,u.username FROM audit_log a LEFT JOIN app_users u ON u.id=a.actor_id ORDER BY a.id DESC''');
  }
  Future<void> importReceipts(Account actor,List<ReceiptImport> rows) async {
    if(rows.isEmpty) throw const FormatException('الملف لا يحتوي بيانات');
    await db.transaction((t) async {
      for(var i=0;i<rows.length;i++){
        final r=rows[i];
        try{
          await _move(t,actor,kind:'receipt',warehouse:r.warehouse,day:r.day,lines:[r.line],
            assignment:r.assignment,document:r.document,supplier:r.supplier,notes:r.notes);
        }catch(e){throw FormatException('صف البيانات ${i+1}: $e');}
      }
      await audit(t,actor.id,'excel','استيراد ${rows.length} صف وارد');
    });
  }
  Future<void> importCatalog(Account actor,List<CatalogImport> rows,{int? assignmentId}) async {
    if(rows.isEmpty)throw const FormatException('الملف لا يحتوي بيانات');
    await db.transaction((t) async {
      await _guard(t,actor,admin:true);
      if(assignmentId!=null&&(await t.query('assignment_types',where:'id=?',whereArgs:[assignmentId])).isEmpty)throw const FormatException('نوع التعيين غير موجود');
      for(final r in rows){
        final amount=CatalogStore.decimal(r.amount);
        Quantity.parse(amount,r.measure);
        if(r.assignment.trim().isEmpty||r.item.trim().isEmpty)throw const FormatException('اسم التعيين والصنف مطلوبان');
        Future<int> lookup(String table,String name) async {
          await t.insert(table,{'name':name.trim()},conflictAlgorithm:ConflictAlgorithm.ignore);
          return (await t.query(table,where:'name=?',whereArgs:[name.trim()])).single['id'] as int;
        }
        final a=assignmentId??await lookup('assignment_types',r.assignment);
        final i=await lookup('items',r.item);
        await _ensureMeasure(t,i,r.measure,exceptAssignment:a);
        final old=await t.query('assignment_items',where:'assignment_id=? AND item_id=?',whereArgs:[a,i]);
        if(old.isNotEmpty && (old.single['amount']!=amount || old.single['measure']!=r.measure)){
          await t.insert('portion_history',{'assignment_id':a,'item_id':i,'old_amount':old.single['amount'],
          'old_measure':old.single['measure'],'new_amount':amount,'new_measure':r.measure});
        }
        await t.insert('assignment_items',{'assignment_id':a,'item_id':i,'amount':amount,'measure':r.measure},conflictAlgorithm:ConflictAlgorithm.replace);
      }
      await audit(t,actor.id,'excel','استيراد ${rows.length} صف تعيين');
    });
  }
}

typedef ReceiptImport = ({int warehouse,int assignment,String day,String document,String supplier,String notes,StockLine line});
typedef CatalogImport = ({String assignment,String item,String amount,String measure});

