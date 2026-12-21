/// Versioned JSON backup of user-configurable Powwot settings.
///
/// The IMAP password is included only when [SettingsBackup.encode] is called
/// with `includePassword: true`. It is written as plain text; the file is not
/// encrypted. Subject phrases and alarm vibration are not settings — they are
/// fixed in the app — so they are not part of the backup.
library;

import 'dart:convert';

import 'config.dart';

/// Thrown when a backup cannot be encoded or imported. [message] is safe to
/// show in the UI and never includes a password.
class SettingsBackupException implements Exception {
  SettingsBackupException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// A validated backup ready to write to storage.
class SettingsRestorePlan {
  const SettingsRestorePlan({
    required this.config,
    required this.includesPassword,
    this.password,
    this.exportedAt,
  });

  final AppConfig config;

  /// True only when the file explicitly included a password and it was kept.
  final bool includesPassword;

  /// The password to store, or null when [includesPassword] is false.
  /// A password field on a file that says it does not include one is ignored.
  final String? password;

  /// Informational timestamp from the file, when it was a string.
  final String? exportedAt;
}

class SettingsBackup {
  static const int schemaVersion = 1;
  static const String appId = 'powwot';

  /// Encodes [config]. When [includePassword] is false, [password] is ignored
  /// and does not appear in the result.
  static String encode({
    required AppConfig config,
    required bool includePassword,
    String? password,
    DateTime? exportedAt,
  }) {
    if (includePassword && (password == null || password.isEmpty)) {
      throw SettingsBackupException(
        'No IMAP password is available to include. Export without the password, or enter the password first.',
      );
    }
    final mailbox = config.mailbox.trim();
    final root = <String, Object?>{
      'schemaVersion': schemaVersion,
      'app': appId,
      'exportedAt': (exportedAt ?? DateTime.now()).toUtc().toIso8601String(),
      'includesPassword': includePassword,
      if (includePassword) 'password': password,
      'settings': <String, Object?>{
        'host': config.host.trim(),
        'port': config.port,
        'useSsl': config.useSsl,
        'username': config.username.trim(),
        'mailbox': mailbox.isEmpty ? 'INBOX' : mailbox,
        'pollSeconds': config.pollSeconds,
        'rampSeconds': config.rampSeconds,
        'autoStopMinutes': config.autoStopMinutes,
        'toneUri': config.toneUri.trim(),
        'toneName': config.toneName.trim(),
        'maxAlarmStream': config.maxAlarmStream,
        'keepCpuAwake': config.keepCpuAwake,
      },
    };
    return '${const JsonEncoder.withIndent('  ').convert(root)}\n';
  }

