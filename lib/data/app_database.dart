import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

class AppDatabase {
  AppDatabase._();
  static final AppDatabase instance = AppDatabase._();
  static const _databaseName = 'taraz.db';
  static const _databaseVersion = 4;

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
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await db.execute('ALTER TABLE cash_movements ADD COLUMN period_id INTEGER REFERENCES petty_cash_periods(id)');
          await db.execute('ALTER TABLE expenses ADD COLUMN period_id INTEGER REFERENCES petty_cash_periods(id)');
          await db.execute('ALTER TABLE petty_cash_periods ADD COLUMN carry_forward_rial INTEGER NOT NULL DEFAULT 0');
          await db.execute('ALTER TABLE petty_cash_periods ADD COLUMN new_recharge_rial INTEGER NOT NULL DEFAULT 0');
          // Preserve legacy period boundaries. Opening funds are already represented
          // by opening_balance_rial and must not be counted again as period movements.
          final periods = await db.query('petty_cash_periods', orderBy: 'id ASC');
          for (final period in periods) {
            final periodId = period['id'] as int;
            final openedAt = period['opened_at'] as String;
            final closedAt = period['closed_at'] as String?;
            final movementWhere = closedAt == null
                ? 'period_id IS NULL AND movement_type != ? AND substr(occurred_at,1,10) >= substr(?,1,10)'
                : 'period_id IS NULL AND movement_type != ? AND substr(occurred_at,1,10) >= substr(?,1,10) AND substr(occurred_at,1,10) <= substr(?,1,10)';
            final movementArgs = closedAt == null
                ? ['opening_fund', openedAt] : ['opening_fund', openedAt, closedAt];
            await db.update('cash_movements', {'period_id': periodId},
                where: movementWhere, whereArgs: movementArgs);
            final expenseWhere = closedAt == null
                ? 'period_id IS NULL AND substr(expense_date,1,10) >= substr(?,1,10)'
                : 'period_id IS NULL AND substr(expense_date,1,10) >= substr(?,1,10) AND substr(expense_date,1,10) <= substr(?,1,10)';
            final expenseArgs = closedAt == null ? [openedAt] : [openedAt, closedAt];
            await db.update('expenses', {'period_id': periodId},
                where: expenseWhere, whereArgs: expenseArgs);
          }
        }
        if (oldVersion < 3) {
          await db.execute('ALTER TABLE expenses ADD COLUMN is_deleted INTEGER NOT NULL DEFAULT 0');
          await db.execute('''CREATE TABLE expense_audit_log (
            id INTEGER PRIMARY KEY AUTOINCREMENT, expense_id INTEGER NOT NULL, period_id INTEGER NOT NULL,
            action TEXT NOT NULL, old_amount_rial INTEGER, new_amount_rial INTEGER,
            old_description TEXT, new_description TEXT, reason TEXT, created_at TEXT NOT NULL)''');
        }
        if (oldVersion < 4) {
          await db.execute('''CREATE TABLE expense_correction_vouchers (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            voucher_number TEXT NOT NULL UNIQUE,
            expense_id INTEGER NOT NULL,
            source_period_id INTEGER NOT NULL,
            effect_period_id INTEGER NOT NULL,
            movement_id INTEGER,
            original_document_number TEXT NOT NULL,
            original_amount_rial INTEGER NOT NULL,
            corrected_amount_rial INTEGER NOT NULL,
            difference_rial INTEGER NOT NULL,
            reason TEXT NOT NULL,
            created_at TEXT NOT NULL,
            FOREIGN KEY(expense_id) REFERENCES expenses(id),
            FOREIGN KEY(source_period_id) REFERENCES petty_cash_periods(id),
            FOREIGN KEY(effect_period_id) REFERENCES petty_cash_periods(id),
            FOREIGN KEY(movement_id) REFERENCES cash_movements(id)
          )''');
          // Preserve corrections created by earlier builds. Their original closed
          // expenses remain unchanged; this migration only creates the missing vouchers.
          final legacyCorrections = await db.query('expense_audit_log',
            where: "action = 'closed_period_correction'", orderBy: 'id ASC');
          var sequence = 0;
          for (final audit in legacyCorrections) {
            final expenseId = (audit['expense_id'] as num).toInt();
            final sourceId = (audit['period_id'] as num).toInt();
            final oldAmount = (audit['old_amount_rial'] as num?)?.toInt() ?? 0;
            final newAmount = (audit['new_amount_rial'] as num?)?.toInt() ?? oldAmount;
            final createdAt = audit['created_at'] as String;
            final movements = await db.query('cash_movements',
              where: "movement_type = 'adjustment' AND reference_type = 'closed_expense_correction' AND reference_id = ? AND created_at = ?",
              whereArgs: [expenseId, createdAt], limit: 1);
            final laterPeriods = await db.query('petty_cash_periods',
              where: 'id > ?', whereArgs: [sourceId], orderBy: 'id ASC', limit: 1);
            if (laterPeriods.isEmpty) continue;
            final expenseRows = await db.query('expenses',
              columns: ['document_number'], where: 'id = ?', whereArgs: [expenseId], limit: 1);
            if (expenseRows.isEmpty) continue;
            sequence++;
            final effectPeriodId = movements.isNotEmpty
                ? movements.first['period_id'] : laterPeriods.first['id'];
            await db.insert('expense_correction_vouchers', {
              'voucher_number': 'E-${sequence.toString().padLeft(6, '0')}',
              'expense_id': expenseId, 'source_period_id': sourceId,
              'effect_period_id': effectPeriodId,
              'movement_id': movements.isEmpty ? null : movements.first['id'],
              'original_document_number': expenseRows.first['document_number'],
              'original_amount_rial': oldAmount, 'corrected_amount_rial': newAmount,
              'difference_rial': newAmount - oldAmount,
              'reason': (audit['reason'] as String?) ?? 'اصلاح ثبت‌شده در نسخه قبلی',
              'created_at': createdAt,
            });
          }
        }
      },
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
          description TEXT, created_at TEXT NOT NULL,
          period_id INTEGER REFERENCES petty_cash_periods(id))''');
        await db.execute('''CREATE TABLE expenses (
          id INTEGER PRIMARY KEY AUTOINCREMENT, document_number TEXT NOT NULL UNIQUE,
          category_id INTEGER NOT NULL, amount_rial INTEGER NOT NULL CHECK (amount_rial > 0),
          expense_date TEXT NOT NULL, description TEXT NOT NULL, payee TEXT,
          invoice_number TEXT, movement_id INTEGER NOT NULL UNIQUE, created_at TEXT NOT NULL,
          updated_at TEXT, period_id INTEGER REFERENCES petty_cash_periods(id),
          is_deleted INTEGER NOT NULL DEFAULT 0 CHECK (is_deleted IN (0, 1)),
          FOREIGN KEY(category_id) REFERENCES expense_categories(id),
          FOREIGN KEY(movement_id) REFERENCES cash_movements(id))''');
        await db.execute('''CREATE TABLE expense_audit_log (
          id INTEGER PRIMARY KEY AUTOINCREMENT, expense_id INTEGER NOT NULL, period_id INTEGER NOT NULL,
          action TEXT NOT NULL, old_amount_rial INTEGER, new_amount_rial INTEGER,
          old_description TEXT, new_description TEXT, reason TEXT, created_at TEXT NOT NULL)''');
        await db.execute('''CREATE TABLE expense_correction_vouchers (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          voucher_number TEXT NOT NULL UNIQUE,
          expense_id INTEGER NOT NULL,
          source_period_id INTEGER NOT NULL,
          effect_period_id INTEGER NOT NULL,
          movement_id INTEGER,
          original_document_number TEXT NOT NULL,
          original_amount_rial INTEGER NOT NULL,
          corrected_amount_rial INTEGER NOT NULL,
          difference_rial INTEGER NOT NULL,
          reason TEXT NOT NULL,
          created_at TEXT NOT NULL,
          FOREIGN KEY(expense_id) REFERENCES expenses(id),
          FOREIGN KEY(source_period_id) REFERENCES petty_cash_periods(id),
          FOREIGN KEY(effect_period_id) REFERENCES petty_cash_periods(id),
          FOREIGN KEY(movement_id) REFERENCES cash_movements(id)
        )''');
        await db.execute('''CREATE TABLE petty_cash_periods (
          id INTEGER PRIMARY KEY AUTOINCREMENT, period_number TEXT NOT NULL UNIQUE,
          opened_at TEXT NOT NULL, closed_at TEXT, opening_balance_rial INTEGER NOT NULL,
          closing_balance_rial INTEGER, carry_forward_rial INTEGER NOT NULL DEFAULT 0,
          new_recharge_rial INTEGER NOT NULL DEFAULT 0,
          status TEXT NOT NULL CHECK (status IN ('open','closed')))''');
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


  static const int schemaVersion = _databaseVersion;

  Future<String> databaseFilePath() async {
    final dbPath = await getDatabasesPath();
    return p.join(dbPath, _databaseName);
  }

  /// Creates a transactionally consistent SQLite snapshot, including WAL data.
  Future<void> createConsistentSnapshot(String destinationPath) async {
    final db = await database;
    await db.rawQuery('PRAGMA wal_checkpoint(FULL)');
    final escaped = destinationPath.replaceAll("'", "''");
    await db.execute("VACUUM INTO '$escaped'");
  }

  /// Replace the live database only after the caller has validated the backup
  /// and created a safety snapshot of the current database.
  Future<void> restoreDatabaseFrom(String sourcePath) async {
    final source = File(sourcePath);
    if (!await source.exists() || await source.length() == 0) {
      throw StateError('فایل پشتیبان معتبر نیست یا خالی است.');
    }
    final db = await database;
    await db.rawQuery('PRAGMA wal_checkpoint(FULL)');
    await db.close();
    final targetPath = await databaseFilePath();
    for (final suffix in ['', '-wal', '-shm']) {
      final file = File('$targetPath$suffix');
      if (await file.exists()) await file.delete();
    }
    await source.copy(targetPath);
    // Re-open immediately to verify SQLite can read the restored database.
    final restored = await database;
    await restored.rawQuery('PRAGMA quick_check');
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
      final active = await txn.query('petty_cash_periods', where: "status = 'open'", orderBy: 'id DESC', limit: 1);
      if (active.isEmpty) throw StateError('تنخواه فعالی برای ثبت هزینه وجود ندارد. ابتدا تنخواه جدید صادر کنید.');
      final period = active.first;
      final periodId = period['id'] as int;
      // Validate against the real available cash in this period, inside the
      // same transaction as the insert so an over-budget expense cannot slip in.
      final movementRows = await txn.rawQuery(
        'SELECT COALESCE(SUM(amount_rial * direction), 0) AS net FROM cash_movements WHERE period_id = ?',
        [periodId],
      );
      final openingBalance = (period['opening_balance_rial'] as num).toInt();
      final movementNet = (movementRows.first['net'] as num).toInt();
      final availableBalance = openingBalance + movementNet;
      if (amountRial > availableBalance) {
        throw StateError(
          'موجودی تنخواه کافی نیست. مانده قابل‌استفاده: $availableBalance ریال؛ مبلغ هزینه: $amountRial ریال.',
        );
      }
      final now = DateTime.now().toIso8601String();
      final countRows = await txn.rawQuery('SELECT COUNT(*) AS total FROM expenses');
      final nextNumber = (countRows.first['total'] as num).toInt() + 1;
      final documentNumber = 'H-${nextNumber.toString().padLeft(6, '0')}';
      final movementId = await txn.insert('cash_movements', {
        'movement_type': 'expense', 'amount_rial': amountRial, 'direction': -1,
        'occurred_at': expenseDate.toIso8601String(), 'period_id': periodId, 'reference_type': 'expense',
        'description': description.trim(), 'created_at': now,
      });
      return txn.insert('expenses', {
        'document_number': documentNumber, 'category_id': categoryId,
        'amount_rial': amountRial, 'expense_date': expenseDate.toIso8601String(),
        'description': description.trim(), 'payee': _nullableText(payee),
        'invoice_number': _nullableText(invoiceNumber), 'movement_id': movementId,
        'period_id': periodId, 'created_at': now,
      });
    });
  }


  Future<void> updateActiveExpense({
    required int expenseId, required int categoryId, required int amountRial,
    required DateTime expenseDate, required String description,
    String? payee, String? invoiceNumber, required String reason,
  }) async {
    if (amountRial <= 0) throw ArgumentError('مبلغ باید بیشتر از صفر باشد.');
    if (reason.trim().isEmpty) throw ArgumentError('دلیل اصلاح را وارد کنید.');
    final db = await database;
    await db.transaction((txn) async {
      final rows = await txn.query('expenses', where: 'id=? AND is_deleted=0', whereArgs: [expenseId], limit: 1);
      if (rows.isEmpty) throw StateError('سند هزینه پیدا نشد یا حذف شده است.');
      final old = rows.first;
      final periodId = (old['period_id'] as num).toInt();
      final periods = await txn.query('petty_cash_periods', where: 'id=?', whereArgs: [periodId], limit: 1);
      if (periods.isEmpty || periods.first['status'] != 'open') {
        throw StateError('اصلاح مستقیم فقط برای تنخواه فعال مجاز است؛ برای دوره بسته از سند اصلاحی استفاده کنید.');
      }
      final movementRows = await txn.rawQuery('SELECT COALESCE(SUM(amount_rial*direction),0) AS net FROM cash_movements WHERE period_id=?', [periodId]);
      final current = (periods.first['opening_balance_rial'] as num).toInt() + (movementRows.first['net'] as num).toInt();
      final oldAmount = (old['amount_rial'] as num).toInt();
      if (amountRial > current + oldAmount) throw StateError('موجودی برای مبلغ اصلاح‌شده کافی نیست.');
      final now = DateTime.now().toIso8601String();
      await txn.update('expenses', {
        'category_id': categoryId, 'amount_rial': amountRial,
        'expense_date': expenseDate.toIso8601String(), 'description': description.trim(),
        'payee': _nullableText(payee), 'invoice_number': _nullableText(invoiceNumber), 'updated_at': now,
      }, where: 'id=?', whereArgs: [expenseId]);
      await txn.update('cash_movements', {
        'amount_rial': amountRial, 'occurred_at': expenseDate.toIso8601String(), 'description': description.trim(),
      }, where: 'id=?', whereArgs: [old['movement_id']]);
      await txn.insert('expense_audit_log', {
        'expense_id': expenseId, 'period_id': periodId, 'action': 'edited',
        'old_amount_rial': oldAmount, 'new_amount_rial': amountRial,
        'old_description': old['description'], 'new_description': description.trim(),
        'reason': reason.trim(), 'created_at': now,
      });
    });
  }

  Future<void> deleteActiveExpense({required int expenseId, required String reason}) async {
    if (reason.trim().isEmpty) throw ArgumentError('دلیل حذف را وارد کنید.');
    final db = await database;
    await db.transaction((txn) async {
      final rows = await txn.query('expenses', where: 'id=? AND is_deleted=0', whereArgs: [expenseId], limit: 1);
      if (rows.isEmpty) throw StateError('سند هزینه پیدا نشد یا قبلاً حذف شده است.');
      final old = rows.first;
      final periodId = (old['period_id'] as num).toInt();
      final periods = await txn.query('petty_cash_periods', where: 'id=?', whereArgs: [periodId], limit: 1);
      if (periods.isEmpty || periods.first['status'] != 'open') {
        throw StateError('حذف مستقیم فقط برای تنخواه فعال مجاز است؛ برای دوره بسته از سند اصلاحی استفاده کنید.');
      }
      final amount = (old['amount_rial'] as num).toInt();
      final now = DateTime.now().toIso8601String();
      await txn.insert('cash_movements', {
        'movement_type': 'adjustment', 'amount_rial': amount, 'direction': 1,
        'occurred_at': now, 'period_id': periodId, 'reference_type': 'expense_void',
        'reference_id': expenseId, 'description': 'برگشت سند حذف‌شده: ${old['document_number']}', 'created_at': now,
      });
      await txn.update('expenses', {'is_deleted': 1, 'updated_at': now}, where: 'id=?', whereArgs: [expenseId]);
      await txn.insert('expense_audit_log', {
        'expense_id': expenseId, 'period_id': periodId, 'action': 'deleted',
        'old_amount_rial': amount, 'new_amount_rial': 0, 'old_description': old['description'],
        'new_description': null, 'reason': reason.trim(), 'created_at': now,
      });
    });
  }

  Future<String> correctClosedPeriodExpense({
    required int expenseId, required int correctedAmountRial, required String reason,
  }) async {
    if (correctedAmountRial <= 0) throw ArgumentError('مبلغ اصلاح‌شده باید بیشتر از صفر باشد.');
    if (reason.trim().isEmpty) throw ArgumentError('دلیل سند اصلاحی را وارد کنید.');
    final db = await database;
    return db.transaction<String>((txn) async {
      final rows = await txn.query('expenses', where: 'id=? AND is_deleted=0', whereArgs: [expenseId], limit: 1);
      if (rows.isEmpty) throw StateError('سند هزینه پیدا نشد.');
      final old = rows.first;
      final sourceId = (old['period_id'] as num).toInt();
      final source = await txn.query('petty_cash_periods', where: 'id=?', whereArgs: [sourceId], limit: 1);
      if (source.isEmpty || source.first['status'] != 'closed') throw StateError('این سند متعلق به تنخواه بسته‌شده نیست.');
      final activeRows = await txn.query('petty_cash_periods', where: "status='open'", orderBy: 'id DESC', limit: 1);
      if (activeRows.isEmpty) throw StateError('برای اثر مالی سند اصلاحی ابتدا تنخواه فعال صادر کنید.');
      final active = activeRows.first;
      final activeId = (active['id'] as num).toInt();
      final previousVouchers = await txn.query('expense_correction_vouchers',
        where: 'expense_id = ?', whereArgs: [expenseId], orderBy: 'id DESC', limit: 1);
      // Repeated corrections compare against the last corrected value, not the
      // immutable amount in the original closed-period expense.
      final oldAmount = previousVouchers.isEmpty
          ? (old['amount_rial'] as num).toInt()
          : (previousVouchers.first['corrected_amount_rial'] as num).toInt();
      final delta = correctedAmountRial - oldAmount;
      final now = DateTime.now().toIso8601String();
      if (delta > 0) {
        final netRows = await txn.rawQuery('SELECT COALESCE(SUM(amount_rial*direction),0) AS net FROM cash_movements WHERE period_id=?', [activeId]);
        final balance = (active['opening_balance_rial'] as num).toInt() + (netRows.first['net'] as num).toInt();
        if (delta > balance) throw StateError('موجودی تنخواه فعال برای این اصلاح کافی نیست.');
      }
      int? movementId;
      if (delta != 0) {
        movementId = await txn.insert('cash_movements', {
          'movement_type': 'adjustment', 'amount_rial': delta.abs(), 'direction': delta > 0 ? -1 : 1,
          'occurred_at': now, 'period_id': activeId, 'reference_type': 'closed_expense_correction',
          'reference_id': expenseId,
          'description': 'اصلاح سند ${old['document_number']} از تنخواه شماره ${source.first['period_number']}',
          'created_at': now,
        });
      }
      final sequenceRows = await txn.rawQuery(
        "SELECT COALESCE(MAX(id), 0) + 1 AS next_number FROM expense_correction_vouchers");
      final sequence = (sequenceRows.first['next_number'] as num).toInt();
      final voucherNumber = 'E-${sequence.toString().padLeft(6, '0')}';
      await txn.insert('expense_correction_vouchers', {
        'voucher_number': voucherNumber, 'expense_id': expenseId,
        'source_period_id': sourceId, 'effect_period_id': activeId,
        'movement_id': movementId, 'original_document_number': old['document_number'],
        'original_amount_rial': oldAmount, 'corrected_amount_rial': correctedAmountRial,
        'difference_rial': delta, 'reason': reason.trim(), 'created_at': now,
      });
      await txn.insert('expense_audit_log', {
        'expense_id': expenseId, 'period_id': sourceId, 'action': 'closed_period_correction',
        'old_amount_rial': oldAmount, 'new_amount_rial': correctedAmountRial,
        'old_description': old['description'], 'new_description': old['description'],
        'reason': reason.trim(), 'created_at': now,
      });
      return voucherNumber;
    });
  }

  Future<List<Map<String, Object?>>> correctionVouchersForPeriod(
      int periodId, {required bool sourcePeriod}) async {
    final db = await database;
    final column = sourcePeriod ? 'source_period_id' : 'effect_period_id';
    return db.query('expense_correction_vouchers',
      where: '$column = ?', whereArgs: [periodId], orderBy: 'id ASC');
  }

  Future<List<Map<String, Object?>>> pettyCashPeriodHistory() async {
    final db = await database;
    return db.rawQuery("""
      SELECT p.*,
        COALESCE((SELECT SUM(e.amount_rial) FROM expenses e WHERE e.period_id=p.id AND e.is_deleted=0),0)
          + COALESCE((SELECT SUM(v.difference_rial) FROM expense_correction_vouchers v WHERE v.effect_period_id=p.id),0) AS expense_total_rial,
        COALESCE((SELECT SUM(m.amount_rial*m.direction) FROM cash_movements m WHERE m.period_id=p.id),0) AS movement_net_rial
      FROM petty_cash_periods p ORDER BY p.id DESC
    """);
  }

  Future<Map<String, Object?>> pettyCashPeriodDetails(int periodId) async {
    final db = await database;
    final periods = await db.query('petty_cash_periods', where: 'id=?', whereArgs: [periodId], limit: 1);
    if (periods.isEmpty) throw StateError('تنخواه موردنظر پیدا نشد.');
    final result = Map<String, Object?>.from(periods.first);
    final expenses = await db.rawQuery("""
      SELECT e.*, c.name AS category_name FROM expenses e
      JOIN expense_categories c ON c.id=e.category_id
      WHERE e.period_id=? AND e.is_deleted=0 ORDER BY e.expense_date, e.id
    """, [periodId]);
    final totals = await db.rawQuery("""
      SELECT COALESCE(SUM(amount_rial*direction),0) AS net
      FROM cash_movements WHERE period_id=?
    """, [periodId]);
    final sourceCorrections = await db.rawQuery("""
      SELECT v.*, p.period_number AS effect_period_number
      FROM expense_correction_vouchers v
      JOIN petty_cash_periods p ON p.id = v.effect_period_id
      WHERE v.source_period_id = ? ORDER BY v.id ASC
    """, [periodId]);
    final effectCorrections = await db.rawQuery("""
      SELECT v.*, p.period_number AS source_period_number
      FROM expense_correction_vouchers v
      JOIN petty_cash_periods p ON p.id = v.source_period_id
      WHERE v.effect_period_id = ? ORDER BY v.id ASC
    """, [periodId]);
    result['expenses'] = expenses;
    result['correction_vouchers'] = sourceCorrections;
    result['effect_correction_vouchers'] = effectCorrections;
    final actualExpenseTotal = expenses.fold<int>(0, (sum, e) => sum + (e['amount_rial'] as num).toInt());
    final correctionNet = effectCorrections.fold<int>(0, (sum, v) => sum + ((v['difference_rial'] as num?)?.toInt() ?? 0));
    result['actual_expense_total_rial'] = actualExpenseTotal;
    result['correction_net_rial'] = correctionNet;
    result['expense_total_rial'] = actualExpenseTotal + correctionNet;
    result['current_balance_rial'] = (result['opening_balance_rial'] as num).toInt() + (totals.first['net'] as num).toInt();
    return result;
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
      final periodId = await txn.insert('petty_cash_periods', {
        'period_number': firstNumber.toString(), 'opened_at': now,
        'opening_balance_rial': balance, 'carry_forward_rial': 0,
        'new_recharge_rial': balance, 'status': 'open',
      });
      // Opening fund is captured in opening_balance_rial, so only later movements
      // belong to this period ledger; this prevents counting the initial fund twice.
      await txn.update('cash_movements', {'period_id': periodId},
          where: 'period_id IS NULL AND movement_type != ?', whereArgs: ['opening_fund']);
      await txn.update('expenses', {'period_id': periodId}, where: 'period_id IS NULL');
    });
  }

  Future<Map<String, Object?>> activePeriodSummary() async {
    final db = await database;
    final rows = await db.rawQuery("""
      SELECT p.*, COALESCE((SELECT SUM(amount_rial) FROM expenses e WHERE e.period_id=p.id AND e.is_deleted=0),0)
        + COALESCE((SELECT SUM(difference_rial) FROM expense_correction_vouchers v WHERE v.effect_period_id=p.id),0) AS expense_total_rial,
      COALESCE((SELECT SUM(amount_rial * direction) FROM cash_movements m WHERE m.period_id=p.id),0) AS movement_net_rial
      FROM petty_cash_periods p WHERE p.status='open' ORDER BY p.id DESC LIMIT 1
    """);
    if (rows.isEmpty) throw StateError('تنخواه فعالی وجود ندارد.');
    final row = Map<String, Object?>.from(rows.first);
    row['current_balance_rial'] = (row['opening_balance_rial'] as num).toInt() + (row['movement_net_rial'] as num).toInt();
    final previous = await db.rawQuery("""
      SELECT p.period_number, p.closing_balance_rial,
        COALESCE((SELECT SUM(e.amount_rial) FROM expenses e WHERE e.period_id=p.id AND e.is_deleted=0),0) AS previous_expense_total_rial
      FROM petty_cash_periods p WHERE p.status='closed' ORDER BY p.id DESC LIMIT 1
    """);
    if (previous.isNotEmpty) {
      row['previous_period_number'] = previous.first['period_number'];
      row['previous_closing_balance_rial'] = previous.first['closing_balance_rial'];
      row['previous_expense_total_rial'] = previous.first['previous_expense_total_rial'];
    } else {
      row['previous_period_number'] = null;
      row['previous_closing_balance_rial'] = null;
      row['previous_expense_total_rial'] = 0;
    }
    return row;
  }

  Future<Map<String, Object?>> periodClosePreview() async {
    final summary = await activePeriodSummary();
    final db = await database;
    final expenses = await db.rawQuery("""SELECT e.*, c.name AS category_name FROM expenses e JOIN expense_categories c ON c.id=e.category_id WHERE e.period_id=? AND e.is_deleted=0 ORDER BY e.expense_date, e.id""", [summary['id']]);
    final corrections = await db.query('expense_correction_vouchers',
      where: 'effect_period_id = ?', whereArgs: [summary['id']], orderBy: 'id ASC');
    summary['expenses'] = expenses;
    summary['effect_correction_vouchers'] = corrections;
    return summary;
  }

  Future<void> closeCurrentPettyCashPeriod() async {
    final db = await database;
    await db.transaction((txn) async {
      final rows = await txn.query('petty_cash_periods', where: "status='open'", orderBy: 'id DESC', limit: 1);
      if (rows.isEmpty) throw StateError('تنخواه فعالی برای بستن وجود ندارد.');
      final period = rows.first; final id = period['id'] as int;
      final net = await txn.rawQuery("SELECT COALESCE(SUM(amount_rial * direction),0) AS n FROM cash_movements WHERE period_id=?", [id]);
      final closing = (period['opening_balance_rial'] as num).toInt() + (net.first['n'] as num).toInt();
      await txn.update('petty_cash_periods', {'closed_at': DateTime.now().toIso8601String(), 'closing_balance_rial': closing, 'status': 'closed'}, where: 'id=?', whereArgs: [id]);
    });
  }

  Future<int> startNextPettyCashPeriod({required int newRechargeRial}) async {
    if (newRechargeRial < 0) throw ArgumentError('مبلغ شارژ نمی‌تواند منفی باشد.');
    final db = await database;
    return db.transaction((txn) async {
      final rows = await txn.query('petty_cash_periods', where: "status='closed'", orderBy: 'id DESC', limit: 1);
      if (rows.isEmpty) throw StateError('ابتدا تنخواه قبلی را ببندید.');
      final previous = rows.first;
      final carry = (previous['closing_balance_rial'] as num?)?.toInt() ?? 0;
      final number = int.tryParse(previous['period_number'] as String);
      if (number == null || number < 1 || number >= 2147483647) throw StateError('شماره تنخواه قبلی معتبر نیست.');
      final now = DateTime.now().toIso8601String();
      final newId = await txn.insert('petty_cash_periods', {'period_number': (number+1).toString(), 'opened_at': now, 'opening_balance_rial': carry, 'carry_forward_rial': carry, 'new_recharge_rial': newRechargeRial, 'status': 'open'});
      if (newRechargeRial > 0) await txn.insert('cash_movements', {'movement_type':'replenishment','amount_rial':newRechargeRial,'direction':1,'occurred_at':now,'period_id':newId,'description':'شارژ جدید تنخواه','created_at':now});
      return newId;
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
