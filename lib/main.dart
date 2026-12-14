import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:cryptography/cryptography.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:pdf_text_shaper/pdf_text_shaper.dart';
import 'package:pdf/pdf.dart' show PdfColor, PdfColors, PdfPageFormat;
import 'package:printing/printing.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:shamsi_date/shamsi_date.dart';
import 'data/app_database.dart';
import 'backup_restore.dart';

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
  // Start the UI before opening SQLite. If a database migration fails,
  // DashboardPage's FutureBuilder can show the actual error instead of
  // leaving the user on a blank launch screen. Existing database is untouched.
  runApp(const TarazApp());
  // Keep one rolling, app-private recovery snapshot per day. Never block launch.
  unawaited(TarazBackupService.instance.ensureDailySnapshot());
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
        cardTheme: CardThemeData(color: const Color(0xFFFFFEFC), elevation: 2,
          shadowColor: const Color(0xFF604936).withOpacity(.08),
          margin: const EdgeInsets.symmetric(vertical: 5),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20),
            side: const BorderSide(color: Color(0xFFEDE3D8)))),
        inputDecorationTheme: InputDecorationTheme(
          filled: true, fillColor: Colors.white,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
          enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14),
            borderSide: const BorderSide(color: Color(0xFFE7DED5))),
        ),
      ),
      home: const Directionality(textDirection: TextDirection.rtl, child: TarazEntryGate()),
    );
  }
}


class TarazPinService {
  static const _storage = FlutterSecureStorage();
  static const _saltKey = 'taraz_pin_salt_v1';
  static const _hashKey = 'taraz_pin_hash_v1';
  static Future<bool> hasPin() async => await _storage.read(key: _hashKey) != null;
  static Future<String> _hash(String salt, String pin) async {
    final algorithm = Pbkdf2(macAlgorithm: Hmac.sha256(), iterations: 100000, bits: 256);
    final key = await algorithm.deriveKey(secretKey: SecretKey(utf8.encode(pin)), nonce: base64Url.decode(salt));
    return base64UrlEncode(await key.extractBytes());
  }
  static Future<bool> verify(String pin) async {
    final salt = await _storage.read(key: _saltKey);
    final saved = await _storage.read(key: _hashKey);
    if (salt == null || saved == null) return false;
    return await _hash(salt, pin) == saved;
  }
  static Future<void> setPin(String pin) async {
    final random = Random.secure();
    final salt = base64UrlEncode(List<int>.generate(24, (_) => random.nextInt(256)));
    await _storage.write(key: _saltKey, value: salt);
    await _storage.write(key: _hashKey, value: await _hash(salt, pin));
  }
}

class TarazEntryGate extends StatefulWidget {
  const TarazEntryGate({super.key});
  @override
  State<TarazEntryGate> createState() => _TarazEntryGateState();
}
class _TarazEntryGateState extends State<TarazEntryGate> {
  bool _splash = true, _checking = true, _setup = false, _unlocked = false, _busy = false;
  String? _error;
  final _pin = TextEditingController(), _confirm = TextEditingController();
  @override
  void initState() { super.initState(); _prepare(); }
  Future<void> _prepare() async {
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    final exists = await TarazPinService.hasPin();
    if (!mounted) return;
    setState(() { _setup = !exists; _checking = false; _splash = false; });
  }
  Future<void> _submit() async {
    final pin = _pin.text.trim();
    if (!RegExp(r'^\d{6}
  const DashboardPage({super.key});
  @override
  State<DashboardPage> createState() => _DashboardPageState();
}
class _DashboardPageState extends State<DashboardPage> {
  late Future<_DashboardData> _dashboardFuture;
  @override
  void initState() { super.initState(); _dashboardFuture = _loadDashboard(); }

  Future<void> _changePin() async {
    final oldPin = TextEditingController(), newPin = TextEditingController(), confirmPin = TextEditingController();
    String? error; bool busy = false;
    await showDialog<void>(context: context, builder: (ctx) => StatefulBuilder(builder: (ctx, setDialogState) => AlertDialog(
      title: const Text('تغییر رمز ورود'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(controller: oldPin, obscureText: true, keyboardType: TextInputType.number, maxLength: 6, decoration: const InputDecoration(labelText: 'رمز فعلی')),
        TextField(controller: newPin, obscureText: true, keyboardType: TextInputType.number, maxLength: 6, decoration: const InputDecoration(labelText: 'رمز جدید ۶ رقمی')),
        TextField(controller: confirmPin, obscureText: true, keyboardType: TextInputType.number, maxLength: 6, decoration: const InputDecoration(labelText: 'تکرار رمز جدید')),
        if (error != null) Text(error!, style: const TextStyle(color: Colors.red)),
      ]),
      actions: [
        TextButton(onPressed: busy ? null : () => Navigator.pop(ctx), child: const Text('انصراف')),
        FilledButton(onPressed: busy ? null : () async {
          final a=oldPin.text.trim(), b=newPin.text.trim(), c=confirmPin.text.trim();
          if (!await TarazPinService.verify(a)) { setDialogState(() => error='رمز فعلی صحیح نیست.'); return; }
          if (!RegExp(r'^\d{6}$').hasMatch(b)) { setDialogState(() => error='رمز جدید باید ۶ رقم باشد.'); return; }
          if (b != c) { setDialogState(() => error='تکرار رمز جدید مطابقت ندارد.'); return; }
          setDialogState(() => busy=true);
          await TarazPinService.setPin(b);
          if (ctx.mounted) Navigator.pop(ctx);
          if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('رمز ورود تغییر کرد.')));
        }, child: Text(busy ? '...' : 'ذخیره رمز')),
      ],
    )));
    oldPin.dispose(); newPin.dispose(); confirmPin.dispose();
  }

  Future<bool> _confirmExit() async {
    final answer = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('خروج از برنامه'),
      content: const Text('آیا می‌خواهید از برنامه تراز خارج شوید؟'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('ماندن در برنامه')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true),
          style: FilledButton.styleFrom(backgroundColor: const Color(0xFFB56A45)), child: const Text('خروج')),
      ],
    ));
    if (answer == true) { await SystemNavigator.pop(); return true; }
    return false;
  }

  Future<_DashboardData> _loadDashboard() async {
    final db = AppDatabase.instance;
    final values = await Future.wait<int>([
      db.cashBalanceRial(), db.expenseCategoryCount(),
      db.settingAsInt('period_close_threshold_rial'),
    ]);
    final active = await db.currentPettyCashPeriod();
    final periodSummary = active == null ? null : await db.activePeriodSummary();
    return _DashboardData(balanceRial: values[0], categoryCount: values[1],
      thresholdRial: values[2], activePeriod: periodSummary);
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
    final current = await db.currentPettyCashPeriod();
    final previous = await db.previousPettyCashPeriod();
    final numberController = TextEditingController();
    String? errorText;
    bool busy = false;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(builder: (context, setDialogState) {
        Future<void> submitFirstNumber() async {
          setDialogState(() { busy = true; errorText = null; });
          try {
            final number = int.tryParse(_digitsOnly(numberController.text));
            if (number == null || number < 1) {
              throw StateError('شماره اولین تنخواه را درست وارد کنید.');
            }
            await db.initializeFirstPettyCashPeriod(number);
            if (dialogContext.mounted) Navigator.pop(dialogContext);
          } catch (e) {
            setDialogState(() {
              busy = false;
              errorText = e.toString().replaceFirst('Bad state: ', '');
            });
          }
        }

        return AlertDialog(
          title: const Text('شماره تنخواه'),
          content: SizedBox(width: 340, child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (current != null) ...[
                Text('شماره تنخواه فعال: ${_persianDigits(current['period_number'] as String)}',
                  style: const TextStyle(fontWeight: FontWeight.w800, color: Color(0xFFB56A45))),
                const SizedBox(height: 8),
                const Text('شماره تنخواه فقط شناسه دوره است و مبلغ شارژ از بخش «شارژ تنخواه» ثبت می‌شود.'),
              ] else if (previous != null) ...[
                Text('آخرین شماره صادرشده: ${_persianDigits(previous['period_number'] as String)}'),
                Text('شماره بعدی به‌صورت خودکار ${_persianDigits(((int.tryParse(previous['period_number'] as String) ?? 0) + 1).toString())} خواهد بود.'),
                const SizedBox(height: 8),
                const Text('برای شروع دوره بعد، از گزینه «شارژ تنخواه» استفاده کنید.'),
              ] else ...[
                const Text('شماره اولین تنخواه را یک‌بار وارد کنید؛ شماره دوره‌های بعدی خودکار و به‌ترتیب صادر می‌شوند.'),
                const SizedBox(height: 12),
                TextField(controller: numberController, keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'شماره اولین تنخواه', hintText: 'مثلاً ۱۴۰۵۳۳')),
              ],
              if (errorText != null) ...[
                const SizedBox(height: 8),
                Text(errorText!, style: const TextStyle(color: Colors.red)),
              ],
            ],
          )),
          actions: [
            TextButton(onPressed: busy ? null : () => Navigator.pop(dialogContext),
              child: const Text('بستن')),
            if (current == null && previous == null)
              FilledButton(onPressed: busy ? null : submitFirstNumber,
                child: Text(busy ? 'در حال ثبت...' : 'ثبت شماره')),
          ],
        );
      }),
    );
    numberController.dispose();
    if (mounted) setState(() => _dashboardFuture = _loadDashboard());
  }

  Future<void> _chargePettyCash() async {
    final db = AppDatabase.instance;
    final current = await db.currentPettyCashPeriod();
    final previous = await db.previousPettyCashPeriod();
    if (current != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('برای شارژ دوره بعد، ابتدا تنخواه فعال را ببندید.')));
      return;
    }
    if (previous == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('ابتدا از بخش «شماره تنخواه» شماره اولین دوره را ثبت کنید.')));
      return;
    }

    final carry = (previous['closing_balance_rial'] as num?)?.toInt() ?? 0;
    final configuredTarget = await db.settingAsInt('initial_fund_rial');
    final target = configuredTarget > 0 ? configuredTarget : 150000000;
    final suggestedRecharge = (target - carry).clamp(0, target).toInt();
    final rechargeController = TextEditingController(
      text: _formatGroupedAmount(suggestedRecharge.toString()));
    String? errorText;
    bool busy = false;

    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(builder: (context, setDialogState) {
        Future<void> submit() async {
          setDialogState(() { busy = true; errorText = null; });
          try {
            final recharge = int.tryParse(_digitsOnly(rechargeController.text));
            if (recharge == null || recharge < 0) {
              throw StateError('مبلغ شارژ را درست وارد کنید.');
            }
            await db.startNextPettyCashPeriod(newRechargeRial: recharge);
            if (dialogContext.mounted) Navigator.pop(dialogContext);
          } catch (e) {
            setDialogState(() {
              busy = false;
              errorText = e.toString().replaceFirst('Bad state: ', '');
            });
          }
        }

        return AlertDialog(
          title: const Text('شارژ و صدور تنخواه بعدی'),
          content: SizedBox(width: 340, child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('تنخواه قبلی: شماره ${_persianDigits(previous['period_number'] as String)}'),
              const SizedBox(height: 8),
              _summaryLine('مانده انتقالی', _formatRial(carry)),
              _summaryLine('سقف موجودی تنخواه', _formatRial(target)),
              const Divider(),
              _summaryLine('شارژ پیشنهادی تا تکمیل سقف', _formatRial(suggestedRecharge), emphasize: true),
              const SizedBox(height: 12),
              TextField(
                controller: rechargeController,
                keyboardType: TextInputType.number,
                inputFormatters: [_AmountInputFormatter()],
                decoration: const InputDecoration(
                  labelText: 'مبلغ شارژ جدید (ریال)',
                  helperText: 'مبلغ به‌صورت خودکار تا سقف تنخواه محاسبه شده؛ در صورت نیاز قابل ویرایش است.',
                ),
              ),
              const SizedBox(height: 8),
              Text('موجودی دوره جدید: ${_formatRial(carry)} + مبلغ شارژ',
                style: const TextStyle(fontSize: 12, color: Colors.black54)),
              if (errorText != null) ...[
                const SizedBox(height: 8),
                Text(errorText!, style: const TextStyle(color: Colors.red)),
              ],
            ],
          )),
          actions: [
            TextButton(onPressed: busy ? null : () => Navigator.pop(dialogContext),
              child: const Text('انصراف')),
            FilledButton(onPressed: busy ? null : submit,
              child: Text(busy ? 'در حال ثبت...' : 'ثبت شارژ و صدور')),
          ],
        );
      }),
    );
    rechargeController.dispose();
    if (mounted) setState(() => _dashboardFuture = _loadDashboard());
  }

  Future<void> _closePettyCashPeriod() async {
    final db = AppDatabase.instance;
    Map<String, Object?> report;
    try {
      report = await db.periodClosePreview();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
      return;
    }
    final confirmed = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('بستن تنخواه'),
      content: const Text('پس از بستن، ثبت هزینه جدید در این تنخواه متوقف می‌شود. گزارش نهایی آماده پیش‌نمایش و چاپ خواهد بود. ادامه می‌دهید؟'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('انصراف')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true),
          style: FilledButton.styleFrom(backgroundColor: const Color(0xFFB56A45)),
          child: const Text('بستن تنخواه')),
      ],
    ));
    if (confirmed != true) return;
    try {
      await db.closeCurrentPettyCashPeriod();
      if (mounted) setState(() => _dashboardFuture = _loadDashboard());
      // Reload the finalized record so the PDF uses the real closing timestamp
      // and the exact saved closing balance, not the pre-close preview snapshot.
      final finalizedReport = await db.pettyCashPeriodDetails((report['id'] as num).toInt());
      await _printClosedPeriod(finalizedReport);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('بستن تنخواه انجام نشد: $e')));
    }
  }

  Future<void> _printClosedPeriod(Map<String, Object?> report) async {
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => PeriodPrintPreviewPage(report: report),
    ));
  }

  String _formatRial(int value) {
    final digits = value.abs().toString().replaceAllMapped(
      RegExp(r'\B(?=(\d{3})+(?!\d))'), (match) => '٬');
    return _persianDigits('${value < 0 ? '−' : ''}$digits');
  }
  @override
  Widget build(BuildContext context) {
    return PopScope(canPop: false, onPopInvoked: (didPop) { if (!didPop) _confirmExit(); }, child: Scaffold(
      appBar: AppBar(title: const Text('تراز', style: TextStyle(fontWeight: FontWeight.w800)),
        actions: [IconButton(tooltip: 'پشتیبان‌گیری و بازیابی',
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => const BackupRestorePage())),
          icon: const Icon(Icons.backup_outlined))]),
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
            if (data.activePeriod != null) ...[
              const SizedBox(height: 14),
              Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                    const Text('تنخواه فعال', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
                    const Chip(label: Text('فعال', style: TextStyle(color: Colors.green))),
                  ]),
                  Text(_persianDigits(data.activePeriod!['period_number'] as String),
                    style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w900, color: Color(0xFFB56A45))),
                  const Divider(),
                  if (data.activePeriod!['previous_period_number'] != null)
                    _summaryLine('هزینه تنخواه قبلی (${_persianDigits(data.activePeriod!['previous_period_number'].toString())})',
                      _formatRial((data.activePeriod!['previous_expense_total_rial'] as num?)?.toInt() ?? 0)),
                  _summaryLine('مانده انتقالی', _formatRial((data.activePeriod!['carry_forward_rial'] as num?)?.toInt() ?? 0)),
                  _summaryLine('شارژ جدید / دریافتی', _formatRial((data.activePeriod!['new_recharge_rial'] as num?)?.toInt() ?? 0)),
                  _summaryLine('هزینه‌شده در این تنخواه', _formatRial((data.activePeriod!['expense_total_rial'] as num?)?.toInt() ?? 0)),
                  const Divider(),
                  _summaryLine('مانده فعلی', _formatRial((data.activePeriod!['current_balance_rial'] as num?)?.toInt() ?? 0), emphasize: true),
                ]))),
            ],
            const SizedBox(height: 18),
            Row(children: [
              Expanded(child: _ActionTile(icon: Icons.add_circle_outline, title: 'ثبت هزینه',
                subtitle: 'ثبت سند جدید', onTap: _openExpenseForm)),
              const SizedBox(width: 12),
              Expanded(child: _ActionTile(icon: Icons.account_balance_wallet_outlined,
                title: 'شارژ تنخواه', subtitle: 'تکمیل موجودی تا سقف تعیین‌شده', onTap: _chargePettyCash)),
            ]),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(child: _ActionTile(icon: Icons.receipt_long_outlined, title: 'گزارش‌ها',
                subtitle: 'مشاهده و چاپ گزارش دوره‌ها', onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ReportsPage())))),
              const SizedBox(width: 12),
              Expanded(child: _ActionTile(icon: Icons.format_list_numbered, title: 'شماره تنخواه',
                subtitle: 'تنظیم و صدور خودکار', onTap: _managePettyCashNumber)),
            ]),
            const SizedBox(height: 12),
            _ActionTile(icon: Icons.inventory_2_outlined, title: 'بایگانی تنخواه‌ها',
              subtitle: 'مشاهده سوابق و گزارش دوره‌های قبلی',
              onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PettyCashArchivePage()))),
            const SizedBox(height: 12),
            _ActionTile(icon: Icons.lock_outline, title: 'بستن تنخواه', subtitle: 'توقف ثبت هزینه و گزارش چاپی', onTap: _closePettyCashPeriod),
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
    ));
  }
}


