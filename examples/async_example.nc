// Async Runtime Example
// Demonstrates async/await support in NoodleCore

// Example from the task specification
async fn fetch_data():
    return await some_async_op()

// More complex example
async fn fetch_user(id: int)
    await sleep(0.1)
    return "User loaded"

async fn main():
    let user = await fetch_user(1)
    return user
