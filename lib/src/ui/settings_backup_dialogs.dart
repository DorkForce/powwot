import 'package:flutter/material.dart';

/// Asks whether to include the IMAP password. Returns true, false, or null
/// when cancelled. The switch starts off.
Future<bool?> showExportSettingsDialog(
  BuildContext context, {
  required bool canIncludePassword,
}) {
  return showDialog<bool>(
    context: context,
    builder: (context) =>
        _ExportSettingsDialog(canIncludePassword: canIncludePassword),
  );
}

class _ExportSettingsDialog extends StatefulWidget {
  const _ExportSettingsDialog({required this.canIncludePassword});

  final bool canIncludePassword;

  @override
  State<_ExportSettingsDialog> createState() => _ExportSettingsDialogState();
}

class _ExportSettingsDialogState extends State<_ExportSettingsDialog> {
  bool _include = false;

  @override
  Widget build(BuildContext context) {
    final include = widget.canIncludePassword && _include;
    return AlertDialog(
      title: const Text('Export settings'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Saves a JSON file you can put in Downloads or Google Drive and restore after a phone reset. It includes the mailbox, polling, and alarm settings shown on this screen.',
            ),
            const SizedBox(height: 12),
            SwitchListTile(
              key: const Key('export_include_password'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Include IMAP password'),
              subtitle: Text(
                widget.canIncludePassword
                    ? 'Off by default. The password stays only on this phone unless you turn this on.'
                    : 'No password is saved on this phone yet. You can export the other settings and enter the password again after import.',
              ),
              value: include,
              onChanged: widget.canIncludePassword
                  ? (value) => setState(() => _include = value)
                  : null,
            ),
            if (include) ...[
              const SizedBox(height: 4),
              Text(
                'The file will contain the password unencrypted. Anyone who can open it can read the password. Store it somewhere private, and delete it after you restore.',
                key: const Key('export_password_warning'),
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const Key('export_cancel'),
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('export_confirm'),
          onPressed: () => Navigator.pop(context, include),
          child: const Text('Export'),
        ),
      ],
    );
  }
}

/// Confirms replacing the settings on this phone. Returns false when dismissed.
Future<bool> showRestoreSettingsDialog(
  BuildContext context, {
  required bool includesPassword,
}) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Restore settings?'),
      content: Text(
        includesPassword
            ? 'This replaces the mailbox and alarm settings on this phone. The IMAP password in the backup will be saved here and encrypted in the Android keystore. The backup file itself is not encrypted.'
            : 'This replaces the mailbox and alarm settings on this phone. This backup does not include the IMAP password. A password already saved on this phone is left as it is; otherwise you will need to enter it again.',
      ),
      actions: [
        TextButton(
          key: const Key('import_cancel'),
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('import_restore'),
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Restore'),
        ),
      ],
    ),
  );
  return result ?? false;
}

Future<void> showSettingsNotice(
  BuildContext context, {
  required String title,
  required String message,
}) {
  return showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: SingleChildScrollView(child: Text(message)),
      actions: [
        FilledButton(
          key: const Key('settings_notice_ok'),
          onPressed: () => Navigator.pop(context),
          child: const Text('OK'),
        ),
      ],
    ),
  );
}
