import 'dart:async';

import 'package:PiliPlus/http/loading_state.dart';
import 'package:PiliPlus/http/init.dart';
import 'package:PiliPlus/utils/accounts/account.dart' show NoAccount;
import 'package:PiliPlus/utils/storage.dart' show GStorage;
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:dio/dio.dart';

/// BilibiliSponsorBlock (BiliFlashDrop) 节点管理。
///
/// 上游节点列表：
/// https://nkbe.top/bilisponsorblock/servers.v4.json
///
/// 与原 hanydd/BilibiliSponsorBlock 协议主要差异：
/// - 新服务端使用多节点 + upstream/mirror 模式；
/// - /api/userInfo 推荐使用 publicUserID（userID 的 SHA-256 哈希）；
/// - 新增 /api/capabilities 可探测节点能力。
abstract final class SponsorBlockServers {
  /// 官方节点列表地址（可在线更新，失败时回退到内置列表）。
  static const String catalogUrl =
      'https://nkbe.top/bilisponsorblock/servers.v4.json';

  /// 内置节点列表（catalog 拉取失败时使用）。
  /// 顺序与 servers.v4.json（2026-12-17 版）保持一致：primary 在前，mirror 在后。
  static const List<String> builtinServers = [
    'https://bsb.prts.cc',
    'https://bsb.mugendaimewtype.com',
    'https://120-25-171-215.sslip.io',
    'https://bsb.958008.xyz',
    'https://bsb.nekoha149.dpdns.org',
    'https://bsb.yqu.moe',
    'https://bsb.9612306.xyz',
    'https://eo.bsb.9612306.xyz',
    'https://bsb.nkbe.top',
    'https://bili.vps-hz2-ali.wzjer.com',
    'https://bsb.0doo.dev',
    'https://bsbvc.nekoha149.dpdns.org',
    'https://bsb.konfan.cn',
    'https://bsb.zengjt.com',
    'https://bsb.rhinelab.top',
    'https://bsb.wufeng.site',
    'https://bsb.cerha.cc.cd',
    'https://mirror.yqu.moe',
    'https://bsb.tongle.dev',
  ];

  static List<String> _servers = List.unmodifiable(builtinServers);
  static int _activeIndex = 0;
  static final Map<String, DateTime> _failedUntil = {};

  /// 当前生效的节点列表。
  static List<String> get servers => List.unmodifiable(_servers);

  /// 当前选中的节点地址。
  static String get current {
    if (_servers.isEmpty) return builtinServers.first;
    if (_activeIndex >= _servers.length) _activeIndex = 0;
    return _servers[_activeIndex];
  }

  /// 从本地缓存恢复节点列表与上次选中的节点。
  static Future<void> init() async {
    final cached = GStorage.setting.get(SettingBoxKey.blockServers);
    if (cached is List && cached.isNotEmpty) {
      final list = cached.whereType<String>().toList();
      if (list.isNotEmpty) _servers = List.unmodifiable(list);
    }
    final idx = GStorage.setting.get(SettingBoxKey.blockServerIndex);
    if (idx is int && idx >= 0 && idx < _servers.length) {
      _activeIndex = idx;
    } else {
      final saved = GStorage.setting.get(SettingBoxKey.blockServer);
      if (saved is String) {
        final i = _servers.indexOf(saved);
        if (i >= 0) _activeIndex = i;
      }
    }
  }

  /// 拉取官方节点列表。失败时保留现有列表。
  static Future<LoadingState<List<String>>> refreshServers() async {
    try {
      final res = await Request().get(
        catalogUrl,
        options: Options(
          followRedirects: true,
          extra: const {'account': NoAccount()},
          receiveTimeout: const Duration(seconds: 10),
          sendTimeout: const Duration(seconds: 10),
        ),
      );
      if (res.statusCode == 200 && res.data is Map) {
        final list = (res.data['servers'] as List?)
                ?.map((e) => e is Map ? e['url'] : null)
                .whereType<String>()
                .where((u) => u.startsWith('https://') || u.startsWith('http://'))
                .toList() ??
            <String>[];
        if (list.isNotEmpty) {
          await setServers(list);
          return Success(list);
        }
      }
      return Error('节点列表拉取失败：HTTP ${res.statusCode}');
    } catch (e) {
      return Error('节点列表拉取失败：$e');
    }
  }

  /// 设置节点列表并持久化。
  static Future<void> setServers(List<String> list) async {
    final cleaned = list.map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
    if (cleaned.isEmpty) return;
    _servers = List.unmodifiable(cleaned);
    if (_activeIndex >= _servers.length) _activeIndex = 0;
    await GStorage.setting.put(SettingBoxKey.blockServers, _servers);
    await GStorage.setting.put(SettingBoxKey.blockServerIndex, _activeIndex);
    await GStorage.setting.put(SettingBoxKey.blockServer, current);
  }

  /// 选择指定节点。
  static Future<void> select(int index) async {
    if (index < 0 || index >= _servers.length) return;
    _activeIndex = index;
    await GStorage.setting.put(SettingBoxKey.blockServerIndex, index);
    await GStorage.setting.put(SettingBoxKey.blockServer, current);
  }

  /// 选择指定地址（兼容旧的「服务器地址」设置项）。
  static Future<void> selectByUrl(String url) async {
    final i = _servers.indexOf(url);
    if (i >= 0) {
      await select(i);
    } else {
      final list = [url, ..._servers.where((s) => s != url)];
      await setServers(list);
      await select(0);
    }
  }

  /// 标记当前节点暂时不可用，返回下一个可用节点。
  /// 冷却期 10 分钟，之后自动恢复探测。
  static String markCurrentFailed() {
    final failed = current;
    _failedUntil[failed] = DateTime.now().add(const Duration(minutes: 10));
    for (var i = 1; i <= _servers.length; i++) {
      final candidate = _servers[(_activeIndex + i) % _servers.length];
      final until = _failedUntil[candidate];
      if (until == null || until.isBefore(DateTime.now())) {
        _activeIndex = (_activeIndex + i) % _servers.length;
        return current;
      }
    }
    return failed;
  }

  /// 检查节点是否处于冷却期。
  static bool isCoolingDown(String url) {
    final until = _failedUntil[url];
    return until != null && until.isAfter(DateTime.now());
  }

  /// 对当前节点执行健康检查，返回是否可用。
  static Future<bool> checkCurrent() async {
    try {
      final res = await Request().get(
        '$current/api/ready',
        options: Options(
          followRedirects: true,
          extra: const {'account': NoAccount()},
          receiveTimeout: const Duration(seconds: 10),
        ),
      );
      return res.statusCode == 200;
    } catch (_) {
      return false;
    }
  }
}
