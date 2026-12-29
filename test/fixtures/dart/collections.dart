// Collections and iteration in Dart.

List<int> squares(List<int> numbers) {
  return numbers.map((n) => n * n).toList();
}

int total(List<int> numbers) {
  var sum = 0;
  for (final n in numbers) {
    sum += n;
  }
  return sum;
}

Map<String, int> counts(List<String> words) {
  final result = <String, int>{};
  for (final word in words) {
    result[word] = (result[word] ?? 0) + 1;
  }
  return result;
}

void main() {
  final numbers = [1, 2, 3, 4];
  print(squares(numbers));
  print(total(numbers));
  print(counts(['a', 'b', 'a']));
}
