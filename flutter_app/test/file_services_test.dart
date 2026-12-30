import 'dart:io';
import 'package:excel/excel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:warehouse_flutter/file_services.dart';
import 'package:warehouse_flutter/warehouse_store.dart';

void main(){
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  test('xlsx template data and invalid header',()async{
    final dir=await Directory.systemTemp.createTemp();
    addTearDown(()=>dir.delete(recursive:true));
    final f=File(p.join(dir.path,'test.xlsx'));
    final book=Excel.createExcel();
    final sheet=book[book.getDefaultSheet()??'Sheet1'];
    sheet.appendRow([for(final h in FileServices.catalogHeaders)TextCellValue(h)]);
    sheet.appendRow([TextCellValue('تعيين'),TextCellValue('أرز'),IntCellValue(100),TextCellValue('جرام')]);
    await f.writeAsBytes(book.encode()!);
    expect(await FileServices.readExcel(f.path,FileServices.catalogHeaders),[['تعيين','أرز','100','جرام']]);
    await expectLater(FileServices.readExcel(f.path,FileServices.receiptHeaders),throwsFormatException);
  });
  test('selected assignment Excel without a measure column',()async{
    final dir=await Directory.systemTemp.createTemp();
    addTearDown(()=>dir.delete(recursive:true));
    final f=File(p.join(dir.path,'example.xlsx'));
    final book=Excel.createExcel();
    final sheet=book[book.getDefaultSheet()??'Sheet1'];
    sheet.appendRow([for(final h in FileServices.assignmentHeaders)TextCellValue(h)]);
    sheet.appendRow([TextCellValue('أرز'),IntCellValue(100)]);
    await f.writeAsBytes(book.encode()!);
    expect(await FileServices.readExcel(f.path,FileServices.assignmentMeasureHeaders,optionalMeasure:true),[['أرز','100']]);
  });
  test('generates Arabic PDF with bundled fonts',()async{
    final data=await FileServices.pdf(const ReportDocument('إذن صرف',['الصنف','الكمية'],[['أرز','100 جرام']],subtitle:'وحدة أ',issueSlip:true));
    expect(String.fromCharCodes(data.take(4)),'%PDF');
    expect(data.length,greaterThan(1000));
  });
  test('issue permit excludes ration and preserves leader snapshot',()async{
    final report=ReportDocument.issue({'operation':1,'kind':'internal','leader':'القائد القديم','people':10,'days':2},
      [{'item_name':'أرز','quantity':-2000000000,'measure':'جرام','portion':'100','portion_measure':'جرام'}]);
    expect(report.headers, isNot(contains('نصيب الفرد')));
    expect(report.subtitle,contains('القائد القديم'));
    expect(report.subtitle,contains('الاستهلاك الداخلي'));
    expect(report.rows.single[3],'2000');
    expect(String.fromCharCodes((await FileServices.pdf(report)).take(4)),'%PDF');
  });
  test('restore replaces local data and rejects a corrupt file',()async{
    final dir=await Directory.systemTemp.createTemp();
    final store=await WarehouseStore.open(p.join(dir.path,'working.sqlite3'));
    addTearDown(()async{await store.close();await dir.delete(recursive:true);});
    final o=store.operations;
    await o.setup('admin','password123');
    final actor=await o.authenticate('admin','password123');
    await store.add('أ',actor:actor);
    final backup=p.join(dir.path,'backup.sqlite3');
    await FileServices.backup(o,actor,backup);
    await store.add('ب');
    await FileServices.restore(o,actor,backup);
    expect((await store.list()).single.name,'أ');
    final corrupt=await File(p.join(dir.path,'bad.sqlite3')).writeAsString('bad');
    await expectLater(FileServices.restore(o,actor,corrupt.path),throwsA(anything));
    expect((await store.list()).single.name,'أ');
  },timeout:const Timeout(Duration(minutes:3)));
}

