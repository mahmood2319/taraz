import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

class AppDatabase {
  AppDatabase._();
  static final AppDatabase instance = AppDatabase._();
  static const _databaseName = 'taraz.db';
  static const _databaseVersion = 1;

  static const categories = <String>[
    'اینترنت','بسته بندی - خرید پاکت و اقلام بسته بندی','پذیرایی',
    'تعمیرات ساختمان و اثاثه','تعمیرات ماشین های اداری',
    'حمل و نقل (به جز فروش و تولید)','خدمات دفتر فنی','سایر هزینه های جاری',
    'قبوض (آب،برق،گاز،تلفن)','کالای مصرفی (دیگر ملزومات)',
    'کالای مصرفی (بهداشتی و شوینده)','کالای مصرفی (لوازم التحریر)',
    'کرایه پست (فروش کتاب)','کرایه پیک (فروش کتاب)',
    'کرایه پیک و پست (به جز فروش و تولید)','کرایه وانت - جابجایی کتاب',
    'کرایه حمل - تولید (کاغذ و گلاسه و زینک و ...)','نظافت',
    'هزینه ایاب و ذهاب کارکنان','هزینه پخش کتاب','پست نمایشگاه','هزینه های نمایشگاه',
  ];

  Future<Database> get database async {
    final dbPath = await getDatabasesPath();
    return openDatabase(
      p.join(dbPath, _databaseName),
      version: _databaseVersion,
      onConfigure: (db) async => db.execute('PRAGMA foreign_keys = ON'),
      onCreate: (db, version) async {
        await db.execute('''CREATE TABLE expense_categories (
          id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE,
          is_active INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1)),
          created_at TEXT NOT NULL)''');
        await db.execute('''CREATE TABLE cash_movements (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          movement_type TEXT NOT NULL CHECK (movement_type IN
            ('opening_fund','expense','replenishment','refund','adjustment')),
          amount_rial INTEGER NOT NULL CHECK (amount_rial > 0),
          direction INTEGER NOT NULL CHECK (direction IN (-1, 1)),
          occurred_at TEXT NOT NULL, reference_type TEXT, reference_id INTEGER,
          description TEXT, created_at TEXT NOT NULL)''');
        await db.execute('''CREATE TABLE expenses (
          id INTEGER PRIMARY KEY AUTOINCREMENT, document_number TEXT NOT NULL UNIQUE,
          category_id INTEGER NOT NULL, amount_rial INTEGER NOT NULL CHECK (amount_rial > 0),
          expense_date TEXT NOT NULL, description TEXT NOT NULL, payee TEXT,
          invoice_number TEXT, movement_id INTEGER NOT NULL UNIQUE, created_at TEXT NOT NULL,
          updated_at TEXT, FOREIGN KEY(category_id) REFERENCES expense_categories(id),
          FOREIGN KEY(movement_id) REFERENCES cash_movements(id))''');
        await db.execute('''CREATE TABLE petty_cash_periods (
          id INTEGER PRIMARY KEY AUTOINCREMENT, period_number TEXT NOT NULL UNIQUE,
          opened_at TEXT NOT NULL, closed_at TEXT, opening_balance_rial INTEGER NOT NULL,
          closing_balance_rial INTEGER, status TEXT NOT NULL CHECK (status IN ('open','closed')))''');
        await db.execute('''CREATE TABLE settlements (
          id INTEGER PRIMARY KEY AUTOINCREMENT, period_id INTEGER NOT NULL,
          submitted_amount_rial INTEGER NOT NULL DEFAULT 0, approved_amount_rial INTEGER,
          received_amount_rial INTEGER, submitted_at TEXT, approved_at TEXT, received_at TEXT,
          accounting_reference TEXT, notes TEXT,
          FOREIGN KEY(period_id) REFERENCES petty_cash_periods(id))''');
        await db.execute('''CREATE TABLE app_settings (
          setting_key TEXT PRIMARY KEY, setting_value TEXT NOT NULL, updated_at TEXT NOT NULL)''');

        final now = DateTime.now().toIso8601String();
        final batch = db.batch();
        for (var i = 0; i < categories.length; i++) {
          batch.insert('expense_categories', {
            'id': i + 1, 'name': categories[i], 'is_active': 1, 'created_at': now,
          });
        }
        batch.insert('app_settings', {
          'setting_key': 'initial_fund_rial', 'setting_value': '150000000', 'updated_at': now,
        });
        batch.insert('app_settings', {
          'setting_key': 'period_close_threshold_rial', 'setting_value': '30000000', 'updated_at': now,
        });
        batch.insert('cash_movements', {
          'movement_type': 'opening_fund', 'amount_rial': 150000000, 'direction': 1,
          'occurred_at': now, 'description': 'موجودی اولیه تنخواه', 'created_at': now,
        });
        await batch.commit(noResult: true);
      },
    );
  }


