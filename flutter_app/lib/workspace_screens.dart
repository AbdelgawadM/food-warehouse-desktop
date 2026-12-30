import 'dart:ui' show PointerDeviceKind;
import 'dart:math' as math;
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'catalog_store.dart';
import 'operations.dart';
import 'warehouse_store.dart';
import 'file_services.dart';

String roleLabel(String role)=>switch(role){'admin'=>'مدير النظام','manager'=>'مسؤول المستودع',_=>'حساب سابق'};
String messageOf(Object e)=>e is FormatException?e.message:e is DatabaseException && e.isUniqueConstraintError()?'البيانات موجودة بالفعل': 'تعذّر تنفيذ العملية: $e';
String value(Object? x)=>x?.toString()??'—';
String qty(Object? x)=>Quantity.show((x as num?)?.toInt()??0);
Map<String,String> options(List<RowData> rows,{String label='name'})=>{for(final r in rows)'${r['id']}':value(r[label])};
String first(Map<String,String> values)=>values.keys.firstOrNull??'';
int number(String? value)=>int.tryParse(value??'')??0;

Future<bool> confirm(BuildContext context,String message)async=>await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(
  title:const Text('تأكيد العملية'),content:Text(message),actions:[
    TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('إلغاء')),
    FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('تأكيد')),
  ]))??false;

Future<void> apply(BuildContext context,Future<void> Function() action,[VoidCallback? refresh])async{
  final messenger=ScaffoldMessenger.of(context);
  // A modal busy route prevents duplicate approvals.
  showDialog<void>(context:context,barrierDismissible:false,builder:(_)=>const PopScope(canPop:false,child:Center(child:Card(child:Padding(padding:EdgeInsets.all(24),child:CircularProgressIndicator())))));
  final navigator=Navigator.of(context,rootNavigator:true);
  String result='تم الحفظ';
  var success=false;
  try{await action();success=true;}catch(e){result=messageOf(e);}
  if(navigator.mounted)navigator.pop();
  if(context.mounted){
    messenger.showSnackBar(SnackBar(content:Text(result)));
    if(success)refresh?.call();
  }
}

Future<String?> chooseDate(BuildContext context,String current,{bool future=false})async{
  final now=DateTime.now();
  final min=DateTime(1900),max=future?DateTime(2200):DateTime(now.year,now.month,now.day);
  final parsed=DateTime.tryParse(current)??now;
  final initial=parsed.isBefore(min)?min:parsed.isAfter(max)?max:parsed;
  final chosen=await showDatePicker(context:context,firstDate:min,lastDate:max,initialDate:initial);
  return chosen?.toIso8601String().substring(0,10);
}
class CalendarField extends StatelessWidget{
  const CalendarField({super.key,required this.controller,required this.label,this.onChanged});
  final TextEditingController controller;final String label;final VoidCallback? onChanged;
  @override Widget build(BuildContext context)=>TextField(controller:controller,readOnly:true,
    decoration:InputDecoration(labelText:label,suffixIcon:const Icon(Icons.calendar_month)),
    onTap:()async{final d=await chooseDate(context,controller.text);if(d!=null&&context.mounted){controller.text=d;onChanged?.call();}});
}
class FieldSpec{
  const FieldSpec(this.key,this.label,{this.initial='',this.choices,this.secret=false,this.required=true,this.isDate=false});
  final String key,label,initial;
  final Map<String,String>? choices;
  final bool secret,required,isDate;
}
Future<Map<String,String>?> editDialog(BuildContext context,String title,List<FieldSpec> fields,{String action='حفظ'})async{
  final entries={for(final f in fields)f.key:f.choices!=null && !f.choices!.containsKey(f.initial)?first(f.choices!):f.initial};
  final form=GlobalKey<FormState>();
  return showDialog<Map<String,String>>(context:context,builder:(ctx)=>AlertDialog(
    title:Text(title),
    content:SizedBox(width:480,child:Form(key:form,child:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
      for(final f in fields)Padding(padding:const EdgeInsets.only(bottom:12),child:f.isDate
        ?FormField<String>(initialValue:entries[f.key],validator:(v)=>f.required&&(v??'').isEmpty?'الحقل مطلوب':null,
          builder:(state)=>InputDecorator(decoration:InputDecoration(labelText:f.label,errorText:state.errorText),child:Row(children:[
            Expanded(child:TextButton(onPressed:()async{
              final date=await chooseDate(ctx,state.value??'',future:true);
              if(date!=null&&state.mounted){entries[f.key]=date;state.didChange(date);}
            },child:Text((state.value??'').isEmpty?'اختيار التاريخ':state.value!))),
            if(!f.required&&state.value?.isNotEmpty==true)IconButton(tooltip:'مسح التاريخ',onPressed:(){entries[f.key]='';state.didChange('');},icon:const Icon(Icons.clear)),
          ])))
        :f.choices==null
        ?TextFormField(initialValue:entries[f.key],obscureText:f.secret,decoration:InputDecoration(labelText:f.label),
          onChanged:(v)=>entries[f.key]=v, validator:(v)=>f.required && (v??'').trim().isEmpty?'الحقل مطلوب':null)
        // ignore: deprecated_member_use
        :DropdownButtonFormField<String>(value:f.choices!.containsKey(entries[f.key])?entries[f.key]:null,
          isExpanded:true,decoration:InputDecoration(labelText:f.label),
          items:[for(final c in f.choices!.entries)DropdownMenuItem(value:c.key,child:Text(c.value,overflow:TextOverflow.ellipsis))],
          onChanged:(v)=>entries[f.key]=v??'',validator:(v)=>f.required && (v??'').isEmpty?'اختر قيمة':null)),
    ])))),
    actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('إلغاء')),
      FilledButton(onPressed:(){if(form.currentState!.validate())Navigator.pop(ctx,entries);},child:Text(action))],
  ));
}

