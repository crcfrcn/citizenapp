// 装配聊天唯一公开入口、页面及各功能模块。 / Assemble the only public entrance, page and functional modules of chat.

library;

import 'package:citizen_system/auth.dart' show MlsErrorCode, MlsException;
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:math' as math;
import 'package:citizen_chat/media.dart';
import 'package:citizen_chat/message.dart';
import 'package:citizen_chat/mls.dart';
import 'package:citizen_chat/runtime.dart';
import 'package:citizen_chat/store.dart';
import 'package:citizen_chat/transport.dart';
import 'package:citizen_user/user.dart'
    show
        IdentityBadgeSnapshot,
        IdentityBadgeSnapshotStore,
        MembershipAccess,
        MembershipRevision,
        SquareMembershipState,
        SubscriptionService;
import 'package:citizen_chat/frame.dart';
import 'package:citizen_system/session.dart'
    show SquareApiException, SquareApiStage;
import 'package:citizen_wallet/transfer.dart';
import 'package:citizen_system/scan.dart';
import 'package:citizen_system/format.dart';
import 'package:citizen_system/sdk.dart';
import 'package:citizen_system/theme.dart';
import 'package:citizen_user/user.dart' show SquareApiClient;
import 'package:citizen_user/user.dart' show ContactBookPage, scanAndAddContact;
import 'package:citizen_user/user.dart' show UserContact, UserContactService;
import 'package:citizen_user/user.dart'
    show ContactPickMode, CurrentUser, CurrentUserContext, DirectChatOpener;
import 'package:citizen_user/user.dart' show SquareSessionProvider;
import 'package:citizen_user/user.dart'
    show
        CitizenProfile,
        CitizenProfileApi,
        CitizenProfileCache,
        CitizenProfileMediaCache,
        CitizenProfileMediaSnapshot,
        CitizenProfileRevisionEvent,
        ProfilePresentation;
import 'package:citizen_user/user.dart' show ProfileAvatar, UserProfilePage;
import 'package:citizen_user/user.dart' show AccountSecurityService;
import 'package:citizen_user/user.dart' show allowCidActionOrOpenRegistration;
import 'package:citizen_wallet/account.dart' show showWalletQrDialog;
import 'package:crypto/crypto.dart';
import 'package:emoji_picker_flutter/emoji_picker_flutter.dart';
import 'package:fixnum/fixnum.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_chat_core/flutter_chat_core.dart';
import 'package:flutter_chat_ui/flutter_chat_ui.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:language/language.dart';
import 'package:provider/provider.dart';

export 'package:citizen_chat/call.dart';
export 'package:citizen_chat/message.dart';
export 'package:citizen_chat/runtime.dart';
export 'package:citizen_chat/media.dart';
export 'package:citizen_chat/mls.dart';
export 'package:citizen_chat/store.dart';
export 'package:citizen_chat/transport.dart';
part 'inbox.dart';
part 'conversation.dart';
part 'group.dart';
