final class V1Backup {
  static Future<V1Backup> read(Stream<List<int>> chunks) async {
    throw UnimplementedError('V1 backup decoding is not implemented.');
  }

  String encode() => throw UnimplementedError('V1 backup encoding is not implemented.');
}
