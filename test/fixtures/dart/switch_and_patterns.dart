// Switch statements, switch expressions and pattern matching in Dart.

String describeNumber(int value) {
  switch (value) {
    case 0:
      return 'zero';
    case 1:
    case 2:
      return 'small';
    default:
      return 'large';
  }
}

String grade(int score) {
  return switch (score) {
    >= 90 => 'A',
    >= 80 => 'B',
    >= 70 => 'C',
    _ => 'F',
  };
}

void main() {
  print(describeNumber(0));
  print(describeNumber(1));
  print(describeNumber(99));
  print(grade(95));
  print(grade(72));
  print(grade(10));
}
