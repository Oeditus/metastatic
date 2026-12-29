// Mixins, enums, extensions and typedefs in Dart.

mixin Greeter {
  String get greeting;

  String greet(String name) => '$greeting, $name!';
}

enum Color {
  red,
  green,
  blue,
}

extension StringExtras on String {
  String get shouted => toUpperCase();

  bool get isBlank => trim().isEmpty;
}

typedef IntPredicate = bool Function(int value);

class Person with Greeter {
  final String name;

  Person(this.name);

  @override
  String get greeting => 'Hello';
}

bool isEven(int value) => value % 2 == 0;

void main() {
  final person = Person('Ada');
  print(person.greet('world'));
  print(Color.red);
  print('hi'.shouted);
  final IntPredicate predicate = isEven;
  print(predicate(4));
}
