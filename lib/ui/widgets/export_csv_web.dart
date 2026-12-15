import 'dart:js_interop';

import 'package:web/web.dart' as web;

const bool canDownload = true;

/// Saves [csv] as [fileName] through a temporary `<a download>` on a Blob.
/// A BOM leads the file so Excel reads it as UTF-8.
void download(String fileName, String csv) {
  final blob = web.Blob(
    ['﻿$csv'.toJS].toJS,
    web.BlobPropertyBag(type: 'text/csv;charset=utf-8'),
  );
  final url = web.URL.createObjectURL(blob);
  final link = web.HTMLAnchorElement()
    ..href = url
    ..download = fileName
    ..style.display = 'none';
  web.document.body?.append(link);
  link.click();
  link.remove();
  web.URL.revokeObjectURL(url);
}
