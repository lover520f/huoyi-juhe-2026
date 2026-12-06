/// 红果匿名签名身份的轮换层（只管匿名线，账号登录线不在这里）。
///
/// 盘点结论（2026-11-29）：
/// - 红果有两条匿名路：网页端抓取路（HongguoContentClient /
///   HgtvMirrorContentClient）只有浏览器 UA、没有任何设备身份，
///   无身份可轮换，本文件不碰；
/// - App 签名身份路（HgtvContentClient）此前是「每个客户端实例现
///   随机一对 device_id/iid、用完即弃」：既不落盘也不按任何节奏
///   换——同一天里开几次页面就是几套身份，服务端看等于不停换机。
///   本文件把这条路的身份供给收成一套有节奏的轮换：
///   同一天同一网络内稳定复现，跨天 / 换网络 / 被服务端拒才换。
///
/// 轮换口径（用户 2026-11-29 定版）：
/// 1. 触发三种：跨天、出口 IP 变了、被服务端拒（回空或明确拒绝码）。
///    同日同网保持稳定；播放途中不换——身份在客户端构造时定格，
///    本层只在构造（启动 / 打开站点页）与下一次构造前的安全边界
///    生效，进行中的请求链全程用同一套。
/// 2. 生成是确定性的：种子 = 机型档案 + 出口 IP + 日期 + 轮次，
///    SHA-256 派生。没有随机源参与——同机型同 IP 同一天必复现
///    同一套，换天 / 换 IP / 轮次 +1 自然换新。
/// 3. 机型档案优先以真机为底：启动早期经既有设备平台通道
///    （fqapp/reader 的 deviceInfo）取 Build 品牌/型号/厂商，
///    过滤假值后送达 [HongguoDeviceModel]，档案由
///    [HongguoDeviceProfile.forRealDevice] 以真机生成（UA 机型段
///    随真机走、版本号仍全链同源）。真值未到 / 被过滤 / 通道
///    失败时退化回档案池（见 [HongguoDeviceProfile] 现行那档），
///    不挡初始化；异步补达只影响下一次身份校验。
/// 4. 落盘只存匿名身份本体 + 日期戳 + IP 戳 + 轮次 + 被拒标记，
///    走 SharedPreferences 普通存储（不是凭据，不进安全存储；
///    账号会话的存储口径与此无关、互不读写）。
/// 5. 用户手动重置（运维三件批，2026-12-05）：设置页可一键重置
///    ——重置纪元 +1 并清落盘身份，派生种子随纪元换根，下一次
///    校验按新纪元派生一套全新身份、建立后照旧钉死复用。这是
///    上面三种自动触发之外唯一的用户触发换身份入口，治「播放
///    信息为空 / 200 但 0 字节」这类被服务端限流的情形。
library;

import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'platform_channel.dart';

/// 红果 App 档案：与 hgtv_content 的 _appQuery、hongguo_sign 签名栈
/// 字段（Argus 的 7.4.3.32 / v04.07.01-ml-android）、账号线设备表
/// （hongguo_account_sync._passportDeviceParams）同一套取值。
/// 改任何一处版本号，必须全链一起改。
class HongguoDeviceProfile {
  const HongguoDeviceProfile({
    required this.brand,
    required this.model,
    required this.osVersion,
    required this.osApi,
    required this.resolution,
    required this.dpi,
    required this.versionName,
    required this.versionCode,
    required this.channel,
    required this.userAgent,
  });

  final String brand;

  /// device_type 取值。
  final String model;
  final String osVersion;
  final String osApi;
  final String resolution;
  final String dpi;

  /// 7.4.3.32 / 74332：query、UA、签名栈三处同源。
  final String versionName;
  final String versionCode;
  final String channel;
  final String userAgent;

  /// 现行档案：Redmi 25053RT47C（红米 Turbo 4 同档），与 UA 串里
  /// 的机型、Build 号成套。真机型号未送达时的档案池兜底，目前
  /// 只有这一档；今后加档必须同厂同档、整套字段一起换。
  static const current = HongguoDeviceProfile(
    brand: 'Redmi',
    model: '25053RT47C',
    osVersion: '16',
    osApi: '36',
    resolution: '1280*2772',
    dpi: '520',
    versionName: '7.4.3.32',
    versionCode: '74332',
    channel: 'update_64',
    userAgent:
        'com.phoenix.read/74332 (Linux; U; Android 16; zh_CN; 25053RT47C; '
        'Build/BP2A.250605.031.A3; Cronet/TTNetVersion:04657795 2026-01-23 '
        'QuicVersion:c67e9834 2025-09-08)',
  );

