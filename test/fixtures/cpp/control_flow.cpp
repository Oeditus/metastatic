int abs_val(int x) {
    if (x < 0) {
        return -x;
    } else {
        return x;
    }
}

int factorial(int n) {
    int result = 1;
    while (n > 1) {
        result *= n;
        n--;
    }
    return result;
}

int sum_to(int n) {
    int total = 0;
    for (int i = 1; i <= n; i++) {
        total += i;
    }
    return total;
}

int do_while_example(int x) {
    int count = 0;
    do {
        count++;
        x /= 2;
    } while (x > 0);
    return count;
}
