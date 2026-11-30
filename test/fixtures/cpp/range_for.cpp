int sum_array(int* arr, int n) {
    int total = 0;
    for (int i = 0; i < n; i++) {
        total += arr[i];
    }
    return total;
}

void double_elements() {
    int nums[] = {1, 2, 3, 4, 5};
    for (auto& n : nums) {
        n *= 2;
    }
}

int count_positive() {
    int data[] = {-3, -1, 0, 2, 5, 7};
    int count = 0;
    for (const auto& x : data) {
        if (x > 0) {
            count++;
        }
    }
    return count;
}