class Loaded<T> extends StatefulWidget{
  const Loaded({super.key,required this.load,required this.builder});
  final Future<T> Function() load;
  final Widget Function(BuildContext,T,VoidCallback) builder;
  @override State<Loaded<T>> createState()=>_LoadedState<T>();
}
class _LoadedState<T> extends State<Loaded<T>>{
  late Future<T> future;
  @override void initState(){super.initState();future=widget.load();}
  @override void didUpdateWidget(covariant Loaded<T> oldWidget){super.didUpdateWidget(oldWidget);}
  void refresh()=>setState(()=>future=widget.load());
  @override Widget build(BuildContext context)=>FutureBuilder<T>(future:future,builder:(ctx,snapshot){
    if(snapshot.connectionState!=ConnectionState.done)return const Center(child:CircularProgressIndicator());
    if(snapshot.hasError)return Center(child:Column(mainAxisSize:MainAxisSize.min,children:[
      Text(messageOf(snapshot.error!)),TextButton(onPressed:refresh,child:const Text('إعادة المحاولة')),
    ]));
    return widget.builder(ctx,snapshot.data as T,refresh);
  });
}
class PageBody extends StatelessWidget{
  const PageBody({super.key,required this.title,required this.children, this.actions=const[]});
  final String title;final List<Widget> children,actions;
  @override Widget build(BuildContext context)=>ListView(padding:const EdgeInsets.all(24),children:[
    Wrap(alignment:WrapAlignment.spaceBetween,crossAxisAlignment:WrapCrossAlignment.center,spacing:12,runSpacing:12,
      children:[Text(title,style:Theme.of(context).textTheme.headlineSmall),Wrap(spacing:8,runSpacing:8,children:actions)]),
    const SizedBox(height:20),...children,
  ]);
}
class DataGrid extends StatefulWidget{
  const DataGrid({super.key,required this.headers,required this.rows,this.onTap,this.search=true});
  final List<String> headers;final List<List<String>> rows;final ValueChanged<int>? onTap;final bool search;
  @override State<DataGrid> createState()=>_DataGridState();
}
class _DataGridState extends State<DataGrid>{
  final horizontal=ScrollController();
  @override void dispose(){horizontal.dispose();super.dispose();}
  String query='';int? sort;bool asc=true;int page=0;
  static const pageSize=50;
  @override Widget build(BuildContext context){
    final indices=[for(var i=0;i<widget.rows.length;i++)if(widget.rows[i].any((v)=>v.toLowerCase().contains(query.toLowerCase())))i];
    if(sort!=null && sort!<widget.headers.length){
      indices.sort((a,b){final x=widget.rows[a][sort!],y=widget.rows[b][sort!];final xn=double.tryParse(x),yn=double.tryParse(y);
        return (xn!=null&&yn!=null?xn.compareTo(yn):x.compareTo(y))*(asc?1:-1);});
    }
    final pages=math.max(1,(indices.length/pageSize).ceil());
    final current=math.min(page,pages-1);
    final visible=indices.skip(current*pageSize).take(pageSize);
    return Card(child:Padding(padding:const EdgeInsets.all(12),child:Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
      if(widget.search)TextField(decoration:const InputDecoration(prefixIcon:Icon(Icons.search),labelText:'بحث في الجدول'),onChanged:(v)=>setState((){query=v;page=0;})),
      if(indices.isEmpty)const Padding(padding:EdgeInsets.all(20),child:Text('لا توجد بيانات')),
      if(indices.isNotEmpty)ScrollConfiguration(behavior:ScrollConfiguration.of(context).copyWith(scrollbars:false,dragDevices:PointerDeviceKind.values.toSet()),
        child:Scrollbar(controller:horizontal,thumbVisibility:true,trackVisibility:true,child:SingleChildScrollView(controller:horizontal,scrollDirection:Axis.horizontal,padding:const EdgeInsets.only(bottom:14),child:DataTable(
        sortColumnIndex:sort,sortAscending:asc,showCheckboxColumn:false,
        columns:[for(var i=0;i<widget.headers.length;i++)DataColumn(label:Text(widget.headers[i]),onSort:(index,direction)=>setState((){sort=index;asc=direction;page=0;}))],
        rows:[for(final i in visible)DataRow(onSelectChanged:widget.onTap==null?null:(_)=>widget.onTap!(i),
          cells:[for(final c in widget.rows[i])DataCell(Text(c))])],
      )))),
      Row(children:[Text('${indices.length} سجل'),const Spacer(),if(pages>1)...[
        IconButton(onPressed:current==0?null:()=>setState(()=>page=current-1),icon:const Icon(Icons.chevron_right),tooltip:'السابق'),
        Text('${current+1} / $pages'),IconButton(onPressed:current+1==pages?null:()=>setState(()=>page=current+1),icon:const Icon(Icons.chevron_left),tooltip:'التالي'),
      ]]),
    ])));
  }
}

class WarehousePage extends StatelessWidget{
  const WarehousePage({super.key,required this.store,required this.actor});
  final WarehouseStore store;final Account actor;
  @override Widget build(BuildContext context)=>Loaded(load:()=>store.operations.warehouses(actor),builder:(ctx,rows,refresh)=>PageBody(
    title:'المستودعات',actions:[if(rows.isEmpty)FilledButton.icon(icon:const Icon(Icons.add),label:const Text('إضافة مستودع'),onPressed:()async{
      final f=await editDialog(ctx,'مستودع جديد',[const FieldSpec('name','اسم المستودع')]);
      if(f!=null&&ctx.mounted)await apply(ctx,()async{if(!await store.add(f['name']!,actor:actor))throw const FormatException('الاسم موجود بالفعل');},refresh);
    })],children:[DataGrid(headers:const ['الرقم','اسم المستودع'],rows:[for(final r in rows)[value(r['id']),value(r['name'])]])],
  ));
}

class AccountsPage extends StatelessWidget{
  const AccountsPage({super.key,required this.store,required this.actor});
  final WarehouseStore store;final Account actor;
  @override Widget build(BuildContext context){
    final o=store.operations;
    return Loaded(load:()async=>(users:await o.users(actor),warehouses:await o.warehouses(actor)),builder:(ctx,data,refresh){
      Future<void> edit(RowData row)async{
        final f=await editDialog(ctx,'تعديل الحساب',[
          FieldSpec('username','اسم المستخدم',initial:value(row['username'])),
          const FieldSpec('password','كلمة مرور جديدة (اختياري)',secret:true,required:false),
        ]);
        if(f==null||!ctx.mounted)return;
        await apply(ctx,()=>o.saveAccount(actor,id:row['id'] as int,username:f['username']!,password:f['password']!,role:value(row['role'])),refresh);
      }
      return PageBody(title:'الحسابات',children:[
        const Text('حساب مدير النظام وحساب مسؤول المستودع. المسؤول ينشئ حسابه مرة واحدة من شاشة الدخول.'),
        const SizedBox(height:12),
        DataGrid(headers:const ['اسم المستخدم','الدور','المستودع'],rows:[
          for(final r in data.users)[value(r['username']),roleLabel(value(r['role'])),options(data.warehouses)[value(r['warehouse_id'])]??'—'],
        ],onTap:(i)=>edit(data.users[i])),
      ]);
    });
  }
}

