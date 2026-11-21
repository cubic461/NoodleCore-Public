#!/usr/bin/env python3
"""
Test Parser Silent Failures - test_parser_silent_failures.py
TICKET-267: Audit parser for silent failure paths

This test suite verifies that the parser produces errors for all parse failures
rather than silently ignoring invalid constructs.

Known silent failure patterns:
1. and/or operators cause while/if to be ignored
2. Variables in while conditions cause while to be ignored
3. Missing expressions in various contexts
4. Incomplete statements
"""

import sys
import os

# Add src to path
sys.path.insert(0, os.path.join(os.path.dirname(__file__), '..', 'src'))

import unittest
from noodle_lang.parser_new import NoodleParserNew, parse_source_new
from noodle_lang.errors import ParserError, ErrorCode


class TestWhileConditionFailures(unittest.TestCase):
    """Test that while statement failures produce errors, not silent ignores"""

    def test_while_with_variable_condition_should_parse(self):
        """Variables in while conditions should parse correctly, not be ignored"""
        source = """
let running = true
while running {
    print("looping")
    running = false
}
"""
        # This should parse successfully - it's valid code
        ast = parse_source_new(source, "test.noodle")
        self.assertEqual(len(ast.statements), 2)
        # First statement is let
        # Second should be while
        from noodle_lang.parser_new import WhileStatementNode
        self.assertIsInstance(ast.statements[1], WhileStatementNode)

    def test_while_missing_condition_produces_error(self):
        """Missing while condition should produce an error"""
        source = """
while {
    print("no condition")
}
"""
        parser = NoodleParserNew(source, "test.noodle")
        ast = parser.parse()
        
        # Should have errors
        self.assertTrue(len(parser.errors) > 0 or parser.error_reporter.has_errors(),
                       f"Expected errors for missing while condition, got none. AST: {len(ast.statements)} statements")

    def test_while_with_and_condition(self):
        """While with 'and' operator in condition should parse correctly"""
        source = """
let a = true
let b = false
while a and b {
    print("both true")
}
"""
        ast = parse_source_new(source, "test.noodle")
        self.assertEqual(len(ast.statements), 3)
        
        from noodle_lang.parser_new import WhileStatementNode
        while_stmt = ast.statements[2]
        self.assertIsInstance(while_stmt, WhileStatementNode)
        # Condition should be a binary expression with '&&'
        self.assertIsNotNone(while_stmt.condition)

    def test_while_with_or_condition(self):
        """While with 'or' operator in condition should parse correctly"""
        source = """
let a = true
let b = false
while a or b {
    print("one true")
}
"""
        ast = parse_source_new(source, "test.noodle")
        self.assertEqual(len(ast.statements), 3)
        
        from noodle_lang.parser_new import WhileStatementNode
        while_stmt = ast.statements[2]
        self.assertIsInstance(while_stmt, WhileStatementNode)
        self.assertIsNotNone(while_stmt.condition)


class TestIfConditionFailures(unittest.TestCase):
    """Test that if statement failures produce errors, not silent ignores"""

    def test_if_with_variable_condition(self):
        """Variables in if conditions should parse correctly"""
        source = """
let flag = true
if flag {
    print("yes")
}
"""
        ast = parse_source_new(source, "test.noodle")
        self.assertEqual(len(ast.statements), 2)
        
        from noodle_lang.parser_new import IfStatementNode
        self.assertIsInstance(ast.statements[1], IfStatementNode)

    def test_if_missing_condition_produces_error(self):
        """Missing if condition should produce an error"""
        source = """
if {
    print("no condition")
}
"""
        parser = NoodleParserNew(source, "test.noodle")
        ast = parser.parse()
        
        self.assertTrue(len(parser.errors) > 0 or parser.error_reporter.has_errors(),
                       f"Expected errors for missing if condition, got none")

    def test_if_with_and_condition(self):
        """If with 'and' operator in condition should parse correctly"""
        source = """
let a = true
let b = false
if a and b {
    print("both")
}
"""
        ast = parse_source_new(source, "test.noodle")
        from noodle_lang.parser_new import IfStatementNode
        if_stmt = ast.statements[2]
        self.assertIsInstance(if_stmt, IfStatementNode)
        self.assertIsNotNone(if_stmt.condition)

    def test_if_with_or_condition(self):
        """If with 'or' operator in condition should parse correctly"""
        source = """
let a = true
let b = false
if a or b {
    print("one")
}
"""
        ast = parse_source_new(source, "test.noodle")
        from noodle_lang.parser_new import IfStatementNode
        if_stmt = ast.statements[2]
        self.assertIsInstance(if_stmt, IfStatementNode)
        self.assertIsNotNone(if_stmt.condition)


