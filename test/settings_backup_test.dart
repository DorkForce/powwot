import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:powwot/src/config.dart';
import 'package:powwot/src/settings_backup.dart';
import 'package:powwot/src/settings_documents.dart';
import 'package:powwot/src/ui/settings_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

const _secret = 'pw-UNIQUE-9f3a';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferencesAsyncPlatform.instance =
      InMemorySharedPreferencesAsync.empty();

  setUp(() async {
    await SharedPreferencesAsync().clear();
  });

  group('export serialization', () {
    test('writes schemaVersion 1 and leaves the password out unless asked', () {
      final raw = SettingsBackup.encode(
        config: AppConfig(
          host: 'imap.example.com',
          username: 'you@example.com',
        ),
        includePassword: false,
        password: _secret,
        exportedAt: DateTime.utc(2026, 12, 21, 21, 31),
      );

      expect(
        raw.trim(),
        '''
{
  "schemaVersion": 1,
  "app": "powwot",
  "exportedAt": "2026-12-21T21:31:00.000Z",
  "includesPassword": false,
  "settings": {
    "host": "imap.example.com",
    "port": 993,
    "useSsl": true,
    "username": "you@example.com",
    "mailbox": "INBOX",
    "pollSeconds": 60,
    "rampSeconds": 300,
    "autoStopMinutes": 60,
    "toneUri": "",
    "toneName": "",
    "maxAlarmStream": true,
    "keepCpuAwake": true
  }
}
'''
            .trim(),
      );
      expect(raw.contains(_secret), isFalse);
      expect(jsonDecode(raw), isNot(contains('password')));
    });

    test('includes the password in plain text only when opted in', () {
      const password = 'päss word "quoted" \\\\';
      final raw = SettingsBackup.encode(
        config: AppConfig(
          host: 'imap.example.com',
          username: 'you@example.com',
        ),
        includePassword: true,
        password: password,
        exportedAt: DateTime.utc(2026, 12, 21, 21, 31),
      );
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      expect(decoded['includesPassword'], isTrue);
      expect(decoded['password'], password);

      final plan = SettingsBackup.parse(raw);
      expect(plan.includesPassword, isTrue);
      expect(plan.password, password);
      expect(plan.exportedAt, '2026-12-21T21:31:00.000Z');
    });

    test('refuses to claim a password was included when none is available', () {
      expect(
        () => SettingsBackup.encode(
          config: AppConfig(
            host: 'imap.example.com',
            username: 'you@example.com',
          ),
          includePassword: true,
          password: '',
        ),
        backupError('No IMAP password'),
      );
      expect(
        () => SettingsBackup.encode(
          config: AppConfig(
            host: 'imap.example.com',
            username: 'you@example.com',
          ),
          includePassword: true,
        ),
        backupError('No IMAP password'),
      );
    });

    test('trims text fields and treats a blank folder as INBOX', () {
      final raw = SettingsBackup.encode(
        config: AppConfig(
          host: '  imap.example.com  ',
          username: ' you@example.com ',
          mailbox: '   ',
        ),
        includePassword: false,
        exportedAt: DateTime.utc(2026, 1, 2, 3, 4, 5),
      );
      final settings =
          (jsonDecode(raw) as Map<String, dynamic>)['settings']
              as Map<String, dynamic>;
      expect(settings['host'], 'imap.example.com');
      expect(settings['username'], 'you@example.com');
      expect(settings['mailbox'], 'INBOX');
    });

    test('round-trips every user setting', () {
      final original = AppConfig(
        host: 'mail.example.com',
        port: 143,
        useSsl: false,
        username: 'you@example.com',
        mailbox: 'Alerts',
        pollSeconds: 30,
        rampSeconds: 0,
        autoStopMinutes: 15,
        toneUri: 'content://media/internal/audio/media/1',
        toneName: 'Beep',
        maxAlarmStream: false,
        keepCpuAwake: false,
      );
      final plan = SettingsBackup.parse(
        SettingsBackup.encode(
          config: original,
          includePassword: false,
          exportedAt: DateTime.utc(2026, 12, 21),
        ),
      );
      expectConfig(plan.config, original);
      expect(plan.includesPassword, isFalse);
      expect(plan.password, isNull);
    });

    test('names the file with the local date', () {
      expect(
        suggestedSettingsFileName(DateTime(2026, 12, 21, 9)),
        'powwot-settings-20261221.json',
      );
      expect(
        describeExportResult(
          fileName: 'powwot-settings-20261221.json',
          includedPassword: false,
        ),
        contains('was not included'),
      );
      expect(
        describeExportResult(
          fileName: 'powwot-settings-20261221.json',
          includedPassword: true,
        ),
        contains('plain text'),
      );
    });
  });

  group('import parsing', () {
    test(
      'rejects empty, malformed, and non-object files without echoing secrets',
      () {
        expect(() => SettingsBackup.parse(''), backupError('empty'));
        expect(() => SettingsBackup.parse('   \n'), backupError('empty'));
        expect(
          () => SettingsBackup.parse('[]'),
          backupError('not a Powwot settings backup'),
        );
        expect(
          () => SettingsBackup.parse('"powwot"'),
          backupError('not a Powwot settings backup'),
        );
        expect(
          () => SettingsBackup.parse('null'),
          backupError('not a Powwot settings backup'),
        );

        final broken = '{"schemaVersion": 1, "password": "$_secret"';
        expect(
          () => SettingsBackup.parse(broken),
          backupError('not valid JSON'),
        );
        try {
          SettingsBackup.parse(broken);
          fail('expected a parse error');
        } on SettingsBackupException catch (e) {
          expect(e.message.contains(_secret), isFalse);
          expect(e.toString().contains(_secret), isFalse);
        }
      },
    );

    test('rejects a different app or schema, including a newer one', () {
      final base = _decodedSample();
      base['app'] = 'other';
      expect(
        () => SettingsBackup.parse(jsonEncode(base)),
        backupError('not a Powwot settings backup'),
      );

      base['app'] = 'powwot';
      base.remove('schemaVersion');
      expect(
        () => SettingsBackup.parse(jsonEncode(base)),
        backupError('no schema version'),
      );

      base['schemaVersion'] = '1';
      expect(
        () => SettingsBackup.parse(jsonEncode(base)),
        backupError('whole number'),
      );

      base['schemaVersion'] = 1.5;
      expect(
        () => SettingsBackup.parse(jsonEncode(base)),
        backupError('whole number'),
      );

      base['schemaVersion'] = 2;
      expect(
        () => SettingsBackup.parse(jsonEncode(base)),
        backupError('Update Powwot'),
      );

      base['schemaVersion'] = 0;
      expect(
        () => SettingsBackup.parse(jsonEncode(base)),
        backupError('does not support'),
      );
    });

    test('rejects a missing or mistyped settings object', () {
      final base = _decodedSample();
      base.remove('settings');
      expect(
        () => SettingsBackup.parse(jsonEncode(base)),
        backupError('no settings'),
      );

      base['settings'] = [];
      expect(
        () => SettingsBackup.parse(jsonEncode(base)),
        backupError('not in a recognized format'),
      );
    });

    test('rejects missing and out-of-range fields', () {
      final settings = _sampleSettings();
      for (final entry in {
        'host': 'IMAP host',
        'port': 'port',
        'useSsl': 'SSL/TLS',
        'username': 'username',
        'mailbox': 'folder',
        'pollSeconds': 'poll interval',
        'rampSeconds': 'volume ramp',
        'autoStopMinutes': 'auto-stop window',
        'toneUri': 'alarm sound',
        'toneName': 'alarm sound name',
        'maxAlarmStream': 'alarm volume setting',
        'keepCpuAwake': 'keep-awake setting',
      }.entries) {
        final copy = Map<String, Object?>.from(settings);
        copy.remove(entry.key);
        expect(
          () => SettingsBackup.parse(_wrap(copy)),
          backupError(entry.value),
          reason: 'missing ${entry.key}',
        );
      }

      expect(
        () => SettingsBackup.parse(_wrap({...settings, 'port': '993'})),
        backupError('Port must be a whole number'),
      );
      expect(
        () => SettingsBackup.parse(_wrap({...settings, 'port': 0})),
        backupError('1 to 65535'),
      );
      expect(
        () => SettingsBackup.parse(_wrap({...settings, 'port': 65536})),
        backupError('1 to 65535'),
      );
      expect(
        () => SettingsBackup.parse(_wrap({...settings, 'port': 993.0})),
        backupError('whole number'),
      );
      expect(
        () => SettingsBackup.parse(_wrap({...settings, 'pollSeconds': 14})),
        backupError('15 to 3600'),
      );
      expect(
        () => SettingsBackup.parse(_wrap({...settings, 'pollSeconds': 3601})),
        backupError('15 to 3600'),
      );
      expect(
        () => SettingsBackup.parse(_wrap({...settings, 'rampSeconds': -1})),
        backupError('0 to 3600'),
      );
      expect(
        () => SettingsBackup.parse(_wrap({...settings, 'rampSeconds': true})),
        backupError('Volume ramp'),
      );
      expect(
        () => SettingsBackup.parse(_wrap({...settings, 'autoStopMinutes': 0})),
        backupError('1 to 10080'),
      );
      expect(
        () => SettingsBackup.parse(
          _wrap({...settings, 'autoStopMinutes': 10081}),
        ),
        backupError('1 to 10080'),
      );
      expect(
        () => SettingsBackup.parse(_wrap({...settings, 'useSsl': 'yes'})),
        backupError('true or false'),
      );
      expect(
        () => SettingsBackup.parse(_wrap({...settings, 'host': 5})),
        backupError('IMAP host must be text'),
      );
      expect(
        () => SettingsBackup.parse(_wrap({...settings, 'maxAlarmStream': 1})),
        backupError('Alarm volume setting'),
      );
      expect(
        () =>
            SettingsBackup.parse(_wrap({...settings, 'keepCpuAwake': 'true'})),
        backupError('Keep-awake setting'),
      );
    });

    test('accepts boundary values, a byte-order mark, and unknown keys', () {
      final settings = _sampleSettings()
        ..['port'] = 1
        ..['pollSeconds'] = 15
        ..['rampSeconds'] = 3600
        ..['autoStopMinutes'] = 10080
        ..['mailbox'] = '  '
        ..['host'] = '  imap.example.com  '
        ..['filters'] = ['ignored']
        ..['sender'] = 'nobody@example.com';
      final raw =
          '\uFEFF${_wrap(settings, extra: {'notes': 'hand edited', 'password': _secret})}';
      final plan = SettingsBackup.parse(raw);
      expect(plan.config.host, 'imap.example.com');
      expect(plan.config.port, 1);
      expect(plan.config.mailbox, 'INBOX');
      expect(plan.config.pollSeconds, 15);
      expect(plan.config.rampSeconds, 3600);
      expect(plan.config.autoStopMinutes, 10080);
      expect(plan.includesPassword, isFalse);
      expect(plan.password, isNull);
    });

    test('requires a password only when the file says it includes one', () {
      final withFlag = _decodedSample()..['includesPassword'] = true;
      expect(
        () => SettingsBackup.parse(jsonEncode(withFlag)),
        backupError('password is missing'),
      );

      withFlag['password'] = '';
      expect(
        () => SettingsBackup.parse(jsonEncode(withFlag)),
        backupError('password is missing'),
      );

      withFlag['password'] = 12;
      expect(
        () => SettingsBackup.parse(jsonEncode(withFlag)),
        backupError('password is missing'),
      );

      withFlag['password'] = '  $_secret  ';
      final plan = SettingsBackup.parse(jsonEncode(withFlag));
      expect(plan.password, '  $_secret  ');

      final missingFlag = _decodedSample()..remove('includesPassword');
      expect(
        () => SettingsBackup.parse(jsonEncode(missingFlag)),
        backupError('includesPassword'),
      );
    });

    test(
      'describes what was restored and when a password must be re-entered',
      () {
        final plan = SettingsBackup.parse(
          SettingsBackup.encode(
            config: AppConfig(
              host: 'imap.example.com',
              port: 993,
              username: 'you@example.com',
              mailbox: 'Alerts',
              pollSeconds: 45,
              rampSeconds: 120,
              autoStopMinutes: 30,
              toneUri: 'content://tone/1',
              toneName: 'Beep',
              maxAlarmStream: false,
              keepCpuAwake: false,
            ),
            includePassword: false,
            exportedAt: DateTime.utc(2026, 12, 21),
          ),
        );
        final fresh = describeRestoreSummary(plan, keptExistingPassword: false);
        expect(fresh, contains('you@example.com at imap.example.com:993'));
        expect(fresh, contains('folder Alerts'));
        expect(fresh, contains('Poll every 45s'));
        expect(fresh, contains('volume ramp 120s'));
        expect(fresh, contains('Beep'));
        expect(fresh, contains('left unchanged while ringing'));
        expect(fresh, contains('not kept awake'));
        expect(fresh, contains('pick it again'));
        expect(fresh, contains('Enter it above'));

        expect(
          describeRestoreSummary(plan, keptExistingPassword: true),
          contains('left unchanged'),
        );

        final withPassword = SettingsRestorePlan(
          config: plan.config,
          includesPassword: true,
          password: _secret,
        );
        final restored = describeRestoreSummary(
          withPassword,
          keptExistingPassword: false,
        );
        expect(restored, contains('encrypted in the Android keystore'));
        expect(restored.contains(_secret), isFalse);
      },
    );
  });

  group('round-trip persistence', () {
    test('a bad file does not write settings or the password', () async {
      await AppConfig(
        host: 'keep.example',
        username: 'keep@example.com',
        rampSeconds: 90,
      ).save();
      final events = <String>[];
      await expectLater(
        importSettingsDocument(
          '{"password": "$_secret"',
          save: (config) async {
            events.add('save');
            await config.save();
          },
          writePassword: (_) async => events.add('password'),
          onApplied: (_) async => events.add('applied'),
        ),
        backupError('not valid JSON'),
      );
      expect(events, isEmpty);
      final loaded = await AppConfig.load();
      expect(loaded.host, 'keep.example');
      expect(loaded.username, 'keep@example.com');
      expect(loaded.rampSeconds, 90);
      expect(await _prefsContain(_secret), isFalse);
    });

    test('saves every setting, reloads it, and notifies the monitor before any secret is stored in prefs', () async {
      await AppConfig(host: 'old.example', username: 'old@example.com').save();
      final imported = AppConfig(
        host: 'imap.example.com',
        port: 143,
        useSsl: false,
        username: 'you@example.com',
        mailbox: 'Alerts',
        pollSeconds: 30,
        rampSeconds: 100,
        autoStopMinutes: 15,
        toneUri: 'content://media/internal/audio/media/1',
        toneName: 'Beep',
        maxAlarmStream: false,
        keepCpuAwake: false,
      );
      final raw = SettingsBackup.encode(
        config: imported,
        includePassword: true,
        password: _secret,
        exportedAt: DateTime.utc(2026, 12, 21),
      );
      final events = <String>[];
      AppConfig? applied;
      await importSettingsDocument(
        raw,
        save: (config) async {
          events.add('save');
          await config.save();
        },
        writePassword: (password) async {
          events.add('password:$password');
        },
        onApplied: (config) async {
          events.add('applied');
          applied = config;
        },
      );

      expect(events, ['save', 'password:$_secret', 'applied']);
      expectConfig(applied!, imported);
      final loaded = await AppConfig.load();
      expectConfig(loaded, imported);
      expect(await _prefsContain(_secret), isFalse);
    });

    test(
      'an explicit ramp of 100 seconds survives the legacy default migration',
      () async {
        final raw = SettingsBackup.encode(
          config: AppConfig(
            host: 'imap.example.com',
            username: 'you@example.com',
            rampSeconds: 100,
          ),
          includePassword: false,
          exportedAt: DateTime.utc(2026, 12, 21),
        );
        await importSettingsDocument(
          raw,
          save: (config) => config.save(),
          writePassword: (_) async => fail('password should not be written'),
          onApplied: (_) async {},
        );
        expect((await AppConfig.load()).rampSeconds, 100);
      },
    );

    test(
      'a password field is ignored when the backup says it has none',
      () async {
        final decoded = _decodedSample();
        decoded['password'] = _secret;
        final writes = <String>[];
        final plan = await importSettingsDocument(
          jsonEncode(decoded),
          save: (config) => config.save(),
          writePassword: (password) async => writes.add(password),
          onApplied: (_) async {},
        );
        expect(plan.includesPassword, isFalse);
        expect(plan.password, isNull);
        expect(writes, isEmpty);
        expect((await AppConfig.load()).host, 'imap.example.com');
        expect(await _prefsContain(_secret), isFalse);
      },
    );

    test('stops before notifying the monitor when saving or the password write fails', () async {
      final raw = SettingsBackup.encode(
        config: AppConfig(
          host: 'imap.example.com',
          username: 'you@example.com',
        ),
        includePassword: true,
        password: _secret,
        exportedAt: DateTime.utc(2026, 12, 21),
      );
      final beforeSave = <String>[];
      await expectLater(
        importSettingsDocument(
          raw,
          save: (_) async => throw StateError('disk'),
          writePassword: (_) async => beforeSave.add('password'),
          onApplied: (_) async => beforeSave.add('applied'),
        ),
        throwsStateError,
      );
      expect(beforeSave, isEmpty);

      final afterSave = <String>[];
      await expectLater(
        importSettingsDocument(
          raw,
          save: (_) async => afterSave.add('save'),
          writePassword: (_) async => throw StateError('keystore'),
          onApplied: (_) async => afterSave.add('applied'),
        ),
        throwsStateError,
      );
      expect(afterSave, ['save']);
    });

    test('refuses a plan that claims to include a password but has none, before saving', () async {
      final saves = <String>[];
      await expectLater(
        persistRestoredSettings(
          SettingsRestorePlan(
            config: AppConfig(
              host: 'imap.example.com',
              username: 'you@example.com',
            ),
            includesPassword: true,
          ),
          save: (_) async => saves.add('save'),
          writePassword: (_) async => saves.add('password'),
          onApplied: (_) async => saves.add('applied'),
        ),
        backupError('password is missing'),
      );
      expect(saves, isEmpty);
    });
  });

  group('settings screen', () {
    testWidgets(
      'export leaves the password out until the switch is turned on',
      (tester) async {
        final passwords = _FakePasswords()..stored = _secret;
        final docs = _FakeDocuments();
        await _pumpSettings(
          tester,
          passwords: passwords,
          documents: docs,
          initial: AppConfig(
            host: 'imap.example.com',
            username: 'you@example.com',
            pollSeconds: 45,
          ),
        );

        await _scrollTo(tester, find.byKey(const Key('settings_export_button')));
        await tester.tap(find.byKey(const Key('settings_export_button')));
        await tester.pumpAndSettle();

        expect(find.text('Include IMAP password'), findsOneWidget);
        final toggle = tester.widget<SwitchListTile>(
          find.byKey(const Key('export_include_password')),
        );
        expect(toggle.value, isFalse);
        expect(find.byKey(const Key('export_password_warning')), findsNothing);

        await tester.tap(find.byKey(const Key('export_cancel')));
        await tester.pumpAndSettle();
        expect(docs.saved, isNull);

        await tester.tap(find.byKey(const Key('settings_export_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('export_confirm')));
        await tester.pumpAndSettle();

        expect(docs.saved, isNotNull);
        expect(docs.saved!.contains(_secret), isFalse);
        expect(
          docs.suggestedName,
          matches(RegExp(r'^powwot-settings-\d{8}\.json$')),
        );
        final decoded = jsonDecode(docs.saved!) as Map<String, dynamic>;
        expect(decoded['includesPassword'], isFalse);
        expect((decoded['settings'] as Map)['pollSeconds'], 45);
        expect(find.text('Settings exported'), findsOneWidget);
        expect(find.textContaining('was not included'), findsOneWidget);
        expect(find.textContaining(_secret), findsNothing);

        await tester.tap(find.byKey(const Key('settings_notice_ok')));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byType(TextFormField).at(3),
          'typed-secret',
        );
        await tester.tap(find.byKey(const Key('settings_export_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('export_include_password')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('export_password_warning')),
          findsOneWidget,
        );
        expect(
          tester.widget<Text>(find.byKey(const Key('export_password_warning'))).data,
          contains('unencrypted'),
        );
        await tester.tap(find.byKey(const Key('export_confirm')));
        await tester.pumpAndSettle();

        expect(docs.saved!.contains('typed-secret'), isTrue);
        expect(find.textContaining('plain text'), findsOneWidget);
        final shown = find.byType(Text).evaluate().map((element) {
          final text = element.widget as Text;
          return text.data ?? text.textSpan?.toPlainText() ?? '';
        }).join('\n');
        expect(shown.contains('typed-secret'), isFalse);
      },
    );

    testWidgets(
      'export can omit a password that is not saved, and blocks an invalid form',
      (tester) async {
        final docs = _FakeDocuments();
        await _pumpSettings(
          tester,
          passwords: _FakePasswords(),
          documents: docs,
          initial: AppConfig(
            host: 'imap.example.com',
            username: 'you@example.com',
          ),
        );
        await _scrollTo(tester, 
          find.byKey(const Key('settings_export_button')),
        );
        await tester.tap(find.byKey(const Key('settings_export_button')));
        await tester.pumpAndSettle();
        final toggle = tester.widget<SwitchListTile>(
          find.byKey(const Key('export_include_password')),
        );
        expect(toggle.onChanged, isNull);
        await tester.tap(find.byKey(const Key('export_confirm')));
        await tester.pumpAndSettle();
        expect(jsonDecode(docs.saved!)['includesPassword'], isFalse);

        await tester.tap(find.byKey(const Key('settings_notice_ok')));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextFormField).at(0), '');
        await tester.tap(find.byKey(const Key('settings_export_button')));
        await tester.pumpAndSettle();
        expect(find.text("Couldn't export settings"), findsOneWidget);
        expect(find.text('Include IMAP password'), findsNothing);
      },
    );

    testWidgets('a failed export does not show the password', (tester) async {
      final docs = _FakeDocuments()
        ..saveImpl = (name, contents) async {
          throw PlatformException(
            code: 'write_failed',
            message: 'Could not save the backup.',
          );
        };
      await _pumpSettings(
        tester,
        passwords: _FakePasswords()..stored = _secret,
        documents: docs,
        initial: AppConfig(
          host: 'imap.example.com',
          username: 'you@example.com',
        ),
      );
      await _scrollTo(tester, 
        find.byKey(const Key('settings_export_button')),
      );
      await tester.tap(find.byKey(const Key('settings_export_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('export_include_password')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('export_confirm')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Could not save the backup.'), findsOneWidget);
      expect(find.textContaining(_secret), findsNothing);
    });

    testWidgets(
      'malformed and cancelled imports leave the saved settings alone',
      (tester) async {
        final passwords = _FakePasswords()..stored = 'already-saved';
        final docs = _FakeDocuments()..nextOpen = '{';
        await _pumpSettings(
          tester,
          passwords: passwords,
          documents: docs,
          initial: AppConfig(
            host: 'keep.example',
            username: 'keep@example.com',
          ),
        );

        await _scrollTo(tester, 
          find.byKey(const Key('settings_import_button')),
        );
        await tester.tap(find.byKey(const Key('settings_import_button')));
        await tester.pumpAndSettle();
        expect(find.text("Couldn't import settings"), findsOneWidget);
        expect(find.textContaining('not valid JSON'), findsOneWidget);
        expect(_field(tester, 0), 'keep.example');
        expect((await AppConfig.load()).host, 'keep.example');
        expect(passwords.writes, isEmpty);

        await tester.tap(find.byKey(const Key('settings_notice_ok')));
        await tester.pumpAndSettle();
        docs.nextOpen = null;
        await tester.tap(find.byKey(const Key('settings_import_button')));
        await tester.pumpAndSettle();
        expect(find.text('Restore settings?'), findsNothing);
        expect(_field(tester, 0), 'keep.example');
      },
    );

    testWidgets('cancelling the restore confirmation writes nothing', (
      tester,
    ) async {
      final passwords = _FakePasswords();
      final docs = _FakeDocuments()
        ..nextOpen = SettingsBackup.encode(
          config: AppConfig(
            host: 'imap.example.com',
            username: 'you@example.com',
          ),
          includePassword: true,
          password: _secret,
          exportedAt: DateTime.utc(2026, 12, 21),
        );
      await _pumpSettings(
        tester,
        passwords: passwords,
        documents: docs,
        initial: AppConfig(host: 'keep.example', username: 'keep@example.com'),
      );
      await _scrollTo(tester, 
        find.byKey(const Key('settings_import_button')),
      );
      await tester.tap(find.byKey(const Key('settings_import_button')));
      await tester.pumpAndSettle();
      expect(find.textContaining('password in the backup'), findsOneWidget);
      await tester.tap(find.byKey(const Key('import_cancel')));
      await tester.pumpAndSettle();
      expect(_field(tester, 0), 'keep.example');
      expect(passwords.writes, isEmpty);
      expect((await AppConfig.load()).host, 'keep.example');
    });

    testWidgets(
      'import applies settings, refreshes the form, and reloads the monitor',
      (tester) async {
        final passwords = _FakePasswords();
        final applied = <AppConfig>[];
        final docs = _FakeDocuments()
          ..nextOpen = SettingsBackup.encode(
            config: AppConfig(
              host: 'imap.example.com',
              port: 143,
              useSsl: false,
              username: 'you@example.com',
              mailbox: 'Alerts',
              pollSeconds: 30,
              rampSeconds: 100,
              autoStopMinutes: 15,
              toneUri: 'content://tone/1',
              toneName: 'Beep',
              maxAlarmStream: false,
              keepCpuAwake: false,
            ),
            includePassword: false,
            exportedAt: DateTime.utc(2026, 12, 21),
          );
        await _pumpSettings(
          tester,
          passwords: passwords,
          documents: docs,
          applyRuntime: (config) async => applied.add(config),
          initial: AppConfig(
            host: 'old.example',
            username: 'old@example.com',
            keepCpuAwake: true,
          ),
        );
        await _scrollTo(tester, 
          find.byKey(const Key('settings_import_button')),
        );
        await tester.tap(find.byKey(const Key('settings_import_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('import_restore')));
        await tester.pumpAndSettle();

        expect(find.text('Settings restored'), findsOneWidget);
        expect(find.textContaining('Enter it above'), findsOneWidget);
        expect(passwords.writes, isEmpty);
        expect(_field(tester, 0), 'imap.example.com');
        expect(_field(tester, 1), '143');
        expect(_field(tester, 2), 'you@example.com');
        expect(_field(tester, 4), 'Alerts');
        expect(_field(tester, 5), '30');
        expect(_field(tester, 6), '100');
        expect(_field(tester, 7), '15');
        expect(applied, hasLength(1));
        expect(applied.single.keepCpuAwake, isFalse);
        expect(applied.single.toneUri, 'content://tone/1');
        expect(applied.single.maxAlarmStream, isFalse);
        final loaded = await AppConfig.load();
        expect(loaded.host, 'imap.example.com');
        expect(loaded.useSsl, isFalse);
        expect(loaded.rampSeconds, 100);
        expect(loaded.keepCpuAwake, isFalse);
      },
    );

    testWidgets(
      'import stores an opted-in password in the keystore path, not preferences',
      (tester) async {
        final passwords = _FakePasswords()..stored = 'old-password';
        final docs = _FakeDocuments()
          ..nextOpen = SettingsBackup.encode(
            config: AppConfig(
              host: 'imap.example.com',
              username: 'you@example.com',
            ),
            includePassword: true,
            password: _secret,
            exportedAt: DateTime.utc(2026, 12, 21),
          );
        await _pumpSettings(
          tester,
          passwords: passwords,
          documents: docs,
          initial: AppConfig(host: 'old.example', username: 'old@example.com'),
        );
        await _scrollTo(tester, 
          find.byKey(const Key('settings_import_button')),
        );
        await tester.tap(find.byKey(const Key('settings_import_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('import_restore')));
        await tester.pumpAndSettle();

        expect(passwords.writes, [_secret]);
        expect(passwords.stored, _secret);
        expect(
          find.textContaining('encrypted in the Android keystore'),
          findsOneWidget,
        );
        expect(find.textContaining(_secret), findsNothing);
        expect(_field(tester, 3), isEmpty);
        expect(await _prefsContain(_secret), isFalse);
        expect(find.textContaining('A password is saved'), findsOneWidget);
      },
    );

    testWidgets(
      'a backup without a password leaves the one already on the phone',
      (tester) async {
        final passwords = _FakePasswords()..stored = 'already-saved';
        final docs = _FakeDocuments()
          ..nextOpen = SettingsBackup.encode(
            config: AppConfig(
              host: 'imap.example.com',
              username: 'you@example.com',
            ),
            includePassword: false,
            password: _secret,
            exportedAt: DateTime.utc(2026, 12, 21),
          );
        await _pumpSettings(
          tester,
          passwords: passwords,
          documents: docs,
          initial: AppConfig(host: 'old.example', username: 'old@example.com'),
        );
        await _scrollTo(tester, 
          find.byKey(const Key('settings_import_button')),
        );
        await tester.tap(find.byKey(const Key('settings_import_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('import_restore')));
        await tester.pumpAndSettle();

        expect(passwords.writes, isEmpty);
        expect(passwords.stored, 'already-saved');
        expect(find.textContaining('left unchanged'), findsWidgets);
        expect(_field(tester, 0), 'imap.example.com');
      },
    );

    testWidgets('a monitor reload failure still shows the restored settings', (
      tester,
    ) async {
      final docs = _FakeDocuments()
        ..nextOpen = SettingsBackup.encode(
          config: AppConfig(
            host: 'imap.example.com',
            username: 'you@example.com',
          ),
          includePassword: false,
          exportedAt: DateTime.utc(2026, 12, 21),
        );
      await _pumpSettings(
        tester,
        passwords: _FakePasswords(),
        documents: docs,
        applyRuntime: (_) async =>
            throw PlatformException(code: 'reload', message: _secret),
        initial: AppConfig(host: 'old.example', username: 'old@example.com'),
      );
      await _scrollTo(tester, 
        find.byKey(const Key('settings_import_button')),
      );
      await tester.tap(find.byKey(const Key('settings_import_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('import_restore')));
      await tester.pumpAndSettle();

      expect(find.text('Settings partly restored'), findsOneWidget);
      expect(find.textContaining(_secret), findsNothing);
      expect(_field(tester, 0), 'imap.example.com');
      expect((await AppConfig.load()).host, 'imap.example.com');
    });

    testWidgets('a file-picker failure is shown and does not change settings', (
      tester,
    ) async {
      final docs = _FakeDocuments()
        ..openImpl = () async => throw PlatformException(
          code: 'read_failed',
          message: 'Could not read that file.',
        );
      await _pumpSettings(
        tester,
        passwords: _FakePasswords(),
        documents: docs,
        initial: AppConfig(host: 'keep.example', username: 'keep@example.com'),
      );
      await _scrollTo(tester, 
        find.byKey(const Key('settings_import_button')),
      );
      await tester.tap(find.byKey(const Key('settings_import_button')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Could not read that file.'), findsOneWidget);
      expect(_field(tester, 0), 'keep.example');
    });
  });
}

Matcher backupError(String fragment) => throwsA(
  isA<SettingsBackupException>().having(
    (error) => error.message,
    'message',
    contains(fragment),
  ),
);

void expectConfig(AppConfig actual, AppConfig expected) {
  expect(actual.host, expected.host);
  expect(actual.port, expected.port);
  expect(actual.useSsl, expected.useSsl);
  expect(actual.username, expected.username);
  expect(actual.mailbox, expected.mailbox);
  expect(actual.pollSeconds, expected.pollSeconds);
  expect(actual.rampSeconds, expected.rampSeconds);
  expect(actual.autoStopMinutes, expected.autoStopMinutes);
  expect(actual.toneUri, expected.toneUri);
  expect(actual.toneName, expected.toneName);
  expect(actual.maxAlarmStream, expected.maxAlarmStream);
  expect(actual.keepCpuAwake, expected.keepCpuAwake);
}

Map<String, Object?> _sampleSettings() => {
  'host': 'imap.example.com',
  'port': 993,
  'useSsl': true,
  'username': 'you@example.com',
  'mailbox': 'INBOX',
  'pollSeconds': 60,
  'rampSeconds': 300,
  'autoStopMinutes': 60,
  'toneUri': '',
  'toneName': '',
  'maxAlarmStream': true,
  'keepCpuAwake': true,
};

String _wrap(
  Map<String, Object?> settings, {
  Map<String, Object?> extra = const {},
}) => jsonEncode({
  'schemaVersion': 1,
  'app': 'powwot',
  'includesPassword': false,
  'settings': settings,
  ...extra,
});

Map<String, dynamic> _decodedSample() =>
    jsonDecode(_wrap(_sampleSettings())) as Map<String, dynamic>;

Future<bool> _prefsContain(String secret) async {
  final all = await SharedPreferencesAsync().getAll();
  return all.values.any((value) => '$value'.contains(secret));
}

class _FakePasswords {
  String? stored;
  final writes = <String>[];

  PasswordStore get store => PasswordStore(
    read: () async => stored,
    write: (value) async {
      stored = value;
      writes.add(value);
    },
    has: () async => stored != null && stored!.isNotEmpty,
  );
}

class _FakeDocuments extends SettingsDocuments {
  _FakeDocuments() : super();

  String? saved;
  String? suggestedName;
  String? nextOpen;
  Future<String?> Function(String name, String contents)? saveImpl;
  Future<String?> Function()? openImpl;

  @override
  Future<String?> saveFile(String suggestedName, String contents) {
    final impl = saveImpl;
    if (impl != null) return impl(suggestedName, contents);
    this.suggestedName = suggestedName;
    saved = contents;
    return Future<String?>.value('saved.json');
  }

  @override
  Future<String?> openFile() {
    final impl = openImpl;
    if (impl != null) return impl();
    return Future<String?>.value(nextOpen);
  }
}

Future<void> _scrollTo(WidgetTester tester, Finder finder) async {
  expect(finder, findsOneWidget);
}

Future<void> _pumpSettings(
  WidgetTester tester, {
  required _FakePasswords passwords,
  required _FakeDocuments documents,
  AppConfig? initial,
  Future<void> Function(AppConfig config)? applyRuntime,
}) async {
  tester.view.physicalSize = const Size(1200, 4000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  if (initial != null) await initial.save();
  await tester.pumpWidget(
    MaterialApp(
      home: SettingsScreen(
        passwordStore: passwords.store,
        documents: documents,
        applyRuntime: applyRuntime ?? (_) async {},
      ),
    ),
  );
  await tester.pumpAndSettle();
}

String _field(WidgetTester tester, int index) => tester
    .widgetList<TextFormField>(find.byType(TextFormField))
    .elementAt(index)
    .controller!
    .text;