class MovementPage extends StatefulWidget{
  const MovementPage({super.key,required this.ops,required this.actor,required this.kind});
  final Operations ops;final Account actor;final String kind;
  @override State<MovementPage> createState()=>_MovementPageState();
}
class _MovementPageState extends State<MovementPage>{
  final lines=<StockLine>[],outputs=<StockLine>[];
  String? warehouse,assignment;
  final day=TextEditingController(text:Operations.today()),document=TextEditingController(),supplier=TextEditingController(),notes=TextEditingController(),people=TextEditingController(text:'1');
  @override void dispose(){for(final c in [day,document,supplier,notes,people]){c.dispose();}super.dispose();}
  @override Widget build(BuildContext context){
    final o=widget.ops,a=widget.actor,k=widget.kind;
    final positive=['receipt','opening','adjustment_in'].contains(k);
    return Loaded(key:ValueKey(k),load:()async=>(warehouses:await o.warehouses(a),items:await o.items(a),assignments:await o.assignments(a),suppliers:k=='receipt'?await o.suppliers(a):<RowData>[]),
      builder:(ctx,data,refresh){
        final ws=options(data.warehouses),items=options(data.items),types=options(data.assignments);
        final selectedWarehouse=ws.containsKey(warehouse)?warehouse!:first(ws);
        final selectedAssignment=types.containsKey(assignment)?assignment!:first(types);
        Future<void> addLine(bool output)async{
          final f=await editDialog(ctx,output?'إضافة منتج نهائي':'إضافة صنف',[
            FieldSpec('item','الصنف',choices:items),const FieldSpec('amount','الكمية'),
            FieldSpec('measure','وحدة القياس',choices:{for(final m in catalogMeasures)m:m}),
            if(positive||output)const FieldSpec('expiry','تاريخ الصلاحية (اختياري)',required:false,isDate:true),
            if(k=='production'&&!output)const FieldSpec('loss','الفاقد ضمن الكمية الخام',initial:'0'),
          ],action:'إضافة');
          if(f==null||!mounted)return;
          try{
            Quantity.parse(f['amount']!,f['measure']!);
            if((f['expiry']??'').isNotEmpty)Operations.date(f['expiry']!);
            if(f.containsKey('loss')&&f['loss']!='0')Quantity.parse(f['loss']!,f['measure']!);
            setState(()=>(output?outputs:lines).add(StockLine(number(f['item']),f['amount']!,f['measure']!,expiry:f['expiry'],loss:f['loss']??'0')));
          }catch(e){if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(messageOf(e))));}
        }
        Widget listing(List<StockLine> source,bool output)=>Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
          for(var i=0;i<source.length;i++)Card(child:ListTile(title:Text(items['${source[i].item}']??'صنف'),
            subtitle:Text('${source[i].amount} ${source[i].measure}${source[i].expiry?.isNotEmpty==true?' · صلاحية ${source[i].expiry}':''}${source[i].loss!='0'?' · فاقد ${source[i].loss}':''}'),
            trailing:IconButton(tooltip:'حذف البند',icon:const Icon(Icons.delete_outline),onPressed:()=>setState(()=>source.removeAt(i))))),
          Align(alignment:AlignmentDirectional.centerStart,child:OutlinedButton.icon(onPressed:items.isEmpty?null:()=>addLine(output),icon:const Icon(Icons.add),label:Text(output?'إضافة ناتج':'إضافة صنف'))),
        ]);
        return PageBody(title:Operations.kinds[k]!,children:[
          if(ws.isEmpty||items.isEmpty||k=='receipt'&&types.isEmpty)const Text('أكمل تعريف المستودعات والأصناف وأنواع التعيين أولاً.'),
          // ignore: deprecated_member_use
          if(k!='receipt')DropdownButtonFormField<String>(value:selectedWarehouse.isEmpty?null:selectedWarehouse,decoration:const InputDecoration(labelText:'المستودع'),
            items:[for(final e in ws.entries)DropdownMenuItem(value:e.key,child:Text(e.value))],onChanged:(v)=>setState(()=>warehouse=v)),
          const SizedBox(height:12),
          if(k=='receipt')...[
            Row(children:[
              Expanded(child:DropdownButtonFormField<String>(
                key:ValueKey('supplier:${supplier.text}'),initialValue:data.suppliers.any((r)=>r['name']==supplier.text)?supplier.text:null,
                isExpanded:true,decoration:const InputDecoration(labelText:'الجهة الموردة'),
                items:[for(final r in data.suppliers)DropdownMenuItem(value:value(r['name']),child:Text(value(r['name'])))],
                onChanged:(v)=>setState(()=>supplier.text=v??''))),
              const SizedBox(width:12),
              OutlinedButton.icon(icon:const Icon(Icons.add),label:const Text('إضافة جهة'),onPressed:()async{
                final f=await editDialog(ctx,'إضافة جهة موردة',[const FieldSpec('name','اسم الجهة الموردة')]);
                if(f==null||!ctx.mounted)return;
                await apply(ctx,()async{await o.saveSupplier(a,f['name']!);if(mounted)setState(()=>supplier.text=f['name']!.trim());},refresh);
              }),
            ]),
            const SizedBox(height:12),
            // ignore: deprecated_member_use
            DropdownButtonFormField<String>(value:selectedAssignment.isEmpty?null:selectedAssignment,decoration:const InputDecoration(labelText:'نوع التعيين'),
              items:[for(final e in types.entries)DropdownMenuItem(value:e.key,child:Text(e.value))],onChanged:(v)=>setState(()=>assignment=v)),
            const SizedBox(height:12),TextField(controller:document,decoration:const InputDecoration(labelText:'رقم مستند الاستلام')),
            const SizedBox(height:12),
          ],
          if(k=='internal')...[TextField(controller:people,decoration:const InputDecoration(labelText:'عدد المستفيدين')),const SizedBox(height:12)],
          CalendarField(controller:day,label:'التاريخ'),
          const SizedBox(height:12),TextField(controller:notes,decoration:const InputDecoration(labelText:'ملاحظات / سبب التسوية')),
          const SizedBox(height:18),Text(k=='production'?'المواد الخام':'الأصناف',style:Theme.of(ctx).textTheme.titleMedium),
          listing(lines,false),
          if(k=='production')...[const Divider(),Text('النواتج',style:Theme.of(ctx).textTheme.titleMedium),listing(outputs,true)],
          const SizedBox(height:20),
          FilledButton(onPressed:lines.isEmpty||selectedWarehouse.isEmpty||k=='production'&&outputs.isEmpty||k=='receipt'&&(selectedAssignment.isEmpty||supplier.text.isEmpty)?null:()async{
            if(!await confirm(ctx,'اعتماد الحركة وتحديث المخزون؟')||!ctx.mounted)return;
            await apply(ctx,()async{
              await o.move(a,kind:k,warehouse:number(selectedWarehouse),day:day.text.trim(),lines:List.of(lines),outputs:List.of(outputs),
                people:k=='internal'?number(people.text):null,assignment:k=='receipt'?number(selectedAssignment):null,
                document:document.text,supplier:supplier.text,notes:notes.text);
              if(mounted)setState((){lines.clear();outputs.clear();document.clear();supplier.clear();notes.clear();});
            },refresh);
          },child:const Text('اعتماد الحركة')),
        ]);
      });
  }
}

