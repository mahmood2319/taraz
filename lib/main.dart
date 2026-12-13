import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:shamsi_date/shamsi_date.dart';
import 'data/app_database.dart';

String _toLatinDigits(String value) {
  const persian = '۰۱۲۳۴۵۶۷۸۹';
  const arabic = '٠١٢٣٤٥٦٧٨٩';
  return value.split('').map((char) {
    final p = persian.indexOf(char);
    if (p >= 0) return '$p';
    final a = arabic.indexOf(char);
    if (a >= 0) return '$a';
    return char;
  }).join();
}

String _digitsOnly(String value) =>
    _toLatinDigits(value).replaceAll(RegExp(r'[^0-9]'), '');

String _persianDigits(String value) {
  const digits = '۰۱۲۳۴۵۶۷۸۹';
  return value.replaceAllMapped(RegExp(r'[0-9]'),
      (match) => digits[int.parse(match.group(0)!)]);
}

String _formatGroupedAmount(String value) {
  final digits = _digitsOnly(value);
  if (digits.isEmpty) return '';
  final grouped = digits.replaceAllMapped(
      RegExp(r'\\B(?=(\\d{3})+(?!\\d))'), (match) => '٬');
  return _persianDigits(grouped);
}

class _AmountInputFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(
      TextEditingValue oldValue, TextEditingValue newValue) {
    final beforeCursor = newValue.text
        .substring(0, newValue.selection.extentOffset.clamp(0, newValue.text.length));
    final cursorDigits = _digitsOnly(beforeCursor).length;
    final formatted = _formatGroupedAmount(newValue.text);
    var cursor = 0;
    var seen = 0;
    while (cursor < formatted.length && seen < cursorDigits) {
      if (_digitsOnly(formatted[cursor]).isNotEmpty) seen++;
      cursor++;
    }
    return TextEditingValue(
      text: formatted,
      selection: TextSelection.collapsed(offset: cursor),
    );
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await AppDatabase.instance.database;
  runApp(const TarazApp());
}

class TarazApp extends StatelessWidget {
  const TarazApp({super.key});
  @override
  Widget build(BuildContext context) {
    const copper = Color(0xFFB56A45);
    return MaterialApp(
      title: 'تراز', debugShowCheckedModeBanner: false,
      locale: const Locale('fa'), supportedLocales: const [Locale('fa'), Locale('en')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate, GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      theme: ThemeData(
        useMaterial3: true,
        fontFamily: 'Vazirmatn',
        colorScheme: ColorScheme.fromSeed(seedColor: copper, brightness: Brightness.light,
          surface: const Color(0xFFFFFBF6)),
        scaffoldBackgroundColor: const Color(0xFFF7F3EE),
        appBarTheme: const AppBarTheme(backgroundColor: Color(0xFFF7F3EE),
          foregroundColor: Color(0xFF263238), centerTitle: false),
        cardTheme: CardThemeData(color: Colors.white, elevation: 1,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18))),
        inputDecorationTheme: InputDecorationTheme(
          filled: true, fillColor: Colors.white,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
          enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14),
            borderSide: const BorderSide(color: Color(0xFFE7DED5))),
        ),
      ),
      home: const Directionality(textDirection: TextDirection.rtl, child: DashboardPage()),
    );
  }
}

