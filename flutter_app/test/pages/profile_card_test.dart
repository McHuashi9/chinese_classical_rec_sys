import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:chinese_classical_rec_sys/bridge/c_types.dart';
import 'package:chinese_classical_rec_sys/engine/app_logger.dart';
import 'package:chinese_classical_rec_sys/engine/ffi_call.dart';
import 'package:chinese_classical_rec_sys/engine/profile_repository.dart';
import 'package:chinese_classical_rec_sys/engine/read_tracker.dart';
import 'package:chinese_classical_rec_sys/engine/user_init_repository.dart';
import 'package:chinese_classical_rec_sys/models/question.dart';
import 'package:chinese_classical_rec_sys/models/user.dart';
import 'package:chinese_classical_rec_sys/models/user_profile.dart';
import 'package:chinese_classical_rec_sys/pages/init_onboarding_page.dart';
import 'package:chinese_classical_rec_sys/pages/settings_page.dart';
import 'package:chinese_classical_rec_sys/state/coordinator.dart';
import 'package:chinese_classical_rec_sys/state/navigation_controller.dart';
import 'package:chinese_classical_rec_sys/state/reading_controller.dart';
import 'package:chinese_classical_rec_sys/state/settings_controller.dart';
import 'package:chinese_classical_rec_sys/state/user_controller.dart';
import 'package:chinese_classical_rec_sys/state/screenshot_controller.dart';
import 'package:chinese_classical_rec_sys/theme/theme.dart';

class _FakeProfileRepository implements ProfileRepository {
  final List<UserProfile> profiles = [
    const UserProfile(id: 1, name: '默认用户', createdAt: 1, lastUsedAt: 2),
    const UserProfile(id: 2, name: '小明', createdAt: 3, lastUsedAt: 4),
  ];
  int activeId = 1;
  int nextId = 3;

  @override
  List<UserProfile> listProfiles() => List.of(profiles);

  @override
  int activeUserId() => activeId;

  @override
  int? createProfile(String name) {
    final id = nextId++;
    profiles.add(
        UserProfile(id: id, name: name, createdAt: id, lastUsedAt: id + 10));
    return id;
  }

  @override
  int? createProfileInherit(String name, int sourceId) {
    final id = nextId++;
    profiles.add(
        UserProfile(id: id, name: name, createdAt: id, lastUsedAt: id + 10));
    return id;
  }

  @override
  bool switchProfile(int id) {
    if (!profiles.any((p) => p.id == id)) return false;
    activeId = id;
    return true;
  }

  @override
  bool renameProfile(int id, String name) {
    final idx = profiles.indexWhere((p) => p.id == id);
    if (idx < 0) return false;
    profiles[idx] = UserProfile(
        id: id,
        name: name,
        createdAt: profiles[idx].createdAt,
        lastUsedAt: profiles[idx].lastUsedAt);
    return true;
  }

  @override
  bool deleteProfile(int id) {
    final idx = profiles.indexWhere((p) => p.id == id);
    if (idx < 0) return false;
    profiles.removeAt(idx);
    return true;
  }
}

/// 切换档案恒成功的协调器：测试聚焦“切换后读取初始化状态失败”分支。
class _SwitchableCoordinator extends AppCoordinator {
  _SwitchableCoordinator({
    required super.navCtrl,
    required super.settingsCtrl,
    required super.readingCtrl,
    required super.userCtrl,
    required super.readTracker,
  });

  @override
  bool switchProfile(int id) => true;
}

/// 初始化状态可配置的仓库替身。
class _FakeInitRepo implements UserInitRepository {
  _FakeInitRepo({this.initialized = false});

  final bool initialized;

  @override
  bool isInitialized() => initialized;

  @override
  List<Question> initQuestions() => const [];

  @override
  void disposeInitQuestions(List<Question> questions) {}

  @override
  User? applyInit(List<int> qids, List<int> choices) => null;
}

/// 初始化状态查询失败的仓库替身（对应 C 侧 user_is_initialized 返回负错误码）。
class _ThrowingInitRepo implements UserInitRepository {
  @override
  bool isInitialized() => throw const FfiException(
      operation: 'user_is_initialized', code: BridgeError.errGeneric);

  @override
  List<Question> initQuestions() => const [];

  @override
  void disposeInitQuestions(List<Question> questions) {}

  @override
  User? applyInit(List<int> qids, List<int> choices) => null;
}