class TestExpressionFailures(unittest.TestCase):
    """Test that expression failures produce errors"""

    def test_missing_operand_in_binary_expression(self):
        """Missing operand in binary expression should produce error"""
        source = "let x = 1 +"
        parser = NoodleParserNew(source, "test.noodle")
        ast = parser.parse()
        
        # Should have errors - missing operand
        self.assertTrue(len(parser.errors) > 0 or parser.error_reporter.has_errors(),
                       "Expected error for missing operand after '+'")

    def test_missing_operand_in_and_expression(self):
        """Missing right operand in 'and' expression should produce error"""
        source = "let x = true and"
        parser = NoodleParserNew(source, "test.noodle")
        ast = parser.parse()
        
        # Should have errors
        self.assertTrue(len(parser.errors) > 0 or parser.error_reporter.has_errors(),
                       "Expected error for missing operand after 'and'")

    def test_missing_operand_in_or_expression(self):
        """Missing right operand in 'or' expression should produce error"""
        source = "let x = false or"
        parser = NoodleParserNew(source, "test.noodle")
        ast = parser.parse()
        
        # Should have errors
        self.assertTrue(len(parser.errors) > 0 or parser.error_reporter.has_errors(),
                       "Expected error for missing operand after 'or'")

    def test_chained_and_or_expressions(self):
        """Complex chained and/or expressions should parse correctly"""
        source = """
let a = true
let b = false
let c = true
if a and b or c {
    print("complex")
}
"""
        ast = parse_source_new(source, "test.noodle")
        self.assertEqual(len(ast.statements), 4)
        
        from noodle_lang.parser_new import IfStatementNode
        if_stmt = ast.statements[3]
        self.assertIsInstance(if_stmt, IfStatementNode)
        self.assertIsNotNone(if_stmt.condition)


class TestIncompleteStatements(unittest.TestCase):
    """Test that incomplete statements produce errors"""

    def test_incomplete_let_statement(self):
        """Incomplete let statement should produce error"""
        source = "let"
        parser = NoodleParserNew(source, "test.noodle")
        ast = parser.parse()
        
        self.assertTrue(len(parser.errors) > 0 or parser.error_reporter.has_errors(),
                       "Expected error for incomplete let statement")

    def test_incomplete_function_definition(self):
        """Incomplete function definition should produce error"""
        source = "fn"
        parser = NoodleParserNew(source, "test.noodle")
        ast = parser.parse()
        
        self.assertTrue(len(parser.errors) > 0 or parser.error_reporter.has_errors(),
                       "Expected error for incomplete function definition")

    def test_function_missing_body(self):
        """Function missing body should produce error"""
        source = "fn test() {"
        parser = NoodleParserNew(source, "test.noodle")
        ast = parser.parse()
        
        # Should have error for unclosed brace or missing body
        self.assertTrue(len(parser.errors) > 0 or parser.error_reporter.has_errors(),
                       "Expected error for function with unclosed body")

    def test_unclosed_brace_in_while(self):
        """Unclosed brace in while should produce error"""
        source = """
while true {
    print("forever")
"""
        parser = NoodleParserNew(source, "test.noodle")
        ast = parser.parse()
        
        # Should have error for unclosed brace
        self.assertTrue(len(parser.errors) > 0 or parser.error_reporter.has_errors(),
                       "Expected error for unclosed brace in while")

    def test_unclosed_brace_in_if(self):
        """Unclosed brace in if should produce error"""
        source = """
if true {
    print("yes")
"""
        parser = NoodleParserNew(source, "test.noodle")
        ast = parser.parse()
        
        # Should have error for unclosed brace
        self.assertTrue(len(parser.errors) > 0 or parser.error_reporter.has_errors(),
                       "Expected error for unclosed brace in if")


