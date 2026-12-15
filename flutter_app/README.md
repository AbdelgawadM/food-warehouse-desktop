# إدارة المستودعات الغذائية بـFlutter

تطبيق Flutter Desktop بواجهة عربية من اليمين لليسار. النسخة الحالية تعرض المستودعات وتضيفها وتحفظها محليًا في SQLite.

## التشغيل على Windows

يلزم Flutter SDK وVisual Studio مع مكوّن Desktop development with C++.

```powershell
cd flutter_app
flutter pub get
flutter run -d windows
```

## التحقق

```
flutter analyze
flutter test
```

يستخدم التطبيق ملف `warehouse.sqlite3` في مجلد دعم تطبيق Flutter. جدول المستودعات متوافق في بنيته مع النسخة السابقة. التطبيق يبدأ بقاعدة منفصلة إلى أن يكتمل نقل الحسابات والعمليات والتحقق من توافقها.