class AdjustmentsPage extends StatefulWidget{
  const AdjustmentsPage({super.key,required this.ops,required this.actor});
  final Operations ops;final Account actor;
  @override State<AdjustmentsPage> createState()=>_AdjustmentsPageState();
}
class _AdjustmentsPageState extends State<AdjustmentsPage>{
  String kind='opening';
  @override Widget build(BuildContext context)=>Column(children:[
    Padding(padding:const EdgeInsets.all(12),child:Wrap(spacing:8,children:[
      for(final k in ['opening','adjustment_in','adjustment_out'])ChoiceChip(label:Text(Operations.kinds[k]!),selected:kind==k,onSelected:(_)=>setState(()=>kind=k)),
    ])),
    Expanded(child:MovementPage(key:ValueKey(kind),ops:widget.ops,actor:widget.actor,kind:kind)),
  ]);
}

class IssuePage extends StatefulWidget{
  const IssuePage({super.key,required this.ops,required this.actor,this.internal=false});
  final bool internal;
  final Operations ops;final Account actor;
  @override State<IssuePage> createState()=>_IssuePageState();
}
class _IssuePageState extends State<IssuePage>{
  String? unit,assignment;
  final excluded=<int>{};
  final people=TextEditingController(text:'1'),days=TextEditingController(text:'1'),day=TextEditingController(text:Operations.today());
  List<RowData> quote=[];String? signature;
  @override void dispose(){people.dispose();days.dispose();day.dispose();super.dispose();}
  @override Widget build(BuildContext context){
    final o=widget.ops,a=widget.actor;
    return Loaded(load:()async=>(units:await o.units(a),assignments:await o.assignments(a)),builder:(ctx,data,refresh){
      final us=options(data.units),types=options(data.assignments);
      final u=widget.internal?'internal':us.containsKey(unit)?unit!:first(us),t=types.containsKey(assignment)?assignment!:first(types);
      String stamp()=>'$u:$t:${people.text}:${days.text}:${day.text}';
      void clear()=>setState((){quote=[];signature=null;excluded.clear();});
      return PageBody(title:widget.internal?'الاستهلاك الداخلي':'صرف التعيين',children:[
        if(u.isEmpty||types.isEmpty)const Text('لا توجد وحدة أو تعيين مفعّل متاح لهذا الحساب.'),
        // ignore: deprecated_member_use
        if(!widget.internal)DropdownButtonFormField<String>(value:u.isEmpty?null:u,decoration:const InputDecoration(labelText:'الوحدة'),items:[for(final e in us.entries)DropdownMenuItem(value:e.key,child:Text(e.value))],onChanged:a.unitUser?null:(v){unit=v;clear();}),
        if(!widget.internal&&u.isNotEmpty)...[
          Text('معدل الصرف: ${Operations.issueRateLabel(data.units.firstWhere((r)=>r['id'].toString()==u))}'),
          if((data.units.firstWhere((r)=>r['id'].toString()==u)['issue_notes']?.toString()??'').isNotEmpty)
            Text(value(data.units.firstWhere((r)=>r['id'].toString()==u)['issue_notes'])),
        ],
        const SizedBox(height:12),
        // ignore: deprecated_member_use
        DropdownButtonFormField<String>(value:t.isEmpty?null:t,decoration:const InputDecoration(labelText:'نوع التعيين'),items:[for(final e in types.entries)DropdownMenuItem(value:e.key,child:Text(e.value))],onChanged:(v){assignment=v;excluded.clear();clear();}),
        const SizedBox(height:12),
        Row(children:[Expanded(child:TextField(controller:people,onChanged:(_)=>clear(),decoration:const InputDecoration(labelText:'عدد الأفراد'))),
          const SizedBox(width:12),Expanded(child:TextField(controller:days,onChanged:(_)=>clear(),decoration:const InputDecoration(labelText:'عدد الأيام')))]),
        const SizedBox(height:12),CalendarField(controller:day,label:'تاريخ الصرف',onChanged:clear),
        const SizedBox(height:14),
        FilledButton(onPressed:u.isEmpty||t.isEmpty?null:()async{
          try{
            final current=stamp();
            final q=await o.quote(a,number(t),number(people.text),number(days.text));
            if(mounted && current==stamp())setState((){quote=q;signature=current;excluded..clear()..addAll(q.map((r)=>r['item_id'] as int));});
          }catch(e){if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(messageOf(e))));}
        },child:const Text('اختيار الأصناف')),
        if(quote.isNotEmpty)...[
          const SizedBox(height:12),
          for(final q in quote)CheckboxListTile(
            value:!excluded.contains(q['item_id']),title:Text(value(q['name'])),
            onChanged:(v)=>setState((){v==true?excluded.remove(q['item_id']):excluded.add(q['item_id'] as int);})),
          const SizedBox(height:12),
          FilledButton(onPressed:signature!=stamp()||quote.every((q)=>excluded.contains(q['item_id']))?null:()async{
            final selected=quote.where((q)=>!excluded.contains(q['item_id'])).toList();
            final confirmed=await showDialog<bool>(context:ctx,builder:(dialog)=>AlertDialog(
              title:const Text('مراجعة إجمالي كميات الصرف'),
              content:SizedBox(width:480,child:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
                for(final q in selected)ListTile(title:Text(value(q['name'])),trailing:Text('${qty(q['quantity'])} ${q['base']}')),
                const Text('اعتماد العملية يخصم الكميات من المخزون.'),
              ]))),
              actions:[TextButton(onPressed:()=>Navigator.pop(dialog,false),child:const Text('إلغاء')),
                FilledButton(onPressed:()=>Navigator.pop(dialog,true),child:const Text('اعتماد الصرف'))],
            ));
            if(confirmed!=true||!ctx.mounted)return;
            await apply(ctx,()async{
              final id=await o.issue(a,unit:widget.internal?null:number(u),items:{for(final q in quote)if(!excluded.contains(q['item_id']))q['item_id'] as int},assignment:number(t),people:number(people.text),days:number(days.text),day:day.text.trim(),reviewed:quote.where((q)=>!excluded.contains(q['item_id'])).toList());
              if(mounted){clear();ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text('تم اعتماد إذن رقم $id')));}
            });
          },child:const Text('مراجعة واعتماد الصرف')),
        ],
      ]);
    });
  }
}

String balanceStatus(RowData r){
  final available=(r['balance'] as int)-(r['expired'] as int);
  return available<=0?'نفد':available<=(r['threshold'] as int)?'قرب النفاد':'متاح';
}

