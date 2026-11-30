int safe_divide(int a, int b) {
    if (b == 0) {
        throw -1;
    }
    return a / b;
}

int try_divide(int a, int b) {
    try {
        return safe_divide(a, b);
    } catch (int e) {
        return -1;
    }
}

double try_multiple() {
    try {
        throw 3.14;
    } catch (int e) {
        return 0.0;
    } catch (double d) {
        return d;
    } catch (...) {
        return -1.0;
    }
}
