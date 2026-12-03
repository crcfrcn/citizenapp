// 测试复用产品语言委托，不维护测试专用译文副本。 / Tests reuse product delegates without a second translation catalogue.
import 'package:flutter/material.dart';
import 'package:language/language.dart';

class TestLanguageApp extends MaterialApp {
  const TestLanguageApp({
    super.key,
    super.home,
    super.builder,
    super.theme,
    super.darkTheme,
    super.themeMode,
    super.navigatorKey,
    super.navigatorObservers,
    super.scaffoldMessengerKey,
    super.routes,
    super.initialRoute,
    super.onGenerateRoute,
    super.title,
    super.locale = const Locale('zh'),
  }) : super(
         localizationsDelegates: Language.delegates,
         supportedLocales: Language.supportedLocales,
       );
}