class BalancesPage extends StatelessWidget{
  const BalancesPage({super.key,required this.ops,required this.actor});
  final Operations ops;final Account actor;
  @override Widget build(BuildContext context)=>Loaded(load:()async=>(balances:await ops.balances(actor),expiry:await ops.expiryAlerts(actor),
    warehouses:await ops.warehouses(actor),items:await ops.items(actor)),builder:(ctx,d,refresh){
    Future<void> threshold()async{
      final f=await editDialog(ctx,'حد إعادة الطلب',[
        FieldSpec('warehouse','المستودع',choices:options(d.warehouses)),FieldSpec('item','الصنف',choices:options(d.items)),
        const FieldSpec('amount','حد إعادة الطلب'),FieldSpec('measure','الوحدة',choices:{for(final m in catalogMeasures)m:m}),
      ]);
      if(f!=null&&ctx.mounted)await apply(ctx,()=>ops.setThreshold(actor,number(f['warehouse']),number(f['item']),f['amount']!,f['measure']!),refresh);
    }
    Future<void> details(RowData row)async{
      try{
        final records=await ops.reportLines(actor,search:value(row['item']));
        final rows=records.where((r)=>r['warehouse_id']==row['warehouse_id']&&r['item_id']==row['item_id']).toList();
        if(!ctx.mounted)return;
        await showDialog<void>(context:ctx,builder:(dialog)=>AlertDialog(title:Text('حركة ${row['item']} · ${row['warehouse']}'),content:SizedBox(width:750,height:450,
          child:ListView(children:[DataGrid(headers:const ['رقم العملية','التاريخ','نوع العملية','الكمية','الوحدة'],rows:[for(final r in rows)[value(r['operation']),value(r['day']),Operations.kinds[r['kind']]??value(r['kind']),qty(r['quantity']),value(r['measure'])]])])),
          actions:[TextButton(onPressed:()=>Navigator.pop(dialog),child:const Text('إغلاق'))]));
      }catch(e){if(ctx.mounted)ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(content:Text(messageOf(e))));}
    }
    return PageBody(title:'المخزون والتنبيهات',actions:[
      if(actor.admin)FilledButton.icon(onPressed:threshold,icon:const Icon(Icons.tune),label:const Text('حد إعادة الطلب')),
      OutlinedButton.icon(onPressed:refresh,icon:const Icon(Icons.refresh),label:const Text('تحديث')),
    ],children:[
      DataGrid(headers:const ['المستودع','الصنف','التعيينات','الوحدة','الوارد','صرف الوحدات','إجمالي الإضافة','إجمالي الخصم','الرصيد','منتهي الصلاحية','الحد','الحالة'],
        rows:[for(final r in d.balances)[value(r['warehouse']),value(r['item']),value(r['assignments']),value(r['measure']),qty(r['received']),qty(r['issued']),qty(r['incoming']),qty(r['outgoing']),qty(r['balance']),qty(r['expired']),qty(r['threshold']),balanceStatus(r)]],
        onTap:(i)=>details(d.balances[i])),
      const SizedBox(height:16),Text('الصلاحية خلال 30 يومًا أو منتهية',style:Theme.of(ctx).textTheme.titleLarge),
      DataGrid(headers:const ['المستودع','الصنف','الصلاحية','الكمية المتبقية','الوحدة'],rows:[for(final r in d.expiry)[value(r['warehouse']),value(r['item']),value(r['expiry']),qty(r['remaining']),value(r['measure'])]]),
    ]);
  });
}

class DashboardPage extends StatelessWidget{
  const DashboardPage({super.key,required this.ops,required this.actor});
  final Operations ops;final Account actor;
  @override Widget build(BuildContext context)=>Loaded(load:()async{
    final month='${Operations.today().substring(0,7)}-01';
    return (balances:await ops.balances(actor),expiry:await ops.expiryAlerts(actor),history:await ops.history(actor,from:month),
      units:await ops.units(actor),items:await ops.items(actor),leader:await ops.leaderName(actor));
  },builder:(ctx,d,refresh){
    final receipts=d.history.where((r)=>r['kind']=='receipt').length;
    final issues=d.history.where((r)=>r['kind']=='issue').length;
    final low=d.balances.where((r)=>balanceStatus(r)=='قرب النفاد').length;
    final empty=d.balances.where((r)=>balanceStatus(r)=='نفد').length;
    final totals=<String,int>{};
    final consumed=<String,int>{};
    final ranked=List<RowData>.of(d.balances)..sort((a,b)=>(b['consumed'] as int).compareTo(a['consumed'] as int));
    for(final r in ranked){final measure=value(r['measure']);consumed[measure]=(consumed[measure]??0)+(r['consumed'] as int);}
    for(final r in d.balances){final unit=value(r['measure']);totals[unit]=(totals[unit]??0)+(r['balance'] as int);}
    Widget metric(String label,String count,IconData icon)=>SizedBox(width:190,child:Card(child:Padding(padding:const EdgeInsets.all(16),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[

      Icon(icon,color:Theme.of(ctx).colorScheme.primary),const SizedBox(height:10),Text(count,style:Theme.of(ctx).textTheme.headlineSmall),Text(label),
    ]))));
    return PageBody(title:'لوحة التحكم',actions:[IconButton(onPressed:refresh,icon:const Icon(Icons.refresh),tooltip:'تحديث')],children:[
      if(actor.role=='manager')Card(child:ListTile(title:const Text('قائد الوحدة'),subtitle:Text(d.leader),trailing:TextButton(child:const Text('تعديل'),onPressed:()async{
        final f=await editDialog(ctx,'تعديل اسم القائد',[FieldSpec('name','اسم قائد الوحدة',initial:d.leader)]);
        if(f!=null&&ctx.mounted)await apply(ctx,()=>ops.setLeader(actor,f['name']!),refresh);
      }))),
      Wrap(spacing:8,runSpacing:8,children:[
        metric('الأصناف المسجلة',d.items.length.toString(),Icons.category),metric('الوحدات النشطة',d.units.length.toString(),Icons.groups),
        metric('الوارد هذا الشهر','$receipts',Icons.move_to_inbox),metric('الصرف هذا الشهر','$issues',Icons.outbox),
        metric('قرب النفاد','$low',Icons.warning_amber),metric('نفد','$empty',Icons.error_outline),metric('دفعات قرب انتهاء الصلاحية','${d.expiry.length}',Icons.event_busy),
        for(final e in totals.entries)metric('إجمالي الرصيد · ${e.key}',Quantity.show(e.value),Icons.inventory_2_outlined),
      ]),
      const SizedBox(height:20),Text('حركة المخزون خلال الشهر',style:Theme.of(ctx).textTheme.titleLarge),
      Card(child:Padding(padding:const EdgeInsets.all(18),child:Column(children:[
        for(final e in Operations.kinds.entries)Row(children:[
          SizedBox(width:145,child:Text(e.value)),Expanded(child:Padding(padding:const EdgeInsets.symmetric(vertical:10),child:LinearProgressIndicator(
            minHeight:16,borderRadius:BorderRadius.circular(5),
            value:d.history.isEmpty?0:d.history.where((r)=>r['kind']==e.key).length/d.history.length))),
          const SizedBox(width:10),Text('${d.history.where((r)=>r['kind']==e.key).length}'),
        ]),
      ]))),
      const SizedBox(height:18),Text('الوارد والمنصرف لكل صنف',style:Theme.of(ctx).textTheme.titleLarge),
      for(final r in d.balances)Card(child:Padding(padding:const EdgeInsets.all(12),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
        Text('${r['item']} · ${r['warehouse']} (${r['measure']})'),
        const SizedBox(height:8),Text('إضافة: ${qty(r['incoming'])}'),LinearProgressIndicator(value:(r['incoming'] as int)/math.max(1,math.max(r['incoming'] as int,r['outgoing'] as int))),
        const SizedBox(height:7),Text('خصم: ${qty(r['outgoing'])}'),LinearProgressIndicator(value:(r['outgoing'] as int)/math.max(1,math.max(r['incoming'] as int,r['outgoing'] as int)),color:Colors.orange),
      ]))),
      const SizedBox(height:20),Text('الأصناف الأكثر استهلاكاً ونسبها حسب وحدة القياس',style:Theme.of(ctx).textTheme.titleLarge),
      for(final measure in consumed.keys)
        Card(child:Padding(padding:const EdgeInsets.all(12),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
          Text('الاستهلاك بوحدة $measure'),
          for(final r in ranked.where((r)=>r['measure']==measure && (r['consumed'] as int)>0).take(10))...[
            Text('${r['item']} · ${r['warehouse']} · ${qty(r['consumed'])} (${((r['consumed'] as int)*100/math.max(1,consumed[measure]!)).toStringAsFixed(1)}%)'),
            LinearProgressIndicator(value:(r['consumed'] as int)/math.max(1,consumed[measure]!)),
            const SizedBox(height:8),
          ],
          if(consumed[measure]==0)const Text('لا يوجد استهلاك مسجل'),
        ]))),
      const SizedBox(height:20),Text('أحدث العمليات',style:Theme.of(ctx).textTheme.titleLarge),
      DataGrid(headers:const ['الرقم','التاريخ','نوع العملية','المستودع','المنفذ'],rows:[for(final r in d.history.take(10))[value(r['id']),value(r['day']),Operations.kinds[r['kind']]??value(r['kind']),value(r['warehouse']),value(r['actor'])]]),
    ]);
  });
}

