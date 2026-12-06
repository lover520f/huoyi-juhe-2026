import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// JNI 绑定名源码锁：QuickJS 与 SpeechTempo 两个桥都靠「符号名＋
/// FindClass 字符串」按名绑定，名字里带着桥类的包名。包名在 C 侧
/// 写错时构建照样成功、.so 照样加载，只有第一次真调用才炸，且
/// 引擎 status 曾因此假绿——这类漂移必须在源码层就被用例钉住，
/// 与 test/native_quickjs_jni_test.cjs 的宿主真跑互为表里。
void main() {
  String read(String path) => File(path).readAsStringSync();

  test('quickjs_jni.c 的符号与 FindClass 与桥类包名一致', () {
    final c = read('native/quickjs/quickjs_jni.c');
    expect(c, contains('Java_com_fanren_yingshi_QuickJSBridge_nativeEval'));
    expect(c, contains('FindClass(env, "com/fanren/yingshi/QuickJSBridge")'));
    expect(c, isNot(contains('Java_com_fanrenxiuxianguanyingchuan')));
    expect(c, isNot(contains('"com/fanrenxiuxianguanyingchuan/')));
  });

  test('tempo_jni_bridge.c 的符号与 SpeechTempo 包名一致', () {
    final c = read('native/android/tempo_jni_bridge.c');
    expect(c, contains('Java_com_fanren_yingshi_SpeechTempo_nativeCreateChain'));
    expect(c, contains('Java_com_fanren_yingshi_SpeechTempo_nativeProcess'));
    expect(c, isNot(contains('fanrenxiuxianguanyingchuan')));
  });

  test('Kotlin 桥类包名与 proguard keep 同口径', () {
    final bridge =
        read('android/app/src/main/kotlin/com/fanren/yingshi/QuickJSBridge.kt');
    expect(bridge, startsWith('package com.fanren.yingshi'));
    // status 必须真求值探针，不许只验 .so 加载（假绿的源头）。
    expect(bridge, contains('probeNativeEval'));
    expect(bridge, contains('nativeEval("1+1", 3000)'));
    final proguard = read('android/app/proguard-rules.pro');
    expect(proguard, contains('-keep class com.fanren.yingshi.QuickJSBridge'));
    expect(proguard, isNot(contains('fanrenxiuxianguanyingchuan')));
  });
}
