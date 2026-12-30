// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'catalog_store.dart';
import 'operations.dart';
import 'file_services.dart';

class CatalogScreen extends StatefulWidget {
  const CatalogScreen({super.key, required this.store, required this.operations, required this.actor});

  final CatalogStore store;
  final Operations operations;
  final Account actor;

  @override
  State<CatalogScreen> createState() => _CatalogScreenState();
}

class _CatalogScreenState extends State<CatalogScreen> {
  final _amount = TextEditingController();
  List<CatalogEntry> _assignments = [];
  List<CatalogEntry> _items = [];
  List<PortionEntry> _portions = [];
  List<String> _history = [];
  int? _assignment;
  int? _item;
  String _measure = catalogMeasures.first;
  String _importMeasure = catalogMeasures.first;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _run();
  }

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  Future<void> _run([Future<void> Function()? change]) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (change != null) await change();
      final assignments = await widget.store.entries(assignments: true);
      final items = await widget.store.entries(assignments: false);
      final assignment = assignments.any((entry) => entry.id == _assignment)
          ? _assignment
          : assignments.firstOrNull?.id;
      final item = items.any((entry) => entry.id == _item)
          ? _item
          : items.firstOrNull?.id;
      final portions = assignment == null
          ? <PortionEntry>[]
          : await widget.store.portions(assignment);
      final history = assignment == null
          ? <String>[]
          : await widget.store.history(assignment);
      if (!mounted) return;
      setState(() {
        _assignments = assignments;
        _items = items;
        _assignment = assignment;
        _item = item;
        _portions = portions;
        _history = history;
      });
    } on FormatException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } on DatabaseException catch (error) {
      if (mounted) {
        setState(() => _error = error.isUniqueConstraintError()
            ? 'الاسم موجود بالفعل.'
            : 'تعذّر الوصول إلى بيانات التعيين.');
      }
    } catch (error) {
      if (mounted) setState(() => _error = 'تعذّر إتمام العملية: $error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _editName(bool assignment, [CatalogEntry? current]) async {
    var draftName = current?.name ?? '';
    var active = current?.active ?? true;
    final name = await showDialog<String>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: Text(assignment ? 'بيانات نوع التعيين' : 'بيانات الصنف'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(initialValue: draftName, autofocus: true,
                  onChanged: (value) => draftName = value,
                  decoration: const InputDecoration(labelText: 'الاسم')),
              if (assignment)
                SwitchListTile(
                  title: const Text('مفعّل'),
                  value: active,
                  onChanged: (value) => update(() => active = value),
                ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: const Text('إلغاء')),
            FilledButton(onPressed: () => Navigator.pop(context, draftName), child: const Text('حفظ')),
          ],
        ),
      ),
    );
    if (mounted && name != null) {
      await _run(() => widget.operations.saveCatalogName(widget.actor, name, assignment: assignment, id: current?.id, active: active));
    }
  }

  Future<void> _importAssignment(CatalogEntry assignment) async {
    final fallbackMeasure=_importMeasure;
    await _run(() async {
      final path=await FileServices.pick('xlsx');
      if(path==null||!mounted)return;
      final rows=await FileServices.readExcel(path,FileServices.assignmentMeasureHeaders,optionalMeasure:true);
      final parsed=<CatalogImport>[];
      final seen=<String>{};
      for(var i=0;i<rows.length;i++){
        final r=rows[i];
        final measure=r.length>2&&r[2].isNotEmpty?r[2]:fallbackMeasure;
        try{
          if(r[0].isEmpty||!seen.add(r[0].trim()))throw const FormatException('اسم الصنف فارغ أو مكرر');
          Quantity.parse(r[1],measure);
          parsed.add((assignment:assignment.name,item:r[0],amount:r[1],measure:measure));
        }catch(e){throw FormatException('صف البيانات ${i+1}: $e');}
      }
      if(!mounted)return;
      final yes=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(
        title:Text('استيراد ${parsed.length} صنف إلى ${assignment.name}'),
        content:SizedBox(width:480,height:360,child:ListView(children:[
          const Text('سيتم تحديث الأنصبة المطابقة وإضافة الأصناف الجديدة لهذا التعيين فقط.'),
          for(final r in parsed)ListTile(title:Text(r.item),trailing:Text('${r.amount} ${r.measure}')),
        ])),
        actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('إلغاء')),
          FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('اعتماد الاستيراد'))],
      ));
      if(yes!=true||!mounted)return;
      await widget.operations.importCatalog(widget.actor,parsed,assignmentId:assignment.id);
    });
  }

  @override
  Widget build(BuildContext context) {
    final selected = _assignments.where((entry) => entry.id == _assignment).firstOrNull;
    final selectedItem = _items.where((entry) => entry.id == _item).firstOrNull;
    return Scaffold(
      appBar: AppBar(title: const Text('الأصناف وأنواع التعيين')),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          if (_busy) const LinearProgressIndicator(),
          if (_error case final message?)
            Text(message, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          Wrap(
            spacing: 8,
            children: [
              FilledButton(onPressed: _busy ? null : () => _editName(true), child: const Text('إضافة تعيين')),
              OutlinedButton(onPressed: _busy || selected == null ? null : () => _editName(true, selected),
                  child: const Text('تعديل التعيين')),
              OutlinedButton(onPressed: _busy || selected == null ? null : () async {
                final yes = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
                  title: const Text('حذف التعيين؟'),
                  content: const Text('التعيين الذي يحتوي سجل عمليات أو تعديلات لا يُحذف؛ يمكن إيقافه.'),
                  actions: [TextButton(onPressed: () => Navigator.pop(ctx,false), child: const Text('إلغاء')),
                    FilledButton(onPressed: () => Navigator.pop(ctx,true), child: const Text('حذف'))],
                ));
                if (yes == true && mounted) await _run(() => widget.operations.deleteAssignment(widget.actor, selected.id));
              }, child: const Text('حذف التعيين')),
              OutlinedButton(onPressed: _busy ? null : () => _editName(false), child: const Text('إضافة صنف')),
              OutlinedButton(onPressed: _busy || selectedItem == null ? null : () => _editName(false, selectedItem),
                  child: const Text('تعديل الصنف')),
            ],
          ),
          DropdownButton<int>(
            value: _assignment,
            hint: const Text('نوع التعيين'),
            items: [for (final entry in _assignments)
              DropdownMenuItem(value: entry.id,
                  child: Text(entry.active ? entry.name : '${entry.name} (متوقف)'))],
            onChanged: _busy ? null : (value) {
              setState(() => _assignment = value);
              _run();
            },
          ),
          if(selected!=null)...[
            Text('استيراد أصناف تعيين: ${selected.name}'),
            const Text('ملف Excel: اسم الصنف، نصيب الفرد، ووحدة القياس (اختيارية).'),
            Row(children:[
              const Text('وحدة القياس الافتراضية: '),
              DropdownButton<String>(value:_importMeasure,items:[for(final m in catalogMeasures)DropdownMenuItem(value:m,child:Text(m))],
                onChanged:_busy?null:(v)=>setState(()=>_importMeasure=v!)),
            ]),
            Wrap(spacing:8,runSpacing:8,children:[
              FilledButton.icon(onPressed:_busy?null:()=>_importAssignment(selected),icon:const Icon(Icons.upload_file),label:const Text('رفع Excel لهذا التعيين')),
              OutlinedButton.icon(onPressed:_busy?null:()=>_run(()=>FileServices.saveExcel(FileServices.assignmentHeaders,[],'assignment_template.xlsx')),icon:const Icon(Icons.download),label:const Text('تحميل القالب')),
              OutlinedButton.icon(onPressed:_busy?null:()=>_run(()=>FileServices.saveExcel(FileServices.assignmentMeasureHeaders,[['أرز','100','جرام'],['سكر','50','جرام'],['زيت','20','ملليلتر']],'assignment_example.xlsx')),icon:const Icon(Icons.download),label:const Text('تحميل مثال')),
            ]),
            const Divider(),
          ],
          DropdownButton<int>(
            value: _item,
            hint: const Text('الصنف'),
            items: [for (final entry in _items)
              DropdownMenuItem(value: entry.id, child: Text(entry.name))],
            onChanged: _busy ? null : (value) => setState(() => _item = value),
          ),
          TextField(controller: _amount, enabled: !_busy,
              decoration: const InputDecoration(labelText: 'نصيب الفرد')),
          const Text('وحدة القياس للنصيب اليدوي'),
          DropdownButton<String>(
            value: _measure,
            items: [for (final measure in catalogMeasures)
              DropdownMenuItem(value: measure, child: Text(measure))],
            onChanged: _busy ? null : (value) => setState(() => _measure = value!),
          ),
          FilledButton(
            onPressed: _busy || _assignment == null || _item == null ? null : () =>
                _run(() => widget.operations.saveCatalogPortion(widget.actor, _assignment!, _item!, _amount.text, _measure)),
            child: const Text('حفظ النصيب'),
          ),
          const Divider(),
          const Text('الأنصبة الحالية'),
          for (final portion in _portions)
            ListTile(title: Text(portion.item), subtitle: Text('${portion.amount} ${portion.measure}')),
          const Divider(),
          const Text('سجل تعديل الأنصبة'),
          for (final change in _history) ListTile(title: Text(change)),
        ],
      ),
    );
  }
}


