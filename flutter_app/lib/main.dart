// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'catalog_screen.dart';
import 'operations.dart';
import 'warehouse_store.dart';
import 'workspace_screens.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  runApp(WarehouseApp(openStore: openStore));
}
Future<WarehouseStore> openStore() async {
  final directory = await getApplicationSupportDirectory();
  await directory.create(recursive: true);
  return WarehouseStore.open(path.join(directory.path, 'warehouse.sqlite3'));
}

class WarehouseApp extends StatelessWidget {
  const WarehouseApp({super.key, required this.openStore});
  final Future<WarehouseStore> Function() openStore;
  @override
  Widget build(BuildContext context) => MaterialApp(
    title:'إدارة المستودعات الغذائية',
    locale:const Locale('ar'),
    supportedLocales:const [Locale('ar')],
    // ignore: deprecated_member_use
    localizationsDelegates:GlobalMaterialLocalizations.delegates,
    theme:ThemeData(
      colorSchemeSeed:const Color(0xff176a59),useMaterial3:true,
      scaffoldBackgroundColor:const Color(0xfff8faf9),
      inputDecorationTheme:const InputDecorationTheme(border:OutlineInputBorder()),
    ),
    home:WorkspaceRoot(openStore:openStore),
  );
}

class WorkspaceRoot extends StatefulWidget {
  const WorkspaceRoot({super.key, required this.openStore});
  final Future<WarehouseStore> Function() openStore;
  @override
  State<WorkspaceRoot> createState()=>_WorkspaceRootState();
}
class _WorkspaceRootState extends State<WorkspaceRoot>{
  WarehouseStore? store;
  Account? account;
  bool setup=false,busy=true;
  String? error;
  @override
  void initState(){super.initState();load();}
  Future<void> load()async{
    setState(()=>busy=true);
    try{
      final s=await widget.openStore();
      if(!mounted){await s.close();return;}
      store=s;
      final first=await s.operations.needsSetup();
      if(mounted)setState((){setup=first;error=null;});
    }catch(e){if(mounted)setState(()=>error='تعذّر فتح قاعدة البيانات: $e');}
    finally{if(mounted)setState(()=>busy=false);}
  }
  @override
  void dispose(){store?.close();super.dispose();}
  @override
  Widget build(BuildContext context){
    if(busy)return const Scaffold(body:Center(child:CircularProgressIndicator()));
    if(error!=null)return Scaffold(body:Center(child:Column(mainAxisSize:MainAxisSize.min,children:[
      Text(error!),FilledButton(onPressed:load,child:const Text('إعادة المحاولة')),
    ])));
    final s=store!;
    if(account==null)return SignInScreen(store:s,setup:setup,onLogin:(a)=>setState((){account=a;setup=false;}));
    return WorkspaceShell(store:s,actor:account!,onLogout:()=>setState(()=>account=null));
  }
}

