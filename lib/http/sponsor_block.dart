import 'dart:convert';

import 'package:PiliPlus/build_config.dart';
import 'package:PiliPlus/common/constants.dart';
import 'package:PiliPlus/http/init.dart';
import 'package:PiliPlus/http/loading_state.dart';
import 'package:PiliPlus/http/sponsor_block_api.dart';
import 'package:PiliPlus/http/sponsor_block_servers.dart';
import 'package:PiliPlus/models/common/sponsor_block/post_segment_model.dart';
import 'package:PiliPlus/models/common/sponsor_block/segment_type.dart';
import 'package:PiliPlus/models_new/sponsor_block/segment_item.dart';
import 'package:PiliPlus/models_new/sponsor_block/user_info.dart';
import 'package:PiliPlus/utils/accounts/account.dart' show NoAccount;
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kDebugMode;

/// BilibiliSponsorBlock (BiliFlashDrop) API 适配（对应插件 v0.25.2 / 最新 master）。
///
/// 原实现对接 hanydd/BilibiliSponsorBlock（已停服），现改用
/// BilibiliSponsorBlock/plugin + server 的多节点协议。
/// 路径与字段基本兼容；健康检查使用 /api/ready（与插件保持一致），
/// 节点可动态切换并做故障转移。空降请求使用 NoAccount，不携带 B 站账号 Cookie。
abstract final class SponsorBlock {
  static String get blockServer => SponsorBlockServers.current;

  static final options = Options(
    followRedirects: true,
    extra: const {'account': NoAccount()},
    headers: kDebugMode
        ? null
        : {
            'origin': Constants.appName,
            'x-ext-version': BuildConfig.versionName,
          },
    validateStatus: (status) => true,
  );

  static Error getErrMsg(Response res) {
    String statusMessage = switch (res.statusCode) {
      200 => '意料之外的响应',
      400 => '参数错误',
      403 => '被自动审核机制拒绝',
      404 => '未找到数据',
      409 => '重复提交',
      422 => '参数不符合要求',
      429 => '提交太快（触发速率控制）',
      500 => '服务器无法获取信息',
      503 => '节点暂不可用（镜像初始化中）',
      -1 => res.data is Map
          ? res.data['message'].toString()
          : '网络连接失败',
      _ => res.statusMessage ?? res.statusCode.toString(),
    };
    if (res.statusCode != null && res.statusCode != -1) {
      final data = res.data;
      if (res.statusCode == 200 ||
          (data is String && data.isNotEmpty && data.length < 200)) {
        statusMessage = '$statusMessage：$data';
      }
    }
    return Error(statusMessage, code: res.statusCode);
  }

  static String _api(String server, String url) => '$server/api/$url';

  /// 在当前节点上执行请求；节点级失败（网络异常 / 5xx / 503）时自动切换到下一节点重试。
  /// [request] 接收节点地址，返回 Dio 响应。
  static Future<Response> _withFailover(
    Future<Response> Function(String server) request,
  ) async {
    final count = SponsorBlockServers.servers.length;
    for (var i = 0; i < count; i++) {
      final server = SponsorBlockServers.current;
      try {
        final res = await request(server);
        final code = res.statusCode ?? -1;
        if (code == -1 || code >= 500) {
          SponsorBlockServers.markCurrentFailed();
          continue;
        }
        return res;
      } catch (_) {
        SponsorBlockServers.markCurrentFailed();
      }
    }
    // 所有节点都失败，用当前节点再发一次以拿到可展示的错误。
    return request(SponsorBlockServers.current);
  }

  static Future<LoadingState<List<SegmentItemModel>>> getSkipSegments({
    required String bvid,
    required int cid,
  }) async {
    final res = await _withFailover(
      (server) => Request().get(
        _api(server, SponsorBlockApi.skipSegments),
        queryParameters: {
          'videoID': bvid,
          'cid': cid,
        },
        options: options,
      ),
    );

    if (res.statusCode == 200) {
      if (res.data case final List list) {
        return Success(list.map((i) => SegmentItemModel.fromJson(i)).toList());
      }
    }
    return getErrMsg(res);
  }

