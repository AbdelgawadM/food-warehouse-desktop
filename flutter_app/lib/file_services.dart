import 'dart:io';
import 'package:excel/excel.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'operations.dart';

class ReportDocument{
  const ReportDocument(this.title,this.headers,this.rows,{this.subtitle='',this.issueSlip=false});
  final String title,subtitle;final List<String> headers;final List<List<String>> rows;final bool issueSlip;
  factory ReportDocument.issue(RowData header,List<RowData> lines)=>ReportDocument(
    'إذن صرف رقم ${header['operation']}',
    ['الصنف','عدد الأفراد','عدد الأيام','الكمية المصروفة','وحدة القياس'],
    [for(final l in lines)[l['item_name'].toString(),(header['people']??'—').toString(),(header['days']??'—').toString(),
      Quantity.show((l['quantity'] as int).abs()),l['measure'].toString()]],
    subtitle:'التاريخ: ${header['day']}     الوحدة: ${(header['kind']=='internal'?'الاستهلاك الداخلي':header['unit_name'])}     المستودع: ${header['warehouse']}\nنوع التعيين: ${header['assignment_name']}     عدد الأفراد: ${header['people']}     عدد الأيام: ${header['days']}     المنفذ: ${header['actor']}     قائد الوحدة: ${header['leader']??'—'}',
    issueSlip:true,
  );
}

class FileServices{
  static const assignmentHeaders=['اسم الصنف','نصيب الفرد'];
  static const assignmentMeasureHeaders=['اسم الصنف','نصيب الفرد','وحدة القياس'];
  static const catalogHeaders=['نوع التعيين','الصنف','نصيب الفرد','وحدة القياس'];
  static const receiptHeaders=['المستودع','نوع التعيين','الصنف','الكمية','وحدة القياس','التاريخ','المستند','المورد','الصلاحية','ملاحظات'];
  static Future<String?> pick(String extension)async{
    final result=await FilePicker.platform.pickFiles(type:FileType.custom,allowedExtensions:[extension]);
    return result?.files.single.path;
  }
  static Future<String?> savePath(String name,String ext)async{
    final path=await FilePicker.platform.saveFile(dialogTitle:'حفظ الملف',fileName:name,type:FileType.custom,allowedExtensions:[ext]);
    if(path==null)return null;
    return path.toLowerCase().endsWith('.$ext')?path:'$path.$ext';
  }
  static Future<void> saveExcel(List<String> headers,List<List<String>> rows,String name)async{
    final filename=await savePath(name,'xlsx');if(filename==null)return;
    final book=Excel.createExcel();
    final sheet=book[book.getDefaultSheet()??'Sheet1'];
    sheet.appendRow([for(final h in headers)TextCellValue(h)]);
    for(final row in rows){sheet.appendRow([for(final c in row)TextCellValue(c)]);}
    final bytes=book.encode();if(bytes==null)throw const FormatException('تعذّر إنشاء ملف Excel');
    await File(filename).writeAsBytes(bytes,flush:true);
  }
  static Future<List<List<String>>> readExcel(String path,List<String> expected,{bool optionalMeasure=false})async{
    final file=File(path);
    if(await file.length()>25*1024*1024)throw const FormatException('حجم الملف أكبر من 25 ميجابايت');
    final book=Excel.decodeBytes(await file.readAsBytes());
    final tab=book.tables[book.getDefaultSheet()]??book.tables.values.firstOrNull;
    if(tab==null||tab.rows.isEmpty)throw const FormatException('ملف Excel فارغ');
    String cell(Data? data){
      final raw=data?.value;
      // Dates in templates are intentionally ISO strings; formulas are not imported.
      if(raw is FormulaCellValue)throw const FormatException('حوّل المعادلات إلى قيم قبل الاستيراد');
      return raw is TextCellValue?raw.value.toString().trim():raw?.toString().trim()??'';
    }
    final header=tab.rows.first.map(cell).toList();
    if(optionalMeasure && header.length>=2 && header[0]==assignmentHeaders[0] && header[1]==assignmentHeaders[1] && (header.length==2||header.skip(2).every((v)=>v.isEmpty)))expected=assignmentHeaders;
    if(header.length<expected.length||List.generate(expected.length,(i)=>header[i]==expected[i]).contains(false)){
      throw const FormatException('عناوين الأعمدة غير مطابقة للقالب');
    }
    final result=<List<String>>[];
    for(var i=1;i<tab.rows.length;i++){
      try{
        final cells=tab.rows[i];
        final row=List.generate(expected.length,(j)=>j<cells.length?cell(cells[j]):'');
        if(row.every((c)=>c.isEmpty))continue;
        if(cells.skip(expected.length).any((c)=>cell(c).isNotEmpty))throw const FormatException('أعمدة إضافية غير متوقعة');
        result.add(row);
      }catch(e){throw FormatException('صف Excel ${i+1}: $e');}
    }
    if(result.isEmpty)throw const FormatException('لا توجد صفوف للاستيراد');
    if(result.length>10000)throw const FormatException('الحد الأقصى 10000 صف لكل استيراد');
    return result;
  }