class SignInScreen extends StatefulWidget{
  const SignInScreen({super.key,required this.store,required this.setup,required this.onLogin});
  final WarehouseStore store;final bool setup;final ValueChanged<Account> onLogin;
  @override State<SignInScreen> createState()=>_SignInScreenState();
}
class _SignInScreenState extends State<SignInScreen>{
  final user=TextEditingController(),password=TextEditingController(),confirm=TextEditingController();
  bool busy=false,hide=true,noKeeper=false;String? error;
  @override void initState(){super.initState();check();}
  Future<void> check()async{final n=await widget.store.operations.needsKeeper();if(mounted)setState(()=>noKeeper=n);}
  Future<void> register()async{
    final needsWarehouse=await widget.store.operations.keeperNeedsWarehouse();
    if(!mounted)return;
    final f=await editDialog(context,'إنشاء حساب مسؤول المستودع',[
      const FieldSpec('user','اسم المستخدم'),const FieldSpec('pass','كلمة المرور',secret:true),
      const FieldSpec('leader','اسم قائد الوحدة'),if(needsWarehouse)const FieldSpec('warehouse','اسم المستودع')]);
    if(f==null||!mounted)return;
    await apply(context,()=>widget.store.operations.registerKeeper(f['user']!,f['pass']!,f['leader']!,warehouseName:f['warehouse']??''),check);
  }
  Future<void> submit()async{
    if(busy)return;
    setState((){busy=true;error=null;});
    try{
      final op=widget.store.operations;
      if(widget.setup){
        if(password.text!=confirm.text)throw const FormatException('كلمتا المرور غير متطابقتين');
        await op.setup(user.text,password.text);
      }
      final a=await op.authenticate(user.text,password.text);
      if(mounted)widget.onLogin(a);
    }catch(e){if(mounted)setState(()=>error=messageOf(e));}
    finally{if(mounted)setState(()=>busy=false);}
  }
  @override void dispose(){user.dispose();password.dispose();confirm.dispose();super.dispose();}
  @override Widget build(BuildContext context)=>Scaffold(body:Center(child:SingleChildScrollView(
    padding:const EdgeInsets.all(24),child:ConstrainedBox(constraints:const BoxConstraints(maxWidth:480),
      child:Card(child:Padding(padding:const EdgeInsets.all(32),child:Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
        Icon(Icons.warehouse_outlined,size:58,color:Theme.of(context).colorScheme.primary),
        const SizedBox(height:20),
        Text(widget.setup?'إعداد مدير النظام':'تسجيل الدخول',style:Theme.of(context).textTheme.headlineSmall,textAlign:TextAlign.center),
        const SizedBox(height:8),
        Text(widget.setup?'يُنفَّذ هذا الإعداد بواسطة مسؤول الجهاز قبل تسليم البرنامج.':'إدارة المستودعات الغذائية',textAlign:TextAlign.center),
        const SizedBox(height:24),
        TextField(controller:user,enabled:!busy,decoration:const InputDecoration(labelText:'اسم المستخدم'),textInputAction:TextInputAction.next),
        const SizedBox(height:14),
        TextField(controller:password,enabled:!busy,obscureText:hide,decoration:InputDecoration(labelText:'كلمة المرور',suffixIcon:IconButton(onPressed:()=>setState(()=>hide=!hide),icon:Icon(hide?Icons.visibility:Icons.visibility_off))),onSubmitted:(_)=>submit()),
        if(widget.setup)...[const SizedBox(height:14),TextField(controller:confirm,obscureText:hide,enabled:!busy,decoration:const InputDecoration(labelText:'تأكيد كلمة المرور'),onSubmitted:(_)=>submit())],
        if(error!=null)...[const SizedBox(height:12),Text(error!,style:TextStyle(color:Theme.of(context).colorScheme.error))],
        const SizedBox(height:20),
        Wrap(alignment:WrapAlignment.center,spacing:12,runSpacing:8,children:[
          FilledButton(onPressed:busy?null:submit,child:Padding(padding:const EdgeInsets.all(12),child:Text(busy?'جارٍ التحقق...':widget.setup?'إعداد المدير':'دخول'))),
          if(noKeeper&&!widget.setup)OutlinedButton(onPressed:busy?null:register,child:const Text('إنشاء حساب مسؤول المستودع')),
        ]),
      ]))),
    ),
  )));
}

