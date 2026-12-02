// 统一App语言偏好与设备语言解析；持久化由根App注入，不依赖钱包或网络。 / Own App language selection and device resolution; storage is injected by the root App.
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'language/strings.dart';
import 'language/cupertino.dart';
export 'language/strings.dart';

class AppLanguage extends ChangeNotifier with WidgetsBindingObserver {
  AppLanguage({List<Locale> Function()? deviceLocales})
    : _deviceLocales = deviceLocales ?? (() => WidgetsBinding.instance.platformDispatcher.locales);
  static final instance = AppLanguage();
  static const delegates = <LocalizationsDelegate<dynamic>>[
    AppStrings.delegate,
    PashtoCupertinoDelegate(),
    GlobalMaterialLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
  ];
  static const supportedLocales = AppStrings.supportedLocales;
  final List<Locale> Function() _deviceLocales;
  Future<String?> Function()? _read;
  Future<void> Function(String?)? _write;
  String? _selectedTag;
  bool _observing = false, _saving = false, _initialized = false;
  int _generation = 0;
  Object? _error;
  String? get selectedTag => _selectedTag;
  bool get saving => _saving;
  bool get initialized => _initialized;
  Object? get error => _error;
  AppStrings get strings => lookupAppStrings(effectiveLocale);

  static AppStrings of(BuildContext context) => AppStrings.of(context);
  static Locale parseTag(String value) {
    final parts = value.split('-');
    if (!RegExp(r'^[a-z]{2,3}$').hasMatch(parts.first)) throw FormatException('Invalid locale tag', value);
    String? script, region;
    for (final part in parts.skip(1)) {
      if (script == null && RegExp(r'^[A-Z][a-z]{3}$').hasMatch(part)) {
        script = part;
      } else if (region == null && RegExp(r'^(?:[A-Z]{2}|[0-9]{3})$').hasMatch(part)) {
        region = part;
      } else {
        throw FormatException('Invalid locale tag', value);
      }
    }
    return Locale.fromSubtags(languageCode: parts.first, scriptCode: script, countryCode: region);
  }

  Locale get effectiveLocale {
    final selected = _selectedTag;
    if (selected != null) return parseTag(selected);
    final preferences = _deviceLocales();
    final supported = supportedLocales;
    if (!preferences.any((locale) => supported.any((entry) => entry.languageCode == locale.languageCode))) {
      return const Locale('en');
    }
    return basicLocaleListResolution(preferences, supported);
  }

  Future<void> initialize({required Future<String?> Function() read, required Future<void> Function(String?) write}) async {
    _read = read;
    _write = write;
    if (!_observing) {
      WidgetsBinding.instance.addObserver(this);
      _observing = true;
    }
    await restore();
  }

  Future<void> restore() async {
    final generation = ++_generation;
    try {
      final value = await _read!();
      if (value != null && !supportedLocales.any((locale) => locale.toLanguageTag() == value)) {
        throw FormatException('Unsupported saved locale', value);
      }
      if (generation != _generation) return;
      _selectedTag = value;
      _error = null;
    } catch (error) {
      if (generation != _generation) return;
      _error = error;
    }
    _initialized = true;
    notifyListeners();
  }

  Future<void> select(String? tag) async {
    if (_saving) return;
    if (tag != null && !supportedLocales.any((locale) => locale.toLanguageTag() == tag)) {
      throw ArgumentError.value(tag, 'tag', 'Unsupported App locale');
    }
    if (_write == null) throw StateError('Language storage is not configured');
    ++_generation;
    _saving = true;
    notifyListeners();
    try {
      await _write!(tag);
      _selectedTag = tag;
      _error = null;
    } catch (error) {
      _error = error;
      rethrow;
    } finally {
      _saving = false;
      notifyListeners();
    }
  }

  @override
  void didChangeLocales(List<Locale>? locales) {
    if (_selectedTag == null) notifyListeners();
  }
  @override
  void dispose() {
    ++_generation;
    if (_observing) WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}