// Branded print preview for the official Taraz petty-cash settlement report.
class PeriodPrintPreviewPage extends StatefulWidget {
  final Map<String, Object?> report;
  const PeriodPrintPreviewPage({super.key, required this.report});

  @override
  State<PeriodPrintPreviewPage> createState() => _PeriodPrintPreviewPageState();
}

class _PeriodPrintPreviewPageState extends State<PeriodPrintPreviewPage> {
  PdfPageFormat _selectedFormat = PdfPageFormat.a4;
  Uint8List? _signaturePng;
  static const _ink = PdfColor.fromInt(0xFF263B38);
  static const _copper = PdfColor.fromInt(0xFFB56A45);
  static const _pale = PdfColor.fromInt(0xFFF4EEE7);
  late ShapedFont _regularPdfFont;
  late ShapedFont _boldPdfFont;

  pw.Widget _pdfText(String value, {double size = 8, bool bold = false, PdfColor? color, ShapedTextAlign align = ShapedTextAlign.start}) =>
      ShapedText(value, style: ShapedTextStyle(
        font: bold ? _boldPdfFont : _regularPdfFont,
        fontSize: size, color: color ?? _ink,
        direction: ShapedTextDirection.rightToLeft, align: align,
      ));

  String _rial(Object? value) {
    final n = (value as num?)?.toInt() ?? 0;
    final grouped = n.abs().toString().replaceAllMapped(
      RegExp(r'\B(?=(\d{3})+(?!\d))'), (m) => '٬');
    return _persianDigits('${n < 0 ? '−' : ''}$grouped');
  }

  String _date(Object? value) {
    if (value == null) return '—';
    final d = Jalali.fromDateTime(DateTime.parse(value.toString()));
    return _persianDigits('${d.year}/${d.month.toString().padLeft(2, '0')}/${d.day.toString().padLeft(2, '0')}');
  }

  Future<Uint8List> _makePdf(PdfPageFormat format) async {
    final regularData = await rootBundle.load('fonts/Vazirmatn-Regular.ttf');
    final boldData = await rootBundle.load('fonts/Vazirmatn-Bold.ttf');
    _regularPdfFont = ShapedFont.fromBytes(regularData.buffer.asUint8List(regularData.offsetInBytes, regularData.lengthInBytes), name: 'Vazirmatn Regular');
    _boldPdfFont = ShapedFont.fromBytes(boldData.buffer.asUint8List(boldData.offsetInBytes, boldData.lengthInBytes), name: 'Vazirmatn Bold');
    final pdf = pw.Document();
    final report = widget.report;
    final expenses = (report['expenses'] as List).cast<Map<String, Object?>>();
    final corrections = (report['effect_correction_vouchers'] as List? ?? [])
        .cast<Map<String, Object?>>();
    final groupedExpenses = <String, Map<String, int>>{};
    for (final expense in expenses) {
      final category = expense['category_name']?.toString() ?? 'سایر';
      final group = groupedExpenses.putIfAbsent(category, () => {'count': 0, 'total': 0});
      group['count'] = group['count']! + 1;
      group['total'] = group['total']! + (expense['amount_rial'] as num).toInt();
    }
    final expenseGroups = groupedExpenses.entries.toList();
    final number = _persianDigits(report['period_number'].toString());
    final carry = (report['carry_forward_rial'] as num?)?.toInt() ?? 0;
    final received = (report['new_recharge_rial'] as num?)?.toInt() ?? 0;
    final total = (report['expense_total_rial'] as num?)?.toInt() ?? 0;
    final correctionNet = corrections.fold<int>(0, (sum, v) => sum + ((v['difference_rial'] as num?)?.toInt() ?? 0));
    final closing = (report['closing_balance_rial'] as num?)?.toInt() ??
        (report['current_balance_rial'] as num?)?.toInt() ?? 0;
    final opening = (report['opening_balance_rial'] as num?)?.toInt() ?? carry;
    pdf.addPage(pw.MultiPage(
      pageFormat: format,
      textDirection: pw.TextDirection.rtl,
      margin: const pw.EdgeInsets.fromLTRB(30, 34, 30, 38),
      header: (ctx) => pw.Container(
        padding: const pw.EdgeInsets.only(bottom: 9),
        decoration: const pw.BoxDecoration(
          border: pw.Border(bottom: pw.BorderSide(color: _copper, width: 1.4))),
        child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.center, children: [
          _pdfText('تنخواه نشر ماهی', size: 21, bold: true, color: _ink, align: ShapedTextAlign.center),
        ])),
      footer: (ctx) => pw.Container(
        alignment: pw.Alignment.center,
        padding: const pw.EdgeInsets.only(top: 8),
        decoration: const pw.BoxDecoration(
          border: pw.Border(top: pw.BorderSide(color: PdfColors.grey300))),
        child: _pdfText('صفحه ${_persianDigits(ctx.pageNumber.toString())} از ${_persianDigits(ctx.pagesCount.toString())}', size: 9, color: PdfColors.grey800, align: ShapedTextAlign.center)),
      build: (ctx) => [
        pw.SizedBox(height: 12),
        pw.Container(
          padding: const pw.EdgeInsets.all(10),
          decoration: pw.BoxDecoration(
            color: _pale, borderRadius: pw.BorderRadius.circular(7),
            border: pw.Border.all(color: PdfColors.grey300)),
          child: pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
            pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
              _pdfText('کد تنخواه', size: 9, color: PdfColors.grey800),
              _pdfText(number, size: 13, bold: true),
            ]),
            pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
              _pdfText('تاریخ دریافت / شروع تنخواه', size: 9, color: PdfColors.grey800),
              _pdfText(_date(report['opened_at']), size: 10, bold: true),
              pw.SizedBox(height: 3),
              _pdfText('تاریخ بستن تنخواه', size: 9, color: PdfColors.grey800),
              _pdfText(_date(report['closed_at']), size: 10, bold: true),
            ]),
          ])),
        pw.SizedBox(height: 10),
        pw.Table(
          border: pw.TableBorder.all(color: PdfColors.grey300, width: .6),
          columnWidths: {
            0: const pw.FlexColumnWidth(1.05), 1: const pw.FlexColumnWidth(1.1),
            2: const pw.FlexColumnWidth(1.15), 3: const pw.FlexColumnWidth(1.15),
          },
          children: [
            _summaryRow(_regularPdfFont, 'مانده تنخواه قبل', _rial(carry), 'دریافتی این تنخواه', _rial(received)),
            _summaryRow(_regularPdfFont, 'موجودی این تنخواه', _rial(opening + received), 'جمع هزینه‌ها', _rial(total)),
            _summaryRow(_regularPdfFont, 'مانده صندوق در تاریخ ${_date(report['closed_at'])}', _rial(closing), 'تعداد اسناد', _persianDigits(expenses.length.toString())),
          ]),
        pw.SizedBox(height: 14),
        _pdfText('ریز هزینه‌ها', size: 13, bold: true, color: _copper),
        pw.SizedBox(height: 6),
        pw.Table(
          border: pw.TableBorder.all(color: PdfColors.grey300, width: .5),
          // PDF tables keep physical column order independent of RTL text direction.
          // Reverse the cells so the row-number column is physically on the RIGHT.
          columnWidths: {
            0: const pw.FlexColumnWidth(1.5),
            1: const pw.FlexColumnWidth(1.0),
            2: const pw.FlexColumnWidth(2.0),
            3: const pw.FixedColumnWidth(28),
          },
          children: [
            pw.TableRow(repeat: true, decoration: const pw.BoxDecoration(color: _ink),
              children: ['جمع هزینه‌ها (ریال)', 'تعداد فاکتور', 'نوع هزینه', 'ردیف'].map((v) =>
                pw.Padding(padding: const pw.EdgeInsets.all(6),
                  child: _pdfText(v, size: 9, bold: true, color: PdfColors.white, align: ShapedTextAlign.center))).toList()),
            ...expenseGroups.asMap().entries.map((entry) => pw.TableRow(
              decoration: pw.BoxDecoration(color: entry.key.isEven ? PdfColors.white : const PdfColor.fromInt(0xFFFAF6F1)),
              children: [
              _cell(_boldPdfFont, _rial(entry.value.value['total']), center: true),
              _cell(_boldPdfFont, _persianDigits(entry.value.value['count'].toString()), center: true),
              _cell(_boldPdfFont, entry.value.key),
              _cell(_boldPdfFont, _persianDigits((entry.key + 1).toString()), center: true),
            ])),
            if (corrections.isNotEmpty)
              pw.TableRow(decoration: const pw.BoxDecoration(color: PdfColor.fromInt(0xFFFFF1E6)), children: [
                _cell(_boldPdfFont, _rial(correctionNet), center: true, fill: const PdfColor.fromInt(0xFFFFF1E6)),
                _cell(_boldPdfFont, '', center: true, fill: const PdfColor.fromInt(0xFFFFF1E6)),
                _cell(_boldPdfFont, 'خالص اثر اسناد اصلاحی', fill: const PdfColor.fromInt(0xFFFFF1E6)),
                _cell(_boldPdfFont, '', center: true, fill: const PdfColor.fromInt(0xFFFFF1E6)),
              ]),
            pw.TableRow(decoration: const pw.BoxDecoration(color: _pale), children: [
              _cell(_boldPdfFont, _rial(total), center: true, fill: _pale),
              _cell(_boldPdfFont, _persianDigits(expenses.length.toString()), center: true, fill: _pale),
              _cell(_boldPdfFont, 'جمع کل پس از اصلاحات', fill: _pale),
              _cell(_boldPdfFont, '', center: true, fill: _pale),
            ]),
          ]),
        if (corrections.isNotEmpty) ...[
          pw.SizedBox(height: 14),
          _pdfText('اسناد اصلاحی اثرگذار بر این تنخواه', size: 13, bold: true, color: _ink),
          pw.SizedBox(height: 6),
          pw.Table(
            border: pw.TableBorder.all(color: PdfColors.grey300, width: .5),
            columnWidths: {
              0: const pw.FlexColumnWidth(1.0),
              1: const pw.FlexColumnWidth(1.0),
              2: const pw.FlexColumnWidth(1.15),
              3: const pw.FlexColumnWidth(1.15),
              4: const pw.FlexColumnWidth(1.2),
            },
            children: [
              pw.TableRow(repeat: true, decoration: const pw.BoxDecoration(color: _ink),
                children: ['شماره اصلاحی','سند مرجع','مبلغ قبلی','مبلغ صحیح','اختلاف'].map((v) =>
                  pw.Padding(padding: const pw.EdgeInsets.all(5),
                    child: _pdfText(v, size: 8, bold: true, color: PdfColors.white, align: ShapedTextAlign.center))).toList()),
              ...corrections.asMap().entries.map((entry) => pw.TableRow(
                decoration: pw.BoxDecoration(color: entry.key.isEven ? PdfColors.white : const PdfColor.fromInt(0xFFFAF6F1)),
                children: [
                _cell(_boldPdfFont, entry.value['voucher_number']?.toString() ?? '', center: true),
                _cell(_boldPdfFont, entry.value['original_document_number']?.toString() ?? '', center: true),
                _cell(_boldPdfFont, _rial(entry.value['original_amount_rial']), center: true),
                _cell(_boldPdfFont, _rial(entry.value['corrected_amount_rial']), center: true),
                _cell(_boldPdfFont, _rial(entry.value['difference_rial']), center: true),
              ])),
            ]),
          pw.SizedBox(height: 5),
          ...corrections.map((v) => pw.Padding(
            padding: const pw.EdgeInsets.only(bottom: 3),
            child: _pdfText('دلیل ${v['voucher_number']}: ${v['reason']}', size: 8, color: PdfColors.grey900))),
        ],
        pw.SizedBox(height: 10),
        pw.Container(
          padding: const pw.EdgeInsets.all(10),
          decoration: pw.BoxDecoration(color: _pale, borderRadius: pw.BorderRadius.circular(6)),
          child: pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
            _pdfText('جمع کل هزینه‌ها: ${_rial(total)} ریال', size: 11, bold: true),
            _pdfText('مانده نهایی: ${_rial(closing)} ریال', size: 11, bold: true, color: _ink),
          ])),
        pw.SizedBox(height: 28),
        pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceAround, children: [
          _signature(_regularPdfFont, 'تأیید مدیر واحد', null),
          _signature(_regularPdfFont, 'نام و امضای تنخواه‌دار', _signaturePng),
        ]),
      ],
    ));
    final bytes = await pdf.save();
    _regularPdfFont.dispose();
    _boldPdfFont.dispose();
    return bytes;
  }

  pw.TableRow _summaryRow(ShapedFont font, String a, String b, String c, String d) =>
    pw.TableRow(children: [
      _cell(_boldPdfFont, a, fill: const PdfColor.fromInt(0xFFE8D8C9)),
      _cell(_boldPdfFont, b, center: true),
      _cell(_boldPdfFont, c, fill: const PdfColor.fromInt(0xFFE8D8C9)),
      _cell(_boldPdfFont, d, center: true),
    ]);

  pw.Widget _cell(ShapedFont font, String value, {bool center = false, PdfColor? fill}) =>
    pw.Container(
      color: fill,
      alignment: center ? pw.Alignment.center : pw.Alignment.centerRight,
      padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 7),
      child: ShapedText(value, style: ShapedTextStyle(font: font, fontSize: 9,
        color: _ink, direction: ShapedTextDirection.rightToLeft,
        align: center ? ShapedTextAlign.center : ShapedTextAlign.start)));

  pw.Widget _signature(ShapedFont font, String title, Uint8List? signature) => pw.Container(
    width: 150, height: 76, alignment: pw.Alignment.topCenter,
    child: pw.Column(children: [
      _pdfText(title, size: 10, bold: true),
      pw.SizedBox(height: 3),
      if (signature != null)
        pw.SizedBox(height: 42, child: pw.Image(pw.MemoryImage(signature), fit: pw.BoxFit.contain))
      else
        pw.SizedBox(height: 42),
      pw.Container(height: .5, color: PdfColors.grey500),
    ]));

  Future<void> _openSignaturePad() async {
    var points = <Offset?>[];
    final result = await showDialog<Uint8List>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => StatefulBuilder(builder: (ctx, setPadState) => AlertDialog(
        title: const Text('امضای تنخواه‌دار'),
        content: SizedBox(
          width: 340, height: 190,
          child: Column(children: [
            const Text('با انگشت داخل کادر امضا کنید.', style: TextStyle(fontSize: 12)),
            const SizedBox(height: 8),
            Expanded(child: Container(
              decoration: BoxDecoration(color: Colors.white, border: Border.all(color: Colors.black26), borderRadius: BorderRadius.circular(10)),
              child: ClipRRect(borderRadius: BorderRadius.circular(10),
                child: GestureDetector(
                  onPanStart: (d) => setPadState(() => points = [...points, d.localPosition]),
                  onPanUpdate: (d) => setPadState(() => points = [...points, d.localPosition]),
                  onPanEnd: (_) => setPadState(() => points = [...points, null]),
                  child: CustomPaint(painter: _SignaturePainter(points), child: const SizedBox.expand()),
                )),
            )),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => setPadState(() => points = []), child: const Text('پاک کردن')),
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('انصراف')),
          FilledButton(onPressed: points.whereType<Offset>().length < 2 ? null : () async {
            final recorder = ui.PictureRecorder();
            const size = Size(900, 420);
            final canvas = Canvas(recorder);
            canvas.scale(size.width / 340, size.height / 150);
            _SignaturePainter(points).paint(canvas, const Size(340, 150));
            final picture = recorder.endRecording();
            final image = await picture.toImage(size.width.toInt(), size.height.toInt());
            final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
            image.dispose();
            if (bytes != null && ctx.mounted) Navigator.pop(ctx, bytes.buffer.asUint8List());
          }, child: const Text('ثبت امضا')),
        ],
      )),
    );
    if (result != null && mounted) setState(() => _signaturePng = result);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('پیش‌نمایش چاپ گزارش')),
    body: Column(children: [
      Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
        child: Row(children: [
          const Text('اندازه کاغذ: ', style: TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(width: 10),
          Expanded(child: SegmentedButton<PdfPageFormat>(
            segments: const [
              ButtonSegment(value: PdfPageFormat.a4, label: Text('A4')),
              ButtonSegment(value: PdfPageFormat.a5, label: Text('A5')),
            ],
            selected: {_selectedFormat},
            onSelectionChanged: (v) => setState(() => _selectedFormat = v.first),
          )),
        ])),
      Padding(padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 5),
        child: Row(children: [
          Expanded(child: OutlinedButton.icon(
            onPressed: _openSignaturePad,
            icon: const Icon(Icons.draw_outlined),
            label: Text(_signaturePng == null ? 'افزودن امضا با انگشت' : 'تغییر امضا'),
          )),
          if (_signaturePng != null) ...[
            const SizedBox(width: 8),
            IconButton(tooltip: 'حذف امضا', onPressed: () => setState(() => _signaturePng = null),
              icon: const Icon(Icons.delete_outline)),
          ],
        ])),
      const Padding(padding: EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        child: Text('از نوار پیش‌نمایش می‌توان PDF را به اشتراک گذاشت یا چاپ کرد.',
          style: TextStyle(fontSize: 12, color: Colors.black54))),
      Expanded(child: PdfPreview(
        key: ValueKey(_selectedFormat),
        build: (format) => _makePdf(_selectedFormat),
        initialPageFormat: _selectedFormat,
        pageFormats: {'A4': PdfPageFormat.a4, 'A5': PdfPageFormat.a5},
        canChangePageFormat: false,
        canChangeOrientation: false,
        allowPrinting: true,
        allowSharing: true,
        pdfFileName: 'گزارش تنخواه ${_persianDigits(widget.report['period_number'].toString())}.pdf',
        loadingWidget: const Center(child: CircularProgressIndicator()),
      )),
    ]),
  );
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
    final match = RegExp(r'^([0-9]{4})/([0-9]{1,2})/([0-9]{1,2})$')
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