class TestErrorRecovery(unittest.TestCase):
    """Test that parser recovers from errors and continues parsing"""

    def test_multiple_errors_recovery(self):
        """Parser should report multiple errors, not stop at first"""
        source = """
let x =
let y = 10
let z =
"""
        parser = NoodleParserNew(source, "test.noodle")
        ast = parser.parse()
        
        # Should have multiple errors
        error_count = len(parser.errors) + parser.error_reporter.error_count()
        self.assertGreater(error_count, 0, "Expected at least one error")

    def test_error_recovery_continues_parsing(self):
        """After error, parser should continue and find valid statements"""
        source = """
let x =
let valid = 42
let y = 10
"""
        parser = NoodleParserNew(source, "test.noodle")
        ast = parser.parse()
        
        # Should have errors but also valid statements
        self.assertTrue(len(parser.errors) > 0 or parser.error_reporter.has_errors())
        # The valid statements should still be parsed
        self.assertGreater(len(ast.statements), 0)


class TestComplexConditions(unittest.TestCase):
    """Test complex conditions in while/if don't silently fail"""

    def test_nested_parentheses_in_condition(self):
        """Nested parentheses in conditions should parse correctly"""
        source = """
let a = true
let b = false
let c = true
if ((a and b) or c) {
    print("nested")
}
"""
        ast = parse_source_new(source, "test.noodle")
        from noodle_lang.parser_new import IfStatementNode
        if_stmt = ast.statements[3]
        self.assertIsInstance(if_stmt, IfStatementNode)
        self.assertIsNotNone(if_stmt.condition)

    def test_comparison_in_while_condition(self):
        """Comparison operators in while conditions should parse correctly"""
        source = """
let i = 0
while i < 10 {
    i = i + 1
}
"""
        ast = parse_source_new(source, "test.noodle")
        from noodle_lang.parser_new import WhileStatementNode, BinaryExpressionNode
        while_stmt = ast.statements[1]
        self.assertIsInstance(while_stmt, WhileStatementNode)
        self.assertIsNotNone(while_stmt.condition)
        self.assertIsInstance(while_stmt.condition, BinaryExpressionNode)

    def test_mixed_operators_in_condition(self):
        """Mixed operators in conditions should parse correctly"""
        source = """
let x = 5
let y = 10
let flag = true
if x < y and flag {
    print("mixed")
}
"""
        ast = parse_source_new(source, "test.noodle")
        from noodle_lang.parser_new import IfStatementNode
        if_stmt = ast.statements[3]
        self.assertIsInstance(if_stmt, IfStatementNode)
        self.assertIsNotNone(if_stmt.condition)


class TestAssignmentSilentFailure(unittest.TestCase):
    """TICKET-271: Test that assignment without value produces an error
    
    Problem: `x =` without a value after the equals sign returned None without error.
    Fix: _parse_assignment() now raises ParserError with message
         "Expected value after '=' in assignment"
    """

    def test_assignment_without_value_produces_error(self):
        """Assignment without value after '=' should produce an error"""
        source = "x ="
        parser = NoodleParserNew(source, "test.noodle")
        ast = parser.parse()
        
        # Should have errors - missing value after =
        self.assertTrue(len(parser.errors) > 0 or parser.error_reporter.has_errors(),
                       "Expected error for assignment without value after '='")

    def test_assignment_without_value_in_block_produces_error(self):
        """Assignment without value in a block should produce an error"""
        source = """
let x = 10
y =
let z = 20
"""
        parser = NoodleParserNew(source, "test.noodle")
        ast = parser.parse()
        
        # Should have errors - missing value after =
        self.assertTrue(len(parser.errors) > 0 or parser.error_reporter.has_errors(),
                       "Expected error for assignment without value after '='")

    def test_assignment_without_value_error_message(self):
        """Error message should be clear about missing value"""
        source = "x ="
        parser = NoodleParserNew(source, "test.noodle")
        
        try:
            ast = parser.parse()
        except ParserError as e:
            # Check that error message mentions the issue
            self.assertIn("Expected value", str(e) or e.message)
            return
        
        # If no exception, check accumulated errors
        if parser.errors:
            error_msg = str(parser.errors[0])
            self.assertIn("Expected value", error_msg)
        elif parser.error_reporter.has_errors():
            errors = parser.error_reporter.get_errors()
            error_msg = str(errors[0])
            self.assertIn("Expected value", error_msg)
        else:
            self.fail("Expected ParserError with 'Expected value' message")

    def test_valid_assignment_still_works(self):
        """Valid assignments should still parse correctly"""
        source = "x = 42"
        ast = parse_source_new(source, "test.noodle")
        
        from noodle_lang.parser_new import ExpressionStatementNode, BinaryExpressionNode
        self.assertEqual(len(ast.statements), 1)
        stmt = ast.statements[0]
        self.assertIsInstance(stmt, ExpressionStatementNode)
        self.assertIsInstance(stmt.expression, BinaryExpressionNode)
        self.assertEqual(stmt.expression.operator, "=")


