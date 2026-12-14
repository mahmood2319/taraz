import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:sqflite/sqflite.dart';

import 'data/app_database.dart';

class TarazBackupService {
  TarazBackupService._();
  static final instance = TarazBackupService._();

  static const _format = 'TARAZ_BACKUP';
  static const _formatVersion = 1;
  static const _appVersion = '1.0.1+2';
  static const _iterations = 210000;

  final _kdf = Pbkdf2(macAlgorithm: Hmac.sha256(), iterations: _iterations, bits: 256);
  final _aes = AesGcm.with256bits();

  Future<Directory> _backupDirectory() async {
    final root = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(root.path, 'taraz_backups'));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  String _stamp() => DateTime.now().toUtc().toIso8601String().replaceAll(':', '-').replaceAll('.', '-');

  Future<File> _makePrivateSnapshot({String prefix = 'automatic'}) async {
    final dir = await _backupDirectory();
    final file = File(p.join(dir.path, '${prefix}_${_stamp()}.sqlite'));
    await AppDatabase.instance.createConsistentSnapshot(file.path);
    final snapshots = dir.listSync().whereType<File>()
        .where((f) => f.path.endsWith('.sqlite')).toList()
      ..sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
    for (final old in snapshots.skip(7)) {
      try { await old.delete(); } catch (_) {}
    }
    return file;
  }

  Future<void> ensureDailySnapshot() async {
    try {
      final dir = await _backupDirectory();
      final snapshots = dir.listSync().whereType<File>()
          .where((f) => p.basename(f.path).startsWith('automatic_') && f.path.endsWith('.sqlite'))
          .toList()
        ..sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
      if (snapshots.isEmpty ||
          DateTime.now().difference(snapshots.first.lastModifiedSync()) >= const Duration(hours: 24)) {
        await _makePrivateSnapshot();
      }
    } catch (_) {
      // A failed background snapshot must never block app launch or normal work.
    }
  }

  Future<File> createEncryptedBackup(String password) async {
    _validatePassword(password);
    await _makePrivateSnapshot();
    final temp = await getTemporaryDirectory();
    final dbSnapshot = File(p.join(temp.path, 'taraz_export_${_stamp()}.sqlite'));
    try {
      await AppDatabase.instance.createConsistentSnapshot(dbSnapshot.path);
      final dbBytes = await dbSnapshot.readAsBytes();
      final digest = await Sha256().hash(dbBytes);
      final payload = jsonEncode({
        'format': _format,
        'format_version': _formatVersion,
        'app_version': _appVersion,
        'schema_version': AppDatabase.schemaVersion,
        'created_at': DateTime.now().toUtc().toIso8601String(),
        'sha256': base64Encode(digest.bytes),
        'database_base64': base64Encode(dbBytes),
      });
      final salt = _aes.newNonce();
      final nonce = _aes.newNonce();
      final key = await _kdf.deriveKey(secretKey: SecretKey(utf8.encode(password)), nonce: salt);
      final box = await _aes.encrypt(utf8.encode(payload), secretKey: key, nonce: nonce);
      final envelope = jsonEncode({
        'format': _format, 'format_version': _formatVersion,
        'kdf': 'PBKDF2-HMAC-SHA256', 'iterations': _iterations,
        'cipher': 'AES-256-GCM',
        'salt': base64Encode(salt), 'nonce': base64Encode(box.nonce),
        'mac': base64Encode(box.mac.bytes), 'ciphertext': base64Encode(box.cipherText),
      });
      final output = File(p.join(temp.path, 'TARAZ_${_stamp()}.tarazbackup'));
      await output.writeAsString(envelope, flush: true);
      return output;
    } finally {
      if (await dbSnapshot.exists()) await dbSnapshot.delete();
    }
  }

  Future<void> shareEncryptedBackup(String password) async {
    final file = await createEncryptedBackup(password);
    await Share.shareXFiles([XFile(file.path, mimeType: 'application/octet-stream')],
      text: 'نسخه پشتیبان رمزگذاری‌شده برنامه تراز');
  }

