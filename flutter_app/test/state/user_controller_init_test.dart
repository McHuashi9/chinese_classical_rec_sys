import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:chinese_classical_rec_sys/bridge/c_types.dart';
import 'package:chinese_classical_rec_sys/engine/app_logger.dart';
import 'package:chinese_classical_rec_sys/engine/ffi_call.dart';
import 'package:chinese_classical_rec_sys/engine/tracker.dart';
import 'package:chinese_classical_rec_sys/engine/user_init_repository.dart';
import 'package:chinese_classical_rec_sys/models/question.dart';
import 'package:chinese_classical_rec_sys/models/user.dart';
import 'package:chinese_classical_rec_sys/state/user_controller.dart';

class _FakeInitRepo implements UserInitRepository {
  bool initialized = false;
  bool throwOnIsInitialized = false;
  bool failApply = false;
  int disposeCount = 0;
  List<Question>? questions;
  List<int>? lastQids;
  List<int>? lastChoices;

  @override
  bool isInitialized() {
    if (throwOnIsInitialized) {
      throw const FfiException(
          operation: 'user_is_initialized', code: BridgeError.errGeneric);
    }
    return initialized;
  }

  @override
  List<Question> initQuestions() => questions ?? [];

  @override
  void disposeInitQuestions(List<Question> qs) {
    if (qs.isNotEmpty) disposeCount++;
  }

  @override
  User? applyInit(List<int> qids, List<int> choices) {
    lastQids = List.of(qids);
    lastChoices = List.of(choices);
    if (failApply) return null;
    final u = User.allocate(calloc);
    return u;
  }
}

class _NoopTracker implements QuizTracker {
  @override
  User applyRead(User user, int textId, double readTime) => user;

  @override
  QuizBatchResult applyQuizBatch(
          User user, List<int> questionIds, List<int> choices,
          {bool isReview = false}) =>
      throw UnimplementedError();

  @override
  void disposeQuestions(List<Question> questions) {}

  @override
  QuizBatch getQuestionsForText(int textId) => QuizBatch([]);

  @override
  List<ReviewItem> getDueReviews(int textId) => [];

  @override
  int getDueReviewCount(int textId) => 0;

  @override
  int getTotalReviewCount(int textId) => 0;

  @override
  List<Question> getQuestionsByIds(List<int> ids) => [];

  @override
  QuizAttemptSummary? getAttemptSummary(int textId) => null;

  @override
  User prune(User user) => user;
}

void main() {
  group('UserController 强制初始化状态', () {
    late UserController ctrl;
    late _FakeInitRepo repo;

    setUp(() {
      ctrl = UserController();
      repo = _FakeInitRepo();
      ctrl.initTracker(_NoopTracker());
      ctrl.initUserInitRepository(repo);
      ctrl.setUser(User.allocate(calloc));
    });

    tearDown(() => ctrl.dispose());

    test('refreshInitState 从仓库读取并通知', () {
      repo.initialized = false;
      var notified = 0;
      ctrl.addListener(() => notified++);
      expect(ctrl.refreshInitState(), isTrue);
      expect(ctrl.isInitialized, isFalse);
      expect(notified, 1);

      repo.initialized = true;
      expect(ctrl.refreshInitState(), isTrue);
      expect(ctrl.isInitialized, isTrue);
      expect(notified, 2);
    });

    test('未注入仓库时 refreshInitState 返回 false', () {
      final bare = UserController();
      expect(bare.refreshInitState(), isFalse);
      bare.dispose();
    });

    test('refreshInitState 查询抛 FfiException：返回 false、不抛、保持状态并记日志', () {
      repo.initialized = true;
      expect(ctrl.refreshInitState(), isTrue);
      expect(ctrl.isInitialized, isTrue);
      expect(ctrl.initStateError, isNull);

      final logs = <String>[];
      AppLogger().sinkOverride = (level, message) => logs.add('$level:$message');
      addTearDown(() => AppLogger().sinkOverride = null);
      var notified = 0;
      ctrl.addListener(() => notified++);
      repo.throwOnIsInitialized = true;

      expect(ctrl.refreshInitState(), isFalse);
      expect(ctrl.isInitialized, isTrue, reason: '查询失败不得改写已缓存状态');
      expect(ctrl.initStateError?.codeName, 'BRIDGE_ERR_GENERIC');
      expect(notified, 0, reason: '查询失败不通知监听者');
      expect(logs.join('\n'), contains('refreshInitState 失败'));
      expect(logs.join('\n'), contains('user_is_initialized'));
      expect(logs.join('\n'), contains('BRIDGE_ERR_GENERIC'));

      // 后续查询恢复成功后失败原因清空，状态按新结果更新。
      repo.throwOnIsInitialized = false;
      repo.initialized = false;
      expect(ctrl.refreshInitState(), isTrue);
      expect(ctrl.initStateError, isNull);
      expect(ctrl.isInitialized, isFalse);
    });

    test('refreshInitState 未初始化状态查询失败：保持 false 且不抛出', () {
      final logs = <String>[];
      AppLogger().sinkOverride = (level, message) => logs.add('$level:$message');
      addTearDown(() => AppLogger().sinkOverride = null);
      repo.throwOnIsInitialized = true;

      expect(ctrl.refreshInitState(), isFalse);
      expect(ctrl.isInitialized, isFalse);
      expect(logs.join('\n'), contains('refreshInitState 失败'));
    });

    test('getInitQuestions 缓存题组并释放旧题组', () {
      final block1 = calloc<QuestionData>(2);
      final q1 = [
        Question(block1, owner: block1),
        Question(block1 + 1, owner: block1),
      ];
      final block2 = calloc<QuestionData>(1);
      final q2 = [Question(block2, owner: block2)];
      repo.questions = q1;
      expect(ctrl.getInitQuestions(), same(q1));
      repo.questions = q2;
      expect(ctrl.getInitQuestions(), same(q2));
      expect(repo.disposeCount, 1);
      calloc.free(block2);
    });

    test('applyInit 成功：标记已初始化、更新用户并通知', () {
      repo.initialized = false;
      var notified = 0;
      ctrl.addListener(() => notified++);
      final before = ctrl.user;
      final ok = ctrl.applyInit([1, 2, 3], [0, 1, 0]);
      expect(ok, isTrue);
      expect(ctrl.isInitialized, isTrue);
      expect(repo.lastQids, [1, 2, 3]);
      expect(repo.lastChoices, [0, 1, 0]);
      expect(identical(ctrl.user, before), isFalse);
      expect(notified, greaterThanOrEqualTo(1));
    });

    test('applyInit 失败：不改变初始化状态', () {
      repo.failApply = true;
      final before = ctrl.user;
      final ok = ctrl.applyInit([1], [0]);
      expect(ok, isFalse);
      expect(ctrl.isInitialized, isFalse);
      expect(identical(ctrl.user, before), isTrue);
    });

    test('disposeInitQuestions 释放当前题组', () {
      final block = calloc<QuestionData>(1);
      repo.questions = [Question(block, owner: block)];
      ctrl.getInitQuestions();
      ctrl.disposeInitQuestions();
      expect(repo.disposeCount, 1);
      calloc.free(block);
    });
  });
}