String _formatRialArchive(int value) {
  final digits = value.abs().toString().replaceAllMapped(
    RegExp(r'(\d)(?=(\d{3})+(?!\d))'), (m) => '${m[1]},');
  return _persianDigits('${value < 0 ? '−' : ''}$digits');
}

class ReportsPage extends StatefulWidget {
  const ReportsPage({super.key});
  @override
  State<ReportsPage> createState() => _ReportsPageState();
}

class _ReportsPageState extends State<ReportsPage> {
  late Future<List<Map<String, Object?>>> _future;

  @override
  void initState() {
    super.initState();
    _future = AppDatabase.instance.pettyCashPeriodHistory();
  }

  Future<void> _openPrint(Map<String, Object?> period) async {
    try {
      final report = await AppDatabase.instance.pettyCashPeriodDetails(
        (period['id'] as num).toInt(),
      );
      if (!mounted) return;
      await Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => PeriodPrintPreviewPage(report: report),
      ));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('گزارش آماده نشد: $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('گزارش‌ها')),
    body: FutureBuilder<List<Map<String, Object?>>>(
      future: _future,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Center(child: Text('خطا در دریافت گزارش‌ها: ${snapshot.error}'));
        }
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        final periods = snapshot.data!;
        if (periods.isEmpty) {
          return const Center(child: Text('برای تهیه گزارش، ابتدا یک تنخواه ثبت کنید.'));
        }
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Container(
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  begin: Alignment.topRight,
                  end: Alignment.bottomLeft,
                  colors: [Color(0xFF34464A), Color(0xFF65776B)],
                ),
                borderRadius: BorderRadius.circular(22),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('مرکز گزارش‌های مالی', style: TextStyle(color: Colors.white70)),
                  const SizedBox(height: 6),
                  Text('${_persianDigits(periods.length.toString())} دوره ثبت‌شده',
                    style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 4),
                  const Text('گزارش هر دوره را مشاهده کنید یا نسخه PDF آن را برای چاپ و امضا آماده کنید.',
                    style: TextStyle(color: Colors.white70, fontSize: 12)),
                ],
              ),
            ),
            const SizedBox(height: 12),
            for (final p in periods)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(children: [
                        const Icon(Icons.assessment_outlined, color: Color(0xFFB56A45)),
                        const SizedBox(width: 8),
                        Expanded(child: Text(
                          'گزارش تنخواه شماره ${_persianDigits(p['period_number'].toString())}',
                          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
                        )),
                        Chip(
                          label: Text(p['status'] == 'open' ? 'فعال' : 'بسته‌شده'),
                          backgroundColor: p['status'] == 'open'
                            ? const Color(0xFFE0EFE5) : const Color(0xFFF3E2D7),
                        ),
                      ]),
                      const SizedBox(height: 8),
                      _summaryLine('جمع هزینه‌ها',
                        _formatRialArchive((p['expense_total_rial'] as num?)?.toInt() ?? 0)),
                      _summaryLine('مانده پایان / فعلی',
                        _formatRialArchive((p['closing_balance_rial'] as num?)?.toInt() ??
                          ((p['opening_balance_rial'] as num).toInt() +
                           (p['movement_net_rial'] as num).toInt()))),
                      const SizedBox(height: 10),
                      Row(children: [
                        Expanded(child: OutlinedButton.icon(
                          onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                            builder: (_) => PettyCashPeriodDetailPage(
                              periodId: (p['id'] as num).toInt(),
                            ),
                          )),
                          icon: const Icon(Icons.visibility_outlined),
                          label: const Text('مشاهده جزئیات'),
                        )),
                        const SizedBox(width: 8),
                        Expanded(child: FilledButton.icon(
                          onPressed: () => _openPrint(p),
                          icon: const Icon(Icons.print_outlined),
                          label: const Text('پیش‌نمایش چاپ'),
                        )),
                      ]),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    ),
  );
}

class PettyCashArchivePage extends StatefulWidget {
  const PettyCashArchivePage({super.key});
  @override
  State<PettyCashArchivePage> createState() => _PettyCashArchivePageState();
}

class _PettyCashArchivePageState extends State<PettyCashArchivePage> {
  late Future<List<Map<String, Object?>>> _future;
  @override
  void initState() { super.initState(); _future = AppDatabase.instance.pettyCashPeriodHistory(); }

  String _date(Object? value) {
    if (value == null) return '—';
    final d = Jalali.fromDateTime(DateTime.parse(value.toString()));
    return _persianDigits('${d.year}/${d.month.toString().padLeft(2,'0')}/${d.day.toString().padLeft(2,'0')}');
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('بایگانی تنخواه‌ها')),
    body: FutureBuilder<List<Map<String, Object?>>>(
      future: _future,
      builder: (context, snapshot) {
        if (snapshot.hasError) return Center(child: Text('خطا در دریافت سوابق: ${snapshot.error}'));
        if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
        final periods = snapshot.data!;
        if (periods.isEmpty) return const Center(child: Text('هنوز تنخواهی ثبت نشده است.'));
        return ListView(padding: const EdgeInsets.all(16), children: [
          Container(padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              gradient: const LinearGradient(begin: Alignment.topRight, end: Alignment.bottomLeft,
                colors: [Color(0xFF34464A), Color(0xFF65776B)]),
              borderRadius: BorderRadius.circular(22)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('تاریخچه مالی تراز', style: TextStyle(color: Colors.white70)),
              const SizedBox(height: 5),
              Text('${_persianDigits(periods.length.toString())} دوره تنخواه',
                style: const TextStyle(color: Colors.white, fontSize: 23, fontWeight: FontWeight.w800)),
              const SizedBox(height: 3),
              const Text('برای مشاهده جزئیات هر دوره، آن را انتخاب کنید.',
                style: TextStyle(color: Colors.white70, fontSize: 12)),
            ])),
          const SizedBox(height: 10),
          for (final p in periods)
            Card(child: InkWell(
              borderRadius: BorderRadius.circular(20),
              onTap: () => Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => PettyCashPeriodDetailPage(periodId: p['id'] as int))),
              child: Padding(padding: const EdgeInsets.all(16), child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Row(children: [
                    CircleAvatar(backgroundColor: (p['status']=='open') ? const Color(0xFFE0EFE5) : const Color(0xFFF3E2D7),
                      child: Icon((p['status']=='open') ? Icons.account_balance_wallet_outlined : Icons.archive_outlined,
                        color: (p['status']=='open') ? const Color(0xFF397653) : const Color(0xFFB56A45))),
                    const SizedBox(width: 10),
                    Expanded(child: Text('تنخواه شماره ${_persianDigits(p['period_number'].toString())}',
                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800))),
                    Container(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(color: p['status']=='open' ? const Color(0xFFE0EFE5) : const Color(0xFFF3E2D7),
                        borderRadius: BorderRadius.circular(30)),
                      child: Text(p['status']=='open' ? 'فعال' : 'بسته‌شده',
                        style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold,
                          color: p['status']=='open' ? const Color(0xFF397653) : const Color(0xFF9A593B)))),
                  ]),
                  const SizedBox(height: 12),
                  _summaryLine('شروع دوره', _date(p['opened_at'])),
                  _summaryLine('پایان دوره', _date(p['closed_at'])),
                  _summaryLine('هزینه‌شده', _formatRialArchive((p['expense_total_rial'] as num).toInt())),
                  _summaryLine('مانده پایان دوره', _formatRialArchive((p['closing_balance_rial'] as num?)?.toInt() ??
                    ((p['opening_balance_rial'] as num).toInt()+(p['movement_net_rial'] as num).toInt()))),
                  const Align(alignment: Alignment.centerLeft,
                    child: Icon(Icons.chevron_left, color: Color(0xFFB56A45))),
                ])),
            )),
        ]);
      }),
  );
}

