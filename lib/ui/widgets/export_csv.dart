import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../utils/csv.dart';
import '../theme/colors.dart';
import 'common.dart';
import 'export_csv_stub.dart'
    if (dart.library.js_interop) 'export_csv_web.dart' as platform;
import 'glass_container.dart';

/// A small steel icon plate that exports a board as CSV: a download on the
/// web, a copy to the clipboard elsewhere (with a "Copied N rows as CSV"
/// note). [build] runs on tap, so the file always holds what the board shows
/// now.
class ExportCsvButton extends StatelessWidget {
  /// Base of the file name ("Kalahari HS Signature rankings").
  final String fileBase;

  /// The header and the rows, in the board's current order.
  final (List<String>, List<List<Object?>>) Function() _rows;

  const ExportCsvButton({
    super.key,
    required this.fileBase,
    required (List<String>, List<List<Object?>>) Function() build,
  }) : _rows = build;

  Future<void> _export(BuildContext context) async {
    final (header, rows) = _rows();
    final csv = toCsv(header, rows);
    if (platform.canDownload) {
      platform.download(csvFileName(fileBase), csv);
      return;
    }
    final messenger = ScaffoldMessenger.maybeOf(context);
    await Clipboard.setData(ClipboardData(text: csv));
    messenger?.showSnackBar(SnackBar(
      content: Text('Copied ${rows.length} rows as CSV'),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final glass = GlassPalette.of(context);
    final label = platform.canDownload ? 'Download CSV' : 'Copy as CSV';
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: TapTarget(
        onTap: () => _export(context),
        tooltip: label,
        shape: VortexShapes.droplet,
        child: SizedBox(
          width: 44,
          height: 44,
          child: Center(
            child: Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: glass.fillStrong,
                borderRadius: VortexShapes.droplet,
                border: Border.all(color: glass.border),
              ),
              alignment: Alignment.center,
              child: Icon(
                platform.canDownload
                    ? Icons.download_rounded
                    : Icons.copy_all_rounded,
                size: 18,
                color: glass.textSecondary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
