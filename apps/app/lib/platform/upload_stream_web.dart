import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';
import 'package:http/http.dart' as http;
import 'package:web/web.dart' as web;

class StreamingUploadResult {
  final int statusCode;
  final String body;

  const StreamingUploadResult({
    required this.statusCode,
    required this.body,
  });
}

Future<StreamingUploadResult> uploadMultipartStream({
  required Uri uri,
  required String filename,
  String? token,
  Stream<List<int>> Function()? openRead,
  Future<int> Function()? length,
  Object? webBlob,
  List<int>? bytes,
  String? coverFilename,
  List<int>? coverBytes,
  Object? coverWebBlob,
  http.Client? client,
  void Function(int sent, int total)? onProgress,
}) async {
  if (webBlob != null) {
    final blob = webBlob as web.Blob;
    final formData = web.FormData();
    formData.append('file', blob, filename);

    if (coverWebBlob != null) {
      formData.append(
        'cover',
        coverWebBlob as web.Blob,
        coverFilename ?? 'cover.jpg',
      );
    } else if (coverBytes != null && coverBytes.isNotEmpty) {
      final coverUint8 =
          coverBytes is Uint8List ? coverBytes : Uint8List.fromList(coverBytes);
      final coverBlob = web.Blob([coverUint8.toJS].toJS);
      formData.append('cover', coverBlob, coverFilename ?? 'cover.jpg');
    }

    final completer = Completer<StreamingUploadResult>();
    final xhr = web.XMLHttpRequest();
    xhr.open('POST', uri.toString());
    if (token != null && token.isNotEmpty) {
      xhr.setRequestHeader('Authorization', 'Bearer $token');
    }

    xhr.upload.addEventListener(
      'progress',
      (web.ProgressEvent e) {
        if (e.lengthComputable && e.total > 0) {
          onProgress?.call(e.loaded, e.total);
        }
      }.toJS,
    );

    xhr.addEventListener(
      'load',
      (web.Event _) {
        if (!completer.isCompleted) {
          completer.complete(
            StreamingUploadResult(
              statusCode: xhr.status,
              body: xhr.responseText,
            ),
          );
        }
      }.toJS,
    );

    xhr.addEventListener(
      'error',
      (web.Event _) {
        if (!completer.isCompleted) {
          completer.completeError(
            Exception('Network error uploading $filename'),
          );
        }
      }.toJS,
    );

    xhr.addEventListener(
      'abort',
      (web.Event _) {
        if (!completer.isCompleted) {
          completer.completeError(
            Exception('Upload aborted for $filename'),
          );
        }
      }.toJS,
    );

    xhr.send(formData);
    return completer.future;
  }

  // Fallback for byte-buffered uploads (e.g. tests or small payloads).
  final request = http.MultipartRequest('POST', uri);
  if (token != null && token.isNotEmpty) {
    request.headers['Authorization'] = 'Bearer $token';
  }
  if (bytes != null) {
    request.files.add(
      http.MultipartFile.fromBytes(
        'file',
        bytes,
        filename: filename,
      ),
    );
  } else {
    throw ArgumentError('Either webBlob or bytes must be provided on Web');
  }
  if (coverBytes != null && coverBytes.isNotEmpty) {
    request.files.add(
      http.MultipartFile.fromBytes(
        'cover',
        coverBytes,
        filename: coverFilename ?? 'cover.jpg',
      ),
    );
  }

  final ownsClient = client == null;
  final effectiveClient = client ?? http.Client();
  try {
    final streamed = await effectiveClient.send(request);
    final response = await http.Response.fromStream(streamed);
    onProgress?.call(bytes.length, bytes.length);
    return StreamingUploadResult(
      statusCode: response.statusCode,
      body: response.body,
    );
  } finally {
    if (ownsClient) {
      effectiveClient.close();
    }
  }
}