  /// Parses [raw]. Throws [SettingsBackupException] without changing storage.
  static SettingsRestorePlan parse(String raw) {
    final trimmed = raw.replaceFirst(RegExp(r'^\uFEFF'), '').trim();
    if (trimmed.isEmpty) {
      throw SettingsBackupException('The file is empty.');
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(trimmed);
    } on FormatException {
      throw SettingsBackupException('This file is not valid JSON.');
    }
    if (decoded is! Map) {
      throw SettingsBackupException(
        'This file is not a Powwot settings backup.',
      );
    }
    final root = _stringKeyed(decoded);
    if (root['app'] != appId) {
      throw SettingsBackupException(
        'This file is not a Powwot settings backup.',
      );
    }
    final version = root['schemaVersion'];
    if (version is! int) {
      throw SettingsBackupException(
        root.containsKey('schemaVersion')
            ? 'schemaVersion must be a whole number.'
            : 'This backup has no schema version, so it cannot be imported.',
      );
    }
    if (version != schemaVersion) {
      throw SettingsBackupException(
        version > schemaVersion
            ? 'This backup uses schema version $version, which this version of Powwot cannot import. Update Powwot and try again.'
            : 'This backup uses schema version $version, which this version of Powwot does not support.',
      );
    }
    if (root.containsKey('exportedAt') && root['exportedAt'] is! String) {
      throw SettingsBackupException('exportedAt must be a timestamp string.');
    }
    final settingsRaw = root['settings'];
    if (settingsRaw is! Map) {
      throw SettingsBackupException(
        root.containsKey('settings')
            ? "This backup's settings are not in a recognized format."
            : 'This backup has no settings.',
      );
    }
    final config = _configFrom(settingsRaw);
    if (root['includesPassword'] is! bool) {
      throw SettingsBackupException(
        'This backup must say whether it includes the IMAP password (includesPassword true or false).',
      );
    }
    final includesPassword = root['includesPassword'] as bool;
    String? password;
    if (includesPassword) {
      final value = root['password'];
      if (value is! String || value.isEmpty) {
        throw SettingsBackupException(
          'This backup says it includes a password, but the password is missing.',
        );
      }
      password = value;
    }
    return SettingsRestorePlan(
      config: config,
      includesPassword: includesPassword,
      password: password,
      exportedAt: root['exportedAt'] as String?,
    );
  }
}

/// `powwot-settings-YYYYMMDD.json` in the local timezone.
String suggestedSettingsFileName(DateTime now) {
  final l = now.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return 'powwot-settings-${l.year}${two(l.month)}${two(l.day)}.json';
}

String describeExportResult({
  required String fileName,
  required bool includedPassword,
}) {
  if (includedPassword) {
    return 'Saved $fileName. The file contains the IMAP password in plain text. Keep it private, and delete it after you restore.';
  }
  return 'Saved $fileName. The IMAP password was not included. Enter it again after you restore the backup.';
}

/// Summary shown after a successful restore.
String describeRestoreSummary(
  SettingsRestorePlan plan, {
  required bool keptExistingPassword,
}) {
  final c = plan.config;
  final who = c.username.isEmpty ? 'no username' : c.username;
  final where = c.host.isEmpty ? 'no host' : '${c.host}:${c.port}';
  final tls = c.useSsl ? 'SSL/TLS' : 'STARTTLS';
  final tone = c.toneUri.isEmpty
      ? 'bundled default tone'
      : (c.toneName.isEmpty ? 'a system tone' : c.toneName);
  final volume = c.maxAlarmStream
      ? 'Alarm volume is raised to max while ringing.'
      : 'Alarm volume is left unchanged while ringing.';
  final cpu = c.keepCpuAwake
      ? 'The CPU stays awake while monitoring.'
      : 'The CPU is not kept awake while monitoring.';
  final password = plan.includesPassword
      ? 'The IMAP password from the backup is now saved on this phone, encrypted in the Android keystore.'
      : keptExistingPassword
      ? 'This backup did not include the IMAP password. The password already saved on this phone was left unchanged.'
      : 'This backup did not include the IMAP password. Enter it above and tap Save settings. Monitoring stays off until a password is saved.';
  final lines = <String>[
    'Restored $who at $where ($tls), folder ${c.mailbox}.',
    'Poll every ${c.pollSeconds}s, volume ramp ${c.rampSeconds}s, auto-stop window ${c.autoStopMinutes} min, $tone.',
    volume,
    cpu,
    if (c.toneUri.isNotEmpty) 'If this alarm sound does not play on this phone, pick it again under Alarm sound.',
    password,
  ];
  return lines.join('\n');
}

/// Writes a plan that has already been validated. Does not parse.
Future<void> persistRestoredSettings(
  SettingsRestorePlan plan, {
  required Future<void> Function(AppConfig config) save,
  required Future<void> Function(String password) writePassword,
  required Future<void> Function(AppConfig config) onApplied,
}) async {
  if (plan.includesPassword) {
    final password = plan.password;
    if (password == null || password.isEmpty) {
      throw SettingsBackupException(
        'This backup says it includes a password, but the password is missing.',
      );
    }
  }
  await save(plan.config);
  if (plan.includesPassword) {
    await writePassword(plan.password!);
  }
  await onApplied(plan.config);
}

/// Parses [raw] and, only if it is valid, saves it. A parse error is thrown
/// before [save], [writePassword], or [onApplied] run.
Future<SettingsRestorePlan> importSettingsDocument(
  String raw, {
  required Future<void> Function(AppConfig config) save,
  required Future<void> Function(String password) writePassword,
  required Future<void> Function(AppConfig config) onApplied,
}) async {
  final plan = SettingsBackup.parse(raw);
  await persistRestoredSettings(
    plan,
    save: save,
    writePassword: writePassword,
    onApplied: onApplied,
  );
  return plan;
}

Map<String, Object?> _stringKeyed(Map<dynamic, dynamic> source) =>
    source.map((key, value) => MapEntry(key.toString(), value));

AppConfig _configFrom(Map<dynamic, dynamic> source) {
  final s = _stringKeyed(source);
  final mailbox = _reqString(
    s,
    'mailbox',
    missing: 'This backup is missing the folder.',
    invalid: 'Folder must be text.',
  );
  return AppConfig(
    host: _reqString(
      s,
      'host',
      missing: 'This backup is missing the IMAP host.',
      invalid: 'IMAP host must be text.',
    ),
    port: _reqInt(
      s,
      'port',
      min: 1,
      max: 65535,
      missing: 'This backup is missing the port.',
      invalid: 'Port must be a whole number from 1 to 65535.',
    ),
    useSsl: _reqBool(
      s,
      'useSsl',
      missing: 'This backup is missing SSL/TLS.',
      invalid: 'SSL/TLS must be true or false.',
    ),
    username: _reqString(
      s,
      'username',
      missing: 'This backup is missing the username.',
      invalid: 'Username must be text.',
    ),
    mailbox: mailbox.isEmpty ? 'INBOX' : mailbox,
    pollSeconds: _reqInt(
      s,
      'pollSeconds',
      min: 15,
      max: 3600,
      missing: 'This backup is missing the poll interval.',
      invalid: 'Poll interval must be a whole number from 15 to 3600 seconds.',
    ),
    rampSeconds: _reqInt(
      s,
      'rampSeconds',
      min: 0,
      max: 3600,
      missing: 'This backup is missing the volume ramp.',
      invalid: 'Volume ramp must be a whole number from 0 to 3600 seconds.',
    ),
    autoStopMinutes: _reqInt(
      s,
      'autoStopMinutes',
      min: 1,
      max: 10080,
      missing: 'This backup is missing the auto-stop window.',
      invalid:
          'Auto-stop window must be a whole number from 1 to 10080 minutes.',
    ),
    toneUri: _reqString(
      s,
      'toneUri',
      missing: 'This backup is missing the alarm sound.',
      invalid: 'Alarm sound must be text.',
    ),
    toneName: _reqString(
      s,
      'toneName',
      missing: 'This backup is missing the alarm sound name.',
      invalid: 'Alarm sound name must be text.',
    ),
    maxAlarmStream: _reqBool(
      s,
      'maxAlarmStream',
      missing: 'This backup is missing the alarm volume setting.',
      invalid: 'Alarm volume setting must be true or false.',
    ),
    keepCpuAwake: _reqBool(
      s,
      'keepCpuAwake',
      missing: 'This backup is missing the keep-awake setting.',
      invalid: 'Keep-awake setting must be true or false.',
    ),
  );
}

String _reqString(
  Map<String, Object?> s,
  String key, {
  required String missing,
  required String invalid,
}) {
  if (!s.containsKey(key)) throw SettingsBackupException(missing);
  final value = s[key];
  if (value is! String) throw SettingsBackupException(invalid);
  return value.trim();
}

int _reqInt(
  Map<String, Object?> s,
  String key, {
  required int min,
  required int max,
  required String missing,
  required String invalid,
}) {
  if (!s.containsKey(key)) throw SettingsBackupException(missing);
  final value = s[key];
  if (value is! int || value < min || value > max) {
    throw SettingsBackupException(invalid);
  }
  return value;
}

bool _reqBool(
  Map<String, Object?> s,
  String key, {
  required String missing,
  required String invalid,
}) {
  if (!s.containsKey(key)) throw SettingsBackupException(missing);
  final value = s[key];
  if (value is! bool) throw SettingsBackupException(invalid);
  return value;
}
