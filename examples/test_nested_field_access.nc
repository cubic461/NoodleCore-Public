// test_nested_field_access.nc
// Test nested field access: a.b.c

struct Address {
    street: string,
    city: string,
    country: string
}

struct Person {
    name: string,
    age: int,
    address: Address
}

struct Company {
    name: string,
    ceo: Person
}

fn main(): int {
    // Create nested structs
    let addr: Address = Address {
        street: "123 Main St",
        city: "Amsterdam",
        country: "Netherlands"
    }
    
    let person: Person = Person {
        name: "Alice",
        age: 30,
        address: addr
    }
    
    let company: Company = Company {
        name: "NoodleCorp",
        ceo: person
    }
    
    // Test single field access
    print(person.name)
    print(person.age)
    
    // Test nested field access (2 levels)
    print(company.ceo.name)
    print(company.ceo.age)
    
    // Test deeply nested field access (3 levels)
    print(company.ceo.address.city)
    print(company.ceo.address.country)
    
    return 0
}
