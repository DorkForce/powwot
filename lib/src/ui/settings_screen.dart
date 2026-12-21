import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../config.dart';
import '../imap_checker.dart';
import '../native.dart';
import '../settings_backup.dart';
import '../settings_documents.dart';
import '../status_store.dart';
import '../update_service.dart';
import 'settings_backup_dialogs.dart';
import 'update_dialog.dart';

class SettingsScreen extends StatefulWidget {
  final UpdateService? updateService;
  final PasswordStore? passwordStore;
  final SettingsDocuments? documents;

  /// Notifies the running monitor after settings are saved or restored.
  /// Defaults to the native keep-awake pref and a config reload.
  final Future<void> Function(AppConfig config)? applyRuntime;

  const SettingsScreen({super.key, this.updateService, this.passwordStore, this.documents, this.applyRuntime});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _form = GlobalKey<FormState>();
  AppConfig? _cfg;
  bool _hasSavedPassword = false;
  bool _showPassword = false;
  bool _testing = false;
  String? _testResult;
  bool _testOk = false;
  bool _skipPasswordValidation = false;

  PasswordStore get _passwords => widget.passwordStore ?? const PasswordStore();
  SettingsDocuments get _documents => widget.documents ?? const SettingsDocuments();

  final _host = TextEditingController();
  final _port = TextEditingController();
  final _user = TextEditingController();
  final _pass = TextEditingController();
  final _mailbox = TextEditingController();
  final _poll = TextEditingController();
  final _ramp = TextEditingController();
  final _window = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    for (final c in [
      _host,
      _port,
      _user,
      _pass,
      _mailbox,
      _poll,
      _ramp,
      _window,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    final c = await AppConfig.load();
    final has = await _passwords.exists();
    setState(() {
      _cfg = c;
      _hasSavedPassword = has;
      _host.text = c.host;
      _port.text = '${c.port}';
      _user.text = c.username;
      _mailbox.text = c.mailbox;
      _poll.text = '${c.pollSeconds}';
      _ramp.text = '${c.rampSeconds}';
      _window.text = '${c.autoStopMinutes}';
    });
  }

  /// Copies form fields into a config (without saving).
  AppConfig _fromForm() {
    final c = _cfg!;
    return AppConfig(
      host: _host.text.trim(),
      port: int.tryParse(_port.text) ?? (c.useSsl ? 993 : 143),
      useSsl: c.useSsl,
      username: _user.text.trim(),
      mailbox: _mailbox.text.trim().isEmpty ? 'INBOX' : _mailbox.text.trim(),
      pollSeconds: int.tryParse(_poll.text) ?? 60,
      rampSeconds: int.tryParse(_ramp.text) ?? defaultRampSeconds,
      autoStopMinutes: int.tryParse(_window.text) ?? 60,
      toneUri: c.toneUri,
      toneName: c.toneName,
      maxAlarmStream: c.maxAlarmStream,
      keepCpuAwake: c.keepCpuAwake,
    );
  }

  Future<String?> _effectivePassword() async =>
      _pass.text.isNotEmpty ? _pass.text : await _passwords.load();

  Future<void> _applyRuntime(AppConfig config) async {
    final apply = widget.applyRuntime;
    if (apply != null) {
      await apply(config);
      return;
    }
    await NativeApp.setKeepCpuAwake(config.keepCpuAwake);
    await NativeApp.reloadConfig();
  }

  Future<void> _save() async {
    if (!(_form.currentState?.validate() ?? false)) return;
    final c = _fromForm();
    await c.save();
    if (_pass.text.isNotEmpty) {
      await _passwords.store(_pass.text);
      _pass.clear();
    }
    await _applyRuntime(c);
    await StatusStore.log('Settings saved');
    if (!mounted) return;
    final has = await _passwords.exists();
    if (!mounted) return;
    setState(() {
      _cfg = c;
      _hasSavedPassword = has;
    });
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('Settings saved')));
  }

  /// Validates every field except the password, which is optional on export.
  bool _validateForExport() {
    _skipPasswordValidation = true;
    final ok = _form.currentState?.validate() ?? false;
    _skipPasswordValidation = false;
    return ok;
  }

  Future<void> _exportSettings() async {
    if (!_validateForExport()) {
      await showSettingsNotice(
        context,
        title: "Couldn't export settings",
        message: 'Fix the highlighted settings before exporting.',
      );
      return;
    }
    if (!mounted) return;
    final canInclude = _pass.text.isNotEmpty || _hasSavedPassword;
    final include = await showExportSettingsDialog(context, canIncludePassword: canInclude);
    if (include == null || !mounted) return;
    String? password;
    if (include) {
      password = _pass.text.isNotEmpty ? _pass.text : await _passwords.load();
      if (!mounted) return;
    }
    final String json;
    try {
      json = SettingsBackup.encode(
        config: _fromForm(),
        includePassword: include,
        password: password,
        exportedAt: DateTime.now().toUtc(),
      );
    } on SettingsBackupException catch (e) {
      if (!mounted) return;
      await showSettingsNotice(context, title: "Couldn't export settings", message: e.message);
      return;
    }
    final suggested = suggestedSettingsFileName(DateTime.now());
    String? savedName;
    try {
      savedName = await _documents.saveFile(suggested, json);
    } on PlatformException catch (e) {
      if (!mounted) return;
      await showSettingsNotice(
        context,
        title: "Couldn't export settings",
        message: e.message ?? 'Could not save the backup.',
      );
      return;
    }
    if (savedName == null || !mounted) return;
    try {
      await StatusStore.log('Settings exported');
    } catch (_) {}
    if (!mounted) return;
    await showSettingsNotice(
      context,
      title: 'Settings exported',
      message: describeExportResult(fileName: savedName, includedPassword: include),
    );
  }

  Future<void> _importSettings() async {
    final String? raw;
    try {
      raw = await _documents.openFile();
    } on PlatformException catch (e) {
      if (!mounted) return;
      await showSettingsNotice(
        context,
        title: "Couldn't import settings",
        message: e.message ?? 'Could not read that file.',
      );
      return;
    }
    if (raw == null || !mounted) return;
    final SettingsRestorePlan plan;
    try {
      plan = SettingsBackup.parse(raw);
    } on SettingsBackupException catch (e) {
      if (!mounted) return;
      await showSettingsNotice(context, title: "Couldn't import settings", message: e.message);
      return;
    }
    if (!mounted) return;
    final confirmed = await showRestoreSettingsDialog(context, includesPassword: plan.includesPassword);
    if (!confirmed || !mounted) return;
    final hadPassword = await _passwords.exists();
    if (!mounted) return;
    try {
      await persistRestoredSettings(
        plan,
        save: (config) => config.save(),
        writePassword: _passwords.store,
        onApplied: _applyRuntime,
      );
    } on SettingsBackupException catch (e) {
      if (!mounted) return;
      await showSettingsNotice(context, title: "Couldn't import settings", message: e.message);
      return;
    } catch (_) {
      if (!mounted) return;
      if (plan.includesPassword) _pass.clear();
      await _load();
      if (!mounted) return;
      try {
        await StatusStore.log('Settings restored, but the monitor could not be reloaded');
      } catch (_) {}
      if (!mounted) return;
      await showSettingsNotice(
        context,
        title: 'Settings partly restored',
        message:
            'The backup was saved on this phone, but the monitor could not be updated. Toggle monitoring off and on so it picks up the restored settings.',
      );
      return;
    }
    try {
      await StatusStore.log('Settings restored from backup');
    } catch (_) {}
    if (!mounted) return;
    if (plan.includesPassword) _pass.clear();
    await _load();
    if (!mounted) return;
    await showSettingsNotice(
      context,
      title: 'Settings restored',
      message: describeRestoreSummary(plan, keptExistingPassword: !plan.includesPassword && hadPassword),
    );
  }

  Future<void> _testConnection() async {
    final c = _fromForm();
    final pw = await _effectivePassword();
    if (!c.hasServer || pw == null || pw.isEmpty) {
      setState(() {
        _testOk = false;
        _testResult = 'Enter host, username and password first.';
      });
      return;
    }
    setState(() {
      _testing = true;
      _testResult = null;
    });
    try {
      final s = await ImapSession.open(c, pw);
      try {
        final snap = await s.select(c.mailbox);
        _testOk = true;
        _testResult =
            'Connected. ${c.mailbox}: ${snap.messageCount} messages (highest UID ${snap.highestUid}).';
      } finally {
        await s.close();
      }
    } catch (e) {
      _testOk = false;
      _testResult = 'Failed: ${describeError(e, secret: pw)}';
    }
    if (mounted) setState(() => _testing = false);
  }

  Future<void> _testAlarm() async {
    final c = _fromForm();
    await NativeApp.testAlarm(
      toneUri: c.toneUri,
      rampSeconds: c.rampSeconds,
      maxStream: c.maxAlarmStream,
    );
    await StatusStore.log('Test alarm started (ramp ${c.rampSeconds}s)');
  }

  Future<void> _pickTone() async {
    final r = await NativeApp.pickAlarmTone(_cfg!.toneUri);
    if (r == null) return;
    setState(() {
      _cfg!
        ..toneUri = r['uri'] ?? ''
        ..toneName = r['title'] ?? 'System tone';
    });
  }

  String? _intIn(String? v, int min, int max) {
    final n = int.tryParse(v ?? '');
    if (n == null || n < min || n > max) return 'Enter $min-$max';
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final c = _cfg;
    if (c == null)
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    final digits = [FilteringTextInputFormatter.digitsOnly];
    return Scaffold(
      appBar: AppBar(
        title: const Text('Settings'),
        actions: [TextButton(onPressed: _save, child: const Text('SAVE'))],
      ),
      body: Form(
        key: _form,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(
              'IMAP mailbox',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            TextFormField(
              controller: _host,
              decoration: const InputDecoration(labelText: 'IMAP host'),
              keyboardType: TextInputType.url,
              autocorrect: false,
              validator: (v) =>
                  (v == null || v.trim().isEmpty) ? 'Required' : null,
            ),
            Row(
              children: [
                Expanded(
                  child: TextFormField(
                    controller: _port,
                    decoration: const InputDecoration(labelText: 'Port'),
                    keyboardType: TextInputType.number,
                    inputFormatters: digits,
                    validator: (v) => _intIn(v, 1, 65535),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('SSL/TLS'),
                    subtitle: Text(c.useSsl ? 'Implicit TLS' : 'STARTTLS'),
                    value: c.useSsl,
                    onChanged: (v) => setState(() {
                      c.useSsl = v;
                      if (v && _port.text == '143') _port.text = '993';
                      if (!v && _port.text == '993') _port.text = '143';
                    }),
                  ),
                ),
              ],
            ),
            TextFormField(
              controller: _user,
              decoration: const InputDecoration(labelText: 'Username'),
              keyboardType: TextInputType.emailAddress,
              autocorrect: false,
              validator: (v) =>
                  (v == null || v.trim().isEmpty) ? 'Required' : null,
            ),
            TextFormField(
              controller: _pass,
              obscureText: !_showPassword,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                labelText: 'Password',
                helperText: _hasSavedPassword
                    ? 'A password is saved (encrypted on this phone). Leave blank to keep it.'
                    : 'Stored only on this phone, encrypted with the Android Keystore.',
                suffixIcon: IconButton(
                  icon: Icon(
                    _showPassword ? Icons.visibility_off : Icons.visibility,
                  ),
                  onPressed: () =>
                      setState(() => _showPassword = !_showPassword),
                ),
              ),
              validator: (v) {
                if (_skipPasswordValidation) return null;
                return (!_hasSavedPassword && (v == null || v.isEmpty)) ? 'Required' : null;
              },
            ),
            TextFormField(
              controller: _mailbox,
              decoration: const InputDecoration(
                labelText: 'Folder',
                hintText: 'INBOX',
              ),
              autocorrect: false,
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                FilledButton.tonalIcon(
                  onPressed: _testing ? null : _testConnection,
                  icon: _testing
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.wifi_tethering),
                  label: const Text('Test connection'),
                ),
              ],
            ),
            if (_testResult != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  _testResult!,
                  style: TextStyle(
                    color: _testOk
                        ? Colors.green
                        : Theme.of(context).colorScheme.error,
                  ),
                ),
              ),
            const Divider(height: 32),
            Text(
              'Checking & alarm',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            TextFormField(
              controller: _poll,
              decoration: const InputDecoration(
                labelText: 'Poll interval (seconds)',
                helperText: '15-3600, default 60',
              ),
              keyboardType: TextInputType.number,
              inputFormatters: digits,
              validator: (v) => _intIn(v, 15, 3600),
            ),
            TextFormField(
              controller: _ramp,
              decoration: const InputDecoration(
                labelText: 'Volume ramp (seconds, 0 to 100%)',
                helperText:
                    '0-3600, default 300 (5 minutes); 0 = full volume at once',
              ),
              keyboardType: TextInputType.number,
              inputFormatters: digits,
              validator: (v) => _intIn(v, 0, 3600),
            ),
            TextFormField(
              controller: _window,
              decoration: const InputDecoration(
                labelText: 'Auto-stop window (minutes)',
                helperText: 'A POWER ON email within this time after POWER OFF stops the alarm. Default 60',
              ),
              keyboardType: TextInputType.number,
              inputFormatters: digits,
              validator: (v) => _intIn(v, 1, 10080),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Alarm sound'),
              subtitle: Text(
                c.toneUri.isEmpty ? 'powwot default (bundled)' : c.toneName,
              ),
              trailing: Wrap(
                spacing: 4,
                children: [
                  if (c.toneUri.isNotEmpty)
                    TextButton(
                      onPressed: () => setState(() {
                        c.toneUri = '';
                        c.toneName = '';
                      }),
                      child: const Text('Default'),
                    ),
                  TextButton(
                    onPressed: _pickTone,
                    child: const Text('Pick system tone'),
                  ),
                ],
              ),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Raise alarm volume to max while ringing'),
              subtitle: const Text(
                'Restored afterwards. The ramp then goes from silent to the loudest level.',
              ),
              value: c.maxAlarmStream,
              onChanged: (v) => setState(() => c.maxAlarmStream = v),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Keep CPU awake while monitoring'),
              subtitle: const Text(
                'Most reliable timing; uses some extra battery.',
              ),
              value: c.keepCpuAwake,
              onChanged: (v) => setState(() => c.keepCpuAwake = v),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                OutlinedButton.icon(
                  onPressed: _testAlarm,
                  icon: const Icon(Icons.alarm),
                  label: const Text('Test alarm'),
                ),
              ],
            ),
            const SizedBox(height: 24),
            FilledButton(onPressed: _save, child: const Text('Save settings')),
            const SizedBox(height: 24),
            Text('Backup & restore', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 4),
            const Text(
              'Save mailbox and alarm settings to a JSON file before a phone reset, then restore them afterwards. The IMAP password is included only if you opt in, and then it is stored in the file unencrypted.',
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  key: const Key('settings_export_button'),
                  onPressed: _exportSettings,
                  icon: const Icon(Icons.upload_file),
                  label: const Text('Export settings'),
                ),
                OutlinedButton.icon(
                  key: const Key('settings_import_button'),
                  onPressed: _importSettings,
                  icon: const Icon(Icons.file_open),
                  label: const Text('Import settings'),
                ),
              ],
            ),
            if (widget.updateService?.isSupported ?? false) ...[
              const SizedBox(height: 24),
              _UpdatesCard(service: widget.updateService!),
            ],
            const SizedBox(height: 24),
          ],
        ),
      ),
    );
  }
}

/// "App updates": shows the installed version and checks the download page.
class _UpdatesCard extends StatefulWidget {
  final UpdateService service;
  const _UpdatesCard({required this.service});

  @override
  State<_UpdatesCard> createState() => _UpdatesCardState();
}

class _UpdatesCardState extends State<_UpdatesCard> {
  bool _checking = false;
  int? _build;

  @override
  void initState() {
    super.initState();
    widget.service.installedBuild().then((b) {
      if (mounted) setState(() => _build = b);
    });
  }

  Future<void> _check() async {
    setState(() => _checking = true);
    try {
      await checkAndPromptForUpdate(context, widget.service, manual: true);
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('App updates', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(
              _build == null ? 'Powwot' : 'Powwot build $_build',
              key: const Key('settings_app_build'),
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              key: const Key('settings_check_updates_button'),
              onPressed: _checking ? null : _check,
              icon: const Icon(Icons.system_update),
              label: Text(_checking ? 'Checking...' : 'Check for updates'),
            ),
          ],
        ),
      ),
    );
  }
}