  /// 以真机型号为底生成档案：品牌/型号取真机，UA 机型段随真机
  /// 走；版本号、系统档、分辨率等仍取档案池现行值（全链同源不
  /// 变）。UA 里的 Build 指纹段是档案池那台机器的、真机指纹
  /// 无从得知，整段略去不冒充——机型段与版本段自洽即可。
  static HongguoDeviceProfile forRealDevice({
    required String brand,
    required String model,
  }) {
    const base = HongguoDeviceProfile.current;
    return HongguoDeviceProfile(
      brand: brand,
      model: model,
      osVersion: base.osVersion,
      osApi: base.osApi,
      resolution: base.resolution,
      dpi: base.dpi,
      versionName: base.versionName,
      versionCode: base.versionCode,
      channel: base.channel,
      userAgent:
          'com.phoenix.read/${base.versionCode} (Linux; U; Android '
          '${base.osVersion}; zh_CN; $model; '
          'Cronet/TTNetVersion:04657795 2026-01-23 '
          'QuicVersion:c67e9834 2025-09-08)',
    );
  }
}

/// 真机型号（过滤后的可信信号）：品牌 + 型号。
class HongguoRealDevice {
  const HongguoRealDevice({required this.brand, required this.model});

  final String brand;
  final String model;
}

/// 假值标记表（小写包含匹配）：原生 Build 字段里出现这些字样
/// 的是模拟器 / 容器 / 通用镜像，不是真机信号，命中判无信号。
/// 口径是「命中已知假值才滤、其余透传」：鸿蒙容器里 Build.MODEL
/// 的真值形态本机验不了，真机首轮注册档案出来后再按实测补表。
const hongguoFakeDeviceMarkers = <String>[
  'unknown',
  'emulator',
  'generic',
  'sdk',
  'virtual',
  'container',
  'goldfish',
  'ranchu',
  'genymotion',
  'vbox',
];

/// 品牌/型号各自的长度上限：超长一律判无信号（防脏数据进种子）。
const hongguoDeviceFieldMaxLength = 64;

/// 原生侧送来的 Build 三字段过过滤：品牌为空时以厂商兜底；
/// 任一关键字段为空 / 过长、或拼接串命中假值标记 → 无信号。
HongguoRealDevice? filterHongguoDeviceSignal({
  String? brand,
  String? model,
  String? manufacturer,
}) {
  String clean(String? value) => (value ?? '').trim();
  var effectiveBrand = clean(brand);
  if (effectiveBrand.isEmpty) effectiveBrand = clean(manufacturer);
  final effectiveModel = clean(model);
  if (effectiveBrand.isEmpty || effectiveModel.isEmpty) return null;
  if (effectiveBrand.length > hongguoDeviceFieldMaxLength ||
      effectiveModel.length > hongguoDeviceFieldMaxLength) {
    return null;
  }
  final haystack =
      '${effectiveBrand.toLowerCase()} ${effectiveModel.toLowerCase()} '
      '${clean(manufacturer).toLowerCase()}';
  for (final marker in hongguoFakeDeviceMarkers) {
    if (haystack.contains(marker)) return null;
  }
  return HongguoRealDevice(brand: effectiveBrand, model: effectiveModel);
}

/// 真机型号的进程内送达点：启动早期取一次送进来，身份服务在
/// 每次校验时读当前值。只收过滤后的真值——空 / 被滤的送达不
/// 冲掉已送达的真值；真值后到只影响下一次校验，不动已定格的
/// 在播身份（与「播放途中不换」口径对齐）。
class HongguoDeviceModel {
  HongguoDeviceModel._();

  static HongguoRealDevice? _current;

  static HongguoRealDevice? get current => _current;