class WorkspaceShell extends StatefulWidget{
  const WorkspaceShell({super.key,required this.store,required this.actor,required this.onLogout});
  final WarehouseStore store;final Account actor;final VoidCallback onLogout;
  @override State<WorkspaceShell> createState()=>_WorkspaceShellState();
}
class _WorkspaceShellState extends State<WorkspaceShell>{
  int page=0;
  @override Widget build(BuildContext context){
    final a=widget.actor,s=widget.store,o=s.operations;
    final destinations=<({String title,IconData icon,Widget screen})>[
      if(!a.unitUser)(title:'لوحة التحكم',icon:Icons.dashboard_outlined,screen:DashboardPage(ops:o,actor:a)),
      if(a.admin)(title:'المستودعات',icon:Icons.warehouse_outlined,screen:WarehousePage(store:s,actor:a)),
      if(a.admin)(title:'الأصناف والتعيين',icon:Icons.category_outlined,screen:CatalogScreen(store:s.catalog,operations:o,actor:a)),
      if(a.role=='manager')(title:'الوحدات',icon:Icons.groups_outlined,screen:UnitsPage(ops:o,actor:a)),
      if(a.admin)(title:'الحسابات',icon:Icons.manage_accounts_outlined,screen:AccountsPage(store:s,actor:a)),
      if(!a.unitUser)(title:'المخزون والتنبيهات',icon:Icons.inventory_2_outlined,screen:BalancesPage(ops:o,actor:a)),
      if(a.manager)(title:'التخزين',icon:Icons.move_to_inbox_outlined,screen:MovementPage(ops:o,actor:a,kind:'receipt')),
      if(a.manager)(title:'الصرف',icon:Icons.outbox_outlined,screen:IssuePage(ops:o,actor:a)),
      if(a.admin)(title:'الإنتاج والتجهيز',icon:Icons.factory_outlined,screen:MovementPage(ops:o,actor:a,kind:'production')),
      if(a.role=='manager')(title:'الاستهلاك الداخلي',icon:Icons.restaurant_outlined,screen:IssuePage(key:const ValueKey('internal'),ops:o,actor:a,internal:true)),
      if(a.admin)(title:'الأرصدة والتسويات',icon:Icons.balance_outlined,screen:AdjustmentsPage(ops:o,actor:a)),
      (title:'التقارير',icon:Icons.assessment_outlined,screen:HistoryPage(ops:o,actor:a)),
      if(!a.unitUser)(title:'استيراد Excel',icon:Icons.upload_file_outlined,screen:ImportPage(ops:o,actor:a)),
      if(a.admin)(title:'سجل العمليات',icon:Icons.history_outlined,screen:AuditPage(ops:o,actor:a)),
      if(a.admin)(title:'النسخ الاحتياطي',icon:Icons.backup_outlined,screen:BackupPage(store:s,actor:a,onLogout:widget.onLogout)),
      (title:'الإعدادات',icon:Icons.settings_outlined,screen:PasswordPage(ops:o,actor:a,onLogout:widget.onLogout)),
    ];
    return Scaffold(appBar:AppBar(title:const Text('إدارة المستودعات الغذائية'),actions:[
      Padding(padding:const EdgeInsets.symmetric(horizontal:16),child:Center(child:Text('${a.username} · ${roleLabel(a.role)}'))),
      IconButton(tooltip:'تسجيل الخروج',onPressed:widget.onLogout,icon:const Icon(Icons.logout)),
    ]),body:LayoutBuilder(builder:(context,constraints){
      final narrow=constraints.maxWidth<850;
      return Row(children:[
        Container(width:narrow?70:225,color:Theme.of(context).colorScheme.surface,
          child:ListView(padding:const EdgeInsets.all(8),children:[
            for(var i=0;i<destinations.length;i++)Padding(padding:const EdgeInsets.only(bottom:3),child:Tooltip(message:destinations[i].title,
              child:ListTile(contentPadding:narrow?EdgeInsets.zero:null,selected:i==page,selectedTileColor:Theme.of(context).colorScheme.secondaryContainer,
                shape:RoundedRectangleBorder(borderRadius:BorderRadius.circular(10)),
                leading:narrow?null:Icon(destinations[i].icon),
                title:narrow?Center(child:Icon(destinations[i].icon)):Text(destinations[i].title),
                onTap:()=>setState(()=>page=i)),
            )),
          ])),
        const VerticalDivider(width:1),
        Expanded(child:KeyedSubtree(key:ValueKey(page),child:destinations[page].screen)),
      ]);
    }));
  }
}

