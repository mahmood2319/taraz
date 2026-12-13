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
      RegExp(r'\B(?=(\d{3})+(?!\d))'), (match) => '٬');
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

  Future<void> _managePettyCashNumber() async {
    final db = AppDatabase.instance;
    Map<String, Object?>? current = await db.currentPettyCashPeriod();
    Map<String, Object?>? previous = await db.previousPettyCashPeriod();
    final numberController = TextEditingController();
    String? errorText;
    bool busy = false;

    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) {
          Future<void> initialize() async {
            final number = int.tryParse(_digitsOnly(numberController.text));
            if (number == null || number < 1) {
              setDialogState(() => errorText = 'یک شماره صحیح و بزرگ‌تر از صفر وارد کنید.');
              return;
            }
            setDialogState(() { busy = true; errorText = null; });
            try {
              await db.initializeFirstPettyCashPeriod(number);
              current = await db.currentPettyCashPeriod();
              previous = await db.previousPettyCashPeriod();
              setDialogState(() => busy = false);
            } catch (error) {
              setDialogState(() { busy = false; errorText = error.toString(); });
            }
          }

          Future<void> issueNext() async {
            setDialogState(() { busy = true; errorText = null; });
            try {
              await db.startNextPettyCashPeriod();
              current = await db.currentPettyCashPeriod();
              previous = await db.previousPettyCashPeriod();
              setDialogState(() => busy = false);
            } catch (error) {
              setDialogState(() { busy = false; errorText = error.toString(); });
            }
          }

          return AlertDialog(
            title: const Text('شماره‌گذاری تنخواه'),
            content: SizedBox(
              width: 340,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (current == null) ...[
                    const Text('شماره اولین تنخواه را خودتان وارد کنید. شماره‌های بعدی به‌ترتیب خودکار صادر می‌شوند.'),
                    const SizedBox(height: 14),
                    TextField(
                      controller: numberController,
                      autofocus: true,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'شماره اولین تنخواه',
                        hintText: 'مثلاً ۳۲',
                      ),
                    ),
                  ] else ...[
                    const Text('شماره تنخواه جاری'),
                    const SizedBox(height: 4),
                    Text(
                      _persianDigits(current!['period_number'] as String),
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 34, fontWeight: FontWeight.w800,
                        color: Color(0xFFB56A45)),
                    ),
                    if (previous != null) ...[
                      const SizedBox(height: 10),
                      Text('شماره تنخواه قبلی: ${_persianDigits(previous!['period_number'] as String)}'),
                    ],
                    const SizedBox(height: 12),
                    const Text(
                      'با صدور شماره بعدی، دوره فعلی بسته و شماره بعدی به‌صورت خودکار ثبت می‌شود.',
                      style: TextStyle(fontSize: 12, color: Colors.black54),
                    ),
                  ],
                  if (errorText != null) ...[
                    const SizedBox(height: 10),
                    Text(errorText!, style: const TextStyle(color: Colors.red, fontSize: 12)),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: busy ? null : () => Navigator.pop(dialogContext),
                child: const Text('بستن'),
              ),
              if (current == null)
                FilledButton(
                  onPressed: busy ? null : initialize,
                  child: Text(busy ? 'در حال ثبت...' : 'ثبت شماره شروع'),
                )
              else
                FilledButton(
                  onPressed: busy ? null : issueNext,
                  style: FilledButton.styleFrom(backgroundColor: const Color(0xFFB56A45)),
                  child: Text(busy ? 'در حال صدور...' : 'صدور تنخواه بعدی'),
                ),
            ],
          );
        },
      ),
    );
    numberController.dispose();
    if (mounted) setState(() => _dashboardFuture = _loadDashboard());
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
              Expanded(child: _ActionTile(icon: Icons.format_list_numbered, title: 'شماره تنخواه',
                subtitle: 'تنظیم و صدور خودکار', onTap: _managePettyCashNumber)),
            ]),
            const SizedBox(height: 22),
            Card(child: ListTile(
              leading: const CircleAvatar(child: Icon(Icons.category_outlined)),
              title: const Text('مدیریت مراکز هزینه'),
              subtitle: Text('${data.categoryCount} مرکز هزینه فعال؛ افزودن، ویرایش و غیرفعال‌سازی'),
              trailing: const Icon(Icons.chevron_left),
              onTap: () async {
                await Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => const ExpenseCategoriesPage()));
                if (mounted) setState(() => _dashboardFuture = _loadDashboard());
              })),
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
  Future<void> _loadCategories({int? selectedId}) async {
    try {
      final rows = await AppDatabase.instance.activeExpenseCategories();
      if (!mounted) return;
      setState(() {
        _categories = rows;
        _categoryId = selectedId != null && rows.any((item) => item['id'] == selectedId)
            ? selectedId
            : (_categoryId != null && rows.any((item) => item['id'] == _categoryId)
                ? _categoryId : (rows.isEmpty ? null : rows.first['id'] as int));
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() { _loadError = error.toString(); _loading = false; });
    }
  }

  Future<void> _addCategoryQuickly() async {
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('افزودن مرکز هزینه'),
        content: TextField(controller: controller, autofocus: true,
          decoration: const InputDecoration(labelText: 'نام مرکز هزینه'),
          onSubmitted: (value) => Navigator.pop(dialogContext, value.trim())),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('انصراف')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, controller.text.trim()),
            child: const Text('افزودن')),
        ],
      ),
    );
    controller.dispose();
    if (name == null || name.trim().isEmpty) return;
    try {
      final id = await AppDatabase.instance.addExpenseCategory(name);
      await _loadCategories(selectedId: id);
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('افزودن مرکز هزینه انجام نشد: $error')));
    }
  }

  DateTime? _parseJalaliDate(String value) {
    final normalized = _toLatinDigits(value.trim());
    final match = RegExp(r'^([0-9]{4})/([0-9]{1,2})/([0-9]{1,2})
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
  Future<void> _pickDate() async {
    final initial = _parseJalaliDate(_dateController.text);
    final today = Jalali.now();
    final initialJalali = initial == null ? today : Jalali.fromDateTime(initial);
    final picked = await showDialog<Jalali>(
      context: context,
      builder: (dialogContext) {
        var shown = Jalali(initialJalali.year, initialJalali.month, 1);
        Jalali selected = initialJalali;
        return StatefulBuilder(builder: (context, setDialogState) {
          final firstDay = DateTime(
            Jalali(shown.year, shown.month, 1).toDateTime().year,
            Jalali(shown.year, shown.month, 1).toDateTime().month,
            Jalali(shown.year, shown.month, 1).toDateTime().day,
          );
          final offset = (firstDay.weekday + 1) % 7;
          final monthLength = Jalali(shown.year, shown.month, 1).monthLength;
          const monthNames = [
            'فروردین', 'اردیبهشت', 'خرداد', 'تیر', 'مرداد', 'شهریور',
            'مهر', 'آبان', 'آذر', 'دی', 'بهمن', 'اسفند'
          ];
          final cells = <Widget>[];
          for (var i = 0; i < offset; i++) {
            cells.add(const SizedBox.shrink());
          }
          for (var day = 1; day <= monthLength; day++) {
            final date = Jalali(shown.year, shown.month, day);
            final isSelected = date.year == selected.year &&
                date.month == selected.month && date.day == selected.day;
            final isToday = date.year == today.year &&
                date.month == today.month && date.day == today.day;
            cells.add(
              InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => setDialogState(() => selected = date),
                child: Container(
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: isSelected
                        ? const Color(0xFFB56A45)
                        : isToday ? const Color(0xFFF3E2D7) : null,
                    borderRadius: BorderRadius.circular(12),
                    border: isToday && !isSelected
                        ? Border.all(color: const Color(0xFFB56A45)) : null,
                  ),
                  child: Text(
                    _persianDigits('$day'),
                    style: TextStyle(
                      color: isSelected ? Colors.white : const Color(0xFF263238),
                      fontWeight: isSelected || isToday ? FontWeight.w800 : FontWeight.w500,
                    ),
                  ),
                ),
              ),
            );
          }
          return AlertDialog(
            titlePadding: const EdgeInsets.fromLTRB(12, 18, 12, 8),
            contentPadding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            title: Row(children: [
              IconButton(
                tooltip: 'ماه قبل',
                onPressed: () => setDialogState(() {
                  final month = shown.month == 1 ? 12 : shown.month - 1;
                  final year = shown.month == 1 ? shown.year - 1 : shown.year;
                  shown = Jalali(year, month, 1);
                }),
                icon: const Icon(Icons.chevron_right),
              ),
              Expanded(
                child: Text(
                  '${monthNames[shown.month - 1]} ${_persianDigits('${shown.year}')}', 
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
                ),
              ),
              IconButton(
                tooltip: 'ماه بعد',
                onPressed: () => setDialogState(() {
                  final month = shown.month == 12 ? 1 : shown.month + 1;
                  final year = shown.month == 12 ? shown.year + 1 : shown.year;
                  shown = Jalali(year, month, 1);
                }),
                icon: const Icon(Icons.chevron_left),
              ),
            ]),
            content: SizedBox(
              width: 320,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Row(children: const [
                  'ش', 'ی', 'د', 'س', 'چ', 'پ', 'ج'
                ].map((day) => Expanded(
                  child: Center(child: Padding(
                    padding: EdgeInsets.symmetric(vertical: 8),
                    child: Text(day, style: TextStyle(
                      fontWeight: FontWeight.w800, color: Colors.black54)),
                  )),
                )).toList()),
                GridView.count(
                  crossAxisCount: 7,
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  mainAxisSpacing: 4,
                  crossAxisSpacing: 4,
                  childAspectRatio: 1.15,
                  children: cells,
                ),
              ]),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('انصراف'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, today),
                child: const Text('امروز'),
              ),
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: const Color(0xFFB56A45)),
                onPressed: () => Navigator.pop(dialogContext, selected),
                child: const Text('انتخاب تاریخ'),
              ),
            ],
          );
        });
      },
    );
    if (picked != null && mounted) {
      _dateController.text =
          '${_persianDigits('${picked.year}')}/${_persianDigits(picked.month.toString().padLeft(2, '0'))}/${_persianDigits(picked.day.toString().padLeft(2, '0'))}';
      setState(() {});
    }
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
          Align(alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: _saving ? null : _addCategoryQuickly,
              icon: const Icon(Icons.add_circle_outline),
              label: const Text('افزودن مرکز هزینه جدید'))),
          const SizedBox(height: 6),
          TextFormField(controller: _amountController, keyboardType: TextInputType.number,
            inputFormatters: [_AmountInputFormatter()],
            decoration: const InputDecoration(labelText: 'مبلغ (ریال) *',
              hintText: 'مثلاً ۲۵۰۰۰۰۰', prefixIcon: Icon(Icons.payments_outlined)),
            validator: (value) {
              final parsed = int.tryParse(_digitsOnly(value ?? ''));
              return parsed == null || parsed <= 0 ? 'مبلغ معتبر و بیشتر از صفر وارد کنید' : null;
            }),
          const SizedBox(height: 14),
          TextFormField(
            controller: _dateController,
            readOnly: true,
            onTap: _saving ? null : _pickDate,
            decoration: const InputDecoration(
              labelText: 'تاریخ هزینه (شمسی) *',
              hintText: 'برای انتخاب تاریخ لمس کنید',
              prefixIcon: Icon(Icons.calendar_month_outlined),
              suffixIcon: Icon(Icons.arrow_drop_down),
            ),
            validator: (value) => _parseJalaliDate(value ?? '') == null
                ? 'تاریخ هزینه را از تقویم انتخاب کنید' : null,
          ),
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