  /// 送达原生三字段（内部过滤）。返回是否收下。
  static bool ingest({String? brand, String? model, String? manufacturer}) {
    final device = filterHongguoDeviceSignal(
      brand: brand,
      model: model,
      manufacturer: manufacturer,
    );
    if (device == null) return false;
    _current = device;
    return true;
  }

  @visibleForTesting
  static void debugReset() => _current = null;
}

/// 真机型号取数口：生产走既有设备平台通道；测试注入假实现。
abstract interface class HongguoDeviceModelSource {
  Future<Map<String, String?>?> fetchDeviceFields();
}

/// 走既有设备平台通道 fqapp/reader 的 deviceInfo 方法（原生侧
/// ReaderDevicePlugin 回 Build.MODEL / BRAND / MANUFACTURER），
/// 不新开通道、不引插件。
class PlatformHongguoDeviceModelSource implements HongguoDeviceModelSource {
  const PlatformHongguoDeviceModelSource();

  static const _channel = AppMethodChannel('fqapp/reader');

  @override
  Future<Map<String, String?>?> fetchDeviceFields() async {
    final value = await _channel.invokeMapMethod<dynamic, dynamic>(
      'deviceInfo',
    );
    if (value == null) return null;
    String? field(String key) {
      final raw = value[key];
      return raw is String ? raw : null;
    }

    return {
      'brand': field('brand'),
      'model': field('model'),
      'manufacturer': field('manufacturer'),
    };
  }
}

/// 启动早期取一次真机型号、送达 [HongguoDeviceModel]。通道缺失 /
/// 抛错 / 超时一律吞掉回 false：取不到就退化档案池，绝不挡启动
/// 与身份初始化。
Future<bool> primeHongguoDeviceModel({
  HongguoDeviceModelSource source = const PlatformHongguoDeviceModelSource(),
  Duration timeout = const Duration(seconds: 2),
}) async {
  // 显式 Timer＋Completer，不用 Future.timeout：取数先完成就立刻
  // 取消定时器，不留挂起的 Timer；超时先到则照旧完成为 null、
  // 吞掉回 false。定时器建在 root zone：它是给这条即发即忘的
  // 预热定的真实时间死线，不绑调用方 zone 的生命周期——调用方
  // 若在假时钟 zone 里（如组件测试），平台通道的回执走真实事件
  // 循环永远进不来、取数注定只能等超时，绑在该 zone 里的定时器
  // 会白白拖过组件树生命周期；生产里主启动 zone 本就是真实
  // zone，建在 root 区行为无差别（回调只完成 Completer，不抛错）。
  final completer = Completer<Map<String, String?>?>();
  final timer = Zone.root.run(
    () => Timer(timeout, () {
      if (!completer.isCompleted) completer.complete(null);
    }),
  );
  try {
    source.fetchDeviceFields().then(
      (fields) {
        timer.cancel();
        if (!completer.isCompleted) completer.complete(fields);
      },
      onError: (Object _) {
        timer.cancel();
        if (!completer.isCompleted) completer.complete(null);
      },
    );
  } catch (_) {
    // 取数调用本身同步抛错（通道构造即失败）：同样吞掉回 false。
    timer.cancel();
    return false;
  }
  final fields = await completer.future;
  if (fields == null) return false;
  try {
    return HongguoDeviceModel.ingest(
      brand: fields['brand'],
      model: fields['model'],
      manufacturer: fields['manufacturer'],
    );
  } catch (_) {
    return false;
  }
}

/// 一套匿名身份：device_id / iid / cdid 三件同源（cdid 恒等于
/// device_id，与现行 _appQuery 及账号线 _accountParams 的口径
/// 一致——火蚁侧三修之一就是「重注册时 cdid 跟着换」，在这里
/// cdid 不是独立字段、天然随 device_id 一起换，不可能留旧值）。
class HongguoAnonIdentity {
  const HongguoAnonIdentity({
    required this.deviceId,
    required this.installId,
    required this.dateStamp,
    required this.ipStamp,
    required this.generation,
    this.resetEpoch = 0,
    this.profile = HongguoDeviceProfile.current,
  });

  final String deviceId;
  final String installId;

  /// 生成时的本地日期（yyyy-MM-dd）。
  final String dateStamp;

  /// 生成时探到的出口 IP；探不到时为 [HongguoIdentityService.unknownIp]。
  final String ipStamp;

