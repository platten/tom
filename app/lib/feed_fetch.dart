import 'dart:convert';

import 'package:http/http.dart' as http;

/// Outcome of fetching one URL feed: fresh ICS text plus the etag the server
/// offered for next time, or "not modified" against the stored etag.
class FeedFetch {
  const FeedFetch.fresh(this.icsText, this.etag) : notModified = false;
  const FeedFetch.notModified()
      : icsText = null,
        etag = null,
        notModified = true;

  final String? icsText;
  final String? etag;
  final bool notModified;
}

/// A non-success HTTP status from a feed URL.
class FeedFetchException implements Exception {
  const FeedFetchException(this.url, this.statusCode);

  final String url;
  final int statusCode;

  @override
  String toString() => 'feed $url responded with HTTP $statusCode';
}

/// HTTP for URL feeds; parsing and persistence stay in Rust (`sync_feed`).
/// Fetching lives here because every bridge method is synchronous — a blocking
/// request in Rust would run on the UI thread. The client is injectable so
/// tests drive responses with `MockClient` instead of the network.
class FeedFetcher {
  FeedFetcher({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;

  /// GETs [url], sending `If-None-Match: etag` when the feed has one stored.
  Future<FeedFetch> fetch(String url, {String? etag}) async {
    final headers =
        etag == null ? const <String, String>{} : {'If-None-Match': etag};
    final res = await _client.get(Uri.parse(url), headers: headers);
    if (res.statusCode == 304) return const FeedFetch.notModified();
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw FeedFetchException(url, res.statusCode);
    }
    // `res.body` would honour a content-type charset and silently default to
    // latin1; ICS is UTF-8 (RFC 5545), so decode the bytes explicitly.
    return FeedFetch.fresh(utf8.decode(res.bodyBytes), res.headers['etag']);
  }

  void close() => _client.close();
}