class PettyCashPeriodDetailPage extends StatefulWidget {
  const PettyCashPeriodDetailPage({super.key, required this.periodId});
  final int periodId;
  @override
  State<PettyCashPeriodDetailPage> createState() => _PettyCashPeriodDetailPageState();
}

class _PettyCashPeriodDetailPageState extends State<PettyCashPeriodDetailPage> {
  late Future<Map<String, Object?>> _future;
  @override
  void initState() { super.initState(); _future = AppDatabase.instance.pettyCashPeriodDetails(widget.periodId); }

  void _reload() => setState(() => _future = AppDatabase.instance.pettyCashPeriodDetails(widget.periodId));

  Future<String?> _reasonDialog(String title) async {
    final controller = TextEditingController();
    final value = await showDialog<String>(context: context, builder: (ctx) => AlertDialog(
      title: Text(title),
      content: TextField(controller: controller, autofocus: true, maxLines: 2,
        decoration: const InputDecoration(labelText: 'دلیل اصلاح یا حذف')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('انصراف')),
        FilledButton(onPressed: () => Navigator.pop(ctx, controller.text.trim()), child: const Text('تأیید')),
      ],
    ));
    controller.dispose();
    return value;
  }

  Future<void> _editActive(Map<String,Object?> expense) async {
    final amount = TextEditingController(text: _formatRialArchive((expense['amount_rial'] as num).toInt()));
    final description = TextEditingController(text: expense['description']?.toString() ?? '');
    final reason = TextEditingController();
    final ok = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: Text('اصلاح سند ${expense['document_number']}'),
      content: SizedBox(width: 360, child: Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(controller: amount, keyboardType: TextInputType.number,
          decoration: const InputDecoration(labelText: 'مبلغ جدید (ریال)')),
        const SizedBox(height: 10),
        TextField(controller: description, decoration: const InputDecoration(labelText: 'شرح هزینه')),
        const SizedBox(height: 10),
        TextField(controller: reason, maxLines: 2, decoration: const InputDecoration(labelText: 'دلیل اصلاح')),
      ])),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx,false), child: const Text('انصراف')),
        FilledButton(onPressed: () => Navigator.pop(ctx,true), child: const Text('ذخیره اصلاحات')),
      ],
    ));
    if (ok != true) { amount.dispose(); description.dispose(); reason.dispose(); return; }
    try {
      final raw = _digitsOnly(amount.text);
      final newAmount = int.tryParse(raw);
      if (newAmount == null) throw StateError('مبلغ جدید را درست وارد کنید.');
      await AppDatabase.instance.updateActiveExpense(
        expenseId: (expense['id'] as num).toInt(),
        categoryId: (expense['category_id'] as num).toInt(),
        amountRial: newAmount,
        expenseDate: DateTime.parse(expense['expense_date'].toString()),
        description: description.text,
        payee: expense['payee']?.toString(),
        invoiceNumber: expense['invoice_number']?.toString(),
        reason: reason.text,
      );
      _reload();
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('اصلاح هزینه ثبت شد.')));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('اصلاح انجام نشد: $e')));
    } finally { amount.dispose(); description.dispose(); reason.dispose(); }
  }

  Future<void> _deleteActive(Map<String,Object?> expense) async {
    final reason = await _reasonDialog('حذف سند ${expense['document_number']}');
    if (reason == null || reason.isEmpty) return;
    try {
      await AppDatabase.instance.deleteActiveExpense(
        expenseId: (expense['id'] as num).toInt(), reason: reason);
      _reload();
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('سند حذف و اثر مالی آن برگشت داده شد.')));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('حذف انجام نشد: $e')));
    }
  }

  Future<void> _correctClosed(Map<String,Object?> expense) async {
    final sourcePeriodId = (expense['period_id'] as num).toInt();
    final priorVouchers = await AppDatabase.instance.correctionVouchersForPeriod(sourcePeriodId, sourcePeriod: true);
    final expenseId = (expense['id'] as num).toInt();
    final priorForExpense = priorVouchers.where((v) => (v['expense_id'] as num).toInt() == expenseId).toList();
    final previousCorrectedAmount = priorForExpense.isEmpty
        ? (expense['amount_rial'] as num).toInt()
        : (priorForExpense.last['corrected_amount_rial'] as num).toInt();
    final activePeriod = await AppDatabase.instance.currentPettyCashPeriod();
    if (activePeriod == null) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('برای اعمال اثر مالی، ابتدا تنخواه فعال بعدی را صادر کنید.')));
      return;
    }
    final activePeriodId = (activePeriod['id'] as num).toInt();
    final activePeriodNumber = _persianDigits(activePeriod['period_number'].toString());
    final amount = TextEditingController(text: _formatRialArchive(previousCorrectedAmount));
    final reason = TextEditingController();
    final ok = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: Text('سند اصلاحی ${expense['document_number']}'),
      content: SizedBox(width: 340, child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text('مبلغ صحیح را وارد کنید. گزارش تنخواه قبلی ثابت می‌ماند؛ اختلاف در تنخواه فعال شماره $activePeriodNumber اعمال و در گزارش همان دوره درج می‌شود.'),
        const SizedBox(height: 10),
        TextField(controller: amount, keyboardType: TextInputType.number,
          inputFormatters: [_AmountInputFormatter()],
          decoration: const InputDecoration(labelText: 'مبلغ صحیح (ریال)')),
        const SizedBox(height: 10),
        TextField(controller: reason, maxLines: 2, decoration: const InputDecoration(labelText: 'دلیل سند اصلاحی')),
      ])),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx,false), child: const Text('انصراف')),
        FilledButton(onPressed: () => Navigator.pop(ctx,true), child: const Text('ثبت سند اصلاحی')),
      ],
    ));
    if (ok != true) { amount.dispose(); reason.dispose(); return; }
    try {
      final newAmount = int.tryParse(_digitsOnly(amount.text));
      if (newAmount == null) throw StateError('مبلغ صحیح را وارد کنید.');
      final voucherNumber = await AppDatabase.instance.correctClosedPeriodExpense(
        expenseId: expenseId,
        correctedAmountRial: newAmount, reason: reason.text);
      _reload();
      final difference = newAmount - previousCorrectedAmount;
      final differenceText = difference == 0
          ? 'بدون اختلاف مبلغ'
          : 'اختلاف: ${_formatRialArchive(difference.abs())} ریال (${difference > 0 ? 'افزایش هزینه' : 'کاهش هزینه'})';
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('سند اصلاحی شماره $voucherNumber ثبت شد. $differenceText. اثر مالی در تنخواه شماره $activePeriodNumber اعمال شد.'),
          action: SnackBarAction(label: 'مشاهده اثر', onPressed: () {
            Navigator.of(context).push(MaterialPageRoute(builder: (_) => PettyCashPeriodDetailPage(periodId: activePeriodId)));
          })));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('ثبت سند اصلاحی انجام نشد: $e')));
    } finally { amount.dispose(); reason.dispose(); }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('جزئیات تنخواه')),
    body: FutureBuilder<Map<String, Object?>>(
      future: _future,
      builder: (context, snapshot) {
        if (snapshot.hasError) return Center(child: Text('خطا: ${snapshot.error}'));
        if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
        final p = snapshot.data!;
        final expenses = (p['expenses'] as List).cast<Map<String,Object?>>();
        final closed = p['status']=='closed';
        return ListView(padding: const EdgeInsets.all(16), children: [
          Card(child: Padding(padding: const EdgeInsets.all(18), child: Column(children: [
            Text('تنخواه شماره ${_persianDigits(p['period_number'].toString())}',
              style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w900, color: Color(0xFFB56A45))),
            const SizedBox(height: 10),
            _summaryLine('مانده انتقالی', _formatRialArchive((p['carry_forward_rial'] as num?)?.toInt() ?? 0)),
            _summaryLine('شارژ جدید', _formatRialArchive((p['new_recharge_rial'] as num?)?.toInt() ?? 0)),
            _summaryLine('جمع هزینه‌ها', _formatRialArchive((p['expense_total_rial'] as num).toInt())),
            _summaryLine('مانده فعلی/نهایی', _formatRialArchive((p['closing_balance_rial'] as num?)?.toInt() ?? (p['current_balance_rial'] as num).toInt()), emphasize: true),
            _summaryLine('وضعیت', closed ? 'بسته‌شده' : 'فعال'),
          ]))),
          const Padding(padding: EdgeInsets.symmetric(vertical: 12),
            child: Text('ریز هزینه‌ها', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800))),
          if (expenses.isEmpty) const Card(child: Padding(padding: EdgeInsets.all(18), child: Text('برای این دوره هزینه‌ای ثبت نشده است.'))),
          for (var i=0;i<expenses.length;i++)
            Card(child: ListTile(
              leading: CircleAvatar(backgroundColor: const Color(0xFFF3E2D7),
                child: Text(_persianDigits((i+1).toString()), style: const TextStyle(color: Color(0xFF9A593B), fontWeight: FontWeight.bold))),
              title: Text(expenses[i]['description']?.toString() ?? 'بدون شرح', maxLines: 2, overflow: TextOverflow.ellipsis),
              subtitle: Text('${expenses[i]['category_name']}  •  ${_persianDigits(expenses[i]['expense_date'].toString().substring(0,10))}'),
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                Text('${_formatRialArchive((expenses[i]['amount_rial'] as num).toInt())} ریال',
                  style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12)),
                PopupMenuButton<String>(
                  tooltip: 'عملیات سند',
                  onSelected: (action) {
                    if (action == 'edit') _editActive(expenses[i]);
                    if (action == 'delete') _deleteActive(expenses[i]);
                    if (action == 'correct') _correctClosed(expenses[i]);
                  },
                  itemBuilder: (_) => closed
                    ? [const PopupMenuItem(value: 'correct', child: Text('ثبت سند اصلاحی'))]
                    : [
                        const PopupMenuItem(value: 'edit', child: Text('اصلاح هزینه')),
                        const PopupMenuItem(value: 'delete', child: Text('حذف هزینه')),
                      ],
                ),
              ]),
            )),
          if ((p['correction_vouchers'] as List? ?? []).isNotEmpty) ...[
            const Padding(padding: EdgeInsets.only(top: 18, bottom: 8),
              child: Text('سندهای اصلاحی صادرشده برای این تنخواه',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800))),
            for (final v in (p['correction_vouchers'] as List).cast<Map<String,Object?>>())
              Card(color: const Color(0xFFFFF8F1), child: Padding(
                padding: const EdgeInsets.all(14), child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Text('سند اصلاحی ${v['voucher_number']}',
                      style: const TextStyle(fontWeight: FontWeight.w900, color: Color(0xFF9A593B))),
                    Text('مرجع: ${v['original_document_number']}  •  تنخواه اثر: ${_persianDigits(v['effect_period_number'].toString())}'),
                    _summaryLine('مبلغ قبلی', _formatRialArchive((v['original_amount_rial'] as num).toInt())),
                    _summaryLine('مبلغ اصلاح‌شده', _formatRialArchive((v['corrected_amount_rial'] as num).toInt())),
                    _summaryLine('اختلاف', _formatRialArchive((v['difference_rial'] as num).toInt()), emphasize: true),
                    Text('دلیل: ${v['reason']}', style: const TextStyle(fontSize: 12, color: Colors.black54)),
                  ]))),
          ],
          if ((p['effect_correction_vouchers'] as List? ?? []).isNotEmpty) ...[
            const Padding(padding: EdgeInsets.only(top: 18, bottom: 8),
              child: Text('اصلاحات مالی اثرگذار بر این تنخواه',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800))),
            for (final v in (p['effect_correction_vouchers'] as List).cast<Map<String,Object?>>())
              Card(child: Padding(padding: const EdgeInsets.all(14), child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Text('سند ${v['voucher_number']}  •  مرجع ${v['original_document_number']}  •  از تنخواه ${_persianDigits(v['source_period_number'].toString())}',
                    style: const TextStyle(fontWeight: FontWeight.w800)),
                  _summaryLine('مبلغ قبلی', _formatRialArchive((v['original_amount_rial'] as num).toInt())),
                  _summaryLine('مبلغ صحیح', _formatRialArchive((v['corrected_amount_rial'] as num).toInt())),
                  _summaryLine('اثر بر موجودی', _formatRialArchive(-((v['difference_rial'] as num).toInt())), emphasize: true),
                  Text('دلیل: ${v['reason']}', style: const TextStyle(fontSize: 12, color: Colors.black54)),
                ]))),
          ],
        ]);
      }),
  );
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
  const _DashboardData({required this.balanceRial, required this.categoryCount, required this.thresholdRial, this.activePeriod});
  final int balanceRial, categoryCount, thresholdRial;
  final Map<String, Object?>? activePeriod;
}

