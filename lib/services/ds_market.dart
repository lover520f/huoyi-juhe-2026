/// DS 市场条目模型与兼容判定（换底段3 R10 回贴，旧树
/// 512ebb16 口径）：共用仓 index 里混排着 DS 市场原样条目
/// （`id + md5 + type / category` 登记，与 fxp1 条目两套格
/// 式）。本文件只管 DS 形态条目的建模与判绿/判红，点装通道
/// 在市场 store 里按判定分流（apk → 系统安装器
/// DsAppInstaller；红点只出中文原因）。

/// DS 条目兼容判定：usable 绿点可点装；blocked 红点只出原因。
enum DsEntryCompat { usable, blocked }

/// 按载荷实质给一条 DS 条目定兼容与原因（纯函数口径，与旧树
/// 出货结论一致）：
/// - apk：独立安卓应用，与凡人零耦合 → 可用；
/// - import：二进制服务，靠 DS 服务宿主拉子进程管启停探活；
/// - server：运行时服务，除宿主外还要 Node/PHP 运行时；
/// - source：源码/库包，靠 DS 本体的 Web 源桥或 QJS 库协议
///   （catlib 单独点名库协议，其余按 Web 源桥）；
/// - live 及其它未知类型：市场不直接装，给统一原因。
({DsEntryCompat compat, String reason}) dsCompatFor({
  required String id,
  required String type,
}) {
  switch (type) {
    case 'apk':
      return (compat: DsEntryCompat.usable, reason: '');
    case 'import':
      return (
        compat: DsEntryCompat.blocked,
        reason: '二进制服务插件，靠 DS 的服务宿主运行，凡人暂不支持',
      );
    case 'server':
      return (
        compat: DsEntryCompat.blocked,
        reason: '服务包，靠 DS 的服务宿主和 Node/PHP 运行时，凡人暂不支持',
      );
    case 'source':
      if (id == 'catlib') {
        return (
          compat: DsEntryCompat.blocked,
          reason: '引擎库包，靠 DS 的 QJS 库协议运行，凡人暂不支持',
        );
      }
      return (
        compat: DsEntryCompat.blocked,
        reason: '源码包，靠 DS 本体的 Web 源桥运行，凡人暂不支持',
      );
    default:
      return (
        compat: DsEntryCompat.blocked,
        reason: '这类 DS 插件凡人暂不支持',
      );
  }
}

/// DS 市场登记格式的一条条目（市场 store 从统一索引解析 DS
/// 形态行时构造，点装通道的安装器按本模型取数）。
class DsMarketEntry {
  const DsMarketEntry({
    required this.id,
    required this.name,
    required this.version,
    required this.url,
    required this.md5,
    required this.compat,
    this.type = '',
    this.blockReason = '',
    this.size = 0,
    this.pkg,
    this.delisted = false,
  });

  /// DS 索引里的条目 id（如 aigw、lemuroid、frp）。
  final String id;
  final String name;
  final String version;

  /// DS 登记的原始 type（apk/import/server/source/live）：
  /// 兼容判定按它走（见 dsCompatFor），界面分流点装通道
  /// 也按它区分。
  final String type;

  /// 已解析成绝对地址的下载 URL。
  final Uri url;

  /// 索引登记的 md5（hex 小写）：DS 格式只有 md5 没有 sha256，
  /// 下载后按它校验（口径如实，强度弱于 fxp1 的 sha256）。
  final String md5;
  final int size;

  /// 安卓包名（条目声明了才有）；只登记，不感知已装状态。
  final String? pkg;

  /// DS 侧下架标记：下架只隐藏市场展示、条目与包保留在仓里。
  /// 解析保留、列表不摆（与兼容红绿点是两回事）。
  final bool delisted;

  /// 兼容判定：usable 绿点可点装；blocked 红点只出原因。
  final DsEntryCompat compat;

  /// 红点原因（compat=blocked 时非空，点卡时原样提示）。
  final String blockReason;

  bool get usable => compat == DsEntryCompat.usable;
}

/// DS 条目在市场实际可见的：摘掉 DS 侧已下架的，其余全列——
/// 绿点（可装）与红点（只出原因）都在内。
List<DsMarketEntry> visibleDsMarketEntries(List<DsMarketEntry> entries) => [
  for (final entry in entries)
    if (!entry.delisted) entry,
];
