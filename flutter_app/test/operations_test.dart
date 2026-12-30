import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warehouse_flutter/operations.dart';
import 'package:warehouse_flutter/warehouse_store.dart';

void main(){
  sqfliteFfiInit();
  test('base units use exact fixed point arithmetic',(){
    expect(Quantity.parse('١.٢٥','كيلوجرام'),1250*Quantity.scale);
    expect(Quantity.show(Quantity.parse('0.25','لتر')),'250');
    expect(()=>Quantity.parse('0','جرام'),throwsFormatException);
  });
  test('role isolation, atomic issue, expiry and Excel batch rollback',() async {
    final dir=await Directory.systemTemp.createTemp();
    final store=await WarehouseStore.open(p.join(dir.path,'test.sqlite3'));
    addTearDown(()async{await store.close();await dir.delete(recursive:true);});
    final ops=store.operations;
    expect(await ops.needsKeeper(),isFalse);
    await ops.setup('admin','abc');
    final admin=await ops.authenticate('admin','abc');
    await expectLater(ops.setup('other','abc'),throwsFormatException);
    expect(await ops.needsKeeper(),isTrue);
    expect(await ops.keeperNeedsWarehouse(),isTrue);
    await ops.registerKeeper('manager','123','القائد الأول',warehouseName:'الأول');
    await expectLater(store.add('الثاني',actor:admin),throwsFormatException);
    final w=(await ops.warehouses(admin)).single['id'] as int;
    expect(await ops.needsKeeper(),isFalse);
    await expectLater(ops.registerKeeper('second','1','قائد'),throwsFormatException);
    final manager=await ops.authenticate('manager','123');
    expect((await ops.users(admin)).length,2);
    await expectLater(ops.users(manager),throwsFormatException);
    await expectLater(ops.saveUnit(admin,'وحدة أ'),throwsFormatException);
    await ops.saveUnit(manager,'وحدة أ',period:'weekly',count:2,notes:'السبت والثلاثاء');
    expect(Operations.issueRateLabel((await ops.units(manager)).single),'2 مرة أسبوعي');
    await ops.saveSupplier(manager,'جهة أ');
    expect((await ops.suppliers(manager)).single['name'],'جهة أ');
    await expectLater(ops.saveUnit(manager,'وحدة أ'),throwsFormatException);
    final unit=(await ops.units(manager)).single['id'] as int;
    await ops.importCatalog(admin,[
      (assignment:'تعيين',item:'أرز',amount:'100',measure:'جرام'),
      (assignment:'تعيين',item:'سكر',amount:'50',measure:'جرام'),
    ]);
    final a=(await ops.assignments(admin)).single['id'] as int;
    await ops.importCatalog(admin,[(assignment:'غير مستخدم',item:'أرز',amount:'100',measure:'جرام')],assignmentId:a);
    expect((await ops.assignments(admin)).length,1);
    final items=await ops.items(admin);
    final rice=items.firstWhere((r)=>r['name']=='أرز')['id'] as int;
    final sugar=items.firstWhere((r)=>r['name']=='سكر')['id'] as int;
    final today=Operations.today();
    Future<int> receive(int item,String amount)=>ops.move(manager,kind:'receipt',warehouse:w,day:today,assignment:a,document:'1',supplier:'مورد',lines:[StockLine(item,amount,'جرام')]);
    await receive(rice,'3000');
    expect((await ops.suppliers(manager)).map((r)=>r['name']),containsAll(['جهة أ','مورد']));
    final quote=await ops.quote(manager,a,10,1);
    expect(quote.any((r)=>r['item_id']==sugar),isTrue);
    expect(quote.every((r)=>!r.containsKey('amount')&&!r.containsKey('measure')),isTrue);
    expect((await ops.quote(admin,a,10,1)).first.containsKey('amount'),isTrue);
    Future<int> issueAll()=>ops.issue(manager,unit:unit,assignment:a,people:10,days:1,day:today,reviewed:quote);
    await expectLater(issueAll(),throwsFormatException);
    expect((await ops.balances(admin)).singleWhere((r)=>r['item_id']==rice)['balance'],3000*Quantity.scale);
    final selected=quote.where((r)=>r['item_id']==rice).toList();
    final id=await ops.issue(manager,unit:unit,items:{rice},assignment:a,people:10,days:1,day:today,reviewed:selected);
    expect((await ops.details(manager,id)).single.containsKey('portion'),isFalse);
    expect((await ops.details(admin,id)).single['portion'],'100');
    await ops.setLeader(manager,'القائد الجديد');
    await ops.saveUnit(manager,'وحدة ب',id:unit);
    final internal=await ops.issue(manager,items:{rice},assignment:a,people:10,days:1,day:today,reviewed:selected);
    final history=await ops.history(admin);
    expect(history.singleWhere((r)=>r['id']==id)['leader'],'القائد الأول');
    expect(history.singleWhere((r)=>r['id']==id)['unit_name'],'وحدة أ');
    expect(history.singleWhere((r)=>r['id']==internal)['leader'],'القائد الجديد');
    expect(history.singleWhere((r)=>r['id']==internal)['unit_name'],'الاستهلاك الداخلي');
    final report=await ops.unitIssueReport(admin,from:today,to:today);
    expect(report.length,2);
    expect(Operations.unitIssueTotals(report).single['quantity'],2000*Quantity.scale);
    expect((await ops.unitIssueReport(manager,unit:'$unit')).single['unit_name'],'وحدة أ');
    expect((await ops.unitIssueReport(manager,unit:'internal')).single['unit_name'],'الاستهلاك الداخلي');
    expect((await ops.balances(admin)).singleWhere((r)=>r['item_id']==rice)['balance'],1000*Quantity.scale);
    await expectLater(ops.auditRows(manager),throwsFormatException);
    expect((await ops.auditRows(admin)).any((r)=>r['action']=='leader'&&r['detail'].toString().contains('القائد الأول')&&r['detail'].toString().contains('القائد الجديد')),isTrue);
    await expectLater(ops.issue(admin,unit:unit,items:{rice},assignment:a,people:10,days:1,day:today,reviewed:selected),throwsFormatException);
    await expectLater(ops.move(manager,kind:'internal',warehouse:w,day:today,people:10,lines:[StockLine(rice,'1','جرام')]),throwsFormatException);
    await expectLater(ops.importCatalog(admin,[
      (assignment:'جديد',item:'لبن',amount:'1',measure:'لتر'),
      (assignment:'آخر',item:'ملح',amount:'0',measure:'جرام'),
    ]),throwsFormatException);
    expect((await ops.assignments(admin)).length,1);
    await receive(rice,'100');
    final expired=DateTime.now().subtract(const Duration(days:1)).toIso8601String().substring(0,10);
    await ops.move(manager,kind:'receipt',warehouse:w,day:today,assignment:a,document:'2',supplier:'مورد',lines:[StockLine(rice,'1000','جرام',expiry:expired)]);
    expect((await ops.expiryAlerts(admin)).single['remaining'],1000*Quantity.scale);
    expect((await ops.periodStock(admin,from:today,to:today)).length,1);
    // Legacy unit logins are retired without deleting historical records.
    await ops.db.insert('app_users',{'username':'legacy','password_hash':'unused','role':'unit','unit_id':unit});
    await ops.initialize();
    expect((await ops.db.query('app_users',where:"role='unit'")).single['active'],0);
    await expectLater(ops.authenticate('legacy','unused'),throwsFormatException);
  },timeout:const Timeout(Duration(minutes:3)));
}

