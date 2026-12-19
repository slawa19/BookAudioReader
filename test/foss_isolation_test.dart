import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _manifest = 'android/app/src/main/AndroidManifest.xml';
const _gradle = 'android/app/build.gradle.kts';
const _packages =
    r'(?:firebase|cloud_firestore|purchases_flutter|purchases_ui_flutter|in_app_purchase|google_sign_in)(?:_\w+)*';
final _forbidden = RegExp(
  '\\b($_packages'
  r'|com\.google\.android\.gms:play-services-(?:ads|analytics|measurement)(?:-[\w-]+)?'
  r'|com\.google\.android\.play:integrity|com\.revenuecat\.purchases:purchases(?:-[\w-]+)?'
  r'|com\.google\.firebase:[\w-]+'
  r'|com\.google\.firebase|com\.revenuecat|com\.android\.billingclient'
  r'|com\.google\.android\.play\.core\.integrity|com\.google\.gms\.google-services'
  r'|com\.android\.vending\.BILLING|AD_ID|ACCESS_ADSERVICES_\w+'
  r'|com\.google\.android\.gms\.(?:analytics|measurement|ads))\b',
);
// Include exported and conditional package URIs as well as direct imports.
final _packageUri = RegExp('package:($_packages)/');

({int dartFiles, List<String> violations}) _scan(Directory root) {
  final violations = <String>[];
  List<String> filesUnder(String base, {Set<String> skip = const {}}) {
    final paths = <String>[];
    void visit(Directory directory) {
      for (final entry in directory.listSync(followLinks: false)) {
        final path = entry.path.substring(root.path.length + 1).replaceAll('\\', '/');
        if (entry is Directory && !skip.contains(path.split('/').last)) {
          visit(entry);
        } else if (entry is File) {
          paths.add(path);
        }
      }
    }

    visit(base.isEmpty ? root : Directory('${root.path}/$base'));
    return paths..sort();
  }

  void check(String path, RegExp pattern) {
    final file = File('${root.path}/$path');
    for (final match in pattern.allMatches(file.readAsStringSync())) {
      violations.add('$path: ${match.group(1)}');
    }
  }

  check('pubspec.yaml', _forbidden);
  check('pubspec.lock', _forbidden);
  final manifests = filesUnder('android/app/src').where(
    (path) => path.endsWith('/AndroidManifest.xml'),
  );
  const excluded = {'.git', 'build', '.gradle'};
  final gradleFiles = filesUnder('android', skip: excluded).where(
    (path) => path.endsWith('.gradle') || path.endsWith('.gradle.kts'),
  );
  for (final path in [...manifests, ...gradleFiles]) {
    check(path, _forbidden);
  }
  expect(manifests, contains(_manifest));
  expect(gradleFiles, contains(_gradle));

  const configs = {'google-services.json', 'firebase_options.dart', 'GoogleService-Info.plist'};
  for (final path in filesUnder('', skip: {...excluded, '.dart_tool'})) {
    if (configs.contains(path.split('/').last)) {
      violations.add('$path: forbidden service config');
    }
  }
  var dartFiles = 0;
  for (final path in filesUnder('lib')) {
    if (!path.endsWith('.dart')) continue;
    dartFiles++;
    check(path, _packageUri);
  }
  return (dartFiles: dartFiles, violations: violations);
}

void main() {
  test('the FOSS app has no proprietary SDKs or billing and advertising permissions', () {
    final result = _scan(Directory.current);
    expect(result.dartFiles, greaterThan(20));
    final lock = File('pubspec.lock').readAsStringSync();
    expect(lock, contains('\n  http:'));
    expect(lock, contains('\n  just_audio:'));
    expect(result.violations, isEmpty);
  });

  test('the scanner identifies each forbidden entry and its source file', () {
    const clean = {
      'pubspec.yaml': 'dependencies:\n  http: 1.0.0',
      'pubspec.lock': 'packages:\n  http:\n    version: "1.0.0"',
      _manifest: '<uses-permission android:name="android.permission.INTERNET" />',
      _gradle: 'id("com.android.application")',
      'lib/main.dart': "import 'package:http/http.dart';",
      'lib/app/app.dart': "export 'package:flutter/widgets.dart';",
    };
    List<String> scanFixture(Map<String, String> changes) {
      final root = Directory.systemTemp.createTempSync('foss-');
      try {
        for (final entry in {...clean, ...changes}.entries) {
          File('${root.path}/${entry.key}')
            ..createSync(recursive: true)
            ..writeAsStringSync(entry.value);
        }
        return _scan(root).violations;
      } finally {
        root.deleteSync(recursive: true);
      }
    }

    expect(scanFixture({}), isEmpty);

    for (final coordinate in [
      'com.google.android.gms:play-services-ads:23.0.0',
      'com.google.android.gms:play-services-analytics-impl:18.0.0',
      'com.google.android.gms:play-services-measurement-api:22.0.0',
      'com.google.android.play:integrity:1.4.0',
      'com.revenuecat.purchases:purchases:8.0.0',
      'com.google.firebase:firebase-core:21.1.1',
    ]) {
      final token = coordinate.substring(0, coordinate.lastIndexOf(':'));
      expect(scanFixture({_gradle: 'implementation("$coordinate")'}), ['$_gradle: $token']);
    }

    for (final (path, content, token) in [
      ('pubspec.yaml', 'dependencies:\n  firebase_core: any', 'firebase_core'),
      ('pubspec.yaml', 'dependencies:\n  purchases_ui_flutter: any', 'purchases_ui_flutter'),
      ('pubspec.lock', 'packages:\n  purchases_flutter:\n    version: "1.0.0"', 'purchases_flutter'),
      ('pubspec.lock', 'packages:\n  purchases_ui_flutter:\n    version: "1.0.0"', 'purchases_ui_flutter'),
      (_manifest, '<uses-permission android:name="com.android.vending.BILLING" />', 'com.android.vending.BILLING'),
      ('android/app/src/release/AndroidManifest.xml', '<uses-permission android:name="com.android.vending.BILLING" />', 'com.android.vending.BILLING'),
      (_manifest, '<uses-permission android:name="com.google.android.gms.permission.AD_ID" />', 'AD_ID'),
      (_manifest, '<activity android:name="com.google.android.gms.ads.AdActivity" />', 'com.google.android.gms.ads'),
      (_gradle, 'id("com.google.gms.google-services")', 'com.google.gms.google-services'),
      ('android/settings.gradle.kts', 'id("com.google.gms.google-services")', 'com.google.gms.google-services'),
      ('android/feature/build.gradle', "implementation 'com.google.android.gms.ads:example:1.0'", 'com.google.android.gms.ads'),
      (_gradle, 'implementation("com.android.billingclient:billing:1.0")', 'com.android.billingclient'),
      ('android/app/google-services.json', '{}', 'forbidden service config'),
      ('lib/firebase_options.dart', '', 'forbidden service config'),
      ('ios/Runner/GoogleService-Info.plist', '', 'forbidden service config'),
      ('lib/main.dart', "import 'package:purchases_ui_flutter/purchases_ui_flutter.dart';", 'purchases_ui_flutter'),
      ('lib/main.dart', "import 'package:in_app_purchase/in_app_purchase.dart';", 'in_app_purchase'),
      ('lib/main.dart', 'import "package:google_sign_in/google_sign_in.dart";', 'google_sign_in'),
      ('lib/app/app.dart', "export 'package:cloud_firestore/cloud_firestore.dart';", 'cloud_firestore'),
    ]) {
      expect(scanFixture({path: content}), ['$path: $token']);
    }
  });
}