class HistoryPage extends StatefulWidget{
  const HistoryPage({super.key,required this.ops,required this.actor});
  final Operations ops;final Account actor;
  @override State<HistoryPage> createState()=>_HistoryPageState();
}
class _HistoryPageState extends State<HistoryPage>{
  final start=TextEditingController(text:'${Operations.today().substring(0,7)}-01'),end=TextEditingController(text:Operations.today()),search=TextEditingController();
  String kind='',mode='lines',selectedUnit='';final picked=<String>{};int version=0;
  String appliedFrom='${Operations.today().substring(0,7)}-01',appliedTo=Operations.today(),appliedSearch='';
  void filter()=>setState((){appliedFrom=start.text.trim();appliedTo=end.text.trim();appliedSearch=search.text.trim();version++;});
  @override void dispose(){start.dispose();end.dispose();search.dispose();super.dispose();}
  @override Widget build(BuildContext context){
    final o=widget.ops,a=widget.actor;
    return Column(children:[
      Padding(padding:const EdgeInsets.all(16),child:Wrap(spacing:8,runSpacing:8,crossAxisAlignment:WrapCrossAlignment.center,children:[
        SizedBox(width:180,child:CalendarField(controller:start,label:'من تاريخ')),
        SizedBox(width:180,child:CalendarField(controller:end,label:'إلى تاريخ')),
        SizedBox(width:200,child:TextField(controller:search,decoration:const InputDecoration(labelText:'الصنف أو الوحدة أو المستودع'))),
        if(mode=='units')FutureBuilder<List<RowData>>(future:o.units(a),builder:(context,snapshot){
          final units=options(snapshot.data??[]);
          return DropdownButton<String>(value:selectedUnit.isEmpty||selectedUnit=='internal'||units.containsKey(selectedUnit)?selectedUnit:'',
            items:[const DropdownMenuItem(value:'',child:Text('كل الوحدات')),const DropdownMenuItem(value:'internal',child:Text('الاستهلاك الداخلي')),
              for(final e in units.entries)DropdownMenuItem(value:e.key,child:Text(e.value))],
            onChanged:(v)=>setState(()=>selectedUnit=v??''));
        }),
        if(mode=='lines')DropdownButton<String>(value:kind,items:[const DropdownMenuItem(value:'',child:Text('جميع الحركات')),for(final e in Operations.kinds.entries)DropdownMenuItem(value:e.key,child:Text(e.value))],onChanged:(v)=>setState(()=>kind=v!)),
        PopupMenuButton<String>(tooltip:'فترة جاهزة',icon:const Icon(Icons.date_range),onSelected:(v){
          final now=DateTime.now();final date=switch(v){'day'=>now,'week'=>now.subtract(Duration(days:(now.weekday+1)%7)),'year'=>DateTime(now.year),_=>DateTime(now.year,now.month)};
          start.text=date.toIso8601String().substring(0,10);end.text=Operations.today();filter();
        },itemBuilder:(_)=>[for(final e in const {'day':'يومي','week':'أسبوعي','month':'شهري','year':'سنوي'}.entries)PopupMenuItem(value:e.key,child:Text(e.value))]),
        FilledButton(onPressed:filter,child:const Text('عرض')),
        if(mode!='stock')OutlinedButton(child:const Text('إضافة يوم محدد'),onPressed:()async{
          final d=await showDatePicker(context:context,firstDate:DateTime(2020),lastDate:DateTime.now(),initialDate:DateTime.now());
          if(d!=null&&mounted)setState((){picked.add(d.toIso8601String().substring(0,10));version++;});
        }),
        if(mode!='stock')for(final d in picked)InputChip(label:Text(d),onDeleted:()=>setState((){picked.remove(d);version++;})),
      ])),
      if(!a.unitUser)Wrap(spacing:8,children:[
        for(final e in const {'lines':'تفاصيل الحركات','stock':'تقرير المخزون','units':'تقرير صرف الوحدات'}.entries)ChoiceChip(label:Text(e.value),selected:mode==e.key,onSelected:(_)=>setState(()=>mode=e.key)),
      ]),
      Expanded(child:Loaded(key:ValueKey('$version:$mode:$kind:$selectedUnit'),load:()async{
        if(mode=='stock')return o.periodStock(a,from:appliedFrom,to:appliedTo,search:appliedSearch);
        if(mode=='units')return o.unitIssueReport(a,from:appliedFrom,to:appliedTo,search:appliedSearch,unit:selectedUnit,days:picked);
        final found=await o.reportLines(a,from:picked.isEmpty?appliedFrom:'',to:picked.isEmpty?appliedTo:'',kind:kind,search:appliedSearch);
        return found.where((r)=>picked.isEmpty||picked.contains(r['day'])).toList();
      },builder:(ctx,records,refresh){
        List<String> headers;List<List<String>> rows;var totals=<List<String>>[];
        if(mode=='stock'){
          headers=['المستودع','الصنف','الوحدة','افتتاحي','الوارد','الصرف','الاستهلاك الداخلي','الإنتاج (صافي)','التسويات','الرصيد الختامي'];
          rows=[for(final r in records)[value(r['warehouse']),value(r['item']),value(r['measure']),qty(r['opening']),qty(r['receipts']),qty(r['issued']),qty(r['internal']),qty(r['production']),qty(r['adjustments']),qty(r['closing'])]];
        }else if(mode=='units'){
          headers=['التاريخ','الوحدة','القوة','الأيام','الصنف','الكمية','وحدة القياس'];
          rows=[for(final r in records)[value(r['day']),value(r['unit_name']),value(r['people']),value(r['days']),value(r['item_name']),Quantity.show(-(r['quantity'] as int)),value(r['measure'])]];
          totals=[for(final r in Operations.unitIssueTotals(records))['الإجمالي','','','',value(r['item_name']),qty(r['quantity']),value(r['measure'])]];
        }else{
          headers=['رقم العملية','التاريخ','نوع العملية','المستودع','الوحدة','التعيين','الأفراد','الأيام','الصنف','الكمية','وحدة القياس','المورد','المستند','الفاقد','المنفذ'];
          rows=[for(final r in records)[value(r['operation']),value(r['day']),Operations.kinds[r['kind']]??value(r['kind']),value(r['warehouse']),value(r['unit_name']),value(r['assignment_name']),value(r['people']),value(r['days']),value(r['item_name']),qty(r['quantity']),value(r['measure']),value(r['supplier']),value(r['document']),qty(r['loss']),value(r['actor'])]];
        }
        Future<void> issueDocument(RowData row)async{
          try{
            final id=row['operation'] as int;
            final lines=await o.details(a,id);
            if(!ctx.mounted)return;
            final report=ReportDocument.issue(row,lines);
            final action=await editDialog(ctx,'إذن الصرف رقم $id',[const FieldSpec('action','الإجراء',choices:{'pdf':'حفظ PDF','print':'طباعة'})],action:'تنفيذ');
            if(action!=null&&ctx.mounted)await FileServices.output(report,print:action['action']=='print');
          }catch(e){if(ctx.mounted)ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(content:Text(messageOf(e))));}
        }
        final title=mode=='stock'?'تقرير المخزون والاستهلاك':mode=='units'?'تقرير صرف الوحدات':'تقرير العمليات';
        final report=ReportDocument(title,headers,[...rows,...totals],subtitle:picked.isEmpty||mode=='stock'?'من $appliedFrom إلى $appliedTo':'أيام: ${picked.join('، ')}');
        Future<void> export(String type)async{
          try{
            if(type=='excel'){await FileServices.saveExcel(headers,[...rows,...totals],'report.xlsx');}
            else{await FileServices.output(report,print:type=='print');}
          }catch(e){if(ctx.mounted)ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(content:Text(messageOf(e))));}
        }
        return PageBody(title:title,actions:[
          OutlinedButton.icon(onPressed:()=>export('excel'),icon:const Icon(Icons.table_chart),label:const Text('Excel')),
          OutlinedButton.icon(onPressed:()=>export('pdf'),icon:const Icon(Icons.picture_as_pdf),label:const Text('PDF')),
          OutlinedButton.icon(onPressed:()=>export('print'),icon:const Icon(Icons.print),label:const Text('طباعة')),
        ],children:[
          if(mode!='stock')const Text('اضغط على بند الصرف أو الاستهلاك الداخلي لاستخراج الإذن.'),
          DataGrid(headers:headers,rows:rows,onTap:mode=='stock'?null:(i)=>records[i]['kind']=='issue'||records[i]['kind']=='internal'?issueDocument(records[i]):null),
          if(mode=='units')...[const Text('الإجمالي'),DataGrid(search:false,headers:const ['الصنف','إجمالي الكمية','وحدة القياس'],rows:[for(final r in totals)[r[4],r[5],r[6]]])],
        ]);
      })),
    ]);
  }
}

