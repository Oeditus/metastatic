// Async functions, futures and generators in Dart.

Future<int> fetchCount(String key) async {
  await Future<void>.delayed(const Duration(milliseconds: 10));
  return key.length;
}

Future<List<int>> fetchAll(List<String> keys) async {
  final results = <int>[];
  for (final key in keys) {
    results.add(await fetchCount(key));
  }
  return results;
}

Stream<int> countUp(int limit) async* {
  for (var i = 0; i < limit; i++) {
    yield i;
  }
}

Iterable<int> doubled(List<int> values) sync* {
  for (final value in values) {
    yield value * 2;
  }
}

void main() async {
  final total = await fetchCount('abc');
  print(total);

  await for (final n in countUp(3)) {
    print(n);
  }
}
