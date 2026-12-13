import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'data/app_database.dart';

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
      title: 'تراز',
      debugShowCheckedModeBanner: false,
      locale: const Locale('fa'),
      supportedLocales: const [Locale('fa'), Locale('en')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: copper,
          brightness: Brightness.light,
          surface: const Color(0xFFFFFBF6),
        ),
        scaffoldBackgroundColor: const Color(0xFFF7F3EE),
        appBarTheme: const AppBarTheme(
          backgroundColor: Color(0xFFF7F3EE),
          foregroundColor: Color(0xFF263238),
          centerTitle: false,
        ),
        cardTheme: CardThemeData(
          color: Colors.white,
          elevation: 1,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
          ),
        ),
      ),
      home: const Directionality(
        textDirection: TextDirection.rtl,
        child: DashboardPage(),
      ),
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
  void initState() {
    super.initState();
    _dashboardFuture = _loadDashboard();
  }

  Future<_DashboardData> _loadDashboard() async {
    final db = AppDatabase.instance;
    final values = await Future.wait<int>([
      db.cashBalanceRial(),
      db.expenseCategoryCount(),
      db.settingAsInt('period_close_threshold_rial'),
    ]);
    return _DashboardData(
      balanceRial: values[0],
      categoryCount: values[1],
      thresholdRial: values[2],
    );
  }

  String _formatRial(int value) {
    final digits = value.abs().toString();
    final grouped = digits.replaceAllMapped(
      RegExp(r'\B(?=(\d{3})+(?!\d))'),
      (match) => '٬',
    );
    return '${value < 0 ? '−' : ''}$grouped';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('تراز', style: TextStyle(fontWeight: FontWeight.w800)),
        actions: [
          IconButton(
            tooltip: 'تنظیمات',
            onPressed: () {},
            icon: const Icon(Icons.settings_outlined),
          ),
        ],
      ),
      body: SafeArea(
        child: FutureBuilder<_DashboardData>(
          future: _dashboardFuture,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return Center(child: Text('خطا در خواندن اطلاعات: ${snapshot.error}'));
            }
            if (!snapshot.hasData) {
              return const Center(child: CircularProgressIndicator());
            }
            final data = snapshot.data!;
            return ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Container(
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      begin: Alignment.topRight,
                      end: Alignment.bottomLeft,
                      colors: [Color(0xFF34464A), Color(0xFF52645D)],
                    ),
                    borderRadius: BorderRadius.circular(24),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('موجودی تنخواه', style: TextStyle(color: Colors.white70, fontSize: 14)),
                      const SizedBox(height: 12),
                      Text(
                        '${_formatRial(data.balanceRial)} ریال',
                        style: const TextStyle(color: Colors.white, fontSize: 27, fontWeight: FontWeight.w800),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'حد بستن دوره: ${_formatRial(data.thresholdRial)} ریال',
                        style: const TextStyle(color: Colors.white70, fontSize: 12),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 18),
                Row(
                  children: [
                    Expanded(child: _ActionTile(icon: Icons.add_circle_outline, title: 'ثبت هزینه', subtitle: 'ثبت سند جدید', onTap: () {})),
                    const SizedBox(width: 12),
                    Expanded(child: _ActionTile(icon: Icons.account_balance_wallet_outlined, title: 'شارژ تنخواه', subtitle: 'ثبت دریافت وجه', onTap: () {})),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(child: _ActionTile(icon: Icons.receipt_long_outlined, title: 'گزارش‌ها', subtitle: 'ریز و تجمیعی', onTap: () {})),
                    const SizedBox(width: 12),
                    Expanded(child: _ActionTile(icon: Icons.lock_outline, title: 'بستن دوره', subtitle: 'تسویه حساب', onTap: () {})),
                  ],
                ),
                const SizedBox(height: 22),
                Card(
                  child: ListTile(
                    leading: const CircleAvatar(child: Icon(Icons.category_outlined)),
                    title: const Text('مراکز هزینه'),
                    subtitle: Text('${data.categoryCount} مرکز هزینه ثبت شده'),
                    trailing: const Icon(Icons.chevron_left),
                  ),
                ),
                const SizedBox(height: 10),
                const Text('نسخه آغازین تراز', textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.black45, fontSize: 12)),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _DashboardData {
  const _DashboardData({
    required this.balanceRial,
    required this.categoryCount,
    required this.thresholdRial,
  });

  final int balanceRial;
  final int categoryCount;
  final int thresholdRial;
}

class _ActionTile extends StatelessWidget {
  const _ActionTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, color: const Color(0xFFB56A45), size: 27),
              const SizedBox(height: 13),
              Text(title, style: const TextStyle(fontWeight: FontWeight.bold)),
              const SizedBox(height: 4),
              Text(subtitle, style: const TextStyle(color: Colors.black54, fontSize: 11)),
            ],
          ),
        ),
      ),
    );
  }
}