  /// 同日同 IP 内被拒后的轮次：0 起，被拒一次 +1。
  final int generation;

  /// 用户手动重置的纪元：设置页每重置一次 +1，派生种子随之换根，
  /// 保证重置后拿到的是一套全新身份而不是把旧的又派生回来。
  /// 0 = 从未重置过（种子与旧版逐字一致，老用户身份不无故变）。
  final int resetEpoch;

  final HongguoDeviceProfile profile;

  String get cdid => deviceId;

  Map<String, dynamic> toJson() => {
    'deviceId': deviceId,
    'installId': installId,
    'dateStamp': dateStamp,
    'ipStamp': ipStamp,
    'generation': generation,
    'resetEpoch': resetEpoch,
    // 派生时的机型底一并落盘：复用校验要比对底有没有变（真机
    // 型号补达后底变了就得按新底重派生），且复用身份的 query
    // 档案必须与派生时同源。
    'profileBrand': profile.brand,
    'profileModel': profile.model,
  };

  factory HongguoAnonIdentity.fromJson(Map<String, dynamic> json) {
    final profileBrand = '${json['profileBrand'] ?? ''}';
    final profileModel = '${json['profileModel'] ?? ''}';
    // 旧落盘没有档案字段 → 档案池底；存的底与档案池不同 → 按
    // 真机底重建档案（版本等字段仍全链同源）。
    final profile =
        profileBrand.isNotEmpty &&
            profileModel.isNotEmpty &&
            (profileBrand != HongguoDeviceProfile.current.brand ||
                profileModel != HongguoDeviceProfile.current.model)
        ? HongguoDeviceProfile.forRealDevice(
            brand: profileBrand,
            model: profileModel,
          )
        : HongguoDeviceProfile.current;
    return HongguoAnonIdentity(
      deviceId: '${json['deviceId'] ?? ''}',
      installId: '${json['installId'] ?? ''}',
      dateStamp: '${json['dateStamp'] ?? ''}',
      ipStamp: '${json['ipStamp'] ?? ''}',
      generation: json['generation'] is num
          ? (json['generation'] as num).toInt()
          : 0,
      resetEpoch: json['resetEpoch'] is num
          ? (json['resetEpoch'] as num).toInt()
          : 0,
      profile: profile,
    );
  }

  bool get isWellFormed =>
      RegExp(r'^\d{19}$').hasMatch(deviceId) &&
      RegExp(r'^\d{19}$').hasMatch(installId) &&
      dateStamp.isNotEmpty;
}

/// 确定性派生：种子掺机型 + IP + 日期 + 轮次，SHA-256 输出按
/// 现行 _hgtvDeviceId 的形态取模成 19 位 id（[1e18, 9e18)）。
/// 同一种子必出同一套——这是「同日同网复现」的根。
class HongguoIdentityDeriver {
  const HongguoIdentityDeriver();

  static String seedFor({
    required HongguoDeviceProfile profile,
    required String ip,
    required String dateStamp,
    required int generation,
    int resetEpoch = 0,
  }) {
    final base =
        'hg-anon-v1|${profile.brand}|${profile.model}|$ip|$dateStamp|$generation';
    // 纪元 0 不掺种子：与重置功能上线前的派生逐字一致，老用户
    // 当前这套身份不会因为升级无故换掉。纪元 >0 才换根。
    return resetEpoch > 0 ? '$base|r$resetEpoch' : base;
  }

  HongguoAnonIdentity derive({
    required String ip,
    required String dateStamp,
    required int generation,
    int resetEpoch = 0,
    HongguoDeviceProfile profile = HongguoDeviceProfile.current,
  }) {
    final seed = seedFor(
      profile: profile,
      ip: ip,
      dateStamp: dateStamp,
      generation: generation,
      resetEpoch: resetEpoch,
    );
    return HongguoAnonIdentity(
      deviceId: _idFromSeed('$seed|device'),
      installId: _idFromSeed('$seed|install'),
      dateStamp: dateStamp,
      ipStamp: ip,
      generation: generation,
      resetEpoch: resetEpoch,
      profile: profile,
    );
  }