Widget _wrap(UserController userCtrl, AppCoordinator coord,
    SettingsController settingsCtrl) {
  final navCtrl = NavigationController();
  final readTracker = ReadTracker();
  final readingCtrl = ReadingController(readTracker);
  final screenshotCtrl = ScreenshotController();
  return MultiProvider(
    providers: [
      ChangeNotifierProvider.value(value: navCtrl),
      ChangeNotifierProvider.value(value: settingsCtrl),
      ChangeNotifierProvider.value(value: readingCtrl),
      ChangeNotifierProvider.value(value: userCtrl),
      ChangeNotifierProvider.value(value: screenshotCtrl),
      Provider.value(value: coord),
    ],
    child: MaterialApp(
      theme: AppTheme.lightTheme(ScreenSize.medium, 1.0,
          accentColor: AppTheme.vermilion),
      darkTheme: AppTheme.darkTheme(ScreenSize.medium, 1.0,
          accentColor: AppTheme.vermilion),
      themeMode: ThemeMode.light,
      home: const Scaffold(body: SettingsPage()),
    ),
  );
}

AppCoordinator _makeSwitchableCoordinator(
  UserController userCtrl,
  SettingsController settingsCtrl,
) {
  return _SwitchableCoordinator(
    navCtrl: NavigationController(),
    settingsCtrl: settingsCtrl,
    readingCtrl: ReadingController(ReadTracker()),
    userCtrl: userCtrl,
    readTracker: ReadTracker(),
  );
}