class DashboardPage extends StatefulWidget {
  const DashboardPage({super.key});
  @override
  State<DashboardPage> createState() => _DashboardPageState();
}
class _DashboardPageState extends State<DashboardPage> {
  late Future<_DashboardData> _dashboardFuture;
  @override
  void initState() { super.initState(); _dashboardFuture = _loadDashboard(); }
  Future<_DashboardData> _loadDashboard() async {
    final db = AppDatabase.instance;
    final values = await Future.wait<int>([
      db.cashBalanceRial(), db.expenseCategoryCount(),
      db.settingAsInt('period_close_threshold_rial'),
    ]);
    return _DashboardData(balanceRial: values[0], categoryCount: values[1], thresholdRial: values[2]);
  }
  Future<void> _openExpenseForm() async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => const ExpenseFormPage()));
    if (saved == true && mounted) {
      setState(() => _dashboardFuture = _loadDashboard());
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('سند هزینه با موفقیت ثبت شد.')));
    }
  }
  String _formatRial(int value) {
    final digits = value.abs().toString().replaceAllMapped(
      RegExp(r'\B(?=(\d{3})+(?!\d))'), (match) => '٬');
    return _persianDigits('${value < 0 ? '−' : ''}$digits');
  }
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('تراز', style: TextStyle(fontWeight: FontWeight.w800)),
        actions: [IconButton(tooltip: 'تنظیمات', onPressed: () {},
          icon: const Icon(Icons.settings_outlined))]),
      body: SafeArea(child: FutureBuilder<_DashboardData>(
        future: _dashboardFuture,
        builder: (context, snapshot) {
          if (snapshot.hasError) return Center(child: Text('خطا در خواندن اطلاعات: ${snapshot.error}'));
          if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
          final data = snapshot.data!;
          return ListView(padding: const EdgeInsets.all(16), children: [
            Container(padding: const EdgeInsets.all(20), decoration: BoxDecoration(
              gradient: const LinearGradient(begin: Alignment.topRight, end: Alignment.bottomLeft,
                colors: [Color(0xFF34464A), Color(0xFF52645D)]),
              borderRadius: BorderRadius.circular(24)),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('موجودی تنخواه', style: TextStyle(color: Colors.white70, fontSize: 14)),
                const SizedBox(height: 12),
                Text('${_formatRial(data.balanceRial)} ریال',
                  style: const TextStyle(color: Colors.white, fontSize: 27, fontWeight: FontWeight.w800)),
                const SizedBox(height: 8),
                Text('حد بستن دوره: ${_formatRial(data.thresholdRial)} ریال',
                  style: const TextStyle(color: Colors.white70, fontSize: 12)),
              ])),
            const SizedBox(height: 18),
            Row(children: [
              Expanded(child: _ActionTile(icon: Icons.add_circle_outline, title: 'ثبت هزینه',
                subtitle: 'ثبت سند جدید', onTap: _openExpenseForm)),
              const SizedBox(width: 12),
              Expanded(child: _ActionTile(icon: Icons.account_balance_wallet_outlined,
                title: 'شارژ تنخواه', subtitle: 'ثبت دریافت وجه', onTap: () {})),
            ]),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(child: _ActionTile(icon: Icons.receipt_long_outlined, title: 'گزارش‌ها',
                subtitle: 'ریز و تجمیعی', onTap: () {})),
              const SizedBox(width: 12),
              Expanded(child: _ActionTile(icon: Icons.lock_outline, title: 'بستن دوره',
                subtitle: 'تسویه حساب', onTap: () {})),
            ]),
            const SizedBox(height: 22),
            Card(child: ListTile(leading: const CircleAvatar(child: Icon(Icons.category_outlined)),
              title: const Text('مراکز هزینه'), subtitle: Text('${data.categoryCount} مرکز هزینه ثبت شده'),
              trailing: const Icon(Icons.chevron_left))),
            const SizedBox(height: 10),
            const Text('نسخه آغازین تراز', textAlign: TextAlign.center,
              style: TextStyle(color: Colors.black45, fontSize: 12)),
          ]);
        },
      )),
    );
  }
}

class ExpenseFormPage extends StatefulWidget {
  const ExpenseFormPage({super.key});
  @override
  State<ExpenseFormPage> createState() => _ExpenseFormPageState();
}
class _ExpenseFormPageState extends State<ExpenseFormPage> {
  final _formKey = GlobalKey<FormState>();
  final _amountController = TextEditingController();
  final _dateController = TextEditingController();
  final _descriptionController = TextEditingController();
  final _payeeController = TextEditingController();
  final _invoiceController = TextEditingController();
  List<Map<String, Object?>> _categories = [];
  int? _categoryId;
  bool _loading = true, _saving = false;
  String? _loadError;

