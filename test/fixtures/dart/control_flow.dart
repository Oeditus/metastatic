// Control flow and basic expressions in Dart.

int add(int a, int b) {
  return a + b;
}

int compare(int x, int y) {
  if (x > y) {
    return 1;
  } else if (x < y) {
    return -1;
  } else {
    return 0;
  }
}

int sumTo(int n) {
  var total = 0;
  for (var i = 0; i < n; i++) {
    total += i;
  }
  return total;
}

int countdown(int n) {
  var count = 0;
  while (n > 0) {
    count++;
    n--;
  }
  return count;
}

void main() {
  print(add(1, 2));
  print(compare(3, 4));
  print(sumTo(10));
  print(countdown(5));
}
