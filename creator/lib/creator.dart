// 创作者计划与订阅的公开入口。
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:citizen_system/sdk.dart'
    show CitizenSdk, formatFen, isCitizenAccountId, parseFen;
import 'package:citizen_system/session.dart';
import 'package:citizen_system/sign.dart';
import 'package:citizen_system/theme.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show FilteringTextInputFormatter;
import 'package:language/language.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

part 'api.dart';
part 'host.dart';
part 'plans.dart';
part 'citizenpay.dart';
part 'subscriber.dart';
part 'storage.dart';