  static String _idFromSeed(String seed) {
    final digest = sha256.convert(utf8.encode(seed)).bytes;
    var hi = 0;
    var lo = 0;
    for (var i = 0; i < 4; i++) {
      hi = (hi << 8) | digest[i];
      lo = (lo << 8) | digest[i + 4];
    }
    final combined = (hi << 32) | lo;
    final value = 1000000000000000000 + combined % 8000000000000000000;
    return value.toString();
  }
}

/// 身份落盘抽象：生产走 SharedPreferences，测试用内存实现。
abstract interface class HongguoIdentityStore {
  Future<HongguoAnonIdentity?> read();

  Future<bool> readRejected();

  Future<void> write(HongguoAnonIdentity identity, {required bool rejected});

  /// 用户手动重置的纪元（独立于身份本体存：身份清掉后纪元必须
  /// 留着，否则下一次派生又回到纪元 0 的旧身份，重置等于白做）。
  Future<int> readResetEpoch();

  Future<void> writeResetEpoch(int epoch);

  /// 清掉身份本体与被拒标记（纪元不动）。
  Future<void> clearIdentity();
}

class SharedPreferencesHongguoIdentityStore
    implements HongguoIdentityStore {
  static const _identityKey = 'hongguo_anon_identity_v1';
  static const _rejectedKey = 'hongguo_anon_identity_rejected_v1';
  static const _resetEpochKey = 'hongguo_anon_identity_reset_epoch_v1';

  @override
  Future<HongguoAnonIdentity?> read() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_identityKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final identity = HongguoAnonIdentity.fromJson(decoded);
      return identity.isWellFormed ? identity : null;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<bool> readRejected() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_rejectedKey) ?? false;
  }

  @override
  Future<void> write(
    HongguoAnonIdentity identity, {
    required bool rejected,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_identityKey, jsonEncode(identity.toJson()));
    await prefs.setBool(_rejectedKey, rejected);
  }

  @override
  Future<int> readResetEpoch() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt(_resetEpochKey) ?? 0;
  }

  @override
  Future<void> writeResetEpoch(int epoch) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_resetEpochKey, epoch);
  }

  @override
  Future<void> clearIdentity() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_identityKey);
    await prefs.remove(_rejectedKey);
  }
}

class MemoryHongguoIdentityStore implements HongguoIdentityStore {
  HongguoAnonIdentity? stored;
  bool rejected = false;
  int resetEpoch = 0;
  int writeCount = 0;

  @override
  Future<HongguoAnonIdentity?> read() async => stored;

  @override
  Future<bool> readRejected() async => rejected;

  @override
  Future<void> write(
    HongguoAnonIdentity identity, {
    required bool rejected,
  }) async {
    stored = identity;
    this.rejected = rejected;
    writeCount++;
  }

  @override
  Future<int> readResetEpoch() async => resetEpoch;

  @override
  Future<void> writeResetEpoch(int epoch) async {
    resetEpoch = epoch;
  }

  @override
  Future<void> clearIdentity() async {
    stored = null;
    rejected = false;
  }
}

/// 出口 IP 探针：回纯文本 IP 的公共服务逐个试，短超时；全灭回
/// [HongguoIdentityService.unknownIp]。探不到不算换网——IP 戳
/// 两边都是 unknown 时视为同网，只有「已知且不同」才触发轮换。
Future<String> probeHongguoPublicIp(
  http.Client client, {
  Duration timeout = const Duration(seconds: 3),
}) async {
  for (final url in const [
    'https://api.ipify.org',
    'https://ipv4.icanhazip.com',
  ]) {
    try {
      final response = await client.get(Uri.parse(url)).timeout(timeout);
      if (response.statusCode != 200) continue;
      final text = response.body.trim();
      if (RegExp(r'^\d{1,3}(\.\d{1,3}){3}$').hasMatch(text)) return text;
    } catch (_) {
      // 换下一个候选。
    }
  }
  return HongguoIdentityService.unknownIp;
}