class ExpenseCategoriesPage extends StatefulWidget {
  const ExpenseCategoriesPage({super.key});
  @override
  State<ExpenseCategoriesPage> createState() => _ExpenseCategoriesPageState();
}
class _ExpenseCategoriesPageState extends State<ExpenseCategoriesPage> {
  late Future<List<Map<String, Object?>>> _future;
  @override
  void initState() { super.initState(); _future = AppDatabase.instance.allExpenseCategories(); }
  void _reload() => setState(() => _future = AppDatabase.instance.allExpenseCategories());

  Future<void> _editOrAdd({int? id, String? currentName}) async {
    final controller = TextEditingController(text: currentName ?? '');
    final name = await showDialog<String>(context: context, builder: (dialogContext) =>
      AlertDialog(
        title: Text(id == null ? 'افزودن مرکز هزینه' : 'ویرایش مرکز هزینه'),
        content: TextField(controller: controller, autofocus: true,
          decoration: const InputDecoration(labelText: 'نام مرکز هزینه'),
          onSubmitted: (value) => Navigator.pop(dialogContext, value.trim())),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('انصراف')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, controller.text.trim()),
            child: const Text('ذخیره')),
        ],
      ));
    controller.dispose();
    if (name == null || name.trim().isEmpty) return;
    try {
      if (id == null) { await AppDatabase.instance.addExpenseCategory(name); }
      else { await AppDatabase.instance.renameExpenseCategory(id, name); }
      _reload();
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('ذخیره انجام نشد: $error')));
    }
  }

  Future<void> _toggle(Map<String, Object?> item) async {
    final active = (item['is_active'] as int) == 1;
    try {
      await AppDatabase.instance.setExpenseCategoryActive(item['id'] as int, !active);
      _reload();
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('تغییر وضعیت انجام نشد: $error')));
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('مدیریت مراکز هزینه')),
    floatingActionButton: FloatingActionButton.extended(
      onPressed: () => _editOrAdd(), icon: const Icon(Icons.add),
      label: const Text('مرکز جدید'), backgroundColor: const Color(0xFFB56A45),
      foregroundColor: Colors.white),
    body: FutureBuilder<List<Map<String, Object?>>>(
      future: _future,
      builder: (context, snapshot) {
        if (snapshot.hasError) return Center(child: Text('خطا: ${snapshot.error}'));
        if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
        final items = snapshot.data!;
        return ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 90), children: [
          const Card(child: Padding(padding: EdgeInsets.all(14),
            child: Text('۲۲ مرکز اولیه حفظ شده‌اند. می‌توانید مرکز جدید اضافه کنید یا موارد قبلی را ویرایش و غیرفعال کنید. سوابق هزینه‌های ثبت‌شده با نام قبلی محفوظ می‌مانند.'))),
          for (final item in items)
            Card(child: ListTile(
              leading: CircleAvatar(
                backgroundColor: (item['is_active'] as int) == 1
                    ? const Color(0xFFF3E2D7) : Colors.grey.shade200,
                child: Icon(Icons.category_outlined,
                  color: (item['is_active'] as int) == 1 ? const Color(0xFFB56A45) : Colors.grey)),
              title: Text(item['name'] as String,
                style: TextStyle(color: (item['is_active'] as int) == 1 ? null : Colors.grey,
                  fontWeight: FontWeight.w600)),
              subtitle: Text((item['is_active'] as int) == 1 ? 'فعال' : 'غیرفعال'),
              trailing: PopupMenuButton<String>(
                onSelected: (value) {
                  if (value == 'edit') _editOrAdd(id: item['id'] as int, currentName: item['name'] as String);
                  if (value == 'toggle') _toggle(item);
                },
                itemBuilder: (context) => [
                  const PopupMenuItem(value: 'edit', child: Text('ویرایش نام')),
                  PopupMenuItem(value: 'toggle',
                    child: Text((item['is_active'] as int) == 1 ? 'غیرفعال‌کردن' : 'فعال‌کردن')),
                ]))),
        ]);
      }),
  );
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
)
        .firstMatch(normalized);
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
  Future<void> _pickDate() async {
    final initial = _parseJalaliDate(_dateController.text);
    final today = Jalali.now();
    final initialJalali = initial == null ? today : Jalali.fromDateTime(initial);
    final picked = await showDialog<Jalali>(
      context: context,
      builder: (dialogContext) {
        var shown = Jalali(initialJalali.year, initialJalali.month, 1);
        Jalali selected = initialJalali;
        return StatefulBuilder(builder: (context, setDialogState) {
          final firstDay = DateTime(
            Jalali(shown.year, shown.month, 1).toDateTime().year,
            Jalali(shown.year, shown.month, 1).toDateTime().month,
            Jalali(shown.year, shown.month, 1).toDateTime().day,
          );
          final offset = (firstDay.weekday + 1) % 7;
          final monthLength = Jalali(shown.year, shown.month, 1).monthLength;
          const monthNames = [
            'فروردین', 'اردیبهشت', 'خرداد', 'تیر', 'مرداد', 'شهریور',
            'مهر', 'آبان', 'آذر', 'دی', 'بهمن', 'اسفند'
          ];
          final cells = <Widget>[];
          for (var i = 0; i < offset; i++) {
            cells.add(const SizedBox.shrink());
          }
          for (var day = 1; day <= monthLength; day++) {
            final date = Jalali(shown.year, shown.month, day);
            final isSelected = date.year == selected.year &&
                date.month == selected.month && date.day == selected.day;
            final isToday = date.year == today.year &&
                date.month == today.month && date.day == today.day;
            cells.add(
              InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => setDialogState(() => selected = date),
                child: Container(
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: isSelected
                        ? const Color(0xFFB56A45)
                        : isToday ? const Color(0xFFF3E2D7) : null,
                    borderRadius: BorderRadius.circular(12),
                    border: isToday && !isSelected
                        ? Border.all(color: const Color(0xFFB56A45)) : null,
                  ),
                  child: Text(
                    _persianDigits('$day'),
                    style: TextStyle(
                      color: isSelected ? Colors.white : const Color(0xFF263238),
                      fontWeight: isSelected || isToday ? FontWeight.w800 : FontWeight.w500,
                    ),
                  ),
                ),
              ),
            );
          }
          return AlertDialog(
            titlePadding: const EdgeInsets.fromLTRB(12, 18, 12, 8),
            contentPadding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            title: Row(children: [
              IconButton(
                tooltip: 'ماه قبل',
                onPressed: () => setDialogState(() {
                  final month = shown.month == 1 ? 12 : shown.month - 1;
                  final year = shown.month == 1 ? shown.year - 1 : shown.year;
                  shown = Jalali(year, month, 1);
                }),
                icon: const Icon(Icons.chevron_right),
              ),
              Expanded(
                child: Text(
                  '${monthNames[shown.month - 1]} ${_persianDigits('${shown.year}')}', 
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
                ),
              ),
              IconButton(
                tooltip: 'ماه بعد',
                onPressed: () => setDialogState(() {
                  final month = shown.month == 12 ? 1 : shown.month + 1;
                  final year = shown.month == 12 ? shown.year + 1 : shown.year;
                  shown = Jalali(year, month, 1);
                }),
                icon: const Icon(Icons.chevron_left),
              ),
            ]),
            content: SizedBox(
              width: 320,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Row(children: const [
                  'ش', 'ی', 'د', 'س', 'چ', 'پ', 'ج'
                ].map((day) => Expanded(
                  child: Center(child: Padding(
                    padding: EdgeInsets.symmetric(vertical: 8),
                    child: Text(day, style: TextStyle(
                      fontWeight: FontWeight.w800, color: Colors.black54)),
                  )),
                )).toList()),
                GridView.count(
                  crossAxisCount: 7,
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  mainAxisSpacing: 4,
                  crossAxisSpacing: 4,
                  childAspectRatio: 1.15,
                  children: cells,
                ),
              ]),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('انصراف'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, today),
                child: const Text('امروز'),
              ),
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: const Color(0xFFB56A45)),
                onPressed: () => Navigator.pop(dialogContext, selected),
                child: const Text('انتخاب تاریخ'),
              ),
            ],
          );
        });
      },
    );
    if (picked != null && mounted) {
      _dateController.text =
          '${_persianDigits('${picked.year}')}/${_persianDigits(picked.month.toString().padLeft(2, '0'))}/${_persianDigits(picked.day.toString().padLeft(2, '0'))}';
      setState(() {});
    }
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
          TextFormField(
            controller: _dateController,
            readOnly: true,
            onTap: _saving ? null : _pickDate,
            decoration: const InputDecoration(
              labelText: 'تاریخ هزینه (شمسی) *',
              hintText: 'برای انتخاب تاریخ لمس کنید',
              prefixIcon: Icon(Icons.calendar_month_outlined),
              suffixIcon: Icon(Icons.arrow_drop_down),
            ),
            validator: (value) => _parseJalaliDate(value ?? '') == null
                ? 'تاریخ هزینه را از تقویم انتخاب کنید' : null,
          ),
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
