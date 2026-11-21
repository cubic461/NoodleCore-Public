// test_file.nc - Test file I/O

fn main(): int
    let content: str = __builtin_file_read_all("test_loader.nc")
    let lines: [str] = __builtin_split(content, "\n")
    let count: int = __builtin_array_length(lines)
    print("Lines in test_loader.nc:")
    print(count)
    return count
