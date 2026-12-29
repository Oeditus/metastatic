// Null safety, cascades and conditional access in Dart.

class Config {
  String? host;
  int? port;

  Config withHost(String value) {
    host = value;
    return this;
  }

  Config withPort(int value) {
    port = value;
    return this;
  }

  String describe() {
    final h = host ?? 'localhost';
    final p = port ?? 8080;
    return '$h:$p';
  }
}

void main() {
  final config = Config()
    ..withHost('example.com')
    ..withPort(9090);

  print(config.describe());

  String? maybe;
  print(maybe?.length);
  print(maybe ?? 'fallback');

  final list = <String?>['a', null, 'c'];
  for (final item in list) {
    print(item?.toUpperCase() ?? '-');
  }

  final map = <String, int>{'one': 1, 'two': 2};
  print(map['one'] ?? 0);
  print(map.length);
}
