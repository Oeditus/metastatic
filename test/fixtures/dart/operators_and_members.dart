// Getters, setters, operators and static members in Dart.

class Vector {
  final double x;
  final double y;

  Vector(this.x, this.y);

  static Vector get zero => Vector(0, 0);

  double get magnitude => (x * x + y * y);

  Vector operator +(Vector other) => Vector(x + other.x, y + other.y);

  Vector operator -(Vector other) => Vector(x - other.x, y - other.y);

  @override
  String toString() => 'Vector($x, $y)';

  @override
  bool operator ==(Object other) =>
      other is Vector && other.x == x && other.y == y;

  @override
  int get hashCode => Object.hash(x, y);
}

class Temperature {
  double _celsius = 0;

  double get celsius => _celsius;

  set celsius(double value) {
    _celsius = value;
  }

  double get fahrenheit => _celsius * 9 / 5 + 32;
}

void main() {
  final a = Vector(1, 2);
  final b = Vector(3, 4);
  print(a + b);
  print(a == b);
  print(Vector.zero.magnitude);

  final t = Temperature();
  t.celsius = 100;
  print(t.fahrenheit);
}