class AuditPage extends StatelessWidget{
  const AuditPage({super.key,required this.ops,required this.actor});
  final Operations ops;final Account actor;
  @override Widget build(BuildContext context)=>Loaded(load:()=>ops.auditRows(actor),builder:(ctx,rows,refresh)=>PageBody(
    title:'سجل العمليات',actions:[IconButton(onPressed:refresh,icon:const Icon(Icons.refresh))],children:[
      DataGrid(headers:const ['الرقم','الوقت UTC','المستخدم','العملية','التفاصيل'],rows:[for(final r in rows)[value(r['id']),value(r['created_at']),value(r['username']),value(r['action']),value(r['detail'])]]),
    ]));
}

class PasswordPage extends StatelessWidget{
  const PasswordPage({super.key,required this.ops,required this.actor,required this.onLogout});
  final Operations ops;final Account actor;final VoidCallback onLogout;
  @override Widget build(BuildContext context)=>PageBody(title:'الإعدادات',children:[
    ListTile(title:const Text('اسم المستخدم'),subtitle:Text(actor.username)),
    ListTile(title:const Text('الصلاحية'),subtitle:Text(roleLabel(actor.role))),
    Align(alignment:AlignmentDirectional.centerStart,child:FilledButton(onPressed:()async{
      final f=await editDialog(context,'تغيير كلمة المرور',[const FieldSpec('old','كلمة المرور الحالية',secret:true),const FieldSpec('password','كلمة المرور الجديدة',secret:true),const FieldSpec('confirm','تأكيد كلمة المرور',secret:true)]);
      if(f==null||!context.mounted)return;
      await apply(context,()async{
        if(f['password']!=f['confirm'])throw const FormatException('كلمتا المرور غير متطابقتين');
        await ops.changePassword(actor,f['old']!,f['password']!);
      },onLogout);
    },child:const Text('تغيير كلمة المرور'))),
  ]);
}