Widget _summaryLine(String label, String value, {bool emphasize = false}) => Padding(
  padding: const EdgeInsets.symmetric(vertical: 5),
  child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
    Text(label, style: TextStyle(fontWeight: emphasize ? FontWeight.w800 : FontWeight.normal)),
    Text('$value ریال', style: TextStyle(fontWeight: FontWeight.w800,
      color: emphasize ? Colors.green.shade700 : const Color(0xFF34464A))),
  ]),
);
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

class _SignaturePainter extends CustomPainter {
  final List<Offset?> points;
  const _SignaturePainter(this.points);
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = const Color(0xFF172B55)..strokeWidth = 3.2
      ..strokeCap = StrokeCap.round..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    for (var i = 0; i < points.length - 1; i++) {
      final a = points[i], b = points[i + 1];
      if (a != null && b != null) canvas.drawLine(a, b, paint);
    }
  }
  @override
  bool shouldRepaint(covariant _SignaturePainter oldDelegate) => oldDelegate.points != points;
}
).hasMatch(pin)) { setState(() => _error = 'رمز باید دقیقاً ۶ رقم باشد.'); return; }
    if (_setup && pin != _confirm.text.trim()) { setState(() => _error = 'تکرار رمز با رمز اول یکسان نیست.'); return; }
    setState(() { _busy = true; _error = null; });
    try {
      if (_setup) { await TarazPinService.setPin(pin); }
      else if (!await TarazPinService.verify(pin)) {
        setState(() { _busy = false; _error = 'رمز ورود صحیح نیست.'; }); return;
      }
      if (mounted) setState(() { _busy = false; _unlocked = true; });
    } catch (_) {
      if (mounted) setState(() { _busy = false; _error = 'ذخیره امن رمز انجام نشد؛ دوباره تلاش کنید.'; });
    }
  }
  @override
  void dispose() { _pin.dispose(); _confirm.dispose(); super.dispose(); }
  @override
  Widget build(BuildContext context) {
    if (_unlocked) return const DashboardPage();
    if (_splash || _checking) {
      return Scaffold(body: Container(
        decoration: const BoxDecoration(gradient: LinearGradient(begin: Alignment.topRight, end: Alignment.bottomLeft,
          colors: [Color(0xFF263B38), Color(0xFF52645D)])),
        child: Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(width: 104, height: 104, decoration: BoxDecoration(color: const Color(0xFFFFFBF6),
            borderRadius: BorderRadius.circular(30), boxShadow: [BoxShadow(color: Colors.black26, blurRadius: 24, offset: Offset(0, 10))]),
            child: const Icon(Icons.account_balance_wallet_rounded, size: 58, color: Color(0xFFB56A45))),
          const SizedBox(height: 22),
          const Text('تــــراز', style: TextStyle(color: Colors.white, fontSize: 34, fontWeight: FontWeight.w900, letterSpacing: 2)),
          const SizedBox(height: 8),
          const Text('مدیریت هوشمند تنخواه', style: TextStyle(color: Color(0xFFEADBCB), fontSize: 14)),
          const SizedBox(height: 28),
          const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFFE7B77B))),
        ]))));
    }
    return Scaffold(body: Container(
      decoration: const BoxDecoration(gradient: LinearGradient(begin: Alignment.topRight, end: Alignment.bottomLeft,
        colors: [Color(0xFFF7F3EE), Color(0xFFEDE3D8)])),
      child: Center(child: SingleChildScrollView(padding: const EdgeInsets.all(24),
        child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 380),
          child: Card(elevation: 4, child: Padding(padding: const EdgeInsets.all(24),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              const Icon(Icons.lock_rounded, size: 46, color: Color(0xFFB56A45)),
              const SizedBox(height: 12),
              Text(_setup ? 'تنظیم رمز ورود تراز' : 'خوش آمدید', textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w900, color: Color(0xFF263B38))),
              const SizedBox(height: 8),
              Text(_setup ? 'برای محافظت از اطلاعات مالی، یک رمز ۶ رقمی تعیین کنید.' : 'برای ورود، رمز ۶ رقمی خود را وارد کنید.',
                textAlign: TextAlign.center, style: const TextStyle(color: Colors.black54)),
              const SizedBox(height: 22),
              TextField(controller: _pin, autofocus: true, obscureText: true, keyboardType: TextInputType.number,
                maxLength: 6, textAlign: TextAlign.center, style: const TextStyle(fontSize: 22, letterSpacing: 12),
                decoration: const InputDecoration(labelText: 'رمز ۶ رقمی', counterText: '')),
              if (_setup) ...[
                const SizedBox(height: 10),
                TextField(controller: _confirm, obscureText: true, keyboardType: TextInputType.number, maxLength: 6,
                  textAlign: TextAlign.center, style: const TextStyle(fontSize: 22, letterSpacing: 12),
                  decoration: const InputDecoration(labelText: 'تکرار رمز', counterText: '')),
              ],
              if (_error != null) Padding(padding: const EdgeInsets.only(top: 8),
                child: Text(_error!, textAlign: TextAlign.center, style: const TextStyle(color: Colors.red))),
              const SizedBox(height: 18),
              FilledButton(onPressed: _busy ? null : _submit,
                style: FilledButton.styleFrom(backgroundColor: const Color(0xFF344C46), padding: const EdgeInsets.symmetric(vertical: 14)),
                child: Text(_busy ? 'لطفاً صبر کنید...' : (_setup ? 'ثبت رمز و ورود' : 'ورود به تراز'))),
              if (_setup) const Padding(padding: EdgeInsets.only(top: 12),
                child: Text('رمز را در جای امن نگه دارید؛ بازیابی آن بدون رمز امکان‌پذیر نیست.',
                  textAlign: TextAlign.center, style: TextStyle(fontSize: 11, color: Colors.black54))),
            ]))))),
    ));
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
    final active = await db.currentPettyCashPeriod();
    final periodSummary = active == null ? null : await db.activePeriodSummary();
    return _DashboardData(balanceRial: values[0], categoryCount: values[1],
      thresholdRial: values[2], activePeriod: periodSummary);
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
    final current = await db.currentPettyCashPeriod();
    final previous = await db.previousPettyCashPeriod();
    final numberController = TextEditingController();
    String? errorText;
    bool busy = false;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(builder: (context, setDialogState) {
        Future<void> submitFirstNumber() async {
          setDialogState(() { busy = true; errorText = null; });
          try {
            final number = int.tryParse(_digitsOnly(numberController.text));
            if (number == null || number < 1) {
              throw StateError('شماره اولین تنخواه را درست وارد کنید.');
            }
            await db.initializeFirstPettyCashPeriod(number);
            if (dialogContext.mounted) Navigator.pop(dialogContext);
          } catch (e) {
            setDialogState(() {
              busy = false;
              errorText = e.toString().replaceFirst('Bad state: ', '');
            });
          }
        }

        return AlertDialog(
          title: const Text('شماره تنخواه'),
          content: SizedBox(width: 340, child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (current != null) ...[
                Text('شماره تنخواه فعال: ${_persianDigits(current['period_number'] as String)}',
                  style: const TextStyle(fontWeight: FontWeight.w800, color: Color(0xFFB56A45))),
                const SizedBox(height: 8),
                const Text('شماره تنخواه فقط شناسه دوره است و مبلغ شارژ از بخش «شارژ تنخواه» ثبت می‌شود.'),
              ] else if (previous != null) ...[
                Text('آخرین شماره صادرشده: ${_persianDigits(previous['period_number'] as String)}'),
                Text('شماره بعدی به‌صورت خودکار ${_persianDigits(((int.tryParse(previous['period_number'] as String) ?? 0) + 1).toString())} خواهد بود.'),
                const SizedBox(height: 8),
                const Text('برای شروع دوره بعد، از گزینه «شارژ تنخواه» استفاده کنید.'),
              ] else ...[
                const Text('شماره اولین تنخواه را یک‌بار وارد کنید؛ شماره دوره‌های بعدی خودکار و به‌ترتیب صادر می‌شوند.'),
                const SizedBox(height: 12),
                TextField(controller: numberController, keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'شماره اولین تنخواه', hintText: 'مثلاً ۱۴۰۵۳۳')),
              ],
              if (errorText != null) ...[
                const SizedBox(height: 8),
                Text(errorText!, style: const TextStyle(color: Colors.red)),
              ],
            ],
          )),
          actions: [
            TextButton(onPressed: busy ? null : () => Navigator.pop(dialogContext),
              child: const Text('بستن')),
            if (current == null && previous == null)
              FilledButton(onPressed: busy ? null : submitFirstNumber,
                child: Text(busy ? 'در حال ثبت...' : 'ثبت شماره')),
          ],
        );
      }),
    );
    numberController.dispose();
    if (mounted) setState(() => _dashboardFuture = _loadDashboard());
  }

  Future<void> _chargePettyCash() async {
    final db = AppDatabase.instance;
    final current = await db.currentPettyCashPeriod();
    final previous = await db.previousPettyCashPeriod();
    if (current != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('برای شارژ دوره بعد، ابتدا تنخواه فعال را ببندید.')));
      return;
    }
    if (previous == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('ابتدا از بخش «شماره تنخواه» شماره اولین دوره را ثبت کنید.')));
      return;
    }

    final carry = (previous['closing_balance_rial'] as num?)?.toInt() ?? 0;
    final configuredTarget = await db.settingAsInt('initial_fund_rial');
    final target = configuredTarget > 0 ? configuredTarget : 150000000;
    final suggestedRecharge = (target - carry).clamp(0, target).toInt();
    final rechargeController = TextEditingController(
      text: _formatGroupedAmount(suggestedRecharge.toString()));
    String? errorText;
    bool busy = false;

    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(builder: (context, setDialogState) {
        Future<void> submit() async {
          setDialogState(() { busy = true; errorText = null; });
          try {
            final recharge = int.tryParse(_digitsOnly(rechargeController.text));
            if (recharge == null || recharge < 0) {
              throw StateError('مبلغ شارژ را درست وارد کنید.');
            }
            await db.startNextPettyCashPeriod(newRechargeRial: recharge);
            if (dialogContext.mounted) Navigator.pop(dialogContext);
          } catch (e) {
            setDialogState(() {
              busy = false;
              errorText = e.toString().replaceFirst('Bad state: ', '');
            });
          }
        }

        return AlertDialog(
          title: const Text('شارژ و صدور تنخواه بعدی'),
          content: SizedBox(width: 340, child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('تنخواه قبلی: شماره ${_persianDigits(previous['period_number'] as String)}'),
              const SizedBox(height: 8),
              _summaryLine('مانده انتقالی', _formatRial(carry)),
              _summaryLine('سقف موجودی تنخواه', _formatRial(target)),
              const Divider(),
              _summaryLine('شارژ پیشنهادی تا تکمیل سقف', _formatRial(suggestedRecharge), emphasize: true),
              const SizedBox(height: 12),
              TextField(
                controller: rechargeController,
                keyboardType: TextInputType.number,
                inputFormatters: [_AmountInputFormatter()],
                decoration: const InputDecoration(
                  labelText: 'مبلغ شارژ جدید (ریال)',
                  helperText: 'مبلغ به‌صورت خودکار تا سقف تنخواه محاسبه شده؛ در صورت نیاز قابل ویرایش است.',
                ),
              ),
              const SizedBox(height: 8),
              Text('موجودی دوره جدید: ${_formatRial(carry)} + مبلغ شارژ',
                style: const TextStyle(fontSize: 12, color: Colors.black54)),
              if (errorText != null) ...[
                const SizedBox(height: 8),
                Text(errorText!, style: const TextStyle(color: Colors.red)),
              ],
            ],
          )),
          actions: [
            TextButton(onPressed: busy ? null : () => Navigator.pop(dialogContext),
              child: const Text('انصراف')),
            FilledButton(onPressed: busy ? null : submit,
              child: Text(busy ? 'در حال ثبت...' : 'ثبت شارژ و صدور')),
          ],
        );
      }),
    );
    rechargeController.dispose();
    if (mounted) setState(() => _dashboardFuture = _loadDashboard());
  }

  Future<void> _closePettyCashPeriod() async {
    final db = AppDatabase.instance;
    Map<String, Object?> report;
    try {
      report = await db.periodClosePreview();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
      return;
    }
    final confirmed = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('بستن تنخواه'),
      content: const Text('پس از بستن، ثبت هزینه جدید در این تنخواه متوقف می‌شود. گزارش نهایی آماده پیش‌نمایش و چاپ خواهد بود. ادامه می‌دهید؟'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('انصراف')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true),
          style: FilledButton.styleFrom(backgroundColor: const Color(0xFFB56A45)),
          child: const Text('بستن تنخواه')),
      ],
    ));
    if (confirmed != true) return;
    try {
      await db.closeCurrentPettyCashPeriod();
      if (mounted) setState(() => _dashboardFuture = _loadDashboard());
      // Reload the finalized record so the PDF uses the real closing timestamp
      // and the exact saved closing balance, not the pre-close preview snapshot.
      final finalizedReport = await db.pettyCashPeriodDetails((report['id'] as num).toInt());
      await _printClosedPeriod(finalizedReport);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('بستن تنخواه انجام نشد: $e')));
    }
  }

  Future<void> _printClosedPeriod(Map<String, Object?> report) async {
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => PeriodPrintPreviewPage(report: report),
    ));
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
        actions: [IconButton(tooltip: 'پشتیبان‌گیری و بازیابی',
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => const BackupRestorePage())),
          icon: const Icon(Icons.backup_outlined))]),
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
            if (data.activePeriod != null) ...[
              const SizedBox(height: 14),
              Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                    const Text('تنخواه فعال', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
                    const Chip(label: Text('فعال', style: TextStyle(color: Colors.green))),
                  ]),
                  Text(_persianDigits(data.activePeriod!['period_number'] as String),
                    style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w900, color: Color(0xFFB56A45))),
                  const Divider(),
                  if (data.activePeriod!['previous_period_number'] != null)
                    _summaryLine('هزینه تنخواه قبلی (${_persianDigits(data.activePeriod!['previous_period_number'].toString())})',
                      _formatRial((data.activePeriod!['previous_expense_total_rial'] as num?)?.toInt() ?? 0)),
                  _summaryLine('مانده انتقالی', _formatRial((data.activePeriod!['carry_forward_rial'] as num?)?.toInt() ?? 0)),
                  _summaryLine('شارژ جدید / دریافتی', _formatRial((data.activePeriod!['new_recharge_rial'] as num?)?.toInt() ?? 0)),
                  _summaryLine('هزینه‌شده در این تنخواه', _formatRial((data.activePeriod!['expense_total_rial'] as num?)?.toInt() ?? 0)),
                  const Divider(),
                  _summaryLine('مانده فعلی', _formatRial((data.activePeriod!['current_balance_rial'] as num?)?.toInt() ?? 0), emphasize: true),
                ]))),
            ],
            const SizedBox(height: 18),
            Row(children: [
              Expanded(child: _ActionTile(icon: Icons.add_circle_outline, title: 'ثبت هزینه',
                subtitle: 'ثبت سند جدید', onTap: _openExpenseForm)),
              const SizedBox(width: 12),
              Expanded(child: _ActionTile(icon: Icons.account_balance_wallet_outlined,
                title: 'شارژ تنخواه', subtitle: 'تکمیل موجودی تا سقف تعیین‌شده', onTap: _chargePettyCash)),
            ]),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(child: _ActionTile(icon: Icons.receipt_long_outlined, title: 'گزارش‌ها',
                subtitle: 'مشاهده و چاپ گزارش دوره‌ها', onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ReportsPage())))),
              const SizedBox(width: 12),
              Expanded(child: _ActionTile(icon: Icons.format_list_numbered, title: 'شماره تنخواه',
                subtitle: 'تنظیم و صدور خودکار', onTap: _managePettyCashNumber)),
            ]),
            const SizedBox(height: 12),
            _ActionTile(icon: Icons.inventory_2_outlined, title: 'بایگانی تنخواه‌ها',
              subtitle: 'مشاهده سوابق و گزارش دوره‌های قبلی',
              onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PettyCashArchivePage()))),
            const SizedBox(height: 12),
            _ActionTile(icon: Icons.lock_outline, title: 'بستن تنخواه', subtitle: 'توقف ثبت هزینه و گزارش چاپی', onTap: _closePettyCashPeriod),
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