  static Future<Uint8List> pdf(ReportDocument report)async{
    final normal=pw.Font.ttf(await rootBundle.load('assets/fonts/NotoNaskhArabic-Regular.ttf'));
    final bold=pw.Font.ttf(await rootBundle.load('assets/fonts/NotoNaskhArabic-Bold.ttf'));
    final latin=pw.Font.ttf(await rootBundle.load('assets/fonts/DejaVuSans.ttf'));
    final theme=pw.ThemeData.withFont(base:normal,bold:bold,fontFallback:[latin]);
    final doc=pw.Document(theme:theme);
    pw.Widget title()=>pw.Column(crossAxisAlignment:pw.CrossAxisAlignment.stretch,children:[
      pw.Text(report.title,textAlign:pw.TextAlign.center,style:pw.TextStyle(fontSize:19,fontWeight:pw.FontWeight.bold)),
      pw.Divider(thickness:1.2),
      if(report.subtitle.isNotEmpty)pw.Text(report.subtitle,style:const pw.TextStyle(fontSize:11)),
      pw.SizedBox(height:10),
    ]);
    pw.Widget table()=>pw.TableHelper.fromTextArray(
      headers:report.headers.reversed.toList(),data:[for(final row in report.rows)row.reversed.toList()],
      cellStyle:pw.TextStyle(font:normal,fontFallback:[latin],fontSize:report.issueSlip?10:8),
      headerStyle:pw.TextStyle(font:bold,fontFallback:[latin],fontSize:report.issueSlip?11:8,fontWeight:pw.FontWeight.bold),
      headerDecoration:const pw.BoxDecoration(color:PdfColors.grey200),
      cellPadding:const pw.EdgeInsets.all(4),cellAlignment:pw.Alignment.centerRight,headerAlignment:pw.Alignment.centerRight,
    );
    if(report.issueSlip){
      doc.addPage(pw.Page(pageFormat:PdfPageFormat.a4.landscape,margin:const pw.EdgeInsets.all(24),textDirection:pw.TextDirection.rtl,build:(_)=>
        pw.FittedBox(fit:pw.BoxFit.scaleDown,alignment:pw.Alignment.topCenter,
          child:pw.SizedBox(width:PdfPageFormat.a4.landscape.width-48,child:pw.Column(mainAxisSize:pw.MainAxisSize.min,crossAxisAlignment:pw.CrossAxisAlignment.stretch,children:[
            title(),table(),pw.SizedBox(height:22),pw.Row(mainAxisAlignment:pw.MainAxisAlignment.spaceAround,children:[pw.Text('توقيع المستلم: ........................'),pw.Text('مسؤول الصرف: ........................')]),
          ]))),
      ));
    }else{
      doc.addPage(pw.MultiPage(pageFormat:PdfPageFormat.a4.landscape,margin:const pw.EdgeInsets.all(24),textDirection:pw.TextDirection.rtl,
        maxPages:1000,header:(_)=>title(),build:(_)=>[table()]));
    }
    return doc.save();
  }
  static Future<void> output(ReportDocument report,{required bool print})async{
    final bytes=await pdf(report);
    if(print){await Printing.layoutPdf(name:report.title,format:PdfPageFormat.a4.landscape,onLayout:(_)=>bytes);}
    else{final path=await savePath('report.pdf','pdf');if(path!=null)await File(path).writeAsBytes(bytes,flush:true);}
  }

