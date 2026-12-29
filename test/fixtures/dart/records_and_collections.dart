// Records, collections and destructuring in Dart.

typedef Point = ({int x, int y});

Point origin() => (x: 0, y: 0);

(int, int) swap((int, int) pair) {
  final (a, b) = pair;
  return (b, a);
}

void main() {
  final point = origin();
  print(point.x);
  print(point.y);

  final (first, second) = swap((1, 2));
  print(first);
  print(second);

  final list = [1, 2, 3, 4, 5];
  final evens = list.where((n) => n % 2 == 0).toList();
  final squares = evens.map((n) => n * n).toList();
  final sum = squares.reduce((a, b) => a + b);
  print(sum);

  final spread = [...list, 6, 7];
  print(spread.length);

  final set = <int>{1, 2, 2, 3};
  print(set.length);
}