// Branded print preview for the official Taraz petty-cash settlement report.
class PeriodPrintPreviewPage extends StatefulWidget {
  final Map<String, Object?> report;
  const PeriodPrintPreviewPage({super.key, required this.report});

  @override
  State<PeriodPrintPreviewPage> createState() => _PeriodPrintPreviewPageState();
}

class _PeriodPrintPreviewPageState extends State<PeriodPrintPreviewPage> {
  PdfPageFormat _selectedFormat = PdfPageFormat.a4;
  Uint8List? _signaturePng;
  static const _ink = PdfColor.fromInt(0xFF263B38);
  static const _copper = PdfColor.fromInt(0xFFB56A45);
  static const _pale = PdfColor.fromInt(0xFFF4EEE7);
  late ShapedFont _regularPdfFont;
  late ShapedFont _boldPdfFont;

  pw.Widget _pdfText(String value, {double size = 8, bool bold = false, PdfColor? color, ShapedTextAlign align = ShapedTextAlign.start}) =>
      ShapedText(value, style: ShapedTextStyle(
        font: bold ? _boldPdfFont : _regularPdfFont,
        fontSize: size, color: color ?? _ink,
        direction: ShapedTextDirection.rightToLeft, align: align,
      ));

  String _rial(Object? value) {
    final n = (value as num?)?.toInt() ?? 0;
    final grouped = n.abs().toString().replaceAllMapped(
      RegExp(r'\B(?=(\d{3})+(?!\d))'), (m) => '٬');
    return _persianDigits('${n < 0 ? '−' : ''}$grouped');
  }

  String _date(Object? value) {
    if (value == null) return '—';
    final d = Jalali.fromDateTime(DateTime.parse(value.toString()));
    return _persianDigits('${d.year}/${d.month.toString().padLeft(2, '0')}/${d.day.toString().padLeft(2, '0')}');
  }

  Future<Uint8List> _makePdf(PdfPageFormat format) async {
    final regularData = await rootBundle.load('fonts/Vazirmatn-Regular.ttf');
    final boldData = await rootBundle.load('fonts/Vazirmatn-Bold.ttf');
    _regularPdfFont = ShapedFont.fromBytes(regularData.buffer.asUint8List(regularData.offsetInBytes, regularData.lengthInBytes), name: 'Vazirmatn Regular');
    _boldPdfFont = ShapedFont.fromBytes(boldData.buffer.asUint8List(boldData.offsetInBytes, boldData.lengthInBytes), name: 'Vazirmatn Bold');
    final pdf = pw.Document();
    final report = widget.report;
    final expenses = (report['expenses'] as List).cast<Map<String, Object?>>();
    final corrections = (report['effect_correction_vouchers'] as List? ?? [])
        .cast<Map<String, Object?>>();
    final groupedExpenses = <String, Map<String, int>>{};
    for (final expense in expenses) {
      final category = expense['category_name']?.toString() ?? 'سایر';
      final group = groupedExpenses.putIfAbsent(category, () => {'count': 0, 'total': 0});
      group['count'] = group['count']! + 1;
      group['total'] = group['total']! + (expense['amount_rial'] as num).toInt();
    }
    final expenseGroups = groupedExpenses.entries.toList();
    final number = _persianDigits(report['period_number'].toString());
    final carry = (report['carry_forward_rial'] as num?)?.toInt() ?? 0;
    final received = (report['new_recharge_rial'] as num?)?.toInt() ?? 0;
    final total = (report['expense_total_rial'] as num?)?.toInt() ?? 0;
    final correctionNet = corrections.fold<int>(0, (sum, v) => sum + ((v['difference_rial'] as num?)?.toInt() ?? 0));
    final closing = (report['closing_balance_rial'] as num?)?.toInt() ??
        (report['current_balance_rial'] as num?)?.toInt() ?? 0;
    final opening = (report['opening_balance_rial'] as num?)?.toInt() ?? carry;
    pdf.addPage(pw.MultiPage(
      pageFormat: format,
      textDirection: pw.TextDirection.rtl,
      margin: const pw.EdgeInsets.fromLTRB(30, 34, 30, 38),
      header: (ctx) => pw.Container(
        padding: const pw.EdgeInsets.only(bottom: 9),
        decoration: const pw.BoxDecoration(
          border: pw.Border(bottom: pw.BorderSide(color: _copper, width: 1.4))),
        child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.center, children: [
          _pdfText('تنخواه نشر ماهی', size: 21, bold: true, color: _ink, align: ShapedTextAlign.center),
        ])),
      footer: (ctx) => pw.Container(
        alignment: pw.Alignment.center,
        padding: const pw.EdgeInsets.only(top: 8),
        decoration: const pw.BoxDecoration(
          border: pw.Border(top: pw.BorderSide(color: PdfColors.grey300))),
        child: _pdfText('صفحه ${_persianDigits(ctx.pageNumber.toString())} از ${_persianDigits(ctx.pagesCount.toString())}', size: 9, color: PdfColors.grey800, align: ShapedTextAlign.center)),
      build: (ctx) => [
        pw.SizedBox(height: 12),
        pw.Container(
          padding: const pw.EdgeInsets.all(10),
          decoration: pw.BoxDecoration(
            color: _pale, borderRadius: pw.BorderRadius.circular(7),
            border: pw.Border.all(color: PdfColors.grey300)),
          child: pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
            pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
              _pdfText('کد تنخواه', size: 9, color: PdfColors.grey800),
              _pdfText(number, size: 13, bold: true),
            ]),
            pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
              _pdfText('تاریخ دریافت / شروع تنخواه', size: 9, color: PdfColors.grey800),
              _pdfText(_date(report['opened_at']), size: 10, bold: true),
              pw.SizedBox(height: 3),
              _pdfText('تاریخ بستن تنخواه', size: 9, color: PdfColors.grey800),
              _pdfText(_date(report['closed_at']), size: 10, bold: true),
            ]),
          ])),
        pw.SizedBox(height: 10),
        pw.Table(
          border: pw.TableBorder.all(color: PdfColors.grey300, width: .6),
          columnWidths: {
            0: const pw.FlexColumnWidth(1.05), 1: const pw.FlexColumnWidth(1.1),
            2: const pw.FlexColumnWidth(1.15), 3: const pw.FlexColumnWidth(1.15),
          },
          children: [
            _summaryRow(_regularPdfFont, 'مانده تنخواه قبل', _rial(carry), 'دریافتی این تنخواه', _rial(received)),
            _summaryRow(_regularPdfFont, 'موجودی این تنخواه', _rial(opening + received), 'جمع هزینه‌ها', _rial(total)),
            _summaryRow(_regularPdfFont, 'مانده صندوق در تاریخ ${_date(report['closed_at'])}', _rial(closing), 'تعداد اسناد', _persianDigits(expenses.length.toString())),
          ]),
        pw.SizedBox(height: 14),
        _pdfText('ریز هزینه‌ها', size: 13, bold: true, color: _copper),
        pw.SizedBox(height: 6),
        pw.Table(
          border: pw.TableBorder.all(color: PdfColors.grey300, width: .5),
          // PDF tables keep physical column order independent of RTL text direction.
          // Reverse the cells so the row-number column is physically on the RIGHT.
          columnWidths: {
            0: const pw.FlexColumnWidth(1.5),
            1: const pw.FlexColumnWidth(1.0),
            2: const pw.FlexColumnWidth(2.0),
            3: const pw.FixedColumnWidth(28),
          },
          children: [
            pw.TableRow(repeat: true, decoration: const pw.BoxDecoration(color: _ink),
              children: ['جمع هزینه‌ها (ریال)', 'تعداد فاکتور', 'نوع هزینه', 'ردیف'].map((v) =>
                pw.Padding(padding: const pw.EdgeInsets.all(6),
                  child: _pdfText(v, size: 9, bold: true, color: PdfColors.white, align: ShapedTextAlign.center))).toList()),
            ...expenseGroups.asMap().entries.map((entry) => pw.TableRow(
              decoration: pw.BoxDecoration(color: entry.key.isEven ? PdfColors.white : const PdfColor.fromInt(0xFFFAF6F1)),
              children: [
              _cell(_boldPdfFont, _rial(entry.value.value['total']), center: true),
              _cell(_boldPdfFont, _persianDigits(entry.value.value['count'].toString()), center: true),
              _cell(_boldPdfFont, entry.value.key),
              _cell(_boldPdfFont, _persianDigits((entry.key + 1).toString()), center: true),
            ])),
            if (corrections.isNotEmpty)
              pw.TableRow(decoration: const pw.BoxDecoration(color: PdfColor.fromInt(0xFFFFF1E6)), children: [
                _cell(_boldPdfFont, _rial(correctionNet), center: true, fill: const PdfColor.fromInt(0xFFFFF1E6)),
                _cell(_boldPdfFont, '', center: true, fill: const PdfColor.fromInt(0xFFFFF1E6)),
                _cell(_boldPdfFont, 'خالص اثر اسناد اصلاحی', fill: const PdfColor.fromInt(0xFFFFF1E6)),
                _cell(_boldPdfFont, '', center: true, fill: const PdfColor.fromInt(0xFFFFF1E6)),
              ]),
            pw.TableRow(decoration: const pw.BoxDecoration(color: _pale), children: [
              _cell(_boldPdfFont, _rial(total), center: true, fill: _pale),
              _cell(_boldPdfFont, _persianDigits(expenses.length.toString()), center: true, fill: _pale),
              _cell(_boldPdfFont, 'جمع کل پس از اصلاحات', fill: _pale),
              _cell(_boldPdfFont, '', center: true, fill: _pale),
            ]),
          ]),
        if (corrections.isNotEmpty) ...[
          pw.SizedBox(height: 14),
          _pdfText('اسناد اصلاحی اثرگذار بر این تنخواه', size: 13, bold: true, color: _ink),
          pw.SizedBox(height: 6),
          pw.Table(
            border: pw.TableBorder.all(color: PdfColors.grey300, width: .5),
            columnWidths: {
              0: const pw.FlexColumnWidth(1.0),
              1: const pw.FlexColumnWidth(1.0),
              2: const pw.FlexColumnWidth(1.15),
              3: const pw.FlexColumnWidth(1.15),
              4: const pw.FlexColumnWidth(1.2),
            },
            children: [
              pw.TableRow(repeat: true, decoration: const pw.BoxDecoration(color: _ink),
                children: ['شماره اصلاحی','سند مرجع','مبلغ قبلی','مبلغ صحیح','اختلاف'].map((v) =>
                  pw.Padding(padding: const pw.EdgeInsets.all(5),
                    child: _pdfText(v, size: 8, bold: true, color: PdfColors.white, align: ShapedTextAlign.center))).toList()),
              ...corrections.asMap().entries.map((entry) => pw.TableRow(
                decoration: pw.BoxDecoration(color: entry.key.isEven ? PdfColors.white : const PdfColor.fromInt(0xFFFAF6F1)),
                children: [
                _cell(_boldPdfFont, entry.value['voucher_number']?.toString() ?? '', center: true),
                _cell(_boldPdfFont, entry.value['original_document_number']?.toString() ?? '', center: true),
                _cell(_boldPdfFont, _rial(entry.value['original_amount_rial']), center: true),
                _cell(_boldPdfFont, _rial(entry.value['corrected_amount_rial']), center: true),
                _cell(_boldPdfFont, _rial(entry.value['difference_rial']), center: true),
              ])),
            ]),
          pw.SizedBox(height: 5),
          ...corrections.map((v) => pw.Padding(
            padding: const pw.EdgeInsets.only(bottom: 3),
            child: _pdfText('دلیل ${v['voucher_number']}: ${v['reason']}', size: 8, color: PdfColors.grey900))),
        ],
        pw.SizedBox(height: 10),
        pw.Container(
          padding: const pw.EdgeInsets.all(10),
          decoration: pw.BoxDecoration(color: _pale, borderRadius: pw.BorderRadius.circular(6)),
          child: pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
            _pdfText('جمع کل هزینه‌ها: ${_rial(total)} ریال', size: 11, bold: true),
            _pdfText('مانده نهایی: ${_rial(closing)} ریال', size: 11, bold: true, color: _ink),
          ])),
        pw.SizedBox(height: 28),
        pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceAround, children: [
          _signature(_regularPdfFont, 'تأیید مدیر واحد', null),
          _signature(_regularPdfFont, 'نام و امضای تنخواه‌دار', _signaturePng),
        ]),
      ],
    ));
    final bytes = await pdf.save();
    _regularPdfFont.dispose();
    _boldPdfFont.dispose();
    return bytes;
  }

  pw.TableRow _summaryRow(ShapedFont font, String a, String b, String c, String d) =>
    pw.TableRow(children: [
      _cell(_boldPdfFont, a, fill: const PdfColor.fromInt(0xFFE8D8C9)),
      _cell(_boldPdfFont, b, center: true),
      _cell(_boldPdfFont, c, fill: const PdfColor.fromInt(0xFFE8D8C9)),
      _cell(_boldPdfFont, d, center: true),
    ]);

  pw.Widget _cell(ShapedFont font, String value, {bool center = false, PdfColor? fill}) =>
    pw.Container(
      color: fill,
      alignment: center ? pw.Alignment.center : pw.Alignment.centerRight,
      padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 7),
      child: ShapedText(value, style: ShapedTextStyle(font: font, fontSize: 9,
        color: _ink, direction: ShapedTextDirection.rightToLeft,
        align: center ? ShapedTextAlign.center : ShapedTextAlign.start)));

  pw.Widget _signature(ShapedFont font, String title, Uint8List? signature) => pw.Container(
    width: 150, height: 76, alignment: pw.Alignment.topCenter,
    child: pw.Column(children: [
      _pdfText(title, size: 10, bold: true),
      pw.SizedBox(height: 3),
      if (signature != null)
        pw.SizedBox(height: 42, child: pw.Image(pw.MemoryImage(signature), fit: pw.BoxFit.contain))
      else
        pw.SizedBox(height: 42),
      pw.Container(height: .5, color: PdfColors.grey500),
    ]));

  Future<void> _openSignaturePad() async {
    var points = <Offset?>[];
    final result = await showDialog<Uint8List>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => StatefulBuilder(builder: (ctx, setPadState) => AlertDialog(
        title: const Text('امضای تنخواه‌دار'),
        content: SizedBox(
          width: 340, height: 190,
          child: Column(children: [
            const Text('با انگشت داخل کادر امضا کنید.', style: TextStyle(fontSize: 12)),
            const SizedBox(height: 8),
            Expanded(child: Container(
              decoration: BoxDecoration(color: Colors.white, border: Border.all(color: Colors.black26), borderRadius: BorderRadius.circular(10)),
              child: ClipRRect(borderRadius: BorderRadius.circular(10),
                child: GestureDetector(
                  onPanStart: (d) => setPadState(() => points = [...points, d.localPosition]),
                  onPanUpdate: (d) => setPadState(() => points = [...points, d.localPosition]),
                  onPanEnd: (_) => setPadState(() => points = [...points, null]),
                  child: CustomPaint(painter: _SignaturePainter(points), child: const SizedBox.expand()),
                )),
            )),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => setPadState(() => points = []), child: const Text('پاک کردن')),
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('انصراف')),
          FilledButton(onPressed: points.whereType<Offset>().length < 2 ? null : () async {
            final recorder = ui.PictureRecorder();
            const size = Size(900, 420);
            final canvas = Canvas(recorder);
            canvas.scale(size.width / 340, size.height / 150);
            _SignaturePainter(points).paint(canvas, const Size(340, 150));
            final picture = recorder.endRecording();
            final image = await picture.toImage(size.width.toInt(), size.height.toInt());
            final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
            image.dispose();
            if (bytes != null && ctx.mounted) Navigator.pop(ctx, bytes.buffer.asUint8List());
          }, child: const Text('ثبت امضا')),
        ],
      )),
    );
    if (result != null && mounted) setState(() => _signaturePng = result);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('پیش‌نمایش چاپ گزارش')),
    body: Column(children: [
      Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
        child: Row(children: [
          const Text('اندازه کاغذ: ', style: TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(width: 10),
          Expanded(child: SegmentedButton<PdfPageFormat>(
            segments: const [
              ButtonSegment(value: PdfPageFormat.a4, label: Text('A4')),
              ButtonSegment(value: PdfPageFormat.a5, label: Text('A5')),
            ],
            selected: {_selectedFormat},
            onSelectionChanged: (v) => setState(() => _selectedFormat = v.first),
          )),
        ])),
      Padding(padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 5),
        child: Row(children: [
          Expanded(child: OutlinedButton.icon(
            onPressed: _openSignaturePad,
            icon: const Icon(Icons.draw_outlined),
            label: Text(_signaturePng == null ? 'افزودن امضا با انگشت' : 'تغییر امضا'),
          )),
          if (_signaturePng != null) ...[
            const SizedBox(width: 8),
            IconButton(tooltip: 'حذف امضا', onPressed: () => setState(() => _signaturePng = null),
              icon: const Icon(Icons.delete_outline)),
          ],
        ])),
      const Padding(padding: EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        child: Text('از نوار پیش‌نمایش می‌توان PDF را به اشتراک گذاشت یا چاپ کرد.',
          style: TextStyle(fontSize: 12, color: Colors.black54))),
      Expanded(child: PdfPreview(
        key: ValueKey(_selectedFormat),
        build: (format) => _makePdf(_selectedFormat),
        initialPageFormat: _selectedFormat,
        pageFormats: {'A4': PdfPageFormat.a4, 'A5': PdfPageFormat.a5},
        canChangePageFormat: false,
        canChangeOrientation: false,
        allowPrinting: true,
        allowSharing: true,
        pdfFileName: 'گزارش تنخواه ${_persianDigits(widget.report['period_number'].toString())}.pdf',
        loadingWidget: const Center(child: CircularProgressIndicator()),
      )),
    ]),
  );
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
    final match = RegExp(r'^([0-9]{4})/([0-9]{1,2})/([0-9]{1,2})$')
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



