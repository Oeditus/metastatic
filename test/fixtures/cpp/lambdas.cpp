void lambda_example() {
    auto square = [](int x) { return x * x; };
    auto add = [](int a, int b) { return a + b; };
    int result = square(5);

    int factor = 10;
    auto multiply = [factor](int x) { return x * factor; };
    auto ref_capture = [&factor](int x) { factor = x; return factor; };

    auto generic = [](auto a, auto b) { return a + b; };
}
