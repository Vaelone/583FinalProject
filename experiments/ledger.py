"""Persistent conservative reservations for model dispatches (amounts in microdollars).

"""
import json
import sqlite3
import time


class BudgetExceeded(Exception):
    pass


class Ledger:
    def __init__(self, path, cap_usd=10, prior_usd=1):
        self.path = str(path)
        self.cap = round(cap_usd * 1_000_000)
        self.prior = round(prior_usd * 1_000_000)
        with sqlite3.connect(self.path) as db:
            db.execute('CREATE TABLE IF NOT EXISTS reservations (id INTEGER PRIMARY KEY, operation TEXT NOT NULL, amount INTEGER NOT NULL, state TEXT NOT NULL, created REAL NOT NULL)')
            db.execute('CREATE TABLE IF NOT EXISTS dispatches (id INTEGER PRIMARY KEY REFERENCES reservations(id), model TEXT NOT NULL, bound INTEGER NOT NULL, usage TEXT, error TEXT)')
            db.execute('CREATE TABLE IF NOT EXISTS settings (id INTEGER PRIMARY KEY CHECK(id=1), cap INTEGER NOT NULL, prior INTEGER NOT NULL)')
            db.execute('INSERT OR IGNORE INTO settings VALUES (1, ?, ?)', (self.cap, self.prior))
            if db.execute('SELECT cap, prior FROM settings WHERE id=1').fetchone() != (self.cap, self.prior):
                raise ValueError('ledger configuration mismatch')

    def reserve(self, operation, amount_microdollars, *, model=None):
        if not isinstance(amount_microdollars, int) or amount_microdollars <= 0:
            raise ValueError('reservation must be a positive integer')
        with sqlite3.connect(self.path, timeout=30, isolation_level=None) as db:
            db.execute('BEGIN IMMEDIATE')
            total = db.execute('SELECT COALESCE(SUM(amount), 0) FROM reservations').fetchone()[0]
            if total + self.prior + amount_microdollars > self.cap:
                db.rollback()
                raise BudgetExceeded('insufficient remaining budget')
            cursor = db.execute('INSERT INTO reservations (operation, amount, state, created) VALUES (?, ?, ?, ?)', (operation, amount_microdollars, 'reserved', time.time()))
            if model is not None:
                db.execute('INSERT INTO dispatches(id, model, bound) VALUES (?, ?, ?)',
                           (cursor.lastrowid, model, amount_microdollars))
            db.commit()
            return cursor.lastrowid

    def reconcile(self, reservation, actual_microdollars, *, usage=None):
        if not isinstance(actual_microdollars, int) or actual_microdollars < 0:
            raise ValueError('actual cost must be a nonnegative integer')
        with sqlite3.connect(self.path, timeout=30, isolation_level=None) as db:
            db.execute('BEGIN IMMEDIATE')
            row = db.execute('SELECT amount, state FROM reservations WHERE id=?', (reservation,)).fetchone()
            if row is None or row[1] != 'reserved' or actual_microdollars > row[0]:
                db.rollback()
                raise ValueError('invalid reconciliation')
            db.execute('UPDATE reservations SET amount=?, state=? WHERE id=?', (actual_microdollars, 'reconciled', reservation))
            if usage is not None:
                db.execute('UPDATE dispatches SET usage=? WHERE id=?', (json.dumps(usage), reservation))
            db.commit()

    def note_error(self, reservation, error):
        with sqlite3.connect(self.path) as db:
            db.execute('UPDATE dispatches SET error=? WHERE id=?', (error, reservation))
