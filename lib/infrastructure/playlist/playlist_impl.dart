import 'dart:convert';
import 'dart:developer';
import 'dart:io';

import 'package:dartz/dartz.dart';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:fluxtube/core/api_client.dart';
import 'package:fluxtube/domain/core/api_end_points.dart';
import 'package:fluxtube/domain/core/failure/main_failure.dart';
import 'package:fluxtube/domain/playlist/models/invidious/invidious_playlist_resp.dart';
import 'package:fluxtube/domain/playlist/models/piped/playlist_resp.dart';
import 'package:fluxtube/domain/playlist/models/piped/playlist_video.dart';
import 'package:fluxtube/domain/playlist/playlist_service.dart';
import 'package:fluxtube/infrastructure/grayjay/grayjay_channel.dart';
import 'package:fluxtube/infrastructure/smarttube/smarttube_channel.dart';
import 'package:injectable/injectable.dart';

@LazySingleton(as: PlaylistService)
class PlaylistImpl implements PlaylistService {
  static const _newPipeChannel = MethodChannel('com.fazilvk.fluxtube/newpipe');

  PlaylistResp _parseNativePlaylist(Map<String, dynamic> map) {
    final videos = (map['videos'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(
          (v) => PlaylistVideo(
            url: v['url'] as String?,
            title: v['name'] as String?,
            thumbnail: v['thumbnailUrl'] as String?,
            uploaderName: v['uploaderName'] as String?,
            uploaderUrl: v['uploaderUrl'] as String?,
            uploaderAvatar: v['uploaderAvatarUrl'] as String?,
            uploadedDate: v['uploadDate'] as String?,
            duration: (v['duration'] as num?)?.toInt(),
            views: (v['viewCount'] as num?)?.toInt(),
            uploaderVerified: v['uploaderVerified'] as bool?,
            isShort: v['isShort'] as bool?,
          ),
        )
        .toList();
    return PlaylistResp(
      name: map['name'] as String?,
      thumbnailUrl: map['thumbnailUrl'] as String?,
      uploader: map['uploaderName'] as String?,
      uploaderUrl: map['uploaderUrl'] as String?,
      uploaderAvatar: map['uploaderAvatarUrl'] as String?,
      videos: (map['streamCount'] as num?)?.toInt() ?? videos.length,
      relatedStreams: videos,
      nextpage: map['nextPage'] as String?,
    );
  }

  @override
  Future<Either<MainFailure, PlaylistResp>> getPlaylistData({
    required String playlistId,
  }) async {
    if (Platform.isAndroid) {
      // Watch Later / Liked require authenticated InnerTube directly.
      // Prefer SmartTube TV OAuth2 first; fall back to FUTO (GrayJay) cookies.
      if (playlistId == 'WL' || playlistId == 'LL') {
        try {
          if (await SmartTubeChannel.getTvAuthStatus()) {
            final raw =
                await SmartTubeChannel.getAuthenticatedPlaylist(playlistId);
            if (raw != null && raw.isNotEmpty) {
              return Right(_parseNativePlaylist(
                  jsonDecode(raw) as Map<String, dynamic>));
            }
          }
        } catch (e) {
          log('TV OAuth2 getPlaylist($playlistId) failed, trying FUTO fallback: $e');
        }
        try {
          if (await GrayJayChannel.getAuthStatus()) {
            final raw =
                await GrayJayChannel.getAuthenticatedPlaylist(playlistId);
            if (raw != null && raw.isNotEmpty) {
              return Right(_parseNativePlaylist(
                  jsonDecode(raw) as Map<String, dynamic>));
            }
          }
        } catch (e) {
          log('Authenticated getPlaylist($playlistId) failed: $e');
        }
      }
      try {
        final raw = await _newPipeChannel.invokeMethod<String>(
          'getPlaylist',
          {'id': playlistId},
        );
        if (raw != null && raw.isNotEmpty) {
          return Right(_parseNativePlaylist(
              jsonDecode(raw) as Map<String, dynamic>));
        }
      } catch (e) {
        log('Native getPlaylist($playlistId) failed, trying authenticated TV/FUTO: $e');
        try {
          if (await SmartTubeChannel.getTvAuthStatus()) {
            final raw =
                await SmartTubeChannel.getAuthenticatedPlaylist(playlistId);
            if (raw != null && raw.isNotEmpty) {
              return Right(_parseNativePlaylist(
                  jsonDecode(raw) as Map<String, dynamic>));
            }
          }
        } catch (tvError) {
          log('TV OAuth2 getPlaylist($playlistId) fallback failed: $tvError');
        }
        try {
          if (await GrayJayChannel.getAuthStatus()) {
            final raw =
                await GrayJayChannel.getAuthenticatedPlaylist(playlistId);
            if (raw != null && raw.isNotEmpty) {
              return Right(_parseNativePlaylist(
                  jsonDecode(raw) as Map<String, dynamic>));
            }
          }
        } catch (authError) {
          log('Authenticated getPlaylist($playlistId) fallback failed: $authError');
        }
      }
    }

    try {
      log('${ApiEndPoints.playlist}$playlistId');
      final Response response =
          await ApiClient.dio.get('${ApiEndPoints.playlist}$playlistId');
      if (response.statusCode == 200 || response.statusCode == 201) {
        return Right(PlaylistResp.fromJson(response.data));
      } else {
        log('Err on getPlaylistData: ${response.statusCode}');
        return const Left(MainFailure.serverFailure());
      }
    } catch (e) {
      log('Err on getPlaylistData: $e');
      return const Left(MainFailure.clientFailure());
    }
  }

  @override
  Future<Either<MainFailure, PlaylistResp>> getMorePlaylistVideos({
    required String playlistId,
    required String nextPage,
  }) async {
    try {
      final url =
          '${ApiEndPoints.morePlaylistVideos}$playlistId?nextpage=${Uri.encodeComponent(nextPage)}';
      log(url);
      final Response response = await ApiClient.dio.get(url);
      if (response.statusCode == 200 || response.statusCode == 201) {
        return Right(PlaylistResp.fromJson(response.data));
      } else {
        log('Err on getMorePlaylistVideos: ${response.statusCode}');
        return const Left(MainFailure.serverFailure());
      }
    } catch (e) {
      log('Err on getMorePlaylistVideos: $e');
      return const Left(MainFailure.clientFailure());
    }
  }

  @override
  Future<Either<MainFailure, InvidiousPlaylistResp>> getInvidiousPlaylistData({
    required String playlistId,
  }) async {
    try {
      log('${InvidiousApiEndpoints.playlist}$playlistId');
      final Response response = await ApiClient.dio
          .get('${InvidiousApiEndpoints.playlist}$playlistId');
      if (response.statusCode == 200 || response.statusCode == 201) {
        return Right(InvidiousPlaylistResp.fromJson(response.data));
      } else {
        log('Err on getInvidiousPlaylistData: ${response.statusCode}');
        return const Left(MainFailure.serverFailure());
      }
    } catch (e) {
      log('Err on getInvidiousPlaylistData: $e');
      return const Left(MainFailure.clientFailure());
    }
  }
}