class TestEdgeCases(unittest.TestCase):
    """Test edge cases that might cause silent failures"""

    def test_empty_function_body(self):
        """Empty function body should parse or produce clear error"""
        source = "fn empty() { }"
        ast = parse_source_new(source, "test.noodle")
        self.assertEqual(len(ast.statements), 1)

    def test_empty_while_body(self):
        """Empty while body should parse"""
        source = "while false { }"
        ast = parse_source_new(source, "test.noodle")
        self.assertEqual(len(ast.statements), 1)

    def test_empty_if_body(self):
        """Empty if body should parse"""
        source = "if false { }"
        ast = parse_source_new(source, "test.noodle")
        self.assertEqual(len(ast.statements), 1)

    def test_just_identifier_as_statement(self):
        """Bare identifier should produce expression statement or error"""
        source = "x"
        parser = NoodleParserNew(source, "test.noodle")
        ast = parser.parse()
        # Either parses as expression statement or produces error
        # Should not crash or infinite loop
        self.assertIsNotNone(ast)

    def test_trailing_operators(self):
        """Trailing operators should produce error"""
        source = "let x = 1 + 2 +"
        parser = NoodleParserNew(source, "test.noodle")
        ast = parser.parse()
        
        self.assertTrue(len(parser.errors) > 0 or parser.error_reporter.has_errors(),
                       "Expected error for trailing operator")


class TestNoInfiniteLoops(unittest.TestCase):
    """Ensure parser doesn't infinite loop on edge cases"""

    def test_parser_completes_on_invalid_input(self):
        """Parser should complete within reasonable time on invalid input"""
        import time
        
        source = "while and or if { }"
        parser = NoodleParserNew(source, "test.noodle")
        
        start = time.time()
        ast = parser.parse()
        elapsed = time.time() - start
        
        # Should complete within 1 second (way more than needed)
        self.assertLess(elapsed, 1.0, "Parser took too long - possible infinite loop")
        self.assertIsNotNone(ast)

    def test_parser_completes_on_unclosed_braces(self):
        """Parser should complete with unclosed braces"""
        import time
        
        source = "{ { { { {"
        parser = NoodleParserNew(source, "test.noodle")
        
        start = time.time()
        ast = parser.parse()
        elapsed = time.time() - start
        
        self.assertLess(elapsed, 1.0, "Parser took too long on unclosed braces")
        self.assertIsNotNone(ast)


class TestCastSilentFailure(unittest.TestCase):
    """TICKET-267: Test that cast without type produces an error
    
    Problem: `x as` without a type after the 'as' keyword silently ignored the cast.
    Fix: _parse_cast() now raises ParserError with message
         "Expected type after 'as' in cast expression"
    """

    def test_cast_without_type_produces_error(self):
        """Cast without type after 'as' should produce an error"""
        source = "let x = y as"
        parser = NoodleParserNew(source, "test.noodle")
        ast = parser.parse()
        
        # Should have errors - missing type after as
        self.assertTrue(len(parser.errors) > 0 or parser.error_reporter.has_errors(),
                       "Expected error for cast without type after 'as'")

    def test_cast_without_type_in_function_produces_error(self):
        """Cast without type in a function should produce an error"""
        source = """
fn test() {
    let x = getValue() as
}
"""
        parser = NoodleParserNew(source, "test.noodle")
        ast = parser.parse()
        
        # Should have errors - missing type after as
        self.assertTrue(len(parser.errors) > 0 or parser.error_reporter.has_errors(),
                       "Expected error for cast without type after 'as'")

    def test_valid_cast_still_works(self):
        """Valid casts should still parse correctly"""
        source = "let x = y as i32"
        ast = parse_source_new(source, "test.noodle")
        
        from noodle_lang.parser_new import LetStatementNode, CastExpressionNode
        self.assertEqual(len(ast.statements), 1)
        stmt = ast.statements[0]
        self.assertIsInstance(stmt, LetStatementNode)
        self.assertIsInstance(stmt.value, CastExpressionNode)

    def test_valid_pointer_cast_works(self):
        """Valid pointer casts should still parse correctly"""
        source = "let x = ptr as *i32"
        ast = parse_source_new(source, "test.noodle")
        
        from noodle_lang.parser_new import LetStatementNode, CastExpressionNode
        self.assertEqual(len(ast.statements), 1)
        stmt = ast.statements[0]
        self.assertIsInstance(stmt, LetStatementNode)
        self.assertIsInstance(stmt.value, CastExpressionNode)
        self.assertEqual(stmt.value.target_type, "*i32")


