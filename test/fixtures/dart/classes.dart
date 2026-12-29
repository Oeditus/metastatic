// Classes, constructors and exception handling in Dart.

class Point {
  final int x;
  final int y;

  Point(this.x, this.y);

  int sum() {
    return x + y;
  }

  Point translate(int dx, int dy) {
    return Point(x + dx, y + dy);
  }
}

class Counter {
  int _count = 0;

  void increment() {
    _count++;
  }

  int get value => _count;
}

int safeDivide(int a, int b) {
  try {
    if (b == 0) {
      throw Exception('division by zero');
    }
    return a ~/ b;
  } catch (e) {
    print(e);
    return 0;
  }
}

void main() {
  final p = Point(1, 2);
  print(p.sum());
  print(safeDivide(10, 2));
  print(safeDivide(10, 0));
}
