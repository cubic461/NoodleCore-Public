// Simple array test in Noodle
// Test array creation en basic operations

fn main(): int
    print("Array test:")

    // Maak array
    let numbers: [int] = [1, 2, 3, 4, 5]

    print("Length: ")
    let length: int = len(numbers)
    print(length)

    // Som berekenen
    let sum: int = 0
    let i: int = 0

    while (i < length):
        sum = sum + numbers[i]
        i = i + 1

    print("Sum: ")
    print(sum)

    return sum
