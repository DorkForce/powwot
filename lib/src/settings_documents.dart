/// Saves and opens a settings backup through the platform file picker.
library;

import 'native.dart';

class SettingsDocuments {
  const SettingsDocuments({this.save, this.open});

  final Future<String?> Function(String suggestedName, String contents)? save;
  final Future<String?> Function()? open;

  /// Returns the saved file's display name, or null if the user cancels.
  Future<String?> saveFile(String suggestedName, String contents) {
    final save = this.save;
    if (save != null) return save(suggestedName, contents);
    return NativeApp.saveSettingsDocument(suggestedName, contents);
  }

  /// Returns the file text, or null if the user cancels.
  Future<String?> openFile() {
    final open = this.open;
    if (open != null) return open();
    return NativeApp.openSettingsDocument();
  }
}