/// 走完“新建用户 → 输入名称 → 选择初始化方式”的公共步骤。
Future<void> _startCreateProfile(
  WidgetTester tester,
  String name, {
  required String method,
}) async {
  await tester.tap(find.byTooltip('新建用户'));
  await tester.pumpAndSettle();
  await tester.enterText(find.byType(TextField), name);
  await tester.tap(find.text('确定'));
  await tester.pumpAndSettle();
  await tester.tap(find.text(method));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('设置页展示用户档案列表与当前标记', (tester) async {
    tester.view.physicalSize = const Size(1200, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final settingsCtrl = SettingsController();
    final userCtrl = UserController()..initProfiles(_FakeProfileRepository());
    userCtrl.refreshProfiles();
    final coord = AppCoordinator(
      navCtrl: NavigationController(),
      settingsCtrl: settingsCtrl,
      readingCtrl: ReadingController(ReadTracker()),
      userCtrl: userCtrl,
      readTracker: ReadTracker(),
    );

    await tester.pumpWidget(_wrap(userCtrl, coord, settingsCtrl));
    await tester.pumpAndSettle();

    expect(find.text('用户档案'), findsOneWidget);
    expect(find.text('默认用户'), findsOneWidget);
    expect(find.text('小明'), findsOneWidget);
    expect(find.textContaining('当前使用'), findsOneWidget);
  });

  testWidgets('新建档案对话框：确认后列表新增档案', (tester) async {
    tester.view.physicalSize = const Size(1200, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final settingsCtrl = SettingsController();
    final userCtrl = UserController()..initProfiles(_FakeProfileRepository());
    userCtrl.refreshProfiles();
    final coord = AppCoordinator(
      navCtrl: NavigationController(),
      settingsCtrl: settingsCtrl,
      readingCtrl: ReadingController(ReadTracker()),
      userCtrl: userCtrl,
      readTracker: ReadTracker(),
    );

    await tester.pumpWidget(_wrap(userCtrl, coord, settingsCtrl));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('新建用户'));
    await tester.pumpAndSettle();
    expect(find.text('新建用户档案'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '小红');
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();

    // 新档案二选一：选“继承已有档案”可避免进入初始化流程
    expect(find.text('新档案初始化方式'), findsOneWidget);
    await tester.tap(find.text('继承已有档案'));
    await tester.pumpAndSettle();
    expect(find.text('选择要继承的档案'), findsOneWidget);
    await tester.tap(find.text('默认用户').last);
    await tester.pumpAndSettle();

    expect(find.text('小红'), findsOneWidget);
  });

  testWidgets('新建档案选择“完成初始化”：状态读取成功且未初始化时进入初始化引导', (tester) async {
    tester.view.physicalSize = const Size(1200, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final settingsCtrl = SettingsController();
    final userCtrl = UserController()..initProfiles(_FakeProfileRepository());
    userCtrl.refreshProfiles();
    userCtrl.initUserInitRepository(_FakeInitRepo(initialized: false));
    final coord = _makeSwitchableCoordinator(userCtrl, settingsCtrl);

    await tester.pumpWidget(_wrap(userCtrl, coord, settingsCtrl));
    await tester.pumpAndSettle();
    await _startCreateProfile(tester, '小红', method: '完成初始化');

    expect(find.byType(InitOnboardingPage), findsOneWidget);
    expect(find.text('初始化引导'), findsOneWidget);
  });

  testWidgets('新建档案“完成初始化”时初始化状态读取失败：提示失败且不误推引导', (tester) async {
    AppLogger().sinkOverride = (_, __) {};
    addTearDown(() => AppLogger().sinkOverride = null);
    tester.view.physicalSize = const Size(1200, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final settingsCtrl = SettingsController();
    final userCtrl = UserController()..initProfiles(_FakeProfileRepository());
    userCtrl.refreshProfiles();
    userCtrl.initUserInitRepository(_ThrowingInitRepo());
    final coord = _makeSwitchableCoordinator(userCtrl, settingsCtrl);

    await tester.pumpWidget(_wrap(userCtrl, coord, settingsCtrl));
    await tester.pumpAndSettle();
    await _startCreateProfile(tester, '小红', method: '完成初始化');

    expect(tester.takeException(), isNull, reason: '查询失败不得从 UI 回调穿出');
    expect(find.byType(InitOnboardingPage), findsNothing,
        reason: '状态未知时不得凭旧缓存误推初始化引导');
    expect(find.text('初始化引导'), findsNothing);
    expect(find.text('创建成功，但初始化状态读取失败，请重启应用'), findsOneWidget);
    expect(find.text('小红'), findsOneWidget, reason: '新档案已创建并留在设置页');
  });

  testWidgets('新建档案“继承已有档案”时初始化状态读取失败：提示失败并留在设置页', (tester) async {
    AppLogger().sinkOverride = (_, __) {};
    addTearDown(() => AppLogger().sinkOverride = null);
    tester.view.physicalSize = const Size(1200, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final settingsCtrl = SettingsController();
    final userCtrl = UserController()..initProfiles(_FakeProfileRepository());
    userCtrl.refreshProfiles();
    userCtrl.initUserInitRepository(_ThrowingInitRepo());
    final coord = _makeSwitchableCoordinator(userCtrl, settingsCtrl);

    await tester.pumpWidget(_wrap(userCtrl, coord, settingsCtrl));
    await tester.pumpAndSettle();
    await _startCreateProfile(tester, '小红', method: '继承已有档案');
    expect(find.text('选择要继承的档案'), findsOneWidget);
    await tester.tap(find.text('默认用户').last);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull, reason: '查询失败不得从 UI 回调穿出');
    expect(find.text('已切换到“小红”，但初始化状态读取失败，请重启应用'), findsOneWidget);
    expect(find.text('小红'), findsOneWidget);
    expect(find.byType(InitOnboardingPage), findsNothing);
  });

  testWidgets('切换到未初始化档案：进入初始化引导而非停留在设置页', (tester) async {
    tester.view.physicalSize = const Size(1200, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final settingsCtrl = SettingsController();
    final userCtrl = UserController()..initProfiles(_FakeProfileRepository());
    userCtrl.refreshProfiles();
    userCtrl.initUserInitRepository(_FakeInitRepo(initialized: false));
    final coord = _makeSwitchableCoordinator(userCtrl, settingsCtrl);

    await tester.pumpWidget(_wrap(userCtrl, coord, settingsCtrl));
    await tester.pumpAndSettle();
    await tester.tap(find.text('小明'));
    await tester.pumpAndSettle();

    expect(find.byType(InitOnboardingPage), findsOneWidget,
        reason: '切到未初始化档案必须进入初始化引导');
    expect(find.text('初始化引导'), findsOneWidget);
    expect(find.text('已切换到“小明”'), findsNothing);
  });

  testWidgets('切换到已初始化档案：仅提示已切换，不进入初始化引导', (tester) async {
    tester.view.physicalSize = const Size(1200, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final settingsCtrl = SettingsController();
    final userCtrl = UserController()..initProfiles(_FakeProfileRepository());
    userCtrl.refreshProfiles();
    userCtrl.initUserInitRepository(_FakeInitRepo(initialized: true));
    final coord = _makeSwitchableCoordinator(userCtrl, settingsCtrl);

    await tester.pumpWidget(_wrap(userCtrl, coord, settingsCtrl));
    await tester.pumpAndSettle();
    await tester.tap(find.text('小明'));
    await tester.pumpAndSettle();

    expect(find.text('已切换到“小明”'), findsOneWidget);
    expect(find.byType(InitOnboardingPage), findsNothing);
  });

  testWidgets('切换到档案后初始化状态读取失败：提示失败且不误推引导', (tester) async {
    AppLogger().sinkOverride = (_, __) {};
    addTearDown(() => AppLogger().sinkOverride = null);
    tester.view.physicalSize = const Size(1200, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final settingsCtrl = SettingsController();
    final userCtrl = UserController()..initProfiles(_FakeProfileRepository());
    userCtrl.refreshProfiles();
    userCtrl.initUserInitRepository(_ThrowingInitRepo());
    final coord = _makeSwitchableCoordinator(userCtrl, settingsCtrl);

    await tester.pumpWidget(_wrap(userCtrl, coord, settingsCtrl));
    await tester.pumpAndSettle();
    await tester.tap(find.text('小明'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull, reason: '查询失败不得从 UI 回调穿出');
    expect(find.text('已切换到“小明”，但初始化状态读取失败，请重启应用'), findsOneWidget);
    expect(find.byType(InitOnboardingPage), findsNothing,
        reason: '状态未知时不得凭旧缓存误推初始化引导');
    expect(find.text('已切换到“小明”'), findsNothing);
  });
}
