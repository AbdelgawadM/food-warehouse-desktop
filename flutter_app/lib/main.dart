import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'catalog_screen.dart';
import 'warehouse_store.dart';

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
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'إدارة المستودعات الغذائية',
      locale: const Locale('ar'),
      supportedLocales: const [Locale('ar')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: ThemeData(
        colorSchemeSeed: const Color(0xFF26705B),
        useMaterial3: true,
      ),
      home: WarehouseScreen(openStore: openStore),
    );
  }
}

class WarehouseScreen extends StatefulWidget {
  const WarehouseScreen({super.key, required this.openStore});

  final Future<WarehouseStore> Function() openStore;

  @override
  State<WarehouseScreen> createState() => _WarehouseScreenState();
}

class _WarehouseScreenState extends State<WarehouseScreen> {
  final _name = TextEditingController();
  WarehouseStore? _store;
  List<Warehouse> _warehouses = [];
  bool _busy = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final store = _store ?? await widget.openStore();
      if (!mounted) {
        await store.close();
        return;
      }
      _store = store;
      final warehouses = await store.list();
      if (mounted) setState(() => _warehouses = warehouses);
    } catch (_) {
      if (mounted) setState(() => _error = 'تعذّر قراءة قاعدة البيانات.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _add() async {
    final store = _store;
    if (store == null || _busy) return;
    if (_name.text.trim().isEmpty) {
      setState(() => _error = 'أدخل اسم المستودع.');
      return;
    }

    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final added = await store.add(_name.text);
      final warehouses = await store.list();
      if (!mounted) return;
      setState(() {
        _warehouses = warehouses;
        if (added) {
          _name.clear();
        } else {
          _error = 'اسم المستودع موجود بالفعل.';
        }
      });
    } catch (_) {
      if (mounted) setState(() => _error = 'تعذّر حفظ المستودع.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _store?.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('إدارة المستودعات الغذائية'),
        actions: [
          if (_store case final store?)
            TextButton(
              onPressed: _busy ? null : () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => CatalogScreen(store: store.catalog)),
              ),
              child: const Text('الأصناف والتعيين'),
            ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 820),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'المستودعات',
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
                const SizedBox(height: 16),
                if (_store != null)
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _name,
                          enabled: !_busy,
                          decoration: const InputDecoration(
                            labelText: 'اسم المستودع',
                            border: OutlineInputBorder(),
                          ),
                          onSubmitted: (_) => _add(),
                        ),
                      ),
                      const SizedBox(width: 12),
                      FilledButton(
                        onPressed: _busy ? null : _add,
                        child: const Text('إضافة مستودع'),
                      ),
                    ],
                  ),
                if (_error case final error?)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Text(
                      error,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                if (_busy) const LinearProgressIndicator(),
                if (!_busy && _store == null)
                  OutlinedButton(
                    onPressed: _load,
                    child: const Text('إعادة المحاولة'),
                  ),
                if (!_busy && _store != null && _warehouses.isEmpty)
                  const Padding(
                    padding: EdgeInsets.only(top: 24),
                    child: Text('لا توجد مستودعات مسجلة.'),
                  ),
                Expanded(
                  child: ListView.builder(
                    itemCount: _warehouses.length,
                    itemBuilder: (context, index) {
                      final warehouse = _warehouses[index];
                      return ListTile(
                        key: ValueKey(warehouse.id),
                        leading: const Icon(Icons.warehouse_outlined),
                        title: Text(warehouse.name),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
