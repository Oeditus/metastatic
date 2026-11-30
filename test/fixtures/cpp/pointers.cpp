void swap(int* a, int* b) {
    int temp = *a;
    *a = *b;
    *b = temp;
}

int* find_max(int* arr, int size) {
    int* max = arr;
    for (int i = 1; i < size; i++) {
        if (arr[i] > *max) {
            max = &arr[i];
        }
    }
    return max;
}