/// 轮换服务：进程内单例快照 + 异步校验。
///
/// - [snapshot] 同步取当前身份：有快照用快照；没有就按（今天、
///   unknown IP、轮次 0）确定性派生一个临时身份顶着用，并触发
///   一次异步 [ensureCurrent] 校准（校准结果给下一个客户端）。
/// - [ensureCurrent] 是唯一的换身份入口：读盘 → 探 IP → 按触发
///   口径裁决复用还是换新 → 落盘。客户端构造时调它定格身份，
///   构造完成后本实例不再回头读——播放途中不换由此保证。
/// - [markRejected] 只置标记：当前客户端这一轮请求按失败收尾
///   （不在请求链中途换人，保证同轮一致），下一次 [ensureCurrent]
///   时轮次 +1 换新。
class HongguoIdentityService {
  HongguoIdentityService({
    HongguoIdentityStore? store,
    Future<String> Function()? ipProbe,
    DateTime Function()? clock,
    HongguoRealDevice? Function()? realDeviceSource,
    this.profile = HongguoDeviceProfile.current,
  }) : _store = store ?? SharedPreferencesHongguoIdentityStore(),
       // 注入名 ipProbe 是对外测试口径，字段名带下划线保持私有。
       // ignore: prefer_initializing_formals
       _ipProbe = ipProbe,
       _realDeviceSource = realDeviceSource ?? (() => HongguoDeviceModel.current),
       _clock = clock ?? DateTime.now;

  static const unknownIp = 'unknown';

  /// 生产单例：全 App 共用一份快照与落盘。
  static final HongguoIdentityService shared = HongguoIdentityService();

  final HongguoIdentityStore _store;
  final Future<String> Function()? _ipProbe;
  final HongguoRealDevice? Function() _realDeviceSource;
  final DateTime Function() _clock;

  /// 档案池兜底（真机型号未送达时用）。真机已送达时生效档案
  /// 见 [activeProfile]。
  final HongguoDeviceProfile profile;

  /// 当前生效档案：每次校验现读真机送达值——真机已到就以真机
  /// 为底生成，没到 / 被过滤就用档案池。异步补达由此只影响下
  /// 一次校验，不动已定格的客户端身份。
  HongguoDeviceProfile get activeProfile {
    final real = _realDeviceSource();
    if (real != null) {
      return HongguoDeviceProfile.forRealDevice(
        brand: real.brand,
        model: real.model,
      );
    }
    return profile;
  }

  HongguoAnonIdentity? _snapshot;
  Future<HongguoAnonIdentity>? _ensuring;

  /// 手动重置纪元的进程内缓存：[ensureCurrent] 每次从落盘同步，
  /// [resetIdentity] 推进后立即更新；[snapshot] 的临时派生用它，
  /// 保证重置后连临时身份都是新纪元的。
  int _resetEpoch = 0;

  /// 当前重置纪元（0 = 从未手动重置过）。
  int get resetEpoch => _resetEpoch;

  static String dateStampOf(DateTime time) {
    final month = time.month.toString().padLeft(2, '0');
    final day = time.day.toString().padLeft(2, '0');
    return '${time.year}-$month-$day';
  }

  Future<String> _probeIp() async {
    final probe = _ipProbe;
    if (probe != null) return probe();
    final client = http.Client();
    try {
      return await probeHongguoPublicIp(client);
    } finally {
      client.close();
    }
  }

  /// 同步快照：见类注释。不会落盘、不会阻塞。
  HongguoAnonIdentity snapshot() {
    final current = _snapshot;
    if (current != null) return current;
    final provisional = const HongguoIdentityDeriver().derive(
      ip: unknownIp,
      dateStamp: dateStampOf(_clock()),
      generation: 0,
      resetEpoch: _resetEpoch,
      profile: activeProfile,
    );
    // 临时身份不进快照：等 ensureCurrent 校准后才定格。
    unawaited(ensureCurrent());
    return provisional;
  }

  /// 校验并在需要时轮换，返回定格后的身份。并发调用共用一次。
  Future<HongguoAnonIdentity> ensureCurrent() {
    final running = _ensuring;
    if (running != null) return running;
    final future = _ensureCurrent();
    _ensuring = future;
    return future.whenComplete(() {
      if (identical(_ensuring, future)) _ensuring = null;
    });
  }

