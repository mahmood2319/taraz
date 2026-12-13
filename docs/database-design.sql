-- Taraz schema reference. All monetary values are integer Rials.
-- ISO-8601 Gregorian dates are stored; Persian dates are presentation/input.
-- cash_movements is the single source of truth for the cash balance.
-- direction: +1 increases cash, -1 decreases cash.

CREATE TABLE expense_categories (
  id INTEGER PRIMARY KEY,
  name TEXT NOT NULL UNIQUE,
  is_active INTEGER NOT NULL DEFAULT 1
);

CREATE TABLE cash_movements (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  movement_type TEXT NOT NULL,
  amount_rial INTEGER NOT NULL CHECK (amount_rial > 0),
  direction INTEGER NOT NULL CHECK (direction IN (-1, 1)),
  occurred_at TEXT NOT NULL,
  reference_type TEXT,
  reference_id INTEGER,
  description TEXT,
  created_at TEXT NOT NULL
);

CREATE TABLE expenses (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  document_number TEXT NOT NULL UNIQUE,
  category_id INTEGER NOT NULL REFERENCES expense_categories(id),
  amount_rial INTEGER NOT NULL CHECK (amount_rial > 0),
  expense_date TEXT NOT NULL,
  description TEXT NOT NULL,
  payee TEXT,
  invoice_number TEXT,
  movement_id INTEGER NOT NULL UNIQUE REFERENCES cash_movements(id),
  created_at TEXT NOT NULL,
  updated_at TEXT
);

CREATE TABLE petty_cash_periods (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  period_number TEXT NOT NULL UNIQUE,
  opened_at TEXT NOT NULL,
  closed_at TEXT,
  opening_balance_rial INTEGER NOT NULL,
  closing_balance_rial INTEGER,
  status TEXT NOT NULL CHECK (status IN ('open', 'closed'))
);

CREATE TABLE settlements (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  period_id INTEGER NOT NULL REFERENCES petty_cash_periods(id),
  submitted_amount_rial INTEGER NOT NULL DEFAULT 0,
  approved_amount_rial INTEGER,
  received_amount_rial INTEGER,
  submitted_at TEXT,
  approved_at TEXT,
  received_at TEXT,
  accounting_reference TEXT,
  notes TEXT
);

CREATE TABLE app_settings (
  setting_key TEXT PRIMARY KEY,
  setting_value TEXT NOT NULL,
  updated_at TEXT NOT NULL
);