  Future<void> restoreFromPicker(String password) async {
    _validatePassword(password);
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom, allowedExtensions: ['tarazbackup'], withData: true);
    if (picked == null || picked.files.isEmpty) return;
    final selected = picked.files.single;
    final bytes = selected.bytes ??
        (selected.path == null ? null : await File(selected.path!).readAsBytes());
    if (bytes == null || bytes.isEmpty) throw StateError('خواندن فایل پشتیبان ممکن نشد.');

    final envelope = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    if (envelope['format'] != _format || envelope['format_version'] != _formatVersion ||
        envelope['cipher'] != 'AES-256-GCM' || envelope['kdf'] != 'PBKDF2-HMAC-SHA256') {
      throw StateError('قالب فایل پشتیبان تراز معتبر یا پشتیبانی‌شده نیست.');
    }
    final salt = base64Decode(envelope['salt'] as String);
    final nonce = base64Decode(envelope['nonce'] as String);
    final mac = Mac(base64Decode(envelope['mac'] as String));
    final cipherText = base64Decode(envelope['ciphertext'] as String);
    final key = await _kdf.deriveKey(secretKey: SecretKey(utf8.encode(password)), nonce: salt);
    late final List<int> clear;
    try {
      clear = await _aes.decrypt(SecretBox(cipherText, nonce: nonce, mac: mac), secretKey: key);
    } on SecretBoxAuthenticationError {
      throw StateError('رمز عبور اشتباه است یا فایل پشتیبان دستکاری شده است.');
    }
    final payload = jsonDecode(utf8.decode(clear)) as Map<String, dynamic>;
    if (payload['format'] != _format || payload['format_version'] != _formatVersion) {
      throw StateError('ساختار اطلاعات داخل فایل پشتیبان معتبر نیست.');
    }
    final schema = (payload['schema_version'] as num?)?.toInt() ?? 0;
    if (schema < 1 || schema > AppDatabase.schemaVersion) {
      throw StateError('نسخه ساختار پایگاه داده با این نسخه تراز سازگار نیست.');
    }
    final dbBytes = base64Decode(payload['database_base64'] as String);
    final digest = await Sha256().hash(dbBytes);
    if (base64Encode(digest.bytes) != payload['sha256']) {
      throw StateError('کنترل سلامت فایل پشتیبان ناموفق بود.');
    }

    final temp = await getTemporaryDirectory();
    final restoreFile = File(p.join(temp.path, 'taraz_restore_${_stamp()}.sqlite'));
    await restoreFile.writeAsBytes(dbBytes, flush: true);
    try {
      final checkDb = await openDatabase(restoreFile.path, readOnly: true);
      try {
        final result = await checkDb.rawQuery('PRAGMA quick_check');
        if (result.isEmpty || result.first.values.first != 'ok') {
          throw StateError('پایگاه داده داخل فایل پشتیبان سالم نیست.');
        }
      } finally {
        await checkDb.close();
      }
      await _makePrivateSnapshot(prefix: 'before_restore');
      await AppDatabase.instance.restoreDatabaseFrom(restoreFile.path);
    } finally {
      if (await restoreFile.exists()) await restoreFile.delete();
    }
  }

  void _validatePassword(String password) {
    if (password.trim().length < 8) throw ArgumentError('رمز پشتیبان باید دست‌کم ۸ نویسه داشته باشد.');
  }
}

class BackupRestorePage extends StatefulWidget {
  const BackupRestorePage({super.key});
  @override
  State<BackupRestorePage> createState() => _BackupRestorePageState();
}

class _BackupRestorePageState extends State<BackupRestorePage> {
  final _password = TextEditingController();
  final _confirmPassword = TextEditingController();
  bool _busy = false;
  String? _lastStatus;

  @override
  void dispose() { _password.dispose(); _confirmPassword.dispose(); super.dispose(); }

