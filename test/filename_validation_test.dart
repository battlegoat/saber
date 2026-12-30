import 'package:flutter_test/flutter_test.dart';
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/i18n/strings.g.dart';

void main() {
  final reserved = t.home.renameNote.noteNameReserved;

  test('names that only start with a reserved word are allowed', () {
    for (final name in const [
      'Contracts',
      'con notes',
      'Console',
      'Auxiliary',
      'Computer science',
      'com10',
      'Prnt',
      'Nullable',
      'lpt',
      'a.b',
      '.hidden name',
    ]) {
      expect(FileManager.validateFilename(name), isNull, reason: name);
    }
  });

  test('reserved names are still refused', () {
    for (final name in const [
      'con',
      'CON',
      'Con.txt',
      'aux',
      'prn.md',
      'nul',
      'COM1',
      'lpt9.notes',
      '.',
      '..',
      '...',
    ]) {
      expect(FileManager.validateFilename(name), reserved, reason: name);
    }
  });
}