  Future<List<Map<String, Object?>>> allExpenseCategories() async {
    final db = await database;
    return db.query('expense_categories',
        columns: ['id', 'name', 'is_active'], orderBy: 'id');
  }

  Future<int> addExpenseCategory(String name) async {
    final cleanName = name.trim();
    if (cleanName.isEmpty) throw ArgumentError('نام مرکز هزینه را وارد کنید.');
    final db = await database;
    final existing = await db.query('expense_categories',
        where: 'name = ?', whereArgs: [cleanName], limit: 1);
    if (existing.isNotEmpty) {
      throw StateError('این نام قبلاً ثبت شده است؛ اگر غیرفعال است آن را فعال کنید.');
    }
    return db.insert('expense_categories', {
      'name': cleanName, 'is_active': 1,
      'created_at': DateTime.now().toIso8601String(),
    });
  }

  Future<int> renameExpenseCategory(int id, String name) async {
    final cleanName = name.trim();
    if (cleanName.isEmpty) throw ArgumentError('نام مرکز هزینه را وارد کنید.');
    final db = await database;
    return db.transaction((txn) async {
      final rows = await txn.query('expense_categories',
          where: 'id = ?', whereArgs: [id], limit: 1);
      if (rows.isEmpty) throw StateError('مرکز هزینه پیدا نشد.');
      final duplicate = await txn.query('expense_categories',
          where: 'name = ? AND id != ?', whereArgs: [cleanName, id], limit: 1);
      if (duplicate.isNotEmpty) throw StateError('این نام قبلاً ثبت شده است.');
      final used = await txn.rawQuery(
          'SELECT COUNT(*) AS total FROM expenses WHERE category_id = ?', [id]);
      final usageCount = (used.first['total'] as num).toInt();
      if (usageCount > 0) {
        // Preserve historical reports: used categories are versioned, not renamed in place.
        await txn.update('expense_categories', {'is_active': 0},
            where: 'id = ?', whereArgs: [id]);
        return txn.insert('expense_categories', {
          'name': cleanName, 'is_active': 1,
          'created_at': DateTime.now().toIso8601String(),
        });
      }
      await txn.update('expense_categories', {'name': cleanName},
          where: 'id = ?', whereArgs: [id]);
      return id;
    });
  }

  Future<void> setExpenseCategoryActive(int id, bool active) async {
    final db = await database;
    if (!active) {
      final countRows = await db.rawQuery(
          'SELECT COUNT(*) AS total FROM expense_categories WHERE is_active = 1');
      if ((countRows.first['total'] as num).toInt() <= 1) {
        throw StateError('حداقل یک مرکز هزینه باید فعال بماند.');
      }
    }
    await db.update('expense_categories', {'is_active': active ? 1 : 0},
        where: 'id = ?', whereArgs: [id]);
  }

  Future<int> cashBalanceRial() async {
    final db = await database;
    final rows = await db.rawQuery(
      'SELECT COALESCE(SUM(amount_rial * direction), 0) AS balance FROM cash_movements');
    return (rows.first['balance'] as num).toInt();
  }

  Future<int> expenseCategoryCount() async {
    final db = await database;
    final rows = await db.rawQuery(
      'SELECT COUNT(*) AS total FROM expense_categories WHERE is_active = 1');
    return (rows.first['total'] as num).toInt();
  }

  Future<List<Map<String, Object?>>> activeExpenseCategories() async {
    final db = await database;
    return db.query('expense_categories', columns: ['id', 'name'],
        where: 'is_active = 1', orderBy: 'id');
  }