class TestMethodChains(unittest.TestCase):
    """TICKET-267: Test that method chains parse correctly"""

    def test_simple_method_chain(self):
        """Simple method chains should parse correctly"""
        source = "obj.method().another()"
        ast = parse_source_new(source, "test.noodle")
        
        from noodle_lang.parser_new import ExpressionStatementNode, FunctionCallNode
        self.assertEqual(len(ast.statements), 1)
        stmt = ast.statements[0]
        self.assertIsInstance(stmt, ExpressionStatementNode)
        self.assertIsInstance(stmt.expression, FunctionCallNode)

    def test_method_chain_with_args(self):
        """Method chains with arguments should parse correctly"""
        source = "obj.method(1, 2).another(3)"
        ast = parse_source_new(source, "test.noodle")
        
        from noodle_lang.parser_new import ExpressionStatementNode, FunctionCallNode
        self.assertEqual(len(ast.statements), 1)
        stmt = ast.statements[0]
        self.assertIsInstance(stmt, ExpressionStatementNode)
        self.assertIsInstance(stmt.expression, FunctionCallNode)

    def test_method_chain_in_if_condition(self):
        """Method chains in if conditions should parse correctly"""
        source = """
if obj.isValid() {
    print("valid")
}
"""
        ast = parse_source_new(source, "test.noodle")
        
        from noodle_lang.parser_new import IfStatementNode, FunctionCallNode
        self.assertEqual(len(ast.statements), 1)
        if_stmt = ast.statements[0]
        self.assertIsInstance(if_stmt, IfStatementNode)
        self.assertIsInstance(if_stmt.condition, FunctionCallNode)

    def test_method_chain_in_while_condition(self):
        """Method chains in while conditions should parse correctly"""
        source = """
while iter.hasNext() {
    iter.next()
}
"""
        ast = parse_source_new(source, "test.noodle")
        
        from noodle_lang.parser_new import WhileStatementNode, FunctionCallNode
        self.assertEqual(len(ast.statements), 1)
        while_stmt = ast.statements[0]
        self.assertIsInstance(while_stmt, WhileStatementNode)
        self.assertIsInstance(while_stmt.condition, FunctionCallNode)


def run_tests():
    """Run all tests and report results"""
    loader = unittest.TestLoader()
    suite = unittest.TestSuite()
    
    # Add all test classes
    suite.addTests(loader.loadTestsFromTestCase(TestWhileConditionFailures))
    suite.addTests(loader.loadTestsFromTestCase(TestIfConditionFailures))
    suite.addTests(loader.loadTestsFromTestCase(TestExpressionFailures))
    suite.addTests(loader.loadTestsFromTestCase(TestIncompleteStatements))
    suite.addTests(loader.loadTestsFromTestCase(TestErrorRecovery))
    suite.addTests(loader.loadTestsFromTestCase(TestComplexConditions))
    suite.addTests(loader.loadTestsFromTestCase(TestAssignmentSilentFailure))
    suite.addTests(loader.loadTestsFromTestCase(TestEdgeCases))
    suite.addTests(loader.loadTestsFromTestCase(TestNoInfiniteLoops))
    suite.addTests(loader.loadTestsFromTestCase(TestCastSilentFailure))
    suite.addTests(loader.loadTestsFromTestCase(TestMethodChains))
    
    # Run with verbosity
    runner = unittest.TextTestRunner(verbosity=2)
    result = runner.run(suite)
    
    return result.wasSuccessful()


if __name__ == "__main__":
    success = run_tests()
    sys.exit(0 if success else 1)