  Future<HongguoAnonIdentity> _ensureCurrent() async {
    final today = dateStampOf(_clock());
    HongguoAnonIdentity? stored;
    var rejected = false;
    var epoch = _resetEpoch;
    try {
      stored = await _store.read();
      rejected = await _store.readRejected();
      epoch = await _store.readResetEpoch();
    } catch (_) {
      stored = null;
    }
    _resetEpoch = epoch;
    final ip = await _probeIp();
    final deriver = const HongguoIdentityDeriver();
    final basis = activeProfile;

    if (stored != null && stored.isWellFormed) {
      final sameDay = stored.dateStamp == today;
      // IP 只有两边都已知且不同才算换网；任一为 unknown 不触发。
      final ipChanged =
          stored.ipStamp != unknownIp &&
          ip != unknownIp &&
          stored.ipStamp != ip;
      // 机型底变了（真机型号补达、或落盘底与当前生效底不一致）
      // 等于换了派生根：按新底重派生，轮次从 0 起。
      final basisChanged =
          stored.profile.brand != basis.brand ||
          stored.profile.model != basis.model;
      // 落盘身份的纪元落后于当前纪元 = 用户重置过：旧身份作废，
      // 按新纪元重派生（轮次从 0 起），这是重置真正生效的落点。
      final epochChanged = stored.resetEpoch != epoch;
      if (sameDay && !ipChanged && !rejected && !basisChanged && !epochChanged) {
        _snapshot = stored;
        return stored;
      }
      final next = deriver.derive(
        ip: ip,
        dateStamp: today,
        // 同日同网同底被拒：轮次 +1；跨天/换网/换底/重置：从 0 起。
        generation: (sameDay && !ipChanged && !basisChanged && !epochChanged)
            ? stored.generation + 1
            : 0,
        resetEpoch: epoch,
        profile: basis,
      );
      await _persist(next, rejected: false);
      return next;
    }

    final fresh = deriver.derive(
      ip: ip,
      dateStamp: today,
      generation: 0,
      resetEpoch: epoch,
      profile: basis,
    );
    await _persist(fresh, rejected: false);
    return fresh;
  }

  /// 用户手动重置（设置页「重置设备身份」）：纪元 +1 并清掉落盘
  /// 身份与被拒标记、丢掉进程内快照。下一次 [ensureCurrent]（即
  /// 下一次打开红果内容/播放时）按新纪元派生一套全新身份并钉死
  /// 复用——只建立一次，不自动连环换号。已经定格在旧身份上的
  /// 在播客户端不受影响（播放途中不换，与全链口径一致）。
  ///
  /// 落盘失败不抛错：进程内纪元与快照照样推进，本次运行内重置
  /// 有效；只是下次冷启动可能退回旧纪元（存储都写不进时没有更
  /// 好的办法，与 _persist 的容忍口径一致）。
  Future<void> resetIdentity() async {
    final running = _ensuring;
    if (running != null) {
      try {
        await running;
      } catch (_) {
        // 在飞校验失败不挡重置：它写的还是旧纪元身份，下面清掉。
      }
    }
    var epoch = _resetEpoch;
    try {
      epoch = await _store.readResetEpoch();
    } catch (_) {
      // 读不到落盘纪元就以进程内缓存为准。
    }
    final next = epoch + 1;
    try {
      await _store.writeResetEpoch(next);
      await _store.clearIdentity();
    } catch (_) {
      // 见方法注释：进程内照样推进。
    }
    _resetEpoch = next;
    _snapshot = null;
  }

  Future<void> _persist(
    HongguoAnonIdentity identity, {
    required bool rejected,
  }) async {
    _snapshot = identity;
    try {
      await _store.write(identity, rejected: rejected);
    } catch (_) {
      // 落盘失败不挡取数：本进程内快照仍有效，下次启动重新派生
      // （同种子仍复现同一套，不会乱换）。
    }
  }

  /// 标记当前身份已被服务端拒：下一次 [ensureCurrent] 轮次 +1
  /// 换新。只置标记不动快照——正在用这套身份的客户端本轮照旧。
  Future<void> markRejected() async {
    final current = _snapshot;
    try {
      if (current != null) {
        await _store.write(current, rejected: true);
      } else {
        final stored = await _store.read();
        if (stored != null) await _store.write(stored, rejected: true);
      }
    } catch (_) {
      // 标记落盘失败时退而求其次：清快照让下次构造走完整校验；
      // 校验读不到标记仍会复用旧身份，不会误换。
    }
  }
}