  Future<int> createExpense({
    required int categoryId, required int amountRial,
    required DateTime expenseDate, required String description,
    String? payee, String? invoiceNumber,
  }) async {
    if (amountRial <= 0) throw ArgumentError('مبلغ باید بیشتر از صفر باشد.');
    final db = await database;
    return db.transaction((txn) async {
      final now = DateTime.now().toIso8601String();
      final countRows = await txn.rawQuery('SELECT COUNT(*) AS total FROM expenses');
      final nextNumber = (countRows.first['total'] as num).toInt() + 1;
      final documentNumber = 'H-${nextNumber.toString().padLeft(6, '0')}';
      final movementId = await txn.insert('cash_movements', {
        'movement_type': 'expense', 'amount_rial': amountRial, 'direction': -1,
        'occurred_at': expenseDate.toIso8601String(), 'reference_type': 'expense',
        'description': description.trim(), 'created_at': now,
      });
      return txn.insert('expenses', {
        'document_number': documentNumber, 'category_id': categoryId,
        'amount_rial': amountRial, 'expense_date': expenseDate.toIso8601String(),
        'description': description.trim(), 'payee': _nullableText(payee),
        'invoice_number': _nullableText(invoiceNumber), 'movement_id': movementId,
        'created_at': now,
      });
    });
  }

  Future<Map<String, Object?>?> currentPettyCashPeriod() async {
    final db = await database;
    final rows = await db.query('petty_cash_periods',
        where: "status = 'open'", orderBy: 'id DESC', limit: 1);
    return rows.isEmpty ? null : rows.first;
  }

  Future<Map<String, Object?>?> previousPettyCashPeriod() async {
    final db = await database;
    final rows = await db.query('petty_cash_periods',
        where: "status = 'closed'", orderBy: 'id DESC', limit: 1);
    return rows.isEmpty ? null : rows.first;
  }

  Future<void> initializeFirstPettyCashPeriod(int firstNumber) async {
    if (firstNumber < 1) {
      throw ArgumentError('شماره تنخواه باید عددی مثبت باشد.');
    }
    final db = await database;
    await db.transaction((txn) async {
      final existing = await txn.query('petty_cash_periods', limit: 1);
      if (existing.isNotEmpty) {
        throw StateError('شماره‌گذاری تنخواه قبلاً آغاز شده است.');
      }
      final balanceRows = await txn.rawQuery(
          'SELECT COALESCE(SUM(amount_rial * direction), 0) AS balance FROM cash_movements');
      final balance = (balanceRows.first['balance'] as num).toInt();
      final now = DateTime.now().toIso8601String();
      await txn.insert('petty_cash_periods', {
        'period_number': firstNumber.toString(),
        'opened_at': now,
        'opening_balance_rial': balance,
        'status': 'open',
      });
    });
  }

  Future<int> startNextPettyCashPeriod() async {
    final db = await database;
    return db.transaction((txn) async {
      final rows = await txn.query('petty_cash_periods',
          where: "status = 'open'", orderBy: 'id DESC', limit: 1);
      if (rows.isEmpty) {
        throw StateError('ابتدا شماره اولین تنخواه را ثبت کنید.');
      }
      final current = rows.first;
      final currentNumber = int.tryParse(current['period_number'] as String);
      if (currentNumber == null || currentNumber < 1 || currentNumber >= 2147483647) {
        throw StateError('شماره تنخواه فعلی معتبر نیست.');
      }
      final balanceRows = await txn.rawQuery(
          'SELECT COALESCE(SUM(amount_rial * direction), 0) AS balance FROM cash_movements');
      final balance = (balanceRows.first['balance'] as num).toInt();
      final now = DateTime.now().toIso8601String();
      await txn.update('petty_cash_periods', {
        'closed_at': now,
        'closing_balance_rial': balance,
        'status': 'closed',
      }, where: 'id = ?', whereArgs: [current['id']]);
      return txn.insert('petty_cash_periods', {
        'period_number': (currentNumber + 1).toString(),
        'opened_at': now,
        'opening_balance_rial': balance,
        'status': 'open',
      });
    });
  }

  String? _nullableText(String? value) {
    final trimmed = value?.trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }

  Future<int> settingAsInt(String key) async {
    final db = await database;
    final rows = await db.query('app_settings', columns: ['setting_value'],
        where: 'setting_key = ?', whereArgs: [key], limit: 1);
    if (rows.isEmpty) return 0;
    return int.tryParse(rows.first['setting_value'] as String) ?? 0;
  }
}