String _formatRialArchive(int value) {
  final digits = value.abs().toString().replaceAllMapped(
    RegExp(r'(\d)(?=(\d{3})+(?!\d))'), (m) => '${m[1]},');
  return _persianDigits('${value < 0 ? '−' : ''}$digits');
}

class ReportsPage extends StatefulWidget {
  const ReportsPage({super.key});
  @override
  State<ReportsPage> createState() => _ReportsPageState();
}

class _ReportsPageState extends State<ReportsPage> {
  late Future<List<Map<String, Object?>>> _future;

  @override
  void initState() {
    super.initState();
    _future = AppDatabase.instance.pettyCashPeriodHistory();
  }

  Future<void> _openPrint(Map<String, Object?> period) async {
    try {
      final report = await AppDatabase.instance.pettyCashPeriodDetails(
        (period['id'] as num).toInt(),
      );
      if (!mounted) return;
      await Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => PeriodPrintPreviewPage(report: report),
      ));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('گزارش آماده نشد: $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('گزارش‌ها')),
    body: FutureBuilder<List<Map<String, Object?>>>(
      future: _future,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Center(child: Text('خطا در دریافت گزارش‌ها: ${snapshot.error}'));
        }
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        final periods = snapshot.data!;
        if (periods.isEmpty) {
          return const Center(child: Text('برای تهیه گزارش، ابتدا یک تنخواه ثبت کنید.'));
        }
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Container(
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  begin: Alignment.topRight,
                  end: Alignment.bottomLeft,
                  colors: [Color(0xFF34464A), Color(0xFF65776B)],
                ),
                borderRadius: BorderRadius.circular(22),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('مرکز گزارش‌های مالی', style: TextStyle(color: Colors.white70)),
                  const SizedBox(height: 6),
                  Text('${_persianDigits(periods.length.toString())} دوره ثبت‌شده',
                    style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 4),
                  const Text('گزارش هر دوره را مشاهده کنید یا نسخه PDF آن را برای چاپ و امضا آماده کنید.',
                    style: TextStyle(color: Colors.white70, fontSize: 12)),
                ],
              ),
            ),
            const SizedBox(height: 12),
            for (final p in periods)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(children: [
                        const Icon(Icons.assessment_outlined, color: Color(0xFFB56A45)),
                        const SizedBox(width: 8),
                        Expanded(child: Text(
                          'گزارش تنخواه شماره ${_persianDigits(p['period_number'].toString())}',
                          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
                        )),
                        Chip(
                          label: Text(p['status'] == 'open' ? 'فعال' : 'بسته‌شده'),
                          backgroundColor: p['status'] == 'open'
                            ? const Color(0xFFE0EFE5) : const Color(0xFFF3E2D7),
                        ),
                      ]),
                      const SizedBox(height: 8),
                      _summaryLine('جمع هزینه‌ها',
                        _formatRialArchive((p['expense_total_rial'] as num?)?.toInt() ?? 0)),
                      _summaryLine('مانده پایان / فعلی',
                        _formatRialArchive((p['closing_balance_rial'] as num?)?.toInt() ??
                          ((p['opening_balance_rial'] as num).toInt() +
                           (p['movement_net_rial'] as num).toInt()))),
                      const SizedBox(height: 10),
                      Row(children: [
                        Expanded(child: OutlinedButton.icon(
                          onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                            builder: (_) => PettyCashPeriodDetailPage(
                              periodId: (p['id'] as num).toInt(),
                            ),
                          )),
                          icon: const Icon(Icons.visibility_outlined),
                          label: const Text('مشاهده جزئیات'),
                        )),
                        const SizedBox(width: 8),
                        Expanded(child: FilledButton.icon(
                          onPressed: () => _openPrint(p),
                          icon: const Icon(Icons.print_outlined),
                          label: const Text('پیش‌نمایش چاپ'),
                        )),
                      ]),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    ),
  );
}

class PettyCashArchivePage extends StatefulWidget {
  const PettyCashArchivePage({super.key});
  @override
  State<PettyCashArchivePage> createState() => _PettyCashArchivePageState();
}

class _PettyCashArchivePageState extends State<PettyCashArchivePage> {
  late Future<List<Map<String, Object?>>> _future;
  @override
  void initState() { super.initState(); _future = AppDatabase.instance.pettyCashPeriodHistory(); }

  String _date(Object? value) {
    if (value == null) return '—';
    final d = Jalali.fromDateTime(DateTime.parse(value.toString()));
    return _persianDigits('${d.year}/${d.month.toString().padLeft(2,'0')}/${d.day.toString().padLeft(2,'0')}');
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('بایگانی تنخواه‌ها')),
    body: FutureBuilder<List<Map<String, Object?>>>(
      future: _future,
      builder: (context, snapshot) {
        if (snapshot.hasError) return Center(child: Text('خطا در دریافت سوابق: ${snapshot.error}'));
        if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
        final periods = snapshot.data!;
        if (periods.isEmpty) return const Center(child: Text('هنوز تنخواهی ثبت نشده است.'));
        return ListView(padding: const EdgeInsets.all(16), children: [
          Container(padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              gradient: const LinearGradient(begin: Alignment.topRight, end: Alignment.bottomLeft,
                colors: [Color(0xFF34464A), Color(0xFF65776B)]),
              borderRadius: BorderRadius.circular(22)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('تاریخچه مالی تراز', style: TextStyle(color: Colors.white70)),
              const SizedBox(height: 5),
              Text('${_persianDigits(periods.length.toString())} دوره تنخواه',
                style: const TextStyle(color: Colors.white, fontSize: 23, fontWeight: FontWeight.w800)),
              const SizedBox(height: 3),
              const Text('برای مشاهده جزئیات هر دوره، آن را انتخاب کنید.',
                style: TextStyle(color: Colors.white70, fontSize: 12)),
            ])),
          const SizedBox(height: 10),
          for (final p in periods)
            Card(child: InkWell(
              borderRadius: BorderRadius.circular(20),
              onTap: () => Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => PettyCashPeriodDetailPage(periodId: p['id'] as int))),
              child: Padding(padding: const EdgeInsets.all(16), child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Row(children: [
                    CircleAvatar(backgroundColor: (p['status']=='open') ? const Color(0xFFE0EFE5) : const Color(0xFFF3E2D7),
                      child: Icon((p['status']=='open') ? Icons.account_balance_wallet_outlined : Icons.archive_outlined,
                        color: (p['status']=='open') ? const Color(0xFF397653) : const Color(0xFFB56A45))),
                    const SizedBox(width: 10),
                    Expanded(child: Text('تنخواه شماره ${_persianDigits(p['period_number'].toString())}',
                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800))),
                    Container(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(color: p['status']=='open' ? const Color(0xFFE0EFE5) : const Color(0xFFF3E2D7),
                        borderRadius: BorderRadius.circular(30)),
                      child: Text(p['status']=='open' ? 'فعال' : 'بسته‌شده',
                        style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold,
                          color: p['status']=='open' ? const Color(0xFF397653) : const Color(0xFF9A593B)))),
                  ]),
                  const SizedBox(height: 12),
                  _summaryLine('شروع دوره', _date(p['opened_at'])),
                  _summaryLine('پایان دوره', _date(p['closed_at'])),
                  _summaryLine('هزینه‌شده', _formatRialArchive((p['expense_total_rial'] as num).toInt())),
                  _summaryLine('مانده پایان دوره', _formatRialArchive((p['closing_balance_rial'] as num?)?.toInt() ??
                    ((p['opening_balance_rial'] as num).toInt()+(p['movement_net_rial'] as num).toInt()))),
                  const Align(alignment: Alignment.centerLeft,
                    child: Icon(Icons.chevron_left, color: Color(0xFFB56A45))),
                ])),
            )),
        ]);
      }),
  );
}