  Future<void> _run(Future<void> Function() action, String success) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
      if (mounted) setState(() => _lastStatus = success);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('عملیات انجام نشد: $e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _export() async {
    if (_password.text.trim().length < 8) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('رمز پشتیبان باید حداقل ۸ نویسه باشد.')));
      return;
    }
    if (_password.text != _confirmPassword.text) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('تکرار رمز عبور با رمز اصلی یکسان نیست.')));
      return;
    }
    await _run(
      () => TarazBackupService.instance.shareEncryptedBackup(_password.text),
      'فایل پشتیبان آماده و برای اشتراک‌گذاری ارسال شد.');
  }

  Future<void> _restore() async {
    if (_password.text.trim().length < 8) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('برای بازیابی، رمز پشتیبان حداقل ۸ نویسه‌ای را وارد کنید.')));
      return;
    }
    final approved = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('تأیید بازیابی اطلاعات'),
      content: const Text('اطلاعات فعلی با اطلاعات فایل پشتیبان جایگزین می‌شود. پیش از جایگزینی، تراز یک نسخه اضطراری از اطلاعات فعلی نگه می‌دارد. پس از بازیابی، برنامه را ببندید و دوباره باز کنید. ادامه می‌دهید؟'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('انصراف')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('بله، بازیابی کن')),
      ],
    ));
    if (approved != true) return;
    await _run(() => TarazBackupService.instance.restoreFromPicker(_password.text),
      'بازیابی انجام شد. لطفاً برنامه را ببندید و دوباره باز کنید.');
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('پشتیبان‌گیری و بازیابی')),
    body: ListView(padding: const EdgeInsets.all(16), children: [
      Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Icon(Icons.shield_outlined, size: 42, color: Color(0xFFB56A45)),
          const SizedBox(height: 10),
          const Text('نسخه پشتیبان رمزگذاری‌شده', textAlign: TextAlign.center,
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
          const SizedBox(height: 8),
          const Text('فایل خروجی با رمز عبور شما محافظت می‌شود. آن را در فضای ابری، رایانه، حافظه جانبی یا محل امن دیگری نگهداری کنید. رمز را فراموش نکنید؛ بدون آن بازیابی ممکن نیست.', textAlign: TextAlign.center),
          const SizedBox(height: 14),
          TextField(controller: _password, obscureText: true,
            decoration: const InputDecoration(labelText: 'رمز عبور پشتیبان',
              helperText: 'حداقل ۸ نویسه؛ برای بازیابی دقیقاً همین رمز لازم است.',
              border: OutlineInputBorder())),
          const SizedBox(height: 10),
          TextField(controller: _confirmPassword, obscureText: true,
            decoration: const InputDecoration(labelText: 'تکرار رمز برای ساخت پشتیبان',
              border: OutlineInputBorder())),
          const SizedBox(height: 14),
          FilledButton.icon(
            onPressed: _busy ? null : _export,
            icon: const Icon(Icons.cloud_upload_outlined),
            label: const Text('ساخت و ارسال فایل پشتیبان')),
          const SizedBox(height: 8),
          OutlinedButton.icon(onPressed: _busy ? null : _restore,
            icon: const Icon(Icons.restore), label: const Text('بازیابی از فایل پشتیبان')),
          if (_busy) ...[
            const SizedBox(height: 14), const LinearProgressIndicator(),
            const SizedBox(height: 6),
            const Text('لطفاً صبر کنید؛ اطلاعات در حال پردازش است.', textAlign: TextAlign.center),
          ],
          if (_lastStatus != null) ...[
            const SizedBox(height: 12),
            Text(_lastStatus!, style: const TextStyle(color: Colors.green, fontWeight: FontWeight.w700)),
          ],
        ]))),
      const SizedBox(height: 10),
      const Card(child: Padding(padding: EdgeInsets.all(14), child: Column(
        crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('حفاظت خودکار روی گوشی', style: TextStyle(fontWeight: FontWeight.w800)),
          SizedBox(height: 6),
          Text('تراز پیش از ساخت خروجی و پیش از بازیابی، یک تصویر سازگار از پایگاه داده در فضای خصوصی برنامه ذخیره می‌کند و حداکثر ۷ نسخه اخیر را نگه می‌دارد. این نسخه‌های داخلی با حذف برنامه ممکن است پاک شوند؛ برای نگهداری بیرون از گوشی، فایل رمزگذاری‌شده را نیز صادر کنید.'),
        ]))),
    ]),
  );
}
