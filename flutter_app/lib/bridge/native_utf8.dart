import 'dart:ffi';

import 'package:ffi/ffi.dart';

/// 在同步作用域内把 [value] 编码为 NUL 结尾的 UTF-8 原生内存并传给 [body]，
/// 返回 [body] 的结果；[body] 抛错时同样先释放内存再向上传播。
///
/// 仅限同步调用：[body] 内不得 `await`，也不得把指针保存到 [body] 返回之后，
/// 否则会访问已释放内存。
T withNativeUtf8<T>(String value, T Function(Pointer<Utf8> ptr) body) {
  final ptr = value.toNativeUtf8(allocator: calloc);
  try {
    return body(ptr);
  } finally {
    calloc.free(ptr);
  }
}