class PettyCashPeriodDetailPage extends StatefulWidget {
  const PettyCashPeriodDetailPage({super.key, required this.periodId});
  final int periodId;
  @override
  State<PettyCashPeriodDetailPage> createState() => _PettyCashPeriodDetailPageState();
}

class _PettyCashPeriodDetailPageState extends State<PettyCashPeriodDetailPage> {
  late Future<Map<String, Object?>> _future;
  @override
  void initState() { super.initState(); _future = AppDatabase.instance.pettyCashPeriodDetails(widget.periodId); }

  void _reload() => setState(() => _future = AppDatabase.instance.pettyCashPeriodDetails(widget.periodId));

  Future<String?> _reasonDialog(String title) async {
    final controller = TextEditingController();
    final value = await showDialog<String>(context: context, builder: (ctx) => AlertDialog(
      title: Text(title),
      content: TextField(controller: controller, autofocus: true, maxLines: 2,
        decoration: const InputDecoration(labelText: 'دلیل اصلاح یا حذف')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('انصراف')),
        FilledButton(onPressed: () => Navigator.pop(ctx, controller.text.trim()), child: const Text('تأیید')),
      ],
    ));
    controller.dispose();
    return value;
  }

  Future<void> _editActive(Map<String,Object?> expense) async {
    final amount = TextEditingController(text: _formatRialArchive((expense['amount_rial'] as num).toInt()));
    final description = TextEditingController(text: expense['description']?.toString() ?? '');
    final reason = TextEditingController();
    final ok = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: Text('اصلاح سند ${expense['document_number']}'),
      content: SizedBox(width: 360, child: Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(controller: amount, keyboardType: TextInputType.number,
          decoration: const InputDecoration(labelText: 'مبلغ جدید (ریال)')),
        const SizedBox(height: 10),
        TextField(controller: description, decoration: const InputDecoration(labelText: 'شرح هزینه')),
        const SizedBox(height: 10),
        TextField(controller: reason, maxLines: 2, decoration: const InputDecoration(labelText: 'دلیل اصلاح')),
      ])),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx,false), child: const Text('انصراف')),
        FilledButton(onPressed: () => Navigator.pop(ctx,true), child: const Text('ذخیره اصلاحات')),
      ],
    ));
    if (ok != true) { amount.dispose(); description.dispose(); reason.dispose(); return; }
    try {
      final raw = _digitsOnly(amount.text);
      final newAmount = int.tryParse(raw);
      if (newAmount == null) throw StateError('مبلغ جدید را درست وارد کنید.');
      await AppDatabase.instance.updateActiveExpense(
        expenseId: (expense['id'] as num).toInt(),
        categoryId: (expense['category_id'] as num).toInt(),
        amountRial: newAmount,
        expenseDate: DateTime.parse(expense['expense_date'].toString()),
        description: description.text,
        payee: expense['payee']?.toString(),
        invoiceNumber: expense['invoice_number']?.toString(),
        reason: reason.text,
      );
      _reload();
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('اصلاح هزینه ثبت شد.')));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('اصلاح انجام نشد: $e')));
    } finally { amount.dispose(); description.dispose(); reason.dispose(); }
  }

  Future<void> _deleteActive(Map<String,Object?> expense) async {
    final reason = await _reasonDialog('حذف سند ${expense['document_number']}');
    if (reason == null || reason.isEmpty) return;
    try {
      await AppDatabase.instance.deleteActiveExpense(
        expenseId: (expense['id'] as num).toInt(), reason: reason);
      _reload();
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('سند حذف و اثر مالی آن برگشت داده شد.')));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('حذف انجام نشد: $e')));
    }
  }

  Future<void> _correctClosed(Map<String,Object?> expense) async {
    final sourcePeriodId = (expense['period_id'] as num).toInt();
    final priorVouchers = await AppDatabase.instance.correctionVouchersForPeriod(sourcePeriodId, sourcePeriod: true);
    final expenseId = (expense['id'] as num).toInt();
    final priorForExpense = priorVouchers.where((v) => (v['expense_id'] as num).toInt() == expenseId).toList();
    final previousCorrectedAmount = priorForExpense.isEmpty
        ? (expense['amount_rial'] as num).toInt()
        : (priorForExpense.last['corrected_amount_rial'] as num).toInt();
    final activePeriod = await AppDatabase.instance.currentPettyCashPeriod();
    if (activePeriod == null) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('برای اعمال اثر مالی، ابتدا تنخواه فعال بعدی را صادر کنید.')));
      return;
    }
    final activePeriodId = (activePeriod['id'] as num).toInt();
    final activePeriodNumber = _persianDigits(activePeriod['period_number'].toString());
    final amount = TextEditingController(text: _formatRialArchive(previousCorrectedAmount));
    final reason = TextEditingController();
    final ok = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: Text('سند اصلاحی ${expense['document_number']}'),
      content: SizedBox(width: 340, child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text('مبلغ صحیح را وارد کنید. گزارش تنخواه قبلی ثابت می‌ماند؛ اختلاف در تنخواه فعال شماره $activePeriodNumber اعمال و در گزارش همان دوره درج می‌شود.'),
        const SizedBox(height: 10),
        TextField(controller: amount, keyboardType: TextInputType.number,
          inputFormatters: [_AmountInputFormatter()],
          decoration: const InputDecoration(labelText: 'مبلغ صحیح (ریال)')),
        const SizedBox(height: 10),
        TextField(controller: reason, maxLines: 2, decoration: const InputDecoration(labelText: 'دلیل سند اصلاحی')),
      ])),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx,false), child: const Text('انصراف')),
        FilledButton(onPressed: () => Navigator.pop(ctx,true), child: const Text('ثبت سند اصلاحی')),
      ],
    ));
    if (ok != true) { amount.dispose(); reason.dispose(); return; }
    try {
      final newAmount = int.tryParse(_digitsOnly(amount.text));
      if (newAmount == null) throw StateError('مبلغ صحیح را وارد کنید.');
      final voucherNumber = await AppDatabase.instance.correctClosedPeriodExpense(
        expenseId: expenseId,
        correctedAmountRial: newAmount, reason: reason.text);
      _reload();
      final difference = newAmount - previousCorrectedAmount;
      final differenceText = difference == 0
          ? 'بدون اختلاف مبلغ'
          : 'اختلاف: ${_formatRialArchive(difference.abs())} ریال (${difference > 0 ? 'افزایش هزینه' : 'کاهش هزینه'})';
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('سند اصلاحی شماره $voucherNumber ثبت شد. $differenceText. اثر مالی در تنخواه شماره $activePeriodNumber اعمال شد.'),
          action: SnackBarAction(label: 'مشاهده اثر', onPressed: () {
            Navigator.of(context).push(MaterialPageRoute(builder: (_) => PettyCashPeriodDetailPage(periodId: activePeriodId)));
          })));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('ثبت سند اصلاحی انجام نشد: $e')));
    } finally { amount.dispose(); reason.dispose(); }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('جزئیات تنخواه')),
    body: FutureBuilder<Map<String, Object?>>(
      future: _future,
      builder: (context, snapshot) {
        if (snapshot.hasError) return Center(child: Text('خطا: ${snapshot.error}'));
        if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
        final p = snapshot.data!;
        final expenses = (p['expenses'] as List).cast<Map<String,Object?>>();
        final closed = p['status']=='closed';
        return ListView(padding: const EdgeInsets.all(16), children: [
          Card(child: Padding(padding: const EdgeInsets.all(18), child: Column(children: [
            Text('تنخواه شماره ${_persianDigits(p['period_number'].toString())}',
              style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w900, color: Color(0xFFB56A45))),
            const SizedBox(height: 10),
            _summaryLine('مانده انتقالی', _formatRialArchive((p['carry_forward_rial'] as num?)?.toInt() ?? 0)),
            _summaryLine('شارژ جدید', _formatRialArchive((p['new_recharge_rial'] as num?)?.toInt() ?? 0)),
            _summaryLine('جمع هزینه‌ها', _formatRialArchive((p['expense_total_rial'] as num).toInt())),
            _summaryLine('مانده فعلی/نهایی', _formatRialArchive((p['closing_balance_rial'] as num?)?.toInt() ?? (p['current_balance_rial'] as num).toInt()), emphasize: true),
            _summaryLine('وضعیت', closed ? 'بسته‌شده' : 'فعال'),
          ]))),
          const Padding(padding: EdgeInsets.symmetric(vertical: 12),
            child: Text('ریز هزینه‌ها', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800))),
          if (expenses.isEmpty) const Card(child: Padding(padding: EdgeInsets.all(18), child: Text('برای این دوره هزینه‌ای ثبت نشده است.'))),
          for (var i=0;i<expenses.length;i++)
            Card(child: ListTile(
              leading: CircleAvatar(backgroundColor: const Color(0xFFF3E2D7),
                child: Text(_persianDigits((i+1).toString()), style: const TextStyle(color: Color(0xFF9A593B), fontWeight: FontWeight.bold))),
              title: Text(expenses[i]['description']?.toString() ?? 'بدون شرح', maxLines: 2, overflow: TextOverflow.ellipsis),
              subtitle: Text('${expenses[i]['category_name']}  •  ${_persianDigits(expenses[i]['expense_date'].toString().substring(0,10))}'),
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                Text('${_formatRialArchive((expenses[i]['amount_rial'] as num).toInt())} ریال',
                  style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12)),
                PopupMenuButton<String>(
                  tooltip: 'عملیات سند',
                  onSelected: (action) {
                    if (action == 'edit') _editActive(expenses[i]);
                    if (action == 'delete') _deleteActive(expenses[i]);
                    if (action == 'correct') _correctClosed(expenses[i]);
                  },
                  itemBuilder: (_) => closed
                    ? [const PopupMenuItem(value: 'correct', child: Text('ثبت سند اصلاحی'))]
                    : [
                        const PopupMenuItem(value: 'edit', child: Text('اصلاح هزینه')),
                        const PopupMenuItem(value: 'delete', child: Text('حذف هزینه')),
                      ],
                ),
              ]),
            )),
          if ((p['correction_vouchers'] as List? ?? []).isNotEmpty) ...[
            const Padding(padding: EdgeInsets.only(top: 18, bottom: 8),
              child: Text('سندهای اصلاحی صادرشده برای این تنخواه',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800))),
            for (final v in (p['correction_vouchers'] as List).cast<Map<String,Object?>>())
              Card(color: const Color(0xFFFFF8F1), child: Padding(
                padding: const EdgeInsets.all(14), child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Text('سند اصلاحی ${v['voucher_number']}',
                      style: const TextStyle(fontWeight: FontWeight.w900, color: Color(0xFF9A593B))),
                    Text('مرجع: ${v['original_document_number']}  •  تنخواه اثر: ${_persianDigits(v['effect_period_number'].toString())}'),
                    _summaryLine('مبلغ قبلی', _formatRialArchive((v['original_amount_rial'] as num).toInt())),
                    _summaryLine('مبلغ اصلاح‌شده', _formatRialArchive((v['corrected_amount_rial'] as num).toInt())),
                    _summaryLine('اختلاف', _formatRialArchive((v['difference_rial'] as num).toInt()), emphasize: true),
                    Text('دلیل: ${v['reason']}', style: const TextStyle(fontSize: 12, color: Colors.black54)),
                  ]))),
          ],
          if ((p['effect_correction_vouchers'] as List? ?? []).isNotEmpty) ...[
            const Padding(padding: EdgeInsets.only(top: 18, bottom: 8),
              child: Text('اصلاحات مالی اثرگذار بر این تنخواه',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800))),
            for (final v in (p['effect_correction_vouchers'] as List).cast<Map<String,Object?>>())
              Card(child: Padding(padding: const EdgeInsets.all(14), child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Text('سند ${v['voucher_number']}  •  مرجع ${v['original_document_number']}  •  از تنخواه ${_persianDigits(v['source_period_number'].toString())}',
                    style: const TextStyle(fontWeight: FontWeight.w800)),
                  _summaryLine('مبلغ قبلی', _formatRialArchive((v['original_amount_rial'] as num).toInt())),
                  _summaryLine('مبلغ صحیح', _formatRialArchive((v['corrected_amount_rial'] as num).toInt())),
                  _summaryLine('اثر بر موجودی', _formatRialArchive(-((v['difference_rial'] as num).toInt())), emphasize: true),
                  Text('دلیل: ${v['reason']}', style: const TextStyle(fontSize: 12, color: Colors.black54)),
                ]))),
          ],
        ]);
      }),
  );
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
  const _DashboardData({required this.balanceRial, required this.categoryCount, required this.thresholdRial, this.activePeriod});
  final int balanceRial, categoryCount, thresholdRial;
  final Map<String, Object?>? activePeriod;
}

Widget _summaryLine(String label, String value, {bool emphasize = false}) => Padding(
  padding: const EdgeInsets.symmetric(vertical: 5),
  child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
    Text(label, style: TextStyle(fontWeight: emphasize ? FontWeight.w800 : FontWeight.normal)),
    Text('$value ریال', style: TextStyle(fontWeight: FontWeight.w800,
      color: emphasize ? Colors.green.shade700 : const Color(0xFF34464A))),
  ]),
);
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

class _SignaturePainter extends CustomPainter {
  final List<Offset?> points;
  const _SignaturePainter(this.points);
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = const Color(0xFF172B55)..strokeWidth = 3.2
      ..strokeCap = StrokeCap.round..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    for (var i = 0; i < points.length - 1; i++) {
      final a = points[i], b = points[i + 1];
      if (a != null && b != null) canvas.drawLine(a, b, paint);
    }
  }
  @override
  bool shouldRepaint(covariant _SignaturePainter oldDelegate) => oldDelegate.points != points;
}