  @override
  void initState() {
    super.initState();
    final today = Jalali.now();
    _dateController.text = '${today.year}/${today.month.toString().padLeft(2, '0')}/${today.day.toString().padLeft(2, '0')}';
    _loadCategories();
  }
  Future<void> _loadCategories() async {
    try {
      final rows = await AppDatabase.instance.activeExpenseCategories();
      if (!mounted) return;
      setState(() {
        _categories = rows;
        _categoryId = rows.isEmpty ? null : rows.first['id'] as int;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() { _loadError = error.toString(); _loading = false; });
    }
  }
  DateTime? _parseJalaliDate(String value) {
    final match = RegExp(r'^(\d{4})/(\d{1,2})/(\d{1,2})$').firstMatch(value.trim());
    if (match == null) return null;
    try {
      final y = int.parse(match.group(1)!);
      final m = int.parse(match.group(2)!);
      final d = int.parse(match.group(3)!);
      final converted = Jalali(y, m, d).toDateTime();
      final check = Jalali.fromDateTime(converted);
      if (check.year != y || check.month != m || check.day != d) return null;
      return DateTime(converted.year, converted.month, converted.day);
    } catch (_) { return null; }
  }
  Future<void> _save() async {
    if (!_formKey.currentState!.validate() || _categoryId == null) return;
    final rawAmount = _digitsOnly(_amountController.text);
    final amount = int.parse(rawAmount);
    final date = _parseJalaliDate(_dateController.text)!;
    setState(() => _saving = true);
    try {
      await AppDatabase.instance.createExpense(
        categoryId: _categoryId!, amountRial: amount, expenseDate: date,
        description: _descriptionController.text, payee: _payeeController.text,
        invoiceNumber: _invoiceController.text);
      if (mounted) Navigator.of(context).pop(true);
    } catch (error) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('ثبت سند انجام نشد: $error')));
    }
  }
  @override
  void dispose() {
    _amountController.dispose(); _dateController.dispose();
    _descriptionController.dispose(); _payeeController.dispose(); _invoiceController.dispose();
    super.dispose();
  }
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('ثبت سند هزینه')),
      body: _loading ? const Center(child: CircularProgressIndicator())
        : _loadError != null ? Center(child: Text('خطا در دریافت مراکز هزینه: $_loadError'))
        : Form(key: _formKey, child: ListView(padding: const EdgeInsets.all(16), children: [
          const Text('اطلاعات هزینه', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
          const SizedBox(height: 16),
          DropdownButtonFormField<int>(
            value: _categoryId, isExpanded: true,
            decoration: const InputDecoration(labelText: 'مرکز هزینه *'),
            items: _categories.map((item) => DropdownMenuItem<int>(
              value: item['id'] as int,
              child: Text(item['name'] as String, overflow: TextOverflow.ellipsis))).toList(),
            onChanged: _saving ? null : (value) => setState(() => _categoryId = value),
            validator: (value) => value == null ? 'مرکز هزینه را انتخاب کنید' : null),
          const SizedBox(height: 14),
          TextFormField(controller: _amountController, keyboardType: TextInputType.number,
            inputFormatters: [_AmountInputFormatter()],
            decoration: const InputDecoration(labelText: 'مبلغ (ریال) *',
              hintText: 'مثلاً ۲۵۰۰۰۰۰', prefixIcon: Icon(Icons.payments_outlined)),
            validator: (value) {
              final parsed = int.tryParse(_digitsOnly(value ?? ''));
              return parsed == null || parsed <= 0 ? 'مبلغ معتبر و بیشتر از صفر وارد کنید' : null;
            }),
          const SizedBox(height: 14),
          TextFormField(controller: _dateController, keyboardType: TextInputType.datetime,
            decoration: const InputDecoration(labelText: 'تاریخ هزینه (شمسی) *',
              hintText: '۱۴۰۵/۰۹/۲۲', prefixIcon: Icon(Icons.calendar_month_outlined)),
            validator: (value) => _parseJalaliDate(value ?? '') == null
              ? 'تاریخ شمسی معتبر را به شکل ۱۴۰۵/۰۹/۲۲ وارد کنید' : null),
          const SizedBox(height: 14),
          TextFormField(controller: _descriptionController,
            decoration: const InputDecoration(labelText: 'شرح هزینه *',
              prefixIcon: Icon(Icons.description_outlined)),
            maxLines: 2, validator: (value) =>
              value == null || value.trim().isEmpty ? 'شرح هزینه الزامی است' : null),
          const SizedBox(height: 14),
          TextFormField(controller: _payeeController,
            decoration: const InputDecoration(labelText: 'پرداخت به / فروشنده',
              prefixIcon: Icon(Icons.person_outline))),
          const SizedBox(height: 14),
          TextFormField(controller: _invoiceController,
            decoration: const InputDecoration(labelText: 'شماره فاکتور')),
          const SizedBox(height: 24),
          FilledButton.icon(
            onPressed: _saving ? null : _save,
            icon: _saving ? const SizedBox(width: 18, height: 18,
              child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.save_outlined),
            label: Text(_saving ? 'در حال ثبت...' : 'ثبت سند هزینه'),
            style: FilledButton.styleFrom(backgroundColor: const Color(0xFFB56A45),
              foregroundColor: Colors.white, padding: const EdgeInsets.symmetric(vertical: 16))),
          const SizedBox(height: 12),
          const Text('هر سند فقط به یک مرکز هزینه متصل می‌شود. مبالغ در پایگاه داده به ریال ذخیره می‌شوند.',
            textAlign: TextAlign.center, style: TextStyle(color: Colors.black54, fontSize: 12)),
        ])),
    );
  }
}

class _DashboardData {
  const _DashboardData({required this.balanceRial, required this.categoryCount, required this.thresholdRial});
  final int balanceRial, categoryCount, thresholdRial;
}
class _ActionTile extends StatelessWidget {
  const _ActionTile({required this.icon, required this.title, required this.subtitle, required this.onTap});
  final IconData icon; final String title, subtitle; final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Card(child: InkWell(
    borderRadius: BorderRadius.circular(18), onTap: onTap,
    child: Padding(padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 18),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(icon, color: const Color(0xFFB56A45), size: 27),
        const SizedBox(height: 13), Text(title, style: const TextStyle(fontWeight: FontWeight.bold)),
        const SizedBox(height: 4), Text(subtitle, style: const TextStyle(color: Colors.black54, fontSize: 11)),
      ])),
  ));
}
