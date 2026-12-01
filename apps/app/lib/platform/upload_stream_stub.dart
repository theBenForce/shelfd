import 'dart:async';
import 'package:http/http.dart' as http;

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
  final request = http.MultipartRequest('POST', uri);
  if (token != null && token.isNotEmpty) {
    request.headers['Authorization'] = 'Bearer $token';
  }

  if (openRead != null && length != null) {
    final totalLength = await length();
    var sent = 0;
    final rawStream = openRead();
    final trackedStream = rawStream.transform<List<int>>(
      StreamTransformer.fromHandlers(
        handleData: (chunk, sink) {
          sent += chunk.length;
          onProgress?.call(sent, totalLength);
          sink.add(chunk);
        },
      ),
    );
    request.files.add(
      http.MultipartFile(
        'file',
        trackedStream,
        totalLength,
        filename: filename,
      ),
    );
  } else if (bytes != null) {
    request.files.add(
      http.MultipartFile.fromBytes(
        'file',
        bytes,
        filename: filename,
      ),
    );
  } else {
    throw ArgumentError('Either openRead+length or bytes must be provided');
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
    if (bytes != null && openRead == null) {
      onProgress?.call(bytes.length, bytes.length);
    }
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
