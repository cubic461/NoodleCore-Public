// test_file_io.nc

fn main(): int
    let exists: bool = __builtin_file_exists("test_len.nc")
    print("File exists:")
    print(exists)
    return 1