  static Future<LoadingState<void>> voteOnSponsorTime({
    required String uuid,
    int? type,
    SegmentType? category,
  }) async {
    assert((type == null) != (category == null));
    final res = await _withFailover(
      (server) => Request().post(
        _api(server, SponsorBlockApi.voteOnSponsorTime),
        queryParameters: {
          'UUID': uuid,
          'type': ?type,
          'category': ?category?.name,
          'userID': Pref.blockUserID,
        },
        options: options,
      ),
    );
    return res.statusCode == 200 ? const Success(null) : getErrMsg(res);
  }

  static Future<LoadingState<void>> viewedVideoSponsorTime(String uuid) async {
    final res = await _withFailover(
      (server) => Request().post(
        _api(server, SponsorBlockApi.viewedVideoSponsorTime),
        data: {'UUID': uuid},
        options: options,
      ),
    );
    return res.statusCode == 200 ? const Success(null) : getErrMsg(res);
  }

  /// 节点健康检查。上游插件从 v0.25.x 起改用 GET /api/ready，返回 200（正文 OK）。
  static Future<LoadingState<void>> ready() async {
    final res = await _withFailover(
      (server) => Request().get(
        _api(server, SponsorBlockApi.ready),
        options: options,
      ),
    );
    if (res.statusCode == 200) {
      return const Success(null);
    }
    return getErrMsg(res);
  }

  static Future<LoadingState<UserInfo>> userInfo(
    List<String> query, {
    String? userId,
  }) async {
    final res = await _withFailover(
      (server) => Request().get(
        _api(server, SponsorBlockApi.userInfo),
        queryParameters: {
          'userID': userId ?? Pref.blockUserID,
          'values': jsonEncode(query),
        },
        options: options,
      ),
    );
    if (res.statusCode == 200) {
      return Success(UserInfo.fromJson(res.data));
    }
    return getErrMsg(res);
  }

  static Future<LoadingState<List<SegmentItemModel>>> postSkipSegments({
    required String bvid,
    required int cid,
    required double videoDuration,
    required List<PostSegmentModel> segments,
  }) async {
    final res = await _withFailover(
      (server) => Request().post(
        _api(server, SponsorBlockApi.skipSegments),
        data: {
          'videoID': bvid,
          'cid': cid.toString(),
          'userID': Pref.blockUserID,
          'userAgent': kDebugMode
              ? Constants.userAgent
              : '${Constants.appName}/${BuildConfig.versionName}',
          'videoDuration': videoDuration,
          'segments': segments
              .map(
                (item) => {
                  'segment': [item.segment.first, item.segment.second],
                  'category': item.category.name,
                  'actionType': item.actionType.name,
                },
              )
              .toList(),
        },
        options: options,
      ),
    );

    if (res.statusCode == 200) {
      if (res.data case final List list) {
        return Success(list.map((i) => SegmentItemModel.fromJson(i)).toList());
      }
    }
    return getErrMsg(res);
  }

  /// {
  ///   "bvID": string,     // B站视频BVID
  ///   "cid": string,      // 视频CID
  ///   "ytbID": string,    // YouTube视频ID
  ///   "UUID": string,     // 绑定记录的UUID
  ///   "votes": int,       // 绑定记录的投票数
  ///   "locked": int,      // 绑定记录是否锁定
  /// }
  static Future<LoadingState<String>> getPortVideo({
    required String bvid,
    required int cid,
  }) async {
    final res = await _withFailover(
      (server) => Request().get(
        _api(server, SponsorBlockApi.portVideo),
        queryParameters: {
          'videoID': bvid,
          'cid': cid.toString(),
        },
        options: options,
      ),
    );

    if (res.statusCode == 200) {
      if (res.data case final Map<String, dynamic> data) {
        if (data['ytbID'] case String ytbId) {
          return Success(ytbId);
        }
      }
    }
    return getErrMsg(res);
  }

  static Future<LoadingState<String>> postPortVideo({
    required String bvid,
    required int cid,
    required String ytbId,
    required int videoDuration,
  }) async {
    final res = await _withFailover(
      (server) => Request().post(
        _api(server, SponsorBlockApi.portVideo),
        data: {
          'bvID': bvid,
          'cid': cid.toString(),
          'ytbID': ytbId,
          'userID': Pref.blockUserID,
          'biliDuration': videoDuration,
        },
        options: options,
      ),
    );

    if (res.statusCode == 200) {
      if (res.data case final Map<String, dynamic> data) {
        if (data['UUID'] case String uuid) {
          return Success(uuid);
        }
      }
    }
    return getErrMsg(res);
  }
}
