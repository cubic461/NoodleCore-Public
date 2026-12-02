# Contributing to NoodleCore

Thank you for your interest in contributing to NoodleCore! We welcome
contributions from everyone — bug fixes, features, documentation, tests, and
ideas.

## Table of Contents

- [Getting Started](#getting-started)
- [Development Setup](#development-setup)
- [Code Style](#code-style)
- [Commit Messages](#commit-messages)
- [Pull Request Process](#pull-request-process)
- [Testing Requirements](#testing-requirements)
- [Reporting Bugs](#reporting-bugs)
- [Getting Help](#getting-help)

## Getting Started

### Ways to Contribute

- **Report bugs** — Open an issue with a minimal reproduction
- **Suggest features** — Share ideas in GitHub Discussions or Issues
- **Improve documentation** — Fix typos, add examples, clarify explanations
- **Fix bugs** — Pick an issue labeled `good first issue` or `help wanted`
- **Add features** — Implement language features or standard library modules
- **Write tests** — Improve test coverage for existing code

### Development Setup

```bash
# Clone your fork
git clone https://github.com/YOUR_USERNAME/NoodleCore.git
cd NoodleCore

# Install NoodleCore in development mode
# (in de repo-root; de spiegel heeft een platte structuur)
cd .
pip install -e .

# Verify the installation
python -c "from noodle_lang import __version__; print(__version__)"

# Run the test suite
python -m pytest tests/ -v
```

## Code Style

### NoodleCore Source (.nc files)

- Use `snake_case` for variable and function names
- Use `PascalCase` for struct and class names
- Indent with 4 spaces
- Add type annotations for function parameters and return types
- Keep functions focused — one function, one job

```noodle
// Good
fn calculate_average(numbers: [f64], count: i32) -> f64 {
    let mut sum: f64 = 0.0
    let mut i: i32 = 0
    while i < count {
        sum = sum + numbers[i]
        i = i + 1
    }
    return sum / count
}

// Avoid — no types, unclear intent
fn calc(n, c) {
    // ...
}
```

### Python (compiler/tooling)

- Follow [PEP 8](https://peps.python.org/pep-0008/)
- Use descriptive variable names
- Add docstrings for public functions and classes
- Keep functions under 50 lines where possible

### C (generated/transpiler)

- Generated C should be readable and well-commented
- Follow existing patterns in `noodle-lang/build/`

## Commit Messages

Use clear, descriptive commit messages:

```
Add binary search to stdlib

Implements binary_search() in search.nc with O(log n) complexity.
Includes 5 test cases covering edge cases (empty array, single
element, not found).
```

Format:

- **Subject line** — imperative mood, max 72 characters ("Add" not "Added")
- **Blank line**
- **Body** — explain what and why (not how — the diff shows that)

## Pull Request Process

1. **Fork** the repository and create your branch from `main`
2. **Write tests** for your changes (see Testing Requirements below)
3. **Run tests** locally to ensure everything passes
4. **Update documentation** if your change affects public API or behavior
5. **Open a PR** with a clear description:
   - What does this change do?
   - Why is it needed?
   - How was it tested?

A maintainer will review your PR. We aim to respond within 48 hours.

### PR Checklist

- [ ] Tests pass locally (`python -m pytest tests/ -v`)
- [ ] New functionality has tests
- [ ] Documentation updated if needed
- [ ] Commit messages are clear and descriptive
- [ ] No secrets or credentials in code

## Testing Requirements

All contributions that change behavior must include tests:

```bash
# (in de repo-root; de spiegel heeft een platte structuur)
cd .

# Run all tests
python -m pytest tests/ -v

# Run a specific test file (bijv. de parser-tests)
python -m pytest tests/test_parser.py -v

# Run with coverage
python -m pytest tests/ --cov=src --cov-report=term-missing
```

- Every new feature needs at least one test
- Bug fixes should include a regression test
- Aim for at least 80% coverage on new code

## Reporting Bugs

Open a [GitHub Issue](https://github.com/cubic461/NoodleCore-Public/issues) with:

1. **NoodleCore version** (`python -c "from noodle_lang import __version__; print(__version__)"`)
2. **OS and Python version**
3. **Minimal reproduction** — the smallest `.nc` file that triggers the bug
4. **Expected vs actual output**
5. **Error messages** (full stack trace if available)

## Getting Help

- **GitHub Issues** — Bug reports and feature requests
- **GitHub Discussions** — Questions and general discussion

We're a small team building something ambitious. Be patient, be kind, and
welcome aboard!