  static const tables=['warehouses','items','assignment_types','assignment_items','portion_history','operating_units','app_users','audit_log','stock_operations','stock_lines','stock_lots','stock_thresholds','supplier_sources'];
  static Future<void> backup(Operations ops,Account actor,String destination)async{
    await ops.requireAdmin(ops.db,actor);
    if(p.equals(p.absolute(destination),p.absolute(ops.db.path)))throw const FormatException('اختر ملفًا مختلفًا عن قاعدة العمل');
    final temp=await Directory.systemTemp.createTemp('warehouse_backup_');
    try{
      final path=p.join(temp.path,'backup.sqlite3');
      await ops.db.execute('VACUUM INTO ?', [path]);
      await File(path).copy(destination);
      await Operations.audit(ops.db,actor.id,'backup','تم حفظ نسخة احتياطية');
    }finally{await temp.delete(recursive:true);}
  }
  static Future<void> restore(Operations ops,Account actor,String source)async{
    await ops.requireAdmin(ops.db,actor);
    if(p.equals(p.absolute(source),p.absolute(ops.db.path)))throw const FormatException('لا يمكن استعادة قاعدة العمل نفسها');
    if(!await File(source).exists())throw const FormatException('الملف غير موجود');
    final backup=await databaseFactoryFfi.openDatabase(source,options:OpenDatabaseOptions(readOnly:true,singleInstance:false));
    try{
      final integrity=await backup.rawQuery('PRAGMA integrity_check');
      if(integrity.length!=1||integrity.single.values.first!='ok'||(await backup.rawQuery('PRAGMA foreign_key_check')).isNotEmpty){
        throw const FormatException('النسخة الاحتياطية تالفة');
      }
      final snapshot=<String,List<RowData>>{};
      for(final table in tables){
        final cols=await backup.rawQuery('PRAGMA table_info($table)');
        final expected=await ops.db.rawQuery('PRAGMA table_info($table)');
        if(table=='supplier_sources'&&cols.isEmpty){snapshot[table]=[];continue;}
        final names=cols.map((r)=>r['name']).join('|');
        final oldCompatible=(['app_users','stock_operations'].contains(table)&&names==expected.where((r)=>r['name']!='leader').map((r)=>r['name']).join('|'))||
          (table=='operating_units'&&names==expected.where((r)=>!['issue_period','issue_count','issue_notes'].contains(r['name'])).map((r)=>r['name']).join('|'));
        if(cols.isEmpty || (names!=expected.map((r)=>r['name']).join('|')&&!oldCompatible)){
          throw FormatException('النسخة غير متوافقة: $table');
        }
        snapshot[table]=await backup.query(table);
      }
      if(!snapshot['app_users']!.any((r)=>r['role']=='admin'&&r['active']==1)){
        throw const FormatException('النسخة لا تحتوي مديرًا مفعّلًا');
      }
      final restoredLedger=await backup.rawQuery('''
        SELECT o.warehouse_id,l.item_id,SUM(l.quantity) AS total,
          COALESCE((SELECT SUM(x.remaining) FROM stock_lots x WHERE x.warehouse_id=o.warehouse_id AND x.item_id=l.item_id),0) AS lots
        FROM stock_lines l JOIN stock_operations o ON o.id=l.operation_id GROUP BY o.warehouse_id,l.item_id
      ''');
      if(restoredLedger.any((r)=>r['total']!=r['lots']||(r['total'] as int)<0))throw const FormatException('أرصدة النسخة غير متطابقة');
      await ops.db.transaction((t)async{
        await ops.requireAdmin(t,actor);
        for(final table in tables.reversed){await t.delete(table);}
        for(final table in tables){for(final r in snapshot[table]!){await t.insert(table,r);}}
        await Operations.seedSuppliers(t);
        await Operations.normalizeAccounts(t);
        await t.insert('audit_log',{'actor_id':null,'action':'restore','detail':'استعادة بواسطة ${actor.username}'});
      });
    }finally{await backup.close();}
  }
}

