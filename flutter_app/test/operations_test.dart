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
    await ops.setup('admin','password123');
    final admin=await ops.authenticate('admin','password123');
    await expectLater(ops.setup('other','password123'),throwsFormatException);
    await store.add('الأول',actor:admin);
    await store.add('الثاني',actor:admin);
    final w=(await ops.warehouses(admin)).first['id'] as int;
    final other=(await ops.warehouses(admin)).last['id'] as int;
    await ops.saveAccount(admin,username:'unit',password:'password123',role:'unit',warehouse:w,unitName:'وحدة أ',leader:'قائد');
    await ops.saveAccount(admin,username:'manager',password:'password123',role:'manager',warehouse:other);
    final unit=await ops.authenticate('unit','password123');
    final manager=await ops.authenticate('manager','password123');
    await expectLater(ops.users(unit),throwsFormatException);
    await ops.importCatalog(admin,[
      (assignment:'تعيين',item:'أرز',amount:'100',measure:'جرام'),
      (assignment:'تعيين',item:'سكر',amount:'50',measure:'جرام'),
    ]);
    final a=(await ops.assignments(admin)).single['id'] as int;
    final items=await ops.items(admin);
    final rice=items.firstWhere((r)=>r['name']=='أرز')['id'] as int;
    final sugar=items.firstWhere((r)=>r['name']=='سكر')['id'] as int;
    final today=Operations.today();
    Future<int> receive(int item,String amount)=>ops.move(admin,kind:'receipt',warehouse:w,day:today,assignment:a,document:'1',supplier:'مورد',lines:[StockLine(item,amount,'جرام')]);
    await receive(rice,'1000');
    await expectLater(ops.move(manager,kind:'receipt',warehouse:w,day:today,assignment:a,document:'1',supplier:'مورد',lines:[StockLine(sugar,'100','جرام')]),throwsFormatException);
    final quote=await ops.quote(unit,a,10,1);
    Future<int> issue()=>ops.issue(unit,unit:unit.unit!,assignment:a,people:10,days:1,day:today,reviewed:quote);
    await expectLater(issue(),throwsFormatException);
    expect((await ops.balances(admin)).singleWhere((r)=>r['warehouse_id']==w&&r['item_id']==rice)['balance'],1000*Quantity.scale);
    expect(await ops.history(unit),isEmpty);
    await receive(sugar,'500');
    final id=await issue();
    expect((await ops.history(unit)).single['id'],id);
    expect((await ops.balances(admin)).every((r)=>r['balance']==0),isTrue);
    await expectLater(ops.details(manager,id),throwsFormatException);
    await expectLater(ops.importCatalog(admin,[
      (assignment:'جديد',item:'لبن',amount:'1',measure:'لتر'),
      (assignment:'آخر',item:'ملح',amount:'0',measure:'جرام'),
    ]),throwsFormatException);
    expect((await ops.assignments(admin)).length,1);
    await receive(rice,'100');
    final expired=DateTime.now().subtract(const Duration(days:1)).toIso8601String().substring(0,10);
    await ops.move(admin,kind:'receipt',warehouse:w,day:today,assignment:a,document:'2',supplier:'مورد',lines:[StockLine(rice,'1000','جرام',expiry:expired)]);
    expect((await ops.expiryAlerts(admin)).single['remaining'],1000*Quantity.scale);
    expect((await ops.periodStock(admin,from:today,to:today)).length,2);
  },timeout:const Timeout(Duration(minutes:3)));
}