class ImportPage extends StatefulWidget{
  const ImportPage({super.key,required this.ops,required this.actor});
  final Operations ops;final Account actor;
  @override State<ImportPage> createState()=>_ImportPageState();
}
class _ImportPageState extends State<ImportPage>{
  late String kind=widget.actor.admin?'catalog':'receipt';List<List<String>> rows=[];String? filename;bool busy=false;
  List<String> get headers=>kind=='receipt'?FileServices.receiptHeaders:FileServices.catalogHeaders;
  Future<void> open()async{
    final file=await FileServices.pick('xlsx');if(file==null||!mounted)return;
    setState((){busy=true;rows=[];filename=null;});
    try{
      final result=await FileServices.readExcel(file,headers);
      if(mounted)setState((){rows=result;filename=file.split(RegExp(r'[/\\]')).last;});
    }catch(e){if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(messageOf(e))));}
    finally{if(mounted)setState(()=>busy=false);}
  }
  Future<void> save()async{
    if(!await confirm(context,'استيراد ${rows.length} صف؟ يتم رفض الملف بالكامل إذا كان أي صف غير صحيح. لا تعد استيراد نفس ملف الوارد.'))return;
    if(!mounted)return;
    final o=widget.ops,a=widget.actor;
    await apply(context,()async{
      if(kind=='catalog'){
        final parsed=<CatalogImport>[];
        for(var i=0;i<rows.length;i++){
          final r=rows[i];
          try{
            if(r[0].isEmpty||r[1].isEmpty)throw const FormatException('اسم التعيين والصنف مطلوبان');
            Quantity.parse(r[2],r[3]);
            parsed.add((assignment:r[0],item:r[1],amount:r[2],measure:r[3]));
          }catch(e){throw FormatException('صف البيانات ${i+1}: $e');}
        }
        await o.importCatalog(a,parsed);
      }else{
        final ws=await o.warehouses(a),types=await o.assignments(a),items=await o.items(a);
        int find(List<RowData> entries,String name){
          final match=entries.where((r)=>r['name']==name).firstOrNull;
          if(match==null)throw FormatException('اسم غير موجود أو غير مسموح: $name');
          return match['id'] as int;
        }
        final parsed=<ReceiptImport>[];
        for(var i=0;i<rows.length;i++){
          final r=rows[i];
          try{
            Quantity.parse(r[3],r[4]);
            Operations.date(r[5]);if(r[8].isNotEmpty)Operations.date(r[8]);
            if(r[6].isEmpty||r[7].isEmpty)throw const FormatException('المستند والمورد مطلوبان');
            parsed.add((warehouse:find(ws,r[0]),assignment:find(types,r[1]),day:r[5],document:r[6],supplier:r[7],notes:r[9],
              line:StockLine(find(items,r[2]),r[3],r[4],expiry:r[8].isEmpty?null:r[8])));
          }catch(e){throw FormatException('صف البيانات ${i+1}: $e');}
        }
        await o.importReceipts(a,parsed);
      }
      if(mounted)setState((){rows=[];filename=null;});
    });
  }
  @override Widget build(BuildContext context)=>PageBody(title:'استيراد Excel',actions:[
    OutlinedButton.icon(onPressed:busy?null:()async{
      try{await FileServices.saveExcel(headers,[],'${kind}_template.xlsx');}
      catch(e){if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(messageOf(e))));}
    },icon:const Icon(Icons.download),label:const Text('تحميل القالب')),
    FilledButton.icon(onPressed:busy?null:open,icon:const Icon(Icons.upload_file),label:const Text('اختيار ملف')),
  ],children:[
    Wrap(spacing:8,children:[
      if(widget.actor.manager)ChoiceChip(label:const Text('الوارد'),selected:kind=='receipt',onSelected:busy?null:(_)=>setState((){kind='receipt';rows=[];filename=null;})),
      if(widget.actor.admin)ChoiceChip(label:const Text('الأصناف والأنصبة'),selected:kind=='catalog',onSelected:busy?null:(_)=>setState((){kind='catalog';rows=[];filename=null;})),
    ]),
    const SizedBox(height:12),
    Text(kind=='receipt'?'استخدم أسماء المستودعات والتعيينات والأصناف المسجلة. اكتب التاريخ كنص YYYY-MM-DD. الصلاحية والملاحظات اختياريتان.':'يتم إنشاء الأصناف والتعيينات غير الموجودة، وتحديث الأنصبة المطابقة مع تسجيل التغييرات.'),
    const Text('وحدات القياس: جرام، كيلوجرام، ملليلتر، لتر، قطعة، عبوة.'),
    if(busy)const LinearProgressIndicator(),
    if(filename!=null)...[
      const SizedBox(height:12),Text('$filename · ${rows.length} صف للمعاينة'),
      DataGrid(headers:headers,rows:rows),
      const SizedBox(height:12),FilledButton(onPressed:rows.isEmpty||busy?null:save,child:const Text('اعتماد الاستيراد')),
    ],
  ]);
}

class UnitsPage extends StatelessWidget{
  const UnitsPage({super.key,required this.ops,required this.actor});
  final Operations ops;final Account actor;
  @override Widget build(BuildContext context)=>Loaded(load:()=>ops.units(actor),builder:(ctx,rows,refresh){
    Future<void> edit([RowData? r])async{
      final f=await editDialog(ctx,r==null?'إضافة وحدة':'تعديل الوحدة',[
        FieldSpec('name','اسم الوحدة',initial:r?['name']?.toString()??''),
        FieldSpec('period','فترة معدل الصرف',initial:r?['issue_period']?.toString()??'unscheduled',choices:Operations.issuePeriods),
        FieldSpec('count','عدد مرات الصرف في الفترة',initial:r?['issue_count']?.toString()??'1'),
        FieldSpec('notes','تفاصيل المعدل (مثال: السبت والثلاثاء)',initial:r?['issue_notes']?.toString()??'',required:false),
      ]);
      if(f!=null&&ctx.mounted)await apply(ctx,()=>ops.saveUnit(actor,f['name']!,id:r?['id'] as int?,period:f['period'],count:number(f['count']),notes:f['notes']),refresh);
    }
    return PageBody(title:'الوحدات',actions:[FilledButton.icon(onPressed:()=>edit(),icon:const Icon(Icons.add),label:const Text('إضافة وحدة'))],
      children:[DataGrid(headers:const ['اسم الوحدة','معدل الصرف','التفاصيل'],rows:[for(final r in rows)[value(r['name']),Operations.issueRateLabel(r),value(r['issue_notes'])]],onTap:(i)=>edit(rows[i]))]);
  });
}

class BackupPage extends StatelessWidget{
  const BackupPage({super.key,required this.store,required this.actor,required this.onLogout});
  final WarehouseStore store;final Account actor;final VoidCallback onLogout;
  @override Widget build(BuildContext context)=>PageBody(title:'النسخ الاحتياطي والاستعادة',children:[
    const Text('النسخة الاحتياطية تحتوي الحسابات وكافة السجلات. احفظها في مكان آمن، ولا تشارك الملف مع غير المدير.'),
    const SizedBox(height:20),
    Align(alignment:AlignmentDirectional.centerStart,child:FilledButton.icon(icon:const Icon(Icons.save),label:const Text('حفظ نسخة SQLite'),onPressed:()async{
      final path=await FileServices.savePath('warehouse_backup.sqlite3','sqlite3');
      if(path!=null&&context.mounted)await apply(context,()=>FileServices.backup(store.operations,actor,path));
    })),
    const SizedBox(height:12),
    Align(alignment:AlignmentDirectional.centerStart,child:OutlinedButton.icon(icon:const Icon(Icons.restore),label:const Text('استعادة نسخة'),onPressed:()async{
      final path=await FileServices.pick('sqlite3');
      if(path==null||!context.mounted)return;
      if(!await confirm(context,'ستُستبدل جميع البيانات الحالية بالنسخة المختارة ويجب تسجيل الدخول من جديد. احفظ نسخة من البيانات الحالية أولاً.')||!context.mounted)return;
      await apply(context,()=>FileServices.restore(store.operations,actor,path),onLogout);
    })),
  ]);
}

