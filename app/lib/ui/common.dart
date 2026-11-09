import 'dart:io';

import 'package:flutter/material.dart';
import 'package:tom/src/rust/api.dart';
import 'package:tom/src/rust/api/mirrors.dart';

/// File-backed database at `~/.tom/tom.db`, or in-memory when there is no
/// home directory.
Tom openDefaultTom() {
  final home =
      Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'];
  if (home == null) return Tom.openInMemory();
  final dir = Directory([home, '.tom'].join(Platform.pathSeparator))
    ..createSync(recursive: true);
  return Tom.openFile(
    path: [dir.path, 'tom.db'].join(Platform.pathSeparator),
  );
}

/// Today as a date-only value (UTC midnight — see the bridge module docs).
DateTime todayUtc() {
  final now = DateTime.now().toUtc();
  return DateTime.utc(now.year, now.month, now.day);
}

String ymd(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

String ymdHm(DateTime d) {
  final local = d.toLocal();
  return '${ymd(local)} ${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
}

String cadenceLabel(Cadence c) => switch (c) {
  Cadence.none => 'no cadence',
  Cadence.weekly => 'weekly',
  Cadence.biweekly => 'biweekly',
  Cadence.monthly => 'monthly',
};

void showError(BuildContext context, Object error) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text('Something went wrong: $error'),
      backgroundColor: Colors.red.shade700,
    ),
  );
}
